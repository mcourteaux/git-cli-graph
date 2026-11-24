package gkg

import "core:c/libc"
import "core:fmt"
import "core:net"
import "core:os"
import "core:slice"
import "core:strconv"
import "core:strings"

Ref_Kind :: enum {
	Head,
	Remote,
	Tag,
}
ref_prefixes := [Ref_Kind]string {
	.Head   = "heads/",
	.Remote = "remotes/",
	.Tag    = "tags/",
}

Ref :: struct {
	kind:    Ref_Kind,
	path:    string, // "heads/a/b", "remotes/origin/a/b", "tags/v1"
	name:    string, // "a/b", "origin/a/b", "v1"
	branch:  string, // the name without its remote
	hash:    string,
	commit:  int, // -1 when hidden or not loaded
	hidden:  bool,
	current: bool,
}

// Where commits and people can be looked up online. `host` is matched as a part of the remote's
// host name, so self-hosted instances work too. Icons are Nerd Font glyphs.
Forge :: struct {
	host, icon:              string,
	noreply, id_separator:   string, // "<id><separator><user>@<noreply>" addresses reveal the user name
	profile, author, commit: string,
	// Finding a user by e-mail address, tried in order: the user search only knows public
	// addresses, the commits of the project know whoever wrote one. And the user's picture.
	lookups:                 [2]string,
	picture:                 string,
	picture_by_id:           string, // for the "<id>" of a no-reply address: also works for bots and apps
}
forges := [?]Forge {
	{"github", "", "users.noreply.github.com", "+", "https://{host}/{user}", "https://{host}/{project}/commits?author={email}", "https://{host}/{project}/commit/{hash}", {"https://api.{host}/search/users?q={email}+in:email", "https://api.{host}/repos/{project}/commits?author={email}&per_page=1"}, "https://{host}/{user}.png?size=64", "https://avatars.githubusercontent.com/u/{id}?s=64"},
	{"gitlab", "", "users.noreply.gitlab.com", "-", "https://{host}/{user}", "https://{host}/{project}/-/commits?author={name}", "https://{host}/{project}/-/commit/{hash}", {}, "", ""},
}

// Coding assistants and bots have no ordinary account behind the address they sign with. This
// is who they are on GitHub, by the end of their address: the account to link to ("" for
// none) and where their picture is ("" for that of the account). A bot's picture belongs to
// its app, which only the number of the app leads to; asking by the id in its address gives a
// generated placeholder.
Assistant :: struct {
	address, login, picture: string,
}
assistants := [?]Assistant {
	{"noreply@anthropic.com", "claude", ""},
	{"gemini@aistudio.google.com", "google-gemini", ""},
	{"cursoragent@cursor.com", "cursoragent", ""},
	{"@aider.chat", "Aider-AI", ""},
	{"amp@ampcode.com", "ampcode", ""},
	{"+Copilot@users.noreply.github.com", "copilot", "https://avatars.githubusercontent.com/in/1143301?s=64"},
	{"+dependabot[bot]@users.noreply.github.com", "", "https://avatars.githubusercontent.com/in/29110?s=64"},
	{"+github-actions[bot]@users.noreply.github.com", "", "https://avatars.githubusercontent.com/in/15368?s=64"},
	{"+renovate[bot]@users.noreply.github.com", "", "https://avatars.githubusercontent.com/in/2740?s=64"},
}
ASSISTANT_PICTURE :: "https://github.com/%s.png?size=64"
BOT               :: "[bot]" // how the name of a bot ends

assistant :: proc(email: string) -> (found: Assistant, ok: bool) {
	for a in assistants do if strings.has_suffix(email, a.address) do return a, true
	return
}

Repo :: struct {
	refs:          []Ref, // sorted by kind, then name
	commits:       []Commit, // in git's date order
	labels:        map[int][dynamic]int, // commit -> the refs pointing at it
	tips:          []Tip,
	addresses:     map[string][dynamic]string, // full name -> the addresses it commits under
	head:          int, // commit of HEAD, or -1
	today:         string, // "2026-11-23", in the same local time as the dates of the commits
	detached:      bool,
	forge:         ^Forge,
	host, project: string,
}

