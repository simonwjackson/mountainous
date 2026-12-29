# Tells Simon when Forgerie on fuji does not answer. The agents live in it, so when it is off nobody there can help or call him.
#
# It runs on another machine (layer forgerie-alarm, on aka) and asks every minute, over the tailnet, at the address that fuji's own
# configuration has. alarm.py says what it asks, and how it tells "fuji cannot be reached" from "Forgerie does not answer" and from "this
# machine is cut off itself". One message through ntfy when it is off, one when it is back.
#
# The limits:
#   5 min   nothing listens, or fuji is gone. An update leaves the port closed only while it stops the server and switches.
#   12 min  the port is open and no answer comes. That is what a start looks like. Good ones took 6 to 14 s, and 187 and 384 s after
#           memory had run out; forgerie-update itself waits up to 10 min for one before it goes back (update.py). 2 min on top for the
#           stop, the snapshot and the switch.
#
# A server that keeps falling and answers in between is not noticed here: a look a minute misses falls of a few seconds. fuji counts them
# itself (forgerie.nix, forgerie-falls).
#
# It needs no secret of Forgerie's. For a message it takes the two tokens that every server has (notifications.nix).
#
# An outage is no failed unit here: Beszel would report it a second time. The unit fails when this machine cannot ask, or cannot tell;
# then Beszel reports that. When this machine is off, this alarm is silent. To see each look: journalctl -u forgerie-alarm.
{ self, ... }:
let
  # Both in one folder: watch.py imports alarm.py.
  watch = builtins.path {
    path = ./.;
    name = "forgerie-watch";
    filter = path: _: builtins.elem (baseNameOf path) [ "alarm.py" "watch.py" ];
  };
  layer =
    {
      config,
      lib,
      pkgs,
      ...
    }:
    let
      cfg = config.mountainous.forgerieAlarm;
      option =
        type: default: description:
        lib.mkOption { inherit type default description; };
      inherit (lib.types) str int package;
    in
    {
      options.mountainous.forgerieAlarm = {
        server = lib.mkOption {
          type = str;
          description = "Address of Forgerie, HOST:PORT.";
        };
        witness = lib.mkOption {
          type = str;
          description = "Where notifications go, HOST:PORT. When that cannot be reached either, it is this machine that is cut off.";
        };
        url = option str config.mountainous.notifications.server "The notification server.";
        notify = lib.mkOption {
          type = package;
          description = "notify-sync.";
        };
        tokenFile = option str config.sops.secrets.notify-agent-token.path "Its token.";
        buttonTokenFile = option str config.sops.secrets.notify-button-token.path "Its token for buttons.";
        after = option int 5 "Minutes off or gone until it is told.";
        slow = option int 12 "Minutes with an open port and no answer until it is told.";
      };

      config = {
        systemd.services.forgerie-alarm = {
          description = "Tell Simon when Forgerie does not answer";
          wants = [ "network-online.target" ];
          after = [
            "network-online.target"
            "tailscaled.service"
          ];
          environment = {
            NOTIFY_URL = cfg.url;
            NOTIFY_TOKEN_FILE = "%d/token";
            NOTIFY_BUTTON_TOKEN_FILE = "%d/button";
          };
          serviceConfig = {
            Type = "oneshot";
            ExecStart = lib.escapeShellArgs [
              "${pkgs.python3}/bin/python3"
              "${./alarm.py}"
              "--server"
              cfg.server
              "--machine"
              "${lib.head (lib.splitString ":" cfg.server)}:22"
              "--witness"
              cfg.witness
              "--state"
              "/var/lib/forgerie-alarm/state.json"
              "--notify"
              "${cfg.notify}/bin/notify"
              "--name"
              config.networking.hostName
              "--after"
              (toString cfg.after)
              "--slow"
              (toString cfg.slow)
            ];
            DynamicUser = true;
            StateDirectory = "forgerie-alarm";
            LoadCredential = [
              "token:${cfg.tokenFile}"
              "button:${cfg.buttonTokenFile}"
            ];
            TimeoutStartSec = "2min";
            NoNewPrivileges = true;
            ProtectHome = true;
            ProtectSystem = "strict";
            PrivateTmp = true;
            PrivateDevices = true;
          };
        };
        systemd.timers.forgerie-alarm = {
          wantedBy = [ "timers.target" ];
          timerConfig = {
            OnCalendar = "minutely";
            AccuracySec = "1s";
          };
        };
      };
    };
in
{
  # The watch over one update, for a machine that has `pi` and may log in to fuji: the same questions, asked from another place (watch.py).
  # The alarm on aka cannot do it: it has no key for fuji and no `pi`, and is to have neither.
  nixos.modules.forgerie-watch =
    { pkgs, ... }:
    {
      environment.systemPackages = [ self.packages.${pkgs.stdenv.hostPlatform.system}.forgerie-watch ];
    };

  nixos.modules.forgerie-alarm =
    {
      config,
      lib,
      pkgs,
      ...
    }:
    let
      listen = self.nixosConfigurations.fuji.config.mountainous.forgerie.listen;
    in
    {
      imports = [ layer ];
      mountainous.forgerieAlarm = {
        server = lib.findFirst (
          a: !(lib.hasPrefix "127." a)
        ) (throw "forgerie-alarm: Forgerie on fuji listens on no address that another machine reaches") listen;
        witness = "${lib.removePrefix "https://" config.mountainous.notifications.server}:443";
        notify = self.packages.${pkgs.stdenv.hostPlatform.system}.notify-sync;
      };
    };

  perSystem =
    { pkgs, lib, ... }:
    {
      packages.forgerie-watch = pkgs.writeShellApplication {
        name = "forgerie-watch";
        runtimeInputs = [ pkgs.openssh ];
        text = ''exec ${pkgs.python3}/bin/python3 -B ${watch}/watch.py "$@"'';
      };
      checks.forgerie-watch = pkgs.runCommand "forgerie-watch" { nativeBuildInputs = [ pkgs.python3 ]; } ''
        python3 -B ${./_tests}/test_watch.py ${watch}/watch.py && touch $out
      '';
      # The rules, minute by minute, with a made-up clock.
      checks.forgerie-alarm = pkgs.runCommand "forgerie-alarm" { nativeBuildInputs = [ pkgs.python3 ]; } ''
        python3 ${./_tests/test_alarm.py} ${./alarm.py} && touch $out
      '';
      # The unit and its timer, between machines.
      checks.forgerie-alarm-vm = lib.mkIf pkgs.stdenv.hostPlatform.isx86_64 (
        import ./_tests/alarm-vm.nix { inherit lib pkgs layer; }
      );
    };
}
