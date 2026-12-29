# Copies of the vault's repository on machines at home, for a day when the store
# is gone. Every host with this layer pulls. One of them can be the vault's own
# host, so checks.vault-backup wants another one too.
#
# No key on the store or on the vault's host grants a write to this account.
{ config, lib, self, ... }:
let
  inherit (config.fleet) hostKeys;
  account = "vault-pull";
  remote = "vault-backup";
  store = "yari";
  clients = lib.attrNames (lib.filterAttrs (_: h: lib.elem account h.layers) config.nixos.hosts);
  alias = "vault-pull-store";
  pull = pkgs: pkgs.writeShellApplication {
    name = account;
    runtimeInputs = [ pkgs.coreutils pkgs.openssh pkgs.rsync ];
    text = builtins.readFile ./vault-pull.sh;
  };
in
{
  nixos.modules.vault-store = { config, lib, pkgs, ... }:
  let
    backups = import ../storage/backup/_lib/backup-store.nix { inherit lib; };
    # The vault's host has a line already, which lets it read too (vault-backup.nix).
    readers = lib.remove config.mountainous.features.vault-store.client clients;
  in {
    users.users.${remote}.openssh.authorizedKeys.keys = map (
      client: ''restrict,command="${backups.readOf pkgs remote}" ${hostKeys.${client}}''
    ) readers;
  };

  nixos.modules.vault-pull = { config, pkgs, lib, ... }@args:
    let
      backups = import ../storage/backup/_lib/backup-store.nix { inherit lib; };
      key = (lib.findFirst (k: k.type == "ed25519") null config.services.openssh.hostKeys).path;
      repo = "${backups.homeOf account}/repo";
    in lib.mkMerge [
      (backups.store {
        inherit account;
        title = "vault";
        client = store;
        clientKey = null;
        unit = "vault-backup-fresh";
        hours = 48;
        onCalendar = "05,17:30";
        notify = self.packages.${pkgs.stdenv.hostPlatform.system}.notify-sync;
      } args)
      {
        programs.ssh.knownHosts.${alias}.publicKey = hostKeys.${store};
        # The emergency kit takes a copy of the repository along (./_emergency-kit). It
        # stays encrypted; the kit's tool gets the password from elsewhere.
        environment.systemPackages = [
          pkgs.restic
          (pkgs.writeShellScriptBin "vault-kit-repo" ''
            exec ${pkgs.gnutar}/bin/tar -C ${repo} -cf - config keys snapshots index data
          '')
        ];
        security.sudo.extraRules = [
          {
            users = [ "simon" ];
            runAs = account;
            commands = [
              {
                command = "/run/current-system/sw/bin/vault-kit-repo \"\"";
                options = [ "NOPASSWD" ];
              }
            ];
          }
        ];
        systemd.services.${account} = {
          after = [ "network-online.target" "tailscaled.service" ];
          wants = [ "network-online.target" ];
          environment.RSYNC_RSH = "ssh -F /dev/null -i %d/identity -o IdentitiesOnly=yes -o BatchMode=yes -o StrictHostKeyChecking=yes -o HostKeyAlias=${alias} -o ConnectTimeout=20";
          serviceConfig = {
            Type = "oneshot";
            User = account;
            LoadCredential = "identity:${key}";
            ExecStart = "${lib.getExe (pull pkgs)} ${repo} ${remote}@${store}:repo";
            ProtectSystem = "strict";
            ReadWritePaths = [ repo ];
            ProtectHome = true;
            NoNewPrivileges = true;
            UMask = "0077";
            TimeoutStartSec = "30min";
          };
        };
        systemd.timers.${account} = {
          wantedBy = [ "timers.target" ];
          timerConfig = { OnCalendar = "04:15"; Persistent = true; };
        };
      }
    ];

  perSystem = { pkgs, ... }: {
    checks.vault-pull = pkgs.runCommand "vault-pull" {
      nativeBuildInputs = [ (pull pkgs) pkgs.restic ];
    } ''
      export HOME=$PWD
      mkdir repo
      echo example > file
      echo dummy > password
      r() { restic --no-cache --password-file password -r "$@"; }
      r source init
      r source backup file
      cat >fake-ssh <<'SH'
      #!${pkgs.runtimeShell}
      shift
      export SSH_ORIGINAL_COMMAND="$*"
      exec ${pkgs.rrsync}/bin/rrsync -ro "$PWD"
      SH
      chmod +x fake-ssh
      export RSYNC_RSH=$PWD/fake-ssh
      vault-pull "$PWD/repo" fake:source
      mv source/snapshots source/removed
      chmod u+w source/config
      echo wrong >source/config
      vault-pull "$PWD/repo" fake:source
      r repo check --read-data
      r repo snapshots --latest 1
      r repo dump latest /file | cmp file -
      touch $out
    '';
  };
}
