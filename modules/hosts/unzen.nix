# Intel i7-9700K / ASRock Z390 Phantom Gaming-ITX/ac headless server.
# Disko prepares the initial NVMe pool; applying it to hardware is destructive.
{ inputs, ... }:
let
  hostKey = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIEq/+tNqmJWnfSkPafwIgQP8JWLhmRERvsPuiKzMRTPT";
in
{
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
    inherit hostKey;
  };
  fleet.hostKeys.unzen = hostKey;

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
      # A Pyxis core with peer federation on (modules/service-apps/pyxis.nix).
      "pyxis"
      "pyxis-sonos"
      "pyxis-mcp"
      "ossicle"
      "youtube"
      "valhalla-routing"
      "storage-alerts-media"
    ];

    module =
      {
        config,
        lib,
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
        # Only the home core may drive Sonos (Pyxis D65).
        mountainous.serviceApps.pyxis.environment.PYXIS_LAN_BASE_URL = "http://192.168.1.114:9000";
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
        # Tile writes on Towada stalled media-storage-health for over 20s.
        # Keep them on root unless rebuilds fit that deadline on the pool.
        mountainous.features.valhalla = {
          enable = true;
          dataDir = "/var/lib/valhalla";
          avoidMounts = [ "/srv/lakes/towada" ];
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
        mountainous.features.storage-alerts.profile = "unzen";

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
