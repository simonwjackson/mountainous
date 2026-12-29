{
  self,
  lib,
  system,
  pkgs,
  tools,
  names,
  appFor,
  packageFor,
}:
let
  # The contracts of every app hold for its return too: the same hosts with the
  # apps that are off switched on again.
  allOn =
    host:
    (self.nixosConfigurations.${host}.extendModules {
      modules = [
        (
          { lib, ... }:
          {
            mountainous.serviceApps =
              lib.genAttrs (lib.attrNames self.nixosConfigurations.${host}.config.mountainous.serviceApps)
                (_: {
                  enable = lib.mkForce true;
                });
          }
        )
      ];
    }).config;
  scheduledCanary =
    (self.nixosConfigurations.rakku.extendModules {
      modules = [
        {
          mountainous.serviceApps.service-app-single-canary.scheduledCommands.audit = {
            binary = "service-app-single-canary-server";
            args = [
              "--port"
              "4401"
            ];
            onCalendar = "daily";
            onBootSec = "5min";
          };
        }
      ];
    }).config;
in
{
  service-app-scheduled =
    let
      job = scheduledCanary.systemd.services.service-app-single-canary-audit;
    in
    assert job.serviceConfig.User == "service-app-single-canary";
    assert job.serviceConfig.Type == "oneshot";
    assert job.serviceConfig.Restart == "no";
    assert job.serviceConfig.ProtectSystem == "strict";
    assert
      job.unitConfig.ConditionPathExists == [
        "/nix/var/nix/profiles/apps/service-app-single-canary/bin/service-app-single-canary-server"
        "/var/lib/service-app-single-canary/enabled-audit"
      ];
    assert
      scheduledCanary.systemd.timers.service-app-single-canary-audit.timerConfig.OnBootSec == "5min";
    assert
      scheduledCanary.mountainous.serviceApps.service-app-single-canary.unitNames
      == [ "service-app-single-canary.service" ];
    pkgs.runCommand "service-app-scheduled-contract" { } ''
      ${lib.optionalString (system == "x86_64-linux") ''
        grep -F 'ConditionPathExists=/var/lib/service-app-single-canary/enabled-audit' \
          ${
            scheduledCanary.systemd.units."service-app-single-canary-audit.service".unit
          }/service-app-single-canary-audit.service
      ''}
      touch "$out"
    '';
  service-app-tools =
    pkgs.runCommand "service-app-tools-contract"
      {
        nativeBuildInputs = [
          pkgs.python3
          pkgs.git
        ];
        SERVICE_APP_SCRIPTS = "${tools}/libexec/service-apps";
      }
      ''
        python3 ${./_tests/test_service_apps.py}
        touch "$out"
      '';
  service-apps =
    assert builtins.isFunction self.lib.serviceAppCanaryDeployment;
    assert builtins.isFunction self.lib.memoryGuardModule;
    assert import ./_tests/service-apps.nix {
      rakku = allOn "rakku";
      unzen = allOn "unzen";
      inherit lib;
    };
    assert import ./_tests/service-apps-off.nix {
      hosts = lib.mapAttrs (_: host: host.config) {
        inherit (self.nixosConfigurations) rakku unzen;
      };
      inherit (self) deploy;
      inherit lib;
    };
    pkgs.runCommand "service-apps-contract" { } ''
      ${lib.optionalString (system == "x86_64-linux") ''
        test -x ${(allOn "rakku").system.path}/bin/groceries-service-control
        controller=${self.nixosConfigurations.rakku.config.system.path}/bin/service-app-single-canary-service-control
        test -x "$controller"
        grep -F 'systemctl stop service-app-single-canary.service ;;' "$controller"
        grep -F 'systemctl start service-app-single-canary.service' "$controller"
        ! grep -F 'service-app-single-canary-tsnet' "$controller"
        activation=${self.deploy.nodes.rakku.profiles.service-app-single-canary.path}/deploy-rs-activate
        grep -F 'systemctl show service-app-single-canary.service -p ActiveState' "$activation"
        ! grep -F 'service-app-single-canary-tsnet' "$activation"
        grep -F 'activation stability check failed' "$activation"
        # A later package version must not require editing its host declaration.
        export APP_VERSION=9.8.7 APP_PACKAGE="$TMPDIR/version-candidate"
        mkdir -p "$APP_PACKAGE/bin"
        printf '%s\n' '#!${pkgs.runtimeShell}' 'echo "synth-serve 9.8.7"' > "$APP_PACKAGE/bin/synth-serve"
        chmod +x "$APP_PACKAGE/bin/synth-serve"
        ${self.nixosConfigurations.rakku.config.mountainous.serviceApps.synth.checkCommand}
      ''}
      touch "$out"
    '';
}
// lib.genAttrs (map (name: "app-${name}") names) (
  key:
  let
    name = lib.removePrefix "app-" key;
    app = appFor name;
  in
  pkgs.runCommand "check-${key}"
    {
      APP_PACKAGE = packageFor name system;
      APP_VERSION = (packageFor name system).version;
      nativeBuildInputs = [
        pkgs.curl
        pkgs.python3
      ];
    }
    ''
      test -x "$APP_PACKAGE/bin/${app.server}"
      ${lib.optionalString (app.sidecar != null) ''test -x "$APP_PACKAGE/bin/${app.sidecar}"''}
      ${app.checkCommand}
      touch "$out"
    ''
)
