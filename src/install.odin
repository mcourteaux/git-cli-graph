package gcg

import "core:fmt"
import "core:os"
import "core:strings"

// Makes the program available from git: a link to it on the PATH, and the git aliases "graph"
// (everything) and "glog" (the log view). An alias of that name that exists already is kept
// under another name, and put back by --uninstall. On Windows, where links are not for
// everybody, the aliases name the program by its full path.

// This used to be git-kitty-graph. What still has the name from then (the settings, the cache,
// a filter) is taken along: `path` is where it should be now.
OLD_NAME :: "kitty-graph"
NEW_NAME :: "cli-graph"

adopt :: proc(path: string) {
	at := strings.last_index(path, NEW_NAME)
	if at < 0 || os.exists(path) do return
	old := strings.concatenate({path[:at], OLD_NAME, path[at + len(NEW_NAME):]}, context.temp_allocator)
	if os.exists(old) do _ = os.rename(old, path)
}

INSTALL_DIR  :: ".local/bin" // below the home directory
INSTALL_NAME :: "git-cli-graph"

Alias :: struct {
	name, arguments, kept: string, // "git <name>" runs the program with these arguments; what was there goes to "git <kept>"
}
aliases := [?]Alias{{"graph", "", "graph-log"}, {"glog", " --mode=log", "glog-old"}}

install :: proc(remove: bool) -> (ok: bool) {
	context.allocator = context.temp_allocator
	dir := strings.concatenate({os.get_env("HOME", context.allocator), "/", INSTALL_DIR})
	link := strings.concatenate({dir, "/", INSTALL_NAME})
	program, no_path := os.get_executable_path(context.allocator)
	command := "!" + INSTALL_NAME
	when ODIN_OS == .Windows {
		slashes, _ := strings.replace_all(program, "\\", "/")
		command = strings.concatenate({"!\"", slashes, "\""})
	}

	if remove {
		// Only what --install made: a link, and aliases that are ours.
		if _, is_link := os.read_link(link, context.allocator); is_link == nil && os.remove(link) == nil {
			fmt.println("removed", link)
		}
		for a in aliases {
			key, kept_key := strings.concatenate({"alias.", a.name}), strings.concatenate({"alias.", a.kept})
			now, _ := git("config", "--global", "--get", key)
			if now != strings.concatenate({command, a.arguments}) do continue
			if kept, has_kept := git("config", "--global", "--get", kept_key); has_kept {
				git("config", "--global", key, kept)
				git("config", "--global", "--unset", kept_key)
				fmt.printfln("\"git %s\" is what it was before: %s", a.name, kept)
			} else {
				git("config", "--global", "--unset", key)
				fmt.printfln("removed the alias \"git %s\"", a.name)
			}
		}
		return true
	}

	if no_path != nil {
		fmt.eprintln("git-cli-graph: could not find out where this program is")
		return false
	}
	if ODIN_OS != .Windows && program != link {
		if os.make_directory_all(dir) != nil && !os.exists(dir) {
			fmt.eprintln("git-cli-graph: could not make", dir)
			return false
		}
		if _, is_link := os.read_link(link, context.allocator); is_link == nil do os.remove(link)
		if os.symlink(program, link) != nil {
			fmt.eprintfln("git-cli-graph: could not link %s to %s (is there a file in the way?)", link, program)
			return false
		}
		fmt.println("linked", link, "->", program)
	}
	if ODIN_OS != .Windows && !strings.contains(strings.concatenate({":", os.get_env("PATH", context.allocator), ":"}), strings.concatenate({":", dir, ":"})) {
		fmt.println("note:", dir, "is not on your PATH yet")
	}

	for a in aliases {
		key, kept_key := strings.concatenate({"alias.", a.name}), strings.concatenate({"alias.", a.kept})
		ours := strings.concatenate({command, a.arguments})
		now, _ := git("config", "--global", "--get", key)
		if now != ours {
			if _, has_kept := git("config", "--global", "--get", kept_key); now != "" && !has_kept {
				git("config", "--global", kept_key, now)
				fmt.printfln("your alias \"git %s\" is now \"git %s\": %s", a.name, a.kept, now)
			}
			if _, set := git("config", "--global", key, ours); !set {
				fmt.eprintfln("git-cli-graph: could not set the git alias \"%s\"", a.name)
				return false
			}
		}
		fmt.printfln("\"git %s\" now opens this program%s", a.name, " in its log view" if a.arguments != "" else "")
	}
	return true
}
