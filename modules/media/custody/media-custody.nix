{ inputs, ... }:
let
  plugin =
    pkgs:
    let
      media = import inputs.nixpkgs-media { system = pkgs.stdenv.hostPlatform.system; };
      sdk = pkgs.dotnetCorePackages.sdk_10_0;
      runtime = media.dotnetCorePackages.aspnetcore_9_0;
    in
    pkgs.runCommand "media-custody-plugin" { } ''
      export DOTNET_PROCESSOR_COUNT=1 DOTNET_CLI_TELEMETRY_OPTOUT=1 HOME=$TMPDIR
      j=${media.jellyfin}/lib/jellyfin
      refs=()
      for file in ${runtime}/share/dotnet/shared/*/*/*.dll "$j"/{Jellyfin.*,MediaBrowser.*,Emby.*}.dll; do
        refs+=("-r:$file")
      done
      compile() {
        ${sdk}/bin/dotnet ${sdk}/share/dotnet/sdk/*/Roslyn/bincore/csc.dll \
          -nologo -nullable:enable "''${refs[@]}" ${./media-custody.cs} "$@"
      }
      mkdir $out
      compile -target:library -out:$out/MediaCustody.dll
      compile -out:test.dll ${./media-custody-test.cs}
      ln -s "$j"/*.dll .
      cp "$j/jellyfin.runtimeconfig.json" test.runtimeconfig.json
      ${runtime}/bin/dotnet test.dll
      cp ${./media-custody.py} media-custody.py
      cp ${./media-custody-activation.py} media-custody-activation.py
      ${pkgs.python3}/bin/python3 ${./media-custody-activation-test.py}
      cp ${./media-custody-display.py} media-custody-display.py
      cp ${./media-custody-display-test.py} media-custody-display-test.py
      ${pkgs.python3}/bin/python3 media-custody-display-test.py
      cp ${./media-custody-test.py} media-custody-test.py
      cp ${./media-custody-pause.py} media-custody-pause.py
      ${pkgs.python3}/bin/python3 ${./media-custody-pause-test.py}
      cp ${./media-custody-reconcile.py} media-custody-reconcile.py
      cp ${./media-custody-guard.py} media-custody-guard.py
      ${pkgs.python3}/bin/python3 ${./media-custody-guard-test.py}
      ${pkgs.python3}/bin/python3 ${./media-custody-reconcile-test.py}
      ${pkgs.python3}/bin/python3 media-custody-test.py
      ${pkgs.python3}/bin/python3 ${./media-custody-session-test.py} ${runtime}/bin/dotnet test.dll
    '';
in
{
  perSystem = { pkgs, ... }: {
    checks.media-custody = plugin pkgs;
    checks.media-scryer-sole-writer = import ../scryer/_tests/media-scryer-sole-writer.nix { inherit pkgs; };
    checks.media-custody-vm = import ./_tests/media-custody-vm.nix {
      inherit pkgs;
      plugin = plugin pkgs;
      scryer = inputs.nix-extras.packages.${pkgs.stdenv.hostPlatform.system}.scryer;
    };
    checks.media-custody-activation =
      let
        fixture = inputs.nixpkgs.lib.nixosSystem {
          system = pkgs.stdenv.hostPlatform.system;
          modules = [
            (import ./_tests/media-custody-activation.nix {
              inherit pkgs;
              lib = pkgs.lib;
              plugin = plugin pkgs;
            })
            { services.jellyfin.enable = true; system.stateVersion = "25.11"; }
          ];
        };
        units = fixture.config.systemd.units;
      in
      pkgs.linkFarm "media-custody-activation-units" (map (name: {
        inherit name;
        path = "${units.${name}.unit}/${name}";
      }) [
        "media-custody.socket"
        "media-custody@.service"
        "media-custody-recover.service"
        "media-custody-recover.timer"
      ]);
  };
  # Check-only: a pipeline hold does not suspend Scryer's native acquisition.
  # Do not install the plugin or expose the socket before native suspension,
  # restoration and retry recovery are verified.
  nixos.modules.media-custody = { };
}
