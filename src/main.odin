package gcg

import "core:encoding/base64"
import "core:fmt"
import "core:mem/virtual"
import "core:os"
import "core:reflect"
import "core:strconv"
import "core:strings"

USAGE :: `git-cli-graph: the history of a repository as a graph, clustered per branch

usage: git-cli-graph [options]      (run inside a repository; also works as "git cli-graph")
  -n <count>     load at most this many commits (default: a stretch at first, more as you scroll)
  --unicode      draw the graph with box drawing characters
  --kitty        draw the graph with the kitty graphics protocol
  --sixel        draw the graph with sixel graphics
  --iterm        draw the graph with iTerm2 inline images (what works on Windows)
  --mode=log     only HEAD and what it descends from, by date, like git log (--mode=all: everything)
  --print        write the whole graph to standard output and exit
  --offline      only use cached user names and pictures of authors, look nothing up
  --date-order   start sorted by date instead of clustered per branch
  --install      make this "git graph", and "git glog" for the log view: a link in ~/.local/bin, and git aliases
  --uninstall    undo that
  --help         show this
`

Flag :: enum {
	Hash,
	Main_Lane, // nothing shares the columns of main/master and dev
	Changes, // the column of files touched and lines added and deleted
	Plain_Lines, // the unicode graph in box drawing characters only, for fonts without branch glyphs
}
// The columns whose width can be set, by dragging their right edge.
Width :: enum {
	Hash_Width,
	Names_Width,
}
width_limits := [Width][2]int {
	.Hash_Width  = {4, 40},
	.Names_Width = {4, 60},
}

// What is shown of the people behind a commit.
Author_Mode :: enum {
	Off,
	Both, // pictures (or icons) and names
	Names,
	Icons,
}
author_names := [Author_Mode]string {
	.Off   = "off",
	.Both  = "all",
	.Names = "names",
	.Icons = "icons",
}

Date_Mode :: enum {
	Off,
	Full, // date and time
	Smart, // the time for commits of today, the date for older ones
}
date_names := [Date_Mode]string {
	.Off   = "off",
	.Full  = "full",
	.Smart = "short",
}

Backend :: enum {
	Unicode,
	Kitty,
	Sixel,
	Iterm,
}
backend_names := [Backend]string {
	.Unicode = "unicode",
	.Kitty   = "kitty",
	.Sixel   = "sixel",
	.Iterm   = "iterm",
}

App :: struct {
	arena:                        virtual.Arena, // everything that is loaded from the repository
	filter_path:                  string,
	rules:                        [dynamic]Rule,
	repo:                         Repo,
	graph:                        Graph,
	entries:                      []Entry,
	tabs:                         []Tab,
	tab:                          int,
	limit:                        Maybe(int), // from the command line: goes before the setting
	head_only:                    bool, // the log view: HEAD and what it descends from, by date
	settings:                     bool, // the settings popup is open
	settings_cursor:              int,
	loaded_limit:                 int, // how many commits were asked for the last time
	grown_limit:                  int, // how many to ask for now that the end was reached before; 0: as many as at first
	sort:                         Sort,
	flags:                        bit_set[Flag],
	date:                         Date_Mode,
	author:                       Author_Mode,
	widths:                       [Width]int,
	edges:                        [Width]int, // the screen column right behind each, 0 when not shown
	dragging:                     Maybe(Width),
	drag_from, drag_width:        int, // where the drag started, and the width at that time
	backend:                      Backend,
	graph_z:                      int, // how far below the text this terminal wants the graph
	backends:                     bit_set[Backend], // what can be used here
	detected:                     bit_set[Backend], // what this terminal said it can do
	wanted:                       Maybe(Backend), // what was asked for, in the settings or on the command line
	saved_backend:                Maybe(Backend), // what the settings say
	no_cell_size:                 bool, // the terminal would not say how large a cell is
	cursor, top:                  int,
	popup:                        bool,
	overview:                     []string, // lines of the overview of a commit while it is open
	overview_top:                 int,
	cover:                        struct {
		left, top, right, bottom: int,
	}, // the part of the screen below a popup; all zero without one
	entry_cursor, entry_top:      int,
	message:                      string,
	rows, cols, cell_w, cell_h:   int,
	bg:                           Maybe(Color),
	images:                       map[u64]u32, // what a row looks like -> its image in the terminal
	sixels:                       map[u64]string, // the same for sixel and iterm: -> the image itself, encoded
	out:                          strings.Builder,
	quit:                         bool,
}

