set -euo pipefail
w=$(mktemp -d)
cd "$w"
mkdir -p /run /nix/var/nix/gcroots /dev/disk/by-partlabel "$out"
truncate -s 64M cache
mkfs.vfat -F 32 -S 512 cache > /dev/null
ln -s "$(losetup --find --show cache)" /dev/disk/by-partlabel/cache

with_esp() { # command, in the root of the boot partition
  local loop rc=0
  loop=$(losetup --find --show --sector-size 512 /dev/disk/by-partlabel/cache)
  mkdir -p m
  mount -t vfat "$loop" m
  (cd m && "$@") || rc=$?
  umount m
  losetup -d "$loop"
  return $rc
}
entry() { # slot system title folder
  printf 'title %s\nversion %s\nsort-key tabs6-%s\nlinux /tabs6/%s/Image\ndevicetree /tabs6/%s/gts6lwifi.dtb\noptions init=%s/init %s\n' \
    "$3" "${2##*/}" "$1" "$4" "$4" "$2" "$(cat "$2/kernel-params")"
}
slot() { mkdir -p "tabs6/$1"; cp "$2/kernel" "tabs6/$1/Image"; cp "$2/tabs6-dtb" "tabs6/$1/gts6lwifi.dtb"; }
after_trial() {
  mkdir -p EFI/BOOT loader/entries
  cp "$new/tabs6-systemd-boot.efi" EFI/BOOT/BOOTAA64.EFI
  printf 'preferred tabs6-current.conf\ndefault tabs6-lastgood.conf\ntimeout 3\neditor no\nconsole-mode keep\n' > loader/loader.conf
  slot lastgood "$lastgood"; slot current "$korri"; slot trial "$trial"
  entry lastgood "$lastgood" 'NixOS LAST KNOWN GOOD' lastgood > loader/entries/tabs6-lastgood.conf
  entry current "$korri" NixOS current > loader/entries/tabs6-current.conf.saved
  entry current "$trial" 'Perpetua 7.4.0 trial' trial > loader/entries/tabs6-current.conf
}
entries() { (cd loader/entries && echo *); }
rename() { mv "loader/entries/tabs6-current$1.conf" "loader/entries/tabs6-current$2.conf"; }
lastgood_sum() { cat tabs6/lastgood/* loader/entries/tabs6-lastgood.conf | sha256sum; }

# The tablet as the script sees it.
export TABS6_SYS=$w/sys TABS6_PROC=$w/proc STATE=$w/state
ready() {
  rm -rf sys proc state
  mkdir -p state/units sys/class/{scsi_disk/0:0:0:0,drm/card1-DSI-1,power_supply/sm5705-fuelgauge,net/wlan0/phy80211,watchdog/watchdog0/device} \
    sys/firmware/efi/efivars sys/drivers/qcom_wdt proc/1/fd proc/bus/input proc/asound/SMT860/pcm0p
  echo 'write through' > sys/class/scsi_disk/0:0:0:0/cache_type
  echo connected > sys/class/drm/card1-DSI-1/status
  echo enabled > sys/class/drm/card1-DSI-1/enabled
  echo 80 > sys/class/power_supply/sm5705-fuelgauge/capacity
  echo Discharging > sys/class/power_supply/sm5705-fuelgauge/status
  ln -s "$w/sys/drivers/qcom_wdt" sys/class/watchdog/watchdog0/device/driver
  touch sys/firmware/efi/efivars/LoaderInfo-x state/session
  ln -s /dev/watchdog0 proc/1/fd/30
  ln -s /proc/uptime proc/uptime
  echo 'root=x rw' > proc/cmdline
  echo 'N: Name="STMicroelectronics FTS1BA90A"' > proc/bus/input/devices
}
systemctl() {
  case "$*" in
    'is-active --quiet '*) [ ! -e "$STATE/down-$3" ] ;;
    'show --value -p RuntimeWatchdogUSec') echo 30s ;;
    reboot) touch "$STATE/reboot" ;;
    *) echo "unexpected: systemctl $*" >&2; return 9 ;;
  esac
}
findmnt() { echo efivarfs; }
pgrep() { [ "$*" = '-u simon -x deniald' ] && [ -e "$STATE/session" ]; }
export -f systemctl findmnt pgrep

assess() { # seconds the script waits
  sed "s/^timeout=.*/timeout=$1/" "$assessment" > script
  rm -f /run/tabs6-accepted
  local rc=0 mark=no said=no
  bash -e script > log 2>&1 || rc=$?
  if [ -e /run/tabs6-accepted ]; then mark=yes; fi
  if grep -qE '^(Accepted|Verified non-trial boot)' log; then said=yes; fi
  is 'the mark of an accepted system is there only then' "$mark" "$said"
  return $rc
}
is() { [ "$2" = "$3" ] || { echo "FAIL $1: '$2', want '$3'"; cat log; exit 1; }; echo "$1" >> "$out/passed"; }
says() { grep -qF -- "$2" log || { echo "FAIL $1: no '$2'"; cat log; exit 1; }; echo "$1" >> "$out/passed"; }
rebooted() { [ -e state/reboot ] && echo yes || echo no; }
boot() { rm -f /run/booted-system /run/tabs6-recovery-required /run/tabs6-accepted; ln -s "$1" /run/booted-system; }

