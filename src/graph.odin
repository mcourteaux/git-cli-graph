package gcg

import "core:slice"

// The graph model. Every commit belongs to exactly one track, and a track lives in exactly one
// column: that is what keeps every branch a straight vertical line. Rows are numbered top to
// bottom; column space is handed out in half rows (2*row is the upper half of a row, 2*row+1
// the lower half) so that a line may end in the very cell where the line it grew from begins.

Commit :: struct {
	hash, subject: string,
	date:         string, // "2026-11-23 14:05", local time
	authors:      []Author, // the author, then the co-authors
	time:         i64,
	parents:      []int, // indices of the loaded parents; a commit always precedes its parents
	line:         int, // the track that owns this commit
	above, below: int, // its neighbours on that track, -1 at the ends
	row:          int,
}

// A branch head that may claim history, in order of priority.
Tip :: struct {
	commit: int,
	name:   string, // branch name without its remote
}

// Clustered per branch, with the branches that leave one commit ordered by their first commit,
// their newest one, or the average of them all; or simply by date.
Sort :: enum {
	Cluster,
	Recent,
	Average,
	Chronological,
}
sort_names := [Sort]string {
	.Cluster       = "branch",
	.Recent        = "recent",
	.Average       = "average",
	.Chronological = "date",
}

// A straight vertical run: a branch line with its commits, or a lone edge that found no line to
// travel along. The first `lines` tracks of a graph are the branch lines.
Track :: struct {
	name:            string,
	color:           Color,
	rank:            int,
	top, bottom:     int, // first and last commit, -1 for a lone edge
	fork:            int, // the commit on another line this line grows out of, or -1
	col, start, end: int, // column, and the half rows it occupies
}

// A horizontal connection from the commit of a row to a track, which it meets going up or down.
Link :: struct {
	row, track: int,
	down:       bool,
}

Graph :: struct {
	commits: []Commit,
	order:   []int, // row -> commit
	tracks:  [dynamic]Track,
	lines:   int,
	columns: [dynamic][dynamic]int, // per column its tracks, sorted by start
	links:   [dynamic]Link, // sorted by row
	reserve: bool, // the fixed branches each have a column to themselves, and no line sits on top of another
}

graph_build :: proc(commits: []Commit, tips: []Tip, sort: Sort, reserve_main := false) -> (g: Graph) {
	g.commits, g.reserve = commits, reserve_main
	for &c in commits do c.line, c.above, c.below = -1, -1, -1
	for t in tips do claim(&g, t.commit, t.name)
	for _, i in commits do claim(&g, i, "") // what is left are branches that were merged and deleted
	g.lines = len(g.tracks)

	g.order = make([]int, len(commits))
	switch sort {
	case .Cluster, .Recent, .Average: order_clustered(&g, sort)
	case .Chronological:              for &o, i in g.order do o = i
	}
	for c, row in g.order do commits[c].row = row

	connect(&g)
	assign_columns(&g)
	return
}

first_parent :: proc(c: Commit) -> int {
	return c.parents[0] if len(c.parents) > 0 else -1
}

// Gives the first-parent history of `tip` that nobody owns yet to one line.
claim :: proc(g: ^Graph, tip: int, name: string) {
	cs := g.commits
	if cs[tip].line >= 0 do return
	stop := tip
	for stop >= 0 && cs[stop].line < 0 do stop = first_parent(cs[stop])

	// A remote that is ahead of its local branch simply continues that branch's line.
	id := len(g.tracks)
	extend := stop >= 0 && name != "" && g.tracks[cs[stop].line].top == stop && g.tracks[cs[stop].line].name == name
	if extend {
		id = cs[stop].line
		g.tracks[id].top = tip
	} else {
		color, rank := branch_style(name, cs[tip].hash)
		append(&g.tracks, Track{name = name, color = color, rank = rank, top = tip, fork = stop, col = -1})
	}

	above := -1
	for c := tip; c != stop; c = first_parent(cs[c]) {
		cs[c].line, cs[c].above = id, above
		if above >= 0 do cs[above].below = c
		above = c
	}
	if extend {
		cs[above].below, cs[stop].above = stop, above
	} else {
		g.tracks[id].bottom = above
	}
}

