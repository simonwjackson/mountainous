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
            FRESH = ./commits-fresh.sh;
            FSCK = ./commits-fsck.sh;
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
      # The store's host key is known by this name (areas.nix).
      ssh = "ssh -F /dev/null -i ${cfg.key} -o IdentitiesOnly=yes -o BatchMode=yes -o StrictHostKeyChecking=yes -o HostKeyAlias=areas-store -o ConnectTimeout=20 -o ServerAliveInterval=30";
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
        hosts = lib.mkOption {
          type = lib.types.listOf lib.types.str;
          default = [
            "github.com"
            "gitlab.com"
          ];
          description = "Hosts whose remote-tracking branches count as a second copy. No machine of our own: one can be away or wiped.";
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
        mountainous.areasCopy.tell = "${ssh} ${account}@${cfg.store}";
        systemd.services.commits-copy = {
          description = "Push the commits that no other machine has to ${cfg.store}";
          wants = [ "network-online.target" ];
          after = [
            "network-online.target"
            "tailscaled.service"
          ];
          unitConfig.RequiresMountsFor = cfg.roots;
          # A switch does not cut a run; the next one takes the new unit.
          restartIfChanged = false;
          path = [
            pkgs.findutils
            pkgs.git
            pkgs.openssh
          ];
          environment = {
            ROOTS = lib.concatStringsSep " " cfg.roots;
            SKIP = lib.concatStringsSep " " cfg.fromElsewhere;
            HOSTS = lib.concatStringsSep " " cfg.hosts;
            TO = "ssh://${account}@${cfg.store}";
            SSH = ssh;
          };
          serviceConfig = {
            Type = "oneshot";
            ExecStart = "${pkgs.python3}/bin/python3 -u ${./commits-copy.py}";
            User = cfg.user;
            StateDirectory = "commits-copy";
            Slice = "urgent.slice";
            MemoryHigh = "2G";
            MemoryMax = "4G";
            MemorySwapMax = "1G";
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
      lib,
      pkgs,
      ...
    }:
    {
      services.openssh.settings = (import ./_lib/backup-store.nix { inherit lib; }).exempt;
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
          TOP = top;
          NOTIFY_URL = config.mountainous.notifications.server;
          NOTIFY_TOKEN_FILE = "%d/token";
          NOTIFY_BUTTON_TOKEN_FILE = "%d/button";
        };
        script = builtins.readFile ./commits-fresh.sh;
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
      systemd.services.commits-store-fsck = {
        description = "Look whether the copies of commits can still be read";
        path = [
          pkgs.findutils
          pkgs.git
          pkgs.gnused
        ];
        environment.TOP = top;
        script = builtins.readFile ./commits-fsck.sh;
        serviceConfig = {
          Type = "oneshot";
          User = account;
          Nice = 19;
          CPUWeight = 1;
          IOSchedulingClass = "idle";
          TimeoutStartSec = "6h";
        };
      };
      systemd.timers.commits-store-fsck = {
        wantedBy = [ "timers.target" ];
        timerConfig = {
          OnCalendar = "Sun 11:00";
          Persistent = true;
        };
      };
      systemd.timers.commits-store-fresh = {
        wantedBy = [ "timers.target" ];
        timerConfig.OnCalendar = "*:0/10";
      };
    };
}
