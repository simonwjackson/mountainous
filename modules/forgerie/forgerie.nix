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
# WHICH SERVER STARTS is said in one place, a link: _lib/guard.nix.
#
# A unit in ~/.config/systemd/user would win over this one, and over its asserts: never copy such a unit to a new machine. The drop-in of
# the guard there has to stay.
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
          falls = import ./_lib/falls.nix;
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
      hasEgress = cfg.egressInterface != null;
      egress = action: lib.escapeShellArgs [
        "${pkgs.python3}/bin/python3"
        "${./egress.py}"
        action
        "--state"
        "/var/lib/forgerie-egress/month.json"
        "--tx-bytes"
        "/sys/class/net/${cfg.egressInterface}/statistics/tx_bytes"
      ];
      egressCheck = pkgs.writeShellScript "forgerie-egress-check" "exec ${egress "check"}";
      egressEnv = lib.optionalString hasEgress ''export FORGERIE_AWAY_EGRESS_CHECK=${egressCheck}'';
      update = pkgs.writeShellApplication {
        name = "forgerie-update";
        runtimeInputs = [
          pkgs.getent
          pkgs.git
          pkgs.iputils
          pkgs.nix
          pkgs.openssh
          pkgs.python3
          pkgs.util-linux
        ];
        text = ''exec python3 ${./update.py} "$@"'';
      };
    in
    {
      imports = [ (import ./_lib/guard.nix { inherit user home; }) ];
      options.mountainous.forgerie = {
        egressInterface = lib.mkOption {
          type = lib.types.nullOr (lib.types.strMatching "[a-zA-Z0-9_.-]+");
          default = null;
          description = "Physical uplink to count for monthly egress; null disables the counter.";
        };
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
        away = lib.mkOption {
          type = lib.types.submodule {
            freeformType = (pkgs.formats.json { }).type;
            options = {
              places = lib.mkOption {
                type = lib.types.listOf (lib.types.strMatching "[a-z_][a-z0-9_-]*@[a-z0-9.-]+:/[A-Za-z0-9_./-]+");
                default = [
                  "root@aka:/srv/forgerie-away"
                  # Zao gets wiped: put the next place here before that, and copy what lies there.
                  "simonwjackson@zao:/home/simonwjackson/away-from-fuji"
                ];
                description = "Where finished workers' folders go: the first two that answer, on two machines (by machine-id), neither of them this one. With fewer, nothing leaves.";
              };
              never = lib.mkOption {
                type = lib.types.listOf lib.types.str;
                default = [
                  "s1798080832648/machines-cf1f"
                  "s1798488432036/forward-only-update-path-1674"
                  "s1798488432036/free-towada-s-cache-ssd-d129"
                  "s1798488432036/switch-with-way-back-c2c1"
                ];
                description = "Folders that stay, CHAT/FOLDER, whatever the rule says.";
              };
            };
          };
          default = { };
          description = "Settings of forgerie-away-regular; the marks of its probe too (SETTINGS in away_regular.py).";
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

        # This flake pins a commit of forgerie-rs in the checkout here. Over ssh git hands out only the tips of branches (sshd does not pass on
        # GIT_PROTOCOL, so it is the old protocol): once main had moved on, the pin could not be fetched. So: any commit on a branch, for
        # this one repository.
        programs.git = {
          enable = true;
          config."includeIf \"gitdir:${home}/code/sandbox/forgerie-rs/.git\"".path = pkgs.writeText "forgerie-rs-gitconfig" ''
            [uploadpack]
              allowReachableSHA1InWant = true
          '';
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
            # ExecStart is the guard's: _lib/guard.nix.
            # An address of Tailscale cannot be bound before Tailscale is up.
            Restart = "always";
            RestartSec = 3;
            # A shortage of memory that ends one command of an agent must not stop the server (default: stop).
            OOMPolicy = "continue";
          };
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

        systemd.services.forgerie-egress = lib.mkIf hasEgress {
          description = "Checkpoint monthly uplink transmit bytes";
          serviceConfig = {
            Type = "oneshot";
            StateDirectory = "forgerie-egress";
            StateDirectoryMode = "0755";
            ExecStart = egress "sample";
          };
        };
        systemd.timers.forgerie-egress = lib.mkIf hasEgress {
          wantedBy = [ "timers.target" ];
          timerConfig = {
            OnBootSec = "10s";
            OnUnitActiveSec = "1min";
            AccuracySec = "5s";
          };
        };

        environment.etc."forgerie-away.json".text = builtins.toJSON cfg.away;
        environment.systemPackages = lib.optional (cfg.launch != null) cfg.launch ++ [
          # A new version of Forgerie, with one restart and a way back for the program, never for the chats (update.py).
          update
          # A finished worker's folder that rests goes to two other machines, and comes back by one command. `send` wants an automation that Simon turned on.
          (pkgs.writeShellApplication {
            name = "forgerie-away";
            runtimeInputs = [
              pkgs.git
              pkgs.openssh
              pkgs.python3
            ];
            text = ''
              ${egressEnv}
              exec python3 ${./away.py} "$@"
            '';
          })
          # The probe and the run of an automation that Simon turns on, or not: nothing here starts it.
          (pkgs.writeShellApplication {
            name = "forgerie-away-regular";
            runtimeInputs = [
              pkgs.btrfs-progs
              pkgs.coreutils
              pkgs.findutils
              pkgs.git
              pkgs.openssh
              pkgs.python3
              pkgs.util-linux
            ];
            text = ''
              ${egressEnv}
              FORGERIE_AWAY_TOOL=${./away.py} exec python3 ${./away_regular.py} "$@"
            '';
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
