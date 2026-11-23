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
// thread works through the people that were asked for, most recent request first: their user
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
}

CACHE_DIR      :: "git-kitty-graph" // below $XDG_CACHE_HOME or ~/.cache
GRAVATAR       :: "https://gravatar.com/avatar/%s?s=64&d=404"
TOKEN_VARS     :: [?]string{"GH_TOKEN", "GITHUB_TOKEN"} // lift the search limit from 10 to 30 a minute
API_PAUSE      :: 60 * time.Second // after the forge says we ask too much
CURL           :: [?]string{"curl", "--silent", "--location", "--max-time", "15"}
CURL_NOT_FOUND :: 22

@(private = "file")
state: struct {
	lock:      sync.Mutex,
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
	thread.create_and_start(work, self_cleanup = true)
}

// What is known about the person behind an address right now; asks for the rest.
person_of :: proc(email: string) -> Person {
	if !state.running do return {}
	sync.guard(&state.lock)
	if !(email in state.known) {
		key := strings.clone(email, os.heap_allocator())
		state.known[key] = {}
		append(&state.wanted, key)
	}
	return state.known[email]
}

// "<id><separator><user>@<noreply>" and "<user>@<noreply>" give the user name away.
noreply_user :: proc(f: ^Forge, email: string) -> (user: string, ok: bool) {
	at := strings.index_byte(email, '@')
	if f == nil || at <= 0 || email[at + 1:] != f.noreply do return
	return email[strings.index(email[:at], f.id_separator) + 1:at], true
}

@(private = "file")
logins_path :: proc() -> string {
	return strings.concatenate({state.dir, "/logins"}, context.temp_allocator)
}

@(private = "file")
needs_search :: proc(email: string) -> bool {
	_, direct := noreply_user(state.forge, email)
	return !direct && !(email in state.logins) && !state.offline && state.forge != nil && state.forge.lookups[0] != ""
}

@(private = "file")
work :: proc() {
	for {
		free_all(context.temp_allocator)
		email := ""
		{
			// The newest request that does not have to wait for the forge to accept searches again.
			sync.guard(&state.lock)
			waiting := time.diff(time.now(), state.api_ready) > 0
			#reverse for e, i in state.wanted do if !(waiting && needs_search(e)) {
				email = e
				ordered_remove(&state.wanted, i)
				break
			}
		}
		if email == "" {
			time.sleep(200 * time.Millisecond)
			continue
		}
		person, found := lookup(email)
		sync.guard(&state.lock)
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
	process, stdout, _, err := os.process_exec({command = command[:]}, context.temp_allocator)
	return stdout, process.exit_code if err == nil else -1
}

@(private = "file")
lookup :: proc(email: string) -> (p: Person, found: bool) {
	f := state.forge
	fake := Repo{host = state.host, project = state.project}

	login, known := noreply_user(f, email)
	if !known do login, known = state.logins[email]
	if !known && needs_search(email) {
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

	// The picture: from the cache, or fetched once. An empty file remembers that there is none.
	address := strings.to_lower(strings.trim_space(email), context.temp_allocator)
	digest := hex.encode(hash.hash_string(.SHA256, address, context.temp_allocator), context.temp_allocator)
	path := strings.concatenate({state.dir, "/pictures/", string(digest)}, context.temp_allocator)
	data, missing := os.read_entire_file(path, context.temp_allocator)
	if missing != nil && !state.offline {
		url := fmt.tprintf(GRAVATAR, digest)
		if login != "" && f != nil && f.picture != "" do url = forge_url(&fake, f.picture, "{user}", login)
		exit_code: int
		data, exit_code = curl("--fail", url)
		if exit_code == CURL_NOT_FOUND do data = nil
		if exit_code == 0 || exit_code == CURL_NOT_FOUND do _ = os.write_entire_file(path, data)
	}
	if img, err := image.load_from_bytes(data, allocator = context.temp_allocator); err == nil && img.depth == 8 {
		source := img.pixels.buf[:]
		p.width, p.height = img.width, img.height
		p.pixels = make([]u8, img.width * img.height * 4, os.heap_allocator())
		for i in 0 ..< img.width * img.height {
			from, to := source[i * img.channels:], p.pixels[i * 4:]
			gray := img.channels < 3
			to[0], to[1], to[2] = from[0], from[0 if gray else 1], from[0 if gray else 2]
			to[3] = from[img.channels - 1] if img.channels % 2 == 0 else 255
		}
	}
	return p, true
}
