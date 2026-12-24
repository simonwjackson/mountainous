# The choice between the two kernels, and what the system needs with Perpetua.
{ config, lib, pkgs, inputs, ... }:
let
  guarded = config.system.build.tabs9uGuarded;
  cycle = "${inputs.gts9u}/packaging/ubuntu-gts9u-device/usr/libexec/ubuntu-gts9u-panel-coldboot-recover";
in
{
  imports = [ ./sensors.nix ./fingerprint.nix ];

  options.mountainous.tabs9u.kernel = lib.mkOption {
    type = lib.types.enum [ "port" "perpetua" ];
    default = "port";
    description = ''
      The kernel of the Galaxy Tab S9 Ultra. "port" is Linux 7.2.9 with the
      patches of the gts9u Ubuntu port. "perpetua" is linux-perpetua, the kernel
      that asama runs, with this tablet added (docs/tabs9u-perpetua.md).
    '';
  };

  config = lib.mkIf (config.mountainous.tabs9u.kernel == "perpetua") {
    services.korriProduct.kernel.overrideReason =
      lib.mkForce "SM-X910 runs linux-perpetua with the drivers of the gts9uwifi port.";

    # After a cold boot the port's kernel finds the panel's controller dead (ID
    # 00 00 00) until one suspend cycle restarts the display hardware. Perpetua
    # switches that hardware off and on itself on SM8550 (mdss_probe), so the
    # panel can be alive already. Then skip the cycle: it also suspends the UFS,
    # the one step of this boot that can lose the root filesystem.
    systemd.services.tabs9u-panel.script = lib.mkBefore ''
      if dmesg | grep 'ana38407 panel id' | tail -n1 | grep -q '80 00 04'; then
        echo "the panel answers with its ID; no suspend cycle"
        # The DisplayPort driver waits for the end of a first suspend. This test
        # level gives it one: it only freezes the processes for a moment.
        delay=/sys/module/suspend/parameters/pm_test_delay
        old=$(cat $delay)
        echo 0 > $delay
        echo freezer > /sys/power/pm_test
        echo mem > /sys/power/state || echo "DisplayPort stays off until a suspend cycle"
        echo none > /sys/power/pm_test
        echo "$old" > $delay
        exit 0
      fi
    '';
    # For a panel that answers but stays dark. At a signal (Ctrl-C, a lost SSH
    # connection) the port's script would go on to a real suspend. A signal that
    # is ignored here stays ignored there.
    environment.systemPackages = [
      (pkgs.writeShellScriptBin "tabs9u-panel-cycle" ''
        trap "" HUP INT TERM
        exec ${pkgs.bash}/bin/bash ${cycle}
      '')
    ];

    # A speaker amplifier that sleeps loses its clock setting, and the driver does
    # not see that, so it stays silent. The port keeps the four awake too
    # (90-gts9u-cs35l45-no-hibernate.rules). The driver is a module here, so the
    # device has no driver yet at "add".
    services.udev.extraRules = ''
      ACTION=="add|bind", SUBSYSTEM=="i2c", DRIVERS=="cs35l45", ATTR{power/control}="on"
    '';

    # When the audio DSP starts during the cycle, the microphones stay silent,
    # and the Wi-Fi firmware can hang the resume. Both drivers are modules here,
    # so they can wait. A blacklisted module loads only by name. After a start
    # that hangs or resets the tablet, the next boot leaves that driver out.
    boot.blacklistedKernelModules = [ "qcom_q6v5_pas" "ath12k_wifi7" ];
    systemd.services.tabs9u-wifi = {
      description = "Start Wi-Fi after the panel";
      wantedBy = [ "multi-user.target" ];
      after = [ "tabs9u-panel.service" ];
      path = [ pkgs.kmod ];
      # No target waits for it.
      serviceConfig = { Type = "exec"; RemainAfterExit = true; TimeoutStopSec = 5; };
      restartIfChanged = false;
      # A firmware that crashes does so in the first seconds.
      script = ''
        exec ${guarded} wifi ${pkgs.bash}/bin/bash -c "modprobe ath12k_wifi7 && sleep 10"
      '';
    };
    # The driver starts the DSP itself when it loads.
    systemd.services.tabs9u-adsp = {
      path = [ pkgs.kmod ];
      script = lib.mkForce ''
        exec ${guarded} adsp ${pkgs.bash}/bin/bash -c \
          "modprobe qcom_q6v5_pas && sleep 10 && grep -x running /sys/class/remoteproc/remoteproc*/state"
      '';
    };
  };
}
