# Tells Simon 14 days before the key of a node of the tailnet ends, and lets root switch such an end date off.
#
# Services that signed in as a person have keys that end after 180 days; in December 2026 ten addresses in use were on their way there and
# nothing said so. The look reads only what this machine's own tailscaled knows, so it needs no secret of Tailscale's. For the message it
# takes the two tokens that every server has. A look that fails is a failed unit, and Beszel reports that. docs/operations/tailnet-keys.md
{ self, ... }:
{
  perSystem =
    { pkgs, ... }:
    {
      checks.tailnet-key-ends =
        pkgs.runCommand "tailnet-key-ends" { nativeBuildInputs = [ pkgs.python3 ]; }
          "python3 ${./_tests/key-ends.py} ${./_lib/key-ends.py} && python3 ${./_tests/key-end.py} ${./_lib/key-end.py} && touch $out";
    };

  nixos.modules.tailnet-key-ends =
    {
      config,
      lib,
      pkgs,
      ...
    }:
    let
      python = "${pkgs.python3}/bin/python3";
      notify = self.packages.${pkgs.stdenv.hostPlatform.system}.notify-sync;
      inherit (config.sops) secrets;
    in
    {
      environment.systemPackages = [
        (pkgs.writeShellScriptBin "tailnet-key-end" ''exec ${python} ${./_lib/key-end.py} "$@"'')
      ];
      systemd.services.tailnet-key-ends = {
        description = "Tell Simon which nodes of the tailnet have a key that ends soon";
        wants = [ "network-online.target" ];
        after = [
          "network-online.target"
          "tailscaled.service"
        ];
        environment = {
          NOTIFY_URL = config.mountainous.notifications.server;
          NOTIFY_TOKEN_FILE = "%d/token";
          NOTIFY_BUTTON_TOKEN_FILE = "%d/button";
          # The machine runs in UTC; the days are Simon's.
          TZ = "America/Denver";
          TZDIR = "${pkgs.tzdata}/share/zoneinfo";
        };
        serviceConfig = {
          Type = "oneshot";
          ExecStart = lib.escapeShellArgs [
            python
            "${./_lib/key-ends.py}"
            "--tailscale"
            (lib.getExe config.services.tailscale.package)
            "--notify"
            "${notify}/bin/notify"
            "--state"
            "/var/lib/tailnet-key-ends/told.json"
          ];
          DynamicUser = true;
          StateDirectory = "tailnet-key-ends";
          LoadCredential = [
            "token:${secrets.notify-agent-token.path}"
            "button:${secrets.notify-button-token.path}"
          ];
          TimeoutStartSec = "3min";
          NoNewPrivileges = true;
          ProtectHome = true;
          ProtectSystem = "strict";
          PrivateTmp = true;
          PrivateDevices = true;
        };
      };
      systemd.timers.tailnet-key-ends = {
        wantedBy = [ "timers.target" ];
        timerConfig = {
          # 10 AM or 11 AM in Denver.
          OnCalendar = "17:00";
          Persistent = true;
        };
      };
    };
}
