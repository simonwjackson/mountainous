{
  config,
  inputs,
  self,
  ...
}:
{
  perSystem =
    { pkgs, lib, ... }:
    {
      checks = lib.optionalAttrs pkgs.stdenv.hostPlatform.isx86_64 {
        # disks/zao.nix on virtual disks: format, copies, start with both SSDs and with each one alone, a new one in.
        zao-storage = import ./_tests/zao-storage.nix {
          inherit pkgs;
          diskoLib = inputs.disko.lib;
          poolCopies = config.nixos.modules.pool-copies;
        };
        # What the VM cannot have: that the host itself is built the way the VM proved.
        zao-boot =
          let
            c = self.nixosConfigurations.zao.config;
            pool = lib.filterAttrs (_: f: f.fsType == "bcachefs") c.fileSystems;
            kernel = c.boot.kernelPackages.kernel;
            made = map (m: m.name) c.boot.extraModulePackages;
          in
          assert
            lib.attrNames c.disko.devices.disk == [
              "zao-725"
              "zao-890"
            ];
          assert
            map (m: m.path) c.boot.loader.grub.mirroredBoots == [
              "/boot"
              "/boot-secondary"
            ];
          assert lib.all (p: lib.elem "nofail" c.fileSystems.${p}.options) [
            "/boot"
            "/boot-secondary"
          ];
          assert c.boot.loader.grub.efiInstallAsRemovable && !c.boot.loader.systemd-boot.enable;
          assert c.boot.loader.grub.configurationLimit >= 5;
          assert c.boot.initrd.systemd.enable;
          assert pool ? "/" && lib.all (f: lib.elem "degraded=very" f.options) (lib.attrValues pool);
          # One kernel, with both modules made for it. The VM runs the same series.
          assert lib.versions.majorMinor kernel.version == "7.2";
          assert lib.any (lib.hasPrefix "bcachefs-${kernel.version}-") made;
          assert lib.any (n: lib.hasPrefix "nvidia" n && lib.hasSuffix kernel.version n) made;
          # It sends builds to aka, and signs in with its host key, which aka lets do nothing else.
          assert c.nix.distributedBuilds && c.nix.settings.builders == "@/etc/nix/machines";
          assert lib.any (
            m: m.hostName == "nix-builder-aka" && m.sshKey == "/etc/ssh/ssh_host_ed25519_key"
          ) c.nix.buildMachines;
          assert lib.any (
            k: lib.hasPrefix "restrict,command=" k && lib.hasSuffix config.fleet.hostKeys.zao k
          ) self.nixosConfigurations.aka.config.users.users.simon.openssh.authorizedKeys.keys;
          # Forgerie signs in as simonwjackson.
          assert
            c.users.users.simonwjackson.linger && !(lib.elem "wheel" c.users.users.simonwjackson.extraGroups);
          # A dead SSD does not stop the start, so the alarm has to know both.
          assert
            c.mountainous.features.storage-alerts.rootMembers
            == map (d: d.content.partitions.pool.content.label) (lib.attrValues c.disko.devices.disk);
          # The gateway hears through the dictation beside it, at the address it answers.
          assert
            c.systemd.services.voice-gateway.environment.VOICE_GATEWAY_STT_URL
            == "http://127.0.0.1:${toString c.mountainous.features.dictation-backend.port}/v1/audio/transcriptions";
          # The original Forgerie's chats, settings and projects have two copies: none of the folders with one holds them.
          assert
            !(lib.any (
              one:
              lib.any (p: p == one || lib.hasPrefix "${one}/" p) (
                map (p: "${c.users.users.simonwjackson.home}/${p}") [
                  ".local/share/forgerie"
                  ".config/forgerie"
                  ".agents"
                  "code"
                ]
              )
            ) (lib.attrNames c.mountainous.poolCopies.one));
          # Resting, zao lets no build key in; the day it builds, it lets them in, and to the gate only.
          assert
            c.nix.settings.max-jobs == 4
            && !(lib.any (lib.hasInfix "nix-builder-gate") c.users.users.simon.openssh.authorizedKeys.keys);
          pkgs.runCommand "zao-boot" { } "touch $out";
      };
    };
}
