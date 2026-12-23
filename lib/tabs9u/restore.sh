#!/sbin/sh
# Put back the boot set in the directory of this script. Each saved set has its
# own copy. In TWRP, or as root on NixOS: bash <directory>/restore.sh
if [ -z "${BASH_VERSION:-}" ]; then
  exec /sbin/bash "$0" "$@"
fi
set -euo pipefail
say() { echo "$*" >&2 || true; }
set=$(dirname "$(readlink -f "$0")")
sets=${set%/*}
store=/var/lib/tabs9u # of the switch hook
# A damaged script must not write, so test both before boot-set.sh runs.
for file in boot-set.sh restore.sh; do
  sum=$(sha256sum < "$set/$file") || sum=
  if ! grep -Fxq "${sum%% *}  $file" "$set/SHA256SUMS"; then
    say "ERROR: $set/$file is damaged. Use another saved set. This run wrote nothing."
    exit 1
  fi
done
. "$set/boot-set.sh"
finish() {
  code=$?
  trap '' HUP INT TERM PIPE
  if [ "$code" -ne 0 ]; then say "STOPPED. $outcome"; fi
}
trap finish EXIT
trap 'refuse "a signal stopped the restore" || exit 1' HUP INT TERM

if [ -d "$store" ]; then
  exec 9>"$store/lock"
  flock -n 9 || refuse "a switch writes the boot set now" || exit 1
fi
read_marker "$sets"
check_model || exit 1
check_set "$set" || exit 1
check_vbmeta || exit 1
check_boot_partitions || exit 1
saved=$set
mixed
# Best effort: a read-only card must not block a repair.
write_marker "$sets" "${set##*/}" || say "Cannot write $sets/unfinished."
write_set "$set" || exit 1
clear_marker "$sets"
if [ -d "$store" ]; then clear_marker "$store"; fi
say "The tablet has the boot set from $set."
say "The root filesystem must be the one that belongs to it."