with_esp after_trial
ln -s "$lastgood" /nix/var/nix/gcroots/tabs6-lastgood
before=$(with_esp lastgood_sum)
ready
boot "$trial"

: > log
tabs6-esp install "$new" > log
L=tabs6-lastgood.conf
is 'install: three starts for the new system, the saved entry stays out of the way' \
  "$(with_esp entries)" "tabs6-current+3-0.conf tabs6-current.conf.saved $L"
is 'install: LAST KNOWN GOOD untouched' "$(with_esp lastgood_sum)" "$before"
is 'install: the new kernel is in place' "$(with_esp cat tabs6/current/Image)" 'kernel new'

boot "$new"
with_esp rename +3-0 +2-1
assess 60
says 'first start: accepted' 'Accepted'
is 'first start: no counter left' "$(with_esp entries)" "tabs6-current.conf tabs6-current.conf.saved $L"
is 'first start: no restart' "$(rebooted)" no
assess 60
says 'next start: nothing to do' 'Verified non-trial boot'

# A start that died before its log began spent a try. The clock jumps an hour
# while the session is not up yet: bash's SECONDS would end the wait there.
with_esp rename '' +1-2
rm state/session
assess 60 & job=$!
sleep 3; date -s '+1 hour' > /dev/null; sleep 6; touch state/session
wait $job
says 'lost start and clock jump: accepted' 'Accepted'
is 'lost start and clock jump: no counter left' "$(with_esp entries)" "tabs6-current.conf tabs6-current.conf.saved $L"

# tabs6-start-trace restarted two hung starts: this is the third and last try.
ready
with_esp rename '' +0-3
assess 60
says 'third start after two restarts: accepted' 'Accepted'
is 'third start after two restarts: no counter left' "$(with_esp entries)" "tabs6-current.conf tabs6-current.conf.saved $L"
ready
with_esp rename '' +0-3
rm state/session
assess 0
says 'third start, not ready: named' 'absent: display)'
is 'third start, not ready: LAST KNOWN GOOD is next' "$(with_esp entries)" "tabs6-current+0-3.conf tabs6-current.conf.saved $L"
is 'third start, not ready: restart' "$(rebooted)" yes
with_esp rename +0-3 ''

