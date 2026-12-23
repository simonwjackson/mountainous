# NixOS runs this as installBootLoader, with the new system as $1. board.nix
# sets PATH, $images (the new boot set) and $tools (boot-set.sh, restore.sh).
set -euo pipefail
umask 077
system=$(readlink -f "$1")
store=/var/lib/tabs9u
profile=/nix/var/nix/profiles/system
say() { echo "tabs9u: $*" >&2 || true; }
. "$tools/boot-set.sh"

# Does generation $1 belong to the boot set that the tablet has, or that the
# printed restore command puts back?
belongs() {
  if [ -n "$saved" ]; then
    [ "$(sort "$saved/SHA256SUMS")" = "$(sort "$1/tabs9u-images/SHA256SUMS")" ]
  else
    set_is_current "$1/tabs9u-images"
  fi
}

# NixOS moves the system profile before it runs this hook. A system starts only
# with its own boot set, so after a failure the profile must go back.
way_back() {
  say "The system profile already points to the new system. Before any reboot run:"
  for link in $(ls -d "$profile"-*-link | sort -Vr); do
    if [ "$(readlink -f "$link")" = "$system" ]; then continue; fi
    if belongs "$link" 2>/dev/null; then
      number=${link%-link}
      say "  nix-env --profile $profile --switch-generation ${number##*-}"
      return 0
    fi
  done
  say "  nix-env --profile $profile --set $(readlink -f /run/booted-system)"
}

finish() {
  code=$?
  if [ "$code" -eq 0 ]; then return 0; fi
  say "STOPPED. $outcome"
  way_back
}
trap finish EXIT

mkdir -p "$store"
exec 9>"$store/lock"
flock -n 9 || refuse "another switch writes the boot set now" || exit 1
check_model || exit 1
check_set "$images" || exit 1
check_vbmeta || exit 1
check_boot_partitions || exit 1
save_current "$images" "$store" || exit 1
replace_set "$images" || exit 1

# One set is 216 MiB. Keep three.
shopt -s nullglob
sets=("$store"/tabs9u-boot-*[0-9])
while [ "${#sets[@]}" -gt 3 ]; do
  rm -rf "${sets[0]}" || say "Cannot remove ${sets[0]}."
  sets=("${sets[@]:1}")
done
