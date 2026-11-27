package gcg

import "core:fmt"
import "core:os"
import "core:strings"
import "core:unicode"
import "core:unicode/utf8"

RESET     :: "\e[0m"
PLAIN     :: "\e[22;23;39m" // normal weight, upright, default colour: the row's background stays
BOLD      :: "\e[1m"
DIM       :: "\e[2m"
ITALIC    :: "\e[3m"
CLEAR_EOL :: "\e[K"

POPUP_BG   :: Color{38, 40, 52}
POPUP_FG   :: Color{222, 224, 232}
POPUP_EDGE :: Color{128, 134, 160}
PERSON_WIDTH :: 2

fg :: proc(sb: ^strings.Builder, c: Color) {fmt.sbprintf(sb, "\e[38;2;%d;%d;%dm", c.r, c.g, c.b)}
bg :: proc(sb: ^strings.Builder, c: Color) {fmt.sbprintf(sb, "\e[48;2;%d;%d;%dm", c.r, c.g, c.b)}

// Writes text into what is left of a line: at most `width` cells of it, padded to that when
// `width` is given. `room` keeps track of the cells that remain.
put :: proc(sb: ^strings.Builder, room: ^int, text: string, width := -1) {
	limit := room^ if width < 0 else min(width, room^)
	used := 0
	for r in text {
		w := unicode.normalized_east_asian_width(r)
		if used + w > limit do break
		strings.write_rune(sb, r)
		used += w
	}
	for width >= 0 && used < limit {
		strings.write_byte(sb, ' ')
		used += 1
	}
	room^ -= used
}

link :: proc(sb: ^strings.Builder, room: ^int, url, text: string, width := -1) {
	if url != "" do fmt.sbprintf(sb, "\e]8;;%s\e\\", url)
	put(sb, room, text, width)
	if url != "" do strings.write_string(sb, "\e]8;;\e\\")
}

// Two cells for a person, linked to where they are online: their picture, round, where pictures
// can be drawn and there is one, else the icon of the forge.
draw_person :: proc(app: ^App, sb: ^strings.Builder, room: ^int, a: Author, y: int, behind: Color) {
	person := person_behind(&app.repo, a)
	url := author_url(&app.repo, a, person.login)
	icon := app.repo.forge.icon if app.repo.forge != nil else ""
	if _, tool := assistant(a.email); tool || strings.has_suffix(a.name, BOT) do icon = ROBOT
	// A picture would show through a popup, so the ones below a popup are left out.
	x, c := app.cols - room^ + 1, app.cover
	covered := y >= c.top && y <= c.bottom && x + PERSON_WIDTH > c.left && x <= c.right
	picture := app.backend != .Unicode && person.pixels != nil && !covered && room^ >= PERSON_WIDTH
	link(sb, room, url, "" if picture else icon, PERSON_WIDTH)
	if picture do draw_picture(app, sb, person, behind)
}

// Shows an image on the `cells` cells before the cursor, which were just written: to kitty
// the order does not matter, but where an image lives in its cells (WezTerm, sixel), writing
// over them afterwards wipes it out. `key` tells images apart; `pixels` may be nil if
// `image_known`. `behind` is the colour of those cells.
image_known :: proc(app: ^App, key: u64, behind: Color) -> bool {
	return key in app.images if app.backend == .Kitty else sixel_key(key, behind) in app.sixels
}
sixel_key :: proc(key: u64, behind: Color) -> u64 {
	return key ~ (u64(behind.r) << 16 | u64(behind.g) << 8 | u64(behind.b)) * 0x9e3779b97f4a7c15
}
image_show :: proc(app: ^App, sb: ^strings.Builder, key: u64, pixels: []u8, w, h, cells, z: int, behind: Color, shown := 0) {
	fmt.sbprintf(sb, "\e[%dD", cells)
	if app.backend != .Kitty {
		// Such an image is blended onto what is behind it, so it is a different image per colour.
		blended := sixel_key(key, behind)
		if !(blended in app.sixels) {
			if app.backend == .Sixel do app.sixels[blended] = sixel_encode(pixels, w, h, behind, app.sixels.allocator)
			else do app.sixels[blended] = iterm_encode(pixels, w, h, (w + app.cell_w - 1) / app.cell_w, behind, app.sixels.allocator) // as wide as it is, not as wide as its room
		}
		strings.write_string(sb, "\e7") // the image moves the cursor: remember where it was
		strings.write_string(sb, app.sixels[blended])
		strings.write_string(sb, "\e8")
	} else {
		kitty_show(sb, &app.images, key, pixels, w, h, z, shown)
	}
	fmt.sbprintf(sb, "\e[%dC", cells)
}

