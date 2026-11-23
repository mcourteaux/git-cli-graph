package tests

import gkg "../src"
import "core:strings"
import "core:testing"

// A history is written newest first, one "name parent parent..." per commit; `tips` names the
// commits that carry a branch as "commit=branch", in priority order.
render :: proc(history: []string, tips: []string, sort: gkg.Sort, reserve: bool) -> string {
	context.allocator = context.temp_allocator
	index: map[string]int
	for h, i in history do index[strings.fields(h)[0]] = i
	commits := make([]gkg.Commit, len(history))
	for h, i in history {
		names := strings.fields(h)
		commits[i].hash = names[0]
		commits[i].parents = make([]int, len(names) - 1)
		for p, k in names[1:] do commits[i].parents[k] = index[p]
	}
	branch_tips: [dynamic]gkg.Tip
	for t in tips {
		parts := strings.split(t, "=")
		append(&branch_tips, gkg.Tip{index[parts[0]], parts[1]})
	}

	g := gkg.graph_build(commits, branch_tips[:], sort, reserve)
	sb: strings.Builder
	for c, row in g.order {
		strings.write_byte(&sb, '\n')
		for cell in gkg.unicode_cells(gkg.row_shape(&g, row)) do strings.write_rune(&sb, cell.char)
		strings.write_string(&sb, commits[c].hash)
	}
	strings.write_byte(&sb, '\n')
	return strings.to_string(sb)
}

Case :: struct {
	about:   string,
	history: []string,
	tips:    []string,
	sort:    gkg.Sort,
	reserve: bool,
	graph:   string,
}

cases := []Case {
	{
		"a merged branch (g) and an open one (f) that merged main: both sit above their fork, main is joined in place",
		{"m5 m4", "f3 f2", "m4 m3 g2", "f2 f1 m3", "m3 m2", "g2 g1", "f1 m1", "g1 m2", "m2 m1", "m1"},
		{"m5=main", "f3=feat"},
		.Cluster,
		false,
		`
● m5
○─╮ m4
│ │ ● f3
├─┼─○ f2
│ │ ● f1
● │ │ m3
│ ● │ g2
│ ● │ g1
●─╯ │ m2
●───╯ m1
`,
	},
	{
		"the same history by date: other rows, but still one column per line",
		{"m5 m4", "f3 f2", "m4 m3 g2", "f2 f1 m3", "m3 m2", "g2 g1", "f1 m1", "g1 m2", "m2 m1", "m1"},
		{"m5=main", "f3=feat"},
		.Chronological,
		false,
		`
● m5
│ ● f3
○─┼─╮ m4
├─○ │ f2
● │ │ m3
│ │ ● g2
│ ● │ f1
│ │ ● g1
●─┼─╯ m2
●─╯ m1
`,
	},
	{
		"dev released into main time and again: every release drops into dev's line, no extra columns",
		{"d5 d4", "r2 r1 d4", "d4 d3", "d3 d2", "r1 m0 d2", "d2 d1", "d1 m0", "m0"},
		{"r2=main", "d5=dev"},
		.Cluster,
		false,
		`
  ● d5
○─┤ r2
│ ● d4
│ ● d3
○─┤ r1
│ ● d2
│ ● d1
●─╯ m0
`,
	},
	{
		"branches on top of each other, and a remote ahead of its branch, share a column",
		{"b2 b1", "b1 a1", "a1 m2", "m2 m1", "m1"},
		{"m1=main", "m2=main", "a1=a", "b2=b"},
		.Cluster,
		false,
		`
● b2
● b1
● a1
● m2
● m1
`,
	},
	{
		"with own lanes, what sits on top of main, or of any other branch, moves to a lane of its own",
		{"b2 b1", "b1 a1", "a1 m2", "m2 m1", "m1"},
		{"m1=main", "m2=main", "a1=a", "b2=b"},
		.Cluster,
		true,
		`
    ● b2
    ● b1
  ●─╯ a1
●─╯ m2
● m1
`,
	},
	{
		"...and so does what sits on top of dev, which has the second column",
		{"f1 d2", "x1 m2", "d2 d1", "d1 m1", "m2 m1", "m1"},
		{"m2=main", "d2=dev", "f1=feat", "x1=x"},
		.Cluster,
		true,
		`
    ● x1
●───╯ m2
│   ● f1
│ ●─╯ d2
│ ● d1
●─╯ m1
`,
	},
	{
		"an old branch whose fork point was not loaded stays down among the old commits",
		{"m3 m2", "m2 m1", "s2 s1", "m1", "s1"},
		{"m3=main", "s2=stale"},
		.Cluster,
		false,
		`
● m3
● m2
● m1
● s2
● s1
`,
	},
	{
		"criss-cross merges: the edge that cannot drop into a line gets a column of its own",
		{"a3 a2 b2", "b3 b2 a2", "a2 a1", "b2 b1", "b1 a1", "a1"},
		{"a3=main", "b3=other"},
		.Cluster,
		false,
		`
○─╮ a3
├─┼─○ b3
│ ╰─● b2
│   ● b1
●   │ a2
●───╯ a1
`,
	},
}

@(test)
graphs :: proc(t: ^testing.T) {
	for c in cases do testing.expectf(t, render(c.history, c.tips, c.sort, c.reserve) == c.graph, "%s\nwant:%s\ngot:%s", c.about, c.graph, render(c.history, c.tips, c.sort, c.reserve))
}

@(test)
filter :: proc(t: ^testing.T) {
	context.allocator = context.temp_allocator
	rules := []gkg.Rule{gkg.rule_parse("# comment"), gkg.rule_parse("origin/"), gkg.rule_parse("!origin/main"), gkg.rule_parse("remotes/me"), gkg.rule_parse("*/wip")}
	expect := [][2]string{ // ref path, "hidden" or "shown"
		{"remotes/origin/feature/x", "hidden"},
		{"remotes/origin/main", "shown"},
		{"remotes/me/topic", "hidden"},
		{"heads/me/topic", "shown"},
		{"heads/me/wip/idea", "hidden"},
		{"heads/main", "shown"},
	}
	for e in expect {
		kind: gkg.Ref_Kind = .Remote if strings.has_prefix(e[0], "remotes/") else .Head
		ref := gkg.Ref{kind = kind, path = e[0], name = e[0][len(gkg.ref_prefixes[kind]):]}
		testing.expectf(t, gkg.is_hidden(rules, ref) == (e[1] == "hidden"), "%s should be %s", e[0], e[1])
	}
}
