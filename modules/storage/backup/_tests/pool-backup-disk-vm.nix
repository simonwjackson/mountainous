# The handle rule of pool_backup_disk.py on virtual USB disks: a disk drops off at
# each step between the check and the last write, and another disk, here a member
# of the pool, takes its name. Not one byte of that other disk may change.
{ pkgs }:
let
  bytes = 536870912;
  uuid = "0b7e9a52-6b1d-4c1e-9f0a-7a0c6b1e0011";
  config = pkgs.writeText "pool-backup.json" (
    builtins.toJSON {
      idPrefix = "usb-QEMU_QEMU_HARDDISK_";
      idSuffix = "-0:0";
      inherit bytes;
      disks.one = {
        serial = "SERIAL-ONE";
        inherit uuid;
      };
    }
  );
  # An ATA disk, and a second name that lies about whose it is.
  ataConfig = pkgs.writeText "pool-backup-ata.json" (
    builtins.toJSON {
      idPrefix = "ata-QEMU_HARDDISK_";
      idSuffix = "";
      inherit bytes;
      disks.one = {
        serial = "WD-ATA1";
        inherit uuid;
      };
      disks.two = {
        serial = "WD-ATA2";
        inherit uuid;
      };
    }
  );
  # The real program, held at one step until the test lets it go on.
  held = pkgs.writeText "held.py" ''
    import importlib.util, os, sys, time
    from pathlib import Path

    folder, at, *arguments = sys.argv[1:]
    sys.path.insert(0, folder)
    import pool_backup_disk as disks

    def step(what):
        print("+", what, flush=True)
        if what == at:
            Path("/tmp/held").touch()
            while not Path("/tmp/go").exists():
                time.sleep(0.1)

    disks.step = step
    if arguments[0] in ("mount", "busy"):
        config = {"idPrefix": "usb-QEMU_QEMU_HARDDISK_", "idSuffix": "-0:0", "bytes": ${toString bytes}}
        with disks.mounted(config, "SERIAL-ONE", "${uuid}", Path("/run/one")) as place:
            (place / "written").write_text("x")
            still_open = open(place / "written") if arguments[0] == "busy" else None
    else:
        spec = importlib.util.spec_from_file_location("format", folder + "/pool-backup-format.py")
        program = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(program)
        program.main(arguments)
  '';
  source = pkgs.lib.fileset.toSource {
    root = ../.;
    fileset = pkgs.lib.fileset.unions [
      ../pool-backup-format.py
      ../pool_backup_disk.py
      ../pool_backup_smart.py
    ];
  };
