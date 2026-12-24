#!/bin/sh
# Sleep and wake of the tablet, one level after the other, without hands.
# (docs/tabs9u-perpetua.md, "Sleep")
#
#   sleep-test.sh start LEVEL...   as root, from a folder with busybox and
#                                  sleep_guard.ko. Runs as the unit sleep-test
#   sleep-test.sh report           what happened, also after a restart
#
# LEVEL, in this order: wifi freezer devices platform processors core s2idle deep
#   wifi         no sleep: take Wi-Fi away from its driver and give it back
#   freezer ...  the kernel goes down to this level, waits 5 seconds, comes back.
#   ... core     No wake-up is necessary
#   s2idle deep  real sleep of 60 seconds. The clock of the PMIC wakes the tablet
#
# After each level: write and read the root past the cache, storage errors, panel,
# sound, Wi-Fi. It stops at the first failure. When the root or Wi-Fi does not come
# back it restarts the tablet. Everything runs from memory, because after a storage
# failure no program can be read.
ram=/run/tabs9u-sleep
disk=/var/lib/tabs9u/sleep-test
wifi=/sys/bus/pci/drivers/ath12k_wifi7_pci
rtc=/sys/class/rtc/rtc0
seconds=60

if [ "$1" = start ]; then
  set -eu
  shift
  [ $# -gt 0 ] || { echo "which levels?"; exit 1; }
  here=$(cd "$(dirname "$0")" && pwd)
  ! systemctl is-active -q sleep-test.service || { echo "a test runs already"; exit 1; }
  rm -rf $ram
  mkdir -p $ram/bin $disk
  cp "$here/busybox" $ram/bin/
  cp "$here/sleep-test.sh" "$here/sleep_guard.ko" $ram/
  chmod 755 $ram/bin/busybox
  $ram/bin/busybox --install -s $ram/bin
  # Its calls to the DSP and the sensors do not survive a frozen process. They come
  # back with the next restart (their services start once per boot).
  systemctl stop iio-sensor-proxy.service tabs9u-sensors.service tabs9u-hexagonrpcd.service 2>&1 || true
  exec systemd-run --unit sleep-test --collect -p OOMScoreAdjust=-1000 -p TimeoutStopSec=5 \
    --setenv=PATH=$ram/bin $ram/bin/sh $ram/sleep-test.sh run "$@"
fi
if [ "$1" = report ]; then
  cat $disk/log
  echo "--- the kernel log of the last emergency restart (/run/sleep-guard.log)"
  lsmod | grep -q '^sleep_guard ' || insmod "$(dirname "$0")/sleep_guard.ko"
  if [ -e /sys/kernel/debug/sleep_guard/last ]; then
    cp /sys/kernel/debug/sleep_guard/last /run/sleep-guard.log
    tail -n 40 /run/sleep-guard.log
  else
    echo none
  fi
  exit 0
fi
[ "$1" = run ] || { sed -n '2,24p' "$0"; exit 1; }
shift

export PATH=$ram/bin
job=0 mark=0 failed= settings= overall=
: > $ram/log

log() {
  line="[$(cut -d' ' -f1 /proc/uptime)] $*"
  echo "$line" >> $ram/log
  echo "$line"
  echo "<3>sleep-test: $*" > /dev/kmsg
}
# bounded SECONDS COMMAND...: 124 when it is not over by then. A process that waits
# for dead storage cannot be killed, so nothing here waits for one.
bounded() {
  limit=$(($1 * 5)); shift
  job=$((job + 1)); done=$ram/job.$job
  ("$@"; echo $? > $done.new; mv $done.new $done) &
  while [ ! -e $done ]; do
    [ $limit -gt 0 ] || { kill -9 $! 2>/dev/null; return 124; }
    limit=$((limit - 1)); sleep 0.2
  done
  return "$(cat $done)"
}
keep_log() { cp $ram/log $disk/log && dmesg > $disk/dmesg && sync; }
save() { bounded 20 keep_log || log "the log is not on the disk"; }
restart() {
  log "restarting the tablet"
  save
  echo s > /proc/sysrq-trigger; sleep 3
  echo u > /proc/sysrq-trigger; sleep 3
  # An emergency restart: sleep_guard keeps the kernel log.
  echo b > /proc/sysrq-trigger
  sleep 60
}
as_before() { for setting in $settings; do echo ${setting#*=} > /proc/sys/kernel/${setting%=*}; done; }
stop() {
  log "FAILED at $level: $*"
  save
  case "$failed" in root|network) restart ;; esac
  log "the tablet stays on"
  save
  [ -z "$overall" ] || kill $overall 2>/dev/null
  as_before
  exit 1
}

new_mark() { mark=$((mark + 1)); echo "<6>sleep-test: mark $mark" > /dev/kmsg; }
new_lines() { dmesg | sed -n "/sleep-test: mark $mark\$/,\$p" | grep -v sleep-test:; }

check_root() {
  options=$(awk '$2 == "/" { o = $4 } END { print o }' /proc/mounts)
  case ",$options," in *,ro,*|*emergency_ro*) failed=root; stop "the root is read-only ($options)" ;; esac
  errors=$(cat /sys/fs/ext4/sd*/errors_count 2>/dev/null | awk '{ s += $1 } END { print s + 0 }')
  [ "$errors" = "$errors_before" ] || { failed=root; stop "ext4 counts $errors errors"; }
  dd if=/dev/urandom of=$ram/probe bs=1M count=8 2>/dev/null
  bounded 30 dd if=$ram/probe of=$disk/probe bs=1M oflag=direct conv=fsync 2>$ram/dd.out ||
    { failed=root; stop "cannot write the root ($(tail -n1 $ram/dd.out))"; }
  rm -f $ram/back
  bounded 30 dd if=$disk/probe of=$ram/back bs=1M iflag=direct 2>$ram/dd.out ||
    { failed=root; stop "cannot read the root ($(tail -n1 $ram/dd.out))"; }
  cmp $ram/probe $ram/back || { failed=root; stop "the root reads something else than it wrote"; }
  bad=$(new_lines | grep -iE 'phy initialization timed|failed to calibrate|I/O error|ufshcd.*(fail|error|timeout)|UNKNOWN\(0x|EXT4-fs (error|warning)|Aborting journal|Buffer I/O' | head -n 5)
  [ -z "$bad" ] || { failed=root; stop "storage errors: $bad"; }
  log "root: 8 MiB written and read, no storage error"
}
check_rest() {
  panel=$(dmesg | grep -i 'ana38407 panel id' | tail -n 1 | sed 's/^\[[^]]*\] *//')
  new=$(new_lines | grep -ic 'ana38407 panel id')
  log "panel: $panel ($new new). Screen: $(cat /sys/class/drm/card*-DSI-*/dpms 2>/dev/null)"
  case "$new:$panel" in 0:*|*:*"80 00 04"*) ;; *) stop "the panel does not answer" ;; esac
  if [ -e /proc/asound/cards ]; then
    cards=$(grep -c '^ *[0-9]' /proc/asound/cards)
    dsp=$(cat /sys/class/remoteproc/remoteproc*/state 2>/dev/null | tr '\n' ' ')
    log "sound: $cards cards, DSP: $dsp"
    [ "$cards" = "$cards_before" ] || stop "the sound card is gone"
    [ "$dsp" = "$dsp_before" ] || stop "the DSP is not as before ($dsp_before)"
  fi
  new_lines | grep -iE 'error|fail|timed? ?out|WARNING|Oops|BUG|hang|fault' | head -n 25 | sed 's/^/    /' >> $ram/log
}
network() { # The gateway of Wi-Fi answers
  gateway=$(ip -4 route show default 2>/dev/null | sed -n 's/^default via \([0-9.]*\) dev wl.*/\1/p' | head -n1)
  [ -n "$gateway" ] && ping -c1 -W2 "$gateway" >/dev/null 2>&1
}
wifi_off() {
  [ -z "$device" ] && return
  bounded 30 sh -c "echo $device > $wifi/unbind" || { failed=network; stop "cannot take Wi-Fi from its driver"; }
  sleep 2
}
wifi_on() {
  [ -z "$device" ] && return
  for try in 1 2 3 4 5; do
    [ -e $wifi/$device ] && break
    bounded 40 sh -c "echo $device > $wifi/bind" 2>/dev/null
    sleep 2
  done
  [ -e $wifi/$device ] || { failed=network; stop "Wi-Fi does not start again"; }
  for i in $(seq 1 60); do
    network && { log "Wi-Fi: the gateway answers after try $try"; return; }
    sleep 1
  done
  failed=network; stop "no answer from the gateway 60 seconds after Wi-Fi started"
}
count_of() { awk -v name="$1" '$0 ~ name { for (i = 2; $i ~ /^[0-9]+$/; i++) s += $i } END { print s + 0 }' /proc/interrupts; }

