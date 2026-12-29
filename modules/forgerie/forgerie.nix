# Forgerie: the machine where the chats live and the agents run.
#
# The account `forgerie` runs both, in stage 1 (docs/design/fuji-stage-1.md). It is not in wheel and has no password, so what it deletes
# by mistake is in a snapshot that it cannot touch. `simon` is the only admin.
#
#   /var/lib/forgerie             the chats: databases, attachments, scratch; the workers' folders below it
#   /var/lib/agents               the account's home: settings, tools, code
#   /home/simonwjackson           a link to it, and in it .local/share/forgerie-rs a link to the chats: old chats, worktrees and settings
#                                 have those paths in them
#
# THE SERVER STARTS ONLY where the chats are a mount of their own and hold the marker `.chat-store`. Both are asserts, so it is an error and
# no silent skip: / is in memory here, and without the mount it would begin an empty store there. The marker is made when the chats move
# in, after the other machine's server was seen to be stopped, is never copied, and goes first when they move out.
#
# A unit in ~/.config/systemd/user would win over this one, and over its asserts: never copy that folder to a new machine.
#
# What this does not hold against: the agents may log in to other machines, and from there an agent that wants to can become root here.
{ config, ... }:
let
  flake = config;
in
{
  perSystem =
    { pkgs, lib, ... }:
    {
      checks.forgerie-update = lib.mkIf pkgs.stdenv.hostPlatform.isx86_64 (
        import ./_tests/update-vm.nix {
          inherit lib pkgs;
          forgerie = flake.nixos.modules.forgerie;
        }
      );
    };

  nixos.modules.forgerie =
    {
      config,
      lib,
      pkgs,
      ...
    }:
    let
      cfg = config.mountainous.forgerie;
      user = "forgerie";
      home = "/var/lib/agents";
      data = "/var/lib/forgerie";
      old = "/home/simonwjackson";
      path = "/run/wrappers/bin:%h/.nix-profile/bin:%h/.local/state/nix/profile/bin:/etc/profiles/per-user/%u/bin:/nix/var/nix/profiles/default/bin:/run/current-system/sw/bin";
      update = pkgs.writeShellApplication {
        name = "forgerie-update";
        runtimeInputs = [
          pkgs.git
          pkgs.nix
          pkgs.openssh
          pkgs.python3
        ];
        text = ''exec python3 ${./update.py} "$@"'';
      };
    in
    {
      options.mountainous.forgerie = {
        package = lib.mkOption {
          type = lib.types.nullOr lib.types.package;
          default = null;
          description = "forgerie-server, with its runner. null: no server.";
        };
        launch = lib.mkOption {
          type = lib.types.nullOr lib.types.package;
          default = null;
          description = "forgerie-launch, which places builds. null: none.";
        };
        listen = lib.mkOption {
          type = lib.types.listOf lib.types.str;
          default = [ "127.0.0.1:4410" ];
          description = "Addresses of the server.";
        };
      };

      config = {
        users.users.${user} = {
          isNormalUser = true;
          # The number that all files of the chats have already.
          uid = 1001;
          description = "Forgerie and its agents";
          inherit home;
          # The fleet's GitHub sign-in (modules/fleet/access/github.nix).
          extraGroups = [ "github" ];
          openssh.authorizedKeys.keys = [ flake.mountainous.sshKey ];
          linger = true;
        };

        systemd.tmpfiles.rules = [
          # Only where nothing is: a folder that is there stays, and a person has to look.
          "L ${old} - - - - ${home}"
          "d ${home}/.local 0755 ${user} users -"
          "d ${home}/.local/share 0755 ${user} users -"
          "L ${home}/.local/share/forgerie-rs - ${user} users - ${data}"
        ];

        systemd.user.services.forgerie-launch = lib.mkIf (cfg.launch != null) {
          description = "Places builds and tests on the build machines";
          wantedBy = [ "default.target" ];
          unitConfig = {
            ConditionUser = user;
            StartLimitIntervalSec = 0;
          };
          environment.PATH = lib.mkForce path;
          serviceConfig = {
            ExecStart = "${cfg.launch}/bin/forgerie-launch serve";
            Restart = "always";
            RestartSec = 1;
            # What it started runs in scopes of its own and goes on when this stops.
            KillMode = "process";
            CPUWeight = 1000;
            LimitNOFILE = "1024:524288";
          };
        };

        systemd.user.services.forgerie-rs-server = lib.mkIf (cfg.package != null) {
          description = "Forgerie's server";
          wantedBy = [ "default.target" ];
          unitConfig = {
            ConditionUser = user;
            AssertPathIsMountPoint = data;
            AssertPathExists = "${data}/.chat-store";
          };
          environment = {
            FORGERIE_LISTEN = lib.concatStringsSep "," cfg.listen;
            FORGERIE_DATA_DIR = data;
            FORGERIE_AGENT_DIR = "%h/.config/forgerie-rs/agent";
            FORGERIE_GLOBAL_INSTRUCTIONS = "%h/.local/share/forgerie/agent/AGENTS.md";
            FORGERIE_PI_PROFILE = "%h/.local/share/forgerie/agent";
            FORGERIE_REPORTS = "on";
            FORGERIE_REPORT_DRAWINGS = "on";
            FORGERIE_REPAIR = "on";
            # The machine runs in UTC. Simon's day, his automations and the agents' times are Denver's.
            TZ = "America/Denver";
            # The agents' tools, as in a login shell.
            PATH = lib.mkForce path;
          };
          serviceConfig = {
            ExecStart = "${cfg.package}/bin/forgerie-server";
            # An address of Tailscale cannot be bound before Tailscale is up.
            Restart = "always";
            RestartSec = 3;
            # A shortage of memory that ends one command of an agent must not stop the server (default: stop).
            OOMPolicy = "continue";
          };
        };

        # A server that keeps falling answers in between, so another machine that asks once a minute can miss it (forgerie-alarm.nix). systemd
        # here counts each fall. Three in 30 min fail this unit, and Beszel reports that. Not when all came within 5 min: that is a start
        # of the machine before Tailscale has its address, or a new version that forgerie-update takes back.
        systemd.services.forgerie-falls = lib.mkIf (cfg.package != null) {
          description = "Fails when Forgerie's server keeps falling";
          path = [ pkgs.gawk ];
          environment.APART = "300";
          script = ''
            journalctl -q -o short-unix --no-pager --since=-30min USER_UNIT=forgerie-rs-server.service \
              MESSAGE_ID=5eb03494b6584870a536b337290809b3 | awk '
                { if (!n++) first = $1; last = $1 }
                END { if (n >= 3 && last - first >= ENVIRON["APART"]) { print "the server fell " n " times in 30 min"; exit 1 } }'
          '';
          serviceConfig = {
            Type = "oneshot";
            DynamicUser = true;
            SupplementaryGroups = [ "systemd-journal" ];
          };
        };
        systemd.timers.forgerie-falls = lib.mkIf (cfg.package != null) {
          wantedBy = [ "timers.target" ];
          timerConfig.OnCalendar = "*:0/5";
        };

        # An update that a restart of the machine cut, or a kill: checks the new version, and goes back if needed (update.py, `finish`). The
        # work itself is in the unit forgerie-update, which no switch knows and so none stops. While an update runs it does nothing.
        systemd.services.forgerie-update-finish = lib.mkIf (cfg.package != null) {
          description = "Finish an update of Forgerie that was cut";
          wantedBy = [ "multi-user.target" ];
          after = [
            "tailscaled.service"
            "user@${toString config.users.users.${user}.uid}.service"
          ];
          unitConfig = {
            ConditionPathExists = "/permafrost/state/forgerie-update.json";
            RequiresMountsFor = [
              "/permafrost"
              data
            ];
          };
          restartIfChanged = false;
          serviceConfig = {
            Type = "oneshot";
            ExecStart = "${lib.getExe update} finish";
          };
        };

        # /tmp on the disk: agents fill it with builds and pictures, and as a
        # tmpfs it took 5 of 23 GB of memory (2026-12-26). It is outside /home,
        # so no snapshot has it, and it is emptied at boot.
        #
        # The base layer's tmp.mount stays as it is, and the folder on the disk is
        # mounted over it. Another tmp.mount would make the switch stop the old
        # one, and with it every service that has a private /tmp: D-Bus first,
        # so that the switch died half way (2026-12-26).
        boot.tmp.cleanOnBoot = true;
        systemd.services.tmp-on-disk = {
          description = "Mount a folder on the disk over /tmp";
          wantedBy = [ "local-fs.target" ];
          before = [
            "local-fs.target"
            "systemd-tmpfiles-setup.service"
          ];
          after = [ "tmp.mount" ];
          requires = [ "tmp.mount" ];
          unitConfig = {
            DefaultDependencies = false;
            RequiresMountsFor = [ "/permafrost" ];
          };
          restartIfChanged = false;
          stopIfChanged = false;
          serviceConfig = {
            Type = "oneshot";
            RemainAfterExit = true;
          };
          path = [
            pkgs.coreutils
            pkgs.util-linux
          ];
          script = ''
            install -d -m 1777 /permafrost/tmp
            case $(findmnt -n -o SOURCE --mountpoint /tmp | tail -n 1) in
              */tmp\]) ;;
              *) mount --bind -o nosuid,nodev /permafrost/tmp /tmp ;;
            esac
          '';
        };

        # The agents' servers and Forgerie, for Simon's devices, as on Zao. The
        # address on the internet stays closed.
        networking.firewall.interfaces.tailscale0.allowedTCPPortRanges = [
          {
            from = 1024;
            to = 65535;
          }
        ];

        # What an agent builds is built elsewhere, and only its result comes here.
        mountainous.buildsThere.users = [ user ];
        # The store gives way before the chats run out of room.
        mountainous.storeRoom.floorGiB = 20;

        # npm packages bring programs that are not linked for NixOS.
        programs.nix-ld.enable = true;

        environment.systemPackages = lib.optional (cfg.launch != null) cfg.launch ++ [
          # A new version of Forgerie, with one restart and a way back for the program, never for the chats (update.py).
          update
          # A finished worker's folder that rests goes to unzen, and comes back by one command. Never by itself: `send` asks for Simon's yes.
          (pkgs.writeShellApplication {
            name = "forgerie-away";
            runtimeInputs = [
              pkgs.git
              pkgs.openssh
              pkgs.python3
            ];
            text = ''exec python3 ${./away.py} "$@"'';
          })
          pkgs.bun
          pkgs.chromium
          pkgs.direnv
          pkgs.fd
          pkgs.file
          pkgs.gitleaks
          pkgs.lsof
          pkgs.nodejs
          pkgs.python3
          pkgs.ripgrep
          pkgs.sqlite
          pkgs.tree
          pkgs.unzip
        ];
      };
    };
}
