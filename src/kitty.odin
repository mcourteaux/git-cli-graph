package gkg

import "core:encoding/base64"
import "core:fmt"
import "core:hash"
import "core:math/linalg"
import "core:os"
import "core:strings"

// The graph as pixels, through the kitty graphics protocol. Every row is a small image of its
// own; rows that look alike share one, so an image is sent once and afterwards only placed.
// With pixels a column needs one cell instead of two.

GRAPH_Z       :: -1073741825 // below text, and below cells that have a background colour
PICTURE_Z     :: -1 // below text, above the background of its row
PICTURE_MARGIN :: 1 // pixels kept free around a picture
MAX_IMAGES    :: 4096
KITTY_FORGET  :: "\e_Ga=d,d=A,q=2\e\\" // drop all images
KITTY_UNPLACE :: "\e_Ga=d,d=a,q=2\e\\" // take all images off the screen, but keep them

// Terminals, by an environment variable and a part of its value, that put an image at GRAPH_Z
// below the default background too, where it cannot be seen. There the graph goes just below
// the text, like pictures, and is cut off where a popup begins.
above_background := [?][2]string{{"TERM_PROGRAM", "rio"}}

graph_z :: proc() -> int {
	for t in above_background {
		if value, found := os.lookup_env(t[0], context.temp_allocator); found && strings.contains(value, t[1]) do return PICTURE_Z
	}
	return GRAPH_Z
}

// Counts the images shown in the frame that is being drawn; `kitty_frame` starts a new one.
@(private = "file")
placements: int

// Takes all images off the screen, to draw the next frame.
kitty_frame :: proc(sb: ^strings.Builder) {
	strings.write_string(sb, KITTY_UNPLACE)
	placements = 0
}

Stroke_Kind :: enum {
	Segment, // from a to b
	Arc,     // quarter circle around a with radius r, in the quadrant b points into
	Ring,    // circle around a with radius r
	Disc,    // filled circle around a with radius r
}
Stroke :: struct {
	kind:  Stroke_Kind,
	a, b:  [2]f32,
	r:     f32,
	half:  f32, // half the line width
	color: Color,
	erase: bool, // cut a gap instead of drawing
	glow:  f32, // > 0: not the stroke itself but a halo that fades out over this distance
}

// A lane has half a column on either side of its line, which a glow that reaches further does
// not fit in: the picture of a row gets this much extra on its left and on its right, so that
// the glow of an outermost line is not cut off. In pixels, for a cell that wide.
glow_margin :: proc(cell_w: f32) -> f32 {
	return max(tune[.Glow_Reach] - tune[.Lane_Width] / 2, 0) * cell_w if tune[.Glow] > 0 else 0
}

// The width in pixels of the picture of a row that uses so many lanes.
row_width :: proc(lanes: int, cell_w: f32) -> int {
	return int(f32(lanes) * cell_w * tune[.Lane_Width] + 2 * glow_margin(cell_w) + 0.5)
}

