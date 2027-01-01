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

            korriGuest = mkOption {
              type = types.unspecified;
              default = inputs.korri-asama;
              defaultText = lib.literalExpression "inputs.korri-asama";
              description = ''
                The Korri flake the `korri-guest` layer takes its product from.
                A host names its own pin here to move without the others.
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
    systems = lib.unique (lib.mapAttrsToList (_: host: host.system) config.nixos.hosts);

    flake.nixosConfigurations = lib.mapAttrs (
      hostName: host:
      host.nixpkgs.lib.nixosSystem {
        specialArgs = {
          inherit inputs;
          inherit (host) enrolled korriGuest;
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
