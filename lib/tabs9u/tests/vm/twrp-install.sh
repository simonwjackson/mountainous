#!/usr/bin/env bash
# Run the finished installer ZIP with TWRP's own programs, without emulation, on
# an aarch64 computer. As root, in private namespaces:
#
#   unshare -m -p -f --mount-proc bash twrp-install.sh TWRP DISK CARD PRIVATE [ZIP]
#
# TWRP     the unpacked ramdisk of TWRP-gts9u-V2.img
# DISK     ufs.img of `prepare.py disk` (with any old boot set)
# CARD     image of a card: one partition with exFAT, the ZIP at its top
# PRIVATE  tar with firmware/ and ssh_host_ed25519_key, as push-to-twrp.sh sends them
#
# Run it inside a memory limit too. TWRP's unzip holds a whole ZIP member in
# memory, which no small test ZIP can show:
#   systemd-run --wait -p MemoryMax=2G -p MemorySwapMax=0 -p OOMPolicy=continue …
set -euo pipefail
r=$(readlink -f "$1") disk=$2 card=$3 private=$4 zip=${5:-tabs9u-erase-userdata.zip}
target=$(losetup -f --show -P -b 4096 "$disk")
sd=$(losetup -f --show -P "$card")
# Hold both open. toybox umount asks the kernel to detach the loop device of each
# filesystem that it unmounts (LOOP_CLR_FD). A UFS partition ignores that; a loop
# device goes at its last close.
exec 7<"$target" 8<"$sd"
trap 'umount -R "$r/external_sd" "$r" 2>/dev/null; losetup -d "$target" "$sd"' EXIT
sleep 1
mount --bind "$r" "$r"
mount -t proc proc "$r/proc"
mount -t sysfs sysfs "$r/sys"
mount -t tmpfs tmpfs "$r/tmp"
mount -t tmpfs tmpfs "$r/dev"
mkdir -p "$r"/dev/block/by-name "$r"/tmp/{class,ufs/1d84000.ufshc,sysblock/mmcblk0/device,bin} "$r/external_sd" "$r/linkerconfig"
for node in null zero random urandom tty; do cp -a "/dev/$node" "$r/dev/"; done
ln -s /proc/self/fd "$r/dev/fd"
cp "$r/system/etc/ld.config.txt" "$r/linkerconfig/"
# Real partitions with the names and the sysfs path of the tablet.
numbers() { tr ':' ' ' < "$1/dev"; }
for part in "/sys/class/block/${target##*/}p"*; do
  real=$(readlink -f "$part") name=sda${part##*p}
  mknod "$r/dev/block/$name" b $(numbers "$real")
  mkdir "$r/tmp/ufs/1d84000.ufshc/$name"
  mount --bind "$real" "$r/tmp/ufs/1d84000.ufshc/$name"
  ln -s "/tmp/ufs/1d84000.ufshc/$name" "$r/tmp/class/$name"
  ln -s "/dev/block/$name" "$r/dev/block/by-name/$(sed -n s/PARTNAME=//p "$real/uevent")"
done
mknod "$r/dev/block/mmcblk0p1" b $(numbers "/sys/class/block/${sd##*/}p1")
echo SD > "$r/tmp/sysblock/mmcblk0/device/type"
mount --bind "$r/tmp/class" "$r/sys/class/block"
mount --bind "$r/tmp/sysblock" "$r/sys/block"
# The property service does not run here.
cat > "$r/tmp/bin/getprop" <<'EOF'
#!/sbin/sh
case "$1" in ro.boot.em.model) echo SM-X910;; ro.product.device) echo gts9u;; *) echo;; esac
EOF
chmod 755 "$r/tmp/bin/getprop"
tar -C "$r/tmp" -xf "$private"
twrp() { chroot "$r" /system/bin/env -i PATH=/tmp/bin:/sbin:/system/bin TMPDIR=/tmp "$@"; }
twrp mount -t exfat /dev/block/mmcblk0p1 /external_sd
# TWRP gives the installer a pipe for the screen.
cat > "$r/tmp/run" <<'EOF'
unzip -p "$1" META-INF/com/google/android/update-binary > /tmp/update-binary
chmod 755 /tmp/update-binary
mkfifo /tmp/pipe
(while IFS= read -r line; do
  [ "$line" = ui_print ] || echo "[$(cut -d. -f1 /proc/uptime)] $line"
done < /tmp/pipe) &
code=0
/tmp/update-binary 3 9 "$1" 9> /tmp/pipe || code=$?
wait
echo "exit code $code"
[ "$code" = 0 ] || exit "$code"
mkdir /tmp/root
mount -t ext4 -o ro /dev/block/sda34 /tmp/root
diff -r /tmp/firmware /tmp/root/lib/firmware && echo "the firmware is the same"
cmp /tmp/ssh_host_ed25519_key /tmp/root/etc/ssh/ssh_host_ed25519_key && echo "the host key is the same"
umount /tmp/root
EOF
twrp sh /tmp/run "/external_sd/$zip"