kernel_test() {
  # The levels from processors on exist only on the way to deep sleep.
  echo deep > /sys/power/mem_sleep 2>/dev/null
  case "$level:$(cat /sys/power/mem_sleep)" in
    processors:*"[deep]"*|core:*"[deep]"*|freezer:*|devices:*|platform:*) ;;
    *) stop "no deep sleep in this kernel" ;;
  esac
  for try in 1 2 3; do
    thaw=$(cat /sys/power/suspend_stats/failed_freeze)
    echo "$level" > /sys/power/pm_test || stop "no such test level"
    echo mem > /sys/power/state; code=$?
    echo none > /sys/power/pm_test
    # A wake-up event can end the freezing of the processes. No device went down then.
    [ $code != 0 ] && [ "$(cat /sys/power/suspend_stats/failed_freeze)" -gt "$thaw" ] || break
    log "a process did not freeze, try $try"; sleep 3
  done
  [ $code = 0 ] || stop "the kernel refused or could not go down: $(tail -n +1 /sys/power/suspend_stats/last_failed_* | tr '\n' ' ')"
}
real_sleep() {
  for try in 1 2 3; do
    before=$(cat $rtc/since_epoch)
    echo 0 > $rtc/wakealarm
    echo +$seconds > $rtc/wakealarm || stop "cannot set the alarm"
    if [ "$level" = deep ]; then
      echo deep > /sys/power/mem_sleep || stop "no deep sleep in this kernel"
      echo mem > /sys/power/state; code=$?
    else
      echo freeze > /sys/power/state; code=$?
    fi
    slept=$(($(cat $rtc/since_epoch) - before))
    echo 0 > $rtc/wakealarm
    irq=$(cat /sys/power/pm_wakeup_irq 2>/dev/null)
    log "$level: code $code, $slept seconds, woken by $irq $(sed -n "s/^ *$irq: .* \([^ ]*\)\$/\1/p" /proc/interrupts)"
    [ $code = 0 ] && [ $slept -ge $((seconds - 5)) ] && return
    [ $code = 0 ] || log "could not go down: $(tail -n +1 /sys/power/suspend_stats/last_failed_* 2>/dev/null | tr '\n' ' ')"
    # Something else woke it. That is no failure of the way up; try again.
    sleep 5
  done
  stop "three times not $seconds seconds"
}

