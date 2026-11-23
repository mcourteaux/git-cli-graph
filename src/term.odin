package gkg

import "core:c"
import "core:os"
import "core:strconv"
import "core:strings"
import "core:sys/posix"
import "core:unicode/utf8"

foreign import libc "system:c"
foreign libc {
	ioctl :: proc(fd: c.int, request: c.ulong, #c_vararg args: ..any) -> c.int ---
}
TIOCGWINSZ :: 0x5413 when ODIN_OS == .Linux else 0x40087468

// Keys without a character of their own live in the private use area, so that a set of keys
// can be written as a string.
UP    :: ""
DOWN  :: ""
PGUP  :: ""
PGDN  :: ""
HOME  :: ""
END   :: ""
ENTER :: ""
ESC   :: ""
LEFT  :: "\uE008"
RIGHT :: "\uE009"
BACKTAB :: "\uE00A"
TAB   :: "\t"

Key_Sequence :: struct {
	bytes, key: string,
}
key_sequences := [?]Key_Sequence {
	{"\e[A", UP}, {"\eOA", UP}, {"\e[B", DOWN}, {"\eOB", DOWN},
	{"\e[D", LEFT}, {"\eOD", LEFT}, {"\e[C", RIGHT}, {"\eOC", RIGHT}, {"\e[Z", BACKTAB},
	{"\e[5~", PGUP}, {"\e[6~", PGDN},
	{"\e[H", HOME}, {"\eOH", HOME}, {"\e[1~", HOME},
	{"\e[F", END}, {"\eOF", END}, {"\e[4~", END},
	{"\r", ENTER}, {"\n", ENTER},
}

SCREEN_ON  :: "\e[?1049h\e[?25l\e[?7l\e[?1002h\e[?1006h" // alternate screen, no cursor, no wrap, mouse reports (also while dragging)
SCREEN_OFF :: "\e_Ga=d,d=A,q=2\e\\\e[?1006l\e[?1002l\e[?7h\e[?25h\e[?1049l"

// What the mouse does arrives as keys too; `mouse` is where (column, row from 1) it last did.
CLICK      :: "\uE00B"
WHEEL_UP   :: "\uE00C"
WHEEL_DOWN :: "\uE00D"
DRAG       :: "\uE00E" // moved with the button down
RELEASE    :: "\uE00F"
mouse: [2]int
mouse_buttons := [?]Key_Sequence{{"0M", CLICK}, {"32M", DRAG}, {"0m", RELEASE}, {"64M", WHEEL_UP}, {"65M", WHEEL_DOWN}}

@(private = "file")
saved: posix.termios
@(private = "file")
pending: [dynamic]byte

term_enter :: proc() {
	// Input outlives every reload, so it must not live in the arena that a reload empties.
	if pending.allocator.procedure == nil do pending = make([dynamic]byte, os.heap_allocator())
	posix.tcgetattr(posix.STDIN_FILENO, &saved)
	raw := saved
	raw.c_lflag -= {.ICANON, .ECHO, .ISIG, .IEXTEN}
	raw.c_iflag -= {.IXON, .ICRNL}
	raw.c_cc[.VMIN], raw.c_cc[.VTIME] = 1, 0
	posix.tcsetattr(posix.STDIN_FILENO, .TCSAFLUSH, &raw)
	os.write_string(os.stdout, SCREEN_ON)
}

term_leave :: proc() {
	os.write_string(os.stdout, SCREEN_OFF)
	posix.tcsetattr(posix.STDIN_FILENO, .TCSAFLUSH, &saved)
}

// Screen size in cells, and the size of one cell in pixels (0 when the terminal does not say).
term_size :: proc() -> (rows, cols, cell_w, cell_h: int) {
	size: struct {
		rows, cols, width, height: u16,
	}
	ioctl(posix.STDOUT_FILENO, TIOCGWINSZ, &size)
	rows, cols = int(size.rows), int(size.cols)
	if rows > 0 && cols > 0 do cell_w, cell_h = int(size.width) / cols, int(size.height) / rows
	return
}

@(private = "file")
receive :: proc(timeout_ms: int) -> bool {
	fd := posix.pollfd{fd = posix.STDIN_FILENO, events = {.IN}}
	if posix.poll(&fd, 1, c.int(timeout_ms)) <= 0 do return false
	buf: [256]byte
	n := posix.read(posix.STDIN_FILENO, &buf[0], len(buf))
	if n > 0 do append(&pending, ..buf[:n])
	else do append(&pending, 3) // the terminal is gone: the same as pressing ctrl-c
	return true
}

// The next key, or 0 when nothing (known) was pressed within the timeout.
term_key :: proc(timeout_ms: int) -> rune {
	if len(pending) == 0 && !receive(timeout_ms) do return 0
	input := string(pending[:])
	key, size := utf8.decode_rune(input)
	for s in key_sequences do if strings.has_prefix(input, s.bytes) do key, size = utf8.rune_at(s.key, 0), len(s.bytes)
	if key == '\e' {
		key = utf8.rune_at(ESC, 0)
		if len(input) > 2 && (input[1] == '[' || input[1] == 'O') {
			// A sequence we have no use for: skip it up to its final byte.
			key, size = 0, 2
			for size < len(input) && (input[size] < 0x40 || input[size] > 0x7e) do size += 1
			size = min(size + 1, len(input))
			if input[2] == '<' { 	// "\e[<button;column;row" and M when a button goes down or moves, m when it comes up
				report := strings.split(input[3:size - 1], ";", context.temp_allocator)
				if len(report) == 3 {
					mouse = {strconv.parse_int(report[1]) or_else 0, strconv.parse_int(report[2]) or_else 0}
					what := strings.concatenate({report[0], input[size - 1:size]}, context.temp_allocator)
					for b in mouse_buttons do if b.bytes == what do key = utf8.rune_at(b.key, 0)
				}
			}
		} else if len(input) > 1 && strings.contains_rune("]P_^", rune(input[1])) {
			// A reply of the terminal to a question somebody else asked: skip it to its terminator.
			key, size = 0, len(input)
			if end := strings.index_any(input[2:], "\a\e"); end >= 0 do size = min(2 + end + 2 * int(input[2 + end] == '\e'), len(input))
		}
	}
	remove_range(&pending, 0, size)
	return key
}

// Asks the terminal two things in one go: its background colour (to tint rows relative to it)
// and whether it draws images sent with the kitty graphics protocol. A terminal that does
// neither still answers the third question, what kind of terminal it is, so that there is no
// waiting for answers that never come.
ASK_BACKGROUND :: "\e]11;?\e\\"
ASK_GRAPHICS   :: "\e_Gi=31,s=1,v=1,a=q,t=d,f=24;AAAA\e\\" // "would you take this one pixel?"
ASK_KIND       :: "\e[c"

term_ask :: proc() -> (bg: Maybe(Color), graphics, sixel: bool) {
	os.write_string(os.stdout, ASK_BACKGROUND + ASK_GRAPHICS + ASK_KIND)
	for !strings.contains(string(pending[:]), "\e[?") || pending[len(pending) - 1] != 'c' {
		if !receive(300) do break
	}
	reply := string(pending[:])
	defer clear(&pending)
	graphics = strings.contains(reply, "_Gi=31;OK")
	// "\e[?62;4;22c": the kind of terminal, and then what it can do. 4 is sixel.
	if kind := strings.last_index(reply, "\e[?"); kind >= 0 {
		for feature in strings.split(strings.trim_suffix(reply[kind + 3:], "c"), ";", context.temp_allocator)[1:] do sixel ||= feature == "4"
	}

	at := strings.index(reply, "rgb:")
	if at < 0 do return
	channels := strings.split(reply[at + 4:], "/", context.temp_allocator)
	if len(channels) < 3 do return
	color: Color
	for ch, i in channels[:3] {
		value, _ := strconv.parse_uint(ch[:min(2, len(ch))], 16)
		color[i] = u8(value)
	}
	return color, graphics, sixel
}

// Hands the terminal to another program for a while.
term_run :: proc(command: ..string) {
	term_leave()
	if p, err := os.process_start({command = command, stdin = os.stdin, stdout = os.stdout, stderr = os.stderr}); err == nil {
		_, _ = os.process_wait(p)
	}
	term_enter()
}
