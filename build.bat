@echo off
rem Builds git-kitty-graph.exe on Windows (needs the Odin compiler and the MSVC build tools).
odin build src -out:git-kitty-graph.exe -o:speed -vet %*
