# A machine that may hold a vault: one keeper for each instance. The program is
# in ../_packages/vault-keeper, and its README says why there is one writer.
{
  config,
  lib,
  pkgs,
  ...
}:
let
  voters = config.mountainous.vaultVoters;
  host = config.networking.hostName;
  keepers = config.mountainous.vaultKeepers;
  package = config.mountainous.vaultKeeperPackage;
  text = v: if lib.isBool v then lib.boolToString v else toString v;
  mine = lib.filterAttrs (_: k: lib.elem host k.order) keepers;
  unit = name: "vault-keeper-${name}";
  settings =
    name: k:
    pkgs.writeText "${unit name}.json" (
      builtins.toJSON {
        Instance = name;
        Host = host;
        StateDir = "/var/lib/${unit name}";
        Socket = "/run/${unit name}/socket";
        Order = k.order;
        Visitors = k.visitors;
        Peers = lib.genAttrs k.order (h: "${voters.machines.${h}}:${toString k.peerPort}");
        PeerListen = "${voters.machines.${host}}:${toString k.peerPort}";
        Voters = voters.urls;
        VoterNames = voters.voters;
        CA = "${voters.bundle}";
        Cert = "${voters.certificates}/${host}.crt";
        Key = "/run/credentials/${unit name}.service/key";
        Server = {
          Program = lib.getExe k.package;
          Version = k.package.version;
          Port = k.port;
          Env = lib.mapAttrs (_: text) (
            {
              IP_HEADER = "X-Real-IP";
              IP_HEADER_TRUSTED_PROXIES = "127.0.0.1";
              SIGNUPS_ALLOWED = false;
              INVITATIONS_ALLOWED = true;
              SHOW_PASSWORD_HINT = false;
              PASSWORD_HINTS_ALLOWED = false;
              LOG_LEVEL = "warn";
              ENABLE_DB_WAL = true;
              WEB_VAULT_ENABLED = k.webVault;
            }
            // lib.optionalAttrs k.webVault {
              WEB_VAULT_FOLDER = "${k.package.webvault}/share/vaultwarden/vault";
            }
            // k.settings
          );
          ExtraEnv = "/run/${unit name}-invite/env";
        };
        Front = {
          Name = name;
          API = k.api;
          ID = "/run/credentials/${unit name}.service/oauth-id";
          Secret = "/run/credentials/${unit name}.service/oauth-secret";
          Tags = k.tags;
          State = "/var/lib/${unit name}/tailnet";
          Plain = k.plain;
        };
        AlertPrefix = k.alertPrefix;
        Notify = k.notify;
        Lease = 45;
        Stop = 25;
      }
    );
  importer =
    name: k:
    lib.getExe (
      pkgs.writeShellApplication {
        name = "${unit name}-import";
        runtimeInputs = [
          config.systemd.package
          pkgs.coreutils
          pkgs.psmisc
          pkgs.sqlite
          pkgs.util-linux
        ];
        runtimeEnv = {
          NAME = name;
          UNIT = unit name;
          SITE = lib.last (lib.splitString "://" k.settings.DOMAIN);
          KEEPER = lib.getExe package;
          SETTINGS = settings name k;
          KEY = voters.keyFile;
        };
        text = builtins.readFile ../vault-keeper-import.sh;
      }
    );
  # Past the keeper nothing is copied before it counts as saved. So on the machine
  # itself only the keeper and root reach the server, for as long as it runs: a rule
  # that stayed would shut out another server at this port.
  port =
    word: k:
    let
      rule = "OUTPUT -o lo -p tcp --dport ${toString k.port} -m owner ! --uid-owner vault-keeper -m owner ! --uid-owner root -j REJECT --reject-with tcp-reset";
    in
    # Without the rule the vault still runs.
    "-+${pkgs.writeShellScript "vault-port-${word}" ''
      while ${pkgs.iptables}/bin/iptables -w -D ${rule} 2>/dev/null; do :; done
      ${lib.optionalString (word == "close") "${pkgs.iptables}/bin/iptables -w -I ${rule}"}
    ''}";
  command =
    name: k:
    pkgs.writeShellScriptBin name ''
      # The usage below; docs/operations/vault-stand-ins.md says when.
      if [ "$(id -u)" != 0 ]; then exec sudo -- "$0" "$@"; fi
      case "''${1:-status}" in
        status | move | here | restart | new-key | copy) ;;
        import) shift; exec ${importer name k} "$@" ;;
        free | leave) exec ${lib.getExe package} "$1" ${settings name k} ${k.oauthIdFile} ${k.oauthSecretFile} ${voters.keyFile} ;;
        *)
          echo "usage: ${name} status | move HOST | here [anyway] | restart | new-key" >&2
          echo "       ${name} copy FOLDER | import FOLDER [CERTIFICATES] | free | leave" >&2
          exit 2
          ;;
      esac
      exec ${lib.getExe package} "''${1:-status}" ${settings name k} "''${2:-}"
    '';
  # Through the vault's own address, as every change: an invitation is saved on
  # another machine before it counts.
  inviter =
    name: k:
    import ./invite.nix {
      inherit pkgs;
      name = "${name}-invite";
      folder = "/run/${unit name}-invite";
      reader = "vault-keeper";
      server =
        if k.plain == "" then
          k.settings.DOMAIN
        else
          "http://127.0.0.1:${lib.last (lib.splitString ":" k.plain)}";
      site = k.settings.DOMAIN;
      restart = "${name} restart";
      inputs = [ (command name k) ];
    };
