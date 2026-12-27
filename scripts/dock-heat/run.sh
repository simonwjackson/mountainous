#!/usr/bin/env bash
# A long, watched build on a device on its dock (docs/decisions/asama-heat.md, forgerie-rs docs/condition.md): does its battery
# stay below 45 degrees? The device ends the build by itself (device.sh); this side starts it, shows it and brings the curve.
#
#   scripts/dock-heat/run.sh <device> <minutes> <folder on it> <curve.csv> -- <command that builds for longer than that>
#
# DOCK_SSH: how a command gets to the device as root; by default over zao, which has the key.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
[ $# -ge 6 ] && [ "$5" = -- ] || { sed -n '5,7p' "$0" >&2; exit 64; }
device=$1 minutes=$2 folder=$3 curve=$4
shift 5
there() {
  if [ -n "${DOCK_SSH:-}" ]; then $DOCK_SSH "$1"; else
    ssh -o BatchMode=yes -o ServerAliveInterval=10 -o ServerAliveCountMax=3 simonwjackson@zao \
      "ssh -o BatchMode=yes -o ServerAliveInterval=10 -o ServerAliveCountMax=3 root@$device $(printf %q "$1")"
  fi
}
RUN=/run/dock-heat
there "rm -rf $RUN; mkdir -m 755 $RUN; cat > $RUN/device.sh" <"$here/device.sh"
# As long as this side lives and the network holds, it says so.
{ while echo; do sleep 5; done; } | there "exec bash $RUN/device.sh link" &
link=$!
trap 'kill $link 2>/dev/null || true' EXIT
sleep "${DOCK_LINK_FIRST:-8}"
settings="DOCK_USER=${DOCK_USER:-simon} DOCK_FOLDER=$(printf %q "$folder") DOCK_TIME=$((minutes * 60)) DOCK_COMMAND=$(printf %q "$*")"
for name in DOCK_AFTER DOCK_LINK DOCK_POWER DOCK_THERMAL DOCK_FRESH DOCK_STUCK DOCK_TIME; do
  [ -z "${!name:-}" ] || settings+=" $name=$(printf %q "${!name}")"
done
there "$settings bash $RUN/device.sh start" </dev/null || { there "cat $RUN/result" </dev/null || true; exit 1; }
failed=0
while :; do
  sleep "${DOCK_SHOW:-30}"
  if now=$(there "tail -1 $RUN/curve.csv; systemctl is-active dock-heat-watch.service || true; cat $RUN/result 2>/dev/null || true" </dev/null); then
    failed=0
    awk -F, 'NR == 1 { printf "%5d s  %-6s battery %s C, case %s C, cpu %s C, charge %s %%\n", $1, $2, $3, $8, $9, $5 }' <<<"$now"
    ! grep -qx "inactive\|failed\|unknown" <<<"$now" || break
  else
    # The device ends the build when it hears nothing. This side tries on, for the curve.
    failed=$((failed + 1))
    echo "no connection ($failed)"
    [ "$failed" -lt "${DOCK_TRIES:-40}" ] || exit 1
  fi
done
there "cat $RUN/curve.csv" </dev/null >"$curve"
there "cat $RUN/result" </dev/null
awk -F, 'NR > 1 && $3 != "" {
    if ($2 == "build") { if ($3 > most) most = $3; if (first == "") first = $3; at[++n] = $1; heat[n] = $3 } else if ($3 > later) later = $3 }
  END { for (i = n; i > 0 && at[n] - at[i] < 600; i--); if (i < 1) i = 1
    printf "battery: %.1f C at the start, %.1f at most during the build, %.1f at most after it; in the last %d minutes of it %+.1f\n", first, most, later, (at[n] - at[i]) / 60, heat[n] - heat[i] }' "$curve"
