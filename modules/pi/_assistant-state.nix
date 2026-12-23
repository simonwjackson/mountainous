{
  cfg,
  lib,
  instances,
  appsOf,
}:
let
  inherit (import ./_assistant-paths.nix)
    stateOf
    notebookDir
    tsgoState
    atlasState
    ;
in
{
  # The deploy script sets this profile; units wait for it. Each unit's
  # WorkingDirectory is its workspace, which a new, empty home lacks:
  # systemd changes into it before ExecStartPre can create it.
  systemd.tmpfiles.rules = [
    "d /nix/var/nix/profiles/per-user/pi-assistant 0755 root root -"
  ]
  ++ lib.mapAttrsToList (
    name: _: "d ${stateOf name}/workspace 0700 pi-${name} pi-${name} -"
  ) instances
  # Each app's data directory, inside its person's persisted state.
  ++ lib.concatLists (
    lib.mapAttrsToList (
      name: _:
      # The parent first: tmpfiles refuses a root-owned step under the
      # person's own directory ("unsafe path transition").
      lib.optional (appsOf name != { }) "d ${stateOf name}/apps 0700 pi-${name} pi-${name} -"
      ++ lib.mapAttrsToList (app: _: "d ${stateOf name}/apps/${app} 0700 pi-${name} pi-${name} -") (
        appsOf name
      )
    ) instances
  );

  users.groups = {
    household = { };
    assistant-tsgo = { };
  }
  // lib.optionalAttrs (cfg.atlas != null) { pi-atlas = { }; }
  // lib.mapAttrs' (name: _: lib.nameValuePair "pi-${name}" { }) instances;
  users.users = {
    assistant-tsgo = {
      isSystemUser = true;
      group = "assistant-tsgo";
      home = tsgoState;
    };
  }
  // lib.optionalAttrs (cfg.atlas != null) {
    pi-atlas = {
      isSystemUser = true;
      group = "pi-atlas";
      home = atlasState;
      description = "Atlas, the shared planning module";
    };
  }
  // lib.mapAttrs' (
    name: _:
    lib.nameValuePair "pi-${name}" {
      isSystemUser = true;
      group = "pi-${name}";
      extraGroups = [ "household" ];
      home = stateOf name;
      description = "Pi assistant for ${name}";
    }
  ) instances;

  # Root is tmpfs. Conversations, memory, and the tailnet identity live
  # on the persistent volume.
  environment.persistence."/tundra/permafrost".directories =
    lib.mapAttrsToList (name: _: {
      directory = stateOf name;
      user = "pi-${name}";
      group = "pi-${name}";
      mode = "0700";
    }) instances
    ++ [
      {
        directory = notebookDir;
        user = "root";
        group = "household";
        mode = "3770";
      }
      {
        directory = tsgoState;
        user = "assistant-tsgo";
        group = "assistant-tsgo";
        mode = "0700";
      }
    ]
    ++ lib.optional (cfg.atlas != null) {
      directory = atlasState;
      user = "pi-atlas";
      group = "pi-atlas";
      mode = "0700";
    };
}
