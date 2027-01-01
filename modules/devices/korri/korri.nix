# Dedicated devices take the Korri pin; nested systems use the guest
# product from their `korriGuest` pin and keep their own boot and build policies.
# Korri patches Sway for one exact upstream version, so its modules do not
# evaluate on our nixpkgs.
{ inputs, ... }:
let
  korriHost =
    productFor:
    {
      config,
      korriGuest,
      lib,
      pkgs,
      ...
    }:
    let
      runtimeUid = toString config.services.korriProduct.runtimeAccount.uid;
    in
    {
      imports = [ (productFor korriGuest) ];

      # The published @korri:sunshine runtime.sh hard-codes /run/user/1000,
      # Korri's default runtime UID. Here simon holds 1000 and the korri
      # account has another UID, so Sunshine never finds the compositor.
      # Show the korri account's runtime directory at that path, inside the
      # Sunshine unit only. Remove this when the plugin reads its own UID.
      systemd.packages = lib.mkIf (runtimeUid != "1000") [
        (pkgs.writeTextDir "lib/systemd/system/korri-sunshine.service.d/runtime-dir.conf" ''
          [Service]
          BindPaths=/run/user/${runtimeUid}:/run/user/1000
        '')
      ];

      # The Sunshine plugin's setup unit creates this group with groupadd
      # (GID 980, plugins/sunshine/input-seat-setup.sh). Users here are
      # immutable, so each NixOS switch deleted it and Sunshine then failed
      # at Group=. Remove when the plugin declares its group through NixOS.
      users.groups.korri-sunshine-input-seat.gid = 980;

      # A new system does not change which korrid runs. This reports it, and
      # `switch` by hand takes the new one (docs/operations/korri-bundle.md).
      environment.systemPackages = [
        (pkgs.writeShellApplication {
          name = "korri-bundle-follow";
          runtimeInputs = [
            pkgs.coreutils
            pkgs.gnused
            config.systemd.package
          ];
          text = builtins.readFile ./_lib/korri-bundle-follow.sh;
        })
      ];

      # Korri devices ship with an empty root password. Here base.nix gives
      # root the fleet password file, which wins with immutable users anyway.
      # Clearing Korri's value states that and removes NixOS's warning about
      # two password options.
      users.users.root.initialHashedPassword = lib.mkForce null;

      # Korri devices turn network SSH off. Mountainous installs and updates
      # hosts over SSH as root, so without it this host could never be
      # changed again. Key-only access from base.nix still applies. Korri
      # also closes the port, and installs reach the host by its LAN address,
      # so the port opens too.
      services.openssh.enable = lib.mkForce true;
      services.openssh.openFirewall = lib.mkForce true;
    };

  dedicated = product: { pkgs, ... }: {
    imports = [ (korriHost (_: product)) ];
    # The product requires Linux 7.2. Its compositor claims a VT and DRM
    # during boot; bootvine would take them back.
    boot.kernelPackages = pkgs.linuxPackages_7_2;
    mountainous.bootScreen.screen = "plymouth";
  };
in
{
  perSystem = { pkgs, ... }: {
    checks.korri-bundle-follow = pkgs.runCommand "korri-bundle-follow" { } ''
      bash ${./_tests/korri-bundle-follow.sh} ${./_lib/korri-bundle-follow.sh} | tee $out
    '';
  };

  # The whole product, for a device people use at its own screen.
  nixos.modules.korri = dedicated inputs.korri.nixosModules.korri-product;
  # Korri's server part alone (korri ADR 0051): korrid, plugins, games and
  # their stream, and no UI. For a host that only serves other devices.
  nixos.modules.korri-server = dedicated inputs.korri.nixosModules.korri-server;
  # The whole product from the host's `korriGuest` pin (nixos.hosts.<name>,
  # the `korri-asama` input unless the host names another): Korri as a guest window
  # in another compositor (modules/devices/korri/korri-nested.nix, Korri ADR 0124). Use it
  # instead of `korri`, never beside it.
  nixos.modules.korri-guest = korriHost (korriGuest: korriGuest.nixosModules.korri-product);
}
