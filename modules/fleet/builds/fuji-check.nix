{ self, ... }:
{
  perSystem =
    { pkgs, lib, ... }:
    {
      checks.fuji-host =
        let
          c = self.nixosConfigurations.fuji.config;
        in
        # Preserve the legacy signing key; consumer trust is a separate policy.
        assert c.nix.settings.secret-key-files == [ c.sops.secrets.nix-signing-key.path ];
        assert lib.hasPrefix "/run/" c.sops.secrets.nix-signing-key.path;
        # The nix-daemon builds under /nix/var/nix/builds, on disk. A build in
        # the tmpfs root or /tmp would compete with RAM.
        assert (c.nix.settings.build-dir or null) == null;
        assert c.fileSystems."/nix".fsType == "btrfs";
        # A builder and nothing else.
        assert !c.services.syncthing.enable;
        assert c.boot.binfmt.emulatedSystems == [ ];
        pkgs.runCommand "fuji-host" { } "touch $out";
    };
}