// Every key, what it shows in the bar at the bottom (nothing without a hint), and what it does.
Binding :: struct {
	keys, hint, label: string,
	action:            proc(app: ^App, arg: int),
	arg:               int,
	state:             proc(app: ^App, arg: int) -> (text: string, on: bool),
}
main_keys := [?]Binding {
	{UP + "k", "", "", move, -1, nil},
	{DOWN + "j", "", "", move, 1, nil},
	{PGUP + "\x15", "", "", page, -1, nil},
	{PGDN + "\x04", "", "", page, 1, nil},
	{HOME + "g", "", "", move, min(int) / 2, nil},
	{END + "G", "", "", move, max(int) / 2, nil},
	{WHEEL_UP, "", "", wheel, -1, nil},
	{WHEEL_DOWN, "", "", wheel, 1, nil},
	{CLICK, "", "", click, 0, nil},
	{DRAG, "", "", drag, 0, nil},
	{RELEASE, "", "", drop, 0, nil},
	{"s", "s", "Sort", toggle_sort, 0, sort_state},
	{"v", "v", "View", toggle_view, 0, view_state},
	{"p", "p", "Parent", to_parent, 0, nil},
	{"P", "", "", to_parent, 1, nil},
	{"h", "h", "Hash", toggle_flag, int(Flag.Hash), flag_state},
	{"a", "a", "Author", cycle_author, 0, author_state},
	{"d", "d", "Date", cycle_date, 0, date_state},
	{"x", "x", "Changes", toggle_flag, int(Flag.Changes), flag_state},
	{"l", "l", "Own lanes", toggle_flag, int(Flag.Main_Lane), flag_state},
	{"f", "f", "Filter", toggle_popup, 0, nil},
	{"e", "e", "Edit", edit_filter, 0, nil},
	{"y", "y", "Copy hash", copy, 0, nil},
	{"b", "b", "Copy branch", copy, 1, nil},
	{"c", "c", "HEAD", to_head, 0, nil},
	{" ", "Space", "Overview", toggle_overview, 0, nil},
	{ENTER, "⏎", "Diff", show_commit, 0, nil},
	{"o", "o", "Options", toggle_settings, 0, nil},
	{"r", "r", "Reload", reload, 0, nil},
	{"q\x03", "q", "Quit", quit, 0, nil},
}
settings_keys := [?]Binding {
	{UP + "k", "", "", move, -1, nil},
	{DOWN + "j", "", "", move, 1, nil},
	{HOME + "g", "", "", move, min(int) / 2, nil},
	{END + "G", "", "", move, max(int) / 2, nil},
	{LEFT + "h-", "←→", "Change", adjust, -1, nil},
	{RIGHT + "l+=", "", "", adjust, 1, nil},
	{WHEEL_UP, "", "", adjust, 1, nil},
	{WHEEL_DOWN, "", "", adjust, -1, nil},
	{"u", "u", "Usual value", adjust, 0, nil},
	{"o" + ESC + "q" + ENTER, "Esc", "Close", toggle_settings, 0, nil},
	{"\x03", "", "", quit, 0, nil},
}
overview_keys := [?]Binding {
	{UP + "k", "", "", move, -1, nil},
	{DOWN + "j", "", "", move, 1, nil},
	{PGUP + "\x15", "", "", page, -1, nil},
	{PGDN + "\x04", "", "", page, 1, nil},
	{HOME + "g", "", "", move, min(int) / 2, nil},
	{END + "G", "", "", move, max(int) / 2, nil},
	{WHEEL_UP, "", "", wheel, -1, nil},
	{WHEEL_DOWN, "", "", wheel, 1, nil},
	{ENTER, "⏎", "Diff", show_commit, 0, nil},
	{" " + ESC + "q", "Space", "Close", toggle_overview, 0, nil},
	{"\x03", "", "", quit, 0, nil},
}
popup_keys := [?]Binding {
	{UP + "k", "", "", move, -1, nil},
	{DOWN + "j", "", "", move, 1, nil},
	{PGUP + "\x15", "", "", page, -1, nil},
	{PGDN + "\x04", "", "", page, 1, nil},
	{HOME + "g", "", "", move, min(int) / 2, nil},
	{END + "G", "", "", move, max(int) / 2, nil},
	{WHEEL_UP, "", "", wheel, -1, nil},
	{WHEEL_DOWN, "", "", wheel, 1, nil},
	{CLICK, "", "", click, 0, nil},
	{LEFT + BACKTAB + "h", "", "", switch_tab, -1, nil},
	{RIGHT + TAB + "l", "Tab", "Next tab", switch_tab, 1, nil},
	{" " + ENTER, "Space", "Show/hide", toggle_entry, 0, nil},
	{"e", "e", "Edit as text", edit_filter, 0, nil},
	{"f" + ESC + "q", "Esc", "Close", toggle_popup, 0, nil},
	{"\x03", "", "", quit, 0, nil},
}

