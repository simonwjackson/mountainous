#!/usr/bin/env bash
# Sleep as every day, on the tablet, as root, without hands: `systemctl suspend`, woken by
# the clock after 60 seconds, five times. After each: the hooks, root, storage errors,
# Wi-Fi, Tailscale, sensors, panel, sound, DSP. After the last: the cameras and the GPU.
#
#   test.sh look            what would keep it from sleeping, and what may wake it
#   test.sh run [N]         N sleeps (5). Start it with
#                           systemd-run --unit sleep-daily bash test.sh run
#   test.sh report
#
# PAGE is the graphics page of the coordinator (gpu-page.html) beside this file. The
# screen stays dark and locked after a sleep, so Chromium draws it without a window.
set -uo pipefail
export PATH=/run/current-system/sw/bin:/run/wrappers/bin
here=$(cd "$(dirname "$0")" && pwd)
out=/var/lib/tabs9u/sleep-daily
mark=/var/lib/tabs9u/sleep-started
rtc=/sys/class/rtc/rtc0
seconds=60
failures=0
login() { busctl "$1" org.freedesktop.login1 /org/freedesktop/login1 org.freedesktop.login1.Manager "$2" 2>&1; }
say() { echo "[$(date +%T)] $*" | tee -a $out/log; }
good() { say "  good   $*"; }
bad() { failures=$((failures + 1)); say "  FAILED $*"; }
stop() { say "STOPPED: $*"; sync; exit 1; }

look() {
  echo "CanSuspend: $(login call CanSuspend)   cover closed: $(login get-property LidClosed)"
  echo "sleep mark: $(ls $mark 2>/dev/null || echo none)"
  echo "what holds sleep off:"; systemd-inhibit --list --no-pager | grep -E 'WHAT|sleep' | sed 's/^/  /'
  echo "Denial: $(jq -c '.power | {idleSuspendEnabled, powerButtonAction}' /run/user/1000/denial/settings.json 2>/dev/null)"
  echo "logind: $(systemd-analyze cat-config systemd/logind.conf --no-pager 2>/dev/null | grep -E '^(Handle|Idle|Holdoff)' | tr '\n' ' ')"
  echo "may wake the tablet:"
  for source in $(grep -l enabled /sys/bus/*/devices/*/power/wakeup /sys/class/power_supply/*/power/wakeup 2>/dev/null); do
    device=${source%/power/wakeup}; echo "  ${device##*/} $(cat "$device/name" 2>/dev/null)"
  done | sort -u
}

