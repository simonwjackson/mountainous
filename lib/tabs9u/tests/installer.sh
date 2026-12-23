# The TWRP installer and restore.sh against a fake tablet. ZIPS has
# userdata.zip and linuxroot.zip. ROOT is the root image inside them.
. "$TESTS/fake-tablet.sh"

twrp() {
  new_tablet twrp "$1"
  zip=/external_sd/installer.zip
  cp "$ZIPS/${2:-userdata}.zip" "$r$zip"
  chmod u+w "$r$zip"
  add_partition linuxroot sda35 35 604793434112
  printf '%s\n' ro.boot.em.model=SM-X910 ro.product.device=gts9u ro.boot.slot_suffix= > "$r/fake/props"
  # Measured by the port: the SD slot reports removable=0.
  mkdir -p "$r/sys/block/mmcblk0/device"
  echo SD > "$r/sys/block/mmcblk0/device/type"
  echo 0 > "$r/sys/block/mmcblk0/removable"
  : > "$r/dev/block/mmcblk0p1"
  echo '/dev/block/mmcblk0p1 /external_sd exfat rw 0 0' >> "$r/proc/mounts"
  echo 'fake private key' > "$r/tmp/ssh_host_ed25519_key"
  for name in qcom/a740_zap.mdt qcom/a740_sqe.fw qcom/gmu_gen70200.bin qcom/sm8550/adsp.mdt \
    qcom/sm8550/adsp_dtb.mdt qca/hmtbtfw20.tlv qca/hmtnv20.b21 ath12k/WCN7850/hw2.0/amss.bin \
    ath12k/WCN7850/hw2.0/m3.bin ath12k/WCN7850/hw2.0/board-2.bin; do
    mkdir -p "$r/tmp/firmware/${name%/*}"
    echo "$name" > "$r/tmp/firmware/$name"
  done
}

twrp_path=/system/bin
in_twrp() {
  rc=0
  timeout 300 chroot "$r" /system/bin/env -i PATH=/stubs:/sbin:$twrp_path TMPDIR=/tmp "$@" \
    > "$r/log" 2>&1 || rc=$?
}
# TWRP copies update-binary to /tmp and starts it with: 3 <fd> <zip>.
install() {
  : > "$r/proc/self/fd/3"
  unzip -p "$r$zip" META-INF/com/google/android/update-binary > "$r/tmp/update-binary"
  chmod +x "$r/tmp/update-binary"
  in_twrp /tmp/update-binary 3 3 "$zip"
}
# One message can have more lines, for example the error text of dd.
shown() { sed 's/^ui_print//' "$r/proc/self/fd/3" | tr '\n' ' ' | grep -E "$1" >/dev/null; }
screen() { shown "$1" || fail "the screen does not show: $1"; }
unscreen() { if shown "$1"; then fail "the screen shows: $1"; fi; }

# The installer must stop with this reason before any write.
refused() {
  local before
  before=$(partition_hashes)
  install
  [ "$rc" -ne 0 ] || fail "the installer returned 0"
  screen "ERROR: .*$1"
  screen 'STOPPED while '
  screen 'Nothing was written\.'
  [ ! -s "$r/fake/writes" ] || fail "it wrote to a partition"
  [ "$(partition_hashes)" = "$before" ] || fail "a partition changed"
  # Each line needs an empty ui_print, or TWRP joins it with the next one.
  awk 'NR % 2 == 0 && $0 != "ui_print" {exit 1} END {exit NR % 2}' "$r/proc/self/fd/3" ||
    fail "a message has no line end"
  if find "$r/tmp" -maxdepth 1 -name 'tabs9u.*' | grep -q .; then fail "it left files in /tmp"; fi
  ok
}

# e2fsck sets the check time in the superblock, so skip the first 8 KiB.
root_is_new() { cmp -s -i 8192 -n "$(($(stat -c%s "$ROOT") - 8192))" "$(node_of "$1")" "$ROOT"; }

installs() {
  local target=$1 set
  install
  [ "$rc" -eq 0 ] || fail "the installer returned $rc"
  root_is_new "$target" || fail "$target does not have the root image"
  boot_set_is "$NEW" || fail "the boot set is not the new one"
  [ "$(stat -c%a "$r/fake/root/etc/ssh")" = 755 ] || fail "/etc/ssh is not 0755"
  [ "$(stat -c%a "$r/fake/root/lib/firmware")" = 755 ] || fail "/lib/firmware is not 0755"
  [ "$(stat -c%a "$r/fake/root/etc/ssh/ssh_host_ed25519_key")" = 600 ] || fail "the host key is not 0600"
  cmp "$r/tmp/ssh_host_ed25519_key" "$r/fake/root/etc/ssh/ssh_host_ed25519_key" || fail "wrong host key"
  diff -r "$r/tmp/firmware" "$r/fake/root/lib/firmware" || fail "wrong firmware"
  set=$(saved_sets "$r/external_sd")
  [ "$(echo "$set" | wc -l)" = 1 ] || fail "there is not one saved set"
  (cd "$set" && sha256sum -c --quiet SHA256SUMS) || fail "the saved set is damaged"
  cmp "$OLD/boot.img" "$set/boot.img" || fail "the saved set is not the old one"
  [ ! -e "$r/external_sd/unfinished" ] || fail "the unfinished marker is still there"
  ok
}

