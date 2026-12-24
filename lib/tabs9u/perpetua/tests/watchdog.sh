#!/usr/bin/env bash
# On the tablet, as root: does the hypervisor's watchdog count, and does it reset?
#
#   watchdog.sh look    reads only
#   watchdog.sh count   18 seconds. Starts the watchdog, never pets it, reads its
#                       clock with an idle tablet and then with one busy CPU, and
#                       stops it long before its 32 seconds. No restart
#   watchdog.sh bite    the watchdog must restart the tablet after 32 seconds with
#                       one busy CPU. If not, this script restarts it after 60
#
# The hypervisor starts the clock again each time that all CPUs are in their
# deepest idle state (docs/tabs9u-perpetua.md, "The watchdog"), so an idle tablet
# never reaches the end. Start it with systemd-run --unit watchdog-test.
set -euo pipefail
export PATH=/run/current-system/sw/bin
dog=/sys/class/watchdog/watchdog0
say() { echo "watchdog-test: $*"; echo "watchdog-test: $*" > /dev/kmsg; }
busy=
finish() {
  [ -z "$busy" ] || kill "$busy" 2> /dev/null || true
  # The letter V, then closing, stops the watchdog.
  if { : >&3; } 2> /dev/null; then printf V >&3; exec 3>&-; say "stopped: $(cat $dog/state)"; fi
}
deep_idle() { # How often all CPUs were in the deepest state
  sed -n 's/^S1 *[^ ]* *\([0-9]*\).*/\1/p' /sys/kernel/debug/pm_genpd/power-domain-cluster/idle_states
}
start() {
  [ -c /dev/watchdog ] || { say "there is no /dev/watchdog"; exit 1; }
  [ "$(cat $dog/state)" = inactive ] || { say "something uses the watchdog already"; exit 1; }
  trap finish EXIT
  exec 3> /dev/watchdog
  printf . >&3
}
watch_clock() { # SECONDS TEXT
  for _ in $(seq 1 "$1"); do
    sleep 1
    say "$2: $(cat $dog/timeleft) s left, deep idle $(deep_idle)"
  done
}

case "${1:-}" in
  look)
    grep . $dog/{identity,state,timeout,nowayout} /proc/sys/kernel/{panic,hung_task_panic,softlockup_panic,panic_on_oops} || true
    cat /sys/kernel/debug/pm_genpd/power-domain-cluster/idle_states
    a=$(deep_idle); sleep 5; b=$(deep_idle)
    echo "all CPUs in the deepest state: $((b - a)) times in 5 seconds"
    ;;
  count)
    start
    watch_clock 8 idle
    taskset -c 1 bash -c 'while :; do :; done' & busy=$!
    watch_clock 10 "one busy CPU"
    ;;
  bite)
    start
    trap - EXIT
    sync
    taskset -c 1 bash -c 'while :; do :; done' &
    for second in $(seq 1 60); do
      sleep 1
      say "$second s: $(cat $dog/timeleft) s left"
      journalctl --sync || true
    done
    say "THE WATCHDOG DID NOT RESTART THE TABLET. reboot -f does"
    journalctl --sync || true
    sync
    reboot -f
    ;;
  *) sed -n '2,17p' "$0"; exit 1 ;;
esac