// Whether something is being looked up in the background, and a number that changes whenever
// some of it arrived.
progress :: proc() -> (busy: bool, found: int) {
	people, faces := people_progress()
	stats, counts := stats_progress()
	return people || stats, faces + counts
}

// The keys that count right now.
bindings :: proc(app: ^App) -> []Binding {
	return settings_keys[:] if app.settings else overview_keys[:] if app.overview != nil else popup_keys[:] if app.popup else main_keys[:]
}

wheel :: proc(app: ^App, direction: int) {move(app, direction * int(tune[.Wheel_Step]))}

// Opens the settings, or closes them: then they are saved, and what could not follow along
// while they were changed (how much history there is) follows now.
toggle_settings :: proc(app: ^App, _: int) {
	app.settings = !app.settings
	if app.settings do return
	settings_save(app)
	if app.limit == nil && app.grown_limit == 0 && int(tune[.First_Commits]) != app.loaded_limit do load(app)
}

// Moves the selected setting a step down or up, or with 0 back to its usual value.
adjust :: proc(app: ^App, direction: int) {
	row := settings_rows(app)[app.settings_cursor]
	switch row {
	case ROW_BACKEND:
		cycle_backend(app, direction)
		return
	case ROW_LINES:
		if direction == 0 do app.flags -= {.Plain_Lines} // the usual: branch glyphs
		else do app.flags ~= {.Plain_Lines}
		return
	}
	t := Tune(row)
	info := tunes[t]
	tune[t] = clamp(tune[t] + f32(direction) * info.step, info.low, info.high) if direction != 0 else info.usual
	if info.pictures {
		strings.builder_reset(&app.out)
		forget_images(app, &app.out)
		os.write(os.stdout, app.out.buf[:])
	}
}

// Opens the overview of the selected commit, or closes it.
toggle_overview :: proc(app: ^App, _: int) {
	if app.overview != nil || len(app.graph.order) == 0 {
		app.overview = nil
		return
	}
	stat := fmt.tprintf("--stat=%d", min(app.cols - 4, OVERVIEW_WIDTH) - 2)
	text, _ := git("show", "--no-color", "--format=medium", stat, app.repo.commits[app.graph.order[app.cursor]].hash)
	text, _ = strings.replace_all(text, "\t", "    ")
	app.overview, app.overview_top = strings.split_lines(text), 0
}

