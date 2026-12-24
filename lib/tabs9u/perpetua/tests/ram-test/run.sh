#!/usr/bin/env bash
# On the tablet, as root: start a new kernel from memory and test it there. It
# writes no partition. The installed system comes back with the next restart.
#
#   run.sh watchdog   prove the way back first: the watchdog must restart the tablet
#   run.sh kernel     start Image and initrd of this folder
#
# Both cut the connection. Start them with
#   systemd-run --unit ram-test bash FOLDER/run.sh ...
set -euo pipefail
export PATH=/run/current-system/sw/bin # systemd-run gives a PATH without these tools.
here=$(cd "$(dirname "$0")" && pwd)
stop() { echo "ram-test: $*" >&2; exit 1; }

start_watchdog() {
  [ -c /dev/watchdog ] || { insmod "$here/running/gunyah_wdt_dev.ko" && insmod "$here/running/gunyah_wdt.ko"; }
  [ -c /dev/watchdog ] || stop "there is no watchdog"
  sync
  # From here the tablet needs a restart. No file may be open for writing when it comes.
  echo 1 > /proc/sys/kernel/sysrq
  echo s > /proc/sysrq-trigger
  echo u > /proc/sysrq-trigger
  sleep 3
  # Open starts it, for 32 seconds. Without the letter V, closing does not stop it.
  exec 3> /dev/watchdog
  printf . >&3
  echo "ram-test: the watchdog runs" > /dev/kmsg
}

case "${1:-}" in
  watchdog)
    start_watchdog
    sleep 60
    echo "ram-test: THE WATCHDOG DID NOT RESTART THE TABLET" > /dev/kmsg
    reboot -f
    ;;
  kernel)
    kexec=$(nix-store -qR /run/current-system | sed -n '/-kexec-tools-[0-9.]*$/p' | tail -n1)/bin/kexec
    [ "$(cat /proc/sys/kernel/kexec_load_disabled)" = 0 ] || stop "kexec is off until the next restart"
    (cd "$here" && sha256sum --quiet -c SHA256SUMS) || stop "damaged files"
    # The word tabs9u.handoff gives the new kernel its own device tree.
    dmesg -C
    "$kexec" -s -d -l "$here/Image" --initrd="$here/initrd" --command-line="tabs9u.handoff loglevel=8 nixos.ramtest=${2:-15}"
    [ "$(cat /sys/kernel/kexec_loaded)" = 1 ] || stop "the kernel did not load"
    # The interrupt controller keeps the tables of the running kernel. When one of
    # them lies where the new kernel goes, that kernel overwrites itself: it takes
    # its own reserved memory for tables that somebody kept for it (seen in QEMU).
    dmesg | sed -n 's/.*segment\[[0-9]*\].*mem=0x\([0-9a-f]*\) memsz=0x\([0-9a-f]*\).*/\1 \2/p' > /run/ram-test-segments
    [ -s /run/ram-test-segments ] || stop "the kernel did not say where it goes"
    journalctl -k -b -o cat | sed -n 's/.*LPI [a-z]* table @0x\([0-9a-f]*\).*/\1/p' > /run/ram-test-tables
    [ -s /run/ram-test-tables ] || stop "no address of the interrupt tables in the journal of this boot"
    while read -r mem size; do
      while read -r table; do
        (( 16#$table + 0x10000 <= 16#$mem || 16#$table >= 16#$mem + 16#$size )) ||
          { "$kexec" -s -u; stop "the new kernel would lie on the interrupt table at 0x$table"; }
      done < /run/ram-test-tables
    done < /run/ram-test-segments
    start_watchdog
    "$kexec" -e
    ;;
  *) sed -n '2,11p' "$0"; exit 1 ;;
esac
