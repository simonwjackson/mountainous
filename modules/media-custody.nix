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
      cp ${./media-custody-test.py} media-custody-test.py
      cp ${./media-custody-reconcile.py} media-custody-reconcile.py
      ${pkgs.python3}/bin/python3 ${./media-custody-reconcile-test.py}
      ${pkgs.python3}/bin/python3 media-custody-test.py
      ${pkgs.python3}/bin/python3 ${./media-custody-session-test.py} ${runtime}/bin/dotnet test.dll
    '';
in
{
  perSystem = { pkgs, ... }: {
    checks.media-custody = plugin pkgs;
  };
  # Check-only: a pipeline hold does not suspend Scryer's native acquisition.
  # Do not install the plugin or expose the socket before native suspension,
  # restoration and retry recovery are verified.
  nixos.modules.media-custody = { };
}
