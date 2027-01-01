# tabs6-video-decoder (video-decoder.nix).
set -euo pipefail
# The check points this at its own files.
sys=${TABS6_SYS:-/sys}

# udev's v4l_id opens both nodes as they appear, and the first open starts the
# firmware. An open that failed leaves its node without capabilities. Look at
# both: only the one that came first fails. Opening a node here would start
# the firmware again on hardware that was never switched off.
state() {
  local node found=no
  udevadm settle --timeout=30
  for node in "$sys"/bus/platform/devices/aa00000.video-codec/video4linux/video*; do
    if [[ ! -e $node ]]; then break; fi
    found=yes
    if ! udevadm info --query=property --path="$node" | grep -q '^ID_V4L_CAPABILITIES='; then
      echo failed
      return
    fi
  done
  if [[ $found == yes ]]; then echo ready; else echo absent; fi
}

modprobe qcom_iris
before=$(state)
if [[ $before == ready ]]; then
  echo 'Video decoder ready'
  exit 0
fi
echo "Video decoder $before; loading the driver once more"
modprobe -r qcom_iris
modprobe qcom_iris
after=$(state)
if [[ $after == ready ]]; then
  echo 'Video decoder ready after one reload'
  exit 0
fi
# Crashed firmware runs on and faults some ten thousand times a second.
modprobe -r qcom_iris
echo "Video decoder $after after one reload: off until the next start, video plays in software" >&2
exit 1
