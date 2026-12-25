# Sleep (docs/tabs9u-perpetua.md, "Sleep"): `systemctl suspend`, Denial's power menu or a
# closed cover put the tablet into deep sleep. The power button or the opened cover wake it.
#
#   tabs9u-sleep.service      before.sh, then the sleep, then after.sh. When before.sh
#                             fails, systemd does not start the sleep
#   /var/lib/tabs9u/sleep-started   there while the tablet sleeps. When a start finds it,
#                             the last sleep did not come back, and sleep stays off
{ config, lib, pkgs, ... }:
let
  cfg = config.mountainous.tabs9u.sleep;
  onPerpetua = config.mountainous.tabs9u.kernel == "perpetua";
  ram = "/run/tabs9u-sleep";
  mark = "/var/lib/tabs9u/sleep-started";
  guard = import ./kernel-module.nix {
    inherit lib;
    inherit (config.boot.kernelPackages) kernel;
    name = "sleep_guard";
    version = "1";
    folder = "guard";
    prepare = lib.removeSuffix "\n" ''
      cp ${./sleep/sleep_guard.c} guard/sleep_guard.c
      echo 'obj-m := sleep_guard.o' > guard/Kbuild
    '';
  };
in
{
  options.mountainous.tabs9u.sleep.enable = lib.mkOption {
    type = lib.types.bool;
    # The Wi-Fi driver, the panel and the sensors were tried with Perpetua only.
    default = onPerpetua;
    description = "Let the tablet sleep: on request and with a closed cover, never by itself.";
  };
  options.mountainous.tabs9u.sleep.guard = lib.mkOption {
    type = lib.types.str;
    internal = true;
    default = "${guard}/lib/modules/${config.boot.kernelPackages.kernel.modDirVersion}/extra/sleep_guard.ko";
    description = "sleep_guard for the running kernel. The virtual machine test has another one.";
  };

  config = lib.mkMerge [
    {
      # Korri's product switches a device off when its cover closes and it has no sleep. A
      # tablet that lies closed on the table must not do that.
      services.logind.settings.Login = {
        HandleLidSwitch = lib.mkForce (if cfg.enable then "suspend" else "ignore");
        HandleLidSwitchExternalPower = lib.mkForce (if cfg.enable then "suspend" else "ignore");
        HandleLidSwitchDocked = lib.mkForce "ignore";
      };
    }
    (lib.mkIf cfg.enable {
      assertions = [ {
        assertion = onPerpetua;
        message = "mountainous.tabs9u.sleep needs linux-perpetua.";
      } ];
      # Nothing sleeps by itself: logind has no idle action, Denial's own is off
      # (../../../tabs6/_lib/tabs6/settings-defaults.json), and Korri hears nothing of a sleep state
      # (services.korriProduct.sleep.states), because korrid would then use it after a while.
      services.logind.settings.Login = {
        IdleAction = "ignore";
        # After a wake-up the cover may close again soon. 30 s is for docks.
        HoldoffTimeoutSec = "5s";
      };
      systemd.sleep.settings.Sleep = {
        AllowSuspend = lib.mkForce "yes";
        SuspendState = "mem"; # no light sleep when the deep one fails
        MemorySleepMode = "deep";
      };

      systemd.services.tabs9u-sleep = {
        description = "Prepare the tablet for sleep, and bring it back";
        before = [ "sleep.target" "systemd-suspend.service" ];
        unitConfig = { DefaultDependencies = false; StopWhenUnneeded = true; };
        path = [ pkgs.bash pkgs.kmod pkgs.util-linux ]; # before.sh calls sh
        environment = {
          BUSYBOX = "${pkgs.pkgsStatic.busybox}/bin/busybox";
          AFTER = ./sleep/after.sh;
          GUARD = cfg.guard;
        };
        restartIfChanged = false;
        serviceConfig = {
          Type = "oneshot";
          RemainAfterExit = true;
          ExecStart = "${pkgs.bash}/bin/bash ${./sleep/before.sh}";
          # From memory, and also when ExecStart failed or took too long.
          ExecStopPost = "-${ram}/bin/busybox sh ${ram}/after.sh";
          TimeoutStartSec = 75;
          TimeoutStopSec = 150;
        };
      };
      systemd.services.systemd-suspend = {
        requires = [ "tabs9u-sleep.service" ];
        after = [ "tabs9u-sleep.service" ];
      };

      systemd.services.tabs9u-sleep-off = {
        description = "Leave sleep off, because the last one did not come back";
        wantedBy = [ "multi-user.target" ];
        before = [ "systemd-logind.service" ];
        after = [ "systemd-remount-fs.service" ];
        unitConfig.ConditionPathExists = mark;
        path = [ pkgs.kmod ];
        restartIfChanged = false;
        serviceConfig = { Type = "oneshot"; RemainAfterExit = true; TimeoutStartSec = 30; };
        script = ''
          battery=$(cat ${mark})
          if [ "''${battery:-100}" -lt 10 ]; then
            echo "The last sleep began at $battery % and did not end: an empty battery. Sleep stays on."
            rm ${mark}
            exit 0
          fi
          # logind reads this at each request, so Denial's menu has no sleep then.
          mkdir -p /run/systemd/sleep.conf.d
          printf '[Sleep]\nAllowSuspend=no\n' > /run/systemd/sleep.conf.d/tabs9u.conf
          echo "<3>The last sleep did not come back, so sleep is off. To try again: rm ${mark} /run/systemd/sleep.conf.d/tabs9u.conf" >&2
          # The end of the kernel log of that sleep, when the guard restarted the tablet.
          insmod ${cfg.guard} || exit 0
          if [ -e /sys/kernel/debug/sleep_guard/last ]; then
            install -m 0600 /sys/kernel/debug/sleep_guard/last /var/log/tabs9u-sleep-hang.log
            echo "its kernel log: /var/log/tabs9u-sleep-hang.log"
          fi
          rmmod sleep_guard
        '';
      };
    })
  ];
}
