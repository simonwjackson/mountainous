# The choice between the two kernels, and what the system needs with Perpetua.
{ config, lib, pkgs, inputs, ... }:
let
  guarded = config.system.build.tabs9uGuarded;
  # Drivers that can hang or reset the tablet load once per boot, late, and not
  # again after a start that did not come back (guarded).
  lateTimer = name: seconds: {
    ${name} = {
      wantedBy = [ "timers.target" ];
      timerConfig.OnBootSec = "${toString seconds}s";
    };
  };
  lateModules = name: modules: {
    description = "Load ${modules}";
    after = [ "tabs9u-panel.service" ];
    path = [ pkgs.kmod ];
    serviceConfig = { Type = "oneshot"; RemainAfterExit = true; TimeoutStartSec = 60; KillMode = "mixed"; TimeoutStopSec = 15; };
    restartIfChanged = false;
    script = ''
      exec ${guarded} ${name} ${pkgs.bash}/bin/bash -c "modprobe -a ${modules} && sleep 10"
    '';
  };
  cycle = "${inputs.gts9u}/packaging/ubuntu-gts9u-device/usr/libexec/ubuntu-gts9u-panel-coldboot-recover";
in
{
  imports = [ ./sensors.nix ./fingerprint.nix ./video.nix ];

  options.mountainous.tabs9u.releaseBootVotes = lib.mkOption {
    type = lib.types.listOf (lib.types.enum [ "icc_bwmon" "videocc_sm8550" ]);
    default = [ ];
    description = ''
      Drivers that this system may load although the kernel then drops the bus
      votes of the boot. With icc_bwmon the memory buses can slow down, and the
      audio DSP needs its own bus path, which only the Perpetua tree has
      (docs/tabs9u-perpetua.md, "The audio DSP and the bus votes").
    '';
  };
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
    # /dev/watchdog is the hypervisor's (patches/0012). systemd would start it at each
    # restart (RebootWatchdogSec), and it has not reset this tablet yet, so nobody
    # knows where that ends. Nothing starts it until the test in
    # docs/tabs9u-perpetua.md, "The watchdog", has passed.
    systemd.settings.Manager.RebootWatchdogSec = "off";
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
    #
    # The cameras and QTEE never ran with this kernel, so they wait too, until the
    # ways in are up. The camera's power domains are in camcc: a user of them that
    # loads long before camcc gives up and does not try again, so all three wait.
    boot.blacklistedKernelModules = [
      "qcom_q6v5_pas" "ath12k_wifi7"
      "camcc_sm8550" "i2c_qcom_cci" "qcom_camss" "qcomtee"
    ];
    systemd.timers = lateTimer "tabs9u-cameras" 40 // lateTimer "tabs9u-qcomtee" 60;
    # The drivers of the sensors and the focus motor load by themselves then.
    systemd.services.tabs9u-cameras = lateModules "cameras" "camcc_sm8550 i2c_qcom_cci qcom_camss";
    systemd.services.tabs9u-qcomtee = lateModules "qcomtee" "qcomtee";
    systemd.services.tabs9u-wifi = {
      description = "Start Wi-Fi after the panel";
      wantedBy = [ "multi-user.target" ];
      after = [ "tabs9u-panel.service" ];
      path = [ pkgs.kmod ];
      # No target waits for it.
      serviceConfig = { Type = "exec"; RemainAfterExit = true; KillMode = "mixed"; TimeoutStopSec = 15; };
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
