# NixOS runs this as installBootLoader, with the new system as $1. board.nix
# sets PATH, $images (the new boot set) and $tools (boot-set.sh, restore.sh).
set -euo pipefail
umask 077
system=$(readlink -f "$1")
booted=$(readlink -f /run/booted-system)
store=/var/lib/tabs9u
profile=/nix/var/nix/profiles/system
say() { echo "tabs9u: $*" >&2 || true; }
. "$tools/boot-set.sh"

image_sums() { grep '\.img$' "$1/SHA256SUMS" | sort; }

# Does system $1 belong to the boot set that the tablet has, or that the printed
# restore command puts back?
belongs() {
  if [ -n "$saved" ]; then
    [ "$(image_sums "$saved")" = "$(image_sums "$1/tabs9u-images")" ]
  else
    set_is_current "$1/tabs9u-images"
  fi
}

# NixOS moves the system profile before it runs this hook. A system starts only
# with its own boot set, so after a failure the profile must go back.
way_back() {
  local link links= number
  say "The system profile already points to the new system."
  # The booted system first: a newer one can have been rolled back for a reason.
  for link in $(ls -d "$profile"-*-link | sort -Vr); do
    case "$(readlink -f "$link")" in
      "$system") ;;
      "$booted") links="$link $links" ;;
      *) links="$links $link" ;;
    esac
  done
  for link in $links; do
    if belongs "$link" 2>/dev/null; then
      number=${link%-link}
      say "Before any reboot run:"
      say "  nix-env --profile $profile --switch-generation ${number##*-}"
      return 0
    fi
  done
  say "WARNING: no other installed system belongs to this boot set."
  say "Do not reboot before both commands work:"
  say "  nix-env --profile $profile --set $booted"
  say "  $profile/bin/switch-to-configuration boot"
}

finish() {
  code=$?
  trap '' HUP INT TERM PIPE
  if [ "$code" -eq 0 ]; then return 0; fi
  say "STOPPED. $outcome"
  way_back
}
trap finish EXIT
trap 'refuse "a signal stopped the switch hook" || exit 1' HUP INT TERM

mkdir -p "$store"
exec 9>"$store/lock"
flock -n 9 || refuse "another switch or restore writes the boot set now" || exit 1
read_marker "$store" "$booted/tabs9u-images"
check_model || exit 1
check_set "$images" || exit 1
check_vbmeta || exit 1
check_boot_partitions || exit 1
save_current "$images" "$store" || exit 1
replace_set "$images" "$store" || exit 1

# One set is 216 MiB. Keep the set just saved and two others. The clock can be
# wrong, so the newest set does not always have the highest number.
if [ -z "$saved" ]; then exit 0; fi
sets=()
for set in "$store"/tabs9u-boot-*[0-9]; do
  if [ "$set" != "$saved" ]; then sets+=("$set"); fi
done
while [ "${#sets[@]}" -gt 2 ]; do
  rm -rf "${sets[0]}" || say "Cannot remove ${sets[0]}."
  sets=("${sets[@]:1}")
done
