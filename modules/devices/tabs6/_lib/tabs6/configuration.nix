# NixOS for the Galaxy Tab S6 beside Korri's board module (modules/devices/tabs6/tabs6.nix):
# the Denial session and the host's Nix policy.
{ lib, ... }:
{
  imports = [
    ./denial.nix
    ../../../denial/_session/denial/fonts.nix
    # UPower, which Settings > Battery reads, as on asama.
    ../../../denial/_session/denial/battery.nix
    # Denial's settings as declared defaults, as on asama.
    ../../../denial/_session/denial-settings.nix
  ];

  # The screen goes dark after 5 minutes (asama: 30 s), and Denial never
  # suspends: no sleep state is proven on this board with Denial
  # (Korri's product declares none either). The Tab S9 Ultra has one on request:
  # ../../../tabs9u/_lib/tabs9u/sleep.nix.
  mountainous.nx809j.denial.settingsDefaults = ./settings-defaults.json;
  systemd.sleep.settings.Sleep = {
    AllowSuspend = "no";
    AllowHibernation = "no";
    AllowHybridSleep = "no";
    AllowSuspendThenHibernate = "no";
  };

  nix.settings = import ../../../denial/_session/nix-settings.nix;
}