// Orders commits so that a line is left only when it has to be.
//
// It is a depth-first topological sort started from the roots: before a commit is placed,
// everything that must be above it is placed, the rest of its own line first. That puts
// a branch directly above the commit it forked from. Whenever a commit is placed its line keeps
// going downwards for as long as nothing else is pending.
//
// Besides its children, a merge wants to be below the commit that follows its merged parent on
// that parent's line: then the merge edge can simply drop into that line instead of needing a
// column of its own. That wish is only honoured when the date order agrees with it, which
// keeps all constraints consistent with one valid order, so they can never form a cycle.
//
// Of several branches that leave the same commit, the one visited first ends up on top. They
// are visited newest first, where the age of a branch is that of its first commit (which is
// simply the date order), or of the newest or the average commit of the branch together with
// everything that grew out of it.
order_clustered :: proc(g: ^Graph, sort: Sort) {
	cs := g.commits
	before := make([][dynamic]int, len(cs), context.temp_allocator)
	for c, i in cs do if c.above >= 0 do append(&before[i], c.above)
	for c, i in cs {
		for p, k in c.parents {
			above := cs[p].above
			if above != i do append(&before[p], i)
			if k > 0 && above >= 0 && above < i do append(&before[i], above)
		}
	}

	if sort != .Cluster {
		// What every line and the lines that forked from it amount to. A line always has a higher
		// number than the one it forked from, so going down the numbers adds children first.
		Weight :: struct {
			sum, count, newest: i64,
		}
		weights := make([]Weight, g.lines, context.temp_allocator)
		for c in cs {
			w := &weights[c.line]
			w.sum, w.count, w.newest = w.sum + c.time, w.count + 1, max(w.newest, c.time)
		}
		#reverse for t, line in g.tracks do if t.fork >= 0 {
			w, into := weights[line], &weights[cs[t.fork].line]
			into.sum, into.count, into.newest = into.sum + w.sum, into.count + w.count, max(into.newest, w.newest)
		}

		Ranked :: struct {
			age:    i64,
			commit: int,
		}
		ranked := make([dynamic]Ranked, context.temp_allocator)
		for &list, p in before {
			others := list[int(cs[p].above >= 0):] // the rest of its own line stays first
			if len(others) < 2 do continue
			clear(&ranked)
			for b in others {
				age, w := cs[b].time, weights[cs[b].line]
				// A branch that starts here counts as a whole; anything else (a merge) as itself.
				if g.tracks[cs[b].line].fork == p do age = w.newest if sort == .Recent else w.sum / w.count
				append(&ranked, Ranked{age, b})
			}
			slice.stable_sort_by(ranked[:], proc(a, b: Ranked) -> bool {return a.age > b.age})
			for r, i in ranked do others[i] = r.commit
		}
	}

	Frame :: struct {
		commit, next: int,
	}
	stack := make([dynamic]Frame, context.temp_allocator)
	placed := make([]bool, len(cs), context.temp_allocator)
	row := 0
	// History can have several roots: unrelated ones, and every line whose older part was not
	// loaded. They go in the order of their newest commits, so that what is cut off of an old
	// branch ends up down among the old commits, not on top.
	for _, newest in cs {
		if placed[newest] do continue
		root := newest
		for len(cs[root].parents) > 0 do root = cs[root].parents[0]
		append(&stack, Frame{root, 0})
		for len(stack) > 0 {
			f := &stack[len(stack) - 1]
			if placed[f.commit] {
				pop(&stack)
			} else if f.next < len(before[f.commit]) {
				f.next += 1
				if b := before[f.commit][f.next - 1]; !placed[b] do append(&stack, Frame{b, 0})
			} else {
				run: for c := f.commit; c >= 0; c = cs[c].below {
					for b in before[c] do if !placed[b] do break run
					placed[c] = true
					g.order[row] = c
					row += 1
				}
			}
		}
	}
}

