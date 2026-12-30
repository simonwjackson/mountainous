# The two ends of a backup that one host sends to another, encrypted: restic
# over SFTP. modules/matrix/matrix-backup.nix, modules/storage/backup/texts-backup.nix and
# modules/storage/backup/state-backup.nix use it.
#
# The sender encrypts before it sends, and the store never gets the password.
# The sender signs in with its own SSH host key, as the build federation does,
# to an account that can only use SFTP inside its own directory. It can still
# delete what it sent: whoever is root on the sender can delete the backups.
#
# With `appendOnly` it cannot: the account answers only with rclone's restic
# server, which adds files and never changes or deletes one (locks aside). Then
# nothing on the sender can thin the old backups out either; that is a job for
# somebody with the password on the store.
{ lib }:
let
  # The directory of an account on the store. The repository is `repo` in it,
  # which is `/repo` for the sender.
  homeOf = account: "/var/lib/${account}";
  # What an append-only account answers with, and nothing else.
  serveOf =
    pkgs: account:
    "${lib.getExe pkgs.rclone} serve restic --stdio --append-only ${homeOf account}/repo";
  # What an account answers with to somebody who only copies the repository away.
  readOf = pkgs: account: "${pkgs.rrsync}/bin/rrsync -ro ${homeOf account}";
  # Both, for a sender that also copies the repository away. sshd takes the first
  # line with a key, so one key cannot have two lines with a command each.
  serveOrReadOf =
    pkgs: account:
    "case $SSH_ORIGINAL_COMMAND in rsync\\ *) exec ${readOf pkgs account};; *) exec ${serveOf pkgs account};; esac";
  # ssh's options for the way there, for sftp too.
  optionsOf =
    hostKey: hostKeyAlias:
    lib.concatStringsSep " " [
      "-F /dev/null"
      "-i ${hostKey}"
      "-o IdentitiesOnly=yes"
      "-o BatchMode=yes"
      "-o StrictHostKeyChecking=yes"
      "-o HostKeyAlias=${hostKeyAlias}"
      "-o ConnectTimeout=20"
      "-o ServerAliveInterval=30"
    ];
  # sshd punishes a whole address for each sign-in that breaks off, and drops all that comes from it for 15 s and more. When fuji is full, its
  # build launcher breaks off its own, and the copies went with them (aka, 2026-12-29). Only addresses of the tailnet; the key is asked as ever.
  exempt.PerSourcePenaltyExemptList = "100.64.0.0/10,fd7a:115c:a1e0::/48";
in
{
  inherit
    exempt
    homeOf
    optionsOf
    serveOf
    readOf
    serveOrReadOf
    ;

  # Puts itself before restic: tries again when the store does not answer.
  patient =
    pkgs:
    lib.getExe (
      pkgs.writeShellApplication {
        name = "patient";
        runtimeInputs = [
          pkgs.coreutils
          pkgs.gnugrep
        ];
        text = builtins.readFile ./patient.sh;
      }
    );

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
        "ssh ${optionsOf hostKey hostKeyAlias}"
        "${account}@${store}"
        "-s sftp"
      ];
    in
    "sftp.command='${ssh}'";

  # The same way for an `appendOnly` store: restic talks to the rclone there.
  appendOnly =
    {
      account,
      store,
      hostKey,
      hostKeyAlias,
    }:
    let
      ssh = lib.concatStringsSep " " [
        "ssh ${optionsOf hostKey hostKeyAlias}"
        "${account}@${store}"
      ];
    in
    "rclone.program=${ssh}";

  # What is wrong with the store's side, for the check of a backup.
  problems =
    {
      account,
      senderKey,
      store,
      host,
      appendOnly ? false,
      readerKeys ? [ ],
    }:
    let
      keys = store.users.users.${account}.openssh.authorizedKeys.keys or [ ];
      want = ok: msg: lib.optional (!ok) "${host}: ${msg}";
      name = store.networking.hostName;
    in
    want (lib.any (lib.hasSuffix senderKey) keys) "${name} does not let ${host} in"
    # sshd takes the first line with the key and never looks at a second one.
    ++ want (lib.allUnique (
      # The key itself, whatever stands before and after it.
      map (line: lib.head (builtins.match ".*(ssh-[a-z0-9-]+ [A-Za-z0-9+/=]+).*" line)) keys
    )) "a key stands on two lines of ${account} on ${name}, and only the first counts"
    ++ want (
      if appendOnly then
        lib.all (k: lib.hasPrefix "restrict,command=\"" k && (
          (lib.hasSuffix senderKey k && lib.hasInfix "--append-only" k)
          || (lib.any (r: lib.hasSuffix r k) readerKeys && lib.hasInfix "/rrsync -ro ${homeOf account}\" " k)
        )) keys
      else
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
      hours ? null,
      # Instead of hours. The look then comes often, so it speaks at once and after that once an hour.
      minutes ? null,
      onCalendar,
      notify,
      appendOnly ? false,
      # With `appendOnly`: the sender also copies the repository away, with the same key.
      readToo ? false,
    }:
    {
      config,
      pkgs,
      ...
    }:
    let
      home = homeOf account;
      serve = (if readToo then serveOrReadOf else serveOf) pkgs account;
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
          if [ -n "$(find ${home}/repo/snapshots -type f -mmin -${
            toString (if minutes != null then minutes else hours * 60)
          } -print -quit)" ]; then
            rm -f "$STATE_DIRECTORY/said"
            exit 0
          fi
          last=$(find ${home}/repo/snapshots -type f -printf '%TY-%Tm-%Td %TH:%TM UTC\n' | sort | tail -n 1 || true)
          # Not at each look again. A look that has nothing to say still fails, so the unit shows it.
          [ -z "$(find "$STATE_DIRECTORY/said" -mmin -55 2>/dev/null)" ] || exit 1
          touch "$STATE_DIRECTORY/said"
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
        # A local pull needs the age check but accepts no SSH key.
        openssh.authorizedKeys.keys = lib.optional (clientKey != null)
          (if appendOnly then "restrict,command=\"${serve}\" ${clientKey}" else "restrict ${clientKey}");
        # sshd starts the command of a key through the account's shell.
        shell = lib.mkIf appendOnly pkgs.bashInteractive;
      };
      # sshd wants the root of a chroot to belong to root.
      systemd.tmpfiles.rules = [
        "d ${home} 0755 root root -"
        "d ${home}/repo 0700 ${account} ${account} -"
      ];
      services.openssh.settings = exempt;
      services.openssh.extraConfig = lib.mkIf (!appendOnly && clientKey != null) (
        lib.mkAfter ''
          Match User ${account}
            ChrootDirectory ${home}
            ForceCommand internal-sftp
          Match all
        ''
      );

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
          StateDirectory = "${account}-fresh";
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
