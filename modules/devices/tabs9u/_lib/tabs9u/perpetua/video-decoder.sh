# Start the video decoder (video.nix, docs/tabs9u-perpetua.md "Video"). It runs
# once per boot, under tabs9u-guarded, after the audio DSP has started well.
#
# Three providers keep the votes of the boot until the decoder's drivers are
# there: the power rails (rpmhpd), the main clock controller (gcc) and the
# buses. Loading the drivers would drop all of them in one moment. Here they go
# one after the other, and each step is on the disk before it starts, so after
# a reset the last line in the journal names the step.
sys=${TABS9U_TEST_SYS:-/sys} # the test in a virtual machine has its own
devices=$sys/bus/platform/devices
step() { echo "$*"; echo "tabs9u-video: $*" > /dev/kmsg; journalctl --sync; sync; }
fail() { step "STOP: $*"; exit 1; }
dsp() { grep -qx running "$sys"/class/remoteproc/remoteproc*/state; }
# A DSP that stops here would stop at each boot, and take the sound with it. 137 is the
# code of a step that hung: tabs9u-guarded then leaves the decoder out from now on.
alive() {
  sleep 5
  dsp || { step "STOP: the audio DSP stopped after: $1"; exit 137; }
}

# The kernel takes exactly the character 1 here, without a newline.
release() {
  [ -e "$1/state_synced" ] || return 0
  [ "$(cat "$1/state_synced")" = 0 ] || return 0
  printf 1 > "$1/state_synced"
}

# Nothing is dropped before these three hold.
dsp || fail "the audio DSP does not run (tabs9u-adsp.service, 90 s after the start)"
# After a switch without a restart the running tree can be one without the decoder.
[ "$(tr -d '\0' < "$sys/firmware/devicetree/base/soc@0/video-codec@aa00000/status")" = okay ] ||
  fail "the decoder is off in the running device tree. Restart the tablet"
[ -s /lib/firmware/qcom/vpu/vpu30_4v.mbn ] || fail "no firmware (tabs9u-video-files.service)"

step "1 of 5: drop the boot votes of the power rails"
release "$devices"/17a00000.rsc:power-controller
alive "the power rails"
step "2 of 5: drop the boot votes of the main clock controller"
release "$devices"/100000.clock-controller
alive "the clock controller"
step "3 of 5: drop the boot votes of the buses"
for bus in "$devices"/*.interconnect "$devices"/interconnect-*; do release "$bus"; done
alive "the buses"
step "4 of 5: load videocc_sm8550"
modprobe videocc_sm8550
alive "videocc_sm8550"
# udev opens each new video device, so this also starts the firmware.
step "5 of 5: load qcom_iris"
modprobe qcom_iris
udevadm settle --timeout=20 || true
alive "qcom_iris"
name=$(grep -lx qcom-iris-decoder "$sys"/class/video4linux/video*/name) || fail "there is no decoder"
name=${name%/name}
step "the decoder is /dev/${name##*/}"
