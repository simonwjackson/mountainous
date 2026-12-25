# The boot-mode flag of Samsung's bootloader, on NixOS as root.
#   param-boot.sh show | recovery | normal
# It is byte 0 of the partition `param` (the port, docs/development-notes.md): 02 starts
# the recovery at each start, also after a power-off, until the byte is 00 again. Only this
# byte is written, and only over 00 or 02. The tests give a file in TABS9U_TEST_PARAM.
set -euo pipefail
dev=${TABS9U_TEST_PARAM:-/dev/disk/by-partlabel/param}
stop() { echo "tabs9u: ERROR: $*" >&2; exit 1; }
if [ -z "${TABS9U_TEST_PARAM:-}" ]; then
  node=$(readlink -f "$dev") || stop "there is no partition param"
  [ -b "$node" ] || stop "there is no partition param"
  case "$(readlink -f "/sys/class/block/${node##*/}")" in
    */1d84000.ufshc/*) ;;
    *) stop "param is not on the internal storage" ;;
  esac
  [ "$(blockdev --getsize64 "$node")" = 10485760 ] || stop "param has another size than on the SM-X910"
  dev=$node # what was checked is what gets written
fi
now() {
  [ -n "${TABS9U_TEST_PARAM:-}" ] || blockdev --flushbufs "$dev"
  head -c 1 "$dev" | od -An -tx1 | tr -d ' \n'
}
byte=$(now)
case "$byte" in 00 | 02) ;; *) stop "the flag is '$byte', not 00 or 02" ;; esac
case "${1:-}" in
  show) echo "$byte"; exit 0 ;;
  recovery) want=02 ;;
  normal) want=00 ;;
  *) echo "use: param-boot.sh show|recovery|normal" >&2; exit 2 ;;
esac
if [ "$byte" != "$want" ]; then
  printf "\\x$want" | dd of="$dev" bs=1 count=1 conv=notrunc,fsync status=none
fi
[ "$(now)" = "$want" ] || stop "the flag is $(now), not $want"
echo "$want"
