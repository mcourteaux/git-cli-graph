# git-kitty-graph

The history of a git repository as a graph in the terminal, where commits are
clustered per branch instead of sorted purely by date, and where a branch is
always one straight vertical line.

![screenshot](doc/screenshot.png)

## Build and run

    ./build.sh            # needs the Odin compiler; produces ./git-kitty-graph
    odin test tests       # the layout and filter tests

For Windows: `build.bat` there, or `./build-windows.sh` to cross-build
`git-kitty-graph.exe` from Linux (needs zig for linking). It wants a terminal
that speaks escape sequences (Windows Terminal, WezTerm); settings and the
cache go to `%APPDATA%` and `%LOCALAPPDATA%`.

For macOS: `./build.sh` on a Mac, or `./build-macos.sh` to cross-build from
Linux (needs zig as well): `git-kitty-graph-macos-arm64` for Apple Silicon,
`git-kitty-graph-macos-amd64` for Intel, and `git-kitty-graph-macos` with both
in one file. They need macOS 11 or newer. A binary that was downloaded
rather than built on the Mac is held back by macOS until you run
`xattr -d com.apple.quarantine <file>` on it.

`./git-kitty-graph --install` makes it `git graph`, and `git glog` for the
log view (`--mode=log`): it links the binary into `~/.local/bin` and sets
those two git aliases. An alias of that name you already had is kept as
`git graph-log` or `git glog-old`; `--uninstall` puts everything back.

Run `git-kitty-graph` inside a repository. With the binary on your `PATH`,
`git kitty-graph` works too. `--help` lists the few options; when the output
is not a terminal (or with `--print`) the whole graph is written out once.

## What you see

- One row per commit, a dot on the line of its branch. `main`/`master` are
  always gold and `dev`/`develop` always silver (and glow in the kitty
  backend); every other branch gets a
  colour derived from its name, the same on every machine. The text of a
  commit sits on a faint shade of its line's colour.
- A line never changes column. Lines that do not overlap share a column, and
  a branch built on top of another's tip continues in the same column in its
  own colour.
- Four ways to draw the graph, chosen in the settings (`o`, first row) from
  the ones the terminal has, or left to the program: the
  kitty graphics protocol, sixel and iTerm2 inline images (one cell per
  column, real curves, pictures of authors) and box drawing characters (two
  cells per column, works anywhere). The program asks the terminal what it
  can do and prefers kitty graphics, then sixel, then inline images. kitty,
  WezTerm and Rio are tested; other terminals that answer yes (Ghostty,
  Konsole, foot, xterm) should work too. Sixel and inline images have to
  send every picture again with every frame, five to ten times the data of
  kitty graphics: fine locally, noticeable over a slow connection.
- The box drawing graph comes in two styles, chosen in the settings (`o`)
  while the graph is drawn that way. By default it
  uses the branch drawing glyphs of Nerd Fonts (U+F5D0 and on; kitty and
  WezTerm draw them themselves, elsewhere the font has to have them): the
  line runs through every commit, and bends flow into the line they join.
  The plain style needs nothing but box drawing characters: the line runs
  on beside every commit, whose dot hangs on it. In both, the cells of
  `main`/`master` and `dev`/`develop` are faintly lit in their colour.
- On Windows, the console layer between a program and its terminal drops
  kitty graphics and usually sixel too. Inline images get through, so that
  is what is used there in the terminals known to draw them (Rio, WezTerm).
- Ref labels as pills in the colour of their branch (the rounded ends are
  Powerline glyphs: built into kitty, elsewhere they need a Nerd Font). The
  remote branch `origin/main` is shown as `origin:main`, the remote part bold
  and half see-through, so a remote `mcourteaux` and a branch prefix
  `mcourteaux/` are never confused.
- Behind every commit are its author and the people in its `Co-authored-by`
  lines. With a GitHub or GitLab remote each of them is a link to their
  profile (or, when the user name is unknown, to their commits), and the
  hash links to the commit. In the kitty backend they show their picture,
  elsewhere the icon of the forge (a Nerd Font glyph, built into kitty).

### Looking people up

User names come from no-reply addresses, or else from GitHub: first its user
search by e-mail address, which only knows public addresses, then the
commits of the project by that address, which GitHub attributes to an
account even when the address is private. Pictures come from GitHub, or
else from Gravatar, and are drawn round with a pixel of air around them. This happens
in the background, a few people at a time, through `curl`, and everything found (or not found) is
kept in `~/.cache/git-kitty-graph`, so each address is asked for once.
People commit under several addresses, and GitHub does not know all of
them. For an address that leads nowhere, another address that the very same
full name commits under in the repository is tried.

Coding assistants and bots get a face too, from the `assistants` table in
`src/git.odin`: those that sign with an address of their own (Claude,
Gemini, Cursor, Aider, Amp) by the GitHub account that stands for them, and
Copilot and the common bots (dependabot, GitHub Actions, Renovate) by the
picture of their GitHub app. Any other `[bot]` shows a robot: GitHub only
has a generated placeholder for those without asking for the app.

GitHub rations this: 10 searches a minute and 60 commit lookups an hour,
or 30 a minute and 5000 an hour with a token in `GH_TOKEN` or `GITHUB_TOKEN`
(for instance `GH_TOKEN=$(gh auth token)`). `--offline` uses the cache only. Delete the cache
directory to look everybody up afresh.

