{ inputs, self, ... }:
{
  perSystem =
    { pkgs, lib, ... }:
    {
      checks = lib.optionalAttrs pkgs.stdenv.hostPlatform.isx86_64 {
        unzen-storage = import ./_tests/unzen-storage.nix {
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
          # Towada is its five disks; the SN770 ending 672 left the pool.
          assert
            c.environment.etc."towada/members".text
            == lib.concatLines (map (id: "towada.0${toString id}") (lib.range 0 4));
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
      };
    };
}
