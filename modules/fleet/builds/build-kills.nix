# On a machine that builds, Simon hears of a Nix build that ended well although memory had run out (build-kills.py says how).
{ self, ... }:
let
  kills =
    { group, notify }:
    { pkgs, ... }:
    {
      systemd.services.build-kills = {
        description = "Tell of Nix builds that ended well although memory ran out";
        wantedBy = [ "multi-user.target" ];
        wants = [ "network-online.target" ];
        after = [ "network-online.target" ];
        path = [
          pkgs.coreutils
          pkgs.systemd
        ];
        serviceConfig = {
          ExecStart = "${pkgs.python3}/bin/python3 ${./build-kills.py} ${group} /var/lib/build-kills ${notify}";
          StateDirectory = "build-kills";
          StateDirectoryMode = "0700";
          Restart = "always";
          RestartSec = "1min";
          # It has to live just when memory runs out.
          OOMScoreAdjust = -900;
          MemoryMax = "128M";
          # Another user's environment needs root's right to look at processes, and nothing else does.
          CapabilityBoundingSet = [
            "CAP_SYS_PTRACE"
            "CAP_DAC_READ_SEARCH"
          ];
          NoNewPrivileges = true;
          PrivateTmp = true;
          ProtectHome = true;
          ProtectSystem = "strict";
          RestrictAddressFamilies = [
            "AF_INET"
            "AF_INET6"
            "AF_UNIX"
          ];
        };
      };
    };
in
{
  # The layer of the machines whose Nix builds have a cap on their memory (modules/fleet/launch).
  nixos.modules.launch =
    {
      config,
      lib,
      pkgs,
      ...
    }:
    let
      secrets = config.sops.secrets;
    in
    lib.mkIf config.mountainous.launch.builds (
      lib.mkMerge [
        (kills {
          group = "/builds.slice/nix-daemon.service";
          notify = "${
            self.packages.${pkgs.stdenv.hostPlatform.system}.notify-sync
          }/bin/notify send --name nix-builds";
        } { inherit pkgs; })
        {
          systemd.services.build-kills = {
            environment = {
              NOTIFY_URL = config.mountainous.notifications.server;
              NOTIFY_TOKEN_FILE = "%d/token";
              NOTIFY_BUTTON_TOKEN_FILE = "%d/button";
            };
            serviceConfig.LoadCredential = [
              "token:${secrets.notify-agent-token.path}"
              "button:${secrets.notify-button-token.path}"
            ];
          };
        }
      ]
    );

  perSystem =
    { pkgs, lib, ... }:
    {
      checks.build-kills-vm = lib.mkIf pkgs.stdenv.hostPlatform.isx86_64 (
        import ./_tests/build-kills-vm.nix { inherit pkgs kills; }
      );
    };
}