// Turns every edge that is not simply "next commit on the same line" into links.
connect :: proc(g: ^Graph) {
	cs := g.commits
	for &t, i in g.tracks {
		t.start, t.end = 2 * cs[t.top].row + 1, 2 * cs[t.bottom].row + 1
		if t.fork >= 0 {
			// A line runs on down to the row of the commit it forked from, and turns in there.
			t.end = 2 * cs[t.fork].row + 1
			append(&g.links, Link{cs[t.fork].row, i, false})
		}
	}

	lone := make(map[int]int, context.temp_allocator) // merged commit -> its lone edge
	for c in cs {
		if len(c.parents) < 2 do continue
		for p in c.parents[1:] {
			if p == c.parents[0] do continue
			t, above := cs[p].line, cs[p].above
			if above >= 0 && cs[above].row > c.row {
				// The line of the merged commit still has newer commits below this row, so
				// dropping into it would point at the wrong commit: the edge travels alone.
				known: bool
				if t, known = lone[p]; !known {
					t = len(g.tracks)
					lone[p] = t
					line := g.tracks[cs[p].line]
					append(&g.tracks, Track{color = line.color, rank = RANK_OTHER, top = -1, bottom = -1, fork = -1, col = -1, start = max(int), end = 2 * cs[p].row + 1})
					append(&g.links, Link{cs[p].row, t, false})
				}
			}
			// Otherwise the merged commit is the next one down its line, and the edge joins it,
			// stretching the line upwards if it has not started yet.
			g.tracks[t].start = min(g.tracks[t].start, 2 * c.row + 1)
			append(&g.links, Link{c.row, t, true})
		}
	}
	slice.sort_by(g.links[:], proc(a, b: Link) -> bool {return a.row < b.row})
}

// First fit: the fixed branches choose first, then everything from top to bottom, each taking
// the leftmost column that is free for its whole length. With `reserve`, the fixed branches
// that are there each keep a column to themselves, main/master the first and dev the second:
// what continues on top of them, or of any other line, then first moves out to a lane of its own.
assign_columns :: proc(g: ^Graph) {
	Key :: struct {
		rank, start, track: int,
	}
	keys := make([]Key, len(g.tracks), context.temp_allocator)
	for t, i in g.tracks do keys[i] = {t.rank, t.start, i}
	slice.sort_by(keys, proc(a, b: Key) -> bool {return a.rank < b.rank || a.rank == b.rank && a.start < b.start})

	// The reserved column per rank, and how many there are. Keys are sorted by rank.
	own: [RANK_OTHER + 1]int
	reserved := 0
	for k, i in keys do if g.reserve && k.rank < RANK_OTHER && (i == 0 || keys[i - 1].rank != k.rank) {
		own[k.rank] = reserved
		reserved += 1
	}
	own[RANK_OTHER] = reserved

	for k in keys do place(g, k.track, own[:], reserved)
}

// Gives one track its column: the leftmost one, from `own[rank]` on, that is free for its length.
place :: proc(g: ^Graph, track: int, own: []int, reserved: int) {
	t := &g.tracks[track]
	if t.col >= 0 do return
	// With a lane for every line, the line this one grew out of goes first, to be the nearer one.
	if g.reserve && t.fork >= 0 do place(g, g.commits[t.fork].line, own, reserved)

	// A second line of a fixed branch (it diverged from its remote) goes among the others.
	for col := own[t.rank];; col = max(col + 1, reserved) {
		for col >= len(g.columns) do append(&g.columns, make([dynamic]int))
		ids := &g.columns[col]
		end := t.end
		// A line may sit directly on top of the commit it forked from (unless every line is to
		// have a lane of its own, in which case it always turns out of the way first)...
		if !g.reserve && t.fork >= 0 && g.tracks[g.commits[t.fork].line].col == col do end -= 1

		i := first_ending_at(g, col, t.start)
		if i < len(ids) {
			// ...also when that commit's line arrives after the fork was placed.
			o := &g.tracks[ids[i]]
			if !g.reserve && o.fork >= 0 && g.commits[o.fork].line == track && o.end == t.start {
				o.end -= 1
				i += 1
			}
		}
		if i < len(ids) && g.tracks[ids[i]].start <= end do continue
		t.col, t.end = col, end
		inject_at(ids, i, track)
		return
	}
}

// Index of the first track in a column that ends at or after `half`.
first_ending_at :: proc(g: ^Graph, col, half: int) -> int {
	ids := g.columns[col][:]
	lo, hi := 0, len(ids)
	for lo < hi {
		mid := (lo + hi) / 2
		if g.tracks[ids[mid]].end < half do lo = mid + 1
		else do hi = mid
	}
	return lo
}

// What a renderer needs to know to draw one row.
Lane :: struct {
	up, down:             bool,
	up_color, down_color: Color,
}
Turn :: struct {
	col:   int,
	down:  bool,
	color: Color,
}
Row_Shape :: struct {
	node:  int, // column of the commit
	color: Color,
	merge: bool,
	lanes: []Lane, // one per column, up to the last one in use on this row
	turns: []Turn, // horizontal runs from the node to `col`, bending up or down there
}