// Puts the picture of a person on the PERSON_WIDTH cells before the cursor, which were just
// written (see `draw_commit` for why in that order), if there is one and pictures can be drawn.
draw_picture :: proc(app: ^App, sb: ^strings.Builder, person: Person, behind: Color) {
	if app.backend == .Unicode || person.pixels == nil do return
	// A picture is known by where its pixels are: they never move.
	key := u64(uintptr(raw_data(person.pixels))) ~ 0x9e3779b97f4a7c15
	w, h := PERSON_WIDTH * app.cell_w, app.cell_h
	pixels: []u8
	if !image_known(app, key, behind) do pixels = round_picture(person.pixels, person.width, person.height, w, h)
	image_show(app, sb, key, pixels, w, h, PERSON_WIDTH, PICTURE_Z, behind)
}

// One commit: its piece of the graph in `graph_cells` cells, then the text on a background in a
// faint shade of the colour of its line.
draw_commit :: proc(app: ^App, sb: ^strings.Builder, row: int, shape: Row_Shape, graph_cells, people: int, selected: bool) {
	repo := &app.repo
	at := app.graph.order[row]
	c := repo.commits[at]
	line := app.graph.tracks[c.line]

	room := graph_cells
	if app.backend != .Unicode {
		if graph_cells > 0 {
			put(sb, &room, "", room)
			key, behind := row_key(shape), app.bg.? or_else Color{}
			w, h := row_width(len(shape.lanes), f32(app.cell_w)), app.cell_h
			pixels: []u8
			if !image_known(app, key, behind) do pixels = rasterize(row_strokes(shape, f32(app.cell_w), f32(app.cell_h)), w, h)
			// Where the graph cannot go below a popup by itself, it ends where the popup begins.
			y, c, visible := row - app.top + 1, app.cover, w
			if app.graph_z == PICTURE_Z && y >= c.top && y <= c.bottom do visible = clamp((c.left - 1) * app.cell_w, 0, w)
			if visible > 0 do image_show(app, sb, key, pixels, w, h, graph_cells, app.graph_z, behind, visible if visible < w else 0)
		}
	} else {
		for cell in unicode_cells(shape, .Plain_Lines not_in app.flags) {
			// The branches everybody looks for glow here too: their cells are faintly lit.
			base, known := app.bg.?
			if known && cell.char != ' ' && is_fixed_color(cell.color) do bg(sb, blend(cell.color, base, tune[.Glow] * CELL_GLOW))
			else do strings.write_string(sb, "\e[49m")
			fg(sb, cell.color)
			strings.write_rune(sb, cell.char)
			room -= 1
		}
	}
	strings.write_string(sb, RESET)
	put(sb, &room, "", room)

	room = app.cols - graph_cells
	row_bg := "\e[49m"
	tint: Color
	if base, tinted := app.bg.?; tinted {
		tint = blend(line.color, base, tune[.Selected_Shade if selected else .Row_Shade])
		row_bg = fmt.tprintf("\e[48;2;%d;%d;%dm", tint.r, tint.g, tint.b)
	}
	strings.write_string(sb, row_bg)
	put(sb, &room, " ")
	if .Hash in app.flags {
		fg(sb, line.color)
		if repo.forge != nil do link(sb, &room, forge_url(repo, repo.forge.commit, "{hash}", c.hash), c.hash, app.widths[.Hash_Width])
		else do put(sb, &room, c.hash, app.widths[.Hash_Width])
		app.edges[.Hash_Width] = app.cols - room + 1
		put(sb, &room, " ")
	}
	strings.write_string(sb, PLAIN)
	if app.date != .Off && len(c.date) == len("2026-11-23 14:05") {
		day, time := c.date[:10], c.date[11:]
		strings.write_string(sb, DIM)
		switch {
		case app.date == .Full:  put(sb, &room, c.date, len(c.date) + 1)
		case day == repo.today:  put(sb, &room, "", len(day) - len(time)); put(sb, &room, time, len(time) + 1)
		case:                    put(sb, &room, day, len(day) + 1)
		}
		strings.write_string(sb, PLAIN)
	}
	if app.author == .Both || app.author == .Icons {
		for slot in 0 ..< people {
			if slot < len(c.authors) do draw_person(app, sb, &room, c.authors[slot], row - app.top + 1, tint)
			else do put(sb, &room, "", PERSON_WIDTH)
		}
		if people > 0 do put(sb, &room, " ")
	}
	if app.author == .Both || app.author == .Names {
		names := min(app.widths[.Names_Width], room)
		room -= names
		for a, i in c.authors {
			if i > 0 do put(sb, &names, ", ")
			put(sb, &names, a.name)
		}
		put(sb, &names, "", names)
		app.edges[.Names_Width] = app.cols - room + 1
		put(sb, &room, " ")
	}

	if .Changes in app.flags {
		// "  4f  +178    -3": files touched, lines added, lines deleted. Empty until git has answered.
		short :: proc(n: int, sign: string) -> string {
			if n == 0 do return ""
			if n >= 1_000_000 do return fmt.tprintf("%s%dM", sign, n / 1_000_000)
			if n >= 10_000 do return fmt.tprintf("%s%dk", sign, n / 1000)
			return fmt.tprintf("%s%d", sign, n)
		}
		right :: proc(sb: ^strings.Builder, room: ^int, text: string, width: int) {
			put(sb, room, "", width - len(text))
			put(sb, room, text, len(text))
		}
		stat := stat_of(c.hash)
		strings.write_string(sb, DIM)
		right(sb, &room, short(stat.files, ""), 4)
		put(sb, &room, "f " if stat.files > 0 else "  ")
		strings.write_string(sb, PLAIN)
		fg(sb, ADDED_COLOR)
		right(sb, &room, short(stat.added, "+"), 5)
		fg(sb, REMOVED_COLOR)
		right(sb, &room, short(stat.deleted, "-"), 6)
		strings.write_string(sb, PLAIN)
		put(sb, &room, " ")
	}

	if at == repo.head && repo.detached do draw_label(sb, &room, row_bg, "", "HEAD", HEAD_COLOR)
	labels := repo.labels[at] or_else nil
	for i in labels {
		ref := repo.refs[i]
		color, _ := branch_style(ref.branch, "")
		switch ref.kind {
		case .Head:   draw_label(sb, &room, row_bg, "", ref.name, color, "◉ " if ref.current else "")
		case .Remote: draw_label(sb, &room, row_bg, ref.name[:len(ref.name) - len(ref.branch) - 1], ref.branch, color)
		case .Tag:    draw_label(sb, &room, row_bg, "", ref.name, TAG_COLOR, "⚑ ")
		}
	}
	message := c.subject
	if type, topic, breaking, rest, ok := conventional(c.subject); ok {
		message = rest
		strings.write_string(sb, BOLD)
		for t in commit_types do if t.name == type do fg(sb, t.color)
		put(sb, &room, type)
		strings.write_string(sb, PLAIN + ITALIC + DIM)
		if topic != "" {
			put(sb, &room, "(")
			put(sb, &room, topic)
			put(sb, &room, ")")
		}
		if breaking {
			strings.write_string(sb, PLAIN + BOLD)
			fg(sb, BREAKING_COLOR)
			put(sb, &room, "!")
		}
		strings.write_string(sb, PLAIN + DIM)
		put(sb, &room, ": ")
		strings.write_string(sb, PLAIN)
	}
	if selected do strings.write_string(sb, BOLD)
	put(sb, &room, message)
	strings.write_string(sb, CLEAR_EOL)
}

