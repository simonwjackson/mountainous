# The fingerprint reader EL721 under the screen (docs/tabs9u-perpetua.md,
# "Fingerprint reader"). Nothing here starts by itself.
#
#   tabs9u-fingerprint         loads the driver. fprintd then lists the reader. It
#                              touches neither the secure world nor any storage.
#   tabs9u-fingerprint-secure  starts the secure processor, which a scan needs. That
#                              cannot be proven to leave its counters and fuses
#                              alone, so it asks for a file that a person makes.
{ config, lib, pkgs, inputs, ... }:
let
  guarded = config.system.build.tabs9uGuarded;
  port = "${inputs.gts9u}/packaging";
  # The port has the touch controller at /sys/bus/i2c/devices/13-005d. The number of
  # the bus is another one with each kernel, so tabs9u-fingerprint looks for the
  # controller by its driver and makes this link. Everything else uses the link.
  touch = "/run/tabs9u-touch";
  inherit (import ../../../../_dsp-sensors/cross.nix { inherit pkgs; }) buildPkgs;
  inherit (import ./fingerprint-packages.nix {
    inherit pkgs port touch;
    kernelHeaders = "${inputs.gts9u}/kernel/include";
  }) libfprint secureOwner shims;
  # The port's programs with the paths of this system. Data, so any machine
  # can build it.
  programs = buildPkgs.runCommand "tabs9u-fingerprint-programs" { } ''
    mkdir -p $out
    cp ${port}/ubuntu-gts9u-device/usr/libexec/ubuntu-gts9u-fingerprint-provision $out/provision
    cp ${port}/ubuntu-gts9u-device/usr/libexec/ubuntu-gts9u-fingerprint-secure $out/secure
    substituteInPlace $out/provision \
      --replace-fail "Path('/usr/lib/firmware/gts9u/fingerprint')" "Path('/lib/firmware/gts9u/fingerprint')" \
      --replace-fail "Path('/usr/lib/ubuntu-gts9u/fingerprint')" "Path('${shims}/lib')" \
      --replace-fail "Path('/var/lib/ubuntu-gts9u/android-secnvm-root')" "Path('$out/runtime')"
    substituteInPlace $out/secure \
      --replace-fail /usr/libexec/ubuntu-gts9u-fingerprint-secure-owner ${secureOwner}/bin/tabs9u-fingerprint-owner
    cp ${port}/ubuntu-gts9u-device/usr/libexec/ubuntu-gts9u-fingerprint-cleanup $out/cleanup
    substituteInPlace $out/cleanup --replace-fail /sys/bus/i2c/devices/13-005d ${touch}
    # What the driver spss_utils says. Samsung's spdaemon reads it before the
    # driver runs.
    file='runtime/spdaemon-cwd/sys/devices/platform/soc/soc:qcom,spss_utils/firmware_name'
    install -D -m 0644 /dev/stdin "$out/$file" <<< spss1p.mdt
  '';
  python = "${pkgs.python3}/bin/python3 -B";
  reader = "/sys/bus/platform/devices/egis-el721";
  allowed = "/var/lib/tabs9u/fingerprint-secure-allowed";
in
{
  config = lib.mkIf (config.mountainous.tabs9u.kernel == "perpetua") {
    # Not services.fprintd.enable: that also puts the reader into every login.
    environment.systemPackages = [
      pkgs.fprintd
      (pkgs.writeShellScriptBin "tabs9u-fingerprint-target" ''exec ${python} ${./fingerprint-target.py} "$@"'')
    ];
    services.dbus.packages = [ pkgs.fprintd ];
    systemd.packages = [ pkgs.fprintd ];
    systemd.services.fprintd = {
      # The same version of libfprint, with the driver of this reader only.
      environment.LD_LIBRARY_PATH = "${libfprint}/lib";
      serviceConfig = {
        # The driver's files for this boot, and the reader's own identity.
        RuntimeDirectory = "gts9u-fingerprint";
        RuntimeDirectoryMode = "0755";
        StateDirectory = "gts9u-fingerprint";
        ExecStopPost = "${pkgs.bash}/bin/sh ${programs}/cleanup";
      };
    };

    # They load only by name.
    boot.blacklistedKernelModules = [
      "egis_el721" "snvm" "spcom" "spss_utils" "qcom_spss" "qcom_glink_spss"
      "qcom_sp_hlos_heap" "qcom_spss_irq"
    ];
    systemd.services.tabs9u-fingerprint = {
      description = "Load the driver of the fingerprint reader";
      path = [ pkgs.kmod ];
      restartIfChanged = false;
      serviceConfig = { Type = "oneshot"; RemainAfterExit = true; TimeoutStartSec = 60; KillMode = "mixed"; TimeoutStopSec = 15; };
      # fprintd looks for readers only when it starts.
      script = ''
        shopt -s nullglob
        found=(/sys/bus/i2c/drivers/goodix-berlin-i2c/*-005d/fod_enable)
        if [ ''${#found[@]} = 1 ]; then
          ln -sfn "''${found[0]%/fod_enable}" ${touch}
        else
          echo "<3>No touch controller that reports a finger at the reader, so a scan cannot work." >&2
        fi
        ${guarded} fingerprint ${pkgs.bash}/bin/bash -c "modprobe egis_el721 && cat ${reader}/vendor ${reader}/name"
        systemctl try-restart fprintd.service
      '';
    };

    systemd.services.tabs9u-fingerprint-secure = {
      description = "Start the secure processor for the fingerprint reader";
      requires = [ "tabs9u-fingerprint.service" ];
      after = [ "tabs9u-fingerprint.service" "tabs9u-qcomtee.service" ];
      unitConfig = {
        ConditionPathExists = [ allowed reader ];
        # The secure world keeps memory of these processes. Only a restart of the
        # tablet may end them.
        RefuseManualStop = true;
      };
      path = [ pkgs.util-linux pkgs.kmod ];
      restartIfChanged = false;
      serviceConfig = {
        Type = "simple";
        TimeoutStartSec = 300;
        ExecStartPre = "${python} ${./fingerprint-files.py} ${programs}/provision";
        ExecStart = "${python} ${programs}/secure --boot";
        # The leading "-": a failure here must not end the processes above.
        ExecStartPost = "-${pkgs.writeShellScript "tabs9u-fingerprint-open" ''
          timeout 100 ${python} ${programs}/secure --wait || exit 1
          # Until now fprintd could not open the secure world.
          systemctl set-property --runtime fprintd.service \
            "DeviceAllow=/dev/tee0 rw" "DeviceAllow=/dev/k250a rw"
        ''}";
        Restart = "no";
        UMask = "0077";
        RuntimeDirectory = "gts9u-fingerprint-secure";
        RuntimeDirectoryMode = "0700";
        RuntimeDirectoryPreserve = true;
        LogsDirectory = "gts9u-fingerprint-secure";
        LogsDirectoryMode = "0700";
        LimitCORE = 0;
        TimeoutStopSec = 10;
        OOMScoreAdjust = -900;
      };
    };
  };
}