- `l` gives the fixed branches a column to themselves: the first for
  `main`/`master`, the second for `dev`/`develop` when there is one. A
  branch that continues on top of them, or on top of any other branch, then
  first moves out to a lane of its own. This and the hash, author, date and sort settings are remembered in
  `~/.config/git-kitty-graph/settings`.

- Subjects written as `type(topic): message` (the topic is optional, a `!`
  marks a breaking change) get their type in bold, coloured for the usual
  types (`feat`, `fix`, `docs`, ...), and their topic in italics.
- Space pops up an overview of the selected commit: who, when, the whole
  message and the files it touched. Enter shows the full diff in git's pager.
- `x` adds a column of what each commit changed: files touched, lines added
  and lines deleted (for a merge: what it brought in). git works that out in
  the background, for the commits in view.
- `a` cycles the author column: off, pictures and names, names only, or
  pictures only.
- `v` switches to the log view and back (`--mode=log` starts in it): only
  HEAD and the commits it descends from, by date, as `git log` shows them. `p` jumps to the parent
  of the selected commit, `P` to what a merge merged.
- `d` cycles the date column: off, date and time, or short (the time for
  commits of today, the date for older ones). Times are local.
- The hash and the author columns are as wide as you make them: drag their
  right edge with the mouse. The widths are remembered with the other
  settings (`Hash_Width 12`, `Names_Width 24` in the settings file).

- `o` opens the settings for the finer points, each a number to move with
  the left and right arrows (`u` puts back the usual value): the shading of
  rows and of the selected row, the glow of `main` and `dev` and its reach,
  how solid the remote part of a label is, the width of a graph column in
  the pixel backends, pictures per commit, rows per step of the wheel and
  how many commits to load at first (more are fetched as you scroll down:
  history is loaded a stretch at a time to be there at once). They take effect at once and are kept in the
  settings file under their names (`Row_Shade 0.14`, ...).

The bar at the bottom shows every key beyond moving around (arrows, `j`/`k`,
page up/down or ctrl-u/ctrl-d, home/end, the mouse wheel; a click selects
a commit, or an entry or tab in the filter). As the mouse is reported to the
program, hold shift to select text; links open with ctrl-shift-click in kitty.

## Filtering branches

`f` opens the branches as a tree, split at every `/`, on one tab for the
local branches, one per remote, and one for tags (tab / shift-tab or the
left and right arrows switch). Space shows or hides an entry with everything
below it; the first entry of a remote's tab is the remote as a whole. The result is stored as
plain text in `.git/kitty-graph-filter`, which `e` opens in `$VISUAL` /
`$EDITOR`. It reads like a `.gitignore`:

    origin            # hide everything on the remote origin...
    !origin/main      # ...except this one
    */wip             # * matches within one component
    remotes/mcourteaux  # only the remote, not the branches mcourteaux/...

A pattern hides the refs it matches and everything below them, `!` shows
them again, the last matching line wins. Patterns are tried against both
`origin/main` and the qualified `remotes/origin/main` (`heads/...`,
`tags/...`). Commits only reachable from hidden refs disappear.

## How the layout works (`src/graph.odin`)

1. **Lines.** Branch heads claim first-parent history in order of priority
   (main, dev, local branches, remote ones; older first). What is left over
   are merged-and-deleted branches, which become lines without a name.
2. **Rows.** A depth-first topological sort that stays on a line as long as
   it can and puts a branch directly above the commit it forked from. A line
   is only interrupted where that lets a merge drop straight into the line it
   merges, instead of needing a column of its own. Of several branches that
   leave the same commit the newest goes on top, and `s` cycles through what
   "newest" means: its first commit (`branch`), the most recent commit
   (`recent`) or the average of all commits (`average`) of the branch and
   everything built on top of it. The last stop of `s` is plain date order;
   the rest of the layout is the same in all four.
3. **Columns.** Every line, and every edge that found no line to travel
   along, takes the leftmost column that is free for its whole length; the
   fixed branches choose first.

## Code

| file | |
|---|---|
| `src/graph.odin` | lines, row order, columns; box drawing cells |
| `src/kitty.odin` | rasteriser and kitty graphics protocol |
| `src/sixel.odin` | the same pictures encoded as sixel |
| `src/iterm.odin` | the same pictures as iTerm2 inline images, with a small PNG writer |
| `src/git.odin` | reading refs and commits; forge table |
| `src/filter.odin` | filter rules and the ref tree |
| `src/people.odin` | user names and pictures of authors, looked up in the background |
| `src/tune.odin` | the numbers of the settings popup, and the popup |
| `src/stats.odin` | files and lines changed per commit, asked of git in the background |
| `src/draw.odin` | rows, labels, shortcut bar, popup |
| `src/term.odin` | keys, terminal queries (`term_posix.odin`, `term_windows.odin`: raw mode, size, input) |
| `src/theme.odin` | colours and glyphs |
| `src/main.odin` | state, the key tables, the main loop |

Colours, fixed branches, keys, key sequences, forges and supported terminals
are all tables: adding one is adding a line.
