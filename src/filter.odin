package gkg

import "core:os"
import "core:path/filepath"
import "core:strings"

// Which refs take part in the graph, read like a .gitignore: every line is a pattern that hides
// what it matches, a leading ! shows it again, and the last line that matches a ref decides.
// A pattern is matched component by component against the start of a ref's name ("origin/main")
// and of its qualified name ("remotes/origin/main"), so it also covers everything below it.

FILTER_FILE :: "kitty-graph-filter" // inside the git directory
FILTER_HELP :: `# Branches to leave out of the graph. One pattern per line; the last match wins.
#   origin            hide everything below origin (a remote or a branch prefix)
#   !origin/main      ...but show this one
#   */wip             * matches within one name component
#   heads/x  remotes/x  tags/x   when x is both a branch prefix and a remote
`

Rule :: struct {
	text:    string, // the line as written
	pattern: string, // "" for comments and blank lines
	show:    bool,
}

rule_parse :: proc(line: string) -> (r: Rule) {
	r.text = line
	pattern := strings.trim_space(line)
	if pattern == "" || pattern[0] == '#' do return
	r.show = pattern[0] == '!'
	r.pattern = strings.trim(pattern[1:] if r.show else pattern, "/ ")
	return
}

filter_load :: proc(path: string) -> (rules: [dynamic]Rule) {
	data, _ := os.read_entire_file(path, context.allocator)
	text := string(data)
	for line in strings.split_lines_iterator(&text) do append(&rules, rule_parse(line))
	return
}

filter_save :: proc(path: string, rules: []Rule) -> bool {
	sb := strings.builder_make(context.temp_allocator)
	if !os.exists(path) do strings.write_string(&sb, FILTER_HELP)
	for r in rules {
		strings.write_string(&sb, r.text)
		strings.write_byte(&sb, '\n')
	}
	return os.write_entire_file(path, sb.buf[:]) == nil
}

pattern_matches :: proc(pattern, path: string) -> bool {
	want := strings.split(pattern, "/", context.temp_allocator)
	have := strings.split(path, "/", context.temp_allocator)
	if len(want) > len(have) do return false
	for w, i in want do if ok, _ := filepath.match(w, have[i]); !ok do return false
	return true
}

is_hidden :: proc(rules: []Rule, ref: Ref) -> (hidden: bool) {
	for r in rules {
		if r.pattern == "" do continue
		if pattern_matches(r.pattern, ref.path) || ref.kind != .Tag && pattern_matches(r.pattern, ref.name) do hidden = !r.show
	}
	return
}

// The refs as a tree, flattened for display: one entry per name component.
Entry :: struct {
	kind:    Ref_Kind,
	depth:   int,
	label:   string,
	pattern: string, // the rule that addresses this entry and everything below it
	first:   int, // its first ref; the rest follow directly, as refs are sorted
	ref:     int, // the ref itself for a leaf, else -1
}

// Tags hang below one "tags" entry; branches and remotes start at the top level.
tree_path :: proc(ref: Ref) -> string {
	return ref.path if ref.kind == .Tag else ref.name
}

filter_entries :: proc(refs: []Ref) -> []Entry {
	// A top-level name used by both a branch and a remote needs its qualified form in a rule.
	top :: proc(ref: Ref) -> string {
		return strings.split_n(ref.name, "/", 2, context.temp_allocator)[0]
	}
	tops: [Ref_Kind]map[string]bool
	for &t in tops do t = make(map[string]bool, context.temp_allocator)
	for ref in refs do tops[ref.kind][top(ref)] = true

	entries: [dynamic]Entry
	previous: []string
	for ref, i in refs {
		parts := strings.split(tree_path(ref), "/", context.temp_allocator)
		shared := 0
		if i > 0 && refs[i - 1].kind == ref.kind {
			for shared < min(len(parts), len(previous)) - 1 && parts[shared] == previous[shared] do shared += 1
		}
		ambiguous := ref.kind == .Head && top(ref) in tops[.Remote] || ref.kind == .Remote && top(ref) in tops[.Head]
		for depth in shared ..< len(parts) {
			pattern := strings.join(parts[:depth + 1], "/")
			if ambiguous do pattern = strings.concatenate({ref_prefixes[ref.kind], pattern})
			append(&entries, Entry{ref.kind, depth, parts[depth], pattern, i, i if depth == len(parts) - 1 else -1})
		}
		previous = parts
	}
	return entries[:]
}

// The popup shows one tab at a time: the local branches, every remote, the tags. A tab is a
// run of entries; that of a remote starts with the remote itself, so it can be hidden as a whole.
Tab :: struct {
	kind:         Ref_Kind,
	label:        string,
	first, count: int,
}

filter_tabs :: proc(entries: []Entry) -> []Tab {
	tabs: [dynamic]Tab
	for e, i in entries {
		if e.depth == 0 && (e.kind != .Head || len(tabs) == 0) {
			append(&tabs, Tab{e.kind, "local" if e.kind == .Head else e.label, i, 0})
		}
		tabs[len(tabs) - 1].count += 1
	}
	return tabs[:]
}

// How many of the refs below an entry are hidden, and how many there are.
entry_state :: proc(refs: []Ref, e: Entry) -> (hidden, total: int) {
	for ref in refs[e.first:] {
		if ref.kind != e.kind || !pattern_matches(e.pattern, ref.path) && !pattern_matches(e.pattern, ref.name) do break
		hidden += int(ref.hidden)
		total += 1
	}
	return
}

// Hides an entry that shows anything, shows it otherwise. A rule for the entry itself is
// replaced, and nothing is added when the remaining rules already say the right thing.
filter_toggle :: proc(rules: ^[dynamic]Rule, refs: []Ref, e: Entry) {
	hidden, total := entry_state(refs, e)
	hide := hidden < total
	#reverse for r, i in rules do if r.pattern == e.pattern do ordered_remove(rules, i)
	for &ref in refs do ref.hidden = is_hidden(rules[:], ref)
	hidden, total = entry_state(refs, e)
	if hidden != (total if hide else 0) {
		append(rules, rule_parse(e.pattern if hide else strings.concatenate({"!", e.pattern})))
	}
}
