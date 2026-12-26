# dmail-state and texts-restore on a machine with systemd and restic. All texts
# are invented. dmail stands in: the real one needs a modem. This one does what
# the restore must respect: a start makes a messages.db where there is none,
# and deletes the pictures that no text names. The bus starts it for any call.
{ pkgs, tools }:
let
  store = "/var/lib/dmail/store";
  copy = "/var/lib/texts-backup/copy";
  dmail = pkgs.writeShellScript "dmail" ''
    export PATH=${pkgs.sqlite.bin}/bin:${pkgs.coreutils}/bin
    mkdir -p ${store}/mms
    sqlite3 ${store}/messages.db <${./dmail-schema.sql} >/dev/null
    for folder in ${store}/mms/*/; do
      [ -d "$folder" ] || continue
      kept=$(sqlite3 ${store}/messages.db "select count(*) from message_parts where path like '$folder%'")
      [ "$kept" != 0 ] || rm -r "$folder"
    done
    exec sleep infinity
  '';
  bus = pkgs.writeTextDir "share/dbus-1/system-services/org.dmail.service" ''
    [D-BUS Service]
    Name=org.dmail
    Exec=${pkgs.coreutils}/bin/false
    User=root
    SystemdService=dmail.service
  '';
in
pkgs.testers.runNixOSTest {
  name = "texts-restore";
  nodes.phone = {
    services.dbus.packages = [ bus ];
    systemd.services.dmail = {
      wantedBy = [ "multi-user.target" ];
      serviceConfig.ExecStart = dmail;
    };
    systemd.tmpfiles.rules = [ "d ${copy} 0700 root root -" ];
    services.restic.backups.texts = {
      repository = "/var/lib/repo";
      passwordFile = "${pkgs.writeText "password" "a test password"}";
      initialize = true;
      paths = [ copy ];
      backupPrepareCommand = "${tools.dump}/bin/texts-backup-dump ${copy} ${store}";
      timerConfig.OnCalendar = "yearly";
    };
    systemd.services.texts-one-store.serviceConfig = {
      Type = "oneshot";
      ExecStart = "${tools.one-store}/bin/texts-one-store ${store}";
    };
    environment.etc."dmail-schema.sql".source = ./dmail-schema.sql;
    environment.systemPackages = [
      tools.by-hand
      pkgs.sqlite
    ];
  };
  testScript = builtins.readFile ./texts-restore-vm.py;
}
