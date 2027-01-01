# The motion and light sensors (docs/tabs9u-perpetua.md, "Motion sensors").
# They belong to the audio DSP. hexagonrpcd hands it their configuration, libssc
# asks it for readings, and iio-sensor-proxy gives them to Denial.
#
# Nothing here starts, stops or restarts the DSP. It is shared with the sound, and
# a restart costs the sound or the whole tablet.
{ config, lib, pkgs, inputs, ... }:
let
  guarded = config.system.build.tabs9uGuarded;
  port = "${inputs.gts9u}/packaging";
  inherit (import ../../../../_dsp-sensors/packages.nix { inherit pkgs port; }) hexagonrpc libssc iio-sensor-proxy;
  files = "/run/tabs9u-sensor-files"; # not tabs9u-sensors: that is the mark of guarded
  ready = "/run/tabs9u-sensors-ready";
  # $1 = first: hand the DSP its configuration too. It keeps that until the tablet restarts.
  start = pkgs.writeShellScript "tabs9u-sensors-start" ''
    if [ "''${1:-}" = first ]; then systemctl start tabs9u-hexagonrpcd.service || exit 1; fi
    # The DSP offers the sensors some time after it has its configuration. Only a
    # reading proves them: the proxy ends for good when it finds none.
    for try in $(seq 20); do
      sample=$(timeout 6 ssccli --sensor accelerometer --timeout 2 2>&1 | grep -m1 'sensor measurement:')
      if [ -n "$sample" ]; then
        echo "try $try: $sample"
        touch ${ready}
        systemctl start iio-sensor-proxy.service || exit 1
        # A DSP that crashes on this does so in the first seconds.
        sleep 10
        for dsp in /sys/class/remoteproc/remoteproc*; do
          [ "$(cat "$dsp/name")" != adsp ] || exec grep -x running "$dsp/state"
        done
      fi
      sleep 2
    done
    echo "no reading from the accelerometer" >&2
    exit 1
  '';
in
{
  config = lib.mkIf (config.mountainous.tabs9u.kernel == "perpetua") {
    environment.systemPackages = [ libssc ]; # ssccli
    hardware.sensor.iio = { enable = true; package = iio-sensor-proxy; };

    users.users.fastrpc = { isSystemUser = true; group = "fastrpc"; };
    users.groups.fastrpc = { };
    # udev makes /dev/fastrpc-adsp when the DSP runs. The sensors start at once, as
    # in the port: the DSP waits for its configuration, nobody knows how long.
    # The board rules of the port: the accelerometer, which upstream does not
    # offer, and how it is mounted. "normal" is the tablet in landscape.
    services.udev.extraRules = ''
      SUBSYSTEM=="misc", KERNEL=="fastrpc-*", OWNER="fastrpc", GROUP="fastrpc", MODE="0600"
      ACTION!="remove", SUBSYSTEM=="misc", KERNEL=="fastrpc-adsp", TAG+="systemd", ENV{SYSTEMD_WANTS}+="tabs9u-sensors.service", ENV{IIO_SENSOR_PROXY_TYPE}+="ssc-accel", ENV{ACCEL_MOUNT_MATRIX}="0,1,0;-1,0,0;0,0,1"
    '';

    # Samsung's configuration and this tablet's calibration, from its own
    # partitions, read only. The DSP changes the copy; the next boot has a new one.
    systemd.services.tabs9u-sensor-files = {
      description = "Copy the sensor configuration from the Android partitions";
      wantedBy = [ "multi-user.target" ];
      path = [ pkgs.util-linux pkgs.kmod ];
      restartIfChanged = false;
      serviceConfig = {
        Type = "oneshot";
        RemainAfterExit = true;
        TimeoutStartSec = 60;
        UMask = "0077";
        PrivateMounts = true;
        RuntimeDirectory = "tabs9u-sensor-files";
        RuntimeDirectoryMode = "0700";
        ExecStart = "${pkgs.python3}/bin/python3 -B ${../../../../_dsp-sensors/sensor-files.py} ${port}/ubuntu-gts9u-device/usr/libexec/ubuntu-gts9u-fingerprint-provision ${files}";
      };
    };
    systemd.services.tabs9u-hexagonrpcd = {
      description = "Give the audio DSP the sensor configuration";
      requires = [ "tabs9u-sensor-files.service" ];
      after = [ "tabs9u-sensor-files.service" ];
      restartIfChanged = false;
      serviceConfig = {
        Type = "exec";
        ExecStart = "${hexagonrpc}/bin/hexagonrpcd -f /dev/fastrpc-adsp -d adsp -s -R ${files}";
        # Once per boot. An attach that fails can take the DSP down. And each run keeps one of
        # the five FastRPC sessions for ever, also after its end ("No session available" at the
        # fifth sleep, 2026-12-24), so a sleep must not start it again.
        Restart = "no";
        User = "fastrpc";
        Group = "fastrpc";
        TimeoutStopSec = 5;
        DevicePolicy = "closed";
        DeviceAllow = "/dev/fastrpc-adsp rw";
        ProtectSystem = "strict";
        ReadWritePaths = files;
        ProtectHome = true;
        PrivateTmp = true;
        PrivateNetwork = true;
        NoNewPrivileges = true;
      };
    };
    systemd.services.tabs9u-sensors = {
      description = "Start the motion and light sensors";
      path = [ libssc ];
      restartIfChanged = false;
      serviceConfig = { Type = "oneshot"; RemainAfterExit = true; TimeoutStartSec = 240; KillMode = "mixed"; TimeoutStopSec = 15; };
      script = "exec ${guarded} sensors ${start} first";
    };
    # After a sleep only the proxy starts again (../sleep). The DSP still has the configuration:
    # accelerometer, gyroscope, compass and light gave readings without hexagonrpcd. When this
    # fails once, the sensors stay away until the next restart.
    systemd.services.tabs9u-sensors-wake = {
      description = "Start the motion and light sensors after a sleep";
      path = [ libssc ];
      restartIfChanged = false;
      # Not KillMode = "mixed": the next sleep may stop it at once, and that is no hang.
      serviceConfig = { Type = "oneshot"; TimeoutStartSec = 240; TimeoutStopSec = 10; };
      script = ''
        # guarded runs a step once per boot, and this is one per sleep.
        rm -f /run/tabs9u-sensors-wake
        code=0
        ${guarded} sensors-wake ${start} || code=$?
        # 143: the next sleep stopped it.
        [ "$code" = 0 ] || [ "$code" = 143 ] || touch /run/tabs9u-sensors-lost
        exit "$code"
      '';
    };
    systemd.services.iio-sensor-proxy = {
      # udev asks for it as soon as the DSP runs, which is too early.
      unitConfig.ConditionPathExists = ready;
      # It can hang in a call to the DSP and has no state to save.
      serviceConfig = { KillSignal = "SIGKILL"; TimeoutStopSec = 5; };
    };
    # The sensors start while tabs9u-adsp still watches the DSP. When the tablet
    # hangs then, both have their mark on the disk, and the sensors did it.
    # (mkForce, because ./module.nix replaces the script of ../board.nix.)
    systemd.services.tabs9u-adsp.script = lib.mkForce (lib.mkBefore ''
      if [ /var/lib/tabs9u/sensors-started -nt /var/lib/tabs9u/adsp-started ]; then
        rm -f /var/lib/tabs9u/adsp-started
      fi
    '');
  };
}
