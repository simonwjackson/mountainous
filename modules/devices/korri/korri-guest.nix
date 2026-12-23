# Korri is one window. Neither the boot chain nor the builder list belongs
# to the guest. Keep the two locales carried by the physical hosts.
{
  nixos.modules.korri-guest = { lib, ... }: {
    # Keep the product-side Nix list entries in addition to the base layer.
    nix.settings.experimental-features = [ "nix-command" "flakes" ];
    nix.settings.trusted-users = [ "root" ];
    services.korri.bootSplash.enable = lib.mkForce false;
    specialisation = lib.mkForce { };
    i18n.supportedLocales = lib.mkForce [
      "C.UTF-8/UTF-8"
      "en_US.UTF-8/UTF-8"
    ];

    # Korri's device-cache forces empty builders at 50. Drop the overrides
    # when it defers to the host in nested mode. Unlike no-builds, these
    # machines send builds to the fleet even with zero local jobs.
    mountainous.federation.client = lib.mkForce true;
    nix.distributedBuilds = lib.mkOverride 40 true;
    nix.settings.builders = lib.mkOverride 40 "@/etc/nix/machines";
  };
}
