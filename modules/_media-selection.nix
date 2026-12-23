# Placement owns staging even when the selected downloader changes. Selection
# controls units, not the lifetime of their shares or saved identities.
{ config, lib }:
let
  cfg = config.mountainous.features.media-applications;
  arr = [
    "sonarr"
    "radarr"
  ];
  local = name: cfg.placement.${name} == config.networking.hostName;
  active =
    name:
    local name
    && (!(lib.elem name arr) || cfg.library != "scryer")
    && (name != "scryer" || cfg.library != "arr")
    && (name != "nzbget" || cfg.usenet != "nzbfast")
    && (name != "nzbfast" || cfg.usenet != "nzbget");
  apps = arr ++ [
    "scryer"
    "prowlarr"
    "nzbget"
    "nzbfast"
    "transmission"
  ];
in
{
  inherit apps local active;
  libraryConsumers = arr ++ lib.optional (cfg.library != "arr") "scryer";
  vpnApps = [
    "nzbfast"
    "nzbget"
    "transmission"
    "prowlarr"
  ];
  # NZBFAST's dashboard can be public. Never redirect the usenet identity
  # to it (docs/media-nzbfast.md). Scryer publication is a separate gate.
  published = lib.filter (
    name: name != "nzbfast" && active name && (name != "scryer" || cfg.scryerTailnet)
  ) apps;
}
