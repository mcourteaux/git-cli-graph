package gkg

import "core:fmt"
import "core:os"
import "core:strings"

// Makes the program available as "git graph": a link to it on the PATH, and a git alias.
// An alias "graph" that exists already is kept under another name, and put back by --uninstall.

INSTALL_DIR  :: ".local/bin" // below the home directory
INSTALL_NAME :: "git-kitty-graph"
ALIAS        :: "alias.graph"
ALIAS_KEPT   :: "alias.graph-log"
ALIAS_VALUE  :: "!" + INSTALL_NAME

install :: proc(remove: bool) -> (ok: bool) {
	context.allocator = context.temp_allocator
	dir := strings.concatenate({os.get_env("HOME", context.allocator), "/", INSTALL_DIR})
	link := strings.concatenate({dir, "/", INSTALL_NAME})
	alias, _ := git("config", "--global", "--get", ALIAS)
	kept, has_kept := git("config", "--global", "--get", ALIAS_KEPT)

	if remove {
		// Only what --install made: a link, and an alias that is ours.
		if _, is_link := os.read_link(link, context.allocator); is_link == nil && os.remove(link) == nil {
			fmt.println("removed", link)
		}
		if alias == ALIAS_VALUE {
			if has_kept {
				git("config", "--global", ALIAS, kept)
				git("config", "--global", "--unset", ALIAS_KEPT)
				fmt.println("\"git graph\" is what it was before:", kept)
			} else {
				git("config", "--global", "--unset", ALIAS)
				fmt.println("removed the alias \"git graph\"")
			}
		}
		return true
	}

	program, no_path := os.get_executable_path(context.allocator)
	if no_path != nil || os.make_directory_all(dir) != nil && !os.exists(dir) {
		fmt.eprintln("git-kitty-graph: could not find out where this program is, or make", dir)
		return false
	}
	if program != link {
		if _, is_link := os.read_link(link, context.allocator); is_link == nil do os.remove(link)
		if os.symlink(program, link) != nil {
			fmt.eprintfln("git-kitty-graph: could not link %s to %s (is there a file in the way?)", link, program)
			return false
		}
		fmt.println("linked", link, "->", program)
	}
	if !strings.contains(strings.concatenate({":", os.get_env("PATH", context.allocator), ":"}), strings.concatenate({":", dir, ":"})) {
		fmt.println("note:", dir, "is not on your PATH yet")
	}

	if alias != ALIAS_VALUE {
		if alias != "" && !has_kept {
			git("config", "--global", ALIAS_KEPT, alias)
			fmt.println("your alias \"git graph\" is now \"git graph-log\":", alias)
		}
		if _, set := git("config", "--global", ALIAS, ALIAS_VALUE); !set {
			fmt.eprintln("git-kitty-graph: could not set the git alias")
			return false
		}
	}
	fmt.println("\"git graph\" and \"git kitty-graph\" now open this program")
	return true
}
