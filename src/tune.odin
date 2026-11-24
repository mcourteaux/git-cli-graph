package gkg

import "core:fmt"
import "core:strings"

// The things one can tune in the settings popup: numbers with a range, kept in the settings
// file by their name. `tune` holds what they are now.

Tune :: enum {
	Row_Shade,
	Selected_Shade,
	Glow,
	Glow_Reach,
	Remote_Fade,
	Lane_Width,
	People,
	Wheel_Step,
	First_Commits,
}

Tune_Info :: struct {
	label:                 string,
	low, high, step, usual: f32,
	pictures:              bool, // changing it changes the pictures of the graph: they are made anew
	pixels_only:           bool, // means nothing when the graph is drawn in characters
}

tunes := [Tune]Tune_Info {
	.Row_Shade      = {"Shading of rows", 0, 0.6, 0.02, 0.14, false, false},
	.Selected_Shade = {"Shading of the selected row", 0.1, 1, 0.02, 0.42, false, false},
	.Glow           = {"Glow of main and dev", 0, 1, 0.05, 0.5, true, false},
	.Glow_Reach     = {"Reach of the glow, in cells", 0, 1, 0.02, 0.42, true, true},
	.Remote_Fade    = {"Solidity of a remote's name", 0.2, 1, 0.05, 0.45, false, false},
	.Lane_Width     = {"Graph column width, in cells", 0.5, 2, 0.05, 1, true, true},
	.People         = {"Pictures per commit", 1, 6, 1, 3, false, false},
	.Wheel_Step     = {"Rows per step of the wheel", 1, 10, 1, 3, false, false},
	.First_Commits  = {"Commits to load at first", 500, 50000, 500, 1000, false, false},
}

tune: [Tune]f32

// The glow of a cell of the unicode graph, which is a background and so has to be fainter than
// a halo of pixels.
CELL_GLOW :: 0.4

tune_reset :: proc() {
	for info, t in tunes do tune[t] = info.usual
}

// A value as it is shown and saved: whole numbers without a fraction.
tune_text :: proc(t: Tune) -> string {
	return fmt.tprintf("%d", int(tune[t])) if tunes[t].step >= 1 else fmt.tprintf("%.2f", tune[t])
}

SETTINGS_WIDTH :: 58
SETTINGS_BAR   :: 16 // cells of the bar that shows where a value is in its range

// The rows of the settings popup: how the graph is drawn, with unicode which characters to
// use, and then the numbers that mean something for the way the graph is drawn right now.
ROW_BACKEND :: -1
ROW_LINES   :: -2

settings_rows :: proc(app: ^App) -> []int {
	rows := make([dynamic]int, context.temp_allocator)
	append(&rows, ROW_BACKEND)
	if app.backend == .Unicode do append(&rows, ROW_LINES)
	for info, t in tunes do if !(info.pixels_only && app.backend == .Unicode) do append(&rows, int(t))
	return rows[:]
}

// The inside of the settings popup on the screen.
settings_place :: proc(app: ^App) -> (left, top, width, height: int, ok: bool) {
	width, height = min(app.cols - 4, SETTINGS_WIDTH), len(settings_rows(app))
	left, top = (app.cols - width) / 2 + 1, (app.rows - 1 - height) / 2 + 1
	return left, top, width, height, width >= 30 && app.rows >= height + 4
}

draw_settings :: proc(app: ^App, sb: ^strings.Builder) {
	left, top, width, height, ok := settings_place(app)
	if !ok do return
	frame(sb, left, top - 1, top + height, width)
	app.settings_cursor = min(app.settings_cursor, height - 1) // rows come and go with the backend
	for row, y in settings_rows(app) {
		line(sb, top + y, left)
		room := width
		if y == app.settings_cursor do strings.write_string(sb, "\e[7m")
		put(sb, &room, " ")
		label_width := width - SETTINGS_BAR - 12
		switch row {
		case ROW_BACKEND:
			// The terminal's own choice, or one that is asked for.
			put(sb, &room, "Graph drawn with", label_width)
			choice := "automatic:"
			if wanted, asked := app.wanted.?; asked do choice = "" if wanted == app.backend else fmt.tprintf("no %s here:", backend_names[wanted])
			put(sb, &room, fmt.tprintf("%s %s", choice, backend_names[app.backend]), room - 1)
		case ROW_LINES:
			put(sb, &room, "Lines drawn with", label_width)
			put(sb, &room, " box drawing characters" if .Plain_Lines in app.flags else " branch glyphs (Nerd Font)", room - 1)
		case:
			t := Tune(row)
			info := tunes[t]
			put(sb, &room, info.label, label_width)
			put(sb, &room, "", 8 - len(tune_text(t)))
			put(sb, &room, tune_text(t))
			put(sb, &room, "  ")
			filled := int((tune[t] - info.low) / (info.high - info.low) * SETTINGS_BAR + 0.5)
			for i in 0 ..< SETTINGS_BAR do put(sb, &room, "█" if i < filled else "░")
		}
		put(sb, &room, "", room)
		edge(sb, "│")
	}
}
