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
  timeout 300 $signals chroot "$r" /system/bin/env -i PATH=/stubs:/sbin:$twrp_path TMPDIR=/tmp \
    /sbin/sh -c 'echo $$ > /fake/pid; exec "$@"' sh "$@" > "$r/log" 2>&1 || rc=$?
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

# The installer must stop with reason $1 before any write. $2 is its target.
refused() {
  local before
  before=$(partition_hashes)
  install
  [ "$rc" -ne 0 ] || fail "the installer returned 0"
  screen "ERROR: .*$1"
  screen 'STOPPED while '
  screen 'The boot set was not changed\.'
  screen "${2:-userdata} was not erased\."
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
  writes_are_durable "$(readlink "$r/dev/block/by-name/$target" | sed 's/.*[/]//')" ||
    fail "a write or a rename has no fsync or flush"
  ok
}
# The installer must fail after the erase, with the old boot set.
fails_with_old_set() {
  install
  [ "$rc" -ne 0 ] || fail "it returned 0"
  screen "ERROR: $1"
  screen 'userdata is already erased: the old system is gone'
  unscreen 'was not erased'
  unscreen 'MIXED'
  boot_set_is "$OLD" || fail "the old boot set is not there"
  [ ! -e "$r/external_sd/unfinished" ] || fail "the unfinished marker is still there"
}