good_installs() {
  twrp "installs on 1 TB userdata from an SD slot with removable=0"
  installs userdata
  root_is_new linuxroot && fail "it wrote linuxroot too"
  twrp "installs on linuxroot with device gts9uwifi" linuxroot
  sed -i 's/device=gts9u$/device=gts9uwifi/' "$r/fake/props"
  installs linuxroot
  root_is_new userdata && fail "it wrote userdata too"

  twrp "does not save or write a boot set that is already correct"
  for part in $parts; do cp --sparse=always "$NEW/$part.img" "$(node_of "$part")"; done
  install
  [ "$rc" -eq 0 ] || fail "the installer returned $rc"
  [ "$(cat "$r/fake/writes")" = /dev/block/sda34 ] || fail "it wrote more than userdata"
  [ -z "$(saved_sets "$r/external_sd")" ] || fail "it saved a boot set"
  ok
}

wrong_tablet() {
  twrp "refuses the 5G model"; sed -i s/SM-X910/SM-X916/ "$r/fake/props"
  refused "this tablet is 'SM-X916', not SM-X910"
  twrp "refuses an absent model"; sed -i /em.model/d "$r/fake/props"
  refused "this tablet is '', not SM-X910"
  twrp "refuses a recovery for another tablet"; sed -i 's/=gts9u$/=gts8u/' "$r/fake/props"
  refused "this TWRP is for 'gts8u'"
  twrp "refuses a tablet with slots"; sed -i 's/suffix=/suffix=_a/' "$r/fake/props"
  refused "boot slots"
  twrp "refuses a TWRP without a command"
  mkdir "$r/fake/bin"
  for name in "$USERLAND"/system/bin/*; do ln -s "/system/bin/${name##*/}" "$r/fake/bin/"; done
  rm "$r/fake/bin/od"
  twrp_path=/fake/bin
  refused "this TWRP has no command od"
  twrp_path=/system/bin
  twrp "says so when TWRP has no bash"; rm "$r/sbin/bash"
  install
  [ "$rc" -ne 0 ] || fail "it returned 0"
  screen 'ERROR: this TWRP has no /sbin/bash\. Nothing was written'
  [ ! -s "$r/fake/writes" ] || fail "it wrote to a partition"
  ok
}

wrong_medium() {
  twrp "refuses a ZIP on the target"
  mkdir -p "$r/data/media/0"
  mv "$r$zip" "$r/data/media/0/installer.zip"; zip=/data/media/0/installer.zip
  echo '/dev/block/sda34 /data/media/0 f2fs rw 0 0' >> "$r/proc/mounts"
  refused 'the ZIP is on sda34, which is not a microSD card'
  twrp "refuses a ZIP in a directory that is not a mount point"
  mkdir "$r/sideload"; mv "$r$zip" "$r/sideload/package.zip"; zip=/sideload/package.zip
  refused '/sideload is not a mounted card'
  twrp "refuses an mmc device that is not SD"; echo MMC > "$r/sys/block/mmcblk0/device/type"
  refused "of type 'MMC', not SD"
  twrp "refuses an unreadable medium type"; rm "$r/sys/block/mmcblk0/device/type"
  refused 'cannot read the type of mmcblk0p1'
  twrp "refuses two filesystems mounted on the card directory"
  echo '/dev/block/sda34 /external_sd f2fs rw 0 0' >> "$r/proc/mounts"
  refused 'not a microSD card|no single device'
  twrp "refuses a full card"; touch "$r/fake/card-full"
  refused 'cannot save boot .*No space left'
}