move :: proc(app: ^App, by: int) {
	if app.settings {
		app.settings_cursor = clamp(app.settings_cursor + by, 0, len(settings_rows(app)) - 1)
		return
	}
	if app.overview != nil {
		app.overview_top += clamp(by, -len(app.overview), len(app.overview)) // clamped to its range when drawn
		return
	}
	if app.popup {
		if len(app.tabs) == 0 do return
		tab := app.tabs[app.tab]
		app.entry_cursor = clamp(app.entry_cursor + by, tab.first, tab.first + tab.count - 1)
	} else do app.cursor = clamp(app.cursor + by, 0, max(len(app.graph.order) - 1, 0))
}
page :: proc(app: ^App, by: int) {move(app, by * max(app.rows - 3, 1))}
quit :: proc(app: ^App, _: int) {app.quit = true}
reload :: proc(app: ^App, _: int) {load(app)}
// A click selects what is under it: a commit, or in the popup an entry or a tab.
click :: proc(app: ^App, _: int) {
	if !app.popup {
		// On the edge of a column (or a cell beside it, to be easy to hit) a drag starts.
		for edge, w in app.edges do if edge > 0 && abs(mouse.x - edge) <= 1 {
			app.dragging, app.drag_from, app.drag_width = w, mouse.x, app.widths[w]
			return
		}
		if row := app.top + mouse.y - 1; mouse.y < app.rows && row < len(app.graph.order) do app.cursor = row
		return
	}
	p, ok := popup_place(app)
	if !ok || mouse.x < p.left || mouse.x >= p.left + p.width do return
	if entry := app.entry_top + mouse.y - p.top - 2; mouse.y >= p.top + 2 && mouse.y < p.top + 2 + p.height {
		tab := app.tabs[app.tab]
		if entry < tab.first + tab.count do app.entry_cursor = entry
	} else if mouse.y == p.top {
		x := p.left + 1
		for t, i in app.tabs[p.first_tab:] {
			if mouse.x >= x && mouse.x < x + len(t.label) + 2 do switch_tab(app, p.first_tab + i - app.tab)
			x += len(t.label) + 2
		}
	}
}

drag :: proc(app: ^App, _: int) {
	w, dragging := app.dragging.?
	if !dragging do return
	app.widths[w] = clamp(app.drag_width + mouse.x - app.drag_from, width_limits[w][0], width_limits[w][1])
}

drop :: proc(app: ^App, _: int) {
	if app.dragging != nil do settings_save(app)
	app.dragging = nil
}

switch_tab :: proc(app: ^App, by: int) {
	if len(app.tabs) == 0 || by == 0 do return
	app.tab = (app.tab + by + len(app.tabs)) % len(app.tabs)
	app.entry_cursor, app.entry_top = app.tabs[app.tab].first, app.tabs[app.tab].first
}
toggle_popup :: proc(app: ^App, _: int) {app.popup = !app.popup}
toggle_flag :: proc(app: ^App, flag: int) {
	app.flags ~= {Flag(flag)}
	settings_save(app)
	if Flag(flag) == .Main_Lane do layout(app, selected(app))
}

// The flags that are on, by name, one per line, "name width" for the columns, "Date mode", "Sort mode" and "Author mode".
SETTINGS_FILE :: "git-cli-graph/settings" // below $XDG_CONFIG_HOME or ~/.config (Windows: %APPDATA%)

// Where files of the user's go: $<xdg> if set, else <under_home> in the home directory, or on
// Windows the directory %<windows>% names.
user_dir :: proc(xdg, under_home, windows: string, allocator := context.temp_allocator) -> string {
	if base := os.get_env(xdg, allocator); base != "" do return base
	when ODIN_OS == .Windows {
		return os.get_env(windows, allocator)
	} else {
		return strings.concatenate({os.get_env("HOME", allocator), "/", under_home}, allocator)
	}
}

settings_path :: proc() -> string {
	return strings.concatenate({user_dir("XDG_CONFIG_HOME", ".config", "APPDATA"), "/", SETTINGS_FILE}, context.temp_allocator)
}

