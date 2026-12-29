# zao's two WD Blue SN570 (2 TB each) as one bcachefs pool, and an ESP on each. Installing it erases both drives.
#
# Copies: the pool keeps two of everything, one on each SSD, and two of its own metadata. Only the folders that
# mountainous.poolCopies.one names (modules/hosts/zao.nix) keep one. So a folder that nobody thought of has two.
#
# One dead SSD: zao starts by itself from the other one. mount.bcachefs waits 20 s for the missing member, twice, then goes on.
# It has to be degraded=very. degraded=yes, which Unzen has, refuses a pool in which any file had its only copy on the
# missing SSD, and here such files exist on purpose. What had two copies is all there. What had one is gone, all but the
# smallest files: bcachefs spreads the pieces of a file over both SSDs, so for these folders the pool is what RAID0 was.
# checks.zao-storage proves all of it, and docs/operations/zao.md has the hand work.
{ lib, ... }:
let
  member = device: label: bootMount: {
    inherit device;
    type = "disk";
    content = {
      type = "gpt";
      partitions = {
        ESP = {
          # Room for ten generations: a kernel and an initrd each, unless two share them.
          size = "2G";
          type = "EF00";
          priority = 1;
          content = {
            type = "filesystem";
            format = "vfat";
            mountpoint = bootMount;
            # An ESP that is gone must not hold up the start from the other SSD.
            mountOptions = [
              "umask=0077"
              "nofail"
            ];
          };
        };
        pool = {
          size = "100%";
          priority = 2;
          content = {
            type = "bcachefs";
            filesystem = "zao";
            inherit label;
          };
        };
      };
    };
  };
  subvolume = mountpoint: {
    inherit mountpoint;
    mountOptions = [
      "noatime"
      "degraded=very"
      # Each mount waits by itself, and the root a second time when systemd mounts it again as the fstab says. An SSD on
      # the board is there within seconds. With 60 s for every one, a start from one SSD took more than four minutes.
      "missing_dev_timeout=${if mountpoint == "/" then "20" else "1"}"
    ];
  };
in
{
  boot.loader = {
    systemd-boot.enable = false;
    # Each ESP gets EFI/BOOT/BOOTX64.EFI, which the firmware finds without an entry of its own.
    efi.canTouchEfiVariables = false;
    grub = {
      enable = true;
      efiSupport = true;
      efiInstallAsRemovable = true;
      # GRUB reads the FAT partitions only, never the pool.
      copyKernels = true;
      # Each has its own kernel with the bcachefs and NVIDIA modules built for it.
      configurationLimit = 10;
      devices = lib.mkForce [ ];
      mirroredBoots = [
        {
          path = "/boot";
          devices = [ "nodev" ];
        }
        {
          path = "/boot-secondary";
          devices = [ "nodev" ];
        }
      ];
    };
  };
  # Korri turns systemd in the initrd off. The start from a pool with a missing SSD is proven with it only, and NixOS drops
  # the other kind.
  boot.initrd.systemd.enable = true;

  # Reads everything once a month, and mends a bad copy from the good one.
  services.bcachefs.autoScrub = {
    enable = true;
    fileSystems = [ "/" ];
    interval = "monthly";
  };

  disko.devices = {
    disk = {
      zao-725 = member "/dev/disk/by-id/nvme-WD_Blue_SN570_2TB_22343V800725" "ssd.725" "/boot";
      zao-890 = member "/dev/disk/by-id/nvme-WD_Blue_SN570_2TB_22343V800890" "ssd.890" "/boot-secondary";
    };
    bcachefs_filesystems.zao = {
      type = "bcachefs_filesystem";
      passwordFile = null;
      extraFormatArgs = [
        "--data_replicas=2"
        "--metadata_replicas=2"
      ];
      # No subvolume has a size of its own. Korri's three are apart because a snapshot takes one whole subvolume
      # (modules/storage/backup/korri-saves.nix).
      subvolumes = {
        "subvolumes/root" = subvolume "/";
        "subvolumes/nix" = subvolume "/nix";
        "subvolumes/home" = subvolume "/home";
        "subvolumes/korri" = subvolume "/var/lib/korri";
        "subvolumes/korrid" = subvolume "/var/lib/korrid";
        "subvolumes/korri-home" = subvolume "/home/korri";
      };
    };
  };
}
