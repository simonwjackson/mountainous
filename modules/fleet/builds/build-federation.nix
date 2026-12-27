# The build federation: every machine that may build for the others declares
# itself once, and every other machine sends it work.
#
# A host file adds one entry:
#
#   fleet.builders.aka = { cpus = 12; speedFactor = 4; hostKey = "ssh-ed25519 ..."; };
#   fleet.hostKeys.aka = "ssh-ed25519 ...";   # its client identity
#
# From those entries each host gets:
#   - as a client: one `nix.buildMachines` entry per other builder, reached
#     through the ssh alias nix-builder-<name> and signed in with this host's
#     own SSH host key. No key material is shared between machines.
#   - as a builder: every fleet host key may run `nix-builder-gate serve`
#     and nothing else. The gate decides whether to accept (see
#     nix-builder-gate.py), then runs `nix daemon --stdio`. Builds run at idle
#     CPU and IO priority, with a lower MemoryMax than a machine that only
#     builds for itself.
#
# Nix itself picks the builder for each derivation: the one with the lowest
# running jobs / speedFactor that fits the system and features, local build
# when every builder is full, and the next builder when one refuses. See
# docs/decisions/build-federation.md.
{ config, lib, ... }:
let
  inherit (lib) mkOption types;
  fleet = config.fleet;

  # Overriding the builder's SSH pin must not authorize a new build client.
  zaoHostKey = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAICuVfNwnDbfncfJn0rmxnpbuI4AuwwTINc864esSjmqv";

  # Zao's remote-build key from before the federation. Zao still runs
  # `unified`, where root signs in with it; drop it when Zao moves to cairn.
  zaoLegacyKey = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIAW4YRgdrxZjOPks6Jy8q4txJ4LZTVUFhNadApat21AG root@zao for remote builders";

  # The gate runs the relay that lies beside it.
  gateScripts = lib.fileset.toSource {
    root = ./.;
    fileset = lib.fileset.unions [
      ./nix-builder-gate.py
      ./nix-daemon-relay.py
    ];
  };

  # The machine's own work comes first; builds take what is left.
  idleBuilds = {
    nix.daemonCPUSchedPolicy = "idle";
    nix.daemonIOSchedClass = "idle";
  };

  # The NixOS side, as a function of the registry so a test can supply its own.
  federation =
    fleet:
    {
      config,
      lib,
      pkgs,
      ...
    }:
    let
      name = config.networking.hostName;
      cfg = config.mountainous.federation;
      me = fleet.builders.${name} or null;
      serving = me != null && me.managed;
      others = lib.filterAttrs (n: _: n != name) fleet.builders;
      # Nix itself would wait for a builder that is away, in every build.
      asked = lib.filterAttrs (_: b: !b.roams) others;
      # What a client is offered: one machine per builder and, for each system
      # a builder emulates, a second one behind an alias of its own. Nix keeps
      # its job slots and speedFactor per host name, so emulated builds never
      # take the slots of the builder's native ones.
      offers = lib.concatMapAttrs (
        n: b:
        {
          "nix-builder-${n}" = {
            host = n;
            builder = b;
            inherit (b) system maxJobs speedFactor features;
          };
        }
        // lib.mapAttrs' (
          system: e:
          lib.nameValuePair "nix-builder-${n}-${system}" {
            host = n;
            builder = b;
            inherit system;
            inherit (e) maxJobs speedFactor;
            # An emulated build has no KVM.
            features = lib.subtractLists [ "kvm" "nixos-test" ] b.features;
          }
        ) b.emulates
      ) asked;
      hostKeyPath =
        (lib.findFirst (k: k.type == "ed25519") {
          path = "/etc/ssh/ssh_host_ed25519_key";
        } config.services.openssh.hostKeys).path;

      gate = pkgs.writeShellScriptBin "nix-builder-gate" ''
        export PATH=${
          lib.makeBinPath [
            pkgs.iproute2
            pkgs.coreutils
          ]
        }:/run/wrappers/bin:${lib.makeBinPath [ pkgs.iputils ]}
        export NIX_BUILDER_GATE_DAEMON=${config.nix.package}/bin/nix
        exec ${pkgs.python3}/bin/python3 ${gateScripts}/nix-builder-gate.py "$@"
      '';
      clientKeys = lib.attrValues (lib.filterAttrs (n: _: n != name) fleet.hostKeys) ++ [ zaoLegacyKey ];
    in
    {
      imports = [ (import ./_roaming { inherit fleet; }) ];
      options.mountainous.federation = {
        client = lib.mkOption {
          type = lib.types.bool;
          default = true;
          description = "Send builds to the fleet's builders.";
        };
        gate = lib.mkOption {
          type = lib.types.package;
          readOnly = true;
          default = gate;
          description = "The nix-builder-gate command, for tests and the bar.";
        };
      };

      config = lib.mkMerge [
        (lib.mkIf (cfg.client && others != { }) {
          nix.distributedBuilds = true;
          nix.buildMachines = lib.mapAttrsToList (alias: o: {
            hostName = alias;
            protocol = "ssh-ng";
            inherit (o.builder) sshUser;
            inherit (o) maxJobs speedFactor;
            sshKey = hostKeyPath;
            systems = [ o.system ];
            supportedFeatures = o.features;
          }) offers;
          # A builder fetches dependencies from the caches itself instead of
          # receiving every one of them over this host's uplink.
          nix.settings.builders-use-substitutes = true;
          # nix-daemon runs ssh as root and reads this file. The alias pins
          # the port and the expected host key; a builder that is down or
          # refuses fails within seconds, and Nix moves on.
          programs.ssh.extraConfig = lib.concatStrings (
            lib.mapAttrsToList (alias: o: ''
              Host ${alias}
                HostName ${o.host}
                Port ${toString o.builder.sshPort}
                HostKeyAlias nix-builder-${o.host}
                ConnectTimeout 5
                BatchMode yes
                ServerAliveInterval 30
            '') offers
          );
          programs.ssh.knownHosts = lib.mapAttrs' (
            n: b: lib.nameValuePair "nix-builder-${n}" { publicKey = b.hostKey; }
          ) others;
        })

        (lib.mkIf serving idleBuilds)
        # The static emulator is loaded into the kernel at registration, so
        # build sandboxes need no path to it.
        (lib.mkIf (serving && me.emulates != { }) {
          boot.binfmt.emulatedSystems = lib.attrNames me.emulates;
          boot.binfmt.preferStaticEmulators = true;
        })
        (lib.mkIf serving {
          users.users = lib.optionalAttrs (!me.roams) {
            ${me.sshUser}.openssh.authorizedKeys.keys = map (
              key: ''restrict,command="${gate}/bin/nix-builder-gate serve" ${key}''
            ) clientKeys;
          };

          # A device that roams has its own door (_roaming); a
          # `nix build` typed on it goes elsewhere.
          nix.settings.max-jobs = lib.mkIf (!me.roams) me.maxJobs;
          nix.settings.cores = lib.min 4 me.cpus;
          mountainous.memoryGuard.nixDaemon = lib.mkIf (!me.roams) {
            memoryHigh = me.memoryHigh;
            memoryMax = me.memoryMax;
          };

          services.openssh.ports = lib.mkIf (me.sshPort != 22) [
            22
            me.sshPort
          ];
          networking.firewall.interfaces.tailscale0.allowedTCPPorts = [ me.sshPort ];

          environment.systemPackages = [ gate ];
          environment.etc."nix-builder-gate.json".text = builtins.toJSON {
            mode = me.gate;
            inherit (me) rule compare roams;
            homeMacs = fleet.homeMacs;
          };
          # The same wish for the common rule (forgerie-rs, docs/condition.md),
          # which today only writes down where it differs from the gate and
          # from the launcher.
          environment.etc."condition.toml".source = (pkgs.formats.toml { }).generate "condition.toml" (
            {
              inherit (me) wishes;
              home = fleet.homeMacs;
            }
            # When the system then shows none, its driver is gone, and that is a no.
            // lib.optionalAttrs me.hasBattery { has_battery = true; }
          );
          systemd.tmpfiles.rules = [
            "d /var/lib/nix-builder-gate 0755 ${me.sshUser} users -"
            "d /run/nix-builder-gate 0755 ${me.sshUser} users -"
            "d /run/nix-builder-gate/sessions 0755 ${me.sshUser} users -"
          ];
          # The gate had a switch of its own. What it said last goes to the
          # launcher's once; without that, the gate reads both.
          systemd.services.nix-builder-gate-switch = {
            description = "One switch for all builds: the launcher's";
            wantedBy = [ "multi-user.target" ];
            after = [ "network.target" ];
            unitConfig.ConditionPathExists = "/var/lib/nix-builder-gate/choice.json";
            serviceConfig = {
              Type = "oneshot";
              User = me.sshUser;
              ExecStart = "${gate}/bin/nix-builder-gate refresh";
              TimeoutStartSec = 60;
            };
          };
        })

        # A home gate learns about a new network at once, not only at the
        # next build, and so does the bar, which reads its state file.
        (lib.mkIf (serving && me.gate == "home") {
          networking.networkmanager.dispatcherScripts = [
            {
              type = "basic";
              source = pkgs.writeShellScript "nix-builder-gate-network" ''
                ${pkgs.util-linux}/bin/runuser -u ${me.sshUser} -- ${gate}/bin/nix-builder-gate refresh || true
              '';
            }
          ];
        })
      ];
    };

  builderType = types.submodule (
    { config, ... }:
    {
      options = {
        system = mkOption {
          type = types.str;
          default = "x86_64-linux";
        };
        emulates = mkOption {
          type = types.attrsOf (
            types.submodule {
              options = {
                maxJobs = mkOption {
                  type = types.ints.positive;
                  default = 1;
                  description = "Emulated builds at once, next to the native ones.";
                };
                speedFactor = mkOption {
                  type = types.ints.positive;
                  default = 1;
                };
              };
            }
          );
          default = { };
          description = "Other systems this machine builds for under QEMU, each with its own slots.";
        };
        cpus = mkOption {
          type = types.ints.positive;
          description = "Hardware threads. Jobs and cores per job are derived from it.";
        };
        maxJobs = mkOption {
          type = types.ints.positive;
          default = lib.max 1 (config.cpus / 4);
          description = "Builds at once; each uses up to four cores.";
        };
        speedFactor = mkOption {
          type = types.ints.positive;
          default = 1;
          description = "Higher is preferred. Nix sends work to the lowest jobs / speedFactor.";
        };
        features = mkOption {
          type = types.listOf types.str;
          default = [
            "big-parallel"
            "benchmark"
          ];
          description = "Add kvm and nixos-test only where /dev/kvm exists.";
        };
        sshUser = mkOption {
          type = types.str;
          default = "simon";
        };
        sshPort = mkOption {
          type = types.port;
          default = 22;
          description = "OpenSSH port for builds. Tailscale SSH is off fleet-wide (modules/fleet/network/tailscale.nix), so 22 works everywhere.";
        };
        hostKey = mkOption {
          type = types.str;
          description = "The ed25519 key the builder's OpenSSH presents on sshPort.";
        };
        gate = mkOption {
          type = types.enum [
            "always"
            "home"
          ];
          default = "always";
          description = "home: accept only at home on mains power, unless the owner chooses otherwise.";
        };
        rule = mkOption {
          type = types.enum [
            "own"
            "condition"
          ];
          default = "own";
          description = "Who decides: the gate's own rules, or the common one that the launcher obeys too (forgerie-rs, docs/condition.md). The way back is this line.";
        };
        wishes = mkOption {
          type = types.listOf (
            types.enum [
              "dark-or-docked"
              "home"
            ]
          );
          default = lib.optional (config.gate == "home") "home";
          defaultText = lib.literalExpression ''lib.optional (gate == "home") "home"'';
          description = "What must be so before something new starts, by the common rule (forgerie-rs, docs/condition.md).";
        };
        hasBattery = mkOption {
          type = types.bool;
          default = false;
          description = "It has a battery. When none is to be seen, nothing starts: its driver is gone.";
        };
        compare = mkOption {
          type = types.bool;
          default = true;
          description = "Write down where the common rule and the gate's own would answer differently.";
        };
        memoryHigh = mkOption {
          type = types.str;
          default = "60%";
        };
        memoryMax = mkOption {
          type = types.str;
          default = "70%";
        };
        roams = mkOption {
          type = types.bool;
          default = false;
          description = "Often away or asleep. Only what asks its launcher first sends it builds (builds-there), not Nix itself.";
        };
        managed = mkOption {
          type = types.bool;
          default = true;
          description = "Configured by this flake. False for Zao, which still runs `unified`.";
        };
      };
    }
  );