// The drawing of one row, for a cell of w x h pixels.
row_strokes :: proc(s: Row_Shape, w, h: f32) -> []Stroke {
	pitch, mid := w * tune[.Lane_Width], h / 2
	half := max(w * 0.09, 0.8)
	bend := min(pitch, mid)
	gap := half + max(w * 0.12, 1)
	dot := min(pitch, h) * 0.34
	x :: proc(col: int, pitch: f32) -> f32 {return (f32(col) + 0.5) * pitch}

	strokes := make([dynamic]Stroke, context.temp_allocator)
	for lane, col in s.lanes {
		// A lane that begins or ends in a bend leaves the first stretch to the bend.
		from_up, from_down := mid, mid
		for t in s.turns do if t.col == col {
			if t.down && !lane.up do from_down = mid + bend
			if !t.down && !lane.down do from_up = mid - bend
		}
		upper := Stroke{kind = .Segment, a = {x(col, pitch), -half}, b = {x(col, pitch), from_up}, half = half, color = lane.up_color}
		lower := Stroke{kind = .Segment, a = {x(col, pitch), from_down}, b = {x(col, pitch), h + half}, half = half, color = lane.down_color}
		if lane.up && lane.down && lane.up_color == lane.down_color {
			upper.b = lower.b // one line passing through: one stroke, so that its halo is even
			append(&strokes, upper)
		} else {
			if lane.up do append(&strokes, upper)
			if lane.down do append(&strokes, lower)
		}
	}
	for t in s.turns {
		side: f32 = 1 if t.col > s.node else -1
		sink: f32 = 1 if t.down else -1
		corner := x(t.col, pitch) - side * bend
		run := Stroke{kind = .Segment, a = {x(s.node, pitch), mid}, b = {corner, mid}, half = half, color = t.color}
		bridge := run
		bridge.a.x, bridge.half, bridge.erase = x(s.node, pitch) + side * pitch / 2, gap, true
		if (corner - bridge.a.x) * side > 0 do append(&strokes, bridge) // lines it crosses get a gap
		append(&strokes, run)
		append(&strokes, Stroke{kind = .Arc, a = {corner, mid + sink * bend}, b = {side, -sink}, r = bend, half = half, color = t.color})
	}
	center := [2]f32{x(s.node, pitch), mid}
	append(&strokes, Stroke{kind = .Disc, a = center, r = dot + gap - half, erase = true})
	if s.merge do append(&strokes, Stroke{kind = .Ring, a = center, r = dot - half, half = half, color = s.color})
	else do append(&strokes, Stroke{kind = .Disc, a = center, r = dot, color = s.color})

	// Everything moves over by the margin that leaves room for the glow left of the first lane.
	margin := glow_margin(w)
	for &stroke in strokes {
		stroke.a.x += margin
		if stroke.kind == .Segment do stroke.b.x += margin
	}

	// The branches everybody looks for glow: each of their strokes also casts a halo.
	for stroke in strokes[:] do if !stroke.erase && is_fixed_color(stroke.color) {
		halo := stroke
		halo.glow = w * tune[.Glow_Reach]
		// A commit glows as far as its line does, not from its rim on: its picture ends at the
		// top and bottom of its row, where a wider halo would be cut off.
		if halo.kind == .Disc || halo.kind == .Ring do halo.kind, halo.r, halo.half = .Disc, half, 0
		append(&strokes, halo)
	}
	return strokes[:]
}

distance :: proc(s: Stroke, p: [2]f32) -> f32 {
	switch s.kind {
	case .Segment:
		ab := s.b - s.a
		t := clamp(linalg.dot(p - s.a, ab) / max(linalg.dot(ab, ab), 1e-6), 0, 1)
		return linalg.length(p - s.a - ab * t)
	case .Arc:
		rel := p - s.a
		if rel.x * s.b.x < -0.5 || rel.y * s.b.y < -0.5 do return max(f32)
		return abs(linalg.length(rel) - s.r)
	case .Ring:
		return abs(linalg.length(p - s.a) - s.r)
	case .Disc:
		return linalg.length(p - s.a) - s.r
	}
	return max(f32)
}

// Anti-aliased RGBA (not premultiplied) by coverage from the distance to each stroke. The halos
// form one layer below all the rest, in which overlapping halos do not add up: a pixel takes
// the strongest one. That keeps the glow even where strokes meet.
rasterize :: proc(strokes: []Stroke, w, h: int) -> []u8 {
	pixels := make([]u8, w * h * 4, context.temp_allocator)
	glow := make([]f32, w * h, context.temp_allocator)
	glow_color := make([]Color, w * h, context.temp_allocator)
	for s in strokes {
		for y in 0 ..< h do for x in 0 ..< w {
			at := y * w + x
			away := distance(s, {f32(x) + 0.5, f32(y) + 0.5}) - s.half
			if s.glow > 0 {
				fade := 1 - clamp(away / s.glow, 0, 1)
				if strength := tune[.Glow] * fade * fade; strength > glow[at] do glow[at], glow_color[at] = strength, s.color
				continue
			}
			cover := clamp(0.5 - away, 0, 1)
			if cover == 0 do continue
			px := pixels[at * 4:][:4]
			below := f32(px[3]) / 255 * (1 - cover)
			alpha := below if s.erase else below + cover
			if !s.erase do for i in 0 ..< 3 do px[i] = u8((f32(s.color[i]) * cover + f32(px[i]) * below) / alpha)
			px[3] = u8(alpha * 255)
		}
	}
	for strength, at in glow {
		if strength == 0 do continue
		px := pixels[at * 4:][:4]
		above := f32(px[3]) / 255
		below := strength * (1 - above)
		for i in 0 ..< 3 do px[i] = u8((f32(px[i]) * above + f32(glow_color[at][i]) * below) / (above + below))
		px[3] = u8((above + below) * 255)
	}
	return pixels
}

