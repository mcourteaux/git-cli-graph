package gkg

import "core:crypto/hash"
import "core:encoding/hex"
import "core:encoding/json"
import "core:fmt"
import "core:image"
import _ "core:image/jpeg"
import _ "core:image/png"
import "core:os"
import "core:strings"
import "core:sync"
import "core:thread"
import "core:time"

// Who the people behind the commits are on the forge, and what they look like. A background
// few threads work through the people that were asked for, most recent request first: their user
// name from a no-reply address or else by asking the forge, their picture from the forge or
// else from Gravatar. Both are kept in the cache directory, so that every address is
// looked up once, and `curl` does the talking to keep the network out of this binary.

Author :: struct {
	name, email: string,
}

Person :: struct {
	login:         string, // user name on the forge, "" when unknown
	pixels:        []u8, // RGBA picture, nil when there is none (yet)
	width, height: int,
	looked_up:     bool, // false while still being looked up
}

CACHE_DIR      :: "git-kitty-graph" // below $XDG_CACHE_HOME or ~/.cache
GRAVATAR       :: "https://gravatar.com/avatar/%s?s=64&d=404"
TOKEN_VARS     :: [?]string{"GH_TOKEN", "GITHUB_TOKEN"} // lift the search limit from 10 to 30 a minute
API_PAUSE      :: 60 * time.Second // after the forge says we ask too much
CURL           :: [?]string{"curl", "--silent", "--location", "--max-time", "15"}
CURL_NOT_FOUND :: 22
WORKERS        :: 6 // people looked up at the same time: most of the time goes to waiting for the network

@(private = "file")
state: struct {
	lock:      sync.Mutex,
	asked:     sync.Cond, // signalled when somebody is wanted
	known:     map[string]Person, // by e-mail address
	wanted:    [dynamic]string, // still to look up, most urgent last
	logins:    map[string]string, // what the cache knows; "" means the forge has nobody by that address
	dir:       string,
	forge:     ^Forge,
	host:      string,
	project:   string,
	token:     string,
	api_ready: time.Time,
	offline:   bool, // only use what is in the cache
	busy:      int, // lookups going on right now
	found:     int, // counts the people that were looked up
	running:   bool,
}

// Starts looking people up. Without this, `person_of` knows nobody.
people_start :: proc(repo: ^Repo, offline: bool) {
	state.offline = offline
	// All of this is shared with the worker and outlives every reload: it lives on the heap.
	state.known = make(map[string]Person, os.heap_allocator())
	state.logins = make(map[string]string, os.heap_allocator())
	state.wanted = make([dynamic]string, os.heap_allocator())
	context.allocator = os.heap_allocator()
	base := os.get_env("XDG_CACHE_HOME", context.allocator)
	if base == "" do base = strings.concatenate({os.get_env("HOME", context.allocator), "/.cache"})
	state.dir = strings.concatenate({base, "/", CACHE_DIR})
	if os.make_directory_all(strings.concatenate({state.dir, "/pictures"})) != nil && !os.exists(state.dir) do return
	state.forge, state.host, state.project = repo.forge, strings.clone(repo.host), strings.clone(repo.project)
	for name in TOKEN_VARS do if state.token == "" do state.token = os.get_env(name, context.allocator)

	cached, _ := os.read_entire_file(logins_path(), context.allocator)
	lines := string(cached)
	for line in strings.split_lines_iterator(&lines) {
		if f := strings.split(line, "\t"); len(f) == 2 do state.logins[f[0]] = f[1]
	}
	state.running = true
	for _ in 0 ..< WORKERS do thread.create_and_start(work, self_cleanup = true)
}

// What is known about the person behind an address right now; asks for the rest.
person_of :: proc(email: string) -> Person {
	if !state.running do return {}
	sync.guard(&state.lock)
	if !(email in state.known) {
		key := strings.clone(email, os.heap_allocator())
		state.known[key] = {}
		append(&state.wanted, key)
		sync.cond_signal(&state.asked)
	}
	return state.known[email]
}

