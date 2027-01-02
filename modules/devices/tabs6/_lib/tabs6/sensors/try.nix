# The sensors by hand, without an installed module (docs/operations/rokko-sensors.md).
# Nothing of it starts by itself, and a restart of the tablet ends it.
# rail: the module that turns the supplies of the light sensor on (./rail).
# kernel: the kernel that the module is for, by name only.
{ programs, rail, kernel }:
programs.script "tabs6-sensors-try" programs.tools ''
  set -eu -o pipefail
  run=/run/tabs6-sensors-try unit=tabs6-sensors-try
  case "''${1:-}" in
    # The supplies of the light sensor, until the next restart. Before attach.
    rail)
      running=$(readlink -f /run/booted-system/kernel)
      if [ "''${running%/*}" != ${kernel} ]; then
        echo "not loaded: it is for ${kernel}, the tablet runs $running" >&2
        exit 1
      fi
      grep -q '^tabs6_sensor_rail ' /proc/modules || insmod ${rail}/tabs6_sensor_rail.ko
      dmesg | grep tabs6_sensor_rail:
      if dmesg | grep -q "tabs6_sensor_rail.*failed"; then exit 1; fi
      ;;
    # files [revision=N|revision=none] [oemconfig] [writable]
    # Without revision: the one that Android's registry shows. writable: the DSP may
    # change the copy.
    files)
      shift
      write=
      for word; do
        case "$word" in
          revision=*) export TABS6_REVISION="''${word#*=}" ;;
          oemconfig) export TABS6_OEMCONFIG=1 ;;
          writable) write=1 ;;
          *) echo "files does not know $word" >&2; exit 2 ;;
        esac
      done
      mkdir -p $run
      ${programs.copyFiles} $run
      rm -rf $run/before $run/writable
      if [ -n "$write" ]; then
        cp -a $run/files $run/before
        touch $run/writable
        echo "the DSP may change the copy"
      fi
      ${programs.registryTool} show $run/files
      ;;
    # What the DSP's program knows about the light. Reads files only.
    firmware) ${programs.registryTool} firmware /lib/firmware/qcom/sm8150/gts6l/slpi.* ;;
    # What the DSP changed in a writable copy.
    changes) ${programs.registryTool} changes $run/before $run/files ;;
    types) timeout 200 ${programs.sscTypes} ;;
    watch) timeout 20 ${programs.sscTypes} --watch "$2" ;;
    attach)
      test -d $run/files
      write=
      if [ -e $run/writable ]; then write="-p ReadWritePaths=$run/files/sensors"; fi
      # Root without any capability: the device node is root's.
      systemd-run --unit=$unit --collect -p CapabilityBoundingSet= -p NoNewPrivileges=yes \
        -p ProtectSystem=strict -p ProtectHome=yes -p PrivateNetwork=yes -p PrivateTmp=yes -p TimeoutStopSec=5 $write \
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
      journalctl -b -u $unit -o cat | sed "s#.*/registry/registry/.*: Read-only#a registry file: Read-only#" | sort | uniq -c | sort -rn | head -n 40
      ;;
    # Battery current in mA, screen as it is: 20 looks in 60 s. Negative: discharge.
    power)
      for _ in $(seq 20); do cat /sys/class/power_supply/sm5705-fuelgauge/current_now; sleep 3; done |
        sort -n | sed -n '10p' | { read -r ua; echo "median $((ua / 1000)) mA"; }
      ;;
    *) echo "use: rail, firmware, files [revision=N|none] [oemconfig] [writable], attach, types, watch TYPE, changes, accel, light, state, power" >&2; exit 2 ;;
  esac
''
