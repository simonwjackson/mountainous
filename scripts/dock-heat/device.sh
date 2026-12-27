#!/usr/bin/env bash
# The part of the dock test that runs on the device: it holds a long build and ends it by itself, without the network and
# without the machine that asked for it. scripts/dock-heat/run.sh starts it. Nothing of it outlives a restart of the device.
#
#   device.sh start    begins: DOCK_USER, DOCK_FOLDER and DOCK_COMMAND say what is built
#   device.sh watch    the watcher, as dock-heat-watch.service
#   device.sh look     one reading, changes nothing
#   device.sh link     each line on its input says that the other side is still there
#
# The build ends when
#   the battery has DOCK_LIMIT (45.0 degrees) or more
#   its heat cannot be read, or not within DOCK_FRESH seconds, or falls faster than a battery can
#   its heat does not move for DOCK_STUCK seconds while another sensor rises by DOCK_RISE: a gauge that is stuck
#   no outside power is there
#   the other side has said nothing for DOCK_LINK seconds
#   DOCK_TIME is over
#   the watcher is gone or hangs: systemd binds the build to it
# All of them end it by the kernel (cgroup.kill), so no process can hold out.
# Then it goes on recording for DOCK_AFTER seconds, since a battery gets warmer after the end of the load.
set -u
RUN=${DOCK_RUN:-/run/dock-heat}
POWER=${DOCK_POWER:-/sys/class/power_supply}
THERMAL=${DOCK_THERMAL:-/sys/class/thermal}
LIMIT=${DOCK_LIMIT:-450} # tenths of a degree, as the kernel counts
TIME=${DOCK_TIME:-3600}
AFTER=${DOCK_AFTER:-900}
LINK=${DOCK_LINK:-60}
FRESH=${DOCK_FRESH:-15}
FALL=${DOCK_FALL:-50} # tenths between two looks
STUCK=${DOCK_STUCK:-300}
RISE=${DOCK_RISE:-5000} # thousandths, as the zones count
WATCH=dock-heat-watch.service
BUILD=dock-heat-build.service
GROUP=/sys/fs/cgroup/system.slice/$BUILD

# Not the clock: it can be set.
up() { local now; read -r now _ </proc/uptime; echo "${now%.*}"; }
# A driver can hang. A reader that hangs for good leaves an old answer, and that ends the build too.
get() { timeout -k 1 3 cat "$1" 2>/dev/null; }
number() { [[ $1 =~ ^-?[0-9]+$ ]]; }

