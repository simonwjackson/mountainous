# shellcheck shell=bash
# Deletes what the agents' builds have registered here and nobody has signed (judge.sh). Nix has it as valid from the moment a
# build ends, a moment before the hook runs. It runs when no build is there: after the agents' daemon, before it, and at boot.
#
# Each note was written before a build (part.sh) and names the outputs that were not here then. One with any signature is good,
# or came from a cache. `nix-store --delete` refuses what somebody holds: then the note stays, and so does the warning.
for note in "$notes"/*.drv; do
  [ -e "$note" ] || continue
  left=
  while read -r path; do
    said=$(nix --extra-experimental-features nix-command path-info --sigs "$path" 2>/dev/null) || continue
    case $said in *:*) continue ;; esac
    if nix-store --delete "$path" >/dev/null 2>&1; then
      echo "$path was cut off before anybody had judged it: deleted"
    else
      left=1
      echo "$path is not to be trusted, and something holds it: nix-store --query --roots $path; nix-store --query --referrers $path" >&2
    fi
  done <"$note"
  [ -n "$left" ] || rm -f "$note"
done
