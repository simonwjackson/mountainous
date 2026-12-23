#!/usr/bin/env bash
# Start the virtual tablet in the current directory: run.sh [extra kernel args]
# prepare.py makes the other files. DISK=ufs.qcow2 takes an overlay instead. No way out: `restrict=on` drops everything
# except the forward to SSH, and the link starts without DHCP answers beyond it.
set -euo pipefail
here=$(dirname "$(readlink -f "$0")")
machine='virt,gic-version=3' cpu="-cpu ${CPU:-cortex-a76} -smp ${SMP:-6} -m ${MEM:-5G}"
qemu=${QEMU:-qemu-system-aarch64}
$qemu -M "$machine,dumpdtb=virt.dtb" $cpu -display none
dtc -I dtb -O dts virt.dtb 2>/dev/null | python3 "$here/devicetree.py" | dtc -I dts -O dtb -o tablet.dtb 2>/dev/null
rm -f serial.sock qmp.sock
exec $qemu -M "$machine" $cpu -accel tcg,thread=multi -dtb tablet.dtb \
  -kernel Image -initrd initrd -append "$(cat cmdline) console=ttyAMA0 $*" \
  -chardev "socket,id=serial,path=serial.sock,server=on,wait=off,logfile=serial.log,logappend=on" -serial chardev:serial \
  -qmp unix:qmp.sock,server=on,wait=off -display ${DISPLAY_ARGS:-none} \
  -device virtio-scsi-device,bus=virtio-mmio-bus.0,id=ufs \
  -drive file=${DISK:-ufs.img},if=none,id=disk,cache=unsafe,discard=unmap,detect-zeroes=unmap \
  -device scsi-hd,bus=ufs.0,drive=disk,logical_block_size=4096,physical_block_size=4096 \
  -netdev "user,id=net,restrict=on,hostfwd=tcp:127.0.0.1:${SSH_PORT:-2291}-:22" \
  -device virtio-net-pci,netdev=net,mac=52:54:00:91:00:01,id=nic \
  -device virtio-tablet-pci -device virtio-rng-pci ${GPU:--device virtio-gpu-pci,xres=2960,yres=1848} ${EXTRA:-}
