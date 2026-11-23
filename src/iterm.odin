package gkg

import "core:encoding/base64"
import "core:encoding/endian"
import "core:fmt"
import "core:hash"
import "core:os"
import "core:strings"

// Pictures as iTerm2 inline images: a whole image file inside one escape sequence. Of the
// three ways to send pictures this is the only one that survives Windows' ConPTY, which sits
// between every program and its terminal there and drops what kitty graphics and sixel are
// made of. The terminal keeps nothing, so like sixel a picture is sent again with every frame,
// and it is scaled to its cells by the terminal, so the size of a cell need not be known exactly.

ITERM_IMAGE :: "\e]1337;File=inline=1;size=%d;width=%d;height=1;preserveAspectRatio=0:%s\a"
CELL_GUESS  :: [2]int{10, 20} // pixels, where the terminal will not say: the terminal scales anyway

// Terminals that draw them, by an environment variable and a part of its value: there is no
// way to ask.
iterm_terminals := [?][2]string{{"TERM_PROGRAM", "rio"}, {"TERM_PROGRAM", "WezTerm"}, {"TERM_PROGRAM", "iTerm.app"}, {"LC_TERMINAL", "iTerm2"}}

iterm_supported :: proc() -> bool {
	for t in iterm_terminals {
		if value, found := os.lookup_env(t[0], context.temp_allocator); found && strings.contains(value, t[1]) do return true
	}
	return false
}

// The escape sequence that shows RGBA pixels, blended onto `behind`, on `cells` cells.
iterm_encode :: proc(pixels: []u8, w, h, cells: int, behind: Color, allocator := context.allocator) -> string {
	file := png_encode(pixels, w, h, behind)
	return fmt.aprintf(ITERM_IMAGE, len(file), cells, base64.encode(file, allocator = context.temp_allocator), allocator = allocator)
}

// A PNG file of RGBA pixels blended onto `behind`. Every row is stored as its difference with
// the row above, which leaves mostly zeros for drawings like ours, and that is squeezed with
// the simplest thing deflate allows: its fixed codes, and repeats of the byte or the pixel
// just before.
png_encode :: proc(pixels: []u8, w, h: int, behind: Color) -> []u8 {
	context.allocator = context.temp_allocator
	raw := make([dynamic]u8, 0, (w * 3 + 1) * h)
	above := make([]u8, w * 3)
	row := make([]u8, w * 3)
	for y in 0 ..< h {
		append(&raw, 2) // "this row is the difference with the one above"
		for x in 0 ..< w {
			px := pixels[(y * w + x) * 4:][:4]
			for k in 0 ..< 3 {
				row[x * 3 + k] = u8((u32(px[k]) * u32(px[3]) + u32(behind[k]) * (255 - u32(px[3]))) / 255)
				append(&raw, row[x * 3 + k] - above[x * 3 + k])
			}
		}
		for value, i in row do above[i] = value
	}

	Bits :: struct {
		out:   [dynamic]u8,
		bits:  u32,
		count: uint,
	}
	put :: proc(b: ^Bits, value: u32, count: uint) { 	// least significant bit first
		b.bits |= value << b.count
		b.count += count
		for b.count >= 8 {
			append(&b.out, u8(b.bits))
			b.bits >>= 8
			b.count -= 8
		}
	}
	code :: proc(b: ^Bits, value: u32, count: uint) { 	// codes go most significant bit first
		for i := int(count) - 1; i >= 0; i -= 1 do put(b, value >> uint(i) & 1, 1)
	}
	symbol :: proc(b: ^Bits, s: u32) { 	// the fixed code of a literal byte, a length or the end
		switch {
		case s < 144: code(b, 0x30 + s, 8)
		case s < 256: code(b, 0x190 + s - 144, 9)
		case s < 280: code(b, s - 256, 7)
		case:         code(b, 0xc0 + s - 280, 8)
		}
	}
	LENGTHS := [?]int{3, 4, 5, 6, 7, 8, 9, 10, 11, 13, 15, 17, 19, 23, 27, 31, 35, 43, 51, 59, 67, 83, 99, 115, 131, 163, 195, 227, 258}
	EXTRA := [?]uint{0, 0, 0, 0, 0, 0, 0, 0, 1, 1, 1, 1, 2, 2, 2, 2, 3, 3, 3, 3, 4, 4, 4, 4, 5, 5, 5, 5, 0}

	b := Bits{out = make([dynamic]u8)}
	append(&b.out, 0x78, 0x01) // zlib
	put(&b, 1, 1) // the last block
	put(&b, 1, 2) // with the fixed codes
	for i := 0; i < len(raw); {
		// The longest repeat of what is one byte or one pixel back.
		best, back := 0, 0
		for distance in ([?]int{1, 3}) {
			if i < distance do continue
			n := 0
			for i + n < len(raw) && n < 258 && raw[i + n] == raw[i + n - distance] do n += 1
			if n > best do best, back = n, distance
		}
		if best < 3 {
			symbol(&b, u32(raw[i]))
			i += 1
			continue
		}
		slot := len(LENGTHS) - 1
		for LENGTHS[slot] > best do slot -= 1
		symbol(&b, u32(257 + slot))
		put(&b, u32(best - LENGTHS[slot]), EXTRA[slot])
		code(&b, u32(back - 1), 5) // distances 1 to 4 are codes 0 to 3
		i += best
	}
	symbol(&b, 256)
	put(&b, 0, 7) // fill the last byte
	sum: [4]u8
	endian.put_u32(sum[:], .Big, hash.adler32(raw[:]))
	append(&b.out, ..sum[:])

	file := make([dynamic]u8)
	chunk :: proc(file: ^[dynamic]u8, kind: string, data: []u8) {
		number: [4]u8
		endian.put_u32(number[:], .Big, u32(len(data)))
		append(file, ..number[:])
		start := len(file)
		append(file, kind)
		append(file, ..data)
		endian.put_u32(number[:], .Big, hash.crc32(file[start:]))
		append(file, ..number[:])
	}
	append(&file, "\x89PNG\r\n\x1a\n")
	header: [13]u8
	endian.put_u32(header[0:], .Big, u32(w))
	endian.put_u32(header[4:], .Big, u32(h))
	header[8], header[9] = 8, 2 // 8 bits per channel, RGB
	chunk(&file, "IHDR", header[:])
	chunk(&file, "IDAT", b.out[:])
	chunk(&file, "IEND", nil)
	return file[:]
}
