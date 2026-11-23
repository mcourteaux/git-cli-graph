#!/bin/sh
# Builds the single binary. Put it on your PATH to also get "git kitty-graph".
set -e
cd "$(dirname "$0")"
odin build src -out:git-kitty-graph -o:speed -vet "$@"
