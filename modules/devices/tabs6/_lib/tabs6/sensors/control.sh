# The steps of tabs6-sensors.service around hexagonrpcd (default.nix), as root.
# Needs: run, state, device, group, light (1 or 0), and copy_files.
mark=$state/started
dsp_state() {
  local dsp
  for dsp in "${TABS6_REMOTEPROC:-/sys/class/remoteproc}"/remoteproc*; do
    if [ "$(cat "$dsp/name")" = slpi ]; then cat "$dsp/state"; return; fi
  done
  echo absent
}
# The first reading, or ssccli's last words.
reading() {
  local out
  out=$(timeout 8 ssccli --sensor "$1" --timeout 2 2>&1) || true
  grep -m1 'sensor measurement:' <<< "$out" || { tail -n1 <<< "$out"; return 1; }
}

case $1 in
  # A tablet that died in the first minute of the sensors starts without them.
  allowed)
    if [ -e "$mark" ]; then
      echo "<3>The tablet did not survive the last start of the sensors, so they stay off. To try again: rm $mark; systemctl start tabs6-sensors"
      exit 1
    fi
    ;;

  prepare)
    udevadm wait --timeout=60 "$device"
    test "$(dsp_state)" = running
    mkdir -p "$run" "$state"
    rm -f "$run/ready" "$run/light"
    copy_files
    chown "$group:$group" "$device"
    touch "$mark"
    sync "$mark" "$state"
    ;;

  # hexagonrpcd runs. Only a reading proves a sensor, and iio-sensor-proxy ends for
  # good when it finds none. Without a reading hexagonrpcd stays: the DSP keeps its
  # one session, so another start could not attach before the DSP starts again.
  ready)
    found=
    for try in $(seq 10); do
      if sample=$(reading accelerometer); then found=1; break; fi
      sleep 2
    done
    if [ -n "$found" ]; then
      echo "try $try: $sample"
      # The proxy waits for ever for a light sensor that does not answer, and then
      # has no accelerometer either. So it hears of the light only after a reading.
      if [ "$light" = 0 ]; then :; elif sample=$(reading light); then echo "$sample"; touch "$run/light"; else echo "no reading from the light sensor: $sample"; fi
      # Not trigger --settle: it can wait for ever.
      timeout 10 udevadm trigger --action=change "$device" || true
      udevadm settle --timeout=10 || true
      touch "$run/ready"
      timeout 60 systemctl restart iio-sensor-proxy.service || echo "<3>iio-sensor-proxy does not start"
    else
      echo "<3>no reading from the accelerometer: $sample"
    fi
    # A DSP or a tablet that dies of this does so in the first seconds.
    sleep 10
    echo "sensor DSP: $(dsp_state)"
    rm -f "$mark"
    ;;

  # Also after a crash of the DSP: hexagonrpcd ends with it, and the proxy never
  # finds a sensor again that went away.
  ended)
    rm -f "$run/ready" "$run/light" "$mark"
    systemctl stop --no-block iio-sensor-proxy.service
    ;;
esac
