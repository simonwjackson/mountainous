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
    "$kexec" -s -l "$here/Image" --initrd="$here/initrd" --command-line="tabs9u.handoff loglevel=8 nixos.ramtest=${2:-15}"
    [ "$(cat /sys/kernel/kexec_loaded)" = 1 ] || stop "the kernel did not load"
    start_watchdog
    "$kexec" -e
    ;;
  *) sed -n '2,11p' "$0"; exit 1 ;;
esac
