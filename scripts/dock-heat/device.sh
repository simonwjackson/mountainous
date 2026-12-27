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
#   the battery has DOCK_LIMIT (45.0 degrees) or more, or the case DOCK_CASE
#   its heat cannot be read, or not within DOCK_FRESH seconds, or falls faster than a battery can
#   the second sensor is DOCK_RISE above its start for DOCK_STUCK seconds, and the battery less than DOCK_MOVE: a gauge that is
#   stuck, whatever small steps it makes
#   no outside power is there
#   the other side has said nothing for DOCK_LINK seconds
#   DOCK_TIME is over
#   the work of the processors is not in its group, so that ending it would end nothing
#   the watcher is gone or hangs: systemd binds the build to it
# All of them end it by the kernel (cgroup.kill), so no process can hold out. And none can leave: the build has no way to a
# user's systemd, to D-Bus or to Nix's daemon, and gets no new rights. So the command must be ready to run as it is (load.sh).
# Then it goes on recording for DOCK_AFTER seconds, since a battery gets warmer after the end of the load.
set -u
RUN=${DOCK_RUN:-/run/dock-heat}
# Each test has its own word from the other side: one that is left over from another test holds nothing.
ID=${DOCK_ID:-none}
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
MOVE=${DOCK_MOVE:-10}
CASE=${DOCK_CASE:-} # thousandths; a device with a sensor in its case needs it
SHARE=${DOCK_SHARE:-20} # seconds between two looks at the processors
WATCH=dock-heat-watch.service
BUILD=dock-heat-build.service
GROUP=/sys/fs/cgroup/system.slice/$BUILD

# Not the clock: it can be set.
up() { local now; read -r now _ </proc/uptime; echo "${now%.*}"; }
number() { [[ $1 =~ ^-?[0-9]+$ ]]; }