good_installs() {
  twrp "installs on 1 TB userdata from an SD slot with removable=0"
  installs userdata
  root_is_new linuxroot && fail "it wrote linuxroot too"
  twrp "installs on linuxroot with device gts9uwifi" linuxroot
  sed -i 's/device=gts9u$/device=gts9uwifi/' "$r/fake/props"
  installs linuxroot
  root_is_new userdata && fail "it wrote userdata too"

  # TWRP lists the members in the order of a hash table.
  twrp "installs when the ZIP listing has another order"
  at unzip-installer.zip 'case "$args" in "-l "*) /system/bin/unzip $args | sort -r; exit 0 ;; esac'
  installs userdata

  twrp "does not save or write a boot set that is already correct"
  for part in $parts; do cp --sparse=always "$NEW/$part.img" "$(node_of "$part")"; done
  install
  [ "$rc" -eq 0 ] || fail "the installer returned $rc"
  [ "$(cat "$r/fake/writes")" = /dev/block/sda34 ] || fail "it wrote more than userdata"
  [ -z "$(saved_sets "$r/external_sd")" ] || fail "it saved a boot set"
  screen 'Installed\. The tablet has the new boot set'
  for node in sda20 sda21 sda22 sda23; do
    grep -qx "flushbufs-$node" "$r/fake/events" || fail "it compared $node without a flush"
  done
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
  twrp "refuses a card without a block device"; rm "$r/dev/block/mmcblk0p1"
  refused '/dev/block/mmcblk0p1 is not a block device'
  twrp "refuses a ZIP from another filesystem below the card directory"
  at stat-installer.zip 'case "$args" in -c%d*) echo 64999; exit ;; esac'
  refused 'the ZIP is not on the card at /external_sd'
  twrp "refuses a full card"
  at copy-vendor_boot.img 'echo "dd: No space left on device" >&2; exit 1'
  refused 'cannot save vendor_boot .*No space left'
  twrp "refuses a damaged copy of the current set"; at copied-vendor_boot.img flip
  refused 'the copy of vendor_boot is wrong'
  [ -z "$(saved_sets "$r/external_sd" | grep -v partial)" ] || fail "it kept the damaged copy as a set"
  twrp "refuses a saved set with the same name"; mkdir "$r/external_sd/tabs9u-boot-1800000001"
  refused 'tabs9u-boot-1800000001 exists already'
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
  twrp "refuses a target that is not a UFS disk"
  mv "$r$ufs/sda34" "$r$ufs/nvme0n1p1"; mv "$r/dev/block/sda34" "$r/dev/block/nvme0n1p1"
  ln -sfn "$ufs/nvme0n1p1" "$r/sys/class/block/nvme0n1p1"
  ln -sfn /dev/block/nvme0n1p1 "$r/dev/block/by-name/userdata"
  refused 'userdata is /dev/block/nvme0n1p1, not a UFS partition'
  twrp "refuses a target size that is not a number"; echo unknown > "$r/fake/getsize64/sda34"
  refused 'cannot read the size of userdata'
  twrp "refuses a whole disk as target"; rm "$r$ufs/sda34/partition"
  refused '/dev/block/sda34 is not a partition'
  twrp "refuses a target that TWRP mounts again during the checks"
  at copied-dtbo.img 'echo "2 1 259:34 / /data rw - f2fs /dev/block/sda34 rw" >> /proc/self/mountinfo'
  refused 'userdata is mounted\. Unmount first: /data'
  twrp "refuses a second root on linuxroot"
  printf TABS9U_ROOT | dd of="$(node_of linuxroot)" bs=1 seek=1144 conv=notrunc status=none
  refused 'linuxroot has a NixOS root already'
  twrp "refuses a second root on userdata" linuxroot
  printf TABS9U_ROOT | dd of="$(node_of userdata)" bs=1 seek=1144 conv=notrunc status=none
  refused 'userdata has a NixOS root already' linuxroot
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
  twrp "refuses vbmeta with another size"; echo 65536 > "$r/fake/getsize64/sda24"
  refused 'vbmeta has 65536 bytes, not 131072'
  twrp "refuses a boot partition without a block device"; rm "$(node_of boot)"
  refused 'there is no block device for partition boot'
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
  refused 'the root in the ZIP is damaged'
  twrp "refuses swapped pieces of the root"; cp "$ZIPS/swapped-pieces.zip" "$r$zip"
  refused 'the root in the ZIP is damaged'
  twrp "refuses an empty piece of the root"; cp "$ZIPS/empty-piece.zip" "$r$zip"
  refused 'the root in the ZIP is damaged'
  twrp "refuses a missing piece of the root"; cp "$ZIPS/missing-piece.zip" "$r$zip"
  refused 'the ZIP does not have exactly the pieces of the root'
  twrp "refuses an extra piece of the root"; cp "$ZIPS/extra-piece.zip" "$r$zip"
  refused 'the ZIP does not have exactly the pieces of the root'
  twrp "refuses too little free memory"; echo 'MemAvailable: 1048575 kB' > "$r/proc/meminfo"
  refused 'only 1023 MiB of memory are free, and 1024 are needed'
  twrp "refuses unknown free memory"; echo 'MemTotal: 12000000 kB' > "$r/proc/meminfo"
  refused 'cannot read the free memory'
  twrp "refuses a corrupt boot image"; cp "$ZIPS/corrupt-boot.zip" "$r$zip"
  refused 'is damaged'
  twrp "refuses a boot image with another size"; cp "$ZIPS/short-boot.zip" "$r$zip"
  refused 'boot.img has 99614720 bytes, not 100663296'
  twrp "refuses a boot image without a hash"; cp "$ZIPS/no-sum.zip" "$r$zip"
  refused 'SHA256SUMS has no entry for dtbo.img'
  twrp "refuses a ZIP that cannot be read to its end"; at unzip-root.002-done 'exit 1'
  refused 'cannot read the root from the ZIP'
  twrp "refuses firmware that does not fit in the new root"
  head -c 40M /dev/zero | tr '\0' x > "$r/tmp/firmware/qcom/sm8550/adsp.b34"
  refused '/tmp/firmware has [0-9]+ KiB\. The new root has only [0-9]+ KiB free'
  twrp "refuses firmware of unknown size"; at du-firmware 'exit 1'
  refused 'cannot read the size of /tmp/firmware'
  twrp "refuses a firmware size that is not a number"; at du-firmware 'echo unknown; exit 0'
  refused 'cannot read the size of /tmp/firmware'
  # TWRP's unzip returns 0 for a member that is not there.
  twrp "refuses an absent member when unzip returns 0"; cp "$ZIPS/no-code.zip" "$r$zip"
  at unzip-boot-set.sh-done 'exit 0'
  refused 'the ZIP has no boot-set.sh'
  twrp "refuses a ZIP without the shared code"; cp "$ZIPS/no-code.zip" "$r$zip"
  refused '(the ZIP has no|cannot read) boot-set.sh'
}

