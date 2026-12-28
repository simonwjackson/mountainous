# fuji-wipe look | keep | format DISK "wipe fuji, Simon said yes" | boot | mount    In the RAM system of fuji-installer.nix, step by step, as root.
# look:    what is there: disk, boot files, memory. Changes nothing.
# keep:    the installer's own boot files from the old /boot into RAM (KEEP), compared. Mounts /boot read-only for that and lets it go again.
# format:  WIPES THE DISK. Refuses without `keep`, without the sentence, with anything of the disk mounted, and for a disk that is not named.
# boot:    systemd-boot and the installer as the default entry on the NEW /boot: from here on a crash comes back into the installer.
# mount:   the new subvolumes below /mnt, for the system and the data.
KEEP=/run/keep ESP=/dev/disk/by-partlabel/disk-main-ESP ROOT=/dev/disk/by-partlabel/disk-main-root
die() { echo "REFUSED: $*" >&2; exit 1; }
sums() { (cd "$1" && sha256sum kernel initrd cmdline) | sort; }
# The disk that holds the old root, and whether anything of a disk is in use. Only that disk: the RAM system's own store is a loop device.
old_disk() { local d; d=$(lsblk -no PKNAME "$(readlink -e "$ROOT")" 2>/dev/null | head -n 1); [ -n "$d" ] && echo "/dev/$d"; }
free_of() { [ -z "$(lsblk -nro MOUNTPOINTS "$1" | tr -d '[:space:]')" ]; }
mount_new() {
  mkdir -p /mnt; mountpoint -q /mnt || mount -t tmpfs -o mode=755 none /mnt
  while read -r sub at; do mkdir -p "/mnt$at"; mountpoint -q "/mnt$at" || mount -t btrfs -o "compress=zstd:1,noatime,ssd,subvol=/$sub" "$ROOT" "/mnt$at"; done <"$SUBVOLUMES"
  mkdir -p /mnt/boot; mountpoint -q /mnt/boot || mount -t vfat -o umask=0077 "$ESP" /mnt/boot
}
case ${1-} in
look)
  lsblk -o NAME,SIZE,FSTYPE,PARTLABEL,MOUNTPOINTS; free -m | sed -n 1,2p; uname -r; tr ' ' '\n' </proc/cmdline | grep -m1 ^init=
  if ! d=$(old_disk); then echo "NO PARTITION $ROOT"; elif free_of "$d"; then echo "nothing of $d is mounted"; else echo "MOUNTED of $d:"; lsblk -nro NAME,MOUNTPOINTS "$d"; fi
  if [ -e $KEEP/good ]; then echo "keep: done"; else echo "keep: not yet"; fi ;;
keep)
  d=$(old_disk) || die "no partition $ROOT"
  free_of "$d" || die "something of $d is mounted"
  mkdir -p $KEEP /run/old-boot; mount -t vfat -o ro "$ESP" /run/old-boot; trap 'umount /run/old-boot' EXIT
  for f in kernel initrd cmdline; do cp "/run/old-boot/fuji-installer/$f" "$KEEP/$f"; done
  diff <(sums /run/old-boot/fuji-installer) <(sums $KEEP) || die "the copy in RAM differs"
  # The one that runs has to be the one that is kept.
  grep -qF "$(tr ' ' '\n' <$KEEP/cmdline | grep -m1 ^init=)" /proc/cmdline || die "the kept installer is another one than the one that runs"
  [ -z "${WANT_SUMS-}" ] || diff <(sort "$WANT_SUMS") <(sums $KEEP) || die "not the tested files"
  # Its name too: a format that broke has no partition left to know the disk by.
  echo "$d" >$KEEP/disk; touch $KEEP/good; echo "kept: $(du -sm $KEEP | cut -f1) MB in RAM" ;;
format)
  disk=${2-}; [ "${3-}" = "wipe fuji, Simon said yes" ] || die "the third word has to be the agreed sentence"
  [ -b "$disk" ] || die "no disk $disk"
  [ -e $KEEP/good ] || die "first: fuji-wipe keep"
  free_of "$disk" || die "something of $disk is mounted"
  [ "$(cat $KEEP/disk)" = "$(readlink -f "$disk")" ] || die "$disk does not hold fuji's old root"
  # disko's format only makes what is missing: it would keep the old partitions, and the old, broken btrfs in them. So the old table goes
  # first; what lies in the new partitions goes as soon as they are there (preCreateHook in fuji-wipe.nix).
  disk=$(readlink -f "$disk"); wipefs -qa "$disk"; blockdev --rereadpt "$disk"; udevadm settle
  [ "$(lsblk -nro TYPE "$disk" | wc -l)" = 1 ] || die "$disk still has partitions"
  sed "s#/@DISK@#$disk#g" "$FORMAT" >/run/format; bash /run/format; udevadm settle
  [ -b $ESP ] && [ -b $ROOT ] || die "the new partitions are not there"
  mkdir -p /run/new; mount -t btrfs -o ro,subvolid=5 "$ROOT" /run/new; there=$(cd /run/new && find . -mindepth 1 -maxdepth 2 | sort); umount /run/new
  [ "$there" = "$(sed 's/ .*//; s#^#./#' "$SUBVOLUMES" | sort)" ] || die "the new btrfs is not empty: the old one is still there"
  echo "formatted: $(lsblk -rno SIZE,PARTLABEL "$disk" | paste -sd' ')" ;;
boot)
  [ -e $KEEP/good ] || die "first: fuji-wipe keep"
  mkdir -p /run/esp; mount -t vfat -o umask=0077 "$ESP" /run/esp; trap 'umount /run/esp' EXIT
  mkdir -p /run/esp/fuji-installer; cp $KEEP/{kernel,initrd,cmdline} /run/esp/fuji-installer/
  bootctl --esp-path=/run/esp --no-variables install >/dev/null
  mkdir -p /run/esp/loader/entries
  printf 'title fuji installer (in RAM)\nlinux /fuji-installer/kernel\ninitrd /fuji-installer/initrd\noptions %s\n' "$(cat $KEEP/cmdline)" >/run/esp/loader/entries/fuji-installer.conf
  printf 'timeout 5\ndefault fuji-installer.conf\nconsole-mode keep\n' >/run/esp/loader/loader.conf
  sync -f /run/esp; diff <(sums /run/esp/fuji-installer) <(sums $KEEP) || die "what lies on /boot differs"
  [ -n "$(find /run/esp/EFI/BOOT -iname "BOOT*.EFI" -size +0)" ] || die "no boot loader at the fallback place"; echo "the installer is the default of the new /boot" ;;
mount) mount_new; findmnt -rn -R /mnt -o TARGET,FSTYPE,OPTIONS ;;
*) sed -n 1,7p "$0"; exit 64 ;;
esac
