# The certificates of the programs with a tailnet name of their own (tsnet).
#
# _packages/letsencrypt helps those programs to a certificate and logs a renewal
# that failed. Its own tests run in checks.letsencrypt; the shared proxy
# (modules/media/identities/_packages/media-tsnet-proxy) and the vault's keeper
# use it.
#
# certificate-watch looks once a day whether each name of this machine has its
# certificate, and tells Simon some days before one ends.
{ self, ... }:
let
  name = "certificate-watch";
in
{
  perSystem =
    { pkgs, ... }:
    {
      checks.letsencrypt = pkgs.runCommand "letsencrypt" { nativeBuildInputs = [ pkgs.go ]; } ''
        export HOME=$TMPDIR GOCACHE=$TMPDIR/go-cache CGO_ENABLED=0
        cp -r ${./_packages/letsencrypt} source
        cd source
        go vet .
        go test -v .
        touch $out
      '';
      checks.${name} =
        pkgs.runCommand name
          {
            nativeBuildInputs = [
              pkgs.openssl
              pkgs.python3
            ];
          }
          ''
            python3 ${./_tests/test_certificate_watch.py} ${./certificate-watch.py}
            touch $out
          '';
    };

  nixos.modules.base =
    {
      config,
      lib,
      pkgs,
      ...
    }:
    let
      names = config.mountainous.certificateWatch;
      secrets = config.sops.secrets;
    in
    {
      options.mountainous.certificateWatch = lib.mkOption {
        type = lib.types.attrsOf lib.types.str;
        default = { };
        example = {
          tsnet-proxy-vela = "vela";
        };
        description = "Units with a tailnet name of their own, and that name.";
      };
      config = lib.mkIf (names != { }) {
        systemd.services.${name} = {
          description = "Tell Simon before a certificate of a tailnet name ends";
          wants = [ "network-online.target" ];
          after = [
            "network-online.target"
            "tailscaled.service"
          ];
          environment = {
            # The day in its texts.
            TZ = "America/Denver";
            NOTIFY_URL = config.mountainous.notifications.server;
            NOTIFY_TOKEN_FILE = "%d/token";
            NOTIFY_BUTTON_TOKEN_FILE = "%d/button";
          };
          serviceConfig = {
            Type = "oneshot";
            DynamicUser = true;
            ExecStart = lib.escapeShellArgs (
              [
                "${pkgs.python3}/bin/python3"
                ./certificate-watch.py
                "--host"
                config.networking.hostName
                "--notify"
                "${self.packages.${pkgs.stdenv.hostPlatform.system}.notify-sync}/bin/notify"
              ]
              ++ lib.mapAttrsToList (unit: n: "${unit}=${n}.hummingbird-lake.ts.net") names
            );
            LoadCredential = [
              "token:${secrets.notify-agent-token.path}"
              "button:${secrets.notify-button-token.path}"
            ];
            TimeoutStartSec = "30min";
          };
        };
        systemd.timers.${name} = {
          wantedBy = [ "timers.target" ];
          timerConfig = {
            # Morning in Denver.
            OnCalendar = "16:10 UTC";
            Persistent = true;
          };
        };
      };
    };
}
