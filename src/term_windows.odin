#+build windows
package gkg

import win "core:sys/windows"
import "core:unicode/utf8"

// What the terminal code needs from the operating system, on Windows: the console is told to
// speak the same escape sequences as terminals elsewhere, in both directions.

@(private = "file")
saved_input, saved_output: win.DWORD

// Keys arrive one by one and unechoed, or the console is as it was found.
os_raw :: proc(on: bool) {
	input, output := win.GetStdHandle(win.STD_INPUT_HANDLE), win.GetStdHandle(win.STD_OUTPUT_HANDLE)
	if !on {
		win.SetConsoleMode(input, saved_input)
		win.SetConsoleMode(output, saved_output)
		return
	}
	win.GetConsoleMode(input, &saved_input)
	win.GetConsoleMode(output, &saved_output)
	win.SetConsoleMode(input, win.ENABLE_VIRTUAL_TERMINAL_INPUT)
	win.SetConsoleMode(output, saved_output | win.ENABLE_VIRTUAL_TERMINAL_PROCESSING | win.DISABLE_NEWLINE_AUTO_RETURN)
	win.SetConsoleCP(.UTF8)
	win.SetConsoleOutputCP(.UTF8)
}

// Screen size in cells. The console does not know the size of a cell in pixels: the terminal
// itself is asked for that (see `term_ask`).
os_size :: proc() -> (rows, cols, cell_w, cell_h: int) {
	info: win.CONSOLE_SCREEN_BUFFER_INFO
	if win.GetConsoleScreenBufferInfo(win.GetStdHandle(win.STD_OUTPUT_HANDLE), &info) {
		rows = int(info.srWindow.Bottom - info.srWindow.Top) + 1
		cols = int(info.srWindow.Right - info.srWindow.Left) + 1
	}
	return
}

// Waits for input: the number of bytes read, -1 when none came in time, 0 when the console is gone.
// The console hands out events, of which only the characters of pressed keys count: with
// virtual terminal input on, those spell out the same sequences a terminal sends.
os_read :: proc(timeout_ms: int, buf: []byte) -> int {
	input := win.GetStdHandle(win.STD_INPUT_HANDLE)
	if win.WaitForSingleObject(input, win.DWORD(timeout_ms)) != win.WAIT_OBJECT_0 do return -1
	events: [64]win.INPUT_RECORD
	count: win.DWORD
	if !win.ReadConsoleInputW(input, &events[0], len(events), &count) do return 0
	n := 0
	for e in events[:count] {
		key := e.Event.KeyEvent
		if e.EventType != .KEY_EVENT || !key.bKeyDown || key.uChar.UnicodeChar == 0 do continue
		bytes, size := utf8.encode_rune(rune(key.uChar.UnicodeChar))
		if n + size > len(buf) do break
		for b in bytes[:size] {
			buf[n] = b
			n += 1
		}
	}
	return n if n > 0 else -1
}
