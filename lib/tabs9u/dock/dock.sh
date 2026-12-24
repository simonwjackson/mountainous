# shellcheck shell=bash
# The dock at the USB-C port (../dock.nix). First the tablet takes power from it, then the
# connector's fast lanes go to the monitor or to USB 3.
#
#   tabs9u-dock                      what the port does now
#   tabs9u-dock run                  what the unit does after each connection
#   tabs9u-dock release              after each run, also a killed one: leave nothing half done
#   tabs9u-dock auto|monitor|usb     choose who gets the lanes, and do it now (root)
#
# tests: test.sh puts plain files in the place of $sys and answers put() and nap().
set -u
export LC_ALL=C
sys=${TABS9U_SYS:-/sys}
mounts=${TABS9U_MOUNTS:-/proc/self/mounts}
tried=${TABS9U_TRIED:-/run/tabs9u-dock}
choice=${TABS9U_CHOICE:-/var/lib/tabs9u/dock-lanes}
port=$sys/class/typec/port0
partner=$sys/class/typec/port0-partner

nap() { sleep "$1"; }
read_file() { cat "$1" 2>/dev/null; }

# put FILE VALUE: 0 when the kernel takes it, 11 when it says "try again".
put() {
  local error
  [ -e "$1" ] || { echo "${1#"$sys"/} is gone"; return 1; }
  # shellcheck disable=SC2016
  error=$(timeout 20 bash -c 'echo "$2" > "$1"' put "$1" "$2" 2>&1) && return 0
  echo "${1#"$sys"/} does not take $2: ${error##*: }"
  case $error in *"temporarily unavailable"*) return 11 ;; esac
  return 1
}

# wait_for SECONDS COMMAND...: until the command succeeds.
wait_for() {
  local tries=$(($1 * 5)); shift
  until "$@"; do
    [ "$tries" -gt 0 ] || return 1
    tries=$((tries - 1)); nap 0.2
  done
}

# mark NAME VALUE / marked NAME VALUE: what was tried and failed, so that a step that
# makes the kernel report a change does not start itself again.
mark() { mkdir -p "$tried"; echo "$2" > "$tried/$1"; }
marked() { [ "$(read_file "$tried/$1")" = "$2" ]; }
# One number for each connection: sysfs makes a new folder for each partner.
connection() { stat -Lc %i "$partner" 2>/dev/null; }

awake() {
  case $(systemctl show -p ActiveState --value tabs9u-sleep.service) in
    activating|active|deactivating) return 1 ;;
  esac
}

# disk_in_use FOLDER: a disk under this USB device is mounted, swap or part of another device.
disk_in_use() {
  local disk name tree
  tree=$(readlink -f "$1") || return 1
  for disk in "$sys"/class/block/*; do
    case $(readlink -f "$disk") in "$tree"/*) ;; *) continue ;; esac
    name=${disk##*/}
    if grep -q "^/dev/$name " "$mounts" || [ -n "$(ls "$disk/holders" 2>/dev/null)" ]; then
      echo "/dev/$name is in use"
      return 0
    fi
  done
  return 1
}
usb_disk_in_use() {
  local hub
  for hub in "$sys"/bus/usb/devices/usb*; do
    [ -e "$hub" ] && disk_in_use "$hub" && return 0
  done
  return 1
}

# ---- Power ----

is_source() { case $(read_file "$port/power_role") in *"[source]"*) return 0 ;; esac; return 1; }
contract() { [ -e "$partner" ] && [ "$(read_file "$port/power_operation_mode")" = usb_power_delivery ]; }
feeds_us() { contract && ! is_source; }
feeds_it() { contract && is_source; }
is_hub() { [ "$(read_file "$partner/type")" = hub ]; }
back_to_dual() {
  case $(read_file "$port/port_type") in *"[dual]"*) ;; *) put "$port/port_type" dual ;; esac
}