// Splits a subject written as "type(topic): message", "type: message" or, for a breaking
// change, with a "!" before the colon. The type is one short word.
conventional :: proc(subject: string) -> (type, topic: string, breaking: bool, message: string, ok: bool) {
	colon := strings.index(subject, ": ")
	if colon <= 0 do return
	type, message = subject[:colon], subject[colon + 2:]
	breaking = strings.has_suffix(type, "!")
	type = strings.trim_suffix(type, "!")
	if strings.has_suffix(type, ")") {
		open := strings.index_byte(type, '(')
		if open <= 0 do return
		type, topic = type[:open], type[open + 1:len(type) - 1]
	}
	if type == "" || len(type) > 16 do return
	for r in type do if !unicode.is_letter(r) && !unicode.is_digit(r) && r != '-' && r != '_' do return
	return type, topic, breaking, message, true
}

// A ref as a pill in the colour of its branch. The remote it lives on, if any, is written
// differently and ends in a colon, so that "origin:x" never looks like a branch called "origin/x".
// `row` is the escape sequence that sets the background of the row again.
draw_label :: proc(sb: ^strings.Builder, room: ^int, row, remote, name: string, color: Color, mark := "") {
	fg(sb, color)
	put(sb, room, PILL_LEFT)
	// Inverse: the colour of the pill is the foreground, the colour of its text the background.
	strings.write_string(sb, "\e[7m")
	bg(sb, blend(REMOTE_TEXT, color, tune[.Remote_Fade])) // as if see-through: part pill, part text
	strings.write_string(sb, BOLD)
	put(sb, room, remote)
	put(sb, room, ":" if remote != "" else "") // not the "/" git writes: that one also separates parts of a name
	strings.write_string(sb, "\e[22m")
	strings.write_string(sb, row)
	put(sb, room, mark)
	put(sb, room, name)
	strings.write_string(sb, "\e[27m")
	put(sb, room, PILL_RIGHT)
	strings.write_string(sb, PLAIN)
	put(sb, room, " ")
}

