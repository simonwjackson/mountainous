# Dark mode on a schedule (github.com/simonwjackson/denial-plugins,
# plugins/dark_mode): denial-dark-mode, the user service that switches
# Denial's look at sunset and sunrise, from that repository's NixOS module.
# The tile and its Settings page join the shell in ../../../asama/_system/denial.nix
# (from-inputs.nix, darkMode). The schedule itself is the plugin's options
# in Denial's settings document, not here.
#
# The service asks GeoClue once a day, and when the time zone changes, for a
# city-level fix, under the desktop id denial-dark-mode, and stops GeoClue's
# client at once. isSystem: a background service has no window for
# Denial's agent to ask about, as automatic-timezoned has none
# (denial-privacy.nix). Only simon's session asks. The per-app location
# switch in Settings (nx809j-privacy, 95-nx809j-privacy.conf) still turns
# it off; without a fix the service uses the time zone's coordinates.
{
  config,
  inputs,
  ...
}:
{
  imports = [ inputs.simon-denial-plugins.nixosModules.dark-mode ];

  services.denial-dark-mode = {
    enable = true;
    user = "simon";
  };

  services.geoclue2.appConfig.denial-dark-mode = {
    isAllowed = true;
    isSystem = true;
    users = [ (toString config.users.users.simon.uid) ];
  };
}