# Writes to partitions, in order: 1 userdata, 2 boot, 3 init_boot,
# 4 vendor_boot, 5 dtbo.
failed_root() {
  twrp "a failed root write leaves the old boot set"; echo 1 > "$r/fake/dd-fail"
  fails_with_old_set 'cannot write userdata'
  ok
  twrp "a killed unzip in the middle of the root write is found"
  at unzip-root.002 'if [ -s /fake/writes ]; then exit 137; fi'
  fails_with_old_set 'cannot write userdata'
  ok
  twrp "a root write that damages data without an error is found"; at written-1 flip
  fails_with_old_set 'userdata reads back differently'
  ok
  twrp "a damaged new root leaves the old boot set"; at e2fsck-sda34 'echo fake damage; exit 4'
  fails_with_old_set 'the filesystem check of userdata failed with code 4: .*fake damage'
  [ ! -e "$r/fake/mounts" ] || fail "it mounted a damaged root"
  ok
  twrp "a failed mount stops before the private files"; at mount-sda34 'exit 1'
  fails_with_old_set 'cannot mount userdata'
  if grep -q '^cp-firmware' "$r/fake/events"; then fail "it copied the firmware into /tmp"; fi
  ok
  twrp "a failed firmware copy leaves the old boot set"
  at cp-firmware 'echo "cp: No space left on device" >&2; exit 1'
  fails_with_old_set 'cannot copy the firmware'
  ok
  twrp "a damaged SSH key leaves the old boot set"; at cp-ssh_host_ed25519_key-done 'echo other > "$to"'
  fails_with_old_set 'the SSH host key reads back differently'
  ok
  twrp "a failed umount does not delete the new root"; at umount 'exit 1'
  fails_with_old_set 'cannot unmount userdata'
  ls "$r"/tmp/tabs9u.*/root/etc/ssh/ssh_host_ed25519_key >/dev/null || fail "it deleted the mounted root"
  ok
}

failed_boot_writes() {
  local set
  twrp "the third boot write fails and the old set comes back"; echo 4 > "$r/fake/dd-fail"
  fails_with_old_set 'cannot write vendor_boot: .*I/O error'
  screen 'previous set restored'
  ok
  twrp "a boot write that damages data without an error is found"; at written-3 flip
  fails_with_old_set 'init_boot reads back differently'
  screen 'previous set restored'
  ok
  twrp "a marker that cannot be written stops before the boot set"
  mkdir "$r/external_sd/unfinished.new"
  fails_with_old_set 'cannot write /external_sd/unfinished'
  screen 'The boot set was not changed'
  [ "$(cat "$r/fake/writes")" = /dev/block/sda34 ] || fail "it wrote a boot partition"
  ok

  # The restore writes the damaged part again as write 5.
  twrp "the restore fails too, and the next run repairs the tablet"
  printf '4\n5\n' > "$r/fake/dd-fail"
  install
  is_mixed 'userdata is already erased'
  unscreen 'previous set restored'
  set=$(saved_sets "$r/external_sd")
  [ "$(cat "$r/external_sd/unfinished")" = "${set##*/}" ] || fail "no marker for the way back"
  # Another failed run must not save the mixed set as the way back.
  next_run "$case_name"; echo 3 > "$r/fake/dd-fail"
  fails_with_old_set_after_mixed
  [ "$(saved_sets "$r/external_sd")" = "$set" ] || fail "it saved the mixed set"
  ok
  twrp "a restore that damages data without an error is not a success"
  echo 4 > "$r/fake/dd-fail"; at written-5 flip
  install
  is_mixed 'userdata is already erased'
  ok
}
fails_with_old_set_after_mixed() {
  install
  [ "$rc" -ne 0 ] || fail "it returned 0"
  screen 'The way back is /external_sd/tabs9u-boot-'
  screen 'previous set restored'
  unscreen 'MIXED'
  boot_set_is "$OLD" || fail "the old boot set is not back"
}

# The last run must say MIXED, with a command that works, and $1.
is_mixed() {
  [ "$rc" -ne 0 ] || fail "it returned 0"
  screen 'MIXED BOOT SET\. DO NOT REBOOT\. Run: bash /external_sd/tabs9u-boot-[0-9]+/restore\.sh'
  unscreen 'The boot set was not changed'
  screen "$1"
  if boot_set_is "$OLD"; then fail "the test did not leave a mixed set"; fi
}
# Leave a mixed set and its marker, like a failed write and a failed restore.
mixed_tablet() {
  twrp "$1"
  printf '4\n5\n' > "$r/fake/dd-fail"
  install
  is_mixed 'userdata is already erased'
  next_run "$1"
}

