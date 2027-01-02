# NixOS for the Galaxy Tab S6 beside Korri's board module (modules/devices/tabs6/tabs6.nix):
# the Denial session and the host's Nix policy.
{ config, lib, ... }:
let
  # Another host with this file (daisen) has no sensor options.
  sensors = config.mountainous.tabs6.sensors or { enable = false; };
in
{
  imports = [
    ./denial.nix
    # Denial, its apps, fonts, battery and settings, as on every Denial device.
    ../../../denial/_session/denial/device.nix
  ];

  # The screen goes dark after 5 minutes (asama: 30 s), and Denial never
  # suspends: no sleep state is proven on this board with Denial
  # (Korri's product declares none either). The Tab S9 Ultra has one on request:
  # ../../../tabs9u/_lib/tabs9u/sleep.nix.
  # With the light sensor the brightness follows the light: Denial shows no switch for
  # it without steinerd. A default only; the user's own settings.json wins.
  mountainous.nx809j.denial.settingsDefaults =
    if sensors.enable && sensors.light.enable then
      builtins.toFile "settings-defaults.json" (
        builtins.toJSON (
          lib.recursiveUpdate (lib.importJSON ./settings-defaults.json) { display.automaticBrightness = true; }
        )
      )
    else
      ./settings-defaults.json;
  systemd.sleep.settings.Sleep = {
    AllowSuspend = "no";
    AllowHibernation = "no";
    AllowHybridSleep = "no";
    AllowSuspendThenHibernate = "no";
  };

  nix.settings = import ../../../denial/_session/nix-settings.nix;
}
