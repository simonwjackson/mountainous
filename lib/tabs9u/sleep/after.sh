#!/bin/sh
# What the tablet does after a sleep, and after a sleep that did not begin (../sleep.nix).
# before.sh copies this file and busybox to memory: when the storage does not come back,
# no program can be read. The files in $ram say what there is to undo.
ram=/run/tabs9u-sleep
mark=/var/lib/tabs9u/sleep-started
wifi=/sys/bus/pci/drivers/ath12k_wifi7_pci
export PATH=$ram/bin

say() { echo "<5>tabs9u-sleep: $*" > /dev/kmsg; }
# bounded SECONDS COMMAND...: 124 when it is not over by then. A process that waits for
# dead storage cannot be killed, so nothing here waits for one.
job=0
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
root_works() {
  case ",$(awk '$2 == "/" { o = $4 } END { print o }' /proc/mounts)," in *,ro,*|*emergency_ro*) return 1 ;; esac
  bounded 20 dd if=/dev/zero of=$mark.write bs=4096 count=1 oflag=direct conv=notrunc,fsync 2>/dev/null
}

if [ -e $ram/went ]; then
  if ! root_works; then
    # Nothing can be saved any more, and no program starts. The mark stays, so the next
    # start leaves sleep off. sleep_guard keeps the kernel log of this restart.
    say "the storage did not come back. Restarting the tablet"
    echo s > /proc/sysrq-trigger; sleep 3
    echo u > /proc/sysrq-trigger; sleep 3
    echo b > /proc/sysrq-trigger
    exit 1
  fi
  rmmod sleep_guard 2>/dev/null
  bounded 20 sh -c "rm -f $mark $mark.write; sync"
  say "back; the storage works"
fi

if [ -e $ram/wifi ]; then
  device=$(cat $ram/wifi)
  for try in 1 2 3; do
    [ ! -e $wifi/$device ] || break
    bounded 25 sh -c "echo $device > $wifi/bind" 2>/dev/null
    sleep 1
  done
  if [ -e $wifi/$device ]; then say "Wi-Fi is back after try $try"; else say "WI-FI DID NOT COME BACK. A restart of the tablet brings it"; fi
fi

if [ -e $ram/sensors ]; then
  bounded 15 /run/current-system/sw/bin/systemctl start --no-block tabs9u-sensors-wake.service
fi
rm -rf $ram
