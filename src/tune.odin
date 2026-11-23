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
	Commits,
}

Tune_Info :: struct {
	label:                 string,
	low, high, step, usual: f32,
	pictures:              bool, // changing it changes the pictures of the graph: they are made anew
}

tunes := [Tune]Tune_Info {
	.Row_Shade      = {"Shading of rows", 0, 0.6, 0.02, 0.14, false},
	.Selected_Shade = {"Shading of the selected row", 0.1, 1, 0.02, 0.42, false},
	.Glow           = {"Glow of main and dev", 0, 1, 0.05, 0.5, true},
	.Glow_Reach     = {"Reach of the glow, in cells", 0, 1, 0.02, 0.42, true},
	.Remote_Fade    = {"Solidity of a remote's name", 0.2, 1, 0.05, 0.45, false},
	.Lane_Width     = {"Graph column width, in cells", 0.5, 2, 0.05, 1, true},
	.People         = {"Pictures per commit", 1, 6, 1, 3, false},
	.Wheel_Step     = {"Rows per step of the wheel", 1, 10, 1, 3, false},
	.Commits        = {"Commits to load", 1000, 200000, 1000, 20000, false},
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

// The inside of the settings popup on the screen.
settings_place :: proc(app: ^App) -> (left, top, width, height: int, ok: bool) {
	width, height = min(app.cols - 4, SETTINGS_WIDTH), len(Tune) + 1
	left, top = (app.cols - width) / 2 + 1, (app.rows - 1 - height) / 2 + 1
	return left, top, width, height, width >= 30 && app.rows >= height + 4
}

draw_settings :: proc(app: ^App, sb: ^strings.Builder) {
	left, top, width, _, ok := settings_place(app)
	if !ok do return
	frame(sb, left, top - 1, top + len(Tune) + 1, width)

	// How the graph is drawn: the terminal's own choice, or one that is asked for.
	line(sb, top, left)
	room := width
	if app.settings_cursor == 0 do strings.write_string(sb, "\e[7m")
	put(sb, &room, " ")
	put(sb, &room, "Graph drawn with", width - SETTINGS_BAR - 12)
	choice := "automatic:"
	if wanted, asked := app.wanted.?; asked do choice = "" if wanted == app.backend else fmt.tprintf("no %s here:", backend_names[wanted])
	put(sb, &room, fmt.tprintf("%s %s", choice, backend_names[app.backend]), room - 1)
	put(sb, &room, "", room)
	edge(sb, "│")

	for info, t in tunes {
		line(sb, top + 1 + int(t), left)
		room = width
		if int(t) + 1 == app.settings_cursor do strings.write_string(sb, "\e[7m")
		put(sb, &room, " ")
		put(sb, &room, info.label, width - SETTINGS_BAR - 12)
		put(sb, &room, "", 8 - len(tune_text(t)))
		put(sb, &room, tune_text(t))
		put(sb, &room, "  ")
		filled := int((tune[t] - info.low) / (info.high - info.low) * SETTINGS_BAR + 0.5)
		for i in 0 ..< SETTINGS_BAR do put(sb, &room, "█" if i < filled else "░")
		put(sb, &room, "", room)
		edge(sb, "│")
	}
}