# heat outside charge status current case cpu; "x" for what cannot be read.
# `case` is the second look at the heat: the zone of the case, or else the coolest one of the chip. Not those of the power
# chips (pm...): on asama and daisen they say 37 degrees for ever.
look() {
  local s type value heat=x outside=x charge=x status=x current=x case=x cpu=x cool=x zone name
  for s in "$POWER"/*; do
    type=$(get "$s/type")
    [ "$(get "$s/scope")" != Device ] || continue
    if [ "$type" = Battery ]; then
      # A pen has a battery too, and no heat.
      [ -e "$s/temp" ] || continue
      value=$(get "$s/temp")
      # 0 degrees and below is what a gauge says that knows nothing.
      if ! number "$value" || [ "$value" -le 0 ] || [ "$value" -ge 1000 ]; then
        heat=bad
      elif [ "$heat" != bad ] && { [ "$heat" = x ] || [ "$value" -gt "$heat" ]; }; then
        heat=$value
        charge=$(get "$s/capacity"); status=$(get "$s/status" | tr ' ,' '__'); current=$(get "$s/current_now")
      fi
    elif [ -n "$type" ]; then
      value=$(get "$s/online")
      case $value in 1) outside=1 ;; 0) [ "$outside" = 1 ] || outside=0 ;; esac
    fi
  done
  for zone in "$THERMAL"/thermal_zone*; do
    name=$(get "$zone/type")
    case $name in
    *skin*) case=$(get "$zone/temp") ;;
    pm* | *batt*) ;;
    *)
      value=$(get "$zone/temp")
      number "$value" || continue
      if [ "$cool" = x ] || [ "$value" -lt "$cool" ]; then cool=$value; fi
      if [[ $name = *cpu* ]] && { [ "$cpu" = x ] || [ "$value" -gt "$cpu" ]; }; then cpu=$value; fi
      ;;
    esac
  done
  number "$case" || case=$cool
  [ "$heat" != bad ] || heat=x
  echo "$heat $outside ${charge:-x} ${status:-x} ${current:-x} ${case:-x} $cpu"
}

reader() {
  while :; do
    printf '%s %s\n' "$(up)" "$(look)" >"$RUN/now.new" && mv "$RUN/now.new" "$RUN/now"
    sleep 2
  done
}

# Why it must not go on, or nothing. It reads no driver, so it cannot hang on one.
why() {
  local now at heat outside second link
  now=$(up)
  read -r at heat outside _ _ _ second _ <"$RUN/now" 2>/dev/null || { echo "no reading"; return; }
  if [ $((now - at)) -gt "$FRESH" ]; then echo "the readings stand still"; return; fi
  if ! number "$heat"; then echo "the battery's heat cannot be read"; return; fi
  if [ "$heat" -ge "$LIMIT" ]; then echo "too hot"; return; fi
  if [ -n "${last-}" ] && [ $((last - heat)) -gt "$FALL" ]; then echo "the battery's heat fell faster than it can"; return; fi
  if [ $((now - moved)) -ge "$STUCK" ] && number "$second" && number "$base" && [ $((second - base)) -ge "$RISE" ]; then
    echo "the battery's heat does not move while the device gets warmer"; return
  fi
  if [ "$outside" != 1 ]; then echo "no outside power"; return; fi
  link=$(cat "$RUN/link" 2>/dev/null)
  if ! number "$link" || [ $((now - link)) -gt "$LINK" ]; then echo "the connection is gone"; return; fi
}

runs() { grep -q "populated 1" "$GROUP/cgroup.events" 2>/dev/null; }

end_build() {
  # The kernel first: it asks nobody.
  echo 1 >"$GROUP/cgroup.kill" 2>/dev/null
  timeout 5 systemctl stop --no-block "$BUILD" 2>/dev/null
}

watch() {
  local began=0 ended=0 reason='' now at seen='' line phase=before most=0 last='' heat second holder
  # Since when the battery's heat is what it is, and what the second sensor said then.
  local moved base=x
  moved=$(up)
  rm -f "$RUN/now" "$RUN/result"
  echo "seconds,phase,battery_c,outside_power,charge_pct,status,current_ua,case_c,cpu_c" >"$RUN/curve.csv"
  reader &
  for _ in 1 2 3 4 5 6 7 8 9 10; do [ -e "$RUN/now" ] && break; sleep 1; done
  reason=$(why)
  if [ -n "$reason" ]; then
    echo "not begun: $reason" | tee "$RUN/result"
    kill %1
    return 1
  fi
  # On a dock with a dark screen it would go to sleep.
  systemd-inhibit --what=sleep:handle-lid-switch --mode=block --who=dock-heat --why="a watched build" sleep infinity &
  holder=$!
  systemd-notify --ready
  # No PAM: a login session would take the build out of its group, and with it out of reach.
  systemd-run --quiet --unit="$BUILD" --collect \
    -p BindsTo="$WATCH" -p After="$WATCH" -p KillSignal=SIGKILL -p RuntimeMaxSec=$((TIME + 60)) \
    -p User="$DOCK_USER" -p WorkingDirectory="$DOCK_FOLDER" -p StandardOutput="append:$RUN/build.log" -p StandardError="append:$RUN/build.log" \
    bash -lc "$DOCK_COMMAND" || { echo "not begun: the build does not start" | tee "$RUN/result"; kill %1 "$holder"; return 1; }
  began=$(up)
  phase=build
  while :; do
    systemd-notify WATCHDOG=1
    now=$(up)
    if [ "$phase" = build ]; then
      reason=$(why)
      if [ -z "$reason" ] && [ $((now - began)) -ge "$TIME" ]; then reason="time is over"; fi
      if [ -z "$reason" ] && [ $((now - began)) -ge 3 ] && ! runs; then reason="the build ended by itself"; fi
      if [ -n "$reason" ]; then
        end_build
        ended=$(up) phase=after
        echo "after $((ended - began)) s: $reason" | tee "$RUN/result"
        kill "$holder" 2>/dev/null
      fi
    else
      # Once more, should systemd have started anything meanwhile.
      ! runs || end_build
      [ $((now - ended)) -lt "$AFTER" ] || break
    fi
    line=$(cat "$RUN/now" 2>/dev/null)
    read -r at heat _ _ _ _ second _ <<<"$line"
    if [ -n "$at" ] && [ "$at" != "$seen" ]; then
      seen=$at
      if number "$heat"; then
        if [ "$heat" != "$last" ] || ! number "$base"; then moved=$now base=$second; fi
        last=$heat
        if [ "$heat" -gt "$most" ]; then most=$heat; fi
      fi
      awk -v b="$began" -v p="$phase" '{ t = ($2 ~ /^[0-9]+$/) ? $2 / 10 : ""; c = ($7 ~ /^-?[0-9]+$/) ? $7 / 1000 : ""; u = ($8 ~ /^-?[0-9]+$/) ? $8 / 1000 : ""
        printf "%d,%s,%s,%s,%s,%s,%s,%s,%s\n", $1 - b, p, t, $3, $4, $5, $6, c, u }' <<<"$line" >>"$RUN/curve.csv"
    fi
    sleep 1
  done
  echo "most: $((most / 10)).$((most % 10)) degrees" | tee -a "$RUN/result"
  mkdir -p /var/tmp/dock-heat && cp "$RUN/curve.csv" "/var/tmp/dock-heat/$(date +%F-%H%M).csv"
  kill %1 2>/dev/null
}

case ${1-} in
link) while read -r _; do up >"$RUN/link.new" && mv "$RUN/link.new" "$RUN/link"; done ;;
watch) watch ;;
look) look ;;
start)
  : "${DOCK_USER:?}" "${DOCK_FOLDER:?}" "${DOCK_COMMAND:?}"
  systemctl reset-failed "$WATCH" "$BUILD" 2>/dev/null
  settings=()
  for name in $(compgen -A variable DOCK_); do settings+=(--setenv="$name=${!name}"); done
  exec systemd-run --quiet --unit="$WATCH" --collect "${settings[@]}" --setenv=PATH="$PATH" \
    -p Type=notify -p NotifyAccess=all -p WatchdogSec=15 -p WatchdogSignal=SIGKILL -p TimeoutStartSec=60 -p TimeoutStopSec=5 \
    -p Nice=-10 -p CPUWeight=10000 -p OOMScoreAdjust=-900 \
    "$(command -v bash)" "$(realpath "$0")" watch
  ;;
*) sed -n "2,23p" "$0" >&2; exit 64 ;;
esac