// The line of shortcuts at the bottom: every key that does more than move around.
draw_bar :: proc(app: ^App, sb: ^strings.Builder) {
	fmt.sbprintf(sb, "\e[%d;1H" + RESET, app.rows)
	room := app.cols
	for b in bindings(app) {
		if b.hint == "" do continue
		text, on := "", true
		if b.state != nil do text, on = b.state(app, b.arg)
		strings.write_string(sb, RESET + BOLD)
		put(sb, &room, b.hint)
		strings.write_string(sb, RESET + "\e[30m")
		bg(sb, BAR_COLOR if on else BAR_OFF)
		put(sb, &room, b.label)
		if text != "" {
			put(sb, &room, ":")
			put(sb, &room, text)
		}
		strings.write_string(sb, RESET)
		put(sb, &room, " ") // a gap without colour keeps the items apart
	}
	strings.write_string(sb, RESET)
	put(sb, &room, app.message, room - 1)
	strings.write_string(sb, CLEAR_EOL)
}

// The outline of a popup. A row of it starts with `line` and ends with `edge(sb, "│")`; `edge`
// also puts the plain popup colours back.
edge :: proc(sb: ^strings.Builder, glyph: string) {
	strings.write_string(sb, RESET)
	bg(sb, POPUP_BG)
	fg(sb, POPUP_EDGE)
	strings.write_string(sb, glyph)
	fg(sb, POPUP_FG)
}
line :: proc(sb: ^strings.Builder, y, x: int) {
	fmt.sbprintf(sb, "\e[%d;%dH", y, x - 1)
	edge(sb, "│")
}
// The rows above and below a popup whose inside starts at column `left` and is `width` wide.
frame :: proc(sb: ^strings.Builder, left, above, below, width: int) {
	horizontal := strings.repeat("─", width, context.temp_allocator)
	for border in ([?]struct {
			y:           int,
			left, right: string,
		}{{above, "╭", "╮"}, {below, "╰", "╯"}}) {
		fmt.sbprintf(sb, "\e[%d;%dH", border.y, left - 1)
		edge(sb, border.left)
		edge(sb, horizontal)
		edge(sb, border.right)
	}
}

// What `git show --stat` says about the selected commit, in a popup that scrolls.
OVERVIEW_WIDTH :: 100
PEOPLE_LINES   :: [?]string{"Author: ", "Co-authored-by: "} // lines of the overview that name somebody
ADDED_COLOR    :: Color{110, 205, 120}
REMOVED_COLOR  :: Color{245, 110, 110}

// Where the inside of the overview is on the screen.
overview_place :: proc(app: ^App) -> (left, top, width, height: int, ok: bool) {
	widest := 40
	for text in app.overview do widest = max(widest, utf8.rune_count(text) + 2 + PERSON_WIDTH + 1)
	width, height = min(app.cols - 4, OVERVIEW_WIDTH, widest), min(app.rows - 4, len(app.overview))
	left, top = (app.cols - width) / 2 + 1, (app.rows - 1 - height) / 2 + 1
	return left, top, width, height, width >= 12 && height >= 1
}

