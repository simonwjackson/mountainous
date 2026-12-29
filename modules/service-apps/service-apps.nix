# NixOS owns service resources; deploy-rs changes only the signed app profile.
{
  config,
  inputs,
  lib,
  self,
  ...
}:
let
  hosts = config.nixos.enrolledHosts;
  # Only what runs: an app that is off has no package, profile or update.
  appsFor =
    host:
    lib.filterAttrs (
      _: app: app.enable
    ) self.nixosConfigurations.${host}.config.mountainous.serviceApps;
  names = lib.unique (lib.concatMap (host: lib.attrNames (appsFor host)) (lib.attrNames hosts));
  firstHost = name: lib.findFirst (host: appsFor host ? ${name}) null (lib.attrNames hosts);
  appFor = name: (appsFor (firstHost name)).${name};
  packageFor =
    name: system:
    let
      app = appFor name;
    in
    if app.package != null then app.package system else inputs.${app.input}.packages.${system}.default;
  updatingNames = lib.filter (name: (appFor name).package == null) names;
  activationFor =
    name: host: system: package:
    let
      pkgs = inputs.nixpkgs.legacyPackages.${system};
      app = (appsFor host).${name};
      smoke = pkgs.writeShellScript "${name}-smoke" app.smokeCommand;
    in
    inputs.deploy-rs.lib.${system}.activate.custom package ''
      set -euo pipefail
      control=$(${pkgs.coreutils}/bin/readlink -e /run/current-system/sw/bin/${name}-service-control) || {
        echo '${name}: controller is missing from the running system' >&2
        exit 1
      }
      /run/wrappers/bin/sudo -n "$control" stop
      /run/wrappers/bin/sudo -n "$control" start
      deadline=$((SECONDS + ${toString app.activationTimeout}))
      ready() {
        [[ "$(${pkgs.systemd}/bin/systemctl show ${name}.service -p ActiveState --value)" == active ]] &&
          ${
            lib.optionalString (app.sidecar != null)
              ''[[ "$(${pkgs.systemd}/bin/systemctl show ${name}-tsnet.service -p ActiveState --value)" == active ]] && ''
          }${smoke}
      }
      incarnations() {
        ${pkgs.systemd}/bin/systemctl show ${lib.concatStringsSep " " app.unitNames} \
          -p ActiveState -p MainPID -p InvocationID -p NRestarts
      }
      until ready; do
        if (( SECONDS >= deadline )); then
          echo '${name}: activation readiness timed out' >&2
          exit 1
        fi
        ${pkgs.coreutils}/bin/sleep 1
      done
      # RestartSec is 3s. Observe a longer window, and reject any restart even
      # if it lands between samples and happens to be active at both endpoints.
      initial=$(incarnations)
      for ((settled = 0; settled < 5; settled++)); do
        ${pkgs.coreutils}/bin/sleep 1
        if ! ready || [[ "$(incarnations)" != "$initial" ]]; then
          echo '${name}: activation stability check failed' >&2
          exit 1
        fi
      done
    '';