// Whether lookups are under way, and how many have finished: when that number changes there
// is something new to show.
people_progress :: proc() -> (busy: bool, found: int) {
	sync.guard(&state.lock)
	waiting := time.diff(time.now(), state.api_ready) > 0
	for e in state.wanted do if !(waiting && needs_search(e)) do busy = true
	return busy || state.busy > 0, state.found
}

// The person behind an author. People use several addresses, and the forge does not know all
// of them: for an address that leads nowhere, another one that the very same name commits
// under in this repository is tried.
person_behind :: proc(repo: ^Repo, a: Author) -> Person {
	p := person_of(a.email)
	if !p.looked_up || p.login != "" || p.pixels != nil do return p
	addresses := repo.addresses[a.name] or_else nil
	for other in addresses {
		if q := person_of(other); q.login != "" || q.pixels != nil do return q
	}
	return p
}

// "<id><separator><user>@<noreply>" and "<user>@<noreply>" give the user name away.
noreply_user :: proc(f: ^Forge, email: string) -> (user, id: string, ok: bool) {
	at := strings.index_byte(email, '@')
	if f == nil || at <= 0 || email[at + 1:] != f.noreply do return
	cut := strings.index(email[:at], f.id_separator)
	return email[cut + 1:at], email[:max(cut, 0)], true
}

@(private = "file")
logins_path :: proc() -> string {
	return strings.concatenate({state.dir, "/logins"}, context.temp_allocator)
}

@(private = "file")
needs_search :: proc(email: string) -> bool {
	_, _, direct := noreply_user(state.forge, email)
	if _, known := assistant(email); known do return false
	return !direct && !(email in state.logins) && !state.offline && state.forge != nil && state.forge.lookups[0] != ""
}

@(private = "file")
work :: proc() {
	for {
		free_all(context.temp_allocator)
		email := ""
		sync.lock(&state.lock)
		for email == "" {
			// The newest request that does not have to wait for the forge to accept searches again.
			waiting := time.diff(time.now(), state.api_ready) > 0
			#reverse for e, i in state.wanted do if !(waiting && needs_search(e)) {
				email = e
				ordered_remove(&state.wanted, i)
				state.busy += 1
				break
			}
			// Nothing to do: sleep until somebody is asked for (or to see if the forge is ready again).
			if email == "" do sync.cond_wait_with_timeout(&state.asked, &state.lock, time.Second)
		}
		sync.unlock(&state.lock)

		person, found := lookup(email)
		sync.guard(&state.lock)
		state.busy -= 1
		state.found += 1
		if found do state.known[email] = person
		else do inject_at(&state.wanted, 0, email) // later
	}
}

@(private = "file")
curl :: proc(args: ..string) -> (out: []byte, exit_code: int) {
	command := make([dynamic]string, context.temp_allocator)
	curl_base := CURL
	append(&command, ..curl_base[:])
	append(&command, ..args)
	return capture(command[:], context.temp_allocator)
}

