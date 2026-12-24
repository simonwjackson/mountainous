#!/usr/bin/env bash
# dock.sh against a tablet of plain files. put() is the kernel's side: it checks each
# write and lets the port, the monitor and USB 3 follow. nap() lets the time go on.
#   test.sh DOCK_SH
set -u
dock=$1
top=$(mktemp -d); trap 'rm -rf "$top"' EXIT
root=$top/tablet
mkdir "$root"
export TABS9U_SYS=$root/sys TABS9U_MOUNTS=$root/mounts TABS9U_TRIED=$root/tried TABS9U_CHOICE=$root/choice
# shellcheck source=dock.sh
. "$dock"
failed=0

# The real put(), before the model takes its place.
echo old > "$top/file"
if put "$top/file" new && [ "$(cat "$top/file")" = new ] && ! put "$top/absent" new > "$top/log" && [ ! -e "$top/absent" ]
then echo "ok put writes, and makes no file"; else echo "FAILED put"; failed=1; fi

nap() { clock=$((clock + 1)); sleep_state; }
sleep_state() { [ "$clock" -lt "${wakes_at:-0}" ] || sleep_unit=inactive; }
systemctl() { echo "${sleep_unit:-inactive}"; }
dead_link() { [ "$no_link" = "$(pins)" ]; }

# connect TYPE CONTRACT: a partner at the port, which the tablet feeds.
connect() {
  local p=$root/sys/class/typec/port0-partner
  rm -rf "$p"; mkdir -p "$p"
  echo "$1" > "$p/type"
  echo "$2" > "$port/power_operation_mode"
}
us() { echo "[source] sink" > "$port/power_role"; }
them() { echo "source [sink]" > "$port/power_role"; }