in
{
  config.nixos.modules.base =
    {
      config,
      lib,
      pkgs,
      options,
      ...
    }:
    let
      declared = config.mountainous.serviceApps;
      apps = lib.filterAttrs (_: app: app.enable) declared;
      # Switched off, state kept (_app-options.nix, enable).
      off = lib.filterAttrs (_: app: !app.enable) declared;
      serviceType = import ./_app-options.nix { inherit lib; };
      inherit
        (import ./_app-resources.nix {
          inherit
            apps
            config
            lib
            pkgs
            inputs
            ;
        })
        account
        resources
        state
        ;
    in
    {
      options.mountainous.serviceApps = lib.mkOption {
        type = lib.types.attrsOf serviceType;
        default = { };
      };
      config = lib.mkMerge [
        {
          mountainous.appProfiles = lib.genAttrs names (_: {
            enable = false;
          });
          mountainous.appUpdates = lib.mkIf (config.networking.hostName == "unzen") (
            lib.genAttrs updatingNames (name: {
              inherit (appFor name) input schedule;
              gateFile = "/var/lib/app-updater/enabled-${name}";
              hosts = lib.filter (host: appsFor host ? ${name}) (lib.attrNames hosts);
            })
          );
          assertions =
            lib.concatMap (r: r.assertions) resources
            ++ map (name: {
              assertion = lib.all (
                host:
                let
                  app = (appsFor host).${name};
                  canonical = appFor name;
                in
                app.input == canonical.input
                && (app.package == null) == (canonical.package == null)
                && (
                  app.package == null
                  # Not with itself: that fetches the app's source to evaluate any host.
                  || host == firstHost name
                  || toString (app.package hosts.${host}.system) == toString (canonical.package hosts.${host}.system)
                )
                && app.schedule == canonical.schedule
              ) (lib.filter (host: appsFor host ? ${name}) (lib.attrNames hosts));
              message = "serviceApps.${name} package source and schedule must agree between hosts.";
            }) names;
          users.users = lib.mkMerge (map (r: r.users.users) resources ++ [ (lib.mapAttrs account off) ]);
          users.groups = lib.mkMerge (
            map (r: r.users.groups) resources ++ [ (lib.mapAttrs (_: _: { }) off) ]
          );
          environment.systemPackages = lib.concatMap (r: r.environment.systemPackages) resources;
          environment.etc = lib.mkMerge (map (r: r.environment.etc) resources);
          security.sudo.extraRules = lib.concatMap (r: r.security.sudo.extraRules) resources;
          sops.secrets = lib.mkMerge (map (r: r.sops.secrets) resources);
          systemd.services = lib.mkMerge (map (r: r.systemd.services // r.scheduledServices) resources);
          systemd.timers = lib.mkMerge (map (r: r.systemd.timers // r.scheduledTimers) resources);
          systemd.tmpfiles.rules =
            lib.concatMap (r: r.systemd.tmpfiles.rules) resources
            ++ lib.mapAttrsToList (name: _: "d ${state name} 0700 ${name} ${name} -") off;
        }
        (lib.optionalAttrs (options.environment ? persistence) {
          environment.persistence."${
            if config.mountainous ? permafrost then "/permafrost" else "/tundra/permafrost"
          }".directories =
            lib.mapAttrsToList (name: _: {
              directory = state name;
              user = name;
              group = name;
              mode = "0700";
            }) declared;
        })
      ];
    };

  # Multiple modules export helpers (including memoryGuardModule); make the
  # namespace composable rather than flake-parts' default unique raw output.
  options.flake.lib = lib.mkOption {
    type = lib.types.lazyAttrsOf lib.types.raw;
    default = { };
  };

  options.mountainous.serviceAppDeployProfiles = lib.mkOption {
    type = lib.types.lazyAttrsOf lib.types.raw;
    readOnly = true;
    description = "Derived service app deployment profiles, indexed by host.";
  };
  config.mountainous.serviceAppDeployProfiles = lib.mapAttrs (
    host: definition:
    lib.mapAttrs (name: app: {
      profilePath = "/nix/var/nix/profiles/apps/${name}";
      path = activationFor name host definition.system (packageFor name definition.system);
      activationTimeout = app.activationTimeout + 30;
    }) (appsFor host)
  ) hosts;

  # Data-free canary deployment overlay. It reuses the real activation contract
  # without adding a flake input or making test packages eligible for updates.
  config.flake.lib.serviceAppCanaryDeployment =
    {
      host,
      name,
      system,
      fixture,
    }:
    let
      app = (appsFor host).${name};
      pkgs = inputs.nixpkgs.legacyPackages.${system};
      candidate = import fixture {
        inherit pkgs;
        healthy = app.package system;
      };
      node = self.deploy.nodes.${host};
    in
    assert app.rollbackCanary && app.package != null;
    self.deploy
    // {
      nodes = {
        ${host} = node // {
          profiles = {
            ${name} = node.profiles.${name} // {
              path = activationFor name host system candidate;
            };
          };
        };
      };
    };

  config.perSystem =
    { pkgs, system, ... }:
    let
      tools = import ./_lib/service-app-tools.nix { inherit pkgs lib; };
    in
    {
      packages =
        (lib.genAttrs (map (name: "app-${name}") names) (
          key: packageFor (lib.removePrefix "app-" key) system
        ))
        // {
          service-app-tools = tools;
        };
      checks = import ./_deployment-checks.nix {
        inherit
          self
          lib
          system
          pkgs
          tools
          names
          appFor
          packageFor
          ;
      };
    };
}
