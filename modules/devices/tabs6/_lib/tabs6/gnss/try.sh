set -eu -o pipefail
umask 077
run=${TABS6_GNSS_RUN:-/run/tabs6-gnss-try} unit=tabs6-gnss-try sys=${TABS6_SYS:-/sys}

# What GPS must not change: the processors, Wi-Fi, and how often the kernel told of a crash.
state() {
  for r in "$sys"/class/remoteproc/remoteproc*; do
    [ ! -e "$r/state" ] || echo "$(cat "$r/name"): $(cat "$r/state")"
  done
  for n in "$sys"/class/net/*; do
    if [ -e "$n/wireless" ] || [ -e "$n/phy80211" ]; then echo "${n##*/}: $(cat "$n/operstate")"; fi
  done
  echo "crashes in the kernel's log: $(journalctl -b -k -o cat | grep -ciE 'fatal error received|crash detected|handling crash' || true)"
}

compare() {
  if [ "$(systemctl show -P ActiveState $unit)" = active ]; then echo "still running: stop it first" >&2; exit 1; fi
  state > "$run/after"
  if diff "$run/before" "$run/after"; then echo "modem and Wi-Fi: as before"; else echo "CHANGED: modem or Wi-Fi (< before, > after)"; exit 1; fi
}

follow() {
  pid=$(systemctl show -P MainPID $unit)
  if [ "$pid" = 0 ]; then cat "$run/log"; else tail -n +1 -f --pid="$pid" "$run/log"; fi
}

case "${1:-}" in
  state) state ;;
  look) timeout 60 "$gnss" look ;;
  # gps [MINUTES] [exact] [xtra]
  gps)
    shift
    minutes=15 args=
    for word; do
      case "$word" in
        exact) args="$args --exact" ;;
        xtra) args="$args --xtra $run" ;;
        *[!0-9]*) echo "gps does not know $word" >&2; exit 2 ;;
        *) minutes=$word ;;
      esac
    done
    if [ "$(systemctl show -P ActiveState $unit)" = active ]; then echo "already running: log or stop" >&2; exit 1; fi
    mkdir -p "$run"
    rm -f "$run/log" "$run/after"
    : > "$run/log"
    state > "$run/before"
    # A unit of its own: it ends by itself, also when Wi-Fi and this SSH session go.
    systemd-run --quiet --unit=$unit --collect -p TimeoutStopSec=15 \
      -p StandardOutput="append:$run/log" -p StandardError="append:$run/log" \
      -p CapabilityBoundingSet= -p NoNewPrivileges=yes -p ProtectSystem=strict -p ProtectHome=yes \
      -p ReadWritePaths="$run" --setenv=PATH="$PATH" \
      "$gnss" watch "$minutes" $args
    follow
    sleep 5
    compare
    ;;
  log) follow ;;
  stop)
    systemctl stop $unit
    cat "$run/log"
    sleep 5
    compare
    ;;
  after) compare ;;
  forget) rm -rf "$run" ;;
  *) echo "use: state, look, gps [MINUTES] [exact] [xtra], log, stop, after, forget" >&2; exit 2 ;;
esac