# setup: the tablet, with nothing at the port and no monitor.
setup() {
  rm -rf "${root:?}"/*; mkdir -p "$root"/sys/class/{typec/port0,block,drm} "$root/sys/bus/usb/devices"
  : > "$root/mounts"; : > "$root/writes"
  echo "[dual] source sink" > "$port/port_type"; them; echo default > "$port/power_operation_mode"
  clock=0 sleep_unit=inactive wakes_at=0 swap=wait turns=yes broken='' no_link=''
}

# monitor_at PINS: the dock shows a monitor. USB 3 has its hub with pins D.
monitor_at() {
  local a=$partner/port0-partner.0/displayport c=$root/sys/class/drm/card1-DP-1 g=$root/sys/kernel/debug/dri/1/DP-1
  local u=$root/sys/devices/xhci
  mkdir -p "$a" "$c" "$g" "$u"/usb1 "$u/usb2/2-0:1.0/usb2-port1"
  echo 1 > "$a/hpd"; echo connected > "$c/status"; echo enabled > "$c/enabled"; echo 2880x1800 > "$c/modes"
  echo 480 > "$u/usb1/speed"; echo 10000 > "$u/usb2/speed"; echo 0 > "$u/usb2/2-0:1.0/usb2-port1/disable"
  ln -sfn "$u/usb1" "$root/sys/bus/usb/devices/usb1"; ln -sfn "$u/usb2" "$root/sys/bus/usb/devices/usb2"
  ln -sfn "$u/usb2/2-0:1.0" "$root/sys/bus/usb/devices/2-0:1.0"
  pins_now "$1"
  [ "$1" = C ] || usb3_device
}
usb3_device() {
  mkdir -p "$root/sys/devices/xhci/usb2/2-1/2-1.4"; touch "$root/sys/devices/xhci/usb2/2-1/remove"
  ln -sfn "$root/sys/devices/xhci/usb2/2-1" "$root/sys/bus/usb/devices/2-1"
  ln -sfn "$root/sys/devices/xhci/usb2/2-1/2-1.4" "$root/sys/bus/usb/devices/2-1.4"
}
pins_now() {
  local n=2; [ "$1" = D ] || n=4
  echo "C D E" | sed "s/$1/[$1]/" > "$partner/port0-partner.0/displayport/pin_assignment"
  printf '\tdrm_dp_link\n\t\trate = 540000\n\t\tnum_lanes = %s\n' $n > "$root/sys/kernel/debug/dri/1/DP-1/dp_debug"
}
# usb_disk DEVICE_FOLDER: a mounted disk under it.
usb_disk() {
  mkdir -p "$1/block/sdq/sdq1"
  ln -sfn "$1/block/sdq/sdq1" "$root/sys/class/block/sdq1"
  echo "/dev/sdq1 /run/media/disk ext4 rw 0 0" > "$root/mounts"
}

put() {
  local file=${1#"$root/sys/"} c=$root/sys/class/drm/card1-DP-1
  [ -e "$1" ] || { echo "$file is gone"; return 1; }
  echo "${file##*/}=$2" >> "$root/writes"
  case $file in
    */power_role)
      case $swap in
        wait) return 11 ;;
        no) return 1 ;;
        yes) them ;;
      esac ;;
    */port0/port_type)
      echo "dual source sink" | sed "s/$2/[$2]/" > "$1"
      if [ "$2" = sink ]; then
        # The reset makes a new partner, if the dock turns round.
        them; rm -rf "$partner"; echo default > "$port/power_operation_mode"
        [ "$turns" = no ] || connect hub usb_power_delivery
      elif [ ! -e "$partner" ]; then
        us; connect hub usb_power_delivery
      fi ;;
    */status)
      if [ "$2" = off ]; then echo disconnected > "$c/status"; echo disabled > "$c/enabled"
      elif [ "$(cat "$partner/port0-partner.0/displayport/hpd")" = 1 ]; then echo connected > "$c/status"; echo enabled > "$c/enabled"; fi ;;
    */pin_assignment)
      # As the PHY: no change while the monitor runs.
      [ "$(cat "$c/enabled")" = disabled ] || return 0
      if [ "$broken" = "$2" ]; then echo 0 > "$partner/port0-partner.0/displayport/hpd"
      else pins_now "$2"; echo 1 > "$partner/port0-partner.0/displayport/hpd"; fi
      # Without a removal before, the devices of USB 3 come back by themselves.
      [ "$2" != D ] || [ -e "$root/removed" ] || usb3_device ;;
    */remove) rm -rf "$root/sys/devices/xhci/usb2/2-1" "$root"/sys/bus/usb/devices/2-1*; touch "$root/removed" ;;
    */disable) [ "$2$(cat "$1")" != 01 ] || { usb3_device; rm -f "$root/removed"; }; echo "$2" > "$1" ;;
  esac
}

