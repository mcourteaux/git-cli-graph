package gcg

import "core:os"
import "core:strconv"
import "core:strings"
import "core:sync"
import "core:thread"

// How much a commit changed. Working that out means diffing, which is far too slow to do for
// a whole history up front: a background thread asks git about the commits that are looked at,
// a screenful at a time, and what it learns is kept for as long as the program runs.

Stat :: struct {
	files, added, deleted: int,
	known:                 bool, // false while git is still being asked
}

STAT_BATCH :: 64 // commits per question to git

@(private = "file")
state: struct {
	lock:    sync.Mutex,
	asked:   sync.Cond,
	known:   map[string]Stat, // by hash
	wanted:  [dynamic]string, // most urgent last
	busy:    int,
	found:   int,
	running: bool,
}

// What is known about a commit right now; asks for the rest.
stat_of :: proc(hash: string) -> Stat {
	sync.guard(&state.lock)
	if !state.running {
		state.running = true
		state.known = make(map[string]Stat, os.heap_allocator())
		state.wanted = make([dynamic]string, os.heap_allocator())
		thread.create_and_start(stat_work, self_cleanup = true)
	}
	if !(hash in state.known) {
		key := strings.clone(hash, os.heap_allocator())
		state.known[key] = {}
		append(&state.wanted, key)
		sync.cond_signal(&state.asked)
	}
	return state.known[hash]
}

// Whether git is being asked, and how many answers came in: when that changes there is news.
stats_progress :: proc() -> (busy: bool, found: int) {
	sync.guard(&state.lock)
	return len(state.wanted) > 0 || state.busy > 0, state.found
}

@(private = "file")
stat_work :: proc() {
	for {
		free_all(context.temp_allocator)
		command := make([dynamic]string, context.temp_allocator)
		// A merge is compared with what it was merged into: that is what it brought in.
		append(&command, "git", "show", "--shortstat", "--diff-merges=first-parent", "--format=%x1e%H")
		{
			sync.guard(&state.lock)
			for len(state.wanted) == 0 do sync.cond_wait(&state.asked, &state.lock)
			for len(state.wanted) > 0 && len(command) < 5 + STAT_BATCH do append(&command, pop(&state.wanted))
			state.busy += 1
		}
		output, _ := capture(command[:], context.temp_allocator)

		// "<hash>", an empty line, " 3 files changed, 10 insertions(+), 2 deletions(-)"
		answers := make(map[string]Stat, context.temp_allocator)
		for record in strings.split(string(output), "\x1e", context.temp_allocator) {
			hash, _, summary := strings.partition(strings.trim_space(record), "\n")
			number :: proc(text, before: string) -> int {
				end := strings.index(text, before)
				if end < 0 do return 0
				start := end
				for start > 0 && text[start - 1] >= '0' && text[start - 1] <= '9' do start -= 1
				return strconv.parse_int(text[start:end]) or_else 0
			}
			answers[hash] = {number(summary, " file"), number(summary, " insertion"), number(summary, " deletion"), true}
		}

		sync.guard(&state.lock)
		state.busy -= 1
		state.found += 1
		// The keys of the table are the hashes that were asked for; a commit git said nothing
		// about (it changed nothing) is known too.
		for hash in command[5:] do state.known[hash] = answers[hash] or_else Stat{known = true}
	}
}
