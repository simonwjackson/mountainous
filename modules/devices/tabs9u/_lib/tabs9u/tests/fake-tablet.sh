# A tablet made of plain files, for installer.sh and hook.sh. They run the
# shipped scripts with chroot, so each absolute path and #!/sbin/sh is real.
# tests.nix changes one thing: `[ -b` is `[ -f`, because a plain file stands
# for each block device.
#
# USERLAND has sbin/sh (mksh), sbin/bash and system/bin. OLD and NEW are boot
# sets. Run this as root of a user namespace: unshare -rm.
set -euo pipefail
parts='boot init_boot vendor_boot dtbo'
ufs=/sys/devices/platform/soc/1d84000.ufshc/host0/target0:0:0/0:0:0:0/block/sda
r=$PWD/tablet
passed=0
# bash cannot trap a signal that its caller ignored, for example nohup.
signals='env --default-signal=HUP,INT,TERM'

fail() {
  echo "FAIL: $case_name: $*"
  echo "--- output"; cat "$r/log" 2>/dev/null || true
  echo "--- screen"; cat "$r/proc/self/fd/3" 2>/dev/null || true
  echo "--- writes"; cat "$r/fake/writes" 2>/dev/null || true
  exit 1
}
ok() {
  passed=$((passed + 1))
  echo "ok $passed: $case_name"
}

# add_partition NAME NODE NUMBER SOURCE_FILE|SIZE
add_partition() {
  local sys=$r$ufs/$2
  mkdir -p "$sys/holders"
  echo "$3" > "$sys/partition"
  printf 'DEVNAME=%s\nPARTN=%s\nPARTNAME=%s\n' "$2" "$3" "$1" > "$sys/uevent"
  echo "259:$3" > "$sys/dev"
  ln -s "$ufs/$2" "$r/sys/class/block/$2"
  if [ -f "$4" ]; then
    cp --sparse=always "$4" "$r$nodes/$2"
  else
    truncate -s "$4" "$r$nodes/$2"
  fi
  chmod u+w "$r$nodes/$2"
  ln -s "$nodes/$2" "$r$byname/$1"
}

node_of() { echo "$r$(readlink "$r$byname/$1")"; }

mkdir -p "$r"/{system,nix/store,dev}
: > "$r/dev/null"
mount --bind /dev/null "$r/dev/null"
mount --bind "$USERLAND/system" "$r/system"
mount --rbind "${STORE:-/nix/store}" "$r/nix/store"

# $1 = twrp or nixos, $2 = the name of the case
new_tablet() {
  case_name=$2
  # Everything but the three mounts below is new for each case.
  rm -rf "$r"/{sbin,stubs,tmp,fake,external_sd,data,sideload,var,run,dev/block,dev/disk,proc,sys}
  rm -rf "$r"/nix/var "$r"/dev/sd*
  if [ "$1" = twrp ]; then
    nodes=/dev/block byname=/dev/block/by-name
  else
    nodes=/dev byname=/dev/disk/by-partlabel
  fi
  mkdir -p "$r"/{sbin,stubs,tmp,fake,external_sd,var/lib,run,proc/self/fd,sys/class/block}
  mkdir -p "$r$nodes" "$r$byname" "$r"/fake/{at,getsize64,getro,flushbufs}
  cp -P "$USERLAND"/sbin/* "$r/sbin/"
  cp "$STUBS"/* "$r/stubs/"
  echo 1800000000 > "$r/fake/date"
  : > "$r/fake/writes"
  : > "$r/fake/events"
  echo 0 > "$r/fake/pid"
  : > "$r/proc/self/fd/3"
  # The Android linker reads it, when USERLAND is the real TWRP ramdisk.
  ln -s /system/bin/toybox "$r/proc/self/exe"
  echo 'rootfs / rootfs rw 0 0' > "$r/proc/mounts"
  printf 'MemTotal: 12000000 kB\nMemAvailable: 1048576 kB\n' > "$r/proc/meminfo"
  echo '1 1 0:1 / / rw - rootfs rootfs rw' > "$r/proc/self/mountinfo"

  add_partition boot sda20 20 "$OLD/boot.img"
  add_partition init_boot sda21 21 "$OLD/init_boot.img"
  add_partition vendor_boot sda22 22 "$OLD/vendor_boot.img"
  add_partition dtbo sda23 23 "$OLD/dtbo.img"
  add_partition vbmeta sda24 24 131072
  printf 'AVB0' | dd of="$(node_of vbmeta)" conv=notrunc status=none
  vbmeta_flags '\0\0\0\2'
  # The measured size of userdata on the SM-X910. It does not fit 32 bits.
  add_partition userdata sda34 34 1007985586176
}

# at EVENT SCRIPT: a stub runs SCRIPT at EVENT. See stubs/event.
at() { printf '%s\n' "$2" > "$r/fake/at/$1"; }
# Forget the faults and the log, but keep the tablet.
next_run() {
  case_name=$1
  rm -rf "$r/fake/at" "$r/fake/dd-fail"
  mkdir "$r/fake/at"
  : > "$r/fake/writes"
  : > "$r/fake/events"
}

vbmeta_flags() { printf "$1" | dd of="$(node_of vbmeta)" bs=1 seek=120 conv=notrunc status=none; }

# Prints one line per partition. The target is 1 TB of holes: hash its start.
partition_hashes() {
  local part
  for part in $parts vbmeta; do echo "$part $(sha256sum < "$(node_of "$part")")"; done
  echo "userdata $(head -c 67108864 "$(node_of userdata)" | sha256sum)"
}

# Damage one byte that each fake image has.
damage() { printf X | dd of="$1" bs=1 seek=300000 conv=notrunc status=none; }

# Each written partition was flushed just before and just after a dd with fsync,
# and each rename came after a sync.
writes_are_durable() {
  local node
  for node in $(sed 's/.*[/]//' "$r/fake/writes" | sort -u); do
    grep -E "^(flushbufs|dd|dd-fsync)-$node$" "$r/fake/events" | awk -v root="$1" -v node="$node" '
      /^dd/ && !/^dd-fsync/ {exit 1}
      /^dd/ && node != root && last !~ /^flush/ {exit 1}
      last ~ /^dd/ && !/^flush/ {exit 1}
      {last = $0}
      END {if (last ~ /^dd/) exit 1}' || return 1
  done
  awk '/^mv-/ && !/-done$/ && last != "sync--done" {exit 1} {last = $0}' "$r/fake/events"
}

boot_set_is() {
  local part
  for part in $parts; do cmp -s "$1/$part.img" "$(node_of "$part")" || return 1; done
}

saved_sets() { find "$1" -maxdepth 1 -name 'tabs9u-boot-*' | sort; }