# A complete saved set that is not the way back, with number $1.
other_set() {
  local other=$r/external_sd/tabs9u-boot-$1
  cp -R --sparse=always "$(saved_sets "$r/external_sd" | grep boot-18)" "$other"
  damage "$other/dtbo.img"
  (cd "$other" && sha256sum *.img boot-set.sh restore.sh > SHA256SUMS)
}

after_a_mixed_set() {
  local set
  mixed_tablet "a run that is refused before the erase still says MIXED"
  rm "$r/tmp/ssh_host_ed25519_key"
  install
  is_mixed 'userdata was not erased'
  [ ! -s "$r/fake/writes" ] || fail "it wrote to a partition"
  ok
  mixed_tablet "a run that cannot load the shared code still says MIXED"
  cp "$ZIPS/no-code.zip" "$r$zip"
  install
  screen 'MIXED BOOT SET\. DO NOT REBOOT\. Run restore.sh of the set that /external_sd/unfinished names'
  ok
  mixed_tablet "a run that fails in the root still says MIXED"; echo 1 > "$r/fake/dd-fail"
  install
  is_mixed 'userdata is already erased'
  ok
  mixed_tablet "the next complete run repairs a mixed set"
  installs userdata

  mixed_tablet "a damaged way back does not block the next run"
  damage "$(saved_sets "$r/external_sd")/dtbo.img"
  echo 4 > "$r/fake/dd-fail"
  install
  screen 'MIXED BOOT SET\. DO NOT REBOOT\. There is no complete saved set'
  screen 'The way back is not known'
  next_run "$case_name"
  install
  [ "$rc" -eq 0 ] || fail "the installer returned $rc"
  boot_set_is "$NEW" || fail "the boot set is not the new one"
  [ ! -e "$r/external_sd/unfinished" ] || fail "the unfinished marker is still there"
  ok
  mixed_tablet "an empty marker means the newest complete set"
  : > "$r/external_sd/unfinished"
  cp -R --sparse=always "$(saved_sets "$r/external_sd")" "$r/external_sd/tabs9u-boot-1900000000"
  damage "$r/external_sd/tabs9u-boot-1900000000/boot.img"
  other_set 1700000000
  echo 3 > "$r/fake/dd-fail"
  fails_with_old_set_after_mixed
  ok
  mixed_tablet "a marker names its set, also when a newer complete set is there"
  other_set 1900000000
  echo 3 > "$r/fake/dd-fail"
  fails_with_old_set_after_mixed
  ok

  mixed_tablet "a marker is stale when the tablet has a complete saved set"
  for part in $parts; do cp --sparse=always "$OLD/$part.img" "$(node_of "$part")"; done
  rm "$r/tmp/ssh_host_ed25519_key"
  refused 'there is no SSH host key'
  [ ! -e "$r/external_sd/unfinished" ] || fail "the stale marker is still there"
  mixed_tablet "a marker is stale when the tablet has the new set"
  for part in $parts; do cp --sparse=always "$NEW/$part.img" "$(node_of "$part")"; done
  install
  [ "$rc" -eq 0 ] || fail "the installer returned $rc"
  [ ! -e "$r/external_sd/unfinished" ] || fail "the stale marker is still there"
  ok
}

signals() {
  local signal
  twrp "a signal before the erase stops the installer"; at unzip-root.001 'kill -TERM "$pid"'
  refused 'a signal stopped the installer'
  twrp "a second signal does not cut the last message"
  at cp-firmware 'exit 1'; at umount 'kill -TERM "$pid"'
  fails_with_old_set 'cannot copy the firmware'
  screen 'STOPPED while adding the private files to userdata'
  unscreen 'a signal stopped the installer'
  ok
  for signal in HUP INT TERM; do
    twrp "$signal during the root write says that the erase began"; at write-1 "kill -$signal \"\$pid\""
    fails_with_old_set 'a signal stopped the installer'
    screen 'STOPPED while writing userdata'
    ok
    twrp "$signal does not stop the boot writes"; at write-3 "kill -$signal \"\$pid\""
    installs userdata
  done
}

