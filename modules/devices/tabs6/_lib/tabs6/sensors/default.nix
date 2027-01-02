# Rotation and light for Denial. The accelerometer (LSM6DSO) and the light sensor
# (VEML3328) belong to the sensor DSP (SLPI), so the kernel has no driver for them,
# only the ways to the DSP: fastrpc and qrtr. hexagonrpcd hands the DSP Samsung's
# configuration, libssc asks it for readings, and iio-sensor-proxy gives them to
# Denial. Off by default; docs/operations/rokko-sensors.md has the first try.
#
# The kernel starts the DSP at each boot, with this or without it. Nothing here
# starts, stops or restarts it.
{ config, lib, pkgs, inputs, ... }:
let
  inherit (config.mountainous.tabs6.sensors) programs;
  inherit (programs) hexagonrpc libssc iio-sensor-proxy script tools;
  run = "/run/tabs6-sensors";
  device = "/dev/fastrpc-sdsp";
  control = script "tabs6-sensors-control" tools ''
    set -eu -o pipefail
    light=${if config.mountainous.tabs6.sensors.light.enable then "1" else "0"}
    run=${run} state=/var/lib/tabs6-sensors device=${device} group=fastrpc
    copy_files() { ${programs.copyFiles} "$run" "$group"; }
    ${builtins.readFile ./control.sh}
  '';
in
{
  options.mountainous.tabs6.sensors.enable = lib.mkEnableOption "screen rotation from the sensor DSP of the Tab S6";
  # Not proven: no light sensor showed up, also not with L8C on (2027-01-01).
  options.mountainous.tabs6.sensors.light.enable = lib.mkEnableOption "the light sensor too, with its supplies";
  options.mountainous.tabs6.sensors.programs = lib.mkOption {
    type = lib.types.raw;
    internal = true;
    default = import ./programs.nix { inherit pkgs inputs; };
  };

  config = lib.mkMerge [
    { system.build.tabs6SensorsTry = import ./try.nix {
      inherit programs;
      rail = import ./rail { inherit (config.boot.kernelPackages) kernel; };
      kernel = builtins.unsafeDiscardStringContext "${config.boot.kernelPackages.kernel}";
    }; }
    (lib.mkIf config.mountainous.tabs6.sensors.enable {
      environment.systemPackages = [ libssc ]; # ssccli
      hardware.deviceTree.overlays = lib.optional config.mountainous.tabs6.sensors.light.enable {
        name = "light-supply";
        dtsFile = ./light-supply.dts;
      };
      hardware.sensor.iio = { enable = true; package = iio-sensor-proxy; };
      users.users.fastrpc = { isSystemUser = true; group = "fastrpc"; };
      users.groups.fastrpc = { };

      # In place of upstream's "ssc-light ssc-compass": the accelerometer, and the
      # light once it has read (control.sh). The compass has no user.
      # The mount matrix: with the board's revision (files.py) the DSP gives the axes of
      # Samsung's Android, which are for the panel's portrait: X up when the tablet
      # stands in landscape, Y up with the left edge up. From SputnikRocket's AOSP for
      # the SM-T860; the Tab S8+ has the same. Check it on the tablet.
      services.udev.extraRules = ''
        ACTION!="remove", SUBSYSTEM=="misc", KERNEL=="fastrpc-sdsp", ENV{IIO_SENSOR_PROXY_TYPE}="ssc-accel", ENV{ACCEL_MOUNT_MATRIX}="0,1,0;-1,0,0;0,0,1"
        ACTION!="remove", SUBSYSTEM=="misc", KERNEL=="fastrpc-sdsp", TEST=="${run}/light", ENV{IIO_SENSOR_PROXY_TYPE}="ssc-accel ssc-light"
        ACTION!="remove", SUBSYSTEM=="misc", KERNEL=="fastrpc-adsp", ENV{IIO_SENSOR_PROXY_TYPE}=""
      '';

      # At each start of the tablet, after this system has accepted itself: the sensors
      # must not decide about the way back to LAST KNOWN GOOD. No target waits for them.
      systemd.services.tabs6-boot-good.onSuccess = [ "tabs6-sensors.service" ];
      systemd.services.tabs6-sensors = {
        description = "Give the sensor DSP its configuration, then start the sensors";
        restartIfChanged = false;
        # hexagonrpcd ends when the DSP crashes. Then, as in the port, it starts
        # again with the DSP, but three starts in a day are the end until a reboot.
        # The mark is from boot-assessment.sh: tabs6-boot-good also succeeds when it
        # has rejected the system and the tablet is about to restart.
        unitConfig = { ConditionPathExists = "/run/tabs6-accepted"; StartLimitIntervalSec = "1d"; StartLimitBurst = 3; };
        serviceConfig = {
          Type = "exec";
          ExecCondition = "+${control} allowed";
          ExecStartPre = "+${control} prepare";
          ExecStart = "${hexagonrpc}/bin/hexagonrpcd -f ${device} -d sdsp -s -R ${run}/files";
          ExecStartPost = "+${control} ready";
          ExecStopPost = "+${control} ended";
          Restart = "always";
          RestartSec = 15;
          TimeoutStartSec = 240;
          TimeoutStopSec = 5;
          User = "fastrpc";
          Group = "fastrpc";
          CapabilityBoundingSet = "";
          NoNewPrivileges = true;
          ProtectSystem = "strict";
          ProtectHome = true;
          PrivateTmp = true;
          PrivateNetwork = true;
        };
      };
      systemd.services.iio-sensor-proxy = {
        # udev asks for it as soon as the DSP runs, which is too early.
        unitConfig.ConditionPathExists = "${run}/ready";
        # It can hang in a call to the DSP and has no state to save.
        serviceConfig = { KillSignal = "SIGKILL"; SuccessExitStatus = "SIGKILL"; TimeoutStopSec = 5; };
      };
    })
  ];
}
