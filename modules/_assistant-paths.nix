{
  profile = "/nix/var/nix/profiles/per-user/pi-assistant/application";
  stateOf = name: "/var/lib/pi-assistant-${name}";
  notebookDir = "/var/lib/pi-household-notebook";
  tsgoState = "/var/lib/assistant-tsgo";
  # Atlas, the planning module (assistant core ADR 0017/0018): one shared
  # service for every person, so a shared project is one record for both.
  atlasState = "/var/lib/atlas";
}
