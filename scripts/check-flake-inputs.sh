#!/usr/bin/env nix-shell
#!nix-shell -i bash -p jq
# Keep machine-local flake inputs out of published revisions.
#
# A path input is machine-local when it names an absolute path on this
# machine. A relative path inside another input (the lock records its
# `parent`, e.g. korri's ./plugins/steam/engine-host/map) resolves inside that
# input's own source, so it is as portable as the parent and is allowed.
set -eu
# lefthook runs this with plain bash; bring jq along when it is missing.
if ! command -v jq >/dev/null 2>&1; then
  exec nix shell nixpkgs#jq --command bash "$0" "$@"
fi
bad=0
if [ -f flake.nix ] && grep -nE '(^|[^A-Za-z0-9_])url[[:space:]]*=[[:space:]]*"path:' flake.nix; then
  echo 'flake.nix references a local path input.'
  bad=1
fi
if [ -f flake.lock ]; then
  local_paths=$(jq -r '
    .nodes | to_entries[]
    | select(.value.locked.type? == "path")
    | select((.value.parent // null) == null or ((.value.locked.path // "") | startswith("/")))
    | "\(.key): \(.value.locked.path)"' flake.lock)
  if [ -n "$local_paths" ]; then
    echo "$local_paths"
    echo 'flake.lock has a machine-local path input.'
    bad=1
  fi
fi
if [ "$bad" -ne 0 ]; then
  echo 'Refusing to push: replace local path inputs with a git/github ref.' >&2
  echo 'Then run: nix flake update <input>' >&2
  exit 1
fi
