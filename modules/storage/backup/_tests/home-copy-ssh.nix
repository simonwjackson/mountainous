# home-copy-work.sh over the way it really goes: restic, ssh with the host's key, the account's fixed command, rclone's append-only server.
{
  lib,
  pkgs,
  backups,
}:
let
  account = "home-copy-work";
  way = backups.appendOnly {
    inherit account;
    store = "localhost";
    hostKey = "/root/key";
    hostKeyAlias = "store";
  };
in
pkgs.testers.runNixOSTest {
  name = "home-copy-ssh";
  nodes.machine = {
    services.openssh.enable = true;
    users.groups.${account} = { };
    users.users.${account} = {
      isSystemUser = true;
      group = account;
      home = backups.homeOf account;
      shell = pkgs.bashInteractive;
    };
    users.users.u.isNormalUser = true;
    systemd.tmpfiles.rules = [
      "d ${backups.homeOf account} 0755 root root -"
      "d ${backups.homeOf account}/repo 0700 ${account} ${account} -"
    ];
    environment.systemPackages = [
      pkgs.git
      pkgs.jq
      (import ../_lib/restic-record-path.nix pkgs)
      (pkgs.writeShellScriptBin "restic-work" ''
        export RESTIC_PASSWORD=test RESTIC_CACHE_DIR=/root/cache
        [ "$1" != backup ] || [ ! -e /root/vanish ] || rm -f "$(cat /root/vanish)"
        exec restic -r rclone: -o ${lib.escapeShellArg way} "$@"
      '')
    ];
  };
  testScript = ''
    machine.wait_for_unit("sshd.service")
    print(machine.succeed("SCRIPT=${../home-copy-work.sh} SERVE='${backups.serveOf pkgs account}' HOMEOF=${backups.homeOf account} bash ${./home-copy-ssh.sh} 2>&1"))
  '';
}
