# fuji puts new versions of Forgerie in by itself: ../_install/install.py says how. Off until `enable`, and `forgerie-install off` stops it at once.
{
  config,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.mountainous.forgerieInstall;
  falls = config.mountainous.forgerieFalls;
  state = "/permafrost/state/forgerie-install";
  scripts = pkgs.runCommand "forgerie-install-scripts" { } ''
    mkdir $out; cp ${../update.py} $out/update.py; cp ${../_install/install.py} $out/install.py; cp ${../_install/once.py} $out/once.py; cp ${../_install/once.sh} $out/once.sh; cp ${../_install/long.py} $out/long.py; cp ${../_install/cage.py} $out/cage.py
  '';
  install = pkgs.writeShellApplication {
    name = "forgerie-install";
    runtimeInputs = [
      cfg.back
      falls.notify
      pkgs.coreutils
      pkgs.git
      pkgs.nix
      pkgs.openssh
      pkgs.python3
      pkgs.systemd
    ];
    text = ''
      export XDG_RUNTIME_DIR="''${XDG_RUNTIME_DIR:-/run/user/$(id -u)}" PATH="$PATH:/run/current-system/sw/bin"
      exec python3 -B ${scripts}/install.py "$@"
    '';
  };
in
{
  options.mountainous.forgerieInstall = {
    enable = lib.mkEnableOption "new versions of Forgerie without a person";
    back = lib.mkOption {
      type = lib.types.package;
      description = "forgerie-back, which says how long a new version is tried.";
    };
    scripts = lib.mkOption {
      type = lib.types.package;
      internal = true;
      default = scripts;
    };
    tell = lib.mkOption {
      type = lib.types.str;
      default = "";
      description = "A command that gets each event as one line of JSON.";
    };
  };

  config = {
    environment.systemPackages = [ install ];
    systemd.tmpfiles.rules = [ "d ${state} 0755 forgerie users" ];
    systemd.services.forgerie-install = {
      description = "Put the newest checked version of Forgerie in";
      # It goes on through the switch that it begins, which changes this unit too.
      restartIfChanged = false;
      environment = {
        HOME = "/var/lib/agents";
        TZ = "America/Denver";
        TZDIR = "/etc/zoneinfo";
        INSTALL_STATE = state;
        INSTALL_TELL = cfg.tell;
        NOTIFY_URL = falls.url;
        NOTIFY_TOKEN_FILE = "%d/token";
        NOTIFY_BUTTON_TOKEN_FILE = "%d/button";
      };
      serviceConfig = {
        Type = "oneshot";
        User = "forgerie";
        ExecStart = "${lib.getExe install} turn";
        LoadCredential = [
          "token:${falls.tokenFile}"
          "button:${falls.buttonTokenFile}"
        ];
        MemoryMax = "4G";
        MemorySwapMax = "1G";
        Nice = 10;
        TimeoutStartSec = "3h";
      };
    };
    systemd.timers.forgerie-install = {
      wantedBy = lib.mkIf cfg.enable [ "timers.target" ];
      timerConfig.OnCalendar = "*:4/5";
    };
  };
}