reject() { # name command
  ready
  with_esp rename '' +2-1
  eval "$2"
  assess 0
  says "$1 absent: named" "absent: $1)"
  is "$1 absent: tries spent" "$(with_esp entries)" "tabs6-current+0-1.conf tabs6-current.conf.saved $L"
  is "$1 absent: restart" "$(rebooted)" yes
  with_esp rename +0-1 ''
}
for unit in $(sed -n 's/^units=( \(.*\) )$/\1/p' "$assessment"); do reject "$unit" "touch state/down-$unit"; done
reject watchdog 'rm proc/1/fd/30'
reject display 'rm state/session'
reject display 'echo disabled > sys/class/drm/card1-DSI-1/enabled'
reject touch ': > proc/bus/input/devices'
reject wifi 'rm -r sys/class/net/wlan0'
reject charger-gauge 'rm sys/class/power_supply/sm5705-fuelgauge/capacity'
reject charger-gauge 'echo Unknown > sys/class/power_supply/sm5705-fuelgauge/status'
reject sound-card 'rm -r proc/asound/SMT860'

# The clean-up in docs/operations/rokko-perpetua.md.
ready
with_esp rm -r tabs6/trial loader/entries/tabs6-current.conf.saved
assess 60
says 'trial files gone: still verified' 'Verified non-trial boot'

# rokko-try: one start with another parameter, then the current entry again.
ready
conf=$(with_esp cat loader/loader.conf)
rokko-try once qnoc_sm8150.drop_boot_votes=1 > log
is 'one start: entries' "$(with_esp entries)" "rokko-once+1-0.conf tabs6-current.conf $L"
is 'one start: preferred once, then the current entry' "$(with_esp head -2 loader/loader.conf)" "$(printf 'preferred rokko-once.conf\ndefault tabs6-current.conf')"
is 'one start: the parameter is added' "$(with_esp grep options loader/entries/rokko-once+1-0.conf)" \
  "options init=$new/init $(cat "$new/kernel-params") rokko.try=1 qnoc_sm8150.drop_boot_votes=1"
with_esp mv loader/entries/rokko-once+1-0.conf loader/entries/rokko-once+0-1.conf
echo 'root=x rw rokko.try=1' > proc/cmdline
assess 60
says 'one start: nothing accepted' 'nothing is accepted'
is 'one start: no restart' "$(rebooted)" no
is 'one start: gone' "$(with_esp entries)" "tabs6-current.conf $L"
is 'one start: loader.conf as before' "$(with_esp cat loader/loader.conf)" "$conf"

# The menu entry, right after an install: the new kernel with the old device tree.
with_esp rename '' +3-0
echo old-tree > old.dtb
if rokko-try once x=1 > log 2>&1; then echo 'FAIL one start before acceptance'; exit 1; fi
says 'one start: refused before the system is accepted' 'not accepted yet'
rokko-try menu --dtb old.dtb > log
is 'menu: entries' "$(with_esp entries)" "rokko-menu.conf tabs6-current+3-0.conf $L"
is 'menu: old device tree' "$(with_esp cat tabs6/rokko-menu.dtb)" old-tree
is 'menu: same kernel' "$(with_esp sed -n 's/^linux //p' loader/entries/rokko-menu.conf)" /tabs6/current/Image
assess 60
is 'menu: a start by it accepts nothing' "$(with_esp entries)" "rokko-menu.conf tabs6-current+3-0.conf $L"
ready
with_esp rename +3-0 +2-1
assess 60
says 'menu: a normal start still accepts' 'Accepted'
rokko-try undo > log
is 'undo: nothing left' "$(with_esp entries)" "tabs6-current.conf $L"
is 'undo: no device tree left' "$(with_esp ls tabs6)" "$(printf 'current\nlastgood')"

# Without a verified fallback nothing is accepted, spent or restarted.
ready
with_esp rename '' +2-1
with_esp sh -c 'echo damage >> tabs6/lastgood/gts6lwifi.dtb'
if assess 0; then echo 'FAIL damaged fallback: passed'; exit 1; fi
says 'damaged fallback: reported' 'RECOVERY REQUIRED'
is 'damaged fallback: counter untouched' "$(with_esp entries)" "tabs6-current+2-1.conf $L"
is 'damaged fallback: no restart' "$(rebooted)" no
is 'nothing left attached' "$(losetup -n -O BACK-FILE -a | wc -l)" 1