draw_overview :: proc(app: ^App, sb: ^strings.Builder) {
	lines := app.overview
	left, top, width, height, ok := overview_place(app)
	if !ok do return
	app.overview_top = clamp(app.overview_top, 0, len(lines) - height)
	frame(sb, left, top - 1, top + height, width)
	for text, y in lines[app.overview_top:][:height] {
		line(sb, top + y, left)
		room := width
		put(sb, &room, " ")
		// "file | 12 ++++--": the pluses and minuses in colour.
		bar := strings.last_index(text, " | ")
		if strings.has_prefix(text, "commit ") do strings.write_string(sb, BOLD)
		// "Author: Name <address>" and "Co-authored-by: Name <address>": the picture before the name.
		text := text
		for label in PEOPLE_LINES {
			open, close := strings.last_index_byte(text, '<'), strings.last_index_byte(text, '>')
			if !strings.has_prefix(strings.trim_left_space(text), label) || open < 0 || close < open do continue
			name := strings.index(text, label) + len(label)
			put(sb, &room, text[:name])
			if app.backend != .Unicode && room >= PERSON_WIDTH + 1 {
				put(sb, &room, "", PERSON_WIDTH)
				draw_picture(app, sb, person_behind(&app.repo, {strings.trim_space(text[name:open]), text[open + 1:close]}), POPUP_BG)
				put(sb, &room, " ")
			}
			text, bar = text[name:], -1
		}
		put(sb, &room, text[:bar] if bar >= 0 else text)
		for r in (text[bar:] if bar >= 0 else "") {
			if r == '+' do fg(sb, ADDED_COLOR)
			if r == '-' do fg(sb, REMOVED_COLOR)
			put(sb, &room, utf8.runes_to_string({r}, context.temp_allocator))
		}
		put(sb, &room, "", room)
		edge(sb, "│")
	}
}

// Where the popup is on the screen: its top left cell (the row of tabs), its width, the number
// of entry rows (which start two rows below the tabs), and the first tab that is shown.
Popup_Place :: struct {
	left, top, width, height, first_tab: int,
}

popup_place :: proc(app: ^App) -> (p: Popup_Place, ok: bool) {
	if len(app.tabs) == 0 do return
	tallest := 0
	for t in app.tabs do tallest = max(tallest, t.count) // one size for all tabs: no jumping around
	p.width, p.height = min(app.cols - 4, 64), min(app.rows - 6, tallest) // leaves room for the outline
	p.left, p.top = (app.cols - p.width) / 2 + 1, (app.rows - p.height - 3) / 2 + 1
	// The tabs start at the first one that still leaves the current one in view.
	p.first_tab = app.tab
	needed := len(app.tabs[app.tab].label) + 3
	for p.first_tab > 0 && needed + len(app.tabs[p.first_tab - 1].label) + 2 <= p.width {
		p.first_tab -= 1
		needed += len(app.tabs[p.first_tab].label) + 2
	}
	return p, p.width >= 12 && p.height >= 1
}

// One tab of the ref tree, with a mark per entry: shown, hidden, or some of each.
draw_popup :: proc(app: ^App, sb: ^strings.Builder) {
	marks := [?]string{"[x] ", "[ ] ", "[~] "}
	place, ok := popup_place(app)
	if !ok do return
	tab := app.tabs[app.tab]
	left, top, width, height, from := place.left, place.top, place.width, place.height, place.first_tab
	app.entry_top = clamp(app.entry_top, app.entry_cursor - height + 1, app.entry_cursor)
	app.entry_top = clamp(app.entry_top, tab.first, max(tab.first + tab.count - height, tab.first))

	frame(sb, left, top - 1, top + height + 3, width)

	line(sb, top, left)
	room := width
	put(sb, &room, " ")
	for t, i in app.tabs[from:] {
		if t.kind == .Remote do fg(sb, REMOTE_COLOR)
		if from + i == app.tab do strings.write_string(sb, BOLD + "\e[7m")
		put(sb, &room, " ")
		put(sb, &room, t.label)
		put(sb, &room, " ")
		strings.write_string(sb, "\e[22;27m")
		fg(sb, POPUP_FG)
	}
	put(sb, &room, "", room)
	edge(sb, "│")

	for y in 0 ..= height + 1 {
		line(sb, top + 1 + y, left)
		room = width
		at := app.entry_top + y - 1
		if y == 0 || y > height || at >= tab.first + tab.count {
			put(sb, &room, "", room)
			edge(sb, "│")
			continue
		}
		e := app.entries[at]
		hidden, total := entry_state(app.repo.refs, e)
		if at == app.entry_cursor do strings.write_string(sb, "\e[7m")
		put(sb, &room, "", 2 + 2 * e.depth)
		put(sb, &room, marks[0 if hidden == 0 else 1 if hidden == total else 2])
		switch {
		case e.kind == .Tag:
			fg(sb, TAG_COLOR)
		case e.ref >= 0:
			color, _ := branch_style(app.repo.refs[e.ref].branch, "")
			fg(sb, color)
		case e.kind == .Remote && e.depth == 0:
			fg(sb, REMOTE_COLOR)
			strings.write_string(sb, BOLD)
		}
		put(sb, &room, e.label)
		put(sb, &room, "/" if e.ref < 0 else "")
		put(sb, &room, "", room)
		edge(sb, "│")
	}
}

