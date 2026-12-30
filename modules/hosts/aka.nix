# AMD Ryzen tower with a Radeon RX 7900 (Navi 31) and no monitor: a Korri
# streaming source and a fleet builder. In-place port from `unified`.
#
# Do not add the shared `disk` layer, disko, or an installer to this host.
# The two NVMe drives hold a btrfs RAID0 with live data; the mounts below
# describe it as it is. An assertion keeps disko out.
{ inputs, config, ... }:
let
  # Builds at once on aka, from the federation (cpus / 4, each with up to 4 cores).
  fleetJobs = config.fleet.builders.aka.maxJobs;
  hostKey = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAII39/0ibgjRrTpAHgDu2oBDUPwEC/7mBwey3Km7ZNR5z";
in
{
  fleet.builders.aka = {
    cpus = 12;
    speedFactor = 4;
    features = [
      "big-parallel"
      "benchmark"
      "kvm"
      "nixos-test"
    ];
    # The fleet's ARM builds, under QEMU, behind its x86 work: fewer slots
    # than the native builds have, and idle CPU priority as all builds here.
    emulates.aarch64-linux.maxJobs = 2;
    resultsKey = "aka-results-1:pcccvWFyBfN+wI8HXZf2dmGgbj5CL9px4QE4Yekfqhw=";
    inherit hostKey;
    # Room for a stream and its game before builds.
    memoryHigh = "50%";
    memoryMax = "60%";
  };
  fleet.hostKeys.aka = hostKey;

  nixos.hosts.aka = {
    system = "x86_64-linux";
    # modules/devices/korri/korri.nix: the Korri product needs Korri's own nixpkgs.
    nixpkgs = inputs.korri.inputs.nixpkgs;
    layers = [
      "server"
      "launch"
      "launch-behind-services"
      # Only Korri's server part: other devices bring the UI (korri ADR 0051).
      "korri-server"
      "korri-pc"
      "navi31-firmware"
      # Keeps the encrypted backups of Yari's Matrix server.
      "matrix-backup-store"
      # And those of what Yari's services keep.
      "state-backup-store"
      # And those of the texts on the phone.
      "texts-backup-store"
      # And the daily copy of Fuji's /home, with the chats.
      "home-copy-store"
      "commits-store"
      # The household's passwords (modules/vault), here while Unzen is away, and
      # a copy of their encrypted backups.
      "tailnet-names"
      "vault"
      "vault-pull"
      # The vault with stand-ins, tried with made-up logins.
      "vault-test"
      # Looks once a day whether alarms arrive without Rakku.
      "alarm-relay-look"
      # Tells Simon when Forgerie on Fuji is off.
      "forgerie-alarm"
      # Tells Simon 14 days before the Tailscale key of a node in use ends.
      "tailnet-key-ends"
    ];

    module =
      {
        config,
        lib,
        options,
        pkgs,
        ...
      }:
      let
        root = "/dev/disk/by-partlabel/disk-nvme1-root";
        btrfs = subvol: {
          device = root;
          fsType = "btrfs";
          options = [
            "compress=zstd"
            "noatime"
            "space_cache=v2"
            "subvol=${subvol}"
          ];
        };
      in
      {
        mountainous.features.state-backup-store = {
          client = "yari";
          hours = 13;
        };

        # The live layout, with the device names of the running fstab so a
        # switch does not remount anything. `@persist` and `@games` are empty
        # and stay on disk unmounted.
        fileSystems = {
          "/" = btrfs "@";
          "/nix" = btrfs "@nix";
          "/home" = btrfs "@home";
          "/.snapshots" = btrfs "@snapshots";
          "/boot" = {
            device = "/dev/disk/by-partlabel/disk-nvme0-ESP";
            fsType = "vfat";
            options = [ "umask=0077" ];
          };
        };
        # Plain swap. Aka does not hibernate (the server layer turns sleep off).
        swapDevices = [ { device = "/dev/disk/by-partlabel/disk-nvme0-swap"; } ];

        # The second NVMe carries a spare ESP. Copy /boot to it after each
        # install, as a backup of the boot files only. Root is RAID0 across
        # both drives, so losing either drive still loses the system.
        # Every command has a store path: nixos-rebuild runs the switch in a
        # systemd-run unit whose PATH has no coreutils, and a bare mkdir
        # failed the bootloader install there on 2026-11-09.
        boot.loader.systemd-boot.extraInstallCommands = ''
          ${pkgs.coreutils}/bin/mkdir -p /boot/efi-backup
          if ! ${pkgs.util-linux}/bin/mountpoint -q /boot/efi-backup; then
            ${pkgs.util-linux}/bin/mount /dev/disk/by-partlabel/disk-nvme1-ESP /boot/efi-backup || true
          fi
          # Copy only onto a mounted ESP. Without the mount, rsync would copy
          # /boot into itself and fill it.
          if ${pkgs.util-linux}/bin/mountpoint -q /boot/efi-backup; then
            ${pkgs.rsync}/bin/rsync -a --delete-before --exclude='/efi-backup' /boot/ /boot/efi-backup/
            ${pkgs.util-linux}/bin/umount /boot/efi-backup || true
          else
            echo "efi-backup: spare ESP not mounted; skipped the copy" >&2
          fi
        '';

        boot.initrd.kernelModules = [ "amdgpu" ];
        boot.kernelModules = [ "kvm-amd" ];
        hardware.cpu.amd.updateMicrocode = true;
        # Wake from off over the wired Intel I225-V.
        networking.interfaces.eno1.wakeOnLan.enable = true;

        # Korri hardware facts. There is no monitor, but an HDMI dummy plug
        # (EDID 'FH-HD4K') sits in the RX 7900's HDMI-A-1. Korri accepts
        # Sunshine's virtual input only on the DRM backend, so the compositor
        # drives that plug. The board also has a Raphael iGPU (PCI 0f:00.0);
        # the RX 7900 is 03:00.0. Card numbers follow probe order, so name
        # the GPU by PCI path.
        services.korriProduct.usbGadget = {
          name = "aka";
          product = "Aka NixOS";
        };
        services.korriLinuxHost.compositor = {
          backend = "drm";
          drmDevice = "/dev/dri/by-path/pci-0000:03:00.0-card";
          renderDevice = "/dev/dri/by-path/pci-0000:03:00.0-render";
          mainDisplay = "HDMI-A-1";
          displays = [
            {
              name = "HDMI-A-1";
              mode = "1920x1080@60Hz";
              x = 0;
              y = 0;
              touch = null;
              # Nobody watches the dummy plug; it exists for Sunshine's
              # capture, so Korri must never idle it off.
              unwatched = true;
            }
          ];
        };

        # Hookshot's game runner, as the korri account, shares game memory
        # with the GPU through /dev/udmabuf. Without read/write there the
        # game runs at 16-20 fps instead of about 40. systemd gives the node
        # to root:kvm 0660, and libcamera's uaccess tag reaches seat sessions
        # only, which a service account never has. The kvm group would also
        # open /dev/kvm, so grant this one account an ACL on this one node.
        # udev resets the node's permissions on each event and then runs
        # RUN, so the ACL returns after every add and every re-trigger.
        services.udev.extraRules = ''
          ACTION!="remove", SUBSYSTEM=="misc", KERNEL=="udmabuf", RUN+="${pkgs.acl}/bin/setfacl -m u:${config.users.users.korri.name}:rw /dev/%k"
        '';

        # Korri's device-cache policy forces max-jobs to 0, meant for handheld
        # devices. Aka is a fleet builder (fleet.builders.aka above), so it must
        # build what it is sent. Priority 49 beats that module's mkForce (50).
        # It uses the federation's job count, not "auto": auto with cores = 4
        # allowed 48 build threads on 12 and stalled GPU test runs.
        # Remove this exception when device-cache leaves max-jobs to builders.
        # Its forwarding stays off (builders = "", distributedBuilds = false).
        nix.settings.max-jobs = lib.mkOverride 49 fleetJobs;

        # Gaming belongs to Korri, Steam included: @korri:steam runs on x86_64
        # since korri-os/plugins 207796f, with the library in the person's
        # Korri Steam home.

        mountainous.launch.builds = true;
        # What it is there for: builds, the vault, games, and what it built for the others.
        mountainous.switch = {
          units = [
            "launch-cap.service"
            "nix-daemon.socket"
            "vaultwarden.service"
            "tsnet-proxy-vault.service"
            "korrid.service"
            "simon:forgerie-launch.service"
          ];
          answers = [ "tcp:5097" ];
        };

        # A copy of the system that Yari had before the handoff of the assistants: its pinned rollback needs exactly this one, and
        # no cache has it. A root only holds what is in the store, it copies nothing (docs/operations/openclaw-yari.md).
        systemd.tmpfiles.rules = [
          "L+ /nix/var/nix/gcroots/openclaw-before-in-place-handoff - - - - /nix/store/kd7ywni4svbyiyvsw7jwcx9y6lvykbwk-nixos-system-yari-26.11.20260923.4975466"
        ];

        # Nobody works at this machine, so it carries no coding agent and
        # needs no AI gateway key.
        mountainous.appProfiles.pi.enable = false;

        # No GitHub Actions runner since 2026-12-29. It served one manual pilot
        # workflow of the first Forgerie, and GitHub refuses its version. The module
        # (modules/fleet/github-actions) and the App's encrypted key stay; to bring it
        # back, revert this commit and take the newest github-runner.

        # The machine was installed at 24.11. Korri's product sets 25.11.
        system.stateVersion = lib.mkForce "24.11";

        assertions = [
          {
            assertion = !(options ? disko);
            message = "aka: disko must never manage these disks. Remove it.";
          }
          {
            assertion = !config.systemd.targets.hibernate.enable && !config.systemd.targets.sleep.enable;
            message = "aka must not sleep or hibernate.";
          }
          {
            assertion = config.users.users.simon.uid == 1000 && !(config.users.users ? simonwjackson);
            message = "aka: simon is the only human account, with the old account's UID 1000.";
          }
        ];
      };
  };
}
