# Intel i7-9700K / ASRock Z390 Phantom Gaming-ITX/ac headless server.
# Disko prepares the initial NVMe pool; applying it to hardware is destructive.
{ inputs, self, ... }:
{
  perSystem =
    { pkgs, lib, ... }:
    {
      checks = lib.optionalAttrs pkgs.stdenv.hostPlatform.isx86_64 {
        unzen-storage = import ../../tests/unzen-storage.nix {
          inherit pkgs;
          diskoLib = inputs.disko.lib;
        };
        unzen-boot =
          let
            c = self.nixosConfigurations.unzen.config;
            nfs = self.nixosConfigurations.unzen.extendModules {
              modules = [ { mountainous.features.towada.enable = lib.mkForce false; } ];
            };
          in
          # The KIOXIA was removed; only the WD ESP may be a boot target.
          assert c.fileSystems."/boot".device == "/dev/disk/by-partlabel/disk-unzen-sn770-ESP";
          assert !(c.fileSystems ? "/boot-secondary");
          assert map (m: m.path) c.boot.loader.grub.mirroredBoots == [ "/boot" ];
          # The NFS library mount (used only without the enclosure) waits for
          # Tailscale; the Towada pool never blocks boot.
          assert builtins.elem "x-systemd.requires=tailscale-online.target"
            nfs.config.fileSystems."/net/mountainous/zao/media".options;
          assert lib.all (o: builtins.elem o c.fileSystems."/srv/lakes/towada".options) [
            "noauto"
            "nofail"
          ];
          assert !c.fileSystems."/srv/lakes/towada".neededForBoot;
          assert lib.hasSuffix "/bin/tailscale wait"
            c.systemd.services.tailscale-wait-online.serviceConfig.ExecStart;
          pkgs.runCommand "unzen-boot" { } "touch $out";
        # With the enclosure attached, the media health read must name only
        # real mount points (a folder inside the pool fails every read).
        unzen-towada-health =
          let
            moved = self.nixosConfigurations.unzen.extendModules {
              modules = [ { mountainous.features.towada.enable = true; } ];
            };
            health = lib.findFirst (
              p: (p.name or "") == "media-storage-health"
            ) null moved.config.environment.systemPackages;
          in
          assert health != null;
          assert
            lib.hasInfix "bcachefs scrub" (
              moved.config.systemd.services."bcachefs-scrub-srv-lakes-towada".script or ""
            )
            || moved.config.systemd.services."bcachefs-scrub-srv-lakes-towada".serviceConfig ? ExecStart;
          assert moved.config.systemd.timers ? "bcachefs-scrub-srv-lakes-towada";
          assert builtins.elem "/" moved.config.services.bcachefs.autoScrub.fileSystems;
          assert lib.hasInfix " /srv/lakes/towada " (health.text + " ");
          assert !(lib.hasInfix "/srv/lakes/towada/media" health.text);
          pkgs.runCommand "unzen-towada-health" { } "touch $out";
        # Pyxis finds Sonos speakers by mDNS through avahi-browse; Avahi only
        # browses, on the LAN only.
        unzen-sonos-mdns =
          let
            c = self.nixosConfigurations.unzen.config;
            avahi = c.services.avahi;
          in
          assert avahi.enable;
          assert avahi.allowInterfaces == [ "bond0" ];
          assert avahi.openFirewall;
          assert !avahi.publish.enable;
          assert !avahi.nssmdns4;
          assert builtins.elem 5353 c.networking.firewall.allowedUDPPorts;
          assert builtins.elem pkgs.avahi c.systemd.services.pyxis.path;
          # Only Pyxis gets avahi-browse.
          assert !(builtins.elem pkgs.avahi c.systemd.services.ossicle.path);
          assert lib.hasInfix (builtins.unsafeDiscardStringContext "${pkgs.avahi}/bin") (
            builtins.unsafeDiscardStringContext c.systemd.services.pyxis.environment.PATH
          );
          pkgs.runCommand "unzen-sonos-mdns" { } "touch $out";
      };
    };

  # The fleet's main x86 builder: 62 GiB and mostly idle. Builds stay
  # below 70% of memory and at idle priority behind media and storage.
  fleet.builders.unzen = {
    cpus = 8;
    speedFactor = 4;
    features = [
      "big-parallel"
      "benchmark"
      "kvm"
      "nixos-test"
    ];
    hostKey = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIEq/+tNqmJWnfSkPafwIgQP8JWLhmRERvsPuiKzMRTPT";
  };
  fleet.hostKeys.unzen = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIEq/+tNqmJWnfSkPafwIgQP8JWLhmRERvsPuiKzMRTPT";

  nixos.hosts.unzen = {
    system = "x86_64-linux";
    layers = [
      "server"
      "media-applications"
      "media-scryer"
      "media-pipeline"
      "media-reliability"
      "media-runtime"
      "media-identities"
      "media-placement-unzen"
      "media-jellyfin"
      "towada"
      "tailnet-names"
      "valhalla"
      "traccar"
      # A Pyxis core with peer federation on (modules/pyxis.nix).
      "pyxis"
    ];

    module =
      {
        config,
        lib,
        pkgs,
        ...
      }:
      let
        towadaHere = config.mountainous.features.towada.enable;
        # Every Towada disk is a bcachefs member; no XFS disk remains.
        towadaMembers = {
          "00" = "7SGKDA3C";
          "01" = "VRJVWS3K";
          "02" = "VGH3KRAG";
          "03" = "VGH13XMG";
          "04" = "WD-CA081PBK";
        };
        towadaLegacy = { };
      in
      {
        imports = [
          inputs.disko.nixosModules.disko
          ../../disks/unzen.nix
        ];
        # The Pyxis core shared with asama is the `pyxis` layer
        # (modules/pyxis.nix): port, state, schedule, federation. Here only
        # what unzen alone has: the `pyxis` tailnet name the players use,
        # Vela's origin, and the Sonos speakers. Unzen keeps every copy
        # (no media limit): it holds the originals and the Soulseek budget.
        mountainous.serviceApps.pyxis = {
          serverArgs = [
            "--state-dir"
            "/var/lib/pyxis/data"
          ];
          sidecarArgs = [
            "--name"
            "pyxis"
            "--upstream"
            "http://127.0.0.1:4488"
            "--state"
            "/var/lib/pyxis/state/tsnet"
          ];
          environment = {
            PYXIS_ALLOWED_ORIGINS = "https://vela.hummingbird-lake.ts.net";
            # The API URL this core advertises to the account's clients
            # (Pyxis D151): its tailnet name, so any player can reach it.
            PYXIS_API_URL = "https://pyxis.hummingbird-lake.ts.net";
            # This core owns the Sonos speakers: a core drives an output only
            # with a LAN stream set (Pyxis D65, D150). The port alone: the core
            # binds 0.0.0.0 and puts its address on the route to each speaker
            # in the stream URL, so a new DHCP lease needs no change here.
            # checks.pyxis allows it on one host only.
            PYXIS_LAN_STREAM_PORT = "9000";
          };
        };
        # Sonos fetches media from this LAN-only listener, not the RPC backend.
        networking.firewall.interfaces.bond0.allowedTCPPorts = [ 9000 ];
        # The Sonos speakers do not answer SSDP M-SEARCH, but they answer mDNS.
        # Pyxis's Sonos plugin runs `avahi-browse _sonos._tcp`, which needs the
        # daemon and the binary on the unit's PATH. Avahi only browses: it
        # publishes nothing and listens only on the LAN, not on tailscale0 or
        # the VPN veth.
        services.avahi = {
          enable = true;
          allowInterfaces = [ "bond0" ];
          openFirewall = true;
          nssmdns4 = false;
          publish.enable = false;
        };
        systemd.services.pyxis.path = [ pkgs.avahi ];
        # The Pyxis MCP server (pyxis clients/mcp). It holds no secrets: each agent sends its own
        # Pyxis API token, which the server forwards to Pyxis on loopback. The tailnet only
        # carries traffic. It ships in the Pyxis flake, so it moves with the pyxis lock.
        mountainous.serviceApps.pyxis-mcp = {
          package = system: inputs.pyxis.packages.${system}.pyxis-mcp-app;
          server = "pyxis-mcp";
          port = 4489;
          serverArgs = [ ];
          sidecarArgs = [
            "--name"
            "pyxis-mcp"
            "--upstream"
            "http://127.0.0.1:4489"
            "--state"
            "/var/lib/pyxis-mcp/state/tsnet"
          ];
          environment.PYXIS_BASE_URL = "http://127.0.0.1:4488";
          smokeCommand = "${pkgs.curl}/bin/curl -fsS --max-time 5 http://127.0.0.1:4489/healthz >/dev/null";
          checkCommand = ''test "$APP_VERSION" = 2.0.0'';
        };
        mountainous.serviceApps.ossicle = {
          port = 4388;
          serverArgs = [
            "--cache"
            "/var/lib/ossicle/data"
          ];
          sidecarArgs = [
            "--name"
            "podcasts"
            "--upstream"
            "http://127.0.0.1:4388"
            "--state"
            "/var/lib/ossicle/state/tsnet"
          ];
          environment = {
            OSSICLE_CACHE = "/var/lib/ossicle/data";
            OSSICLE_ALLOWED_ORIGINS = "https://vela.hummingbird-lake.ts.net";
          };
          schedule = "*-*-* 05:00:00 UTC";
          ytDlpSchedule = "*-*-* 03:30:00 America/Denver";
          smokeCommand = "${pkgs.curl}/bin/curl -fsS --max-time 5 http://127.0.0.1:4388/healthz >/dev/null";
          checkCommand = ''test "$($APP_PACKAGE/bin/ossicle-server --version)" = 'ossicle-server 0.1.0' '';
        };
        mountainous.serviceApps.youtube = {
          port = 4491;
          serverArgs = [ ];
          sidecarArgs = [
            "--name"
            "youtube"
            "--upstream"
            "http://127.0.0.1:4491"
            "--state"
            "/var/lib/youtube/state/tsnet"
          ];
          environment.YOUTUBE_STATE_DIR = "/var/lib/youtube/data";
          environment.YOUTUBE_YT_DLP_DATA_DIR = "/var/lib/youtube/data/yt-dlp-bin";
          secrets.youtube-env = ".config/youtube/env";
          schedule = "*-*-* 04:45:00 UTC";
          ytDlpSchedule = "*-*-* 04:15:00 America/Denver";
          smokeCommand = "${pkgs.curl}/bin/curl -fsS --max-time 5 http://127.0.0.1:4491/health >/dev/null";
          checkCommand = ''test "$($APP_PACKAGE/bin/youtube-server --version)" = 'youtube 0.1.0' '';
        };
        systemd.services.youtube.serviceConfig.EnvironmentFile = config.sops.secrets.youtube-env.path;
        # The enclosure is attached to Unzen. The library is the local pool.
        mountainous.features.towada = {
          enable = lib.mkDefault true;
          # The second WD SN770 (added 2026-10-22) takes new writes and caches
          # hot reads. The SN770 ending 678 holds Unzen's root and ESP.
          fast = {
            path = "/dev/disk/by-id/nvme-WD_BLACK_SN770_1TB_22135C800672";
            label = "nvme.sn770";
            # Joined with towada-convert add-fast on 2026-10-22.
            joined = true;
          };
          # Chosen ahead; towada-convert formats the pool with it.
          uuid = "5b6c01f6-935b-4f22-9667-e16689d76dcb";
          # Replaceable data (media, games, firmware, Takeout) keeps one copy.
          # What cannot be downloaded again keeps two, on different disks.
          twoCopies = [
            "photos"
            "backups"
            "sdc1_backup.tar.gz"
            "code"
            "gaming/profiles"
            "gaming/profiles-backup-20251219.tar.gz"
            "books"
            "comics"
            "knowledge"
            "PLEASE-SORT-SOON"
            "gaming/devices"
            "sdc_backup.img.gz"
            ".resession.json"
          ];
          members = towadaMembers;
          legacy = towadaLegacy;
        };
        mountainous.features.media-runtime = lib.mkIf towadaHere {
          libraryLocalRoot = "/srv/lakes/towada/media";
          libraryLocalMountPoint = "/srv/lakes/towada";
          # The copy stores files with Unzen's media group.
          libraryMediaGid = 390;
        };
        mountainous.features.media-jellyfin.enable = towadaHere;
        mountainous.features.media-jellyfin.custodyShows.enable = towadaHere;
        mountainous.features.media-jellyfin.historyWatch.enable = towadaHere;
        # Vela's routing server. The tiles live on the root NVMe pool (2 TB,
        # three devices), not Towada: the first build's writes stalled
        # media-storage-health past its 20 s deadline, and the guard stopped the
        # media consumers (2026-10-25).
        mountainous.features.valhalla = {
          enable = true;
          dataDir = "/var/lib/valhalla";
          avoidMounts = [ "/srv/lakes/towada" ];
          # Denver to Colorado Springs: a new US extract must route it.
          smokeRequest = {
            locations = [
              {
                lat = 39.7392;
                lon = -104.9903;
              }
              {
                lat = 38.8339;
                lon = -104.8214;
              }
            ];
            costing = "auto";
          };
          # A build that failed all its tries reaches the phone like a storage
          # alert, with the same publish-only token.
          alert = {
            notify = self.packages.${pkgs.stdenv.hostPlatform.system}.notify-sync;
            tokenFile = config.sops.secrets.storage-alerts-token.path;
            buttonTokenFile = config.sops.secrets.notify-button-token.path;
          };
        };
        # One LAN interface: the 2.5 GbE Realtek (enp62s0) carries traffic and
        # the onboard 1 GbE Intel (eno1) takes over if it fails.
        mountainous.features.lan-bond = {
          enable = true;
          primary = "enp62s0";
          backup = "eno1";
        };
        mountainous.features.cliproxyapi-updater.enable = true;
        # Live admission proved main-only routing before registering this host.
        mountainous.features.github-actions.enable = true;
        sops.secrets.github-actions-forgerie-app-key = {
          sopsFile = ../../secrets/hosts/unzen-github-actions.yaml;
          owner = "root";
          group = "root";
          mode = "0400";
          restartUnits = [ "github-runner-forgerie.service" ];
        };
        services.github-runners.forgerie.githubApp = {
          id = 5264213;
          login = "forgerie";
          privateKeyFile = config.sops.secrets.github-actions-forgerie-app-key.path;
        };
        nix.settings = {
          extra-substituters = [ "https://github.com/simonwjackson/nix-extras/releases/download/cache/" ];
          extra-trusted-public-keys = [ "nix-extras-ci-1:+Vcq7i6dPWOsOZjQwOduCEZOZZJznS/XfOcNUhFmg3Q=" ];
        };
        boot.supportedFilesystems = [ "bcachefs" ];

        # Storage failures reach the phone through the ntfy hub on Rakku.
        # The publish-only token lives in its own file (master + Unzen).
        sops.secrets.media-subscriber-token = {
          sopsFile = ../../secrets/hosts/unzen.yaml;
          mode = "0400";
        };
        mountainous.features.media-reliability.subscriberTokenFile = config.sops.secrets.media-subscriber-token.path;
        sops.secrets.storage-alerts-token = {
          sopsFile = ../../secrets/notify/storage-unzen.yaml;
          mode = "0400";
        };
        mountainous.features.storage-alerts = {
          enable = true;
          profile = "unzen";
          notify = self.packages.${pkgs.stdenv.hostPlatform.system}.notify-sync;
          tokenFile = config.sops.secrets.storage-alerts-token.path;
          buttonTokenFile = config.sops.secrets.notify-button-token.path;
          units = [
            "media-storage-ready.service"
            "media-storage-health.service"
            "media-storage-failed.service"
            "media-library-mover@.service"
            "bcachefs-scrub-root.service"
          ]
          ++ (
            if towadaHere then
              [
                "towada-admission.service"
                "srv-lakes-towada.mount"
                "bcachefs-scrub-srv-lakes-towada.service"
                "jellyfin.service"
              ]
            else
              [ "net-mountainous-zao-media.mount" ]
          )
          ++ [
            "srv-media\\x2dlibrary\\x2dview-movies.mount"
            "srv-media\\x2dlibrary\\x2dview-tv.mount"
            "srv-range-media-movies.mount"
            "srv-range-media-tv.mount"
          ];
        };

        # The KIOXIA (onboard.kioxia) failed repeatedly and left the pool on
        # 2026-10-15. disks/unzen.nix still records the original two-drive
        # install, which must never be rerun. The WD ESP is now the only boot
        # partition and mounts at /boot.
        fileSystems."/boot".device = lib.mkForce "/dev/disk/by-partlabel/disk-unzen-sn770-ESP";
        fileSystems."/boot-secondary".enable = false;
        boot.loader.grub.mirroredBoots = lib.mkForce [
          {
            path = "/boot";
            devices = [ "nodev" ];
          }
        ];

        # Do not import the shared btrfs disk layer. All OS/data subvolumes
        # share the unencrypted pool. Only the small ESPs have fixed sizes.

        # Both 95 W limits completed the staged CPU + read-only SSD test.
        # No voltage offsets, temperature targets, or turbo override are set.
        services.undervolt = {
          enable = true;
          # Required by the upstream options. These encode the existing
          # 27983872 / 2440 us sysfs windows, rather than selecting new ones.
          p1 = {
            limit = 95;
            window = 28;
          };
          p2 = {
            limit = 95;
            window = 0.00244;
          };
        };
      };
  };
}