settings_load :: proc(app: ^App) {
	adopt(settings_path()[:strings.last_index_byte(settings_path(), '/')])
	data, err := os.read_entire_file(settings_path(), context.temp_allocator)
	if err != nil do return
	app.flags = {}
	text := string(data)
	for line in strings.split_lines_iterator(&text) {
		f := strings.fields(line, context.temp_allocator)
		if len(f) == 1 {
			if flag, ok := reflect.enum_from_name(Flag, f[0]); ok do app.flags += {flag}
		} else if len(f) == 2 && f[0] == "Date" {
			app.date = reflect.enum_from_name(Date_Mode, f[1]) or_else app.date
		} else if len(f) == 2 && f[0] == "Author" {
			app.author = reflect.enum_from_name(Author_Mode, f[1]) or_else app.author
		} else if len(f) == 2 && f[0] == "Backend" {
			if b, ok := reflect.enum_from_name(Backend, f[1]); ok do app.saved_backend = b
		} else if len(f) == 2 && f[0] == "Sort" {
			app.sort = reflect.enum_from_name(Sort, f[1]) or_else app.sort
		} else if w, is_width := reflect.enum_from_name(Width, f[0]); len(f) == 2 && is_width {
			app.widths[w] = clamp(strconv.parse_int(f[1]) or_else app.widths[w], width_limits[w][0], width_limits[w][1])
		} else if t, is_tune := reflect.enum_from_name(Tune, f[0]); len(f) == 2 && is_tune {
			tune[t] = clamp(strconv.parse_f32(f[1]) or_else tune[t], tunes[t].low, tunes[t].high)
		}
	}
}

settings_save :: proc(app: ^App) {
	path := settings_path()
	os.make_directory_all(path[:strings.last_index_byte(path, '/')])
	sb := strings.builder_make(context.temp_allocator)
	for flag in app.flags do fmt.sbprintln(&sb, flag)
	for width, w in app.widths do fmt.sbprintln(&sb, w, width)
	fmt.sbprintln(&sb, "Date", app.date)
	fmt.sbprintln(&sb, "Sort", app.sort)
	fmt.sbprintln(&sb, "Author", app.author)
	if b, chosen := app.saved_backend.?; chosen do fmt.sbprintln(&sb, "Backend", b)
	for _, t in tunes do fmt.sbprintln(&sb, t, tune_text(t))
	_ = os.write_entire_file(path, sb.buf[:])
}
author_state :: proc(app: ^App, _: int) -> (string, bool) {return author_names[app.author], app.author != .Off}
cycle_author :: proc(app: ^App, _: int) {
	app.author = Author_Mode((int(app.author) + 1) % len(Author_Mode))
	settings_save(app)
}
date_state :: proc(app: ^App, _: int) -> (string, bool) {return date_names[app.date], app.date != .Off}
cycle_date :: proc(app: ^App, _: int) {
	app.date = Date_Mode((int(app.date) + 1) % len(Date_Mode))
	settings_save(app)
}
flag_state :: proc(app: ^App, flag: int) -> (string, bool) {return "", Flag(flag) in app.flags}
// In the log view the order is that of `git log`, whatever the sort mode says.
sort_now :: proc(app: ^App) -> Sort {return .Chronological if app.head_only else app.sort}
sort_state :: proc(app: ^App, _: int) -> (string, bool) {return sort_names[sort_now(app)], true}
view_state :: proc(app: ^App, _: int) -> (string, bool) {return "log" if app.head_only else "all", true}

// Between everything the filter lets through, and what `git log` would show: HEAD and the
// commits it descends from, newest first.
toggle_view :: proc(app: ^App, _: int) {
	app.head_only = !app.head_only
	load(app)
}

