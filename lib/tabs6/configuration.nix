# NixOS for the Galaxy Tab S6 beside Korri's board module (modules/tabs6.nix):
# the Denial session and the host's Nix policy.
{ lib, ... }:
{
  imports = [
    ./denial.nix
    ../nx809j/system/denial/fonts.nix
    # UPower, which Settings > Battery reads, as on asama.
    ../nx809j/system/denial/battery.nix
    # Denial's settings as declared defaults, as on asama.
    ../nx809j/system/denial-settings.nix
  ];

  # The screen goes dark after 5 minutes (asama: 30 s), and Denial never
  # suspends: no sleep state is proven on this board with Denial
  # (Korri's product declares none either). The Tab S9 Ultra has one on request:
  # ../tabs9u/sleep.nix.
  mountainous.nx809j.denial.settingsDefaults = ./settings-defaults.json;
  systemd.sleep.settings.Sleep = {
    AllowSuspend = "no";
    AllowHibernation = "no";
    AllowHybridSleep = "no";
    AllowSuspendThenHibernate = "no";
  };

  i18n.defaultLocale = "en_US.UTF-8";

  nix.settings = {
    experimental-features = [
      "nix-command"
      "flakes"
    ];
    trusted-users = [ "root" ];
    # The tablet never builds (Simon): it only receives closures.
    max-jobs = 0;
  };
}
