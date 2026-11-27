#!/bin/sh
# Builds the single binary. Put it on your PATH to also get "git cli-graph".
set -e
cd "$(dirname "$0")"
odin build src -out:git-cli-graph -o:speed -vet "$@"