// To a parent of the selected commit: the one it continues (0), or what a merge merged (1).
to_parent :: proc(app: ^App, which: int) {
	if len(app.graph.order) == 0 do return
	parents := app.repo.commits[app.graph.order[app.cursor]].parents
	if which < len(parents) do app.cursor = app.repo.commits[parents[which]].row
	else do app.message = "no such parent" if which > 0 else "this commit has no parent here"
}

toggle_sort :: proc(app: ^App, _: int) {
	if app.head_only {
		app.message = "the log view is always by date"
		return
	}
	app.sort = Sort((int(app.sort) + 1) % len(Sort))
	settings_save(app)
	layout(app, selected(app))
}

// Settles how the graph is drawn: the way that was asked for if this terminal can be made to
// do it, and else the best it said it can do.
choose_backend :: proc(app: ^App) {
	app.backends = app.detected
	if wanted, asked := app.wanted.?; asked do app.backends += {wanted}
	if app.no_cell_size {
		// Without the size of a cell in pixels only inline images can be drawn: those are scaled
		// to their cells by the terminal, so that a guess will do.
		app.backends &= {.Unicode, .Iterm}
		if .Iterm in app.backends {
			term_assume_cell(CELL_GUESS)
			app.rows, app.cols, app.cell_w, app.cell_h = term_size()
		}
	}
	// Kitty's way if there is a choice. On Windows inline images go before sixel: the console
	// layer there may claim sixel for itself without the terminal ever getting any.
	preference := [?]Backend{.Kitty, .Iterm, .Sixel, .Unicode} when ODIN_OS == .Windows else [?]Backend{.Kitty, .Sixel, .Iterm, .Unicode}
	app.backend = .Unicode
	#reverse for b in preference do if b in app.detected && b in app.backends do app.backend = b
	if wanted, asked := app.wanted.?; asked && wanted in app.backends do app.backend = wanted
}

// The next choice of the settings popup: the terminal's own, then each way in turn.
cycle_backend :: proc(app: ^App, direction: int) {
	choice := (int(app.wanted.? or_else Backend(-1)) + 1 + direction + len(Backend) + 1) % (len(Backend) + 1) if direction != 0 else 0
	app.wanted = nil if choice == 0 else Backend(choice - 1)
	app.saved_backend = app.wanted
	choose_backend(app)
	// What was made for the other backend is of no use now, and kitty keeps its pictures on screen.
	strings.builder_reset(&app.out)
	forget_images(app, &app.out)
	strings.write_string(&app.out, KITTY_UNPLACE)
	os.write(os.stdout, app.out.buf[:])
}

to_head :: proc(app: ^App, _: int) {
	if app.repo.head >= 0 do app.cursor = app.repo.commits[app.repo.head].row
}

// Puts the hash or the branch of the selected commit on the clipboard (OSC 52).
copy :: proc(app: ^App, branch: int) {
	if len(app.graph.order) == 0 do return
	at := app.graph.order[app.cursor]
	c := app.repo.commits[at]
	text := c.hash
	if branch == 1 {
		text = app.graph.tracks[c.line].name // the line it is on, unless a branch points right here
		labels := app.repo.labels[at] or_else nil
		#reverse for i in labels do if ref := app.repo.refs[i]; ref.kind != .Tag do text = ref.name
	}
	if text == "" {
		app.message = "this commit is on a branch that no longer exists"
		return
	}
	fmt.fprintf(os.stdout, "\e]52;c;%s\e\\", base64.encode(transmute([]byte)text, allocator = context.temp_allocator))
	app.message = fmt.aprintf("copied %s", text)
}

// Lends the terminal to another program. Leaving the screen drops our images from the terminal,
// so they have to be sent again afterwards.
run :: proc(app: ^App, command: ..string) {
	term_run(..command)
	clear(&app.images)
}

STAY :: " -+F"

