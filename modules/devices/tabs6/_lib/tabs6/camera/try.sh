set -eu -o pipefail
umask 077
root=${TABS6_ROOT:-} # a test's own tree
sys=$root/sys run=$root/run/tabs6-camera-try keep=$root/var/lib/tabs6-camera-try
unit=tabs6-camera-try rules=$root/run/udev/rules.d/72-tabs6-camera-try.rules
modules="qcom_camss s5k5e9 phy_qcom_mipi_csi2 i2c_qcom_cci" # the order to unload
width=2592 height=1944

say() { echo "$(cut -d. -f1 /proc/uptime) s  $*"; }
# The last step, on the disk: after a hang it tells how far this came.
stage() { say "$*"; echo "$*" > "$keep/stage"; sync "$keep/stage" 2>/dev/null || sync; }
kernel() { journalctl -b -k -o cat; }
loaded() { [ -e "$sys/module/$1" ]; }

state() {
  for r in "$sys"/class/remoteproc/remoteproc*; do
    [ ! -e "$r/state" ] || echo "$(cat "$r/name"): $(cat "$r/state")"
  done
  for n in "$sys"/class/net/*; do
    if [ -e "$n/wireless" ] || [ -e "$n/phy80211" ]; then echo "${n##*/}: $(cat "$n/operstate")"; fi
  done
  echo "crashes in the kernel's log: $(kernel | grep -ciE 'fatal error received|crash detected|handling crash|Oops|BUG:' || true)"
  echo "clock, power or memory faults in it: $(kernel | grep -ciE 'status stuck|gdsc.*(stuck|fail)|arm-smmu.*fault' || true)"
  for m in $modules; do ! loaded "$m" || echo "loaded: $m"; done
  for r in "$sys"/class/regulator/regulator.*; do
    case "$(cat "$r/name" 2>/dev/null)" in cam_*) echo "$(cat "$r/name"): $(cat "$r/state")" ;; esac
  done
}

# Buses and power domains that wait for a driver stay at full speed: this costs battery.
waiting() {
  for f in "$sys"/devices/platform/state_synced "$sys"/devices/platform/soc@0/*/state_synced "$sys"/devices/platform/*/state_synced; do
    if [ -e "$f" ] && [ "$(cat "$f")" = 0 ]; then f=${f%/state_synced}; echo "waits: ${f##*/}"; fi
  done
}

ready() {
  node=$sys/firmware/devicetree/base/soc@0
  if [ "$(tr -d '\0' < "$node/cci@ac4b000/status" 2>/dev/null)" != okay ]; then
    echo "this kernel has no camera nodes: nothing done" >&2; exit 1
  fi
  for m in $modules; do
    if loaded "$m"; then echo "$m is loaded already: restart the tablet first" >&2; exit 1; fi
  done
}

load() {
  stage "loading $1"
  timeout 30 modprobe "$1"
}

sensor() {
  load i2c_qcom_cci
  load s5k5e9
  stage "waiting for the sensor"
  for _ in $(seq 20); do
    for bound in "$sys"/bus/i2c/drivers/s5k5e9/*-0010; do
      if [ -e "$bound" ]; then say "CHIP ID READ: the sensor answers as 0x559b (${bound##*/})"; return; fi
    done
    sleep 0.5
  done
  say "NO SENSOR. What the kernel says:"
  kernel | grep -iE 's5k5e9|cci|cam_' | tail -n 15 || true
  return 1
}

unload() {
  for m in $modules; do
    loaded "$m" || continue
    stage "unloading $m"
    timeout 30 modprobe -r "$m" || { say "$m does not go: restart the tablet"; return 1; }
  done
  rm -f "$rules"
  udevadm control --reload
}

