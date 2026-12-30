# Pin application releases separately from the host operating system.
{ inputs, ... }:
{
  perSystem =
    { pkgs, ... }:
    let
      media = import inputs.nixpkgs-media {
        system = pkgs.stdenv.hostPlatform.system;
        config.allowUnfree = true;
      };
      releases = {
        sonarr = "4.0.16.2944";
        radarr = "6.0.4.10291";
        prowlarr = "2.3.0.5236";
        nzbget = "26.0";
        transmission = "4.1.1";
      }
      // pkgs.lib.optionalAttrs pkgs.stdenv.hostPlatform.isx86_64 { nzbfast = "1.7.1"; };
      runtime = {
        inherit (media)
          sonarr
          radarr
          prowlarr
          nzbget
          ;
        transmission = media.transmission_4;
      }
      // pkgs.lib.optionalAttrs pkgs.stdenv.hostPlatform.isx86_64 {
        nzbfast = inputs.nix-extras.packages.${pkgs.stdenv.hostPlatform.system}.nzbfast;
      };
      matches = builtins.all (name: runtime.${name}.version == releases.${name}) (
        builtins.attrNames releases
      );
    in
    {
      packages.media-migration-runtime =
        assert matches;
        pkgs.buildEnv {
          name = "media-migration-runtime";
          paths = builtins.attrValues runtime;
        };
      packages.media-tsnet-proxy =
        inputs.gomod2nix-rakku.legacyPackages.${pkgs.stdenv.hostPlatform.system}.buildGoApplication
          {
            pname = "media-tsnet-proxy";
            version = "1.1.0";
            src = ../identities/_packages/media-tsnet-proxy;
            # go.mod names the module letsencrypt by its path from here.
            pwd = ../identities/_packages/media-tsnet-proxy;
            inherit (inputs.gomod2nix-rakku.inputs.nixpkgs.legacyPackages.${pkgs.stdenv.hostPlatform.system}) go;
            modules = ../identities/_packages/media-tsnet-proxy/gomod2nix.toml;
            ldflags = [
              "-s"
              "-w"
            ];
            doCheck = true;
          };
      checks = {
        media-releases =
          assert matches;
          pkgs.runCommand "media-releases" { } ''
            mkdir -p "$out"
            printf '%s\n' '${builtins.toJSON releases}' > "$out/releases.json"
          '';
        media-state = import ./_tests/media-state.nix {
          inherit pkgs;
          nzbget = media.nzbget;
          transmission = media.transmission_4;
        };
        media-runtime = import ../runtime/_tests/media-runtime.nix { inherit pkgs inputs; };
        media-storage-health = import ../runtime/_tests/media-storage-health.nix { inherit pkgs inputs; };
      };
    };
}