// Drops every image that was made, here and in the terminal: they are made for one cell size.
forget_images :: proc(app: ^App, sb: ^strings.Builder) {
	strings.write_string(sb, KITTY_FORGET)
	clear(&app.images)
	for _, encoded in app.sixels do delete(encoded, app.sixels.allocator)
	clear(&app.sixels)
}

// How many people of a commit get a place: none when there is neither a picture nor a link to show.
people_shown :: proc(app: ^App, row: int) -> int {
	if app.backend == .Unicode && app.repo.forge == nil do return 0
	return min(len(app.repo.commits[app.graph.order[row]].authors), int(tune[.People]))
}

draw :: proc(app: ^App) {
	sb := &app.out
	strings.builder_reset(sb)
	strings.write_string(sb, "\e[?2026h") // one atomic screen update
	if len(app.images) > MAX_IMAGES || len(app.sixels) > MAX_IMAGES do forget_images(app, sb)
	if app.backend == .Kitty do kitty_frame(sb)

	body := app.rows - 1
	count := len(app.graph.order)
	app.edges = {}

	// The cells a popup takes, outline included.
	app.cover = {}
	if left, top, width, height, ok := overview_place(app); ok && app.overview != nil {
		app.cover = {left - 1, top - 1, left + width, top + height}
	} else if p, shown := popup_place(app); shown && app.popup {
		app.cover = {p.left - 1, p.top - 1, p.left + p.width, p.top + p.height + 3}
	} else if x, y, w, h, fits := settings_place(app); fits && app.settings {
		app.cover = {x - 1, y - 1, x + w, y + h}
	}
	app.top = clamp(app.top, app.cursor - body + 1, app.cursor)
	app.top = clamp(app.top, 0, max(count - body, 0))

	// The graph is as wide as the widest row in view.
	// So is the room for people: one place each for as many as the busiest commit in view has.
	shapes := make([]Row_Shape, max(body, 0), context.temp_allocator)
	lanes, people := 0, 0
	for &s, y in shapes do if app.top + y < count {
		s = row_shape(&app.graph, app.top + y)
		lanes = max(lanes, len(s.lanes))
		people = max(people, people_shown(app, app.top + y))
	}
	graph_cells := lanes * 2
	if app.backend != .Unicode && lanes > 0 do graph_cells = (row_width(lanes, f32(app.cell_w)) + app.cell_w - 1) / app.cell_w

	for s, y in shapes {
		fmt.sbprintf(sb, "\e[%d;1H" + RESET, y + 1)
		if app.top + y < count do draw_commit(app, sb, app.top + y, s, graph_cells, people, app.top + y == app.cursor)
		else do strings.write_string(sb, CLEAR_EOL)
	}
	draw_bar(app, sb)
	if app.popup do draw_popup(app, sb)
	if app.overview != nil do draw_overview(app, sb)
	if app.settings do draw_settings(app, sb)
	strings.write_string(sb, RESET + "\e[?2026l")
	os.write(os.stdout, sb.buf[:])
}

// The whole graph on standard output, for pipes and pagers.
print :: proc(app: ^App) {
	sb := &app.out
	for row in 0 ..< len(app.graph.order) {
		shape := row_shape(&app.graph, row)
		draw_commit(app, sb, row, shape, 2 * len(shape.lanes), people_shown(app, row), false)
		strings.write_string(sb, RESET + "\n")
		if len(sb.buf) > 1 << 16 || row == len(app.graph.order) - 1 {
			os.write(os.stdout, sb.buf[:])
			strings.builder_reset(sb)
			free_all(context.temp_allocator)
		}
	}
}
