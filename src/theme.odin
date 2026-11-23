package gkg

import "core:hash"

Color :: [3]u8

GOLD   :: Color{255, 196, 37}
SILVER :: Color{196, 202, 214}

// Branches everybody has to find at a glance: a fixed colour, and first pick of history and columns.
Fixed_Branch :: struct {
	name:  string,
	color: Color,
	rank:  int,
}
fixed_branches := [?]Fixed_Branch {
	{"main", GOLD, 0},
	{"master", GOLD, 0},
	{"dev", SILVER, 1},
	{"develop", SILVER, 1},
	{"development", SILVER, 1},
}
RANK_OTHER :: 2

// Every other branch gets a colour from its name, so it is the same on every run and every machine.
palette := [?]Color {
	{240, 98, 98},
	{96, 200, 112},
	{72, 196, 224},
	{108, 148, 255},
	{178, 132, 255},
	{240, 112, 200},
	{56, 190, 160},
	{255, 138, 76},
	{160, 208, 72},
}

// "type(topic): message" subjects get their type in a colour; a type not listed here is just bold.
Commit_Type :: struct {
	name:  string,
	color: Color,
}
commit_types := [?]Commit_Type {
	{"feat", {110, 205, 120}},
	{"fix", {245, 110, 110}},
	{"perf", {255, 160, 80}},
	{"refactor", {185, 145, 255}},
	{"docs", {110, 165, 255}},
	{"test", {70, 200, 185}},
	{"style", {235, 130, 210}},
	{"build", {150, 155, 168}},
	{"ci", {150, 155, 168}},
	{"chore", {150, 155, 168}},
	{"revert", {150, 155, 168}},
}
BREAKING_COLOR :: Color{255, 70, 70} // the "!" of a breaking change

REMOTE_COLOR :: Color{90, 120, 200} // remotes in the filter
// The "origin/" part of a label: bold text that lets the colour of its pill shine through.
REMOTE_TEXT    :: Color{0, 0, 0}
REMOTE_OPACITY :: 0.45
TAG_COLOR    :: Color{120, 124, 134}
HEAD_COLOR   :: Color{224, 72, 72}
BAR_COLOR    :: Color{56, 178, 188}
BAR_OFF      :: Color{110, 114, 122}

ROBOT      :: "\U000f06a9" // Nerd Font: shown for coding assistants and bots that have no picture
PILL_LEFT  :: "\ue0b6" // Powerline half circles: kitty draws them itself, elsewhere a Nerd Font does
PILL_RIGHT :: "\ue0b4"
NODE       :: '●'
NODE_MERGE :: '○'

// The branch drawing glyphs of Nerd Fonts, U+F5D0 and on. Lines, and where a run that comes
// in from the left or from the right ends: bending up, bending down, or both.
BRANCH_ACROSS :: '\uf5d0'
BRANCH_DOWN   :: '\uf5d1'
branch_bends := [2][3]rune{{'\uf5d9', '\uf5d7', '\uf5df'}, {'\uf5d8', '\uf5d6', '\uf5dc'}} // a corner
branch_joins := [2][3]rune{{'\uf5dd', '\uf5de', '\uf5df'}, {'\uf5da', '\uf5db', '\uf5dc'}} // into a line that goes on
branch_bends_across := [2][3]rune{{'\uf5e3', '\uf5e0', '\uf5d0'}, {'\uf5e4', '\uf5e1', '\uf5d0'}} // while another run goes on across
// A commit by the lines that run into it (up = 1, down = 2, left = 4, right = 8); the next
// glyph is the same for a merge, hollow.
branch_commits := [16]rune {
	'\uf5ee', '\uf5f8', '\uf5f6', '\uf5fa', '\uf5f2', '\uf602', '\uf5fe', '\uf606',
	'\uf5f0', '\uf600', '\uf5fc', '\uf604', '\uf5f4', '\uf60a', '\uf608', '\uf60c',
}

CELL_GLOW :: 0.2 // how much of its colour a cell of the unicode graph gets as background when it glows

// Box drawing by the arms a cell has: up = 1, down = 2, left = 4, right = 8.
box := [16]rune{' ', '╵', '╷', '│', '╴', '╯', '╮', '┤', '╶', '╰', '╭', '├', '─', '┴', '┬', '┼'}

// The fixed branches are told apart from the rest by their colour alone.
is_fixed_color :: proc(c: Color) -> bool {
	for f in fixed_branches do if f.color == c do return true
	return false
}

branch_style :: proc(name, seed: string) -> (Color, int) {
	for f in fixed_branches do if f.name == name do return f.color, f.rank
	key := name if name != "" else seed
	return palette[hash.fnv32a(transmute([]byte)key) % len(palette)], RANK_OTHER
}

blend :: proc(a, b: Color, t: f32) -> (c: Color) {
	for i in 0 ..< 3 do c[i] = u8(f32(a[i]) * t + f32(b[i]) * (1 - t))
	return
}
