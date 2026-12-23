#!/sbin/sh
# Put back the boot set in the directory of this script. Each saved set has its
# own copy. In TWRP, or as root on NixOS: bash <directory>/restore.sh
if [ -z "${BASH_VERSION:-}" ]; then
  exec /sbin/bash "$0" "$@"
fi
set -euo pipefail
say() { echo "$*" >&2 || true; }
set=$(dirname "$(readlink -f "$0")")
. "$set/boot-set.sh"
finish() {
  code=$?
  if [ "$code" -ne 0 ]; then say "STOPPED. $outcome"; fi
}
trap finish EXIT

check_model || exit 1
check_set "$set" || exit 1
check_vbmeta || exit 1
check_boot_partitions || exit 1
outcome="MIXED BOOT SET. DO NOT REBOOT. Try again: bash $set/restore.sh"
# Best effort: a read-only card must not block a repair.
echo "${set##*/}" > "$set/../unfinished" || true
write_set "$set" || exit 1
rm -f "$set/../unfinished" || true
sync
say "The tablet has the boot set from $set."
say "The root filesystem must be the one that belongs to it."