# heat outside charge status current second cpu kind; "x" for what cannot be read.
# `second` is another look at the heat: the zone of the case (kind "case"), or else the coolest one of the chip ("chip"). Not those of the power
# chips (pm...): on asama and daisen they say 37 degrees for ever.
look() {
  local file value s zone name heat=x outside=x charge=x status=x current=x second=x cpu=x cool=x kind=chip
  local -A is=()
  # All in one program: with one for each file a busy device needs seconds. A driver can hang; then there is no reading at all,
  # and that ends the build.
  while IFS= read -r file; do
    value=${file#*:}
    is[${file%%:*}]=$value
  done < <(timeout -k 1 3 grep -sH . "$POWER"/*/{type,scope,temp,capacity,status,current_now,online} "$THERMAL"/thermal_zone*/{type,temp} || [ $? -lt 124 ] || echo hung:1)
  if [ "${is[hung]-}" = 1 ]; then echo "x x x x x x x $kind"; return; fi
  for s in "$POWER"/*; do
    [ "${is[$s/scope]-}" != Device ] || continue
    if [ "${is[$s/type]-}" = Battery ]; then
      # A pen has a battery too, and no heat.
      [ -e "$s/temp" ] || continue
      value=${is[$s/temp]-}
      # 0 degrees and below is what a gauge says that knows nothing.
      if ! number "$value" || [ "$value" -le 0 ] || [ "$value" -ge 1000 ]; then
        heat=bad
      elif [ "$heat" != bad ] && { [ "$heat" = x ] || [ "$value" -gt "$heat" ]; }; then
        heat=$value
        charge=${is[$s/capacity]-} status=${is[$s/status]-} current=${is[$s/current_now]-}
      fi
    elif [ -n "${is[$s/type]-}" ]; then
      case ${is[$s/online]-} in 1) outside=1 ;; 0) [ "$outside" = 1 ] || outside=0 ;; esac
    fi
  done
  for zone in "$THERMAL"/thermal_zone*; do
    name=${is[$zone/type]-}
    value=${is[$zone/temp]-}
    case $name in
    *skin*) kind=case second=$value ;;
    pm* | *batt*) ;;
    *)
      number "$value" || continue
      if [ "$cool" = x ] || [ "$value" -lt "$cool" ]; then cool=$value; fi
      if [[ $name = *cpu* ]] && { [ "$cpu" = x ] || [ "$value" -gt "$cpu" ]; }; then cpu=$value; fi
      ;;
    esac
  done
  if [ "$kind" = chip ]; then second=$cool; fi
  number "$second" || second=x
  [ "$heat" != bad ] || heat=x
  status=${status//[ ,]/_}
  echo "$heat $outside ${charge:-x} ${status:-x} ${current:-x} $second $cpu $kind"
}

reader() {
  while :; do
    printf '%s %s\n' "$(up)" "$(look)" >"$RUN/now.new" && mv "$RUN/now.new" "$RUN/now"
    sleep 1
  done
}

# Why it must not go on, or nothing. It reads no driver, so it cannot hang on one.
why() {
  local now at heat outside second kind link
  now=$(up)
  read -r at heat outside _ _ _ second _ kind <"$RUN/now" 2>/dev/null || { echo "no reading"; return; }
  if [ $((now - at)) -gt "$FRESH" ]; then echo "the readings stand still"; return; fi
  if ! number "$heat"; then echo "the battery's heat cannot be read"; return; fi
  if [ "$heat" -ge "$LIMIT" ]; then echo "too hot"; return; fi
  if ! number "$second"; then echo "the second sensor cannot be read"; return; fi
  if [ "$kind" = case ]; then
    if ! number "$CASE"; then echo "it has a sensor in its case, and nobody says its limit (DOCK_CASE)"; return; fi
    if [ "$second" -ge "$CASE" ]; then echo "the case is too hot"; return; fi
  fi
  if [ -n "${last-}" ] && [ $((last - heat)) -gt "$FALL" ]; then echo "the battery's heat fell faster than it can"; return; fi
  if number "${warm_since-}" && [ $((now - warm_since)) -ge "$STUCK" ] && [ $((heat - heat_first)) -lt "$MOVE" ]; then
    echo "the battery's heat does not follow while the device gets warmer"; return
  fi
  if [ "$outside" != 1 ]; then echo "no outside power"; return; fi
  link=$(cat "$RUN/link-$ID" 2>/dev/null)
  if ! number "$link" || [ $((now - link)) -gt "$LINK" ]; then echo "the connection is gone"; return; fi
}

runs() { grep -q "populated 1" "$GROUP/cgroup.events" 2>/dev/null; }

end_build() {
  # The kernel first: it asks nobody.
  echo 1 >"$GROUP/cgroup.kill" 2>/dev/null
  timeout 5 systemctl stop --no-block "$BUILD" 2>/dev/null
}

# What all processors have worked since the start, and what the group has, both in thousandths of a second.
worked() {
  awk '/^cpu / { print int(($2 + $3 + $4 + $7 + $8) * 10) }' /proc/stat
  awk '/^usage_usec/ { print int($2 / 1000); f = 1 } END { if (!f) print 0 }' "$GROUP/cpu.stat" 2>/dev/null || echo 0
}

# Looks at the processors every SHARE seconds. Says why the build must end, or nothing.
elsewhere() { # <seconds between> <all before> <group before> <all now> <group now>
  local all=$(($4 - $2)) own=$(($5 - $3)) one=$(($1 * 1000))
  if [ "$own" -lt $((one / 2)) ] && [ "$all" -lt "$one" ]; then echo "the load does not work"; return; fi
  if [ "$all" -ge "$one" ] && [ $((own * 2)) -lt "$all" ]; then echo "the work is not in the build's group: $((own * 100 / all)) % of it"; fi
}

begin() {
  # No PAM: a login session would take the build out of its group, and with it out of reach. The paths are the ways by which
  # a process has others work for it.
  systemd-run --quiet --unit="$BUILD" --collect \
    -p BindsTo="$WATCH" -p After="$WATCH" -p KillSignal=SIGKILL -p RuntimeMaxSec=$((TIME + 60)) \
    -p NoNewPrivileges=yes -p ProtectControlGroups=yes \
    -p InaccessiblePaths="-/run/user -/run/dbus -/run/systemd/private -/run/systemd/io.systemd.Manager -/nix/var/nix/daemon-socket -/run/nix-agents -/run/podman -/run/docker.sock" \
    -p User="$DOCK_USER" -p WorkingDirectory="$DOCK_FOLDER" -p StandardOutput="append:$RUN/build.log" -p StandardError="append:$RUN/build.log" \
    bash -lc "$DOCK_COMMAND"
}

watch() {
  local began=0 ended=0 reason='' now at seen='' line phase=before most=0 heat second holder
  # Seen by why(): the last heat; the first values; since when the second sensor is RISE above its first.
  local last='' heat_first='' second_first='' warm_since=''
  # The processors: when looked, all, group; the work of all in the first look.
  local looked=0 all=0 own=0 all_now own_now busy=0
  rm -f "$RUN/now" "$RUN/result"
  echo "seconds,phase,battery_c,outside_power,charge_pct,status,current_ua,second_c,cpu_c" >"$RUN/curve.csv"
  reader &
  for _ in 1 2 3 4 5 6 7 8 9 10; do [ -e "$RUN/now" ] && break; sleep 1; done
  reason=$(why)
  if [ -n "$reason" ]; then
    echo "not begun: $reason" | tee "$RUN/result"
    kill %1
    return 1
  fi
  read -r _ heat_first _ _ _ _ second_first _ <"$RUN/now"
  # On a dock with a dark screen it would go to sleep.
  systemd-inhibit --what=sleep:handle-lid-switch --mode=block --who=dock-heat --why="a watched build" sleep infinity &
  holder=$!
  systemd-notify --ready
  begin || { echo "not begun: the build does not start" | tee "$RUN/result"; kill %1 "$holder"; return 1; }
  began=$(up)
  looked=$began
  { read -r all; read -r own; } < <(worked)
  phase=build
  while :; do
    systemd-notify WATCHDOG=1
    now=$(up)
    if [ "$phase" = build ]; then
      reason=$(why)
      if [ -z "$reason" ] && [ $((now - began)) -ge "$TIME" ]; then reason="time is over"; fi
      if [ -z "$reason" ] && [ $((now - began)) -ge 3 ] && ! runs; then reason="the build ended by itself"; fi
      if [ -z "$reason" ] && [ $((now - looked)) -ge "$SHARE" ]; then
        { read -r all_now; read -r own_now; } < <(worked)
        reason=$(elsewhere $((now - looked)) "$all" "$own" "$all_now" "$own_now")
        busy=$(((all_now - all) / (now - looked)))
        looked=$now all=$all_now own=$own_now
      fi
      if [ -n "$reason" ]; then
        end_build
        ended=$(up) phase=after looked=0
        echo "after $((ended - began)) s: $reason" | tee "$RUN/result"
        kill "$holder" 2>/dev/null
      fi
    else
      # Once more, should systemd have started anything meanwhile.
      ! runs || end_build
      # Is it quiet? Five seconds to settle, ten to measure.
      if [ "$looked" = 0 ] && [ $((now - ended)) -ge 5 ]; then
        looked=$now
        { read -r all; read -r _; } < <(worked)
      elif [ "$looked" -gt 0 ] && [ $((now - looked)) -ge 10 ]; then
        { read -r all_now; read -r _; } < <(worked)
        if runs; then
          echo "STILL THERE: the build" | tee -a "$RUN/result"
        elif [ "$busy" -gt 0 ] && [ $(((all_now - all) * 2 / (now - looked))) -gt "$busy" ]; then
          { echo "STILL BUSY: something else works as hard as before:"; ps -eo pcpu,user,args --sort=-pcpu | head -4 | cut -c1-120; } | tee -a "$RUN/result"
        else
          echo "it is quiet again" | tee -a "$RUN/result"
        fi
        looked=-1
      fi
      [ $((now - ended)) -lt "$AFTER" ] || break
    fi
    line=$(cat "$RUN/now" 2>/dev/null)
    read -r at heat _ _ _ _ second _ <<<"$line"
    if [ -n "$at" ] && [ "$at" != "$seen" ]; then
      seen=$at
      if number "$heat"; then
        last=$heat
        if [ "$heat" -gt "$most" ]; then most=$heat; fi
      fi
      if number "$second" && [ $((second - second_first)) -ge "$RISE" ]; then warm_since=${warm_since:-$now}; else warm_since=''; fi
      awk -v b="$began" -v p="$phase" '{ t = ($2 ~ /^[0-9]+$/) ? $2 / 10 : ""; c = ($7 ~ /^-?[0-9]+$/) ? $7 / 1000 : ""; u = ($8 ~ /^-?[0-9]+$/) ? $8 / 1000 : ""
        printf "%d,%s,%s,%s,%s,%s,%s,%s,%s\n", $1 - b, p, t, $3, $4, $5, $6, c, u }' <<<"$line" >>"$RUN/curve.csv"
    fi
    sleep 1
  done
  echo "battery: $((heat_first / 10)).$((heat_first % 10)) degrees at the start, $((most / 10)).$((most % 10)) at most" | tee -a "$RUN/result"
  mkdir -p /var/tmp/dock-heat && cp "$RUN/curve.csv" "/var/tmp/dock-heat/$(date +%F-%H%M%S).csv"
  kill %1 2>/dev/null
}

case ${1-} in
link) while read -r _; do up >"$RUN/link-$ID.new" && mv "$RUN/link-$ID.new" "$RUN/link-$ID"; done ;;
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
*) sed -n "2,33p" "$0" >&2; exit 64 ;;
esac
