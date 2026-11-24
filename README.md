# git-kitty-graph

A git history graph for the terminal that **clusters commits per branch** and
keeps **every branch on one straight line**.

![git-kitty-graph showing a small repository](doc/screenshot.png)

Most graph views sort purely by date, which interleaves branches and makes
their lines wander from column to column. Here a branch's commits stay
together, right above the commit they forked from, and a line never changes
column. `main`/`master` is always gold and `dev`/`develop` always silver;
every other branch gets a colour derived from its name.

## Features

- **Pixel graph, one cell per lane** through the kitty graphics protocol,
  Sixel or iTerm2 inline images, picked by asking the terminal. A box-drawing
  fallback (with Nerd Font branch glyphs, or plain) works everywhere.
- **Branch filter, gitignore-style**: hide `origin`, keep `!origin/main`. Edit
  it in a popup with one tab per remote, or as a text file in your editor.
- **People**: author and `Co-authored-by` pictures, linked to their GitHub or
  GitLab profile. Looked up in the background and cached; coding assistants
  and bots get their own picture.
- **Readable rows**: branch labels as pills, `type(scope): subject` commits
  highlighted, optional columns for date, author, and files/lines changed.
- **Fast**: loads a first stretch of history and more as you scroll; about
  0.1 s to the first frame on a repository of 24,000 commits.
- **One small binary** for Linux, macOS and Windows. Needs only `git`, and
  `curl` for the lookups.

## Install

Needs the [Odin](https://odin-lang.org) compiler.

    ./build.sh
    ./git-kitty-graph --install

`--install` links the binary into `~/.local/bin` and adds two git aliases:
`git graph` for everything and `git glog` for the log view (HEAD and its
ancestors only, like `git log`). Existing aliases of those names are kept
aside and restored by `--uninstall`.

Cross-builds from Linux, using zig to link: `./build-macos.sh` (arm64, amd64
and universal) and `./build-windows.sh`. The Windows and macOS builds have
not been run on those systems yet.

## Keys

The bar at the bottom lists them; the essentials:

| Key | |
|---|---|
| arrows `j` `k`, PgUp/PgDn `ctrl-u` `ctrl-d`, Home/End, mouse | move, click to select |
| `Space` / `Enter` | commit overview / full diff |
| `p` `P` | jump to the parent / to what a merge merged |
| `c` | jump to HEAD |
| `s` | sort: clustered by first, most recent or average commit, or by date |
| `v` | view: everything, or only HEAD's history |
| `f` / `e` | filter branches in a popup / in your editor |
| `h` `a` `d` `x` | hash, author, date, changes columns |
| `l` | own lanes: `main`, `dev` and stacked branches never share a column |
| `y` / `b` | copy the hash / the branch name |
| `o` | settings: backend, shading, glow, column width, ... |
| `r` / `q` | reload / quit |

Drag the right edge of the hash or author column to resize it. Settings are
remembered in `~/.config/git-kitty-graph/settings`.

## Filtering branches

The filter lives in `.git/kitty-graph-filter`, one pattern per line. A pattern
hides the refs it matches and everything below them, `!` shows them again,
and the last matching line wins:

    origin               # hide everything on the remote origin...
    !origin/main         # ...except this one
    */wip                # * matches within one path component
    remotes/mcourteaux   # the remote, not the branches named mcourteaux/...

## Terminals

| Terminal | Graph drawn with |
|---|---|
| kitty | kitty graphics |
| WezTerm, Rio | kitty graphics; Sixel and inline images also work |
| Ghostty, Konsole, foot, xterm, iTerm2 | whatever they report (untested) |
| Windows (Rio, WezTerm) | inline images: the only protocol the Windows console layer lets through (untested) |
| anything else | box-drawing characters |

`--kitty`, `--sixel`, `--iterm` and `--unicode` force one. Icons and the
rounded label ends are Nerd Font glyphs; kitty has them built in.

## Privacy

To find user names and pictures, author e-mail addresses are sent to the
GitHub API, and a hash of the address to Gravatar when GitHub knows nobody.
Results are cached in `~/.cache/git-kitty-graph`. `--offline` uses the cache
only. Set `GH_TOKEN` (for instance `GH_TOKEN=$(gh auth token)`) to lift
GitHub's rate limits.

## How the layout works

1. **Lines.** Branch heads claim first-parent history in order of priority:
   main, dev, local branches, remote ones. What is left over are merged and
   deleted branches, which become lines of their own.
2. **Rows.** A depth-first topological sort that stays on a line as long as
   it can and puts a branch directly above its fork point. A line is only
   interrupted where that lets a merge drop straight into the line it merges
   instead of needing an extra column.
3. **Columns.** Every line takes the leftmost column that is free for its
   whole length, so lines that do not overlap share one.

The code is about 3,500 lines of Odin in `src/`, table-driven where it can
be: colours, keys, forges, terminals and settings are each a table. The
layout is in `src/graph.odin`; `odin test tests` runs its tests.
