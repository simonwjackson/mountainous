# Korri's saves on a bcachefs pool, over the way they really go: pool-copies makes the folders, snapshots, restic over ssh
# into rclone's append-only server, back again. The store is this same machine.
{
  pkgs,
  layer,
  account,
  backups,
  poolCopies,
}:
pkgs.testers.runNixOSTest {
  name = "korri-saves";
  nodes.machine =
    {
      config,
      lib,
      pkgs,
      ...
    }:
    let
      pool = subdir: {
        device = "/dev/disk/by-uuid/7a0f6e0e-1c1b-4b53-9d0e-0c5a3b1d2e01";
        fsType = "bcachefs";
        options = [
          "X-mount.mkdir"
          "X-mount.subdir=${subdir}"
          "noauto"
        ];
      };
    in
    {
      imports = [
        layer
        poolCopies
      ];
      boot.kernelPackages = pkgs.linuxPackages_7_2;
      boot.supportedFilesystems = [ "bcachefs" ];
      virtualisation.emptyDiskImages = [
        2048
        2048
      ];
      virtualisation.memorySize = 2048;
      virtualisation.fileSystems = {
        "/var/lib/korri" = pool "korri";
        "/var/lib/korrid" = pool "korrid";
        "/home/korri" = pool "home";
        "/var/lib/korri-snapshots" = pool "snapshots";
      };
      # The VM's own root is ext4; on zao it is the pool.
      assertions = lib.mkForce [ ];
      users.users.korri = {
        isNormalUser = true;
        uid = 56774;
      };
      systemd.services.pool-copies.wantedBy = lib.mkForce [ ];
      systemd.timers.pool-copies.wantedBy = lib.mkForce [ ];
      systemd.timers.korri-snapshots.wantedBy = lib.mkForce [ ];
      systemd.timers.korri-saves.wantedBy = lib.mkForce [ ];
      mountainous.poolCopies = {
        one."/var/lib/korri/games" = {
          user = "korri";
          group = "users";
          mode = "0710";
        };
        steamLibraries = [ "/var/lib/korri/users/*/steam/steamapps" ];
      };
      mountainous.korriSaves = {
        keep = 3;
        copy = {
          enable = true;
          store = "localhost";
          passwordFile = "/root/password";
          storeKey = "ssh-ed25519 unused";
        };
      };
      programs.ssh.knownHosts = lib.mkForce { };
      environment.systemPackages = [
        pkgs.attr
        pkgs.jq
        pkgs.restic
      ];
      services.openssh.enable = true;
      users.groups.${account} = { };
      users.users.${account} = {
        isSystemUser = true;
        group = account;
        home = backups.homeOf account;
        shell = pkgs.bashInteractive;
      };
      systemd.tmpfiles.rules = [
        "d ${backups.homeOf account} 0755 root root -"
        "d ${backups.homeOf account}/repo 0700 ${account} ${account} -"
      ];
    };
  testScript = ''
    machine.wait_for_unit("sshd.service")
    machine.succeed(
        "bcachefs format --data_replicas=2 --metadata_replicas=2 --uuid=7a0f6e0e-1c1b-4b53-9d0e-0c5a3b1d2e01 /dev/vdb /dev/vdc",
        "udevadm settle; mkdir /mnt; mount -t bcachefs /dev/vdb:/dev/vdc /mnt",
        "for one in korri korrid home snapshots; do bcachefs subvolume create /mnt/$one; done",
        "umount /mnt",
    )
    for place in ["/var/lib/korri", "/var/lib/korrid", "/home/korri", "/var/lib/korri-snapshots"]:
        machine.succeed(f"mount {place}")
    copies = lambda path: machine.succeed(f"getfattr --only-values -n bcachefs_effective.data_replicas {path} || echo 2").strip()

    with subtest("one copy for the games, two for the saves, also between Steam's games"):
        steam = "/var/lib/korri/users/me/steam/steamapps"
        machine.succeed(f"install -d -o korri -g users {steam} {steam}/common/old {steam}/compatdata; echo old > {steam}/common/old/f")
        machine.succeed("systemctl start pool-copies")
        machine.succeed("echo rom > /var/lib/korri/games/rom")
        assert machine.succeed("stat -c '%U:%G %a' /var/lib/korri/games").strip() == "korri:users 710"
        assert copies("/var/lib/korri/games/rom") == "1"
        machine.succeed(f"echo save > {steam}/compatdata/save")
        assert copies(f"{steam}/compatdata/save") == "2"
        assert copies(f"{steam}/common/old/f") == "1"
        # A finished download moves as Steam moves it.
        machine.succeed(f"mkdir {steam}/downloading/7; echo game > {steam}/downloading/7/f")
        machine.succeed(f"${pkgs.python3}/bin/python3 -c 'import os; os.rename(\"{steam}/downloading/7\", \"{steam}/common/7\")'")
        assert machine.succeed(f"stat -c %U {steam}/downloading").strip() == "korri"
        machine.succeed("systemctl start pool-copies")

    with subtest("a snapshot has the saves of all three places, and no games"):
        machine.succeed("echo first > /var/lib/korri/users/me/progress; echo id > /var/lib/korrid/identity; echo set > /home/korri/settings")
        machine.succeed("mkdir /home/korri/.cache; echo junk > /home/korri/.cache/junk")
        machine.succeed("systemctl start korri-snapshots")
        one = "/var/lib/korri-snapshots/" + machine.succeed("ls /var/lib/korri-snapshots").strip()
        machine.succeed(f"grep first {one}/korri/users/me/progress; grep id {one}/korrid/identity; grep set {one}/home/settings")
        machine.fail(f"test -e {one}/korri/games/rom")
        machine.fail(f"touch {one}/korri/new")

    with subtest("no store: an error, and none is made"):
        machine.succeed("echo secret > /root/password")
        machine.succeed(
            "mkdir -p /etc/ssh/authorized_keys.d; printf 'restrict,command=\"%s\" %s\\n' '${backups.serveOf pkgs account}' \"$(cat /etc/ssh/ssh_host_ed25519_key.pub)\" > /etc/ssh/authorized_keys.d/${account}",
            "mkdir -p /root/.ssh; echo \"korri-saves-store $(cut -d' ' -f1,2 /etc/ssh/ssh_host_ed25519_key.pub)\" > /root/.ssh/known_hosts",
        )
        machine.fail("systemctl start korri-saves")
        machine.succeed("journalctl -u korri-saves | grep -q 'NO STORE'")
        machine.succeed("systemctl reset-failed; restic-korri init")

    with subtest("copy, lose, bring back"):
        machine.succeed("sleep 1; systemctl start korri-saves")
        assert machine.succeed("restic-korri snapshots --json | jq length").strip() == "1"
        names = machine.succeed("restic-korri ls latest")
        for wanted in ["/korri/users/me/progress", "/korri/users/me/steam/steamapps/compatdata/save", "/korrid/identity", "/home/settings"]:
            assert wanted in names, names
        for left_out in ["steamapps/common", "games/rom", "junk"]:
            assert left_out not in names, names
        machine.succeed("rm -r /var/lib/korri/users; restic-korri restore latest --target /root/back")
        machine.succeed("grep first /root/back/korri/users/me/progress; grep save /root/back/korri/users/me/steam/steamapps/compatdata/save")
        # Whoever is root here can add and not take away.
        machine.fail("restic-korri forget latest --prune")
        assert machine.succeed("restic-korri snapshots --json | jq length").strip() == "1"

    with subtest("the oldest go, and what a killed run left goes too"):
        machine.succeed("mkdir /var/lib/korri-snapshots/.new; bcachefs subvolume snapshot -r /home/korri /var/lib/korri-snapshots/.new/home")
        for _ in range(4):
            machine.succeed("sleep 1; systemctl start korri-snapshots")
        assert machine.succeed("ls -A /var/lib/korri-snapshots | grep -vx .lock | wc -l").strip() == "3"

    with subtest("a place that is not mounted: no snapshot, and none of the good ones goes"):
        before = machine.succeed("ls /var/lib/korri-snapshots")
        machine.fail(
            "SNAPSHOTS=/var/lib/korri-snapshots KEEP=1 SOURCES=$'korri /var/lib/korri\\nkorrid /root' "
            "bash -euo pipefail ${../korri-saves.sh} snapshot"
        )
        assert machine.succeed("ls /var/lib/korri-snapshots") == before
  '';
}
