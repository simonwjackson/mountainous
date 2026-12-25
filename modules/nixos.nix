# The only file that knows how a host becomes a nixosConfiguration.
#
# Every other module in this tree writes to `nixos.modules.<layer>` or
# declares a host under `nixos.hosts.<name>`. The host selects its own nixpkgs.
{
  config,
  lib,
  inputs,
  ...
}:
let
  inherit (lib) mkOption types;
in
{
  options.nixos = {
    modules = mkOption {
      type = types.lazyAttrsOf types.deferredModule;
      default = { };
      description = ''
        Named NixOS module layers. Many files may assign to the same layer.
        The module system merges them, so a layer is the sum of every file
        that mentions it.
      '';
    };

    enrolledHosts = mkOption {
      type = types.attrs;
      readOnly = true;
      description = "Installed hosts eligible for fleet credentials and managed services.";
    };

    servedHosts = mkOption {
      type = types.attrs;
      readOnly = true;
      description = "Enrolled hosts that the servers name in their own configuration.";
    };

    hosts = mkOption {
      default = { };
      type = types.lazyAttrsOf (
        types.submodule {
          options = {
            enrolled = mkOption {
              type = types.bool;
              default = true;
              description = "False for a design guest or hardware awaiting provisioning.";
            };

            serversKnow = mkOption {
              type = types.bool;
              default = true;
              description = ''
                False while the servers do not know this enrolled host: Rakku's
                AI gateway and Beszel hub need a secret for each host they
                name, and Unzen's updaters deploy to each host they name.
                Everything that a server builds from the list of hosts reads
                `nixos.servedHosts`, so this is the one place.
              '';
            };

            system = mkOption {
              type = types.str;
              default = "x86_64-linux";
            };

            nixpkgs = mkOption {
              type = types.unspecified;
              default = inputs.nixpkgs;
              defaultText = lib.literalExpression "inputs.nixpkgs";
              description = ''
                The nixpkgs this host is built from. A host that runs a product
                pinned to its own nixpkgs, such as Korri, takes that pin here.
              '';
            };

            layers = mkOption {
              type = types.listOf types.str;
              default = [ "base" ];
              description = "Names from `nixos.modules` that this host imports.";
            };

            module = mkOption {
              type = types.deferredModule;
              default = { };
              description = "Configuration unique to this one machine.";
            };
          };
        }
      );
    };
  };

  config = {
    nixos.enrolledHosts = lib.filterAttrs (_: h: h.enrolled) config.nixos.hosts;
    nixos.servedHosts = lib.filterAttrs (_: h: h.serversKnow) config.nixos.enrolledHosts;
    systems = lib.unique (lib.mapAttrsToList (_: host: host.system) config.nixos.hosts);

    flake.nixosConfigurations = lib.mapAttrs (
      hostName: host:
      host.nixpkgs.lib.nixosSystem {
        specialArgs = {
          inherit inputs;
          inherit (host) enrolled;
        };
        modules = [
          {
            networking.hostName = hostName;
            nixpkgs.hostPlatform = host.system;
          }
          host.module
        ]
        # Base owns the accounts and consumes fleet credentials only after enrollment.
        ++ map (layer: config.nixos.modules.${layer}) (lib.unique ([ "base" ] ++ host.layers));
      }
    ) config.nixos.hosts;
  };
}
