# tabs6-boot-good (boot-acceptance.nix sets `timeout` and `units` above this).
# Never infer an accepted system from an I/O error.
set -euo pipefail
# The check (tabs6-checks.nix) points these at its own files.
sys=${TABS6_SYS:-/sys}
proc=${TABS6_PROC:-/proc}

# Seconds since power-on. Bash's SECONDS follows the wall clock, which the
# first time sync moved by 41 s, so the deadline came early.
uptime_s() {
  local up rest
  read -r up rest < "$proc/uptime"
  echo "${up%%.*}"
}
deadline=$(( $(uptime_s) + timeout ))
# A start by rokko-try has other parameters or another device tree than the
# entry it would accept.
if grep -qw 'rokko.try=1' "$proc/cmdline"; then
  rokko-try done
  echo 'A start by rokko-try: nothing is accepted'
  exit 0
fi
reason='cannot inspect the cache ESP'
marker=/run/tabs6-recovery-required
# For what may run only in an accepted system. Success of this unit does not say
# that: a rejection succeeds too, and then the tablet restarts.
accepted=/run/tabs6-accepted
hold() {
  local rc=$?
  if (( rc != 0 )); then
    echo "RECOVERY REQUIRED: $reason. The boot counter was not accepted. Before a restart, inspect journalctl -b -u tabs6-boot-good and verify LAST KNOWN GOOD with the operator." | tee "$marker" >&2
  fi
}
trap hold EXIT
esp=/dev/disk/by-partlabel/cache
booted=$(readlink -e /run/booted-system)
test -x "$booted/init"
for ((i=0; i<30; i++)); do
  if [[ -b $esp ]]; then break; fi
  sleep 1
done
test -b "$esp"

# Match the verified staging layout. The EFI binary must be the same one
# supplied by the candidate closure. No inference from titles or free space.
check_good() {
  local good
  test "$(cat "$sys"/class/scsi_disk/0:0:0:0/cache_type)" = "write through"
  good=$(readlink -e /nix/var/nix/gcroots/tabs6-lastgood)
  test -x "$good/init"
  test "$good" = "$1"
  cmp "$mnt/tabs6/lastgood/Image" "$good/kernel"
  cmp "$mnt/tabs6/lastgood/gts6lwifi.dtb" "$good/tabs6-dtb"
  local params
  params=$(cat "$good/kernel-params")
  cmp "$entries/tabs6-lastgood.conf" - <<END
title NixOS LAST KNOWN GOOD
version ${good##*/}
sort-key tabs6-lastgood
linux /tabs6/lastgood/Image
devicetree /tabs6/lastgood/gts6lwifi.dtb
options init=$good/init $params
END
}

check_fallback() {
  local vars=$sys/firmware/efi/efivars names good
  good=$(readlink -e /nix/var/nix/gcroots/tabs6-lastgood)
  test "$good" != "$booted"
  check_good "$good"
  cmp "$mnt/EFI/BOOT/BOOTAA64.EFI" "$booted/tabs6-systemd-boot.efi"
  cmp "$mnt/loader/loader.conf" - <<END
preferred tabs6-current.conf
default tabs6-lastgood.conf
timeout 3
editor no
console-mode keep
END
  test "$(findmnt -n -M "$vars" -o FSTYPE)" = efivarfs
  names=$(ls -A "$vars")
  test -n "$names"
  case "$names" in
    *LoaderEntryOneShot-*|*LoaderEntryDefault-*|*LoaderEntryPreferred-*) return 1 ;;
  esac
}

# Always call as a plain assignment (not an if/! test). A failed read,
# unmount or loop detach must abort the caller before any subsequent action.
inspect() (
  set -e
  local attached mnt loop entries file name text count=0 entry='' mounted=no
  attached=$(losetup -j "$esp")
  test -z "$attached"
  mnt=$(mktemp -d /run/tabs6-check.XXXXXX)
  loop=''
  trap 'if [[ $mounted == yes ]]; then umount "$mnt" || exit 1; fi
        if [[ -n $loop ]]; then losetup -d "$loop" || exit 1; fi
        rmdir "$mnt" || exit 1' EXIT
  loop=$(losetup --find --show --read-only --sector-size 512 "$esp")
  mount -t vfat -o ro,noatime,nodev,nosuid,noexec "$loop" "$mnt"
  mounted=yes
  mountpoint -q "$mnt"
  entries=$mnt/loader/entries
  for file in "$entries"/tabs6-current*.conf; do
    test -f "$file"
    count=$((count + 1))
    entry=$file
  done
  test "$count" = 1
  name=${entry##*/}
  text=$(sed -n 's/^options init=\(\/nix\/store\/[^ ]*\)\/init .*/\1/p' "$entry")
  if [[ $text != "$booted" ]]; then
    check_good "$booted"
    echo normal
    exit 0
  fi
  case $name in
    tabs6-current.conf) echo normal ;;
    tabs6-current+[0-3]-[1-3].conf)
      left=${name#*+}; left=${left%-*}
      done_count=${name##*-}; done_count=${done_count%.conf}
      test $((left + done_count)) -le 3
      check_fallback
      echo "$left-$done_count" ;;
    *) echo "Unconfirmed firmware counter: $name" >&2; exit 1 ;;
  esac
)

