# Commits that no other machine has, from every git repository of a host, within minutes on another one: bare repositories there, all refs.
# `commits-copy` on the machine with the repositories, `commits-store` on the one that keeps them. How to take one back: docs/operations/home-copy.md.
#
# Beside the 15-minute copy (home-copy-work.sh), which takes only what is in no commit. A failure is told by the store: no good run for 30 minutes.
# The key that pushes belongs to the agents. It can add, and nothing else: what it rewrites or deletes stays below refs/kept (commits-store.sh).
{ self, ... }:
let
  account = "commits-store";
  top = "/srv/fuji-git";
  store =
    pkgs:
    let
      script = pkgs.writeShellApplication {
        name = "commits-store";
        runtimeInputs = [
          pkgs.coreutils
          pkgs.git
        ];
        bashOptions = [
          "errexit"
          "nounset"
        ];
        text = builtins.readFile ./commits-store.sh;
      };
      hooks = pkgs.writeTextDir "update" ''
        #!${pkgs.runtimeShell}
        exec ${script}/bin/commits-store update "$@"
      '';
    in
    pkgs.writeShellScript "commits-store" ''
      export TOP="''${TOP:-${top}}" HOOKS=${
        pkgs.runCommand "commits-store-hooks" { } "mkdir $out; install -m 0755 ${hooks}/update $out/update"
      }
      exec ${script}/bin/commits-store
    '';
in
{
  perSystem =
    { pkgs, ... }:
    {
      checks.commits-copy =
        pkgs.runCommand "commits-copy"
          {
            nativeBuildInputs = [
              pkgs.git
              pkgs.python3
            ];
            COPY = ./commits-copy.py;
            STORE = store pkgs;
          }
          ''
            bash ${./_tests/commits-copy.sh} && touch $out
          '';
    };

  nixos.modules.commits-copy =
    {
      config,
      lib,
      pkgs,
      ...
    }:
    let
      cfg = config.mountainous.features.commits-copy;
    in
    {
      options.mountainous.features.commits-copy = {
        roots = lib.mkOption {
          type = lib.types.listOf lib.types.str;
          description = "Folders with git repositories, however deep.";
        };
        fromElsewhere = lib.mkOption {
          type = lib.types.listOf lib.types.str;
          default = [ ];
          description = "Folders whose repositories hold only what came from another machine.";
        };
        user = lib.mkOption {
          type = lib.types.str;
          description = "Whose they are; git runs as this account.";
        };
        key = lib.mkOption {
          type = lib.types.str;
          description = "The private key of that account that the store lets in.";
        };
        store = lib.mkOption {
          type = lib.types.str;
          default = "aka";
        };
      };
      config = {
        systemd.services.commits-copy = {
          description = "Push the commits that no other machine has to ${cfg.store}";
          wants = [ "network-online.target" ];
          after = [
            "network-online.target"
            "tailscaled.service"
          ];
          unitConfig.RequiresMountsFor = cfg.roots;
          path = [
            pkgs.findutils
            pkgs.git
            pkgs.openssh
          ];
          environment = {
            ROOTS = lib.concatStringsSep " " cfg.roots;
            SKIP = lib.concatStringsSep " " cfg.fromElsewhere;
            NAME = config.networking.hostName;
            TO = "ssh://${account}@${cfg.store}";
            # The store's host key is known by this name (areas.nix).
            SSH = "ssh -F /dev/null -i ${cfg.key} -o IdentitiesOnly=yes -o BatchMode=yes -o StrictHostKeyChecking=yes -o HostKeyAlias=areas-store -o ConnectTimeout=20 -o ServerAliveInterval=30";
          };
          serviceConfig = {
            Type = "oneshot";
            ExecStart = "${pkgs.python3}/bin/python3 -u ${./commits-copy.py}";
            User = cfg.user;
            StateDirectory = "commits-copy";
            Slice = "urgent.slice";
            MemoryHigh = "2G";
            # A big new repository takes minutes. What was sent before a cut counts.
            TimeoutStartSec = "30min";
          };
        };
        systemd.timers.commits-copy = {
          wantedBy = [ "timers.target" ];
          timerConfig.OnCalendar = "*:02/5";
        };
      };
    };

  nixos.modules.commits-store =
    {
      config,
      pkgs,
      ...
    }:
    {
      users.groups.${account} = { };
      users.users.${account} = {
        isSystemUser = true;
        group = account;
        home = top;
        shell = pkgs.bashInteractive;
        openssh.authorizedKeys.keys = [
          # The agents of fuji.
          "restrict,command=\"${store pkgs}\" ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIP+cmqLIiKWHiKNHE2kEWKLc8E+O9yTONaU2E+YIpe3n"
        ];
      };
      systemd.tmpfiles.rules = [ "d ${top} 0700 ${account} ${account} -" ];
      systemd.services.commits-store-fresh = {
        description = "Tell when commits stop arriving from fuji";
        wants = [ "network-online.target" ];
        after = [ "network-online.target" ];
        path = [
          pkgs.findutils
          self.packages.${pkgs.stdenv.hostPlatform.system}.notify-sync
        ];
        environment = {
          NOTIFY_URL = config.mountainous.notifications.server;
          NOTIFY_TOKEN_FILE = "%d/token";
          NOTIFY_BUTTON_TOKEN_FILE = "%d/button";
        };
        script = ''
          if [ -n "$(find ${top}/.good -mmin -30 2>/dev/null)" ]; then rm -f "$STATE_DIRECTORY/said"; exit 0; fi
          # Once in 4 hours. A look that says nothing still fails, so the unit shows it.
          [ -z "$(find "$STATE_DIRECTORY/said" -mmin -240 2>/dev/null)" ] || exit 1
          notify send --name commits-store --summary "Commits on fuji have no second copy" \
            --body "For 30 minutes no run took all of them to ${config.networking.hostName}. On fuji: journalctl -u commits-copy."
          touch "$STATE_DIRECTORY/said"; exit 1
        '';
        serviceConfig = {
          Type = "oneshot";
          User = account;
          StateDirectory = "commits-store-fresh";
          LoadCredential = [
            "token:${config.sops.secrets.notify-agent-token.path}"
            "button:${config.sops.secrets.notify-button-token.path}"
          ];
          TimeoutStartSec = "2min";
        };
      };
      systemd.timers.commits-store-fresh = {
        wantedBy = [ "timers.target" ];
        timerConfig.OnCalendar = "*:0/10";
      };
    };
}
