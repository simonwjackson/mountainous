# NixOS for the Galaxy Tab S6 beside Korri's board module (modules/tabs6.nix):
# the Denial session and the host's Nix policy.
{ ... }:
{
  imports = [ ./denial.nix ];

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
