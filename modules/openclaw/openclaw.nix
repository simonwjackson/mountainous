# Placement and rollback live together. Since the handoff the legacy system is
# no dependency any more: roots on Yari hold it. Retire them only with the rollback path.
{ inputs, ... }:
{
  nixos.modules.openclaw =
    {
      config,
      lib,
      pkgs,
      ...
    }:
    let
      profilePath = config.mountainous.appProfiles.openclaw.profilePath;
      tailscale = config.services.tailscale.package;
      people = import ./_lib/openclaw-instances.nix { inherit legacyEnabled; };
      legacyEnabled = config.mountainous.features.openclaw.legacy.enable;
      sharedBindMounts = {
        # Bind the directory, not the symlink target: deploy-rs atomically
        # replaces links here while the container remains running.
        "/nix/var/nix/profiles/apps" = {
          hostPath = "/nix/var/nix/profiles/apps";
          isReadOnly = true;
        };
        "/run/host-credentials/front-door" = {
          hostPath = config.sops.secrets.ai-gateway-key-openclaw-yari.path;
          isReadOnly = true;
        };
        "/run/host-credentials/gateway-token" = {
          hostPath = config.sops.secrets.openclaw-gateway-token.path;
          isReadOnly = true;
        };
        "/run/host-credentials/oauth-secret" = {
          hostPath = config.sops.secrets.tailscale-oauth-secret.path;
          isReadOnly = true;
        };
      };

      newNames = map (name: people.${name}.containerName) (lib.attrNames people);
      # Frozen deployed artifacts: no cache has them. Plain names, so that any machine evaluates; a real dependency, which has
      # to be in the store where it is read, only while the old container is on.
      legacyPaths = {
        system = "/nix/store/j5gwnqw7sw5gbs5fbr19dmvrrvalj335-nixos-system-claw-26.11pre-git";
        conf = "/nix/store/30qbz85w5qhckyl8dmj9m294ifyv7f07-etc-nixos-containers-openclaw.conf";
        triggers = "/nix/store/n63mxcv1saygx0b0ypkd01cl6h02nknh-X-Restart-Triggers-container-openclaw";
      };
      frozenStorePath = path: builtins.appendContext path { ${path}.path = true; };
      legacySystem = frozenStorePath legacyPaths.system;
      legacyConf = frozenStorePath legacyPaths.conf;
      legacyTriggers = frozenStorePath legacyPaths.triggers;
    in
    {
      options.mountainous.features.openclaw = {
        enable = lib.mkEnableOption "isolated per-person OpenClaw gateways" // {
          default = true;
        };
        legacy.enable = lib.mkEnableOption "frozen legacy gateway until Laure's approved final handoff" // {
          default = true;
        };
      };
      config = lib.mkIf config.mountainous.features.openclaw.enable (
        lib.mkMerge [
          (import ./_openclaw-controller.nix { inherit lib pkgs newNames; })
          {
            # Held for the way back by roots on Yari itself. As dependencies they had to be on every machine that evaluates.
            systemd.tmpfiles.rules = lib.mapAttrsToList (
              name: path: "L+ /nix/var/nix/gcroots/openclaw-legacy-${name} - - - - ${path}"
            ) legacyPaths;
            sops.secrets = {
              ai-gateway-key-openclaw-yari = {
                sopsFile = ../../secrets/hosts/yari.yaml;
                mode = "0400";
                restartUnits =
                  (lib.optional legacyEnabled "container@openclaw.service")
                  ++ map (name: "container@${name}.service") newNames;
              };
              openclaw-gateway-token = {
                sopsFile = ../../secrets/hosts/yari.yaml;
                mode = "0400";
                restartUnits =
                  (lib.optional legacyEnabled "container@openclaw.service")
                  ++ map (name: "container@${name}.service") newNames;
              };
            };
            containers =
              (lib.optionalAttrs legacyEnabled {
                openclaw = {
                  autoStart = true;
                  enableTun = true;
                  privateNetwork = true;
                  hostAddress = "10.231.0.1";
                  localAddress = "10.231.0.2";
                  bindMounts = sharedBindMounts;
                  # Frozen until Laure's final handoff. Pinning the system path keeps
                  # the nspawn unit/restart triggers/config byte-identical even as the
                  # shared definition and skills evolve for the new placements.
                  path = lib.mkForce legacySystem;
                };
              })
              // lib.mapAttrs' (
                name: person:
                lib.nameValuePair person.containerName {
                  autoStart = true;
                  enableTun = true;
                  privateNetwork = true;
                  hostAddress =
                    if name == "simon" then
                      "10.231.1.1"
                    else if legacyEnabled then
                      "10.231.2.1"
                    else
                      "10.231.0.1";
                  localAddress =
                    if name == "simon" then
                      "10.231.1.2"
                    else if legacyEnabled then
                      "10.231.2.2"
                    else
                      "10.231.0.2";
                  bindMounts = sharedBindMounts;
                  config = {
                    imports = [ (import ./_lib/openclaw-container.nix { inherit inputs profilePath person; }) ];
                    # The host's one: a container has a nixpkgs of its own, without the
                    # host's overlays (modules/fleet/network/tailscale-fix.nix).
                    services.tailscale.package = tailscale;
                  };
                }
              ) people;
            systemd.services =
              lib.mapAttrs' (
                _: person:
                lib.nameValuePair "container@${person.containerName}" {
                  after = [ "sops-install-secrets.service" ];
                  # Reload runs switch-to-configuration inside the running container:
                  # only its changed units restart, never the whole container. nspawn
                  # settings (bind mounts, addresses) wait for a deliberate restart.
                  reloadIfChanged = person.reloadContainerInPlace or false;
                  serviceConfig = {
                    MemoryMax = "8G";
                    TimeoutStopSec = 180;
                  };
                  unitConfig.RequiresMountsFor = [ "/var/lib/nixos-containers/${person.containerName}" ];
                }
              ) people
              // lib.optionalAttrs legacyEnabled {
                "container@openclaw" = {
                  after = [ "sops-install-secrets.service" ];
                  serviceConfig = {
                    MemoryMax = "8G";
                    TimeoutStopSec = 180;
                  };
                  unitConfig.RequiresMountsFor = [ "/var/lib/nixos-containers/openclaw" ];
                  unitConfig."X-Restart-Triggers" = lib.mkForce legacyTriggers;
                };
              };
            # Preserve the actual historical artifacts, not merely their text:
            # changing a derivation's string context also changes restart triggers.
            environment.etc."nixos-containers/openclaw.conf".source = lib.mkIf legacyEnabled (
              lib.mkForce legacyConf
            );
            networking.nat = {
              enable = true;
              internalInterfaces =
                (lib.optional legacyEnabled "ve-openclaw") ++ map (name: "ve-${name}") newNames;
              externalInterface = "enp0s6";
            };
            # Retain the whole nspawn root: overlay identity, config, and service state.
            environment.persistence."/permafrost".directories = lib.unique (
              [ "/var/lib/nixos-containers/openclaw" ] ++ map (name: "/var/lib/nixos-containers/${name}") newNames
            );
            assertions = [
              {
                assertion = config.networking.hostName == "yari";
                message = "OpenClaw trial placement is Yari only.";
              }
            ];
          }
        ]
      );
    };
}
