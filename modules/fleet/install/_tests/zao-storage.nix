# zao's real disk layout on virtual disks. The installer formats it with its own kernel, as the RAM installer does, and
# the installed system starts with zao's series, 7.2.
{
  pkgs,
  diskoLib,
  poolCopies,
}:
let
  layout = import ../../../../disks/zao.nix { inherit (pkgs) lib; };
in
diskoLib.testLib.makeDiskoTest {
  inherit pkgs;
  name = "zao-storage";
  disko-config = { inherit (layout) disko; };
  # The harness replaces the layout's boot settings, so they come here once more.
  extraSystemConfig =
    { pkgs, ... }:
    {
      imports = [
        { inherit (layout) boot services; }
        poolCopies
      ];
      boot.kernelPackages = pkgs.linuxPackages_7_2;
      environment.systemPackages = [
        pkgs.attr
        pkgs.dosfstools
        pkgs.jq
      ];
      environment.etc."storage-health/root-members".text = "ssd.725\nssd.890\n";
      environment.etc."probe.sh".source = ../../../storage/health/storage-health-probe.sh;
      mountainous.poolCopies.one = {
        "/srv/games" = { };
        "/nix/var/nix/builds" = { };
      };
    };
  extraInstallerConfig.boot.supportedFilesystems = [ "bcachefs" ];
  postDisko = "installed_disk_source = machine";
  extraTestScript = ''
    import json
    import pathlib
    import subprocess
    import types

    places = ["/", "/nix", "/home", "/var/lib/korri", "/var/lib/korrid", "/home/korri"]
    all_disks = disks

    def disks(oldmachine, num_disks):
        if not hasattr(oldmachine, "survivor"):
            return all_disks(oldmachine, num_disks)
        return [
            "-drive", f"file={oldmachine.state_dir}/empty{oldmachine.survivor}.qcow2,id=survivor,if=none,werror=report",
            "-device", "virtio-blk-pci,drive=survivor",
        ]

    def look(m, boots):
        m.wait_for_unit("multi-user.target")
        for place in places:
            assert m.succeed(f"findmnt -n -o FSTYPE {place}").strip() == "bcachefs", place
        for boot in boots:
            m.succeed(f"mountpoint {boot}; test -f {boot}/EFI/BOOT/BOOTX64.EFI; test -s {boot}/grub/grub.cfg; find {boot}/kernels -type f | grep .")
        # Where the default kernel of the flake is not zao's series, this says so.
        assert m.succeed("uname -r").startswith("7.2."), "wrong kernel"

    def readable(m, folder):
        """How many files are whole, by the sums made when both disks were there."""
        m.succeed("echo 3 > /proc/sys/vm/drop_caches")
        return int(m.succeed(f"cd {folder} && (sha256sum -c /home/{folder.strip('/').replace('/', '-')}.sums 2>/dev/null || true) | grep -c ': OK$' || true").strip())

    def missing(m):
        """What the alarm would send about the pool."""
        return sorted(l.split("\t")[1] for l in m.succeed("bash /etc/probe.sh zao").splitlines() if l.startswith("bad\t"))

    def failed_units(m):
        return m.succeed("systemctl --failed --no-legend --plain | cut -d' ' -f1").split()

    look(machine, ["/boot", "/boot-secondary"])
    fs = machine.succeed("find /sys/fs/bcachefs -mindepth 1 -maxdepth 1 -type d").strip()

    with subtest("the copies, read back"):
        for option in ["data_replicas", "metadata_replicas"]:
            assert machine.succeed(f"cat {fs}/options/{option}").strip() == "2"
        labels = {machine.succeed(f"cat {dev}/label").strip() for dev in machine.succeed(f"find {fs} -maxdepth 1 -name 'dev-*' -type d").split()}
        assert labels == {"ssd.725", "ssd.890"}, labels
        assert failed_units(machine) == []
        assert missing(machine) == [], missing(machine)
        for folder, wanted, count in [("/var/lib/korri/users", "2", 40), ("/srv/games", "1", 80)]:
            machine.succeed(f"mkdir -p {folder}; cd {folder}; for i in $(seq {count}); do head -c 1500000 /dev/urandom > f$i; done")
            machine.succeed(f"cd {folder}; sha256sum f* > /home/{folder.strip('/').replace('/', '-')}.sums")
            got = machine.succeed(f"getfattr --only-values -n bcachefs_effective.data_replicas {folder}/f1 2>/dev/null || cat {fs}/options/data_replicas").strip()
            assert got == wanted, (folder, got)
        assert machine.succeed("getfattr --only-values -n bcachefs.data_replicas /nix/var/nix/builds").strip() == "1"
        machine.succeed("sync")
        print(machine.succeed("bcachefs fs usage -a / || bcachefs fs usage /"))
        machine.wait_for_unit("bcachefs-scrub-root.timer")

    with subtest("degraded=yes refuses a pool with one-copy files and a member gone; very does not"):
        machine.succeed(
            "cd /home; truncate -s 300M a b; losetup /dev/loop0 a; losetup /dev/loop1 b",
            "bcachefs format --data_replicas=1 --metadata_replicas=2 --uuid=7a0f6e0e-1c1b-4b53-9d0e-0c5a3b1d2e01 /dev/loop0 /dev/loop1",
            "mkdir -p /mnt; mount -t bcachefs /dev/loop0:/dev/loop1 /mnt",
            "for i in $(seq 20); do head -c 1500000 /dev/urandom > /mnt/f$i; done; umount /mnt; losetup -d /dev/loop1",
        )
        refused = machine.fail("mount -t bcachefs -o degraded=yes,missing_dev_timeout=2 /dev/loop0 /mnt 2>&1")
        print(refused)
        machine.succeed("mount -t bcachefs -o degraded=very,missing_dev_timeout=2 /dev/loop0 /mnt; umount /mnt; losetup -d /dev/loop0; rm /home/a /home/b; sync")

    # Each case starts from a copy of the healthy disks.
    healthy = machine
    healthy.shutdown()

    def copy_of(index, folder):
        name = f"empty{index}.qcow2"
        subprocess.check_call([
            "${pkgs.qemu_test}/bin/qemu-img", "convert", "-O", "qcow2",
            str(pathlib.Path(installed_disk_source.state_dir) / name), str(folder / name),
        ])

    lost = {}
    for survivor, boot in [(0, "/boot"), (1, "/boot-secondary")]:
        with subtest(f"disk {survivor} alone: it starts by itself, and what had two copies is whole"):
            case = pathlib.Path(healthy.state_dir) / f"alone-{survivor}"
            case.mkdir()
            copy_of(survivor, case)
            alone = create_test_machine(oldmachine=types.SimpleNamespace(state_dir=case, survivor=survivor), name=f"alone-{survivor}")
            alone.start()
            look(alone, [boot])
            up = float(alone.succeed("cut -d' ' -f1 /proc/uptime"))
            print(f"up after {up} s")
            assert up < 100, up
            print("failed units:", failed_units(alone))
            gone = f"SSD ssd.{['890', '725'][survivor]} of the root pool is missing"
            assert gone in missing(alone), missing(alone)
            assert not alone.succeed("systemctl is-active pool-copies || true").startswith("failed")
            assert readable(alone, "/var/lib/korri/users") == 40
            lost[survivor] = 80 - readable(alone, "/srv/games")
            # 1.5 MB each, in pieces on both disks: so not half of them, but all.
            print(f"one-copy files lost without the other disk: {lost[survivor]} of 80")
            # It takes new work, also of the kind with one copy.
            alone.succeed("echo alone > /var/lib/korri/users/alone; echo alone > /srv/games/alone; sync")
            alone.shutdown()

    assert lost[0] > 0 and lost[1] > 0, lost

    with subtest("the SSD was only loose: it comes back, and nothing is lost"):
        case = pathlib.Path(healthy.state_dir) / "alone-0"
        copy_of(1, case)
        both = create_test_machine(oldmachine=types.SimpleNamespace(state_dir=case), name="both-again")
        both.start()
        look(both, ["/boot", "/boot-secondary"])
        exposure = json.loads(both.succeed("bcachefs fs failure-domains --json /"))
        assert exposure["devices"] == 2 and exposure["offline_devices"] == 0, exposure
        assert not [m for m in missing(both) if "missing" in m], missing(both)
        assert readable(both, "/var/lib/korri/users") == 40
        assert readable(both, "/srv/games") == 80
        both.succeed("grep alone /var/lib/korri/users/alone; grep alone /srv/games/alone")
        both.shutdown()

    with subtest("a new SSD in place of the dead one, with the commands of docs/operations/zao.md"):
        case = pathlib.Path(healthy.state_dir) / "alone-1"
        new = case / "empty0.qcow2"
        subprocess.check_call(["${pkgs.qemu_test}/bin/qemu-img", "create", "-f", "qcow2", str(new), "4G"])
        mend = create_test_machine(oldmachine=types.SimpleNamespace(state_dir=case), name="new-ssd")
        mend.start()
        look(mend, ["/boot-secondary"])
        dead = [d for d in mend.succeed(f"ls {fs} | grep ^dev-").split() if mend.execute(f"test -e {fs}/{d}/block")[0] != 0]
        assert len(dead) == 1, dead
        new_disk = mend.succeed("for d in /dev/vda /dev/vdb; do blkid -p $d >/dev/null || echo $d; done").strip()
        mend.succeed(
            f"printf 'label: gpt\\nsize=2G, type=U, name=disk-zao-725-ESP\\ntype=L, name=disk-zao-725-pool\\n' | sfdisk {new_disk}",
            f"udevadm settle; mkfs.vfat {new_disk}1; bcachefs device add --label=ssd.new / {new_disk}2",
        )
        print(mend.succeed(f"bcachefs device remove --force {dead[0].removeprefix('dev-')} / 2>&1"))
        mend.succeed("timeout 300 bcachefs reconcile wait /")
        print(mend.succeed("bcachefs fs usage /"))
        mend.succeed("udevadm settle; mount /boot; /run/current-system/bin/switch-to-configuration boot; sync")
        assert readable(mend, "/var/lib/korri/users") == 40
        named = mend.succeed("bcachefs damage ls -R /srv/games 2>&1 || true")
        print("damage names", len([l for l in named.splitlines() if "games/f" in l or l.startswith("f")]), "lines, such as:", named[:300])
        print("one-copy files left:", readable(mend, "/srv/games"), "of 80")
        mend.shutdown()

    with subtest("and then it starts from the new SSD alone"):
        last = pathlib.Path(healthy.state_dir) / "new-alone"
        last.mkdir()
        (last / "empty0.qcow2").write_bytes(new.read_bytes())
        end = create_test_machine(oldmachine=types.SimpleNamespace(state_dir=last, survivor=0), name="new-alone")
        end.start()
        look(end, ["/boot"])
        assert readable(end, "/var/lib/korri/users") == 40
        end.shutdown()
  '';
}
