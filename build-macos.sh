#!/bin/sh
# Cross-builds git-kitty-graph for macOS from Linux, for Apple Silicon (arm64) and Intel (amd64),
# and joins the two into one universal binary. Odin compiles to object files and zig, which
# brings the macOS system library along and signs what it links, links them.
# On a Mac itself: ./build.sh.
set -e
cd "$(dirname "$0")"
tmp=$(mktemp -d)
trap 'rm -r "$tmp"' EXIT
for target in arm64:aarch64 amd64:x86_64; do
	arch=${target%%:*}
	odin build src -target:darwin_$arch -build-mode:obj -out:"$tmp/gkg-$arch.o" -o:speed -vet "$@"
	zig cc -target ${target#*:}-macos.11.0 -O2 "$tmp/gkg-$arch.o" -o git-kitty-graph-macos-$arch -lSystem
done
# One file for both kinds of Mac, where the tool for that is around (it comes with LLVM).
lipo=$(command -v llvm-lipo || command -v lipo || true)
if [ -n "$lipo" ]; then
	"$lipo" -create git-kitty-graph-macos-arm64 git-kitty-graph-macos-amd64 -output git-kitty-graph-macos
fi
