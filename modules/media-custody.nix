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
      ${pkgs.python3}/bin/python3 ${./media-custody-test.py}
    '';
in
{
  perSystem = { pkgs, ... }: {
    checks.media-custody = plugin pkgs;
  };
  nixos.modules.media-custody =
    {
      config,
      lib,
      pkgs,
      ...
    }:
    {
      config = lib.mkIf config.mountainous.features.media-jellyfin.enable {
        systemd.services.jellyfin = {
          requires = [ "media-custody.socket" ];
          after = [ "media-custody.socket" ];
          serviceConfig.BindReadOnlyPaths = [ "${plugin pkgs}:/var/lib/jellyfin/plugins/MediaCustody" ];
        };
        systemd.sockets.media-custody.socketConfig = {
          ListenStream = "/run/media-custody.sock";
          Accept = true;
          SocketUser = "jellyfin";
          SocketMode = "0600";
          MaxConnections = 4;
        };
        systemd.services."media-custody@".serviceConfig = {
          ExecStart = "${pkgs.python3}/bin/python3 ${./media-custody.py} ${../scripts/media-scryer-common.py} jellyfin";
          StandardInput = "socket";
          StandardOutput = "socket";
          StandardError = "journal";
          StateDirectory = "media-pipeline";
          StateDirectoryMode = "0700";
          UMask = "0077";
          RuntimeMaxSec = 25;
          ProtectSystem = "strict";
          ProtectHome = true;
          NoNewPrivileges = true;
          PrivateTmp = true;
          RestrictAddressFamilies = [
            "AF_UNIX"
            "AF_INET"
          ];
          IPAddressDeny = "any";
          IPAddressAllow = "localhost";
        };
      };
    };
}
