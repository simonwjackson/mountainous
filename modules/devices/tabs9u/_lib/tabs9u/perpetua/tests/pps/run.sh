#!/usr/bin/env bash
# The SM-X910's USB PD and fast charging in a virtual machine: the real tcpm.c,
# sm5714_usbpd.c and sm5440_direct.c with fake chips and a fake PPS charger (pps_test.c).
# About 3 minutes to build and 7 to run. Compile and test runs go through the build queue.
#
#   run.sh KERNEL_TREE OUTPUT_DIR [KERNEL_WORDS]
#
# KERNEL_TREE is linux-perpetua after ../../prepare.sh. It gets the test file.
# KERNEL_WORDS, for example: sm5440_direct.pps_op_curr_ma=3000
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
tree=$(realpath "$1") out=$(realpath -m "$2") words=${3:-}
nixpkgs=${NIXPKGS:-nixpkgs}
[ -n "${IN_NIX_SHELL:-}" ] || exec nix-shell -I nixpkgs="$nixpkgs" -p gcc gnumake python3 bc bison flex perl openssl \
  pkg-config kmod elfutils zlib qemu_kvm --run "$(printf '%q ' bash "$here/run.sh" "$tree" "$out" "$words")"

usb=$tree/drivers/usb/typec/tcpm supply=$tree/drivers/power/supply
cp "$here/pps_test.c" "$usb/"
# shellcheck disable=SC2016 # For make.
grep -q pps_test "$usb/Makefile" || echo 'obj-$(CONFIG_X86) += pps_test.o sm5714_usbpd.o' >> "$usb/Makefile"
# shellcheck disable=SC2016
grep -q 'X86.*sm5440' "$supply/Makefile" || echo 'obj-$(CONFIG_X86) += sm5440_direct.o' >> "$supply/Makefile"
mkdir -p "$out"
kmake() { make -s -C "$tree" O="$out" ARCH=x86_64 -j"${JOBS:-4}" "$@"; }
[ -e "$out/.config" ] || kmake tinyconfig
options=(64BIT PRINTK PRINTK_TIME TTY SERIAL_8250 SERIAL_8250_CONSOLE ACPI PCI HIGH_RES_TIMERS HZ_1000 OF I2C
  POWER_SUPPLY USB_SUPPORT USB TYPEC TYPEC_TCPM TYPEC_TCPCI SYSFS PROC_FS BUG DEBUG_KERNEL PROVE_LOCKING)
for option in "${options[@]}"; do "$tree/scripts/config" --file "$out/.config" -e "$option"; done
kmake olddefconfig
kmake bzImage
timeout 520 qemu-system-x86_64 -enable-kvm -cpu host -m 256 -nographic -no-reboot \
  -kernel "$out/arch/x86/boot/bzImage" -append "console=ttyS0 panic=-1 $words" < /dev/null > "$out/console.log" 2>&1 || true
grep -aE 'RESULT|BUG|WARNING|panic -' "$out/console.log"
grep -aq 'RESULT end, 0 of' "$out/console.log"
