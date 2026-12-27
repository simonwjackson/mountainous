# shellcheck shell=bash
# Nix runs this before each build (`pre-build-hook`): it notes the count for after.sh.
mkdir -p "$notes" && echo "$count" >"$notes/$(basename "$1")"
