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
  # (Korri's product declares none either).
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