// Runs a program and returns what it wrote; -1 when it could not be run. This sleeps until
// there is output, where `os.process_exec` keeps a processor busy asking for it.
capture :: proc(command: []string, allocator := context.allocator) -> (out: []byte, exit_code: int) {
	read_end, write_end, no_pipe := os.pipe()
	if no_pipe != nil do return nil, -1
	process, failed := os.process_start({command = command, stdout = write_end})
	os.close(write_end)
	defer os.close(read_end)
	if failed != nil do return nil, -1

	output := make([dynamic]byte, allocator)
	chunk: [1 << 16]byte
	for {
		n, err := os.read(read_end, chunk[:])
		append(&output, ..chunk[:max(n, 0)])
		if n <= 0 || err != nil do break
	}
	state, _ := os.process_wait(process)
	return output[:], state.exit_code
}

git :: proc(args: ..string) -> (out: string, ok: bool) {
	command := make([dynamic]string, context.temp_allocator)
	append(&command, "git")
	append(&command, ..args)
	stdout, exit_code := capture(command[:])
	return strings.trim_right_space(string(stdout)), exit_code == 0
}

// `head_only` leaves out everything HEAD does not descend from, as `git log` does.
repo_load :: proc(rules: []Rule, limit: int, head_only := false) -> (r: Repo) {
	// HEAD: the commit, and the branch it is on ("HEAD" when on none). Both fail in an empty repository.
	head, head_ref: string
	if answer, has_head := git("rev-parse", "HEAD", "--symbolic-full-name", "HEAD"); has_head {
		head, _, head_ref = strings.partition(answer, "\n")
	}

	// Branches, and tags by the commit they stand for: finding that takes git a look at every
	// ref it is asked of, so it is only asked of the tags.
	refs: [dynamic]Ref
	branches, _ := git("for-each-ref", "--format=%09%(objectname)%09%(refname)", "refs/heads", "refs/remotes")
	tags, _ := git("for-each-ref", "--format=%(*objectname)%09%(objectname)%09%(refname)", "refs/tags")
	listing := strings.concatenate({branches, "\n", tags})
	for line in strings.split_lines_iterator(&listing) {
		f := strings.split(line, "\t")
		if len(f) != 3 do continue
		ref := Ref{path = strings.trim_prefix(f[2], "refs/"), hash = f[0] if f[0] != "" else f[1], current = f[2] == head_ref, commit = -1}
		for prefix, kind in ref_prefixes do if strings.has_prefix(ref.path, prefix) do ref.kind, ref.name = kind, ref.path[len(prefix):]
		ref.branch = ref.name
		if ref.kind == .Remote {
			ref.branch = ref.name[strings.index_byte(ref.name, '/') + 1:]
			if ref.branch == "HEAD" do continue
		}
		ref.hidden = is_hidden(rules, ref)
		append(&refs, ref)
	}
	slice.sort_by(refs[:], proc(a, b: Ref) -> bool {return a.kind < b.kind || a.kind == b.kind && a.name < b.name})
	r.refs = refs[:]

	// The history of everything that is not filtered out.
	args := make([dynamic]string, context.temp_allocator)
	append(&args, "log", "--date-order", "--date=format-local:%Y-%m-%d %H:%M", "--format=%H%x1f%P%x1f%ct%x1f%cd%x1f%an%x1f%ae%x1f%(trailers:key=Co-authored-by,valueonly=true,separator=%x1d)%x1f%s%x1e", "-n", fmt.aprintf("%d", limit))
	if head != "" do append(&args, head)
	for ref in refs do if !ref.hidden && !head_only do append(&args, ref.hash)
	log: string
	if len(args) > 6 do log, _ = git(..args[:])

	now := libc.time(nil)
	today := make([]u8, 11)
	r.today = string(today[:libc.strftime(raw_data(today), len(today), "%Y-%m-%d", libc.localtime(&now))])

	records := strings.split(log, "\x1e")
	commits := make([dynamic]Commit, 0, len(records))
	parents := make([dynamic]string, 0, len(records), context.temp_allocator)
	index := make(map[string]int, len(records), context.temp_allocator)
	for record in records {
		f := strings.split_n(strings.trim_left_space(record), "\x1f", 8)
		if len(f) != 8 do continue
		index[f[0]] = len(commits)
		time, _ := strconv.parse_i64(f[2])
		authors: [dynamic]Author
		append(&authors, Author{f[4], f[5]})
		for co in strings.split(f[6], "\x1d", context.temp_allocator) { 	// "Name <address>"
			open, close := strings.index_byte(co, '<'), strings.last_index_byte(co, '>')
			if open >= 0 && close > open do append(&authors, Author{strings.trim_space(co[:open]), co[open + 1:close]})
		}
		for a in authors {
			// Only full names: "root" or "Alex" can be anybody.
			if !strings.contains_rune(a.name, ' ') do continue
			if !(a.name in r.addresses) do r.addresses[a.name] = {}
			known := &r.addresses[a.name]
			if !slice.contains(known[:], a.email) do append(known, a.email)
		}
		append(&commits, Commit{hash = f[0], time = time, date = f[3], authors = authors[:], subject = f[7]})
		append(&parents, f[1])
	}
	for &c, i in commits {
		loaded: [dynamic]int
		for p in strings.fields(parents[i], context.temp_allocator) do if at, ok := index[p]; ok do append(&loaded, at)
		c.parents = loaded[:]
	}
	r.commits = commits[:]

	for &ref, i in refs {
		at, ok := index[ref.hash]
		if ref.hidden || !ok do continue
		ref.commit = at
		if !(at in r.labels) do r.labels[at] = {}
		append(&r.labels[at], i)
	}
	r.head = index[head] if head in index else -1
	r.detached = head_ref == "HEAD"

	// Who gets to claim history first: the fixed branches, then local before remote, then age,
	// so that a branch built on top of another one leaves the older its own commits.
	Candidate :: struct {
		rank:   int,
		remote: bool,
		time:   i64,
		tip:    Tip,
	}
	candidates := make([dynamic]Candidate, context.temp_allocator)
	for ref in refs {
		if ref.commit < 0 || ref.kind == .Tag do continue
		_, rank := branch_style(ref.branch, "")
		append(&candidates, Candidate{rank, ref.kind == .Remote, commits[ref.commit].time, {ref.commit, ref.branch}})
	}
	slice.sort_by(candidates[:], proc(a, b: Candidate) -> bool {
		if a.rank != b.rank do return a.rank < b.rank
		if a.remote != b.remote do return b.remote
		if a.time != b.time do return a.time < b.time
		return a.tip.name < b.tip.name
	})
	tips := make([dynamic]Tip, 0, len(candidates) + 1)
	for c in candidates do append(&tips, c.tip)
	if r.detached && r.head >= 0 do append(&tips, Tip{r.head, "HEAD"})
	r.tips = tips[:]

	// "git@host:group/project.git", "https://host/group/project", "ssh://git@host:22/group/project"
	url, has_remote := git("remote", "get-url", "origin")
	if remotes, _ := git("remote"); !has_remote && remotes != "" {
		url, _ = git("remote", "get-url", strings.split_lines(remotes)[0])
	}
	has_scheme := strings.contains(url, "://")
	if has_scheme do url = url[strings.index(url, "://") + 3:]
	url = url[strings.index_byte(url, '@') + 1:]
	if cut := strings.index_any(url, ":/"); cut > 0 {
		r.host, r.project = url[:cut], strings.trim_suffix(url[cut + 1:], ".git")
		if has_scheme && url[cut] == ':' do r.project = r.project[strings.index_byte(r.project, '/') + 1:] // port
		for &f in forges do if strings.contains(r.host, f.host) do r.forge = &f
	}
	return
}

// Fills a forge URL template; the result lives until the end of the frame.
forge_url :: proc(r: ^Repo, template: string, key := "", value := "") -> string {
	context.allocator = context.temp_allocator
	url, _ := strings.replace_all(template, "{host}", r.host)
	url, _ = strings.replace_all(url, "{project}", r.project)
	url, _ = strings.replace_all(url, key, net.percent_encode(value))
	return url
}

// Where to find somebody online: their profile when the user name is known, else their commits.
author_url :: proc(r: ^Repo, a: Author, login: string) -> string {
	f, login := r.forge, login
	if f == nil do return ""
	if user, _, ok := noreply_user(f, a.email); ok do login = user
	if login != "" do return forge_url(r, f.profile, "{user}", login)
	return forge_url(r, forge_url(r, f.author, "{email}", a.email), "{name}", a.name)
}