# A dock that has a power supply of its own and lets the tablet feed it. Its Type-C part
# comes up as a sink, and the tablet's Try.SNK ends before the dock turns round.
take_power() {
  local try answer
  # Neither a stick nor a keyboard nor the pen has a contract; a phone or a laptop has
  # one and is no hub.
  [ -e "$partner" ] && is_source && wait_for 5 contract && wait_for 2 is_hub && is_source || return 0
  marked power "$(connection)" && return 0
  # The port is reset on the way, and every USB device goes and comes back.
  if usb_disk_in_use; then echo "The tablet goes on feeding the dock: a USB disk is in use"; return 0; fi

  echo "The tablet feeds the dock; asking the dock to feed the tablet"
  for try in 1 2 3; do
    put "$port/power_role" sink; answer=$?
    case $answer in
      0) wait_for 3 feeds_us && { echo "The dock feeds the tablet: it took the swap"; return 0; } ;;
      # "Wait": it can feed, but not now. So it has a supply.
      11) ;;
      *) echo "The dock has no power for the tablet"; mark power "$(connection)"; return 0 ;;
    esac
    [ "$try" = 3 ] || nap 1
  done
  is_source || return 0
  put "$port/port_type" sink || { mark power "$(connection)"; return 0; }
  if wait_for 8 feeds_us; then
    back_to_dual
    echo "The dock feeds the tablet"
    return 0
  fi
  echo "No power from the dock within 8 s: the tablet feeds it again"
  back_to_dual
  # The dock comes back as a new connection. Wait for it here, or it would start this again.
  wait_for 6 feeds_it || true
  mark power "$(connection)"
}

# ---- Lanes ----

# first FILE...: the first that there is. Nothing for a pattern without a match.
first() { [ ! -e "$1" ] || echo "$1"; }
alt() { first "$partner"/port0-partner.*/displayport; }
has_alt() { [ -n "$(alt)" ]; }
connector() { first "$sys"/class/drm/card*-DP-*; }
# The driver's own count of lanes, and the rate of each in kHz. HBR2 is the tablet's fastest.
dp_debug() { read_file "$(first "$sys"/kernel/debug/dri/*/DP-*/dp_debug)"; }
lanes() { dp_debug | awk '/num_lanes/ { print $3; exit }'; }
rate() { dp_debug | awk '/^[ \t]*rate =/ { r = $3; exit } END { print (r > 0) ? r : 540000 }'; }

pins() { read_file "$(alt)/pin_assignment" | sed -E 's/.*\[([A-F])\].*/\1/;t;d'; }
can_pins() { case " $(read_file "$(alt)/pin_assignment" | tr -d '[]') " in *" $1 "*) return 0 ;; esac; return 1; }
hpd() { [ "$(read_file "$(alt)/hpd")" = 1 ]; }
monitor() { hpd && [ "$(read_file "$(connector)/status")" = connected ] && [ -n "$(edid_id)" ]; }
lit() { monitor && [ -s "$(connector)/modes" ]; }
dark() { [ "$(read_file "$(connector)/enabled")" = disabled ]; }
edid_id() { [ -s "$(connector)/edid" ] && cksum < "$(connector)/edid" | cut -d' ' -f1; }

# Pins C: the monitor has a mode at its native size that needs four lanes and fits them.
# Else D, which leaves two lanes to USB 3. The driver goes down to 18 bits per pixel.
wanted_by_monitor() {
  od -An -v -tu1 -w1 "$(connector)/edid" | awk -v rate="$(rate)" '
    { b[NR - 1] = $1 + 0 }
    # A detailed timing at byte o: its clock in kHz and its size.
    function timing(o,  kbps, size) {
      if (b[o] == 0 && b[o + 1] == 0) return
      size = (b[o + 2] + int(b[o + 4] / 16) * 256) "x" (b[o + 5] + int(b[o + 7] / 16) * 256)
      if (native == "") native = size
      if (size != native) return
      kbps = (b[o] + b[o + 1] * 256) * 10 * 18
      if (kbps > 2 * rate * 8 && kbps <= 4 * rate * 8) four = 1
    }
    END {
      for (o = 54; o < 126; o += 18) timing(o)
      for (e = 128; e + 127 < NR; e += 128)
        if (b[e] == 2 && b[e + 2] >= 4)
          for (o = e + b[e + 2]; o + 17 < e + 127; o += 18) timing(o)
      print (four) ? "C" : "D"
    }'
}
wanted() {
  case $(read_file "$choice") in
    monitor) echo C ;;
    usb) echo D ;;
    *) wanted_by_monitor ;;
  esac
}

