# On a machine that builds nothing, `nix build` runs on a builder, in that
# one's own store, and brings back only the result (nix-build-there.py).
# docs/decisions/builds-there.md
{ config, ... }:
let
  inherit (config) fleet;

  # `builders`: what the front may use. A test brings its own.
  buildsThere =
    builders:
    {
      config,
      lib,
      pkgs,
      ...
    }:
    let
      settings = pkgs.writeText "builds-there.json" (
        builtins.toJSON {
          nix = "${config.nix.package}/bin/nix";
          # The agents' own, from their home.
          launcher = "forgerie-launch";
          inherit builders;
        }
      );
      front = pkgs.writeShellApplication {
        name = "nix";
        text =
          builtins.replaceStrings
            [
              "@python@"
              "@there@"
              "@config@"
              "@nix@"
            ]
            [
              "${pkgs.python3}/bin/python3"
              "${./nix-build-there.py}"
              "${settings}"
              "${config.nix.package}/bin/nix"
            ]
            (builtins.readFile ./nix-front.sh);
        bashOptions = [ ];
      };
    in
    {
      options.mountainous.buildsThere.users = lib.mkOption {
        type = lib.types.listOf lib.types.str;
        default = [ ];
        description = "Whose `nix build` runs on a builder. They need ssh to the builders.";
      };
      config.users.users = lib.genAttrs config.mountainous.buildsThere.users (_: {
        packages = [ (lib.hiPrio front) ];
      });
    };
in
{
  nixos.modules.base =
    { lib, ... }:
    {
      imports = [
        (buildsThere (
          lib.mapAttrsToList (name: b: {
            inherit name;
            # A builder that roams lets the agents in through a door of its own (modules/fleet/builds/_roaming).
            ssh = if b.roams then "agents-build@${name}" else "${b.sshUser}@${name}";
            systems = [
              b.system
            ]
            ++ lib.optional (b.system == "x86_64-linux") "i686-linux"
            ++ lib.attrNames b.emulates;
            inherit (b) features maxJobs roams;
            emulates = lib.mapAttrs (_: e: e.maxJobs) b.emulates;
            results = b.resultsUrl;
          }) (lib.filterAttrs (_: b: b.managed && b.resultsKey != null) fleet.builders)
        ))
      ];
    };

  perSystem =
    { pkgs, lib, ... }:
    {
      # With a real launcher, so it is no check:
      #   nix build --impure --expr '(builtins.getFlake (toString ./.)).legacyPackages.x86_64-linux.tablet-builder-vm ./forgerie-launch-x86_64'
      legacyPackages.tablet-builder-vm =
        launcher: import ./_tests/tablet-builder-vm.nix {
          inherit pkgs buildsThere launcher;
          federation = config.flake.lib.buildFederation;
        };
      checks.builds-there-vm = lib.mkIf pkgs.stdenv.hostPlatform.isx86_64 (
        import ./_tests/builds-there-vm.nix { inherit pkgs buildsThere; }
      );
    };
}
