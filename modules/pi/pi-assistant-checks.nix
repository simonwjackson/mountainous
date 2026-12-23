{ self, ... }:
let
  inherit (import ./_assistant-paths.nix) stateOf notebookDir tsgoState;
in
{
  # Each instance must stay its own user, private, persisted, and on loopback.
  perSystem =
    { pkgs, lib, ... }:
    let
      problems = lib.concatLists (
        lib.mapAttrsToList (
          host: system:
          let
            c = system.config;
            cfg = c.mountainous.features.pi-assistant or null;
            names = lib.attrNames cfg.people ++ [ "household" ];
            persisted = lib.listToAttrs (
              map (entry: lib.nameValuePair entry.directory entry) (
                lib.filter (
                  entry: !builtins.isString entry
                ) c.environment.persistence."/tundra/permafrost".directories
              )
            );
            want = ok: msg: lib.optional (!ok) "${host}: ${msg}";
            unit = name: c.systemd.services."pi-assistant-${name}";
            gateway = c.mountainous.features.ai-gateway.enable or false;
          in
          lib.optionals (cfg != null && cfg.people != { }) (
            lib.concatMap (
              name:
              let
                service = unit name;
                dir = persisted.${stateOf name} or null;
              in
              want (
                service.enable == cfg.instances.enable
              ) "pi-assistant-${name} runtime does not follow instances.enable"
              ++ want (
                (c.systemd.units."pi-assistant-${name}.service".enable or false) == cfg.instances.enable
              ) "pi-assistant-${name} rendered unit does not follow instances.enable"
              ++ want (
                service.serviceConfig.User == "pi-${name}"
              ) "pi-assistant-${name} does not run as pi-${name}"
              ++ want (
                dir != null && dir.user == "pi-${name}" && dir.mode == "0700"
              ) "${stateOf name} is not persisted 0700 for pi-${name}"
              ++ want (!(service.environment ? ASSISTANT_HOST)) "pi-assistant-${name} sets ASSISTANT_HOST"
              ++ want (lib.elem "household" service.serviceConfig.SupplementaryGroups) "pi-${name} cannot write the notebook"
              ++ want (lib.any (lib.hasPrefix "d ${service.serviceConfig.WorkingDirectory} ") c.systemd.tmpfiles.rules) "pi-assistant-${name}'s working directory is not created before it starts"
              # An app runs as its person, on loopback only, with data in the person's state.
              ++ want (
                (cfg.people.${name}.apps or { }) == { }
                || lib.elem "d ${stateOf name}/apps 0700 pi-${name} pi-${name} -" c.systemd.tmpfiles.rules
              ) "${stateOf name}/apps is not created for pi-${name} before its apps start"
              ++ lib.concatMap (
                app:
                let
                  appUnit = c.systemd.services."assistant-app-${name}-${app}";
                in
                want (
                  appUnit.enable == cfg.people.${name}.apps.${app}.enable
                ) "assistant-app-${name}-${app} does not follow its app's enable"
                ++ want (
                  lib.elem "multi-user.target" appUnit.wantedBy == cfg.people.${name}.apps.${app}.enable
                ) "assistant-app-${name}-${app} starts at boot while its app is off, or not while on"
                ++ want (
                  appUnit.serviceConfig.User == "pi-${name}"
                ) "assistant-app-${name}-${app} does not run as pi-${name}"
                ++ want (
                  appUnit.environment.HOST == "127.0.0.1"
                ) "assistant-app-${name}-${app} is not loopback only"
                ++ want (lib.hasPrefix "${stateOf name}/apps/" appUnit.environment.STATE_DIRECTORY) "assistant-app-${name}-${app} keeps data outside ${name}'s state"
              ) (lib.attrNames (cfg.people.${name}.apps or { }))
              ++ lib.optionals gateway (
                want (
                  lib.elem "ai-gateway.service" service.wants
                  && lib.elem "ai-gateway.service" service.after
                  && lib.elem "cliproxyapi.service" service.after
                ) "pi-assistant-${name} must start after the front door and login keeper"
                ++ want (lib.elem "cliproxyapi-key:${c.sops.secrets.ai-gateway-key-assistant-rakku.path}" service.serviceConfig.LoadCredential) "pi-assistant-${name} does not load its front-door key"
                ++ want (
                  lib.elem "decide-api-key:${c.sops.secrets.ai-gateway-key-assistant-rakku.path}" service.serviceConfig.LoadCredential
                  && (service.environment.ASSISTANT_DECIDE_URL or null) == "http://127.0.0.1:8430/v1"
                ) "pi-assistant-${name} does not ask Jev through the front door"
              )
            ) names
            ++ want (
              (persisted.${notebookDir} or { mode = ""; }).mode == "3770"
              && persisted.${notebookDir}.group == "household"
            ) "the notebook directory is not 3770 for the household group"
            ++ want (
              lib.length (lib.unique (map (name: (unit name).serviceConfig.User) names)) == lib.length names
            ) "two instances share a user"
            ++ want (persisted ? ${tsgoState}) "the tailnet node's identity is not persisted"
            ++ want (
              c.systemd.services.assistant-tsgo.enable == cfg.instances.enable
            ) "assistant-tsgo does not follow instances.enable"
            ++ lib.optionals (!cfg.instances.enable) (
              want (lib.all
                (
                  secret:
                  !(lib.any (unit: lib.elem unit (secret.restartUnits or [ ])) (
                    map (name: "pi-assistant-${name}.service") names ++ [ "assistant-tsgo.service" ]
                  ))
                )
                (lib.attrValues c.sops.secrets ++ lib.attrValues c.sops.templates)
              ) "secret rotation names a paused Pi runtime"
            )
            ++ lib.optionals gateway (
              want (cfg.cliproxyapiPort == 8430) "assistant port does not point at the production front door"
              ++ want (
                cfg.cliproxyapiKeyFile == c.sops.secrets.ai-gateway-key-assistant-rakku.path
              ) "assistant does not use its dedicated gateway grant"
              ++ want (lib.all
                (
                  model: lib.elem model (builtins.head c.mountainous.features.ai-gateway.settings.gateway_keys).models
                )
                (
                  [ cfg.searchModel ]
                  ++ map (lib.removePrefix "cliproxyapi/") (
                    lib.attrValues cfg.lanes ++ lib.concatLists (lib.attrValues cfg.laneFallbacks)
                  )
                )
              ) "assistant lanes or web search request a model outside the gateway grant"
              ++ want (
                let
                  grant = builtins.head c.mountainous.features.ai-gateway.settings.gateway_keys;
                in
                lib.elem "jev" grant.models && lib.elem "systemone" grant.dialects
              ) "the assistant grant does not allow Jev (model jev, dialect systemone)"
              ++
                want (c.mountainous.features.ai-gateway.settings.providers.typesafe.prepaid or false)
                  "Jev must be prepaid: only the provider balance, never the gateway monthly cap, limits assistant decisions"
              ++ want (
                lib.all (
                  name:
                  (lib.elem "pi-assistant-${name}.service" c.sops.secrets.ai-gateway-key-assistant-rakku.restartUnits)
                  == cfg.instances.enable
                ) names
                && lib.elem "ai-gateway.service" c.sops.secrets.ai-gateway-key-assistant-rakku.restartUnits
              ) "assistant key rotation must restart the gateway and only enabled clients"
            )
          )
        ) self.nixosConfigurations
      );
    in
    {
      checks.pi-assistant-skills =
        pkgs.runCommand "pi-assistant-skills"
          {
            nativeBuildInputs = [
              pkgs.bash
              pkgs.coreutils
              pkgs.shellcheck
            ];
          }
          ''
            mkdir -p modules/pi scripts
            cp ${./pi-assistant-skills.sh} modules/pi/pi-assistant-skills.sh
            cp ${../../scripts/test-pi-assistant-skills} scripts/test-pi-assistant-skills
            bash scripts/test-pi-assistant-skills
            touch "$out"
          '';
      checks.pi-assistant-remote-apps = import ./_tests/pi-assistant-remote-apps.nix {
        flake = self;
        inherit pkgs;
      };
      checks.pi-assistant-deploy =
        pkgs.runCommand "pi-assistant-deploy-paused" { nativeBuildInputs = [ pkgs.python3 ]; }
          ''
            python3 ${./_tests/pi-assistant-deploy.py} ${../../scripts/pi-assistant-deploy}
            touch $out
          '';
      checks.pi-assistant-resources =
        if import ./_tests/pi-assistant-resources.nix { flake = self; } then
          pkgs.runCommand "pi-assistant-resources" { } "touch $out"
        else
          throw "pi-assistant: instance resource contract failed";
      checks.pi-assistant =
        assert import ./_tests/pi-assistant-atlas.nix {
          flake = self;
          inherit lib;
        };
        assert import ./_tests/pi-assistant-runtime.nix {
          flake = self;
          inherit lib;
        };
        if problems == [ ] then
          pkgs.runCommand "pi-assistant" { } "touch $out"
        else
          throw "pi-assistant:\n  ${lib.concatStringsSep "\n  " problems}";
    };
}
