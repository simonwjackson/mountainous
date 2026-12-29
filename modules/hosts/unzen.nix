# Intel i7-9700K / ASRock Z390 Phantom Gaming-ITX/ac headless server.
# Disko prepares the initial NVMe pool; applying it to hardware is destructive.
{ inputs, ... }:
{
  # Unzen builds nothing (modules/fleet/builds/no-builds.nix, layer send-builds): it is no
  # fleet builder. Its host key stays its identity as a build client.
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
      # The household's passwords (modules/vault).
      "vault"
      # A Pyxis core with peer federation on (modules/service-apps/pyxis.nix).
      "pyxis"
      "pyxis-sonos"
      "pyxis-mcp"
      "ossicle"
      "youtube"
      "valhalla-routing"
      "storage-alerts-media"
      # The pool's backups on two USB disks (modules/storage/backup/pool-backup.nix).
      "pool-backup"
      # Every build goes to the fleet's builders (modules/fleet/builds/no-builds.nix).
      "send-builds"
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
        # Off since 2026-12-28 (Simon; Ossicle "for the time being"). Account and
        # data stay; delete an app's line to bring it back
        # (docs/operations/apps-off.md). Pyxis imports from /var/lib/ossicle.
        mountainous.serviceApps.ossicle.enable = false;
        mountainous.serviceApps.youtube.enable = false;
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
        # What cannot be downloaded again, whole, on each of two USB disks:
        # `twoCopies` above, and the rescued data and chats of zao.
        # docs/operations/pool-backup.md says what stays out, and why.
        mountainous.features.pool-backup = {
          pool = { inherit (config.mountainous.features.towada) mountPoint uuid; };
          poolDisks =
            let
              inherit (config.mountainous.features.towada) idPrefix idSuffix fast;
            in
            map (serial: "/dev/disk/by-id/${idPrefix}${serial}${idSuffix}") (lib.attrValues towadaMembers)
            ++ [ fast.path ];
          sources = [
            "photos"
            "backups"
            "books"
            "comics"
            "code"
            "knowledge"
            "PLEASE-SORT-SOON"
            "zao-rescue-20261224"
            "zao-chats"
            "zao-copy"
            # The proven copy of zao, in locked packs with their lists.
            "zao-lean-20261228"
            "gaming/profiles"
            "gaming/profiles-backup-20251219.tar.gz"
            "gaming/devices"
            ".resession.json"
            # Files saved from the old hdd_00 file system. The backup disks carry
            # that name, so formatting them ends any second try. Without the raw
            # scan, which the sorted files come from.
            "recovery"
          ];
          exclude = [ "recovery/hdd_00-sdg1" ];
          idPrefix = "ata-WDC_WD40NDZW-11BCSS0_";
          bytes = 4000752599040;
          disks = {
            c6e9 = {
              serial = "WD-WXB2D910C6E9";
              uuid = "2a011a06-87bd-4e46-b4b4-39678039fd2a";
              checkDay = "Sat";
            };
            cuv9 = {
              serial = "WD-WXB2D91HCUV9";
              uuid = "299b8f59-77c3-4f49-90eb-ae803cd8d587";
              checkDay = "Tue";
            };
          };
          passphraseFile = config.sops.secrets.pool-backup-passphrase.path;
        };
        sops.secrets.pool-backup-passphrase = {
          sopsFile = ../../secrets/hosts/unzen.yaml;
          mode = "0400";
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
        # The Forgerie GitHub Actions runner moved to Aka (modules/hosts/aka.nix).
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
        mountainous.features.media-reliability.subscriberTokenFile =
          config.sops.secrets.media-subscriber-token.path;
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
