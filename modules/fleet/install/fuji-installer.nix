# fuji's fresh install, from a small system that runs whole in RAM (docs/operations/fuji-fresh-install.md). It holds no secret.
#
# At the start it mounts nothing writable, and has no timer, balance, clean-up or user program. It reads ssh's host key, Tailscale's state
# and the user numbers from the old disk (read-only, no log replay) into RAM, lets the disk go, and only then starts the network: so it
# answers at fuji's own address. When that fails there is a root shell on the serial console. Every step on the disk is `fuji-wipe`.
{ config, inputs, ... }:
let
  # The same nixpkgs as fuji's kernel (modules/hosts/fuji.nix).
  src = builtins.fetchTree {
    type = "github";
    owner = "NixOS";
    repo = "nixpkgs";
    rev = "08188e72276848880a783b2a36619fe3766f3173";
    narHash = "sha256-RyqXT19cGiIB62mtaHsO+FqelbvC+LbF0q211xQyCxY=";
  };
  key = config.mountainous.sshKey;
  disk = "/dev/disk/by-partlabel/disk-main-root";
  layout = import ../../../disks/fuji.nix {
    device = "/@DISK@";
    rootSize = "4G";
  };
  system = import "${src}/nixos/lib/eval-config.nix" {
    system = "aarch64-linux";
    modules = [
      "${src}/nixos/modules/installer/netboot/netboot.nix"
      "${src}/nixos/modules/profiles/minimal.nix"
      (
        {
          config,
          lib,
          pkgs,
          ...
        }:
        let
          subvolumes = pkgs.writeText "subvolumes" (
            lib.concatMapStrings (s: "${s}\n") (
              # An outer one before those inside it.
              lib.sort (a: b: lib.last (lib.splitString " " a) < lib.last (lib.splitString " " b)) (
                lib.mapAttrsToList (
                  n: v: "${lib.removePrefix "/" n} ${v.mountpoint}"
                ) layout.disko.devices.disk.main.content.partitions.root.content.subvolumes
              )
            )
          );
          wipe = pkgs.writeShellApplication {
            name = "fuji-wipe";
            runtimeInputs = [
              pkgs.coreutils
              pkgs.diffutils
              pkgs.gnugrep
              pkgs.gnused
              pkgs.util-linux
              pkgs.btrfs-progs
              pkgs.systemd
              pkgs.procps
            ];
            runtimeEnv = {
              SUBVOLUMES = subvolumes;
              FORMAT = (import "${inputs.disko}/lib" { inherit lib; }).formatScript layout pkgs;
            };
            excludeShellChecks = [ "SC2015" ];
            text = builtins.readFile ./_lib/fuji-wipe.sh;
          };
        in
        {
          networking.hostName = "fuji";
          system.stateVersion = "26.11";
          boot.kernelPackages = pkgs.linuxPackages_6_18;
          boot.initrd.availableKernelModules = [
            "virtio_pci"
            "virtio_scsi"
            "virtio_blk"
            "virtio_net"
            "sd_mod"
          ];
          boot.supportedFilesystems = lib.mkForce [
            "btrfs"
            "vfat"
          ];
          boot.kernelParams = [
            "console=ttyAMA0"
            "loglevel=7"
            "systemd.debug_shell=ttyAMA0"
            "systemd.mask=serial-getty@ttyAMA0.service"
          ];
          hardware.enableRedistributableFirmware = lib.mkForce false;
          documentation.enable = false;
          networking.useDHCP = true;
          networking.firewall.allowedTCPPorts = [ 22 ];
          # Nix only to take in the finished system; nothing cleans up by itself.
          nix.gc.automatic = false;
          nix.optimise.automatic = false;
          systemd.timers = lib.mkForce { };
          services.openssh = {
            enable = true;
            settings = {
              PermitRootLogin = "prohibit-password";
              PasswordAuthentication = false;
              KbdInteractiveAuthentication = false;
            };
            hostKeys = [
              {
                type = "ed25519";
                path = "/etc/ssh/ssh_host_ed25519_key";
              }
            ];
          };
          users.users.root.openssh.authorizedKeys.keys = [ key ];
          services.tailscale.enable = true;
          systemd.services.keys-from-disk = {
            description = "ssh's host key, Tailscale's state and the user numbers from the read-only disk into RAM; only then network";
            wantedBy = [ "multi-user.target" ];
            wants = [ "network-pre.target" ];
            before = [
              "network-pre.target"
              "dhcpcd.service"
              "sshd-keygen.service"
              "sshd.service"
              "tailscaled.service"
            ];
            path = [
              pkgs.util-linux
              pkgs.coreutils
              pkgs.gnugrep
            ];
            serviceConfig = {
              Type = "oneshot";
              RemainAfterExit = true;
            };
            # Any failure leaves sshd with a key of its own, and the shell on the console. After the format the new disk is read in the
            # same way: the keys lie at the same places as soon as they are back.
            script = ''
              ro=ro,rescue=nologreplay,noatime
              for i in $(seq 1 30); do [ -e ${disk} ] && break; sleep 1; done
              mkdir -p /run/d /etc/ssh; mkdir -p -m 0700 /var/lib/tailscale
              mount -t btrfs -o $ro,subvol=/@permafrost ${disk} /run/d && {
                cp /run/d/etc/ssh/ssh_host_ed25519_key* /etc/ssh/ || true
                mkdir -p /run/old-nixos; cp -a /run/d/var/lib/nixos/. /run/old-nixos/ || true
                umount /run/d; }
              mount -t btrfs -o $ro,subvol=/@tailscale ${disk} /run/d && { cp -a /run/d/. /var/lib/tailscale/ || true; umount /run/d; }
              chmod 600 /etc/ssh/ssh_host_ed25519_key || true
              grep -q ' btrfs ' /proc/mounts && echo "ALARM: the disk is still mounted" || echo "the disk is not mounted any more"
            '';
          };
          environment.systemPackages = [
            wipe
            pkgs.btrfs-progs
            pkgs.zstd
            pkgs.python3
            pkgs.rsync
            pkgs.dosfstools
            pkgs.nixos-install-tools
          ];
        }
      )
    ];
  };
  built = system.config.system.build;
  builtSystemParams = system.config.boot.kernelParams;
in
{
  flake.nixosConfigurations.fuji-installer = system;
  # What goes to /boot/fuji-installer, and the entry for it: kernel, initrd, cmdline, entry.conf, sums.
  perSystem =
    { system, pkgs, ... }:
    {
      packages = pkgs.lib.optionalAttrs (system == "aarch64-linux") {
        fuji-installer = pkgs.runCommand "fuji-installer" { } ''
          mkdir $out; cp ${built.kernel}/Image $out/kernel; cp ${built.netbootRamdisk}/initrd $out/initrd
          printf '%s' "init=${built.toplevel}/init ${toString builtSystemParams}" > $out/cmdline
          printf 'title fuji installer (in RAM)\nlinux /fuji-installer/kernel\ninitrd /fuji-installer/initrd\noptions %s\n' "$(cat $out/cmdline)" > $out/entry.conf
          cd $out; sha256sum kernel initrd cmdline entry.conf > sums
        '';
      };
    };
}
