@echo off
rem Builds git-cli-graph.exe on Windows (needs the Odin compiler and the MSVC build tools).
odin build src -out:git-cli-graph.exe -o:speed -vet %*
