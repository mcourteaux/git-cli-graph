#+build !windows
package gcg

import "core:c"
import "core:sys/posix"

// What the terminal code needs from the operating system, for everything that is not Windows.

foreign import libc "system:c"
foreign libc {
	ioctl :: proc(fd: c.int, request: c.ulong, #c_vararg args: ..any) -> c.int ---
}
TIOCGWINSZ :: 0x5413 when ODIN_OS == .Linux else 0x40087468

@(private = "file")
saved: posix.termios

// Keys arrive one by one and unechoed, or the terminal is as it was found.
os_raw :: proc(on: bool) {
	if !on {
		posix.tcsetattr(posix.STDIN_FILENO, .TCSAFLUSH, &saved)
		return
	}
	posix.tcgetattr(posix.STDIN_FILENO, &saved)
	raw := saved
	raw.c_lflag -= {.ICANON, .ECHO, .ISIG, .IEXTEN}
	raw.c_iflag -= {.IXON, .ICRNL}
	raw.c_cc[.VMIN], raw.c_cc[.VTIME] = 1, 0
	posix.tcsetattr(posix.STDIN_FILENO, .TCSAFLUSH, &raw)
}

// Screen size in cells, and the size of one cell in pixels (0 when it is not known).
os_size :: proc() -> (rows, cols, cell_w, cell_h: int) {
	size: struct {
		rows, cols, width, height: u16,
	}
	ioctl(posix.STDOUT_FILENO, TIOCGWINSZ, &size)
	rows, cols = int(size.rows), int(size.cols)
	if rows > 0 && cols > 0 do cell_w, cell_h = int(size.width) / cols, int(size.height) / rows
	return
}

// Waits for input: the number of bytes read, -1 when none came in time, 0 when the terminal is gone.
os_read :: proc(timeout_ms: int, buf: []byte) -> int {
	fd := posix.pollfd{fd = posix.STDIN_FILENO, events = {.IN}}
	if posix.poll(&fd, 1, c.int(timeout_ms)) <= 0 do return -1
	return max(posix.read(posix.STDIN_FILENO, raw_data(buf), len(buf)), 0)
}
