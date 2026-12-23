# The guarded boot-set code. The TWRP installer, restore.sh and the NixOS
# switch hook all source this file. It needs bash: mksh has 32-bit numbers.
#
# The caller defines say(). `if f` and `f || ...` switch `set -e` off inside f,
# so every command here tests its own result. One test per line: `[ a ] && [ b ]`
# does not stop a `set -e` script when [ a ] fails.
parts='boot init_boot vendor_boot dtbo'
saved=
outcome=${outcome:-The boot set was not changed.}
if command -v getprop >/dev/null; then
  byname=/dev/block/by-name
else
  byname=/dev/disk/by-partlabel
fi

# Usage: test || refuse "reason" || return 1
refuse() {
  say "ERROR: $*"
  return 1
}

size() {
  case "$1" in
    boot|vendor_boot) echo 100663296 ;;
    init_boot) echo 8388608 ;;
    dtbo) echo 16777216 ;;
    *) return 1 ;;
  esac
}

check_model() {
  if command -v getprop >/dev/null; then
    model=$(getprop ro.boot.em.model)
    [ "$model" = SM-X910 ] || refuse "this tablet is '$model', not SM-X910" || return 1
    # TWRP-gts9u-V2.img reports gts9u. Its own model property is SM-X710.
    device=$(getprop ro.product.device)
    case "$device" in
      gts9u|gts9uwifi) ;;
      *) refuse "this TWRP is for '$device', not gts9u" || return 1 ;;
    esac
    slot=$(getprop ro.boot.slot_suffix)
    [ -z "$slot" ] || refuse "this tablet has boot slots ($slot)" || return 1
    return 0
  fi
  grep -Fxzq samsung,gts9uwifi /proc/device-tree/compatible ||
    refuse "the device tree is not samsung,gts9uwifi" || return 1
  if grep -Eq '^androidboot.em.model = "SM-X910"$' /proc/bootconfig; then return 0; fi
  if grep -Eq '(^| )androidboot.em.model=SM-X910( |$)' /proc/cmdline; then return 0; fi
  refuse "the bootloader does not report model SM-X910"
}

# Print the block device of a GPT name on the internal UFS storage.
partition() {
  node=$(readlink -f "$byname/$1") || refuse "there is no partition $1" || return 1
  [ -b "$node" ] || refuse "there is no block device for partition $1" || return 1
  sys=/sys/class/block/${node##*/}
  path=$(readlink -f "$sys") || refuse "cannot find $node in sysfs" || return 1
  case "$path" in
    */1d84000.ufshc/*) ;;
    *) refuse "$1 ($node) is not on the internal UFS storage" || return 1 ;;
  esac
  [ -f "$sys/partition" ] || refuse "$node is not a partition" || return 1
  grep -Fxq "PARTNAME=$1" "$sys/uevent" || refuse "$node is not named $1" || return 1
  echo "$node"
}

boot_device() {
  bytes=$(size "$1") || refuse "$1 is not a boot partition" || return 1
  node=$(partition "$1") || return 1
  actual=$(blockdev --getsize64 "$node") || refuse "cannot read the size of $1" || return 1
  [ "$actual" = "$bytes" ] || refuse "$1 has $actual bytes, not $bytes" || return 1
  echo "$node"
}

# $1 = name, $2 = node. A fact that cannot be read is a refusal.
check_writable() {
  sys=/sys/class/block/${2##*/}
  holders=$(ls -A "$sys/holders") || refuse "cannot read what uses $1" || return 1
  [ -z "$holders" ] || refuse "$1 is in use by $holders" || return 1
  id=$(cat "$sys/dev") || refuse "cannot read the device number of $1" || return 1
  case "$id" in
    [0-9]*:[0-9]*) ;;
    *) refuse "cannot read the device number of $1" || return 1 ;;
  esac
  mounts=$(awk -v id="$id" '$3 == id {print $5}' /proc/self/mountinfo) ||
    refuse "cannot read the mounted filesystems" || return 1
  [ -z "$mounts" ] || refuse "$1 is mounted. Unmount first:" $mounts || return 1
  ro=$(blockdev --getro "$2") || refuse "cannot read if $1 is read-only" || return 1
  [ "$ro" = 0 ] || refuse "$1 is read-only" || return 1
}

# All four, before the first write to any of them.
check_boot_partitions() {
  for part in $parts; do
    dev=$(boot_device "$part") || return 1
    check_writable "$part" "$dev" || return 1
  done
}

