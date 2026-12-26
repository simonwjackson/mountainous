# `nix` for the agents on a machine that builds nothing. `nix build` runs on a
# builder (nix-build-there.py); every other command goes on as it is.
#   NIX_FRONT=off nix build ...   the plain command
if [ "${1:-}" = build ] && [ "${NIX_FRONT:-}" != off ]; then
  shift
  exec @python@ @there@ @config@ "$@"
fi
exec @nix@ "$@"