wrong_target() {
  twrp "refuses a target that is too small"; echo 8388608 > "$r/fake/getsize64/sda34"
  refused 'userdata has 8388608 bytes, and the system needs'
  twrp "refuses an unreadable target size"; : > "$r/fake/getsize64/sda34"
  refused 'cannot read the size of userdata'
  twrp "refuses a mounted target"
  echo '2 1 259:34 / /data rw - f2fs /dev/block/sda34 rw' >> "$r/proc/self/mountinfo"
  echo '3 1 259:34 /media /sdcard rw - f2fs /dev/block/sda34 rw' >> "$r/proc/self/mountinfo"
  refused 'userdata is mounted\. Unmount first: /data /sdcard'
  twrp "refuses unreadable mounts"; rm "$r/proc/self/mountinfo"
  refused 'cannot read the mounted filesystems'
  twrp "refuses a target with a holder"; touch "$r$ufs/sda34/holders/dm-3"
  refused 'userdata is in use by dm-3'
  twrp "refuses unreadable holders"; rmdir "$r$ufs/sda34/holders"
  refused 'cannot read what uses userdata'
  twrp "refuses an empty device number"; : > "$r$ufs/sda34/dev"
  refused 'cannot read the device number of userdata'
  twrp "refuses a read-only target"; echo 1 > "$r/fake/getro/sda34"
  refused 'userdata is read-only'
  twrp "refuses a partition on another controller"
  mkdir -p "$r/sys/devices/pci0/usb1/block/sdg"
  mv "$r$ufs/sda34" "$r/sys/devices/pci0/usb1/block/sdg/sda34"
  ln -sfn /sys/devices/pci0/usb1/block/sdg/sda34 "$r/sys/class/block/sda34"
  refused 'userdata \(/dev/block/sda34\) is not on the internal UFS storage'
  twrp "refuses a node with another GPT name"; sed -i s/=userdata/=super/ "$r$ufs/sda34/uevent"
  refused '/dev/block/sda34 is not named userdata'
}

wrong_boot_partitions() {
  twrp "refuses vbmeta without flags 2"; vbmeta_flags '\0\0\0\0'
  refused "vbmeta has flags '00000000', not 2"
  twrp "refuses an unreadable vbmeta"
  echo 131072 > "$r/fake/getsize64/sda24"; : > "$(node_of vbmeta)"
  refused 'vbmeta is unreadable or not AVB0'
  twrp "refuses an absent vbmeta"; rm "$r/dev/block/by-name/vbmeta"
  refused 'there is no (partition|block device for partition) vbmeta'
  for part in $parts; do
    twrp "refuses a read-only $part"
    node=$(readlink "$r/dev/block/by-name/$part")
    echo 1 > "$r/fake/getro/${node##*/}"
    refused "$part is read-only"
  done
  twrp "refuses an unreadable read-only state"; : > "$r/fake/getro/sda23"
  refused 'cannot read if dtbo is read-only'
  twrp "refuses a boot partition with another size"; truncate -s 67108864 "$(node_of boot)"
  refused 'boot has 67108864 bytes, not 100663296'
}

wrong_files() {
  twrp "refuses a missing SSH key"; rm "$r/tmp/ssh_host_ed25519_key"
  refused 'there is no SSH host key at /tmp/ssh_host_ed25519_key'
  twrp "refuses an empty SSH key"; : > "$r/tmp/ssh_host_ed25519_key"
  refused 'there is no SSH host key'
  twrp "refuses missing firmware"; rm -rf "$r/tmp/firmware"
  refused 'there is no firmware file /tmp/firmware/qcom/a740_zap.mdt'
  twrp "refuses incomplete firmware"; rm "$r/tmp/firmware/ath12k/WCN7850/hw2.0/amss.bin"
  refused 'there is no firmware file .*/amss.bin'
  twrp "refuses a corrupt root image"; cp "$ZIPS/corrupt-root.zip" "$r$zip"
  refused 'root.ext4 in the ZIP is damaged'
  twrp "refuses a corrupt boot image"; cp "$ZIPS/corrupt-boot.zip" "$r$zip"
  refused 'is damaged'
  twrp "refuses a ZIP without the shared code"; cp "$ZIPS/no-code.zip" "$r$zip"
  refused '(the ZIP has no|cannot read) boot-set.sh'
}