in
{
  options.mountainous.vaultKeeperPackage = lib.mkOption { type = lib.types.package; };
  options.mountainous.vaultKeepers = lib.mkOption {
    default = { };
    description = "The vaults, by the name they have in the tailnet.";
    type = lib.types.attrsOf (
      lib.types.submodule {
        options = {
          order = lib.mkOption {
            type = lib.types.listOf lib.types.str;
            description = "Who may hold it, the preferred machine first.";
          };
          visitors = lib.mkOption {
            type = lib.types.listOf lib.types.str;
            default = [ ];
            description = "They hand it on by themselves when an earlier machine is ready.";
          };
          package = lib.mkOption { type = lib.types.package; };
          webVault = lib.mkOption {
            type = lib.types.bool;
            default = true;
          };
          settings = lib.mkOption {
            type = lib.types.attrsOf (
              lib.types.oneOf [
                lib.types.str
                lib.types.int
                lib.types.bool
              ]
            );
            default = { };
          };
          port = lib.mkOption { type = lib.types.port; };
          peerPort = lib.mkOption { type = lib.types.port; };
          tags = lib.mkOption {
            type = lib.types.listOf lib.types.str;
            default = [ ];
          };
          oauthIdFile = lib.mkOption { type = lib.types.str; };
          oauthSecretFile = lib.mkOption { type = lib.types.str; };
          credentials = lib.mkOption {
            type = lib.types.listOf lib.types.str;
            default = [ ];
            description = "More LoadCredential lines, for `notify`.";
          };
          environment = lib.mkOption {
            type = lib.types.attrsOf lib.types.str;
            default = { };
          };
          notify = lib.mkOption {
            type = lib.types.str;
            default = "";
            description = "A program that takes a summary and a body.";
          };
          alertPrefix = lib.mkOption {
            type = lib.types.str;
            default = "";
          };
          api = lib.mkOption {
            type = lib.types.str;
            default = "https://api.tailscale.com/api/v2";
          };
          plain = lib.mkOption {
            type = lib.types.str;
            default = "";
            description = "Only for the VM test: an address in the place of a Tailscale node.";
          };
        };
      }
    );
  };

  options.mountainous.vaultKeeperSettings = lib.mkOption {
    type = lib.types.attrsOf lib.types.path;
    readOnly = true;
    default = lib.mapAttrs settings mine;
    description = "The settings of each keeper on this machine. No secret is in them.";
  };

  config = lib.mkIf (mine != { }) {
    users.users.vault-keeper = {
      isSystemUser = true;
      group = "vault-keeper";
    };
    users.groups.vault-keeper = { };
    networking.firewall.interfaces.${voters.interface}.allowedTCPPorts = lib.mapAttrsToList (
      _: k: k.peerPort
    ) mine;

    environment.systemPackages = lib.concatLists (
      lib.mapAttrsToList (name: k: [
        (command name k)
        (inviter name k)
      ]) mine
    );

    systemd.services = lib.mapAttrs' (
      name: k:
      lib.nameValuePair (unit name) {
        description = "Password vault ${name}: one holder among ${lib.concatStringsSep ", " k.order}";
        wantedBy = [ "multi-user.target" ];
        wants = [ "network-online.target" ];
        after = [
          "network-online.target"
          "tailscaled.service"
        ];
        path = [ pkgs.sqlite ];
        inherit (k) environment;
        unitConfig = {
          StartLimitIntervalSec = 0;
          RequiresMountsFor = [ "/var/lib/${unit name}" ];
        };
        serviceConfig = {
          Type = "notify";
          NotifyAccess = "main";
          ExecStartPre = port "close" k;
          ExecStart = "${lib.getExe package} run ${settings name k}";
          ExecStopPost = port "open" k;
          User = "vault-keeper";
          Group = "vault-keeper";
          StateDirectory = unit name;
          StateDirectoryMode = "0700";
          RuntimeDirectory = unit name;
          RuntimeDirectoryMode = "0700";
          UMask = "0077";
          LoadCredential = [
            "key:${voters.keyFile}"
            "oauth-id:${k.oauthIdFile}"
            "oauth-secret:${k.oauthSecretFile}"
          ]
          ++ k.credentials;
          # Vaultwarden is a child in this unit. When the keeper hangs or dies,
          # systemd kills both; it needs no network for that.
          KillMode = "control-group";
          WatchdogSec = "5s";
          WatchdogSignal = "SIGKILL";
          TimeoutStopSec = "50s";
          Restart = "always";
          RestartSec = "1s";
          NoNewPrivileges = true;
          CapabilityBoundingSet = "";
          ProtectSystem = "strict";
          ProtectHome = true;
          PrivateTmp = true;
          PrivateDevices = true;
          ProtectHostname = true;
          ProtectKernelTunables = true;
          ProtectKernelModules = true;
          ProtectKernelLogs = true;
          ProtectControlGroups = true;
          RestrictAddressFamilies = [
            "AF_UNIX"
            "AF_INET"
            "AF_INET6"
            "AF_NETLINK"
          ];
          RestrictNamespaces = true;
          LockPersonality = true;
          RestrictRealtime = true;
          RestrictSUIDSGID = true;
          SystemCallArchitectures = "native";
        };
      }
    ) mine;
  };
}