in
{
  options.fleet = {
    builders = mkOption {
      type = types.attrsOf builderType;
      default = { };
      description = "Machines that build for the rest of the fleet.";
    };
    hostKeys = mkOption {
      type = types.attrsOf types.str;
      default = { };
      description = "Each machine's ed25519 SSH host key: its identity as a build client.";
    };
    agentKeys = mkOption {
      type = types.listOf types.str;
      default = [ ];
      description = "SSH keys of the chat server's agents. A builder that roams lets them in through its narrow door only (_roaming).";
    };
    homeMacs = mkOption {
      type = types.listOf types.str;
      default = [ ];
      description = "MAC addresses of the home router(s). A `home` gate accepts only behind one of them.";
    };
  };

  config = {
    # Zao runs `unified`. It is listed here so cairn hosts can use it;
    # `unified` keeps a copy of this registry (features/nix-builders).
    fleet.builders.zao = {
      # The chats run here and come first: one build at a time.
      cpus = 16;
      maxJobs = 1;
      speedFactor = 1;
      sshUser = "simonwjackson";
      features = [
        "big-parallel"
        "benchmark"
        "kvm"
        "nixos-test"
      ];
      hostKey = zaoHostKey;
      managed = false;
    };
    fleet.hostKeys.zao = zaoHostKey;
    fleet.homeMacs = [ "14:21:03:fe:01:37" ];

    # One registry for `unified` to copy: nix eval --json .#fleet
    flake.fleet = {
      builders = lib.mapAttrs (_: b: b) fleet.builders;
      inherit (fleet) hostKeys homeMacs;
      legacyClientKeys = [ zaoLegacyKey ];
    };

    nixos.modules.base = federation fleet;
    # For tests that bring a fleet of their own.
    flake.lib.buildFederation = federation;
    # On flash storage we can send work, but never build locally. Unlike
    # no-builds, this does not opt the host out of the federation.
    nixos.modules.remote-builds.nix.settings.max-jobs = 0;

    # Korri devices lock distributed builds off, and hosts that never build
    # need no builders.
    nixos.modules.korri = {
      mountainous.federation.client = false;
    };
    nixos.modules.no-builds = {
      mountainous.federation.client = false;
    };

    perSystem =
      { pkgs, lib, ... }:
      {
        checks.build-federation-vm = lib.mkIf pkgs.stdenv.hostPlatform.isx86_64 (
          import ./_tests/build-federation-vm.nix {
            inherit pkgs federation;
            memoryGuard = config.flake.lib.memoryGuardModule;
          }
        );
        # The registry itself: a malformed router MAC makes a home gate refuse
        # everywhere, and a builder without a host key cannot be reached.
        checks.build-federation-registry =
          let
            isMac = m: builtins.match "([0-9a-f]{2}:){5}[0-9a-f]{2}" m != null;
            homeGates = lib.filterAttrs (_: b: b.gate == "home") fleet.builders;
            problems =
              lib.optional (
                homeGates != { } && (fleet.homeMacs == [ ] || !lib.all isMac fleet.homeMacs)
              ) "fleet.homeMacs must be lower-case MAC addresses"
              ++ lib.concatLists (
                lib.mapAttrsToList (
                  n: b:
                  lib.optional (!lib.hasPrefix "ssh-ed25519 " b.hostKey) "${n}: hostKey is not an ed25519 key"
                  ++ lib.optional (
                    b.managed && !(fleet.hostKeys ? ${n})
                  ) "${n}: a builder must also be listed in fleet.hostKeys"
                ) fleet.builders
              );
          in
          if problems == [ ] then
            pkgs.runCommand "build-federation-registry" { } "touch $out"
          else
            throw "build federation registry:\n  ${lib.concatStringsSep "\n  " problems}";
        checks.nix-builder-gate =
          pkgs.runCommand "nix-builder-gate"
            {
              nativeBuildInputs = [ pkgs.python3 ];
            }
            ''
              python3 ${./_tests/test_nix_builder_gate.py} ${gateScripts}/nix-builder-gate.py
              python3 ${./_tests/test_nix_daemon_relay.py} ${gateScripts}/nix-daemon-relay.py
              python3 ${./_tests/test_roaming_guard.py} ${./_roaming/guard.py}
              touch $out
            '';
      };
  };
}
