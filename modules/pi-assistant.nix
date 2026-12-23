# A household's personal assistants: one Pi assistant per person, each as its
# own Unix user with its own conversations, memory, and files, a shared
# Household assistant, and one tailnet name in front of them all:
# https://assistant.<tailnet>.
#
# The operating system keeps the people apart, not a prompt. Every instance
# runs as its own user and its state directory is 0700, so one person's
# assistant cannot read the other's conversations, memory, or files. The
# Household instance never reads a personal one either. The only shared path
# is the notebook directory, 3770 for the `household` group, which every
# instance writes and only a person's own confirmation fills. The sticky bit
# keeps each instance's file its own: no one can delete or rename another's.
#
# Host-owned units and storage; the application is deployed separately, like
# CLIProxyAPI. scripts/pi-assistant-deploy builds the core, the web app, and
# the tailnet node from their own repositories, copies the closure here, and
# points ${profile} at it. Units do not start until that profile exists.
{ self, ... }:
{
  nixos.modules.pi-assistant =
    {
      config,
      lib,
      pkgs,
      ...
    }:
    let
      cfg = config.mountainous.features.pi-assistant;
      # Every instance gets the feature's shared skills; its own entry of the
      # same name wins.
      withShared = instance: instance // { skills = cfg.sharedSkills // (instance.skills or { }); };
      instances = lib.mapAttrs (name: ports: withShared (ports // { person = name; })) cfg.people // {
        household = withShared (
          cfg.household
          // {
            person = null;
          }
        );
      };

      appsOf = name: instances.${name}.apps or { };
      # An app that is off keeps its options, state and secrets; it only has
      # no running unit, no place in mcp-apps.json and no startup wait.
      enabledAppsOf = name: lib.filterAttrs (_: spec: spec.enable) (appsOf name);

      inherit
        (import ./_assistant-preparation.nix {
          inherit
            cfg
            lib
            pkgs
            instances
            enabledAppsOf
            ;
        })
        prepare
        mcpServersOf
        ;
    in
    {
      options.mountainous.features.pi-assistant = import ./_assistant-options.nix { inherit lib pkgs; };
      config = lib.mkIf (cfg.people != { }) (
        lib.mkMerge [
          (import ./_assistant-state.nix {
            inherit
              cfg
              lib
              instances
              appsOf
              ;
          })
          {
            systemd.services = import ./_assistant-runtimes.nix {
              inherit
                cfg
                config
                lib
                pkgs
                instances
                appsOf
                enabledAppsOf
                prepare
                self
                ;
            };
            mountainous.features.pi-assistant.mcpServers = lib.mapAttrs (name: _: mcpServersOf name) instances;
            mountainous.features.pi-assistant.installedSkills = lib.mapAttrs (
              _: instance: instance.skills
            ) instances;
            assertions = [
              {
                assertion = !(cfg.people ? household);
                message = "pi-assistant: \"household\" is the shared instance, not a person.";
              }
              {
                assertion =
                  let
                    ports = lib.concatMap (
                      instance:
                      [
                        instance.voicePort
                        instance.webPort
                      ]
                      ++ map (app: app.port) (lib.attrValues (instance.apps or { }))
                    ) (lib.attrValues instances);
                  in
                  lib.length (lib.unique ports) == lib.length ports;
                message = "pi-assistant: two instances share a port.";
              }
              {
                assertion =
                  let
                    lanes = [
                      "background"
                      "chat"
                      "creative"
                      "mechanical"
                    ];
                  in
                  lib.attrNames cfg.lanes == lanes && lib.attrNames cfg.laneFallbacks == lanes;
                message = "pi-assistant: lanes and laneFallbacks must each name chat, creative, mechanical, and background.";
              }
            ];
          }
        ]
      );
    };
}
