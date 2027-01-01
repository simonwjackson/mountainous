# Who charges: tabs6-charged (stopgap.nix), proven on the tablet, or the kernel
# driver sm5705_charger. Both set the same registers, so never both: one of them
# is in the system, under the same unit name, and the option changes it without a
# kernel build. A restart of the tablet completes the change.
{ config, lib, pkgs, ... }@args:
let
  driver = {
    systemd.services.tabs6-charge = {
      description = lib.mkForce "Tab S6 charging by battery temperature (kernel driver)";
      # The driver takes the SM5705's address from i2c-dev, which the boost-off
      # at boot needs first (Korri, usb-role/module.nix).
      after = [ "tabs6-usb-role-boot-vbus.service" ];
      environment = lib.mkForce { };
      serviceConfig = {
        Type = "oneshot";
        RemainAfterExit = true;
        Restart = lib.mkForce "on-failure";
        ExecStart = lib.mkForce (pkgs.writeShellScript "tabs6-charge" ''
          ${pkgs.kmod}/bin/modprobe sm5705_charger || exit 1
          for _ in $(seq 100); do
            [ -e /sys/class/power_supply/sm5705-charger/online ] && exit 0
            ${pkgs.coreutils}/bin/sleep 0.2
          done
          echo "sm5705_charger did not start" >&2
          exit 1
        '');
      };
    };
  };
in
{
  options.tabs6.kernelCharger = lib.mkEnableOption "charging by the kernel driver sm5705_charger instead of tabs6-charged";

  config = lib.mkMerge [
    # udev would load it for the charger's device tree node.
    { boot.blacklistedKernelModules = [ "sm5705_charger" ]; }
    (lib.mkIf (!config.tabs6.kernelCharger) (lib.mkMerge [
      (import ./stopgap.nix args)
      # Not by name either, while the program runs.
      { boot.extraModprobeConfig = "install sm5705_charger ${pkgs.coreutils}/bin/false"; }
    ]))
    (lib.mkIf config.tabs6.kernelCharger driver)
  ];
}
