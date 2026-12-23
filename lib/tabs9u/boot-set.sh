# Shared by recovery and installBootLoader. Never accept a destination path.
parts='boot init_boot vendor_boot dtbo'
size() {
  case "$1" in
    boot|vendor_boot) echo 100663296 ;;
    init_boot) echo 8388608 ;;
    dtbo) echo 16777216 ;;
    *) return 1 ;;
  esac
}
partition() {
  node=$(readlink -f "$byname/$1") || return 1
  [ -b "$node" ] || return 1
  sys=/sys/class/block/${node##*/}
  [ -f "$sys/partition" ] && grep -Fxq "PARTNAME=$1" "$sys/uevent" || return 1
  echo "$node"
}
boot_device() {
  bytes=$(size "$1") || return 1
  device=$(partition "$1") || return 1
  [ "$(blockdev --getsize64 "$device")" = "$bytes" ] || return 1
  echo "$device"
}
backup() {
  (cd "$images" && sha256sum -c SHA256SUMS)
  mkdir "$save"
  for part in $parts; do
    dev=$(boot_device "$part")
    [ "$(stat -c%s "$images/$part.img")" = "$(size "$part")" ]
    dd if="$dev" of="$save/$part.img" bs=1M
    cmp "$dev" "$save/$part.img"
  done
  (cd "$save" && sha256sum ./*.img > SHA256SUMS)
  sync
}
flash() {
  for part in $parts; do
    dev=$(boot_device "$part")
    dd if="$images/$part.img" of="$dev" bs=1M conv=fsync
    blockdev --flushbufs "$dev"
    cmp "$images/$part.img" "$dev"
  done
}
