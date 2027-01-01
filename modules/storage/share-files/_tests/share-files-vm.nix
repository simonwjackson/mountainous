# A real btrfs, the cases of share_cases.py as the account that owns the files, and then the unit as it is.
{ pkgs, layer }:
pkgs.testers.runNixOSTest {
  name = "share-files";
  skipLint = true;
  skipTypeCheck = true;
  nodes.machine = {
    imports = [ layer ];
    users.users.agent = {
      isNormalUser = true;
      uid = 1001;
    };
    environment.systemPackages = [
      pkgs.btrfs-progs
      pkgs.python3
    ];
    boot.supportedFilesystems.btrfs = true;
    virtualisation.emptyDiskImages = [ 20000 ];
    virtualisation.memorySize = 2048;
    mountainous.shareFiles = {
      folders = [ "/disk/work" ];
      user = "agent";
      onCalendar = "2000-01-01";
      notWith = [ "night.service" ];
      notBeside = "/home/agent/state/mover.lock";
    };
    systemd.services.night.serviceConfig.ExecStart = "${pkgs.coreutils}/bin/sleep infinity";
  };
  testScript = ''
    machine.wait_for_unit("multi-user.target")
    machine.succeed("mkfs.btrfs -q -m dup /dev/vdb; mkdir /disk; mount -o compress=zstd:1 /dev/vdb /disk; install -d -o agent /disk/work /disk/cases")
    print(machine.succeed("su agent -c 'python3 ${./share_cases.py} ${../share.py} /disk/cases' 2>&1"))
    machine.succeed("su agent -c 'for d in a b c; do mkdir -p /disk/work/$d/p; done; head -c 30000000 /dev/urandom >/disk/work/a/p/f; cp --reflink=never /disk/work/a/p/f /disk/work/b/p/f'")
    machine.succeed("cp --reflink=never /disk/work/a/p/f /disk/work/c/p/f; chmod 600 /disk/work/c/p/f; sync")
    look = "cd /disk/work; find . -printf '%p %s %m %u %T@ %C@\\n' | sort; find . -type f -print0 | sort -z | xargs -0 sha256sum"
    own = lambda f: int(machine.succeed(f"btrfs filesystem du --raw /disk/work/{f} | awk 'NR==2 {{ print $2 }}'"))
    before = machine.succeed(look)

    with subtest("not beside the nightly copy"):
        machine.succeed("systemctl start night")
        machine.execute("systemctl start share-files")
        assert own("b/p/f") > 0
        machine.succeed("systemctl stop night")

    with subtest("not beside the run that moves folders away"):
        machine.succeed("su - agent -c 'mkdir -p state; touch state/mover.lock'")
        machine.succeed("systemd-run --unit=mover flock /home/agent/state/mover.lock ${pkgs.coreutils}/bin/sleep infinity")
        machine.wait_until_fails("flock -n /home/agent/state/mover.lock true", timeout=20)
        machine.succeed("systemctl start share-files")
        assert own("b/p/f") > 0
        machine.succeed("systemctl stop mover")

    with subtest("the unit shares what is the same, and changes nothing of any file"):
        machine.succeed("systemctl start share-files")
        print(machine.succeed("cat /var/lib/share-files/record.jsonl; systemctl show share-files -p Nice -p Slice -p MemoryMax"))
        assert own("b/p/f") == 0, "not shared"
        assert own("c/p/f") > 0, "a file of somebody else was touched"
        assert machine.succeed(look) == before

    machine.succeed("btrfs scrub start -B /disk; btrfs device stats --check /disk")
  '';
}
