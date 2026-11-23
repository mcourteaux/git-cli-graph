package gkg

import "core:fmt"
import "core:strings"

// The same pictures as the kitty backend makes, for terminals that only know Sixel. A sixel
// image is paint on the cells: it has no transparency to speak of and the terminal does not
// keep it, so a picture is blended onto the colour it will lie on and is sent again with every
// frame. What is kept here instead is the encoded text of every picture.

SIXEL_COLORS :: 255 // as many as every sixel terminal offers
SIXEL_STEP   :: 4 // colours differ by at least this many percent: fewer shades, much less to send
SIXEL_START  :: "\eP0;1;0q" // 1: what is not painted keeps the colour of the cell
SIXEL_END    :: "\e\\"

// Encodes RGBA pixels as a sixel image, blended onto `behind`. Pixels that are fully
// transparent are not painted at all.
sixel_encode :: proc(pixels: []u8, w, h: int, behind: Color, allocator := context.allocator) -> string {
	// The colours, in the percentages sixel counts in, and for every pixel which one it has.
	// If there are too many, they are told apart less finely until they fit.
	index := make([]i16, w * h, context.temp_allocator)
	palette := make([dynamic][3]u8, context.temp_allocator)
	numbers := make(map[[3]u8]i16, context.temp_allocator)
	for step := u32(SIXEL_STEP);; step *= 2 {
		clear(&palette)
		clear(&numbers)
		for i in 0 ..< w * h {
			px := pixels[i * 4:][:4]
			index[i] = -1
			if px[3] == 0 do continue
			color: [3]u8
			for &c, k in color {
				value := (u32(px[k]) * u32(px[3]) + u32(behind[k]) * (255 - u32(px[3]))) / 255
				c = u8(min(value * 100 / 255 / step * step + step / 2, 100))
			}
			number, known := numbers[color]
			if !known {
				number = i16(len(palette))
				numbers[color] = number
				append(&palette, color)
			}
			index[i] = number
		}
		if len(palette) <= SIXEL_COLORS do break
	}

	sb := strings.builder_make(allocator)
	fmt.sbprintf(&sb, SIXEL_START + "\"1;1;%d;%d", w, h)
	for c, number in palette do fmt.sbprintf(&sb, "#%d;2;%d;%d;%d", number, c.r, c.g, c.b)

	// Six rows of pixels at a time, one colour after the other: a character per column says
	// which of its six pixels have that colour, and "!<count>" repeats a character.
	run :: proc(sb: ^strings.Builder, char: u8, count: int) {
		if count > 3 do fmt.sbprintf(sb, "!%d%c", count, char)
		else do for _ in 0 ..< count do strings.write_byte(sb, char)
	}
	for band := 0; band < h; band += 6 {
		used: [SIXEL_COLORS]bool
		for i in band * w ..< min(band + 6, h) * w do if index[i] >= 0 do used[index[i]] = true
		first := true
		for is_used, color in used {
			if !is_used do continue
			if !first do strings.write_byte(&sb, '$') // back to the left edge
			first = false
			fmt.sbprintf(&sb, "#%d", color)
			char: u8
			count: int
			for x in 0 ..< w {
				bits: u8
				for dy in 0 ..< min(6, h - band) do if index[(band + dy) * w + x] == i16(color) do bits |= 1 << uint(dy)
				if '?' + bits != char {
					run(&sb, char, count)
					char, count = '?' + bits, 0
				}
				count += 1
			}
			if char != '?' do run(&sb, char, count) // nothing to paint at the end of the row
		}
		strings.write_byte(&sb, '-') // next six rows
	}
	strings.write_string(&sb, SIXEL_END)
	return strings.to_string(sb)
}
