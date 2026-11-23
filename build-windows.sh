#!/bin/sh
# Cross-builds git-kitty-graph.exe for 64-bit Windows from Linux or macOS. Odin compiles to an
# object file (it cannot link for Windows from elsewhere, and only wants to be told where a
# Windows SDK would be), and zig, which brings the Windows libraries along, links it.
# On Windows itself: build.bat.
set -e
cd "$(dirname "$0")"
tmp=$(mktemp -d)
trap 'rm -r "$tmp"' EXIT
mkdir "$tmp/sdk"
odin build src -target:windows_amd64 -windows-sdk-root:"$tmp/sdk" -build-mode:obj -out:"$tmp/gkg.obj" -o:speed -vet "$@"
echo 'int _fltused = 0x9875;' > "$tmp/fltused.c" # what the C runtime of Microsoft's compiler would bring
zig cc -target x86_64-windows-gnu -O2 -s "$tmp/gkg.obj" "$tmp/fltused.c" -o git-kitty-graph.exe \
	-lkernel32 -luser32 -ladvapi32 -lntdll -lws2_32 -lbcrypt -liphlpapi -lshell32 -lole32 -luserenv -lwinmm -lshlwapi
