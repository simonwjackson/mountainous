# Pyxis core: the music service (github simonwjackson/pyxis), as a service
# app, with peer federation on. Every host in this layer runs one core of
# Simon's `default` account; the cores pair once (docs/operations/pyxis-federation/RUNBOOK.md)
# and then copy listens, library, sessions and permitted media to each other.
#
# Pyxis sources for every value below, at Pyxis 21a1a23d:
#   services/pyxis/src/federation/config.rs        PYXIS_FEDERATION*
#   services/pyxis/src/federation/media/config.rs  PYXIS_FEDERATION_MEDIA_*
#   docs/architecture/federation-authority.md      "Operating", "Placement"
#   work/items/active/20260821123211-pyxis-v2-rewrite/plan.md  D52, D80, D110-D114
#
# Network (D52). The iroh endpoint binds 0.0.0.0 on one fixed UDP port, and
# the firewall opens that port on tailscale0 only. Relay mode is `disabled`:
# both cores dial only direct addresses, and the tailnet carries them (with
# Tailscale's own DERP when there is no direct path). The n0 preset would
# publish the node's addresses to n0's DNS and route through n0's public
# relays; the tailnet already does that job. A bind to the Tailscale address
# itself was rejected: when tailscale0 is not up yet at start, the endpoint
# does not bind and federation stays off until the next restart, while
# serving goes on (services/pyxis/src/federation/network.rs `run`).
# iroh still advertises the LAN address of the host (netwatch lists every
# up interface); a peer that dials it is dropped by the firewall and uses the
# tailnet address instead.
#
# Pause. PYXIS_FEDERATION_PAUSE_FILE names a file: while it exists the core
# starts no sync round and no media pass and refuses incoming ones, but keeps
# serving and keeps capturing local edits (D80). `touch` it to stop
# federation traffic without a deploy; `rm` it to resume.
#
# Media placement (D110-D112) is a per-host choice: see `media` below and
# each host file. The reserve stays at Pyxis's default everywhere (the larger
# of 10 GiB and 5 % of the media filesystem, D111).
#
# Outputs (D65). A core can drive a Sonos speaker only with
# PYXIS_LAN_STREAM_PORT (or the older PYXIS_LAN_BASE_URL) set
# (services/pyxis/src/output_catalog.rs `LanUrlRequired`, D150), so the host
# that sets it owns the speakers.
# checks.pyxis keeps that to one host in the fleet.
{ self, ... }:
{
  perSystem =
    { pkgs, lib, ... }:
    let
      cores = lib.filterAttrs (
        _: system: (system.config.mountainous.serviceApps or { }) ? pyxis
      ) self.nixosConfigurations;
      problems = lib.concatLists (
        lib.mapAttrsToList (
          host: system:
          let
            c = system.config;
            cfg = c.mountainous.features.pyxis;
            env = c.mountainous.serviceApps.pyxis.environment;
            want = ok: msg: lib.optional (!ok) "${host}: ${msg}";
            udpElsewhere = lib.concatLists (
              lib.mapAttrsToList (
                name: interface: lib.optionals (name != "tailscale0") interface.allowedUDPPorts
              ) c.networking.firewall.interfaces
            );
          in
          want (env.PYXIS_FEDERATION or "" == "on") "federation is not on"
          ++ want (
            env.PYXIS_FEDERATION_BIND or "" == "0.0.0.0:${toString cfg.federation.port}"
          ) "the endpoint does not bind the declared port"
          ++ want (env.PYXIS_FEDERATION_RELAY or "" == "disabled") "the n0 relay is on"
          ++ want (builtins.elem cfg.federation.port
            c.networking.firewall.interfaces.tailscale0.allowedUDPPorts
          ) "the federation port is closed on tailscale0"
          ++ want (
            !(builtins.elem cfg.federation.port c.networking.firewall.allowedUDPPorts)
            && !(builtins.elem cfg.federation.port udpElsewhere)
          ) "the federation port is open beyond tailscale0"
          ++ want (env.PYXIS_STATE_DIR or "" == "/var/lib/pyxis/data") "state is not in /var/lib/pyxis/data"
          ++ want (
            !(env ? PYXIS_FEDERATION_MEDIA_RESERVE_BYTES) && !(env ? PYXIS_FEDERATION_MEDIA_RESERVE_PERCENT)
          ) "the media reserve is changed from Pyxis's default"
        ) cores
      );
      sonosOwners = lib.attrNames (
        lib.filterAttrs (
          _: system: system.config.mountainous.serviceApps.pyxis.environment ? PYXIS_LAN_STREAM_PORT || system.config.mountainous.serviceApps.pyxis.environment ? PYXIS_LAN_BASE_URL
        ) cores
      );
      all =
        problems
        ++ lib.optional (lib.length sonosOwners > 1) "more than one core can drive Sonos: ${lib.concatStringsSep ", " sonosOwners}"
        ++ lib.optional (lib.length (lib.attrNames cores) < 2) "fewer than two Pyxis cores";
    in
    {
      checks.pyxis =
        if all == [ ] then
          pkgs.runCommand "pyxis" { } ''
            echo 'cores: ${lib.concatStringsSep " " (lib.attrNames cores)}; sonos: ${lib.concatStringsSep " " sonosOwners}' > $out
          ''
        else
          throw "pyxis:\n  ${lib.concatStringsSep "\n  " all}";
    };

  nixos.modules.pyxis =
    {
      config,
      lib,
      pkgs,
      ...
    }:
    let
      cfg = config.mountainous.features.pyxis;
      onOff = value: if value then "on" else "off";
    in
    {
      options.mountainous.features.pyxis = {
        federation = {
          port = lib.mkOption {
            type = lib.types.port;
            default = 4490;
            description = "UDP port of the federation endpoint; open on tailscale0 only.";
          };
          pauseFile = lib.mkOption {
            type = lib.types.str;
            default = "/var/lib/pyxis/federation-paused";
            description = "While this file exists, federation pauses and the core keeps serving (Pyxis D80).";
          };
        };
        media = {
          holds = lib.mkOption {
            type = lib.types.bool;
            default = true;
            description = "Keep copies of other cores' permitted media (holdsMedia, Pyxis D110).";
          };
          serves = lib.mkOption {
            type = lib.types.bool;
            default = true;
            description = "Serve verified copies and originals to member cores (servesMedia, D110).";
          };
          streamsFromPeers = lib.mkOption {
            type = lib.types.bool;
            default = true;
            description = "Play from a member's copy when this core has none (streamsFromPeers, D113).";
          };
          limitBytes = lib.mkOption {
            type = lib.types.nullOr lib.types.ints.positive;
            default = null;
            description = "Hard limit on the bytes of copies this core keeps (D111). null: no limit, only the reserve.";
          };
        };
      };

      config = {
        mountainous.serviceApps.pyxis = {
          port = 4488;
          server = "pyxis";
          environment = {
            PYXIS_STATE_DIR = "/var/lib/pyxis/data";
            PYXIS_YT_DLP_DATA_DIR = "/var/lib/pyxis/data/yt-dlp";
            PYXIS_FEDERATION = "on";
            PYXIS_FEDERATION_BIND = "0.0.0.0:${toString cfg.federation.port}";
            PYXIS_FEDERATION_RELAY = "disabled";
            PYXIS_FEDERATION_PAUSE_FILE = cfg.federation.pauseFile;
            PYXIS_FEDERATION_MEDIA_HOLDS = onOff cfg.media.holds;
            PYXIS_FEDERATION_MEDIA_SERVES = onOff cfg.media.serves;
            PYXIS_FEDERATION_MEDIA_STREAMS_FROM_PEERS = onOff cfg.media.streamsFromPeers;
          }
          // lib.optionalAttrs (cfg.media.limitBytes != null) {
            PYXIS_FEDERATION_MEDIA_LIMIT_BYTES = toString cfg.media.limitBytes;
          };
          # The updater requires one schedule for every host of an app
          # (modules/service-apps/service-apps.nix); it builds and deploys both cores in one run.
          schedule = "*-*-* 05:15:00 UTC";
          ytDlpSchedule = lib.mkDefault "*-*-* 03:30:00 America/Denver";
          smokeCommand = "${pkgs.curl}/bin/curl -fsS --max-time 5 http://127.0.0.1:4488/healthz >/dev/null";
          checkCommand = ''test "$($APP_PACKAGE/bin/pyxis --version)" = 'pyxis 2.0.0' '';
        };
        networking.firewall.interfaces.tailscale0.allowedUDPPorts = [ cfg.federation.port ];
      };
    };
}