show_commit :: proc(app: ^App, _: int) {
	if len(app.graph.order) == 0 do return
	// git has `less` leave at once when everything fits on one screen, which here means that a
	// short diff is gone before it was seen. "-+F" at the end takes just that option back.
	less := os.get_env("LESS", context.temp_allocator)
	if !strings.has_suffix(less, STAY) {
		_ = os.set_env("LESS", strings.concatenate({less if less != "" else "-R", STAY}, context.temp_allocator))
	}
	run(app, "git", "show", app.repo.commits[app.graph.order[app.cursor]].hash)
}

edit_filter :: proc(app: ^App, _: int) {
	if !os.exists(app.filter_path) do filter_save(app.filter_path, nil)
	editor := os.get_env("VISUAL", context.temp_allocator)
	if editor == "" do editor = os.get_env("EDITOR", context.temp_allocator)
	// Through a shell, as the editor may be a command with options of its own.
	when ODIN_OS == .Windows {
		run(app, "cmd", "/c", editor if editor != "" else "notepad", app.filter_path)
	} else {
		if editor == "" do editor = "vi"
		run(app, "sh", "-c", strings.concatenate({editor, " \"$1\""}, context.temp_allocator), "sh", app.filter_path)
	}
	load(app)
}

toggle_entry :: proc(app: ^App, _: int) {
	if len(app.entries) == 0 do return
	filter_toggle(&app.rules, app.repo.refs, app.entries[app.entry_cursor])
	saved := filter_save(app.filter_path, app.rules[:])
	load(app)
	if !saved do app.message = "could not write the filter file"
}

selected :: proc(app: ^App) -> string {
	if app.cursor >= len(app.graph.order) do return ""
	return strings.clone(app.repo.commits[app.graph.order[app.cursor]].hash, context.temp_allocator)
}

// Reads the filter and the repository again. All of it lives in the arena, which is emptied first.
load :: proc(app: ^App) {
	keep := selected(app)
	app.message = ""
	free_all(context.allocator)
	app.rules = filter_load(app.filter_path)
	app.loaded_limit = app.limit.? or_else max(int(tune[.First_Commits]), app.grown_limit)
	app.repo = repo_load(app.rules[:], app.loaded_limit, app.head_only)
	app.entries = filter_entries(app.repo.refs)
	app.tabs = filter_tabs(app.entries)
	app.tab = clamp(app.tab, 0, max(len(app.tabs) - 1, 0))
	if len(app.tabs) > 0 {
		tab := app.tabs[app.tab]
		app.entry_cursor = clamp(app.entry_cursor, tab.first, tab.first + tab.count - 1)
	}
	if _, capped := app.limit.?; capped && len(app.repo.commits) == app.loaded_limit {
		app.message = fmt.aprintf("showing the newest %d commits, as asked with -n", app.loaded_limit)
	}
	layout(app, keep)
}

// Builds the graph, and puts the cursor back on the commit it was on, or else on HEAD.
layout :: proc(app: ^App, keep: string) {
	app.graph = graph_build(app.repo.commits, app.repo.tips, sort_now(app), .Main_Lane in app.flags)
	app.cursor = 0
	if app.repo.head >= 0 do app.cursor = app.repo.commits[app.repo.head].row
	for c in app.repo.commits do if c.hash == keep do app.cursor = c.row
	app.top = app.cursor - app.rows / 2
}