level=before
log "levels: $*; kernel $(uname -r) $(uname -v)"
# The last way out for this script itself. It counts only time awake.
(sleep $((400 + 300 * $#)); echo "<3>sleep-test: takes too long" > /dev/kmsg; echo b > /proc/sysrq-trigger) &
overall=$!
insmod $ram/sleep_guard.ko 2>/dev/null
[ -e /sys/module/sleep_guard ] || stop "no sleep_guard"
log "sleep_guard: keeps the log of a restart: $(cat /sys/module/sleep_guard/parameters/saves)"
# A lost tablet restarts: also after an oops, an endless loop, or a process that waits for 2 minutes.
settings=
for setting in panic=10 panic_on_oops=1 softlockup_panic=1 hung_task_panic=1; do
  file=/proc/sys/kernel/${setting%=*}
  [ -e $file ] || { log "no $setting"; continue; }
  settings="$settings ${setting%=*}=$(cat $file)"
  echo ${setting#*=} > $file
done
errors_before=$(cat /sys/fs/ext4/sd*/errors_count 2>/dev/null | awk '{ s += $1 } END { print s + 0 }')
cards_before=$(grep -c '^ *[0-9]' /proc/asound/cards 2>/dev/null)
dsp_before=$(cat /sys/class/remoteproc/remoteproc*/state 2>/dev/null | tr '\n' ' ')
device=$(ls $wifi 2>/dev/null | grep '^0000:' | head -n1)
if [ -z "$device" ]; then
  [ -n "$SLEEP_TEST_WITHOUT_WIFI" ] || stop "Wi-Fi has no driver; it must run before the test"
elif ! network; then
  stop "the Wi-Fi gateway does not answer before the test"
fi
# The pen and the battery report their charge, and each report ends a sleep.
for source in /sys/class/power_supply/*/power/wakeup; do [ ! -e "$source" ] || echo disabled > "$source"; done
camera=$(cat /sys/bus/platform/devices/acb7000.isp/power/runtime_status 2>/dev/null)
[ "$camera" != active ] || stop "a camera is in use"
log "wake-up sources: $(grep -l enabled /sys/bus/*/devices/*/power/wakeup 2>/dev/null | sed 's,.*/\([^/]*\)/power/wakeup,\1,' | sort -u | tr '\n' ' ')"
new_mark
check_root
check_rest
case " $* " in *" s2idle "*|*" deep "*)
  irqs=$(count_of rtc_alarm)
  echo 0 > $rtc/wakealarm; echo +3 > $rtc/wakealarm; sleep 5
  [ "$(count_of rtc_alarm)" -gt "$irqs" ] || stop "the alarm of the clock does not come, so nothing would end a real sleep"
  log "the alarm of the clock works" ;;
esac
save

for level in "$@"; do
  log "=== $level begins"
  save
  new_mark
  start=$(cut -d. -f1 /proc/uptime)
  case "$level" in
    wifi) wifi_off; wifi_on ;;
    freezer) kernel_test ;;
    devices|platform|processors|core) wifi_off; kernel_test ;;
    s2idle|deep)
      # The guard counts the sleep too when the clock of the kernel goes on in s2idle.
      echo $((seconds + 45)) > /sys/module/sleep_guard/parameters/seconds
      wifi_off; real_sleep
      echo 45 > /sys/module/sleep_guard/parameters/seconds ;;
    *) stop "no such level" ;;
  esac
  log "$level: back after $(($(cut -d. -f1 /proc/uptime) - start)) seconds; $(cat /sys/power/suspend_stats/success) good, $(cat /sys/power/suspend_stats/fail) bad so far"
  check_root
  save
  case "$level" in wifi|freezer) ;; *) wifi_on ;; esac
  check_rest
  log "=== $level PASSED"
  save
done
kill $overall
as_before
rm -f $disk/probe $ram/probe $ram/back
log "ALL PASSED: $*"
save
