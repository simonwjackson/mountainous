# Before a sleep (../sleep.nix). An error here means: no sleep. after.sh runs in each
# case and undoes what the files in $ram name.
#   BUSYBOX, AFTER, GUARD   the static busybox, after.sh, sleep_guard.ko
set -u
ram=/run/tabs9u-sleep
mark=/var/lib/tabs9u/sleep-started
wifi=/sys/bus/pci/drivers/ath12k_wifi7_pci
state() { systemctl show -p ActiveState --value "$1"; }
refuse() { echo "<3>No sleep: $*" >&2; exit 1; }

rm -rf $ram
mkdir -p $ram/bin
cp "$BUSYBOX" $ram/bin/busybox && $ram/bin/busybox --install -s $ram/bin && cp "$AFTER" $ram/after.sh || refuse "no memory"

[ ! -e $mark ] || refuse "the last one did not come back. To try again: rm $mark /run/systemd/sleep.conf.d/tabs9u.conf"
# The drivers that load late are not asleep in the middle of their start.
[ "$(cut -d. -f1 /proc/uptime)" -ge 120 ] || refuse "the tablet has just started"
for unit in panel adsp cameras qcomtee sensors video-files video-decoder; do
  [ "$(state tabs9u-$unit.service)" != activating ] || refuse "tabs9u-$unit still runs"
done

# An app that shows a camera sees black after the sleep, and gets it again when it asks.
if [ "$(cat /sys/bus/platform/devices/acb7000.isp/power/runtime_status 2>/dev/null)" = active ]; then
  timeout 10 systemctl stop braun.service
fi

# The daemon waits in a call to the DSP. A frozen process would lose the answer, so it
# ends now, for good: the DSP keeps the configuration. The proxy starts again after the sleep.
if [ -e /run/tabs9u-sensors-ready ] || [ "$(state tabs9u-hexagonrpcd.service)" = active ] || [ "$(state tabs9u-sensors-wake.service)" = activating ]; then
  [ -e /run/tabs9u-sensors-lost ] || touch $ram/sensors
  rm -f /run/tabs9u-sensors-ready
  timeout 25 systemctl stop tabs9u-sensors-wake.service iio-sensor-proxy.service tabs9u-hexagonrpcd.service
  [ "$(state tabs9u-hexagonrpcd.service)" != active ] || refuse "the sensors do not let go"
fi

# With its driver, Wi-Fi can hang the tablet on the way up (ath12k, early resume).
for device in $wifi/0000:*; do
  [ -e "$device" ] || continue
  echo "${device##*/}" > $ram/wifi
  timeout -k 2 30 sh -c "echo ${device##*/} > $wifi/unbind"
  [ ! -e "$device" ] || refuse "Wi-Fi does not leave its driver"
done

# The pen and the battery report their charge, and each report ends a sleep.
for source in /sys/class/power_supply/*/power/wakeup; do
  [ ! -e "$source" ] || echo disabled > "$source"
done

# The mark holds the battery level. after.sh writes $mark.write again to see whether the
# storage works; it is made here, so that a full disk does not look like a dead one.
mkdir -p /var/lib/tabs9u
battery=$(cat /sys/class/power_supply/sm5714-battery/capacity 2>/dev/null) || battery=100
touch $ram/went
if ! { dd if=/dev/zero of=$mark.write bs=4096 count=1 conv=fsync status=none && echo "$battery" > $mark && sync $mark /var/lib/tabs9u; }; then
  rm -f $mark $mark.write $ram/went
  refuse "cannot write the mark"
fi
# It restarts the tablet when the way down or up takes longer than 45 seconds.
[ -e /sys/module/sleep_guard ] || insmod "$GUARD" seconds=45 || refuse "no guard"
echo "ready"