# The root of the USB 3 side.
usb3() {
  local hub
  for hub in "$sys"/bus/usb/devices/usb*; do
    if [ "$(read_file "$hub/speed")" -ge 5000 ] 2>/dev/null; then echo "$hub"; return; fi
  done
}
# The devices at that root; without a colon, which marks an interface.
usb3_devices() {
  local bus device
  bus=$(usb3); [ -n "$bus" ] || return 0
  for device in "${bus%/*}/${bus##*/usb}"-*; do
    case ${device##*/} in *:*|*.*) ;; *) [ ! -e "$device" ] || echo "$device" ;; esac
  done
}
usb3_back() { [ -n "$(usb3_devices)" ]; }

there() { [ "$(pins)" = "$1" ] && hpd && { [ -z "$(lanes)" ] || [ "$(lanes)" = "$2" ]; }; }

# lanes_to PINS: the monitor off, the pins, the monitor on. The PHY drops a change of the
# pins while DisplayPort runs, and nothing asks for it again (patches/0015 mends that).
lanes_to() {
  local count=2 code=0
  [ "$1" = D ] || count=4
  mark monitor-off yes
  put "$(connector)/status" off || return 1
  wait_for 4 dark || code=1
  nap 0.5
  [ $code = 0 ] && { put "$(alt)/pin_assignment" "$1" || code=1; }
  [ $code = 0 ] && { wait_for 12 there "$1" "$count" || code=1; }
  monitor_on || code=1
  [ $code = 0 ] && wait_for 8 lit
}
# "off" stays until "detect".
monitor_on() {
  marked monitor-off yes || return 0
  put "$(connector)/status" detect && rm -f "$tried/monitor-off"
}

give_lanes() {
  local want now state device
  [ -e "$partner" ] && wait_for 5 has_alt || return 0
  # A dock without a monitor, or one that is off: a later connection of it starts the unit.
  wait_for 15 monitor || return 0
  now=$(pins) want=$(wanted)
  state="$(connection) $(edid_id) $want"
  if [ "$now" != "$want" ]; then
    if marked lanes "$state"; then return 0; fi
    can_pins "$want" || { echo "The dock has no pins $want; $now stays"; return 0; }
    # USB 3 loses its lanes, and with them the disks on it.
    if [ "$want" = C ]; then
      for device in $(usb3_devices); do
        if disk_in_use "$device"; then echo "USB 3 keeps its lanes: a disk is in use"; return 0; fi
      done
    fi
    if lanes_to "$want"; then
      echo "Pins $want, $(lanes) lanes for the monitor"
    else
      echo "<4>No monitor with pins $want: back to $now"
      mark lanes "$state"
      if ! lanes_to "$now"; then
        monitor_on
        [ -e "$partner" ] || return 0
        echo "<3>The monitor did not come back with pins $now. Take the cable out and put it in again"
        return 1
      fi
    fi
  fi
  [ "$(pins)" != C ] || remove_dead_usb3
  [ "$now" != C ] || [ "$(pins)" = C ] || bring_usb3_back
}

# With pins C the kernel keeps the devices of USB 3, dead, beside their living copies on
# USB 2. The network adapter is then there twice, and the route goes to the dead one.
remove_dead_usb3() {
  local device
  for device in $(usb3_devices); do
    disk_in_use "$device" && continue
    put "$device/remove" 1 && echo "${device##*/} removed: USB 3 has no lanes"
  done
}
bring_usb3_back() {
  local switch
  [ -n "$(usb3)" ] || return 0
  if ! wait_for 6 usb3_back; then
    # The port sleeps on: switch it off and on.
    for switch in "$(usb3)"/*-0:1.0/usb*-port1/disable; do put "$switch" 1; put "$switch" 0; done
    wait_for 6 usb3_back || { echo "Nothing on USB 3. The dock's devices use USB 2"; return 0; }
  fi
  echo "USB 3 is back"
}

# ---- The commands ----

show() {
  local dp; dp=$(connector)
  echo "power: $(read_file "$port/power_role"), $(read_file "$port/power_operation_mode"); port $(read_file "$port/port_type")"
  echo "lanes: pins $(pins), $(lanes) for the monitor (${dp##*/} $(read_file "$dp/status")), choice $(read_file "$choice" || echo auto)"
  echo "USB 3: $(usb3_devices | sed 's,.*/,,' | tr '\n' ' ')"
}

main() {
  case ${1:-show} in
    show) show ;;
    run)
      # Never while the port's bus sleeps. The sleep waits for this unit, not the reverse.
      wait_for 150 awake || return 0
      take_power
      give_lanes
      ;;
    release) back_to_dual; monitor_on ;;
    auto|monitor|usb)
      mkdir -p "$(dirname "$choice")" && echo "$1" > "$choice" || return 1
      rm -f "$tried/lanes"
      systemctl start tabs9u-dock.service
      show
      ;;
    *) echo "usage: tabs9u-dock [auto|monitor|usb]" >&2; return 2 ;;
  esac
}
[ "${BASH_SOURCE[0]}" != "$0" ] || main "$@"
