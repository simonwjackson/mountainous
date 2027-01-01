# video-decoder.sh with our own modprobe, udevadm and /sys.
set -euo pipefail
script=$1
w=$(mktemp -d)
export TABS6_SYS=$w/sys W=$w
iris=$w/sys/bus/platform/devices/aa00000.video-codec/video4linux
modprobe() {
  echo "modprobe $*" >> "$W/calls"
  case "$*" in
    '-r qcom_iris') rm -rf "$TABS6_SYS/bus"; rm -f "$W/loaded" ;;
    qcom_iris)
      [ ! -e "$W/loaded" ] || return 0
      touch "$W/loaded"
      # One line of `starts` for each load: the nodes whose first open works.
      local good; good=$(head -n 1 "$W/starts"); sed -i 1d "$W/starts"
      [ "$good" != none ] || return 0
      mkdir -p "$TABS6_SYS"/bus/platform/devices/aa00000.video-codec/video4linux/video{0,1}
      echo "$good" > "$W/good" ;;
    *) return 9 ;;
  esac
}
udevadm() {
  case "$1" in
    settle) ;;
    info) echo ID_PATH=platform-aa00000.video-codec; if grep -q "${3##*/video}" "$W/good"; then echo ID_V4L_CAPABILITIES=:video_m2m:; fi ;;
    *) return 9 ;;
  esac
}
export -f modprobe udevadm
run() { # name, nodes that work at each load, wanted exit code, wanted loads and removals
  rm -rf "$iris" "$w"/{loaded,calls,good}
  printf '%s\n' $2 > "$w/starts"
  local rc=0 calls
  bash -e "$script" > "$w/log" 2>&1 || rc=$?
  calls=$(sed 's/modprobe //; s/-r qcom_iris/remove/; s/qcom_iris/load/' "$w/calls" | paste -sd ' ')
  if [ "$rc" != "$3" ] || [ "$calls" != "$4" ]; then echo "FAIL $1: exit $rc, $calls"; cat "$w/log"; exit 1; fi
  echo "PASS $1"
}
run 'firmware started: driver left alone' '01' 0 'load'
run 'decoder failed: one reload' '1 01' 0 'load remove load'
run 'encoder came first and failed: one reload' '0 01' 0 'load remove load'
run 'no node at all: one reload' 'none 01' 0 'load remove load'
run 'failed twice: driver removed, no third try' '1 1' 1 'load remove load remove'