row_shape :: proc(g: ^Graph, row: int, allocator := context.temp_allocator) -> (s: Row_Shape) {
	c := g.commits[g.order[row]]
	line := g.tracks[c.line]
	s.node, s.color, s.merge = line.col, line.color, len(c.parents) > 1

	lanes := make([dynamic]Lane, len(g.columns), allocator)
	used := line.col + 1
	for &lane, col in lanes {
		ids := g.columns[col][:]
		for i := first_ending_at(g, col, 2 * row); i < len(ids); i += 1 {
			t := g.tracks[ids[i]]
			if t.start > 2 * row + 1 do break
			if t.start <= 2 * row && t.end >= 2 * row do lane.up, lane.up_color = true, t.color
			if t.end > 2 * row + 1 do lane.down, lane.down_color = true, t.color // the last half row is only reserved
			used = col + 1
		}
	}
	s.lanes = lanes[:used]

	turns := make([dynamic]Turn, allocator)
	lo, _ := slice.binary_search_by(g.links[:], row, proc(l: Link, row: int) -> slice.Ordering {
		return .Less if l.row < row else .Greater // never equal: finds where the row starts
	})
	for l in g.links[lo:] {
		if l.row != row do break
		t := g.tracks[l.track]
		if t.col == s.node do continue
		// Farthest first, so that a nearer bend is drawn over the run that passes it.
		at := 0
		for at < len(turns) && abs(turns[at].col - s.node) > abs(t.col - s.node) do at += 1
		inject_at(&turns, at, Turn{t.col, l.down, t.color})
	}
	s.turns = turns[:]
	return
}

// One row in characters: two cells per column, the lane and the gap to the next one. A line
// of commits has to be a line and not a column of dots. With the branch drawing glyphs of Nerd
// Fonts there are commits with lines running into them, and bends that flow into the line they
// join; but only a terminal that draws those itself (kitty) makes them meet from cell to cell.
// In plain box drawing characters, which meet everywhere, the dot hangs beside its line.
Cell :: struct {
	char:  rune,
	color: Color,
}

unicode_cells :: proc(s: Row_Shape, branch_glyphs := false, allocator := context.temp_allocator) -> []Cell {
	arms := make([]u8, 2 * len(s.lanes), allocator) // up = 1, down = 2, left = 4, right = 8
	bends := make([]u8, 2 * len(s.lanes), allocator) // a run ends here going up = 1, down = 2
	cells := make([]Cell, 2 * len(s.lanes), allocator)
	for lane, col in s.lanes {
		if lane.down do arms[2 * col], cells[2 * col].color = arms[2 * col] | 2, lane.down_color
		if lane.up do arms[2 * col], cells[2 * col].color = arms[2 * col] | 1, lane.up_color
	}
	node_arms := arms[2 * s.node]
	for t in s.turns {
		for x in 2 * min(t.col, s.node) + 1 ..< 2 * max(t.col, s.node) {
			arms[x], cells[x].color = arms[x] | 12, t.color
		}
		towards_node: u8 = 4 if t.col > s.node else 8
		arms[2 * t.col] |= towards_node | (2 if t.down else 1)
		bends[2 * t.col] |= 2 if t.down else 1
		cells[2 * t.col].color = t.color
		node_arms |= 12 ~ towards_node // the run leaves the commit on the other side
	}
	for &c, x in cells do c.char = box[arms[x]]
	if !branch_glyphs {
		// No glyph of a commit with lines into it: the line goes on through the commit's cell,
		// with a stub to the dot, which sits in the gap beside it.
		cells[2 * s.node] = {box[node_arms | 8], s.color}
		cells[2 * s.node + 1] = {NODE_MERGE if s.merge else NODE, s.color}
		return cells
	}

	for &c, x in cells {
		lane := s.lanes[x / 2]
		through, passing := lane.up && lane.down, arms[x] & 12 == 12
		side := 0 if x > 2 * s.node else 1 // the run comes in from the left, or from the right
		switch {
		case x == 2 * s.node:           c.char = branch_commits[node_arms] + rune(s.merge)
		case bends[x] == 0 && passing:  c.char = BRANCH_ACROSS // over a line it crosses: there is no glyph of a crossing
		case bends[x] == 0:             c.char = BRANCH_DOWN if arms[x] != 0 else ' '
		case passing && through:        c.char = branch_joins[side][bends[x] - 1] // the run that goes on across is cut short
		case passing:                   c.char = branch_bends_across[side][bends[x] - 1]
		case through:                   c.char = branch_joins[side][bends[x] - 1]
		case:                           c.char = branch_bends[side][bends[x] - 1]
		}
	}
	return cells
}