reason='ESP, counter or fallback not verified'
state=$(inspect)
if [[ $state == normal ]]; then
  touch "$accepted"
  echo 'Verified non-trial boot; nothing to do'
  exit 0
fi
echo "Counted start +$state; waiting until the tablet is ready"

# PID 1 must hold the Qualcomm watchdog: watchdog_open starts it. Never open
# the device here. Do not depend on WATCHDOG_SYSFS.
watchdog_held() {
  local fd
  [[ $(systemctl show --value -p RuntimeWatchdogUSec) == 30s ]] || return 1
  [[ $(readlink -e "$sys/class/watchdog/watchdog0/device/driver") == */drivers/qcom_wdt ]] || return 1
  for fd in "$proc"/1/fd/*; do
    if [[ $(readlink "$fd") == /dev/watchdog0 ]]; then return 0; fi
  done
  return 1
}

# The panel is lit by Denial, not only found by the kernel. The screen goes
# dark after 5 minutes without touch, which is after this has passed.
display_shown() {
  local panel
  pgrep -u simon -x deniald > /dev/null || return 1
  for panel in "$sys"/class/drm/card*-DSI-1; do
    if [[ $(< "$panel/status") == connected && $(< "$panel/enabled") == enabled ]]; then return 0; fi
  done
  return 1
}

gauge_reads() {
  local gauge=$sys/class/power_supply/sm5705-fuelgauge capacity
  capacity=$(< "$gauge/capacity") || return 1
  [[ $capacity =~ ^[0-9]+$ ]] && (( capacity <= 100 )) || return 1
  case $(< "$gauge/status") in
    Charging|Discharging|Full|'Not charging') return 0 ;;
    *) return 1 ;;
  esac
}

# What is absent now. wlan0 exists only once the modem runs the Wi-Fi
# firmware. A connection is not asked for: an update away from a known network
# must not fall back.
absent() {
  local unit
  for unit in "${units[@]}"; do
    systemctl is-active --quiet "$unit" || printf ' %s' "$unit"
  done
  watchdog_held || printf ' watchdog'
  display_shown || printf ' display'
  grep -qF 'Name="STMicroelectronics FTS1BA90A"' "$proc/bus/input/devices" || printf ' touch'
  [[ -d $sys/class/net/wlan0/phy80211 ]] || printf ' wifi'
  gauge_reads || printf ' charger-gauge'
  [[ -d $proc/asound/SMT860/pcm0p ]] || printf ' sound-card'
}

# Three looks in a row, 5 s apart: a session that starts and dies is not ready.
looks=0
while :; do
  missing=$(absent 2> /dev/null)
  if [[ -z $missing ]]; then looks=$((looks + 1)); else looks=0; fi
  if (( looks == 3 || $(uptime_s) >= deadline )); then break; fi
  sleep 5
done
reason='ESP changed or fallback unavailable at decision time'
current=$(inspect)
test "$current" = "$state"
if (( looks == 3 )); then
  reason='cannot verify the accepted entry'
  tabs6-esp bless
  result=$(inspect)
  test "$result" = normal
  touch "$accepted"
  echo "Accepted $(uptime_s) s after power-on"
  exit 0
fi
reason='trial expired; counter write or read-back failed'
if [[ $state != 0-* ]]; then tabs6-esp fail; fi
result=$(inspect)
test "$result" = "0-${state#*-}"
reason='reboot request failed after verified rejection'
echo "Not ready after $timeout s (absent:${missing:- nothing, but not for three looks}); verified +$result and LAST KNOWN GOOD; requesting reboot"
systemctl reboot