// A picture as a disc in a box of w x h pixels, with a pixel to spare on every side so that
// neighbours never touch.
round_picture :: proc(pixels: []u8, pw, ph, w, h: int) -> []u8 {
	out := make([]u8, w * h * 4, context.temp_allocator)
	d := min(w, h) - 2 * PICTURE_MARGIN
	if d < 2 do return out
	left, top := (w - d) / 2, (h - d) / 2
	for y in 0 ..< d do for x in 0 ..< d {
		// The average of the pixels of the picture that land on this one.
		x0, y0 := x * pw / d, y * ph / d
		x1, y1 := max((x + 1) * pw / d, x0 + 1), max((y + 1) * ph / d, y0 + 1)
		sum: [4]int
		for sy in y0 ..< y1 do for sx in x0 ..< x1 do for i in 0 ..< 4 do sum[i] += int(pixels[(sy * pw + sx) * 4 + i])
		edge := f32(d) / 2 - linalg.length([2]f32{f32(x) + 0.5 - f32(d) / 2, f32(y) + 0.5 - f32(d) / 2})
		to := out[((top + y) * w + left + x) * 4:]
		for i in 0 ..< 4 do to[i] = u8(sum[i] / ((x1 - x0) * (y1 - y0)))
		to[3] = u8(f32(to[3]) * clamp(edge, 0, 1))
	}
	return out
}

// Puts an image at the cursor, sending it first if the terminal does not have it yet. Images
// are known by `key`.
// `shown` > 0 shows only that many pixels of its width.
kitty_show :: proc(sb: ^strings.Builder, images: ^map[u64]u32, key: u64, pixels: []u8, w, h: int, z: int, shown := 0) {
	id, known := images[key]
	if !known {
		id = u32(len(images)) + 1
		images[key] = id
		data := base64.encode(pixels, allocator = context.temp_allocator)
		fmt.sbprintf(sb, "\e_Ga=t,f=32,s=%d,v=%d,i=%d,q=2,", w, h, id)
		for len(data) > 0 {
			chunk := data[:min(4096, len(data))]
			data = data[len(chunk):]
			fmt.sbprintf(sb, "m=%d;%s\e\\", int(len(data) > 0), chunk)
			if len(data) > 0 do strings.write_string(sb, "\e_G")
		}
	}
	// Every time an image is shown it gets a number of its own: without one, some terminals
	// (WezTerm) move the image instead of showing it once more.
	placements += 1
	fmt.sbprintf(sb, "\e_Ga=p,i=%d,p=%d,C=1,z=%d,q=2", id, placements, z)
	if shown > 0 do fmt.sbprintf(sb, ",w=%d", shown)
	strings.write_string(sb, "\e\\")
}

// What tells the image of one row of the graph from that of another.
row_key :: proc(s: Row_Shape) -> u64 {
	look := make([dynamic]u8, context.temp_allocator)
	append(&look, u8(s.node), u8(s.merge), s.color.r, s.color.g, s.color.b)
	for l in s.lanes do append(&look, u8(l.up), u8(l.down), l.up_color.r, l.up_color.g, l.up_color.b, l.down_color.r, l.down_color.g, l.down_color.b)
	for t in s.turns do append(&look, u8(t.col), u8(t.down), t.color.r, t.color.g, t.color.b)
	return hash.fnv64a(look[:])
}