@(private = "file")
lookup :: proc(email: string) -> (p: Person, found: bool) {
	f := state.forge
	fake := Repo{host = state.host, project = state.project}

	login, id, known := noreply_user(f, email)
	tool, is_tool := assistant(email)
	if is_tool do login, known = tool.login if f != nil && f.picture != "" else "", true // a profile to link to, where it exists
	search := false
	if !known {
		sync.guard(&state.lock)
		login, known = state.logins[email]
		search = needs_search(email)
	}
	if search {
		for template in f.lookups {
			if template == "" || login != "" do continue
			args := make([dynamic]string, context.temp_allocator)
			append(&args, "--write-out", "\n%{http_code}", forge_url(&fake, template, "{email}", email))
			if state.token != "" do append(&args, "--header", fmt.tprintf("Authorization: Bearer %s", state.token))
			out, _ := curl(..args[:])
			body := string(out)
			status := body[strings.last_index_byte(body, '\n') + 1:]
			if status != "200" && status != "422" { 	// 422: a question the forge cannot make sense of
				// Asked too much, or no network: this one has to wait, like all that need asking.
				sync.guard(&state.lock)
				state.api_ready = time.time_add(time.now(), API_PAUSE)
				return
			}
			// {"items": [{"login": ...}]} from the user search, [{"author": {"login": ...}}] from the commits.
			User :: struct {
				login: string,
			}
			users: struct {
				items: []User,
			}
			commits: []struct {
				author: User,
			}
			body = body[:len(body) - len(status)]
			json.unmarshal_string(body, &users, allocator = context.temp_allocator)
			json.unmarshal_string(body, &commits, allocator = context.temp_allocator)
			if len(users.items) > 0 do login = users.items[0].login
			if len(commits) > 0 do login = commits[0].author.login
		}
		// Remember it, also when there is nobody: asking is slow and rationed.
		sync.guard(&state.lock)
		state.logins[strings.clone(email, os.heap_allocator())] = strings.clone(login, os.heap_allocator())
		if file, err := os.open(logins_path(), {.Write, .Create, .Append}); err == nil {
			fmt.fprintf(file, "%s\t%s\n", email, login)
			os.close(file)
		}
	}
	p.login = strings.clone(login, os.heap_allocator())

	// Where the picture is, best source first: the account of an assistant, the forge by the
	// id or the name of the user, and else Gravatar by the address.
	sha256 :: proc(text: string) -> string {
		return string(hex.encode(hash.hash_string(.SHA256, text, context.temp_allocator), context.temp_allocator))
	}
	url := fmt.tprintf(GRAVATAR, sha256(strings.to_lower(strings.trim_space(email), context.temp_allocator)))
	switch {
	case is_tool && tool.picture != "":              url = tool.picture
	case is_tool:                                    url = fmt.tprintf(ASSISTANT_PICTURE, tool.login)
	case strings.has_suffix(login, BOT):             url = "" // a bot we do not know: better none than a placeholder
	case f != nil && f.picture_by_id != "" && id != "": url = forge_url(&fake, f.picture_by_id, "{id}", id)
	case f != nil && f.picture != "" && login != "":    url = forge_url(&fake, f.picture, "{user}", login)
	}

	// From the cache, or fetched once; an empty file remembers that there is none. Pictures are
	// kept by where they come from, so people that turn out to be the same share one.
	path := strings.concatenate({state.dir, "/pictures/", sha256(url)}, context.temp_allocator)
	data, missing := os.read_entire_file(path, context.temp_allocator)
	if missing != nil && !state.offline && url != "" {
		exit_code: int
		data, exit_code = curl("--fail", url)
		if exit_code == CURL_NOT_FOUND do data = nil
		if exit_code == 0 || exit_code == CURL_NOT_FOUND do _ = os.write_entire_file(path, data)
	}
	if img, err := image.load_from_bytes(data, allocator = context.temp_allocator); err == nil && (img.depth == 8 || img.depth == 16) {
		source := img.pixels.buf[:]
		p.width, p.height = img.width, img.height
		p.pixels = make([]u8, img.width * img.height * 4, os.heap_allocator())
		// One or two bytes per sample; of two, the second is the one that counts.
		size := img.depth / 8
		sample :: proc(from: []u8, channel, size: int) -> u8 {return from[channel * size + size - 1]}
		for i in 0 ..< img.width * img.height {
			from, to := source[i * img.channels * size:], p.pixels[i * 4:]
			gray := img.channels < 3
			to[0], to[1], to[2] = sample(from, 0, size), sample(from, 0 if gray else 1, size), sample(from, 0 if gray else 2, size)
			to[3] = sample(from, img.channels - 1, size) if img.channels % 2 == 0 else 255
		}
	}
	p.looked_up = true
	return p, true
}
