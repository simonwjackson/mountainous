# A builder that roams: a phone or a tablet that builds when it lies at home on
# its charger. The fleet's Nix is never offered it; only the agents' `nix build`
# goes there (modules/fleet/builds-there), through a door of its own:
#
#   agents-build         a user without rights, whose key may run door.sh
#                        and nothing else. Never the owner's account: Nix trusts it.
#   nix-agents.service   a second Nix daemon for that user, with its own socket,
#                        group and limits. The owner's `nix` is not involved.
#   nix-agents-guard     holds the builds in that group while the battery is too
#                        hot. The daemon does not run without it.
#
# docs/decisions/builds-there.md
{ fleet }:
{
  config,
  lib,
  pkgs,
  ...
}:
let
  me = fleet.builders.${config.networking.hostName} or null;
  inherit (config.mountainous.federation) gate;
  user = "agents-build";
  owner = me.sshUser;
  home = config.users.users.${owner}.home;
  launcher = "${home}/.local/bin/forgerie-launch";
  gateProgram = "${gate}/bin/nix-builder-gate";
  nix = config.nix.package;
  notes = "/var/lib/nix-agents";
  # The daemon's max-jobs holds for one connection only, and a client may ask for
  # more. A build needs a build user, so as many of its own are the real limit.
  builders = map (n: "${user}-${toString n}") (lib.range 1 me.maxJobs);
  cgroup = "/sys/fs/cgroup/system.slice/nix-agents.service";
  runuser = "${pkgs.util-linux}/bin/runuser";
  script =
    name: vars: file:
    pkgs.writeShellScript name (
      lib.concatStrings (lib.mapAttrsToList (n: v: "${n}=${lib.escapeShellArg (toString v)}\n") vars)
      + builtins.readFile file
    );
  # sudo looks for a command with the rights of who asks, and that user does not
  # see into the owner's home folder.
  asked = pkgs.writeShellScript "roaming-launcher" ''
    case "$*" in
    "watch --json") exec ${launcher} watch --json ;;
    "place there seen") exec ${launcher} place there seen --project "" --flake "" --folder "" ;;
    esac
    exit 1
  '';
  door = script "roaming-door" {
    PATH = "/run/wrappers/bin:${
      lib.makeBinPath [
        pkgs.gnugrep
        pkgs.coreutils
      ]
    }";
    inherit owner;
    launcher = asked;
    gate = gateProgram;
    python = "${pkgs.python3}/bin/python3";
    relay = "${../nix-daemon-relay.py}";
    nix = "${nix}/bin/nix";
    # What another builder has built, it fetches from there (build-results.nix);
    # when that one is silent, it builds the part itself.
    options = ''
      max-jobs = ${toString me.maxJobs}
      builders =
      fallback = true
      connect-timeout = 5
      extra-substituters = ${toString (config.nix.settings.trusted-substituters or [ ])}
    '';
  } ./door.sh;
  part = script "roaming-part" {
    PATH = lib.makeBinPath [
      pkgs.gnugrep
      pkgs.coreutils
      pkgs.util-linux
      nix
    ];
    inherit
      owner
      home
      launcher
      notes
      ;
    gate = gateProgram;
  } ./part.sh;
  judge = script "roaming-judge" {
    PATH = lib.makeBinPath [
      pkgs.gawk
      pkgs.coreutils
      nix
    ];
    key = config.mountainous.federation.resultsKeyFile;
    inherit cgroup notes;
  } ./judge.sh;
  sweep = script "roaming-sweep" {
    PATH = lib.makeBinPath [
      pkgs.coreutils
      nix
    ];
    inherit notes;
  } ./sweep.sh;
  guard = "${pkgs.python3}/bin/python3 ${./guard.py} ${cgroup}";