writes() { tr '\n' ' ' < "$root/writes" | sed 's/ $//'; }
check() { # NAME WANTED_WRITES [MORE...]: a further argument is a command that must hold.
  local name=$1 want=$2 got; shift 2
  got=$(writes)
  if [ "$got" != "$want" ]; then echo "FAILED $name: wrote '$got', not '$want'"; failed=1; return; fi
  while [ $# -gt 0 ]; do eval "$1" || { echo "FAILED $name: $1"; failed=1; return; }; shift; done
  echo "ok $name"
}
run() { (main run) > "$root/log" 2>&1; }
says() { grep -q "$1" "$root/log"; }

# ---- Power ----
setup; run; check "nothing at the port" ""
setup; us; connect "" default; run; check "a USB stick or a keyboard: fed, no contract" ""
setup; us; connect peripheral usb_power_delivery; run; check "a phone that the tablet feeds" ""
setup; connect hub usb_power_delivery; run; check "a dock that already feeds the tablet" ""
setup; us; connect hub usb_power_delivery; swap=no; run
check "a hub without a supply is asked once" "power_role=sink" 'says "no power for the tablet"'
run; check "and not again" "power_role=sink"
setup; us; connect hub usb_power_delivery; swap=yes; run; check "a dock that takes the swap" "power_role=sink" feeds_us
setup; us; connect hub usb_power_delivery; run
check "Simon's dock says wait" "power_role=sink power_role=sink power_role=sink port_type=sink port_type=dual" feeds_us 'says "The dock feeds the tablet"'
run; check "a second start does nothing" "power_role=sink power_role=sink power_role=sink port_type=sink port_type=dual"
setup; us; connect hub usb_power_delivery; turns=no; run
check "no power within 8 s" "power_role=sink power_role=sink power_role=sink port_type=sink port_type=dual" feeds_it 'grep -q "\[dual\]" "$port/port_type"'
run; check "and no loop" "power_role=sink power_role=sink power_role=sink port_type=sink port_type=dual"
rm -rf "$partner"; connect hub usb_power_delivery; us; turns=yes; : > "$root/writes"; run
check "the next connection is tried again" "power_role=sink power_role=sink power_role=sink port_type=sink port_type=dual" feeds_us
setup; us; connect hub usb_power_delivery; monitor_at D; usb_disk "$root/sys/devices/xhci/usb2/2-1"; run
check "a mounted disk on the dock" "" is_source 'says "USB disk is in use"'
setup; us; connect hub usb_power_delivery; sleep_unit=active; wakes_at=20
check "not during a sleep" "" '! awake'
run; check "but after it" "power_role=sink power_role=sink power_role=sink port_type=sink port_type=dual" feeds_us
setup; us; connect hub usb_power_delivery; sleep_unit=active; wakes_at=100000; run; check "never while it sleeps on" ""

# ---- Lanes ----
to_c="status=off pin_assignment=C status=detect remove=1"
to_d="status=off pin_assignment=D status=detect disable=1 disable=0"
fast_monitor() { echo monitor > "$root/choice"; }
fast_usb() { echo usb > "$root/choice"; }
setup; connect hub usb_power_delivery; monitor_at D; run; check "without a choice: fast USB, nothing to do" "" lit usb3_back
setup; connect hub usb_power_delivery; monitor_at C; run; check "without a choice, and the kernel took C" "${to_d% disable=1*}" '[ "$(pins) $(lanes)" = "D 2" ]' lit usb3_back
setup; connect hub usb_power_delivery; monitor_at D; fast_monitor; run
check "choice: fast monitor" "$to_c" '[ "$(pins) $(lanes)" = "C 4" ]' lit '! usb3_back'
run; check "a second start does nothing" "$to_c"
usb3_device; run; check "dead USB 3 devices go, also later" "$to_c remove=1" '! usb3_back'
: > "$root/writes"; fast_usb; run; check "choice: fast USB, after it" "$to_d" '[ "$(pins)" = D ]' lit usb3_back 'says "USB 3 is back"'
for fault in broken no_link; do
  setup; connect hub usb_power_delivery; monitor_at D; fast_monitor; declare "$fault=C"; run
  back="status=off pin_assignment=C status=detect status=off pin_assignment=D status=detect remove=1 disable=1 disable=0"
  check "no picture with four lanes ($fault): back" "$back" '[ "$(pins)" = D ]' lit usb3_back
  run; check "and no loop" "$back"
done
setup; connect hub usb_power_delivery; monitor_at D; fast_monitor; usb_disk "$root/sys/devices/xhci/usb2/2-1"; run
check "a disk on USB 3 keeps its lanes" "" usb3_back 'says "a disk is in use"'
setup; connect hub usb_power_delivery; monitor_at D; fast_monitor; echo disconnected > "$root/sys/class/drm/card1-DP-1/status"; run
check "a dock without a monitor" ""
setup; connect hub usb_power_delivery; monitor_at D; mark monitor-off yes; echo disconnected > "$root/sys/class/drm/card1-DP-1/status"
main release > "$root/log" 2>&1; check "after a killed run the monitor comes on" "status=detect" lit
setup; us; connect hub usb_power_delivery; echo "dual source [sink]" > "$port/port_type"
main release > "$root/log" 2>&1; check "and the port is dual" "port_type=dual"
# Both steps in one run: power first. The dock's monitor comes with each connection.
setup; us; connect hub usb_power_delivery; fast_monitor
real_connect=$(declare -f connect); eval "${real_connect/connect/connect_only}"
connect() { connect_only "$@"; monitor_at D; }
connect hub usb_power_delivery; run
check "power first, then the lanes" "power_role=sink power_role=sink power_role=sink port_type=sink port_type=dual $to_c" feeds_us lit
exit $failed
