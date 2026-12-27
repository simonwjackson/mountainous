#!/usr/bin/env bash
# A long, watched build on a device on its dock (docs/decisions/asama-heat.md, forgerie-rs docs/condition.md): does its battery
# stay below 45 degrees? The device ends the build by itself (device.sh); this side starts it, shows it and brings the curve.
#
#   scripts/dock-heat/run.sh <device> <minutes@degrees>[,...] <folder on it> <curve.csv> -- <command that builds for longer>
#
#   scripts/dock-heat/run.sh daisen 5@30,15@38,60@45 build/dock-heat daisen.csv -- ./load.sh run
#
# With more than one stage the next begins only when the one before reached its time and, after the first, when the battery's
# sensor has moved by a degree: one that does not move under load says nothing about the later stages.
#
# DOCK_SSH: how a command gets to the device as root; by default over zao, which has the key. Every other DOCK_ setting goes
# along (device.sh has them); asama needs DOCK_CASE, the limit of its case in thousandths of a degree.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
[ $# -ge 6 ] && [ "$5" = -- ] || { sed -n '5,7p' "$0" >&2; exit 64; }
device=$1 stages=$2 folder=$3 curve=$4
shift 5
[[ $stages =~ ^[0-9]+@[0-9]+(,[0-9]+@[0-9]+)*$ ]] || { echo "stages are minutes@degrees: $stages" >&2; exit 64; }
there() {
  if [ -n "${DOCK_SSH:-}" ]; then $DOCK_SSH "$1"; else
    ssh -o BatchMode=yes -o ServerAliveInterval=10 -o ServerAliveCountMax=3 simonwjackson@zao \
      "ssh -o BatchMode=yes -o ServerAliveInterval=10 -o ServerAliveCountMax=3 root@$device $(printf %q "$1")"
  fi
}
RUN=/run/dock-heat
if there "systemctl is-active --quiet dock-heat-watch.service" </dev/null; then
  echo "another test runs on $device" >&2
  exit 1
fi
there "rm -rf $RUN; mkdir -m 755 $RUN; cat > $RUN/device.sh" <"$here/device.sh"
id=$(date +%s)-$$
# As long as this script lives and the network holds, it says so. The one that speaks looks whether the script is still there,
# since nobody tells it when that one is killed.
main=$$
{ while kill -0 "$main" 2>/dev/null && echo; do sleep 5; done; } > >(there "DOCK_ID=$id exec bash $RUN/device.sh link") 2>/dev/null &
speaker=$!
trap 'kill $speaker 2>/dev/null || true' EXIT
sleep "${DOCK_LINK_FIRST:-8}"

stage() { # <minutes> <degrees> <seconds to record after it>
  local settings now failed=0 name
  settings="DOCK_USER=$(printf %q "${DOCK_USER:-simon}") DOCK_FOLDER=$(printf %q "$folder") DOCK_COMMAND=$(printf %q "$command") DOCK_ID=$id"
  settings+=" DOCK_TIME=$(($1 * 60)) DOCK_LIMIT=$(($2 * 10)) DOCK_AFTER=$3"
  for name in $(compgen -A variable DOCK_); do
    case $name in DOCK_SSH | DOCK_USER | DOCK_ID | DOCK_LINK_FIRST | DOCK_SHOW | DOCK_TRIES) ;; *) settings+=" $name=$(printf %q "${!name}")" ;; esac
  done
  echo "== $1 minutes, the battery below $2 degrees"
  there "$settings bash $RUN/device.sh start" </dev/null || { there "cat $RUN/result" </dev/null || true; return 1; }
  while :; do
    sleep "${DOCK_SHOW:-30}"
    if now=$(there "tail -1 $RUN/curve.csv; systemctl is-active dock-heat-watch.service || true" </dev/null); then
      failed=0
      awk -F, 'NR == 1 { printf "%5d s  %-6s battery %s C, second %s C, cpu %s C, charge %s %%\n", $1, $2, $3, $8, $9, $5 }' <<<"$now"
      ! grep -qx "inactive\|failed\|unknown" <<<"$now" || break
    else
      # The device ends the build when it hears nothing. This side tries on, for the curve.
      failed=$((failed + 1))
      echo "no connection ($failed)"
      [ "$failed" -lt "${DOCK_TRIES:-40}" ] || return 1
    fi
  done
  there "cat $RUN/curve.csv" </dev/null | awk -v s="$1@$2" 'NR == 1 { print "stage," $0; next } { print s "," $0 }' >"$curve.part"
  if [ -s "$curve" ]; then tail -n +2 "$curve.part" >>"$curve"; else cp "$curve.part" "$curve"; fi
  there "cat $RUN/result" </dev/null | tee "$curve.result"
  awk -F, 'NR > 1 && $4 != "" { if ($3 == "build") { if (first == "") first = $4; at[++n] = $2; heat[n] = $4 } else if ($4 > later) later = $4 }
    END { for (i = n; i > 0 && at[n] - at[i] < 600; i--); if (i < 1) i = 1
      printf "battery: %+.1f C during the build, %+.1f in its last %d minutes, %.1f at most after it\n", heat[n] - first, heat[n] - heat[i], (at[n] - at[i]) / 60, later }' "$curve.part"
  # Good is only a build that reached its time and left nothing behind.
  grep -q "time is over" "$curve.result" && grep -q "it is quiet again" "$curve.result"
}

command=$*
rm -f "$curve"
IFS=, read -ra all <<<"$stages"
good=0
for n in "${!all[@]}"; do
  last=$((n == ${#all[@]} - 1))
  stage "${all[n]%@*}" "${all[n]#*@}" "$([ $last = 1 ] && echo "${DOCK_AFTER:-900}" || echo "${DOCK_BETWEEN:-30}")" || { good=1; break; }
  if [ "$n" = 0 ] && [ ${#all[@]} -gt 1 ]; then
    awk -F, -v want="${DOCK_MOVE:-10}" 'NR > 1 && $4 != "" { if (first == "") first = $4; if ($4 > most) most = $4 } END { exit !((most - first) * 10 >= want - 0.01) }' "$curve.part" ||
      { echo "stopped: the battery's sensor did not move by a degree under load"; good=1; break; }
  fi
done
rm -f "$curve.part" "$curve.result"
exit $good