in
{
  options.mountainous.federation.resultsKeyFile = lib.mkOption {
    type = lib.types.nullOr lib.types.str;
    default = null;
    description = "On a builder that roams: the secret key that signs what the agents built there.";
  };
  config = lib.mkIf (me != null && me.managed && me.roams) {
    assertions = [
      {
        assertion = config.mountainous.federation.resultsKeyFile != null;
        message = "A builder that roams needs a key for its results (resultsKey, scripts/nix-results-key).";
      }
    ];
    users.users =
      lib.genAttrs builders (_: {
        isSystemUser = true;
        group = "${user}ers";
        description = "Builds what the agents send";
      })
      // {
        ${user} = {
          isSystemUser = true;
          group = user;
          # sshd runs the door through it.
          shell = "${pkgs.bash}/bin/bash";
          openssh.authorizedKeys.keys = map (key: ''restrict,command="${door}" ${key}'') fleet.agentKeys;
        };
      };
    users.groups = {
      ${user} = { };
      "${user}ers".members = builders;
    };
    security.sudo.extraRules = [
      {
        users = [ user ];
        runAs = owner;
        commands =
          map
            (command: {
              inherit command;
              options = [ "NOPASSWD" ];
            })
            [
              "${gateProgram} status --json"
              "${asked} watch --json"
              "${asked} place there seen"
            ];
      }
    ];

    systemd.sockets.nix-agents = {
      description = "The agents' Nix daemon";
      wantedBy = [ "sockets.target" ];
      listenStreams = [ "/run/nix-agents/socket" ];
      socketConfig = {
        SocketUser = user;
        SocketMode = "0600";
      };
    };
    systemd.services.nix-agents = {
      description = "The agents' Nix daemon";
      requires = [ "nix-agents.socket" ];
      bindsTo = [ "nix-agents-guard.service" ];
      after = [
        "nix-agents-guard.service"
        "nix-agents.socket"
      ];
      path = [ nix ];
      environment.NIX_CONFIG = ''
        extra-experimental-features = cgroups
        use-cgroups = true
        builders =
        max-jobs = ${toString me.maxJobs}
        build-users-group = ${user}ers
        allowed-users = ${user}
        trusted-users = root
        pre-build-hook = ${part}
        post-build-hook = ${judge}
      '';
      serviceConfig = {
        ExecStartPre = "${sweep}";
        ExecStart = "${nix}/bin/nix-daemon --daemon";
        ExecStopPost = "${sweep}";
        Delegate = true;
        # Its builds end with it.
        KillMode = "control-group";
        # Never SIGTERM: a build's shell does not hear it, its tool dies of it, and
        # what the shell makes then would count while the daemon still lives. So
        # the daemon goes first, all at once, and its builds after it.
        ExecStop = "${guard} --end";
        KillSignal = "SIGKILL";
        SuccessExitStatus = "SIGKILL";
        TimeoutStopSec = 3;
        MemoryHigh = me.memoryHigh;
        MemoryMax = me.memoryMax;
        CPUSchedulingPolicy = "idle";
        IOSchedulingClass = "idle";
        LimitNOFILE = 1048576;
        TasksMax = 1048576;
      };
    };
    # After a loss of power: nobody else comes by before the next build.
    systemd.services.nix-agents-sweep = {
      description = "Delete what a cut-off build of the agents left";
      wantedBy = [ "multi-user.target" ];
      serviceConfig = {
        Type = "oneshot";
        ExecStart = "${sweep}";
      };
    };
    systemd.services.nix-agents-guard = {
      description = "Hold the agents' builds while the battery is too hot";
      serviceConfig = {
        Type = "notify";
        ExecStart = "${guard} ${runuser} -u ${owner} -- ${pkgs.coreutils}/bin/env HOME=${home} ${launcher} condition running --json";
        ExecStopPost = "${guard} --thaw";
        # It says each second that it lives, also while it waits for an answer,
        # and every five between two looks. The time asleep does not count.
        WatchdogSec = 10;
      };
    };
  };
}