frame() {
  load phy_qcom_mipi_csi2
  # Root alone gets the nodes. WirePlumber would open them, and then they stay.
  mkdir -p "${rules%/*}"
  cat > "$rules" <<'R'
ACTION=="remove", GOTO="end"
SUBSYSTEM=="video4linux", KERNEL=="v4l-subdev*", OWNER="root", GROUP="root", MODE="0600", TAG-="uaccess"
SUBSYSTEM=="video4linux", ATTR{name}=="msm_vfe*", OWNER="root", GROUP="root", MODE="0600", TAG-="uaccess"
SUBSYSTEM=="media", DRIVERS=="qcom-camss", OWNER="root", GROUP="root", MODE="0600", TAG-="uaccess"
LABEL="end"
R
  chmod 644 "$rules"
  udevadm control --reload
  load qcom_camss
  udevadm settle --timeout=10 || true

  media=
  for m in "$root"/dev/media*; do
    if media-ctl -d "$m" -p 2>/dev/null | grep -q '^driver *qcom-camss'; then media=$m; fi
  done
  if [ -z "$media" ]; then say "NO CAMSS. What the kernel says:"; kernel | grep -iE 'camss|csi2|csiphy' | tail -n 20 || true; return 1; fi
  name=$(media-ctl -d "$media" -p | sed -n 's/^- entity [0-9]*: \(s5k5e9 .*\) (.*/\1/p' | head -n1)
  if [ -z "$name" ]; then say "CAMSS has no sensor"; media-ctl -d "$media" -p | grep entity; return 1; fi

  stage "the way: $name, CSIPHY2, CSID0, VFE0"
  m() { media-ctl -d "$media" "$@"; }
  m -r
  m -l '"msm_csiphy2":1->"msm_csid0":0[1],"msm_csid0":1->"msm_vfe0_rdi0":0[1]'
  for pad in "\"$name\":0" '"msm_csiphy2":0' '"msm_csiphy2":1' '"msm_csid0":0' '"msm_csid0":1' '"msm_vfe0_rdi0":0'; do
    m -V "$pad[fmt:SGRBG10_1X10/${width}x${height} field:none]"
  done
  video=$(m -e msm_vfe0_video0)
  # A room in the evening: nearly the longest exposure of a 30 Hz frame, four times gain.
  v4l2-ctl -d "$(m -e "$name")" --set-ctrl=exposure=2000,analogue_gain=128
  v4l2-ctl -d "$video" --set-fmt-video=width=$width,height=$height,pixelformat=pgAA
  stride=$(v4l2-ctl -d "$video" --get-fmt-video | sed -n 's/.*Bytes per Line *: *//p' | head -n1)

  stage "one frame, after five that are thrown away"
  rm -f "$run/frame.raw"
  if timeout 20 v4l2-ctl -d "$video" --stream-mmap=4 --stream-skip=5 --stream-count=1 --stream-to="$run/frame.raw" && [ -s "$run/frame.raw" ]; then
    stage "the frame is there: $(stat -c %s "$run/frame.raw") bytes"
    python3 -B "$picture" "$run/frame.raw" "$width" "$height" "$stride" "$run/frame.png"
  else
    say "NO FRAME in 20 s. What the kernel says:"
    kernel | grep -iE 'camss|csid|csiphy|vfe|smmu|s5k5e9' | tail -n 25 || true
    return 1
  fi
}

# Loads, looks, and always unloads again. A unit: it ends without SSH too.
visit() {
  failed=0
  trap 'say stopped; unload || true; exit 1' TERM INT
  sensor && { [ "$1" = id ] || frame; } || failed=1
  unload || failed=1
  sleep 3
  if [ $failed = 0 ]; then echo "$1" > "$keep/passed"; stage "done: $1 passed"; else stage "done: $1 FAILED"; fi
  return $failed
}

compare() {
  state > "$run/after"
  if diff "$run/before" "$run/after"; then echo "as before: processors, Wi-Fi, faults, modules, supplies"
  else echo "CHANGED (< before, > after): restart the tablet before anything else"; exit 1; fi
}

start() {
  ready
  mkdir -p "$run" "$keep"
  if [ "$1" = frame ] && ! [ -e "$keep/passed" ]; then echo "the chip ID comes first: id" >&2; exit 1; fi
  state > "$run/before"
  rm -f "$run/log" "$run/after"
  : > "$run/log"
  sync
  systemd-run --quiet --unit=$unit --collect -p RuntimeMaxSec=180 -p TimeoutStopSec=90 \
    -p StandardOutput="append:$run/log" -p StandardError="append:$run/log" "$0" visit "$1"
  pid=$(systemctl show -P MainPID $unit)
  if [ "$pid" = 0 ]; then cat "$run/log"; else tail -n +1 -f --pid="$pid" "$run/log"; fi
  compare
  grep -q 'passed$' "$run/log"
}

case "${1:-}" in
  state) state; waiting ;;
  id | frame) start "$1" ;;
  visit) visit "$2" ;;
  log) cat "$run/log" ;;
  stage) cat "$keep/stage" ;;
  after) compare ;;
  unload) unload ;;
  forget) rm -rf "$run" "$keep" ;;
  *) echo "use: state, id, frame, log, stage, after, unload, forget" >&2; exit 2 ;;
esac