in
pkgs.testers.runNixOSTest {
  name = "pool-backup-disk";
  nodes.machine =
    { pkgs, ... }:
    {
      virtualisation.memorySize = 2048;
      virtualisation.qemu.options = [
        "-device qemu-xhci,id=usb"
        "-device ahci,id=sata"
        "-drive if=none,id=satadisk,driver=null-co,read-zeroes=on,size=${toString bytes}"
        "-device ide-hd,drive=satadisk,bus=sata.0,serial=WD-ATA1"
      ];
      environment.variables = {
        POOL_BACKUP_CONFIG = "${config}";
        PYTHONDONTWRITEBYTECODE = "1";
      };
      environment.systemPackages = [
        pkgs.e2fsprogs
        pkgs.python3
        pkgs.smartmontools
      ];
    };
  testScript = ''
    import hashlib, os

    link = "/dev/disk/by-id/usb-QEMU_QEMU_HARDDISK_{}-0:0"
    confirm = "SERIAL-ONE --confirm erase-unknown-SERIAL-ONE"
    images = {}

    def image(name, content=b""):
        images[name] = os.path.join(os.getcwd(), f"{name}.img")
        with open(images[name], "wb") as f:
            f.write(content)
            f.truncate(${toString bytes})

    def digest(name):
        with open(images[name], "rb") as f:
            return hashlib.file_digest(f, "sha256").hexdigest()

    def plug(name, serial):
        machine.send_monitor_command(f"drive_add 0 if=none,id=d{name},format=raw,file={images[name]}")
        machine.send_monitor_command(f"device_add usb-storage,bus=usb.0,id=u{name},drive=d{name},serial={serial}")
        machine.wait_until_succeeds(f"test -b {link.format(serial)}", timeout=60)
        machine.succeed("udevadm settle")

    def unplug(name, serial):
        machine.send_monitor_command(f"device_del u{name}")
        machine.wait_until_fails(f"test -b {link.format(serial)}", timeout=60)
        machine.succeed("sleep 1")

    def name_of(serial):
        return machine.succeed(f"readlink -f {link.format(serial)}").strip()

    def start(at, arguments):
        machine.succeed("rm -f /tmp/held /tmp/go /tmp/code /tmp/said")
        machine.succeed(
            f"(python3 ${held} ${source} '{at}' {arguments} </dev/null >/tmp/said 2>&1 && echo 0 >/tmp/code || echo $? >/tmp/code) >/dev/null 2>&1 &"
        )
        machine.wait_until_succeeds("test -e /tmp/held", timeout=60)

    def finish():
        machine.succeed("touch /tmp/go")
        machine.wait_until_succeeds("test -s /tmp/code", timeout=120)
        said = machine.succeed("cat /tmp/said")
        print(said)
        return int(machine.succeed("cat /tmp/code")), said

    # A disk of the pool: a partition with a file system, and data all over it.
    image("one")
    image("member", os.urandom(${toString bytes}))
    machine.start()
    machine.wait_for_unit("multi-user.target")

    with subtest("without a handle the kernel gives the name to the next disk"):
        plug("one", "SERIAL-ONE")
        name = name_of("SERIAL-ONE")
        unplug("one", "SERIAL-ONE")
        plug("member", "SERIAL-MEMBER")
        assert name_of("SERIAL-MEMBER") == name, "this test shows nothing here"
        machine.succeed(f"echo 'type=linux' | sfdisk --quiet --label gpt {name}; udevadm settle; mkfs.ext4 -q -F {name}1; sync")
        unplug("member", "SERIAL-MEMBER")
    before = digest("member")

    def takes_the_name(name):
        """The member arrives and gets every name that the dropped disk had."""
        plug("member", "SERIAL-MEMBER")
        member = name_of("SERIAL-MEMBER")
        assert member != name, "the kernel gave the name away although the disk is held open"
        # The kernel does not do it, so do it by hand: the worst case.
        for part in ("", "1"):
            numbers = machine.succeed(f"stat -c '%Hr %Lr' {member}{part}").strip()
            machine.succeed(f"rm -f {name}{part}; mknod {name}{part} b {numbers}")
        machine.succeed(f"ln -sfn {name} {link.format('SERIAL-ONE')}; ln -sfn {name}1 {link.format('SERIAL-ONE')}-part1")

    def give_back(name):
        machine.succeed(f"rm -f {name} {name}1 {link.format('SERIAL-ONE')} {link.format('SERIAL-ONE')}-part1; sync")
        unplug("member", "SERIAL-MEMBER")

    steps = ["erase the old file systems", "write the partition table", "read the partition table",
             "open the partition", "make the file system"]
    for at in steps:
        with subtest(f"format: another disk takes the name before the step: {at}"):
            plug("one", "SERIAL-ONE")
            name = name_of("SERIAL-ONE")
            start(at, confirm)
            unplug("one", "SERIAL-ONE")
            takes_the_name(name)
            code, said = finish()
            assert code != 0 and "it broke off" in said, said
            give_back(name)
            assert digest("member") == before, f"the other disk changed at: {at}"

    with subtest("format: the name is taken before the disk is opened"):
        plug("member", "SERIAL-MEMBER")
        machine.succeed(f"ln -sfn {name_of('SERIAL-MEMBER')} {link.format('SERIAL-ONE')}")
        said = machine.fail(f"python3 ${held} ${source} none {confirm} 2>&1")
        assert "says its serial number is SERIAL-MEMBER" in said, said
        machine.succeed(f"rm {link.format('SERIAL-ONE')}")
        unplug("member", "SERIAL-MEMBER")
        assert digest("member") == before

    with subtest("format: a disk that came back is not the one that was checked"):
        plug("one", "SERIAL-ONE")
        start("write the partition table", confirm)
        unplug("one", "SERIAL-ONE")
        plug("one", "SERIAL-ONE")
        code, said = finish()
        assert code != 0 and "it broke off" in said, said

    def shim(tool, body):
        machine.succeed(f"mkdir -p /tmp/shim; printf '#!/bin/sh\\n{body}\\n' > /tmp/shim/{tool}; chmod +x /tmp/shim/{tool}")

    with subtest("format: undisturbed it works, and the next look sees the backup disk"):
        machine.succeed("python3 ${held} ${source} none " + confirm)
        machine.succeed(f"udevadm settle; test \"$(blkid -p -o value -s UUID {link.format('SERIAL-ONE')}-part1)\" = ${uuid}")
        for arguments in ("SERIAL-ONE", confirm, "SERIAL-ONE --confirm wipe-SERIAL-ONE"):
            assert "holds a pool backup" in machine.fail(f"python3 ${held} ${source} none {arguments} 2>&1")

    with subtest("format: when blkid gives no clear answer, the backup disk is not taken for an empty one"):
        whole = digest("one")
        for code in (4, 8):
            shim("blkid", f"exit {code}")
            for arguments in ("SERIAL-ONE", confirm):
                said = machine.fail(f"PATH=/tmp/shim:$PATH python3 ${held} ${source} none {arguments} 2>&1")
                assert "not clear what the disk holds" in said, said
        machine.succeed("rm -r /tmp/shim")
        assert digest("one") == whole
        unplug("one", "SERIAL-ONE")

    with subtest("format: a damaged backup disk is not wiped with the word for a known one"):
        whole = digest("one")
        plug("one", "SERIAL-ONE")
        part = link.format("SERIAL-ONE") + "-part1"
        machine.succeed(f"dd if={part} of=/tmp/head bs=8K count=1; dd if=/dev/zero of={part} bs=8K count=1 conv=fsync")
        said = machine.succeed("python3 ${held} ${source} none SERIAL-ONE")
        machine.fail("python3 ${held} ${source} none SERIAL-ONE --confirm wipe-SERIAL-ONE")
        assert "NOTHING KNOWN" in said and "erase-unknown-SERIAL-ONE" in said, said
        machine.succeed(f"dd if=/tmp/head of={part} bs=8K count=1 conv=fsync")
        unplug("one", "SERIAL-ONE")
        assert digest("one") == whole

    for at in ["check the file system", "mount the file system"]:
        with subtest(f"backup: another disk takes the name before the step: {at}"):
            plug("one", "SERIAL-ONE")
            name = name_of("SERIAL-ONE")
            start(at, "mount")
            unplug("one", "SERIAL-ONE")
            takes_the_name(name)
            code, said = finish()
            assert code != 0, said
            give_back(name)
            assert digest("member") == before, f"the other disk changed at: {at}"
            machine.fail("test -e /run/one/written")

    with subtest("backup: a check of the file system that is killed or finds damage mounts nothing"):
        plug("one", "SERIAL-ONE")
        for body in ("kill -9 $$", "exit 4"):
            shim("e2fsck", body)
            said = machine.fail("PATH=/tmp/shim:$PATH python3 ${held} ${source} none mount 2>&1")
            assert "not checked to the end" in said, said
            machine.fail("test -e /run/one/written")
        machine.succeed("rm -r /tmp/shim")
        unplug("one", "SERIAL-ONE")

    with subtest("backup: undisturbed it mounts, writes and unmounts"):
        plug("one", "SERIAL-ONE")
        machine.succeed("python3 ${held} ${source} none mount; test -z \"$(ls /run/one)\"")
        machine.succeed(f"mkdir -p /mnt; mount -o ro {link.format('SERIAL-ONE')}-part1 /mnt; test -e /mnt/written; umount /mnt")

    with subtest("backup: an unmount that fails is a problem, not a good run"):
        said = machine.fail("python3 ${held} ${source} none busy 2>&1")
        assert "did not unmount cleanly" in said, said

    with subtest("an ATA disk, as the real ones, gives its serial number and self-test state through the handle"):
        ask = "POOL_BACKUP_CONFIG=${ataConfig} python3 ${source}/pool-backup-format.py WD-ATA1 2>&1"
        ata = "/dev/disk/by-id/ata-QEMU_HARDDISK_WD-ATA1"
        said = machine.fail(ask)
        assert "no finished long self-test" in said, said
        machine.succeed(f"smartctl -d sat -t short {ata}")
        assert "not a long one" in machine.fail(ask)
        machine.succeed(f"smartctl -d sat -t long {ata}")
        said = machine.succeed(ask)
        assert "WD-ATA1: ${toString bytes} bytes, holds NOTHING KNOWN" in said, said
        warm = machine.succeed(f"cd ${source}; python3 -c 'import pool_backup_smart as s; print(s.of_disk(\"{ata}\", True), s.of_disk(\"/dev/vda\"))'")
        assert warm.split()[0].isdigit() and warm.split()[1] == "None", warm
        machine.succeed("ln -s ata-QEMU_HARDDISK_WD-ATA1 /dev/disk/by-id/ata-QEMU_HARDDISK_WD-ATA2")
        said = machine.fail("POOL_BACKUP_CONFIG=${ataConfig} python3 ${source}/pool-backup-format.py WD-ATA2 2>&1")
        assert "says its serial number is WD-ATA1, not WD-ATA2" in said, said
  '';
}
