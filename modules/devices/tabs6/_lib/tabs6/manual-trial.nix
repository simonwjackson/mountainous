# Import only in the SM-T860 Perpetua trial, never in the shared session.
# The host forces the readiness list at priority 50. Keep each of its checks.
{ config, lib, pkgs, ... }:
let
  required = [
    "sshd.service"
    "NetworkManager.service"
    "korrid.service"
    "tabs6-ufs-write-through.service"
  ];
  release = config.boot.kernelPackages.kernel.modDirVersion;
in
{
  assertions = [
    {
      assertion = config.tabs6.dtb == "qcom/sm8150-samsung-gts6lwifi.dtb" && release != "7.3.4";
      message = "Import manual-trial.nix only with the Tab S6 candidate kernel.";
    }
  ];

  # The Qualcomm watchdog cannot represent systemd’s 10-minute reboot default.
  systemd.settings.Manager.RebootWatchdogSec = "30s";

  # A missing cache device must reach the assessment script, not prevent
  # systemd from starting it. Keep Korri's Type=exec and ESP writer on PATH.
  systemd.services.tabs6-boot-good = {
    description = lib.mkForce "Assess the SM-T860 trial or hold for manual recovery";
    requires = lib.mkForce [ ];
    after = lib.mkForce [ "local-fs.target" ];
    path = [ pkgs.util-linux pkgs.diffutils pkgs.gnused ];
    restartIfChanged = false;
    script = lib.mkForce (''
      deadline=$((SECONDS + ${toString config.tabs6.bootGood.timeout}))
      units=( ${lib.escapeShellArgs config.tabs6.bootGood.units} )
    '' + builtins.readFile ./assess-trial.sh);
  };

  tabs6.bootGood.units = lib.mkOverride 40 (required ++ [ "tabs6-accept-trial.service" ]);

  # No wantedBy, timer or activation hook. Start by hand only after verifying
  # both access paths, the session, peripherals and power against the baseline.
  systemd.services.tabs6-accept-trial = {
    description = "Confirm the Tab S6 kernel trial after hardware checks";
    restartIfChanged = false;
    path = [ config.systemd.package ];
    serviceConfig = {
      Type = "oneshot";
      RemainAfterExit = true;
    };
    script = ''
      set -eu
      test "$(uname -r)" = ${lib.escapeShellArg release}
      booted=$(readlink -e /run/booted-system)
      test -n "$booted"
      test "$(readlink -e /run/current-system)" = "$booted"
      for unit in tabs6-boot-good.service ${lib.escapeShellArgs required}; do
        systemctl is-active --quiet "$unit"
      done
      test "$(cat /sys/class/scsi_disk/0:0:0:0/cache_type)" = 'write through'
      # Do not depend on WATCHDOG_SYSFS. PID 1 must already hold the Qualcomm
      # watchdog: watchdog_open starts it. Never open the device here.
      test "$(systemctl show --value -p RuntimeWatchdogUSec)" = 30s
      test "$(readlink -e /sys/class/watchdog/watchdog0/device/driver)" = /sys/bus/platform/drivers/qcom_wdt
      held=no
      for fd in /proc/1/fd/*; do
        if [ "$(readlink "$fd")" = /dev/watchdog0 ]; then
          held=yes
          break
        fi
      done
      test "$held" = yes
      gauge=/sys/class/power_supply/sm5705-fuelgauge
      capacity=$(cat "$gauge/capacity")
      test "$capacity" -ge 0 && test "$capacity" -le 100 || exit 1
      case $(cat "$gauge/status") in
        Charging|Discharging|Full|'Not charging') ;;
        *) exit 1 ;;
      esac
    '';
  };
}