network() {
  local gateway peer
  for _ in $(seq 60); do
    gateway=$(ip -4 route show default | sed -n 's/^default via \([0-9.]*\) dev wl.*/\1/p' | head -n1)
    [ -n "$gateway" ] && ping -c1 -W2 "$gateway" > /dev/null 2>&1 && break
    gateway=; sleep 2
  done
  [ -n "$gateway" ] || { bad "Wi-Fi: no gateway after 2 minutes"; return; }
  good "Wi-Fi after $((SECONDS - woke)) s"
  for _ in $(seq 10); do
    for peer in $(tailscale status 2>/dev/null | awk '$1 ~ /^100\./ && !/offline/ { print $1 }' | tail -n +2 | head -n 4); do
      if tailscale ping --c 1 --timeout 5s "$peer" > /dev/null 2>&1; then good "Tailscale after $((SECONDS - woke)) s"; return; fi
    done
    sleep 3
  done
  bad "Tailscale: no other machine answers"
}
sensors() {
  systemctl cat tabs9u-sensors-wake.service > /dev/null 2>&1 || return
  for _ in $(seq 90); do
    [ "$(systemctl show -p ActiveState --value tabs9u-sensors-wake.service)" = activating ] || break
    sleep 2
  done
  local sample
  sample=$(timeout 8 ssccli --sensor accelerometer --timeout 3 2>&1 | grep -m1 'sensor measurement:')
  if [ -n "$sample" ]; then good "sensors after $((SECONDS - woke)) s: $sample"; else bad "no reading from the accelerometer ($(systemctl show -p Result --value tabs9u-sensors-wake.service))"; fi
  busctl get-property net.hadess.SensorProxy /net/hadess/SensorProxy net.hadess.SensorProxy HasAccelerometer 2>/dev/null | grep -q true &&
    good "iio-sensor-proxy has the accelerometer" || bad "iio-sensor-proxy has no accelerometer"
}
check() { # $1 = when the sleep began, for the journal
  local kernel options
  options=$(findmnt -no OPTIONS /)
  case ",$options," in *,ro,*|*emergency_ro*) bad "root: $options" ;; esac
  head -c 8M /dev/urandom > /run/sleep-daily.probe
  if dd if=/run/sleep-daily.probe of=$out/probe bs=1M oflag=direct conv=fsync status=none &&
    dd if=$out/probe bs=1M iflag=direct status=none | cmp - /run/sleep-daily.probe; then good "root: 8 MiB written and read"; else bad "root"; fi
  kernel=$(journalctl -k -b --since "@$1" --no-pager -o cat)
  grep -qiE 'phy initialization timed|failed to calibrate|I/O error|ufshcd.*(fail|error|timeout)|EXT4-fs (error|warning)|Aborting journal' <<< "$kernel" && bad "storage errors in the kernel log"
  grep -E 'ana38407 panel id' <<< "$kernel" | grep -qv '80 00 04' && bad "the panel has another ID"
  [ ! -e $mark ] && ! lsmod | grep -q '^sleep_guard ' && good "mark and guard are gone" || bad "mark or guard is still there"
  [ "$(cat /sys/class/remoteproc/remoteproc*/state | sort -u)" = running ] && good "DSP runs" || bad "DSP: $(cat /sys/class/remoteproc/remoteproc*/state)"
  [ "$(grep -c '^ *[0-9]' /proc/asound/cards)" = "$cards" ] && good "sound: $cards cards" || bad "sound card"
  network
  sensors
  [ "$(systemctl --failed --no-legend --plain | sort)" = "$failed_before" ] || bad "failed units: $(systemctl --failed --no-legend --plain | cut -d' ' -f1 | tr '\n' ' ')"
}
sleep_once() {
  local before began start slept
  before=$(cat /sys/power/suspend_stats/success) began=$(date +%s) start=$(cat $rtc/since_epoch)
  echo 0 > $rtc/wakealarm
  echo +$seconds > $rtc/wakealarm || stop "cannot set the alarm"
  # The result of an older refusal stays until then.
  systemctl reset-failed tabs9u-sleep.service systemd-suspend.service 2> /dev/null
  sync
  systemctl suspend || stop "systemctl suspend: not allowed"
  for _ in $(seq 180); do
    [ "$(cat /sys/power/suspend_stats/success)" -gt "$before" ] && break
    [ "$(systemctl show -p Result --value systemd-suspend.service)" = success ] && [ "$(systemctl show -p Result --value tabs9u-sleep.service)" = success ] ||
      { journalctl -u tabs9u-sleep -u systemd-suspend --since "@$began" --no-pager -o cat | tail -n 8 | tee -a $out/log; stop "it did not fall asleep"; }
    sleep 1
  done
  woke=$SECONDS
  slept=$(($(cat $rtc/since_epoch) - start))
  echo 0 > $rtc/wakealarm
  [ "$(cat /sys/power/suspend_stats/success)" -gt "$before" ] || stop "it did not fall asleep in 3 minutes"
  # systemd-suspend ends, then after.sh runs.
  for _ in $(seq 150); do [ "$(systemctl show -p ActiveState --value tabs9u-sleep.service)" = inactive ] && break; sleep 1; done
  local irq; irq=$(cat /sys/power/pm_wakeup_irq 2>/dev/null)
  say "  slept $slept s, woken by $irq $(sed -n "s/^ *$irq: .* \([^ ]*\)\$/\1/p" /proc/interrupts), $(journalctl -k -b --since "@$began" --no-pager -o cat | grep -oE 'suspend entry \(.*\)' | tail -n1)"
  [ "$slept" -ge $((seconds - 5)) ] || say "  something else woke it early"
  check "$began"
}
gpu() {
  local profile log title=
  [ -e "$here/gpu-page.html" ] || { say "  no gpu-page.html beside this file, so no GPU test"; return; }
  install -m 0644 "$here/gpu-page.html" /tmp/sleep-daily-page.html
  profile=$(runuser -u simon -- mktemp -d) began=$(date +%s)
  timeout 60 runuser -u simon -- env XDG_RUNTIME_DIR=/run/user/1000 chromium --headless=new --user-data-dir="$profile" --no-first-run \
    --use-angle=vulkan --ignore-gpu-blocklist --remote-debugging-port=9334 file:///tmp/sleep-daily-page.html > /dev/null 2>&1 &
  for _ in $(seq 8); do
    sleep 5
    title=$(curl -s -m 3 http://127.0.0.1:9334/json/list | sed -n 's/^ *"title": "\(.*\)",*$/\1/p' | grep ' fps ' | head -n1)
  done
  wait
  rm -rf "$profile" /tmp/sleep-daily-page.html
  case "$title" in
    *Adreno*) good "GPU: $title" ;;
    *) say "  GPU not proven, Chromium says: ${title:-nothing}" ;;
  esac
  journalctl -k -b --since "@$began" --no-pager -o cat | grep -qE 'gpu fault: ttbr0|hangcheck recover' && bad "GPU faults" || good "no GPU fault"
}

mkdir -p $out
case "${1:-}" in
  look) look ;;
  report) cat $out/log ;;
  run)
    count=${2:-5}
    : > $out/log
    login call CanSuspend | grep -q yes || stop "sleep is off: $(login call CanSuspend)"
    login get-property LidClosed | grep -q false || stop "the cover is closed, so the tablet would sleep again and again"
    cards=$(grep -c '^ *[0-9]' /proc/asound/cards)
    failed_before=$(systemctl --failed --no-legend --plain | sort)
    for n in $(seq "$count"); do
      say "=== sleep $n of $count"
      sleep_once
      [ "$failures" = 0 ] || stop "$failures checks failed at sleep $n"
      # The next one must not begin in the pause of logind after a wake-up.
      sleep 10
    done
    say "=== cameras"
    if timeout 300 tabs9u-camera-test --only hardware,braun,webcams > $out/cameras 2>&1; then good "cameras: $(grep -c 'a picture' $out/cameras) pictures"; else bad "cameras: $(tail -n1 $out/cameras)"; fi
    say "=== GPU"
    gpu
    rm -f $out/probe /run/sleep-daily.probe
    [ "$failures" = 0 ] && say "ALL PASSED: $count sleeps" || say "$failures FAILED"
    sync ;;
  *) sed -n '2,14p' "$0"; exit 1 ;;
esac