main :: proc() {
	app := new(App)
	app.flags, app.date, app.author = {.Hash}, .Smart, .Both
	tune_reset()
	app.widths = {.Hash_Width = 8, .Names_Width = 16}
	app.out = strings.builder_make()
	app.images = make(map[u64]u32)
	app.sixels = make(map[u64]string)
	printing, offline := !os.is_tty(os.stdout), false
	chosen: Maybe(Backend)
	settings_load(app)

	for i := 1; i < len(os.args); i += 1 {
		switch os.args[i] {
		case "--unicode": chosen = Backend.Unicode
		case "--kitty":   chosen = Backend.Kitty
		case "--sixel":   chosen = Backend.Sixel
		case "--iterm":   chosen = Backend.Iterm
		case "--print":   printing = true
		case "--install", "--uninstall":
			os.exit(0 if install(os.args[i] == "--uninstall") else 1)
		case "--all": // what this shows anyway; accepted for those used to "git log --graph --all"
		case "--offline": offline = true
		case "--date-order": app.sort = .Chronological
		case "--mode=log": app.head_only = true
		case "--mode=all": app.head_only = false
		case "-n":
			i += 1
			if i < len(os.args) do if n, ok := strconv.parse_int(os.args[i]); ok do app.limit = n
		case:
			fmt.print(USAGE)
			os.exit(0 if os.args[i] == "--help" else 2)
		}
	}

	git_dir, in_repo := git("rev-parse", "--path-format=absolute", "--git-common-dir")
	if !in_repo {
		fmt.eprintln("git-cli-graph: not inside a git repository")
		os.exit(1)
	}
	app.filter_path = strings.concatenate({git_dir, "/", FILTER_FILE})
	adopt(app.filter_path)

	_ = virtual.arena_init_growing(&app.arena)
	context.allocator = virtual.arena_allocator(&app.arena)

	if printing {
		app.backend, app.cols = .Unicode, max(int) / 2
		if app.limit == nil do app.limit = PRINT_ALL // nobody scrolls here to ask for more
		load(app)
		print(app)
		return
	}

	term_enter()
	defer term_leave()
	app.graph_z = graph_z()
	base, graphics, sixel := term_ask()
	app.bg = base.? or_else Color{}
	app.rows, app.cols, app.cell_w, app.cell_h = term_size()
	// Pictures where the terminal says it can draw them, unless told otherwise.
	app.detected = {.Unicode}
	if graphics do app.detected += {.Kitty}
	if sixel do app.detected += {.Sixel}
	if iterm_supported() do app.detected += {.Iterm}
	app.no_cell_size = app.cell_w == 0
	if forced, is_forced := chosen.?; is_forced do app.wanted = forced
	else do app.wanted = app.saved_backend
	choose_backend(app)
	load(app)

	// Draws when something changed: a key, the size of the terminal, or somebody was looked up.
	// While lookups are under way, look for news more often.
	dirty, shown, looking := true, 0, false
	for !app.quit {
		rows, cols, cell_w, cell_h := term_size()
		if cell_w != app.cell_w || cell_h != app.cell_h {
			strings.builder_reset(&app.out)
			forget_images(app, &app.out)
			os.write(os.stdout, app.out.buf[:])
		}
		dirty |= rows != app.rows || cols != app.cols || cell_w != app.cell_w || cell_h != app.cell_h
		app.rows, app.cols, app.cell_w, app.cell_h = rows, cols, cell_w, cell_h
		busy, found := progress()
		dirty |= found != shown
		shown = found
		if dirty do draw(app)
		dirty = false
		if !looking {
			// Only once the first screen is out: being there quickly comes before faces.
			people_start(&app.repo, offline)
			looking, dirty = true, true
			continue
		}
		free_all(context.temp_allocator)

		busy, found = progress() // drawing may just have asked for things, and they may be there already
		key := term_key(0 if found != shown else 30 if busy else 250)
		if key == 0 do continue
		dirty = true
		app.message = ""
		for b in bindings(app) {
			if strings.contains_rune(b.keys, key) {
				b.action(app, b.arg)
				break
			}
		}
		grow(app)
	}
}

// History is loaded a stretch at a time: being there at once matters more than having it all.
// Close to the end of what is loaded, twice as much is fetched, and the view stays where it is.
GROW_WITHIN :: 200 // rows from the end
PRINT_ALL   :: 10_000_000 // commits: all of them, for --print

grow :: proc(app: ^App) {
	loaded := len(app.repo.commits)
	if app.limit != nil || loaded < app.loaded_limit || app.cursor < loaded - GROW_WITHIN do return
	if app.popup || app.settings || app.overview != nil do return
	from_top := app.cursor - app.top
	app.grown_limit = 2 * app.loaded_limit
	load(app)
	app.top = app.cursor - from_top
}