# Writes to partitions, in order: 1 userdata, 2 boot, 3 init_boot,
# 4 vendor_boot, 5 dtbo.
failed_writes() {
  local set
  twrp "a failed root write leaves the old boot set"; echo 1 > "$r/fake/dd-fail"
  install
  [ "$rc" -ne 0 ] || fail "it returned 0"
  screen 'ERROR: cannot write userdata'
  screen 'The boot set was not changed'
  screen 'userdata is already erased: the old system is gone'
  boot_set_is "$OLD" || fail "the boot set changed"
  ok

  twrp "a damaged new root leaves the old boot set"; echo 4 > "$r/fake/fsck-code"
  install
  [ "$rc" -ne 0 ] || fail "it returned 0"
  screen 'ERROR: the filesystem check of userdata failed with code 4: .*fake damage'
  screen 'userdata is already erased'
  [ ! -e "$r/fake/mounts" ] || fail "it mounted a damaged root"
  boot_set_is "$OLD" || fail "the boot set changed"
  ok

  twrp "a failed umount does not delete the new root"; touch "$r/fake/umount-fail"
  install
  [ "$rc" -ne 0 ] || fail "it returned 0"
  screen 'ERROR: cannot unmount userdata'
  ls "$r"/tmp/tabs9u.*/root/etc/ssh/ssh_host_ed25519_key >/dev/null || fail "it deleted the mounted root"
  boot_set_is "$OLD" || fail "the boot set changed"
  ok

  twrp "the third boot write fails and the old set comes back"; echo 4 > "$r/fake/dd-fail"
  install
  [ "$rc" -ne 0 ] || fail "it returned 0"
  screen 'ERROR: cannot write vendor_boot: .*I/O error'
  screen 'previous set restored'
  screen 'userdata is already erased: the old system is gone'
  unscreen 'MIXED'
  boot_set_is "$OLD" || fail "the old boot set is not back"
  [ ! -e "$r/external_sd/unfinished" ] || fail "the unfinished marker is still there"
  ok

  # The restore writes the damaged part again as write 5.
  twrp "the restore fails too, and a second run repairs the tablet"
  printf '4\n5\n' > "$r/fake/dd-fail"
  install
  [ "$rc" -ne 0 ] || fail "it returned 0"
  screen 'MIXED BOOT SET\. DO NOT REBOOT\.'
  screen 'userdata is already erased'
  unscreen 'previous set restored'
  set=$(saved_sets "$r/external_sd")
  [ "$(cat "$r/external_sd/unfinished")" = "${set##*/}" ] || fail "no marker for the way back"
  # Another failed run must not save the mixed set as the way back.
  : > "$r/fake/writes"; echo 3 > "$r/fake/dd-fail"
  install
  screen 'The way back is still /external_sd/tabs9u-boot-'
  screen 'previous set restored'
  [ "$(saved_sets "$r/external_sd")" = "$set" ] || fail "it saved the mixed set"
  boot_set_is "$OLD" || fail "the old boot set is not back"
  ok
}

restores() {
  local set
  twrp "restore.sh repairs a mixed set with the printed command"
  printf '4\n5\n' > "$r/fake/dd-fail"
  install
  rm "$r/fake/dd-fail"
  command=$(sed -n 's/.*Try again: //p' "$r/proc/self/fd/3" | tail -n 1)
  in_twrp /sbin/sh -c "$command"
  [ "$rc" -eq 0 ] || fail "restore.sh returned $rc"
  boot_set_is "$OLD" || fail "the old boot set is not back"
  [ ! -e "$r/external_sd/unfinished" ] || fail "the unfinished marker is still there"
  ok

  case_name="restore.sh runs from mksh and writes nothing the second time"
  : > "$r/fake/writes"
  set=$(saved_sets "$r/external_sd")
  in_twrp /sbin/sh "/external_sd/${set##*/}/restore.sh"
  [ "$rc" -eq 0 ] || fail "restore.sh returned $rc"
  [ ! -s "$r/fake/writes" ] || fail "it wrote to a partition"
  ok

  case_name="restore.sh reports a failed write as mixed"
  for part in $parts; do cp --sparse=always "$NEW/$part.img" "$(node_of "$part")"; done
  echo 2 > "$r/fake/dd-fail"
  in_twrp /sbin/sh "/external_sd/${set##*/}/restore.sh"
  [ "$rc" -ne 0 ] || fail "it returned 0"
  grep -q 'MIXED BOOT SET. DO NOT REBOOT' "$r/log" || fail "it does not say MIXED"
  ok

  case_name="restore.sh refuses another model, a damaged set and a wrong vbmeta"
  rm "$r/fake/dd-fail"; : > "$r/fake/writes"
  sed -i s/SM-X910/SM-X916/ "$r/fake/props"
  in_twrp /sbin/sh "/external_sd/${set##*/}/restore.sh"
  [ "$rc" -ne 0 ] || fail "it accepted SM-X916"
  sed -i s/SM-X916/SM-X910/ "$r/fake/props"
  vbmeta_flags '\0\0\0\0'
  in_twrp /sbin/sh "/external_sd/${set##*/}/restore.sh"
  [ "$rc" -ne 0 ] || fail "it accepted vbmeta without flags 2"
  vbmeta_flags '\0\0\0\2'
  printf x | dd of="$set/dtbo.img" conv=notrunc status=none
  in_twrp /sbin/sh "/external_sd/${set##*/}/restore.sh"
  [ "$rc" -ne 0 ] || fail "it accepted a damaged set"
  grep -q 'is damaged' "$r/log" || fail "it does not say damaged"
  [ ! -s "$r/fake/writes" ] || fail "it wrote to a partition"
  ok
}

good_installs
wrong_tablet
wrong_medium
wrong_target
wrong_boot_partitions
wrong_files
failed_writes
restores
echo "installer: $passed cases passed"
