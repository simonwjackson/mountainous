# The two ends of a backup that one host sends to another, encrypted: restic
# over SFTP. modules/matrix/matrix-backup.nix and modules/storage/backup/texts-backup.nix use it.
#
# The sender encrypts before it sends, and the store never gets the password.
# The sender signs in with its own SSH host key, as the build federation does,
# to an account that can only use SFTP inside its own directory. It can still
# delete what it sent: whoever is root on the sender can delete the backups.
{ lib }:
let
  # The directory of an account on the store. The repository is `repo` in it,
  # which is `/repo` for the sender.
  homeOf = account: "/var/lib/${account}";
in
{
  inherit homeOf;

  # restic's option for the way from the sender to its account on `store`.
  sftp =
    {
      account,
      store,
      hostKey,
      hostKeyAlias,
    }:
    let
      ssh = lib.concatStringsSep " " [
        "ssh -F /dev/null"
        "-i ${hostKey}"
        "-o IdentitiesOnly=yes"
        "-o BatchMode=yes"
        "-o StrictHostKeyChecking=yes"
        "-o HostKeyAlias=${hostKeyAlias}"
        "-o ConnectTimeout=20"
        "-o ServerAliveInterval=30"
        "${account}@${store}"
        "-s sftp"
      ];
    in
    "sftp.command='${ssh}'";

  # What is wrong with the store's side, for the check of a backup.
  problems =
    {
      account,
      senderKey,
      store,
      host,
    }:
    let
      keys = store.users.users.${account}.openssh.authorizedKeys.keys or [ ];
      want = ok: msg: lib.optional (!ok) "${host}: ${msg}";
      name = store.networking.hostName;
    in
    want (lib.any (lib.hasSuffix senderKey) keys) "${name} does not let ${host} in"
    ++ want (
      lib.all (lib.hasPrefix "restrict ") keys
      && lib.hasInfix "Match User ${account}\n  ChrootDirectory ${homeOf account}\n  ForceCommand internal-sftp\n" store.services.openssh.extraConfig
    ) "the backup account on ${name} can do more than SFTP in its directory"
    ++ want (store.systemd.timers ? "${account}-fresh") "${name} does not notice when backups stop";

  # The configuration of the machine that keeps the backups of `client`. It sees
  # only encrypted data, and says so itself through ntfy when none came for
  # `hours`: that covers a sender that no longer runs at all.
  store =
    {
      account,
      # "Matrix", as in "No new Matrix backup from yari".
      title,
      client,
      clientKey,
      # The unit on the sender that makes the backup.
      unit,
      hours,
      onCalendar,
      notify,
    }:
    {
      config,
      pkgs,
      ...
    }:
    let
      home = homeOf account;
      host = config.networking.hostName;
      secrets = config.sops.secrets;
      fresh = pkgs.writeShellApplication {
        name = "${account}-fresh";
        runtimeInputs = [
          pkgs.coreutils
          pkgs.findutils
          notify
        ];
        text = ''
          # restic adds one file here per snapshot and never rewrites it.
          if [ -n "$(find ${home}/repo/snapshots -type f -mmin -${toString (hours * 60)} -print -quit)" ]; then
            exit 0
          fi
          last=$(find ${home}/repo/snapshots -type f -printf '%TY-%Tm-%Td %TH:%TM UTC\n' | sort | tail -n 1 || true)
          notify send --name ${account}-${host} \
            --summary "No new ${title} backup from ${client}" \
            --body "The newest backup on ${host} is from ''${last:-never}. On ${client}: journalctl -u ${unit}."
          exit 1
        '';
      };
    in
    {
      users.groups.${account} = { };
      users.users.${account} = {
        isSystemUser = true;
        group = account;
        inherit home;
        openssh.authorizedKeys.keys = [ "restrict ${clientKey}" ];
      };
      # sshd wants the root of a chroot to belong to root.
      systemd.tmpfiles.rules = [
        "d ${home} 0755 root root -"
        "d ${home}/repo 0700 ${account} ${account} -"
      ];
      services.openssh.extraConfig = lib.mkAfter ''
        Match User ${account}
          ChrootDirectory ${home}
          ForceCommand internal-sftp
        Match all
      '';

      systemd.services."${account}-fresh" = {
        description = "Report when ${title} backups stop arriving";
        wants = [ "network-online.target" ];
        after = [ "network-online.target" ];
        environment = {
          NOTIFY_URL = config.mountainous.notifications.server;
          NOTIFY_TOKEN_FILE = "%d/token";
          NOTIFY_BUTTON_TOKEN_FILE = "%d/button";
        };
        serviceConfig = {
          Type = "oneshot";
          ExecStart = lib.getExe fresh;
          User = account;
          Group = account;
          LoadCredential = [
            "token:${secrets.notify-agent-token.path}"
            "button:${secrets.notify-button-token.path}"
          ];
          TimeoutStartSec = "5min";
          NoNewPrivileges = true;
          ProtectSystem = "strict";
          ProtectHome = true;
          PrivateTmp = true;
        };
      };
      systemd.timers."${account}-fresh" = {
        wantedBy = [ "timers.target" ];
        timerConfig = {
          OnCalendar = onCalendar;
          Persistent = true;
        };
      };
    };
}