restore_sh() { in_twrp /sbin/sh "/external_sd/${set##*/}/restore.sh"; }
restore_refuses() {
  : > "$r/fake/writes"
  restore_sh
  [ "$rc" -ne 0 ] || fail "restore.sh returned 0"
  grep -q "ERROR: .*$1" "$r/log" || fail "restore.sh does not say: $1"
  [ ! -s "$r/fake/writes" ] || fail "restore.sh wrote to a partition"
}

restores() {
  mixed_tablet "restore.sh repairs a mixed set with the printed command"
  command=$(sed -n 's/.*DO NOT REBOOT\. Run: //p' "$r/proc/self/fd/3" | tail -n 1)
  in_twrp /sbin/sh -c "$command"
  [ "$rc" -eq 0 ] || fail "restore.sh returned $rc"
  boot_set_is "$OLD" || fail "the old boot set is not back"
  [ ! -e "$r/external_sd/unfinished" ] || fail "the unfinished marker is still there"
  writes_are_durable none || fail "a write or a rename has no fsync or flush"
  ok

  next_run "restore.sh writes nothing the second time"
  set=$(saved_sets "$r/external_sd")
  restore_sh
  [ "$rc" -eq 0 ] || fail "restore.sh returned $rc"
  [ ! -s "$r/fake/writes" ] || fail "it wrote to a partition"
  ok

  next_run "restore.sh reports a failed write as mixed"
  for part in $parts; do cp --sparse=always "$NEW/$part.img" "$(node_of "$part")"; done
  echo 2 > "$r/fake/dd-fail"
  restore_sh
  [ "$rc" -ne 0 ] || fail "it returned 0"
  grep -q 'MIXED BOOT SET. DO NOT REBOOT' "$r/log" || fail "it does not say MIXED"
  next_run "$case_name"; echo 1 > "$r/fake/getro/sda23"
  restore_refuses 'dtbo is read-only'
  grep -q 'MIXED BOOT SET. DO NOT REBOOT' "$r/log" || fail "the refused run does not say MIXED"
  rm "$r/fake/getro/sda23"
  ok

  next_run "a killed restore.sh leaves a marker for its set"
  for part in $parts; do cp --sparse=always "$NEW/$part.img" "$(node_of "$part")"; done
  rm "$r/external_sd/unfinished"
  at write-2 'garbage; kill -9 "$pid"; exit 1'
  restore_sh
  [ "$(cat "$r/external_sd/unfinished")" = "${set##*/}" ] || fail "no marker for the set"
  ok
}

restore_guards() {
  mixed_tablet "restore.sh refuses another model, vbmeta, a mount and a signal"
  set=$(saved_sets "$r/external_sd")
  sed -i s/SM-X910/SM-X916/ "$r/fake/props"
  restore_refuses "this tablet is 'SM-X916'"
  sed -i s/SM-X916/SM-X910/ "$r/fake/props"
  vbmeta_flags '\0\0\0\0'
  restore_refuses "vbmeta has flags '00000000'"
  vbmeta_flags '\0\0\0\2'
  cp "$r/proc/self/mountinfo" "$r/fake/mountinfo"
  echo '2 1 259:22 / /mnt rw - ext4 /dev/block/sda22 rw' >> "$r/proc/self/mountinfo"
  restore_refuses 'vendor_boot is mounted'
  cp "$r/fake/mountinfo" "$r/proc/self/mountinfo"
  at getro-sda21 'kill -TERM "$pid"'
  restore_refuses 'a signal stopped the restore'
  ok
  next_run "restore.sh refuses a damaged image or script"
  damage "$set/dtbo.img"
  restore_refuses 'is damaged'
  cp --sparse=always "$OLD/dtbo.img" "$set/dtbo.img"
  echo '# x' >> "$set/restore.sh"
  restore_refuses 'restore.sh is damaged'
  sed -i '$d' "$set/restore.sh"
  echo 'check_model() { :; }' >> "$set/boot-set.sh"
  restore_refuses 'boot-set.sh is damaged'
  sed -i '$d' "$set/boot-set.sh"
  restore_sh
  [ "$rc" -eq 0 ] || fail "restore.sh returned $rc for the repaired set"
  ok
}

good_installs
wrong_tablet
wrong_medium
wrong_target
wrong_boot_partitions
wrong_files
failed_root
failed_boot_writes
after_a_mixed_set
signals
restores
restore_guards
echo "installer: $passed cases passed"