# Without flags 2 the bootloader rejects these images. Never write vbmeta.
check_vbmeta() {
  dev=$(partition vbmeta) || return 1
  actual=$(blockdev --getsize64 "$dev") || refuse "cannot read the size of vbmeta" || return 1
  [ "$actual" = 131072 ] || refuse "vbmeta has $actual bytes, not 131072" || return 1
  magic=$(dd if="$dev" bs=4 count=1 2>/dev/null | od -An -tx1 | tr -d ' \n')
  [ "$magic" = 41564230 ] || refuse "vbmeta is unreadable or not AVB0" || return 1
  flags=$(dd if="$dev" bs=1 skip=120 count=4 2>/dev/null | od -An -tx1 | tr -d ' \n')
  [ "$flags" = 00000002 ] || refuse "vbmeta has flags '$flags', not 2" || return 1
}

# $1 = directory with the four images and SHA256SUMS.
check_set() {
  for part in $parts; do
    bytes=$(size "$part") || return 1
    actual=$(stat -c%s "$1/$part.img") || refuse "$1/$part.img is missing" || return 1
    [ "$actual" = "$bytes" ] || refuse "$1/$part.img has $actual bytes, not $bytes" || return 1
    grep -Eq "^[0-9a-f]{64}  $part\.img$" "$1/SHA256SUMS" ||
      refuse "$1/SHA256SUMS has no entry for $part.img" || return 1
  done
  (cd "$1" && sha256sum -c SHA256SUMS >/dev/null) || refuse "$1 is damaged" || return 1
}

set_is_current() {
  for part in $parts; do
    dev=$(boot_device "$part") || return 1
    cmp -s "$1/$part.img" "$dev" || return 1
  done
}

# Save the current boot set below $2, before set $1 replaces it. $saved names
# the copy. It stays empty when the partitions already hold $1.
#
# After an interrupted write the partitions hold a mix. The file `unfinished`
# then names the copy from before that write, and that copy stays the way back.
save_current() {
  if set_is_current "$1"; then
    say "The boot set is already correct. Nothing to write."
    rm -f "$2/unfinished"
    return 0
  fi
  if [ -e "$2/unfinished" ]; then
    name=$(cat "$2/unfinished") || refuse "cannot read $2/unfinished" || return 1
    check_set "$2/$name" || return 1
    saved=$2/$name
    say "An earlier write did not finish. The way back is still $saved."
    return 0
  fi
  rm -rf "$2"/tabs9u-boot-*.partial
  new=$2/tabs9u-boot-$(date +%s)
  mkdir "$new.partial" || refuse "cannot write to $2" || return 1
  for part in $parts; do
    dev=$(boot_device "$part") || return 1
    error=$(dd if="$dev" of="$new.partial/$part.img" bs=1M 2>&1) ||
      refuse "cannot save $part (216 MiB must be free): $error" || return 1
    cmp "$dev" "$new.partial/$part.img" || refuse "the copy of $part is wrong" || return 1
  done
  (cd "$new.partial" && sha256sum boot.img init_boot.img vendor_boot.img dtbo.img > SHA256SUMS) ||
    refuse "cannot hash the saved boot set" || return 1
  cp "$tools/boot-set.sh" "$tools/restore.sh" "$new.partial/" ||
    refuse "cannot save the restore script" || return 1
  sync
  mv "$new.partial" "$new" || refuse "cannot finish $new" || return 1
  saved=$new
  say "Saved the current boot set in $saved."
}

# Write each image that differs, and read it back. Do not call this directly
# for a new set: replace_set also repairs a failed write.
write_set() {
  # A lost ADB or SSH session must not stop this half way.
  trap '' HUP INT TERM PIPE
  for part in $parts; do
    dev=$(boot_device "$part") || return 1
    blockdev --flushbufs "$dev" || refuse "cannot flush $part" || return 1
    if cmp -s "$1/$part.img" "$dev"; then continue; fi
    say "Writing $part."
    error=$(dd if="$1/$part.img" of="$dev" bs=1M conv=fsync 2>&1) ||
      refuse "cannot write $part: $error" || return 1
    blockdev --flushbufs "$dev" || refuse "cannot flush $part" || return 1
    cmp "$1/$part.img" "$dev" || refuse "$part reads back differently" || return 1
  done
}

# Replace the current set by $1. On failure put $saved back. $outcome tells the
# user which set the tablet has.
replace_set() {
  [ -n "$saved" ] || return 0
  marker=${saved%/*}/unfinished
  echo "${saved##*/}" > "$marker" || refuse "cannot write $marker" || return 1
  sync
  if write_set "$1"; then
    rm -f "$marker"
    sync
    outcome='The new boot set is complete.'
    return 0
  fi
  say "The new boot set failed. Putting back $saved."
  if write_set "$saved"; then
    rm -f "$marker"
    sync
    outcome='Boot set: previous set restored.'
    return 1
  fi
  outcome="MIXED BOOT SET. DO NOT REBOOT. Try again: bash $saved/restore.sh"
  return 1
}
