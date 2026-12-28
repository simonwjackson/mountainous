# As root in the VM of fuji-wipe.nix. /dev/vdb is the throw-away disk.
set -eu
D=/dev/vdb Y="wipe fuji, Simon said yes"
no() { local want=$1; shift; if "$@" >/root/out 2>&1; then echo "was not refused: $*"; exit 1; fi; grep -q "REFUSED: .*$want" /root/out || { cat /root/out; exit 1; }; }
echo 1 >/sys/block/vdb/queue/rotational
# fuji's old disk: the same partition names, and the installer on /boot.
sgdisk -n1:0:+1G -t1:EF00 -c1:disk-main-ESP -n2:0:0 -c2:disk-main-root $D >/dev/null; udevadm settle
mkfs.vfat -n OLD ${D}1 >/dev/null; mkfs.btrfs -q -f ${D}2; mkdir /old; mount ${D}2 /old; echo old >/old/file; umount /old
mkdir /b; mount ${D}1 /b; mkdir /b/fuji-installer; head -c 3000000 /dev/urandom >/b/fuji-installer/kernel; head -c 5000000 /dev/urandom >/b/fuji-installer/initrd
printf '%s' "$(tr ' ' '\n' </proc/cmdline | grep -m1 ^init=) console=ttyAMA0" >/b/fuji-installer/cmdline; umount /b
# The RAM system's own store is a loop device: that is no reason to refuse.
mkdir /s /sm; mksquashfs /s /root/s.img -quiet >/dev/null; mount -o loop /root/s.img /sm
fuji-wipe look >/root/look; grep -q "nothing of /dev/vdb is mounted" /root/look; grep -q "keep: not yet" /root/look
no "first: fuji-wipe keep" fuji-wipe format $D "$Y"; no "first: fuji-wipe keep" fuji-wipe boot
mount ${D}2 /old; no "is mounted" fuji-wipe keep; umount /old
fuji-wipe keep; no "agreed sentence" fuji-wipe format $D; no "agreed sentence" fuji-wipe format $D "yes"; no "no disk" fuji-wipe format /dev/none "$Y"
truncate -s 20G /root/other; o=$(losetup -f --show /root/other); no "does not hold fuji's old root" fuji-wipe format "$o" "$Y"
mount ${D}2 /old; no "is mounted" fuji-wipe format $D "$Y"; [ "$(cat /old/file)" = old ]; umount /old
echo "ok: refused without keep, without the sentence, for another disk and while something is mounted; the old disk is whole"
s=$(date +%s); fuji-wipe format $D "$Y"; echo "ok: formatted in $(($(date +%s) - s)) s"; fuji-wipe boot
mount -o ro /dev/disk/by-partlabel/disk-main-ESP /b; diff -r /run/keep /b/fuji-installer -x good -x disk; grep -q "^default fuji-installer.conf$" /b/loader/loader.conf; grep -q "^options init=.*console=ttyAMA0$" /b/loader/entries/fuji-installer.conf
umount /b; echo "ok: the installer is the default of the new /boot, the same files"
[ "$(blkid -s LABEL -o value ${D}1)" != OLD ]; mount -o subvolid=5 ${D}2 /old; [ ! -e /old/file ]; umount /old; echo "ok: nothing of the old btrfs and the old /boot is left"
fuji-wipe mount >/dev/null; [ "$(findmnt -rn -t btrfs -o TARGET | grep -c ^/mnt)" = 8 ]
# Btrfs has to say ssd on each, although the disk says that it turns.
[ "$(cat /sys/block/vdb/queue/rotational)" = 1 ]; [ "$(grep -E " /mnt[^ ]* btrfs " /proc/mounts | grep -cE "[ ,]ssd,")" = 8 ]; if grep -q ssd_spread /proc/mounts; then exit 1; fi
for v in nix permafrost var/lib/tailscale home home/simonwjackson/.local/share/forgerie-rs home/simonwjackson/.local/share/forgerie-rs/workspaces home/simonwjackson/code home/simonwjackson/.cache; do [ "$(stat -c %i "/mnt/$v")" = 256 ] || { echo "no subvolume: $v"; exit 1; }; done
echo "ok: eight subvolumes at their places, ssd on each of a turning disk"
end=$(sgdisk -p $D | awk '$1 == 2 { print $3 }'); all=$(blockdev --getsz $D); free=$(((all - end) / 2048)); [ "$free" -ge 15300 ] && [ "$free" -le 15400 ] || { echo "$free MiB free"; exit 1; }
echo "ok: $free MiB at the end without a partition"
no "is mounted" fuji-wipe format $D "$Y"; echo new >/mnt/home/file; [ "$(cat /mnt/home/file)" = new ]; umount -R /mnt
# A format that broke after it had taken the partitions away.
sgdisk --zap-all $D >/dev/null; udevadm settle; fuji-wipe look | grep -q "NO PARTITION"
fuji-wipe format $D "$Y"; fuji-wipe boot; fuji-wipe mount >/dev/null; [ ! -e /mnt/home/file ]
echo "ok: a second format after a broken one works, and never while it is mounted"
