# The sensors by hand, without an installed module (docs/operations/rokko-sensors.md).
# Nothing of it starts by itself, and a restart of the tablet ends it.
{ programs }:
programs.script "tabs6-sensors-try" programs.tools ''
  set -eu -o pipefail
  run=/run/tabs6-sensors-try unit=tabs6-sensors-try
  case "''${1:-}" in
    files)
      mkdir -p $run
      ${programs.copyFiles} $run
      ;;
    attach)
      test -d $run/files
      # Root without any capability: the device node is root's.
      systemd-run --unit=$unit --collect -p CapabilityBoundingSet= -p NoNewPrivileges=yes \
        -p ProtectSystem=strict -p ProtectHome=yes -p PrivateNetwork=yes -p PrivateTmp=yes -p TimeoutStopSec=5 \
        ${programs.hexagonrpc}/bin/hexagonrpcd -f /dev/fastrpc-sdsp -d sdsp -s -R $run/files
      ;;
    accel) timeout 15 ssccli --sensor accelerometer --timeout 3 ;;
    light)
      for type in auto_brightness ambient_light; do
        echo "$type:"
        SSC_LIGHT_TYPE=$type timeout 15 ssccli --sensor light --timeout 4 || echo "no answer"
      done
      ;;
    state)
      grep -H . /sys/class/remoteproc/remoteproc*/name /sys/class/remoteproc/remoteproc*/state
      echo "hexagonrpcd: $(systemctl show -P ActiveState $unit)"
      journalctl -b -k -o short | grep -iE 'remoteproc|slpi|fastrpc|arm-smmu.*fault' | tail -n 15 || true
      journalctl -b -u $unit -o cat | tail -n 15
      ;;
    # Battery current in mA, screen as it is: 20 looks in 60 s. Negative: discharge.
    power)
      for _ in $(seq 20); do cat /sys/class/power_supply/sm5705-fuelgauge/current_now; sleep 3; done |
        sort -n | sed -n '10p' | { read -r ua; echo "median $((ua / 1000)) mA"; }
      ;;
    *) echo "use: files, attach, accel, light, state, power" >&2; exit 2 ;;
  esac
''
