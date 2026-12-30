# One voter: a member of the small etcd that knows who holds the vault.
# It keeps no password and no data of the vault, only names, numbers and times.
{
  config,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.mountainous.vaultVoters;
  host = config.networking.hostName;
  me = cfg.machines.${host};
in
{
  options.mountainous.vaultVoters = {
    voters = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      description = "The machines that vote. A majority of them must answer. To add one: the runbook, \"Another voter\".";
    };
    newcomers = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = [ ];
      description = "Voters that joined after the first start. The first ones found each other by this list; these must ask the ones that exist.";
    };
    machines = lib.mkOption {
      type = lib.types.attrsOf lib.types.str;
      description = "The address of every voter and keeper.";
    };
    interface = lib.mkOption {
      type = lib.types.str;
      default = "tailscale0";
    };
    certificates = lib.mkOption {
      type = lib.types.path;
      description = "The folder with HOST.crt of every machine that is trusted.";
    };
    keyFile = lib.mkOption {
      type = lib.types.str;
      default = "/var/lib/vault-keys/key";
    };
    bundle = lib.mkOption {
      type = lib.types.path;
      readOnly = true;
      default = pkgs.runCommand "vault-machines.crt" { } "cat ${cfg.certificates}/*.crt >$out";
    };
    urls = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      readOnly = true;
      default = map (h: "https://${cfg.machines.${h}}:2379") cfg.voters;
    };
  };

  config = lib.mkIf (lib.elem host cfg.voters) {
    assertions = [
      {
        assertion = lib.mod (lib.length cfg.voters) 2 == 1;
        message = "The vault needs an odd number of voters.";
      }
    ];
    services.etcd = {
      enable = true;
      name = host;
      listenClientUrls = [ "https://${me}:2379" ];
      advertiseClientUrls = [ "https://${me}:2379" ];
      listenPeerUrls = [ "https://${me}:2380" ];
      initialAdvertisePeerUrls = [ "https://${me}:2380" ];
      initialCluster = map (h: "${h}=https://${cfg.machines.${h}}:2380") cfg.voters;
      initialClusterToken = "vault";
      initialClusterState = if lib.elem host cfg.newcomers then "existing" else "new";
      clientCertAuth = true;
      peerClientCertAuth = true;
      certFile = "${cfg.certificates}/${host}.crt";
      keyFile = "/run/credentials/etcd.service/key";
      trustedCaFile = "${cfg.bundle}";
      extraConf = {
        # Rakku and Oracle are 95 ms apart (measured 2026-12-30).
        HEARTBEAT_INTERVAL = "500";
        ELECTION_TIMEOUT = "5000";
        AUTO_COMPACTION_MODE = "periodic";
        AUTO_COMPACTION_RETENTION = "1h";
        LOG_LEVEL = "warn";
        # etcd counts the way to the leader and back in the time of a read, and warns
        # at 100 ms: on rakku that was every third second with nothing wrong. Any voter
        # can be the far one, so all have this limit. Half a second is one heartbeat,
        # a tenth of what starts an election. A slow disk has its own warning, at 1 s.
        WARNING_APPLY_DURATION = "500ms";
      };
    };
    systemd.services.etcd = {
      # The tailnet address can come late.
      unitConfig.StartLimitIntervalSec = 0;
      after = [ "tailscaled.service" ];
      serviceConfig = {
        LoadCredential = [ "key:${cfg.keyFile}" ];
        Restart = lib.mkForce "always";
        RestartSec = lib.mkForce "5s";
        MemoryHigh = "300M";
        ProtectSystem = "strict";
        ReadWritePaths = [ config.services.etcd.dataDir ];
        ProtectHome = true;
        PrivateTmp = true;
        NoNewPrivileges = true;
      };
    };
    # etcdctl with this machine's certificate, for the runbook.
    environment.systemPackages = [
      (pkgs.writeShellScriptBin "vault-voters" ''
        exec ${pkgs.etcd}/bin/etcdctl --endpoints https://${me}:2379 --cacert ${cfg.bundle} \
          --cert ${cfg.certificates}/${host}.crt --key ${cfg.keyFile} "$@"
      '')
    ];
    networking.firewall.interfaces.${cfg.interface}.allowedTCPPorts = [
      2379
      2380
    ];
  };
}
