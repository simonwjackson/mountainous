# pool-backup on virtual USB disks, with a real bcachefs pool, a real ntfy hub and
# the real storage probe: format, first backup, a change, checks, restore, a disk
# that is missing, one that is pulled out during a run, wrong disks, no pool, and
# a restore on a second machine that has nothing but the disk and the passphrase.
# The tokens, the hash and the passphrase are for this test only.
{
  pkgs,
  backupModule,
  alertModule,
  notify,
}:
let
  hash = "$2b$10$RA9/xgrcLGfuGc1/ubI5B.A73gvz8ctg7nDMdVJT.nReChegZaMvy";
  alertToken = "tk_alertsfixture0000000000000000";
  readerToken = "tk_readerfixture0000000000000000";
  buttonToken = "tk_buttonfixture0000000000000000";
  passphrase = "only-for-this-test";
  newPassphrase = "another-one-for-this-test";
  # Two disks, as a pool of one has no UUID in /sys/fs/bcachefs.
  poolUuid = "0b7e9a52-6b1d-4c1e-9f0a-7a0c6b1e0002";
  # Exact size of the two good disks; the third is one sector too large.
  bytes = 1610612736;
in
pkgs.testers.runNixOSTest {
  name = "pool-backup";
  nodes.machine =
    { pkgs, ... }:
    {
      imports = [
        backupModule
        alertModule
      ];
      virtualisation.memorySize = 3072;
      virtualisation.cores = 2;
      virtualisation.diskSize = 4096;
      virtualisation.emptyDiskImages = [
        1536
        1536
      ];
      virtualisation.qemu.options = [ "-device qemu-xhci,id=usb" ];
      boot.supportedFilesystems = [ "bcachefs" ];
      virtualisation.fileSystems."/srv/pool" = {
        device = "/dev/disk/by-uuid/${poolUuid}";
        fsType = "bcachefs";
        options = [ "noauto" ];
      };
      environment.etc = {
        "passphrase".text = passphrase;
        "alert-token".text = alertToken;
        "button-token".text = buttonToken;
        "ntfy-auth.env".text = ''
          NTFY_AUTH_USERS=storage-alerts:${hash}:user,reader:${hash}:user,button:${hash}:user
          NTFY_AUTH_ACCESS=storage-alerts:notify:wo,storage-alerts:notify-ctl:deny,reader:notify:rw,button:notify:deny,button:notify-ctl:wo
          NTFY_AUTH_TOKENS=storage-alerts:${alertToken}:alerts,reader:${readerToken}:reader,button:${buttonToken}:button
        '';
      };
      services.ntfy-sh = {
        enable = true;
        environmentFile = "/etc/ntfy-auth.env";
        settings = {
          base-url = "http://localhost:2586";
          listen-http = ":2586";
          cache-file = "/var/lib/ntfy-sh/cache.db";
          auth-file = "/var/lib/ntfy-sh/auth.db";
          auth-default-access = "deny-all";
          cache-batch-size = 0;
          cache-batch-timeout = "0s";
          visitor-request-limit-exempt-hosts = "0.0.0.0/0";
        };
      };
      mountainous.features.storage-alerts = {
        enable = true;
        profile = "fixture";
        inherit notify;
        url = "http://localhost:2586";
        tokenFile = "/etc/alert-token";
        buttonTokenFile = "/etc/button-token";
      };
      # Only the test starts anything.
      systemd.timers.storage-alert.enable = false;
      systemd.timers.pool-backup.enable = false;
      mountainous.features.pool-backup = {
        pool = {
          mountPoint = "/srv/pool";
          uuid = poolUuid;
        };
        sources = [
          "folder"
          "notes.txt"
        ];
        idPrefix = "usb-QEMU_QEMU_HARDDISK_";
        idSuffix = "-0:0";
        inherit bytes;
        minFreePercent = 1;
        reserve = "10M";
        dataParts = 2;
        restoreBytes = 50000000;
        disks = {
          one = {
            serial = "SERIAL-ONE";
            uuid = "0b7e9a52-6b1d-4c1e-9f0a-7a0c6b1e0011";
            checkDay = "Sat";
          };
          two = {
            serial = "SERIAL-TWO";
            uuid = "0b7e9a52-6b1d-4c1e-9f0a-7a0c6b1e0022";
            checkDay = "Tue";
          };
          big = {
            serial = "SERIAL-BIG";
            uuid = "0b7e9a52-6b1d-4c1e-9f0a-7a0c6b1e0033";
            checkDay = "Wed";
          };
        };
        passphraseFile = "/etc/passphrase";
      };
      environment.systemPackages = [
        pkgs.bindfs
        pkgs.curl
      ];
      programs.fuse.enable = true;
      users.users.guest.isNormalUser = true;
    };

  # Some other Linux: no module of ours, no secret, no key file.
  nodes.stranger =
    { pkgs, ... }:
    {
      virtualisation.qemu.options = [ "-device qemu-xhci,id=usb" ];
      environment.systemPackages = [ pkgs.borgbackup ];
    };

  testScript = ''
    import json, os, time

    images = {}

    def plug(vm, name, serial, slow=False):
        limit = ",throttling.bps-write=8000000" if slow else ""
        vm.send_monitor_command(f"drive_add 0 if=none,id=d{name},format=raw,file={images[name]}{limit}")
        vm.send_monitor_command(f"device_add usb-storage,bus=usb.0,id=u{name},drive=d{name},serial={serial}")
        vm.wait_until_succeeds(f"test -b /dev/disk/by-id/usb-QEMU_QEMU_HARDDISK_{serial}-0:0", timeout=60)
        vm.succeed("udevadm settle")

    def unplug(vm, name, serial):
        vm.send_monitor_command(f"device_del u{name}")
        vm.wait_until_fails(f"test -b /dev/disk/by-id/usb-QEMU_QEMU_HARDDISK_{serial}-0:0", timeout=60)

    def image(name, size):
        images[name] = os.path.join(os.getcwd(), f"{name}.img")
        with open(images[name], "wb") as f:
            f.truncate(size)

    def problem(disk, kind="run"):
        return machine.succeed(f"cat /var/lib/pool-backup/{disk}/problem-{kind} 2>/dev/null || true").strip()

    def good(disk):
        return int(machine.succeed(f"cat /var/lib/pool-backup/{disk}/last-good 2>/dev/null || echo 0"))

    def titles():
        machine.succeed("systemctl start storage-alert.service")
        out = machine.succeed(
            "curl -sf -H 'Authorization: Bearer ${readerToken}' 'http://localhost:2586/notify/json?poll=1&since=all'"
        )
        found = [json.loads(line) for line in out.splitlines() if line.strip()]
        return [m.get("title", "") + " | " + m.get("message", "") for m in found]

    def system_disk_is_clean():
        machine.succeed("test -z \"$(ls -A /run/pool-backup/one /run/pool-backup/two 2>/dev/null | grep -v :)\"")
        machine.fail("grep -q /run/pool-backup /proc/mounts")

    image("one", ${toString bytes})
    image("two", ${toString bytes})
    image("big", ${toString bytes} + 512 * 8)
    image("foreign", ${toString bytes})

    machine.start()
    machine.wait_for_unit("ntfy-sh.service")
    machine.wait_for_open_port(2586)
    machine.succeed(
        "bcachefs format --uuid=${poolUuid} /dev/vdb /dev/vdc && udevadm settle && systemctl start srv-pool.mount",
        "mkdir -p /srv/pool/folder/many /srv/pool/other",
        "for i in $(seq 40); do head -c 2000000 /dev/urandom > /srv/pool/folder/many/$i.bin; done",
        "echo first > /srv/pool/notes.txt; echo x > $'/srv/pool/folder/ odd name\\n\\351 '; echo x > /srv/pool/other/not-a-source",
    )
    plug(machine, "one", "SERIAL-ONE")
    plug(machine, "two", "SERIAL-TWO")
    plug(machine, "big", "SERIAL-BIG")
    plug(machine, "foreign", "SERIAL-FOREIGN")

    with subtest("format refuses other disks, another size, no confirmation and a disk in use"):
        def refused(arguments, why):
            out = machine.fail(f"pool-backup-format {arguments} 2>&1")
            assert "refused, nothing was changed" in out and why in out, out
        before = machine.succeed("cat /sys/class/block/sd?/stat | awk '{s+=$5} END {print s}'")
        refused("SERIAL-FOREIGN --confirm wipe-SERIAL-FOREIGN", "is not one of")
        refused("/dev/sda --confirm wipe-/dev/sda", "is not one of")
        refused("SERIAL-BIG --confirm wipe-SERIAL-BIG", "bytes, not ${toString bytes}")
        refused("SERIAL-ONE --confirm wipe-SERIAL-TWO", "to erase it, say")
        assert "Nothing was changed" in machine.succeed("pool-backup-format SERIAL-ONE")
        assert machine.succeed("cat /sys/class/block/sd?/stat | awk '{s+=$5} END {print s}'") == before
        one = "/dev/disk/by-id/usb-QEMU_QEMU_HARDDISK_SERIAL-ONE-0:0"
        machine.succeed(f"mkfs.ext4 -q {one}; mkdir -p /mnt/used; unshare -m --propagation private sh -c 'mount {one} /mnt/used; touch /tmp/up; sleep 30' >&2 & until [ -e /tmp/up ]; do sleep 0.2; done")
        machine.fail("grep -q /mnt/used /proc/mounts")
        refused("SERIAL-ONE --confirm wipe-SERIAL-ONE", "is in use")
        machine.wait_until_succeeds("! pgrep -f '[s]leep 30'", timeout=60)

    with subtest("a disk that is not formatted is refused and reported"):
        machine.fail("systemctl start pool-backup-run-one.service")
        assert "no partition" in problem("one"), problem("one")
        system_disk_is_clean()

    with subtest("format, then make the repositories"):
        for disk, serial in (("one", "SERIAL-ONE"), ("two", "SERIAL-TWO")):
            machine.succeed(f"pool-backup-format {serial} --confirm wipe-{serial}")
            machine.succeed(f"pool-backup init {disk}")
            machine.fail(f"pool-backup init {disk}")
            assert "erase-backup" in machine.succeed(f"pool-backup-format {serial}")
            machine.fail(f"pool-backup-format {serial} --confirm wipe-{serial}")
            assert "BORG_KEY" in machine.succeed(f"pool-backup key {disk}")
            assert machine.succeed(f"stat -c %a /var/lib/pool-backup/{disk}/repository-key").strip() == "600"
        ids = machine.succeed("cat /var/lib/pool-backup/*/repository-id").split()
        assert len(set(ids)) == 2, ids

    with subtest("first backup to both disks; the missing third spoils nothing"):
        unplug(machine, "big", "SERIAL-BIG")
        machine.succeed("systemctl start pool-backup.service")
        assert good("one") and good("two") and not good("big")
        assert problem("one") == problem("two") == "", problem("one") + problem("two")
        assert problem("big") == "the disk is not attached", problem("big")
        assert not machine.execute("ls /run/pool-backup/big")[1].strip()
        # The first restore comparison follows the first backup.
        machine.succeed("journalctl -u pool-backup-check-one | grep -q 'restored files equal the pool'")
        system_disk_is_clean()
        sent = titles()
        assert any("SERIAL-BIG: the disk is not attached" in t for t in sent), sent
        machine.succeed("systemctl reset-failed; rm -r /var/lib/pool-backup/big")

    with subtest("a second run with a change adds a second version"):
        time.sleep(1)
        machine.succeed("echo second > /srv/pool/notes.txt; head -c 500000 /dev/urandom > /srv/pool/folder/new.bin; rm /srv/pool/folder/many/1.bin")
        machine.succeed("systemctl start pool-backup-run-one pool-backup-run-two")
        for disk in ("one", "two"):
            # The same day, but Borg also keeps the oldest until the years are full.
            assert machine.succeed(f"pool-backup borg {disk} list --short").count("machine-") == 2
            said = machine.succeed(f"cd /tmp && pool-backup borg {disk} list ::$(pool-backup borg {disk} list --short | tail -1)")
            assert "folder/new.bin" in said and "many/1.bin" not in said and "not-a-source" not in said

    with subtest("the thinning keeps 7 daily, 4 weekly, 12 monthly and 3 yearly"):
        machine.succeed(
            "for d in $(seq 1 1500); do [ $((d % 15)) = 0 ] || [ $d -lt 40 ] || continue; "
            "t=$(date -u -d \"-$d days\" +%Y-%m-%dT%H:%M:%S); echo \"create --timestamp $t ::machine-$t /etc/hostname\"; done > /tmp/old"
        )
        machine.succeed("while read -r line; do pool-backup borg one $line </dev/null >&2 || exit 1; done < /tmp/old", timeout=1800)
        machine.succeed("systemctl start pool-backup-run-one")
        kept = machine.succeed("pool-backup borg one list --short --glob-archives 'machine-*'").split()
        assert 24 <= len(kept) <= 27, kept

    with subtest("a restore equals the pool, names and times too"):
        machine.succeed(
            "mkdir /tmp/back && cd /tmp/back && pool-backup borg two extract ::$(pool-backup borg two list --short | tail -1)",
            "diff -r /srv/pool/folder /tmp/back/folder && cmp /srv/pool/notes.txt /tmp/back/notes.txt",
        )
        tree = "find folder notes.txt -printf '%p %s %m %U %G %T@\\n' | sort | sha256sum"
        assert machine.succeed(f"cd /srv/pool; {tree}") == machine.succeed(f"cd /tmp/back; {tree}")

    with subtest("all checks run, both parts of the data"):
        for _ in range(2):
            machine.succeed("pool-backup check two repository data restore")
        said = machine.succeed("pool-backup check two data 2>&1")
        assert "reads back" in said, said
        assert "restore compared" in machine.succeed("pool-backup status")

    with subtest("a restore that differs is reported"):
        machine.succeed(
            "cd /srv/pool; touch -r notes.txt /tmp/time; for f in folder/many/*.bin; do touch -r $f /tmp/time; printf X | dd of=$f conv=notrunc status=none; touch -r /tmp/time $f; done"
        )
        machine.fail("pool-backup check two restore")
        assert "a restored file differs" in problem("two", "restore"), problem("two", "restore")
        machine.succeed("systemctl start pool-backup-run-two && pool-backup check two restore")
        assert problem("two", "restore") == ""

    with subtest("the pool is not mounted: no backup, a message, nothing thinned out"):
        machine.succeed("systemctl stop srv-pool.mount")
        machine.fail("systemctl start pool-backup-run-one")
        machine.fail("mountpoint -q /srv/pool")
        assert "the pool is not mounted" in problem("one"), problem("one")
        assert any("the pool is not mounted" in t for t in titles())
        assert machine.succeed("pool-backup borg one list --short --glob-archives 'machine-*'").split() == kept
        machine.succeed("systemctl reset-failed; systemctl start srv-pool.mount")

    with subtest("a source that is gone is reported"):
        machine.succeed("mv /srv/pool/folder /srv/pool/elsewhere")
        machine.fail("systemctl start pool-backup-run-one")
        assert "folder is gone" in problem("one"), problem("one")
        machine.succeed("mv /srv/pool/elsewhere /srv/pool/folder")

    def names(disk, glob="machine-*"):
        return machine.succeed(f"pool-backup borg {disk} list --short --glob-archives '{glob}'").split()

    def not_counted(why):
        """A run that must not count: no good backup more, none fewer."""
        before, last = names("one"), good("one")
        machine.fail("systemctl start pool-backup-run-one")
        assert why in problem("one") and "nothing thinned out" in problem("one"), problem("one")
        assert names("one") == before, "a rejected backup counts, or old ones are gone"
        assert good("one") == last
        assert names("one", "pending-*"), "the rejected backup has no pending name"

    def counted():
        last = good("one")
        time.sleep(1)
        machine.succeed("systemctl reset-failed; systemctl start pool-backup-run-one")
        assert good("one") > last and problem("one") == problem("one", "upkeep") == ""

    # The program with another setting, for one case.
    def with_setting(name, value, arguments):
        return (
            "p=$(readlink -f $(command -v pool-backup)); c=$(grep -oE '/nix/store/[a-z0-9]+-pool-backup.json' $p | head -1); "
            f"sed 's/\\(\"{name}\":\\)[0-9]*/\\1{value}/' $c > /tmp/other.json; grep -q '\"{name}\":{value}[,}}]' /tmp/other.json; "
            f"sed \"s#$c#/tmp/other.json#\" $p > /tmp/other; chmod +x /tmp/other; /tmp/other {arguments}"
        )

    with subtest("the pool is mounted elsewhere, and its place holds look-alikes"):
        before = names("one")
        machine.succeed("systemctl stop srv-pool.mount; mkdir -p /mnt/pool; mount -t bcachefs /dev/disk/by-uuid/${poolUuid} /mnt/pool")
        machine.succeed("mkdir -p /srv/pool/folder; echo x > /srv/pool/folder/x; echo x > /srv/pool/notes.txt")
        machine.fail("systemctl start pool-backup-run-one")
        assert "the pool is not mounted" in problem("one"), problem("one")
        machine.succeed("mount -t tmpfs none /srv/pool; mkdir /srv/pool/folder; echo x > /srv/pool/folder/x; echo x > /srv/pool/notes.txt")
        machine.fail("systemctl start pool-backup-run-one")
        assert "the pool is not mounted" in problem("one"), problem("one")
        machine.succeed("umount /srv/pool; rm -r /srv/pool/folder /srv/pool/notes.txt; umount /mnt/pool; systemctl start srv-pool.mount")
        assert names("one") == before
        counted()

    with subtest("a source that is an empty folder, a link or another file system does not count"):
        machine.succeed("cd /srv/pool; mv folder away; mkdir folder")
        not_counted("folder is empty")
        machine.succeed("cd /srv/pool; rmdir folder; ln -s away folder")
        not_counted("folder is only a link")
        machine.succeed("cd /srv/pool; rm folder; mkdir folder; mount -t tmpfs none folder; echo x > folder/x")
        not_counted("folder is not on the pool")
        machine.succeed("cd /srv/pool; umount folder; rmdir folder; mv away folder")
        counted()

    with subtest("a source that shrank does not count until somebody accepts it"):
        machine.succeed("mkdir /srv/pool/aside; mv /srv/pool/folder/many/2*.bin /srv/pool/folder/many/3*.bin /srv/pool/aside")
        not_counted("folder shrank from")
        not_counted("folder shrank from")
        machine.succeed("pool-backup accept one")
        counted()
        machine.succeed("mv /srv/pool/aside/* /srv/pool/folder/many/; rmdir /srv/pool/aside")
        counted()

    with subtest("a clock that jumps ahead or back does not count"):
        machine.succeed("date +%s > /tmp/then; cut -d. -f1 /proc/uptime > /tmp/up")
        machine.succeed("date -s '+400 days'")
        not_counted("the clock jumped")
        machine.succeed("date -s '-800 days'")
        not_counted("the clock went back")
        machine.succeed("date -s @$(( $(cat /tmp/then) + $(cut -d. -f1 /proc/uptime) - $(cat /tmp/up) ))")
        counted()

    with subtest("files that change while they are read are taken, retried and named"):
        machine.succeed("head -c 60000000 /dev/urandom > /srv/pool/folder/live.db")
        machine.succeed("systemd-run -q -E PATH=$PATH --unit=writer sh -c 'while :; do echo x >> /srv/pool/folder/live.db; echo x > /srv/pool/folder/short; rm /srv/pool/folder/short; done'")
        counted()
        machine.succeed("journalctl -u pool-backup-run-one | grep -q 'moved under the first pass; a second one'")
        machine.succeed("grep -qx 'changed while it was read: folder/live.db' /var/lib/pool-backup/one/unsettled")
        assert "files in motion" in machine.succeed("pool-backup status")
        assert "folder/live.db" in machine.succeed(f"pool-backup borg one list --short ::{names('one')[-1]}")
        machine.succeed("systemctl stop writer; rm -f /srv/pool/folder/short")
        counted()
        machine.succeed("test ! -s /var/lib/pool-backup/one/unsettled || ! grep . /var/lib/pool-backup/one/unsettled")

    with subtest("a file that cannot be read does not count, and is named"):
        machine.succeed("mkdir -p /srv/pool/folder/private /home/guest/x /home/guest/m; echo x > /home/guest/x/f; chown -R guest /home/guest")
        # Only the guest can look into this one, not even root.
        machine.succeed("su guest -c 'bindfs --no-allow-other /home/guest/x /home/guest/m'; mount --bind /home/guest/m /srv/pool/folder/private")
        machine.fail("ls /srv/pool/folder/private")
        not_counted("folder/private")
        machine.succeed("umount /srv/pool/folder/private /home/guest/m; rmdir /srv/pool/folder/private")
        counted()

    with subtest("the restore check never restores all, and no more than its limit"):
        machine.succeed("head -c 120000000 /dev/urandom > /srv/pool/folder/0-big; for i in $(seq 60); do ln /srv/pool/folder/0-big /srv/pool/folder/link-$i; done")
        counted()
        machine.succeed("systemd-run -q -E PATH=$PATH --unit=meter sh -c 'while :; do du -sb /var/lib/pool-backup/one/restore 2>/dev/null | cut -f1 >> /tmp/meter; done'")
        for _ in range(3):
            machine.succeed("pool-backup check one restore")
        machine.fail(with_setting("restoreBytes", 1, "check one restore"))
        assert "found no file to restore" in problem("one", "restore"), problem("one", "restore")
        machine.succeed("systemctl stop meter")
        most = int(machine.succeed("sort -n /tmp/meter | tail -1"))
        assert 0 < most < 60000000, most
        machine.succeed("pool-backup check one restore; rm /srv/pool/folder/link-*")
        machine.succeed("pool-backup accept one")  # 60 files fewer

    with subtest("backup, upkeep and each check have a state of their own"):
        last = good("one")
        time.sleep(1)
        machine.fail(with_setting("minFreePercent", 99, "run one"))
        assert good("one") > last and problem("one") == "", "the backup itself was good"
        assert "almost full" in problem("one", "upkeep"), problem("one", "upkeep")
        counted()
        machine.succeed("echo 'part 3 is damaged' > /var/lib/pool-backup/one/problem-data; date +%s | tee /var/lib/pool-backup/one/last-data > /var/lib/pool-backup/one/last-repository")
        machine.succeed("systemctl start pool-backup-check-one")
        assert problem("one", "data") == "part 3 is damaged", "a check that did not run cleared the last finding"
        machine.succeed("pool-backup check one data")
        assert problem("one", "data") == ""

    with subtest("a new passphrase for both repositories and their exported keys"):
        machine.fail("pool-backup borg one key change-passphrase")
        machine.fail("echo short | pool-backup change-passphrase one two")
        machine.succeed("cp /var/lib/pool-backup/one/repository-key /tmp/old-key")
        # It breaks off after the first one, and is run again for both.
        machine.succeed("echo ${newPassphrase} | pool-backup change-passphrase one")
        machine.succeed("echo ${newPassphrase} | pool-backup change-passphrase one two")
        for disk in ("one", "two"):
            machine.fail(f"pool-backup borg {disk} list")
        machine.succeed("rm /etc/passphrase; echo ${newPassphrase} > /etc/passphrase")
        for disk, serial in (("one", "SERIAL-ONE"), ("two", "SERIAL-TWO")):
            machine.succeed(f"pool-backup borg {disk} list")
            # A copy of the repository whose own key is lost takes the exported one.
            machine.succeed(f"mount -o ro /dev/disk/by-id/usb-QEMU_QEMU_HARDDISK_{serial}-0:0-part1 /mnt/used; rm -rf /tmp/copy; mkdir /tmp/copy; cp /mnt/used/borg/config /mnt/used/borg/README /tmp/copy; cp -r /mnt/used/borg/data /tmp/copy; cp /mnt/used/borg/index* /mnt/used/borg/hints* /mnt/used/borg/integrity* /tmp/copy; umount /mnt/used")
            borg = "BORG_BASE_DIR=/tmp/elsewhere BORG_RELOCATED_REPO_ACCESS_IS_OK=yes"
            machine.succeed("sed -i '/^key = /,$d' /tmp/copy/config")
            machine.fail(f"{borg} BORG_PASSPHRASE=${newPassphrase} borg list /tmp/copy")
            machine.succeed(f"{borg} borg key import /tmp/copy /var/lib/pool-backup/{disk}/repository-key")
            machine.succeed(f"{borg} BORG_PASSPHRASE=${newPassphrase} borg list /tmp/copy")
            machine.fail(f"{borg} BORG_PASSPHRASE=${passphrase} borg list /tmp/copy")
        counted()

    with subtest("the right serial with another file system is refused"):
        unplug(machine, "foreign", "SERIAL-FOREIGN")
        unplug(machine, "two", "SERIAL-TWO")
        machine.succeed("sleep 2")
        images["swapped"] = images["foreign"]
        plug(machine, "swapped", "SERIAL-TWO")
        two = "/dev/disk/by-id/usb-QEMU_QEMU_HARDDISK_SERIAL-TWO-0:0"
        machine.succeed(f"echo 'type=linux' | sfdisk --quiet --label gpt {two}; udevadm settle; mkfs.ext4 -q {two}-part1; udevadm settle")
        machine.fail("systemctl start pool-backup-run-two")
        assert "another file system" in problem("two"), problem("two")
        machine.succeed(f"mount {two}-part1 /mnt/used && test \"$(ls /mnt/used)\" = lost+found && umount /mnt/used")
        unplug(machine, "swapped", "SERIAL-TWO")
        plug(machine, "two", "SERIAL-TWO")

    with subtest("disk one is pulled out during its run; the run on disk two is good"):
        unplug(machine, "one", "SERIAL-ONE")
        machine.succeed("sleep 2")
        images["slow"] = images["one"]
        plug(machine, "slow", "SERIAL-ONE", slow=True)
        machine.succeed("head -c 300000000 /dev/urandom > /srv/pool/folder/large.bin")
        before = good("one"), good("two")
        machine.succeed("systemctl start --no-block pool-backup.service")
        machine.wait_until_succeeds("pgrep -f '[b]org.*create'", timeout=120)
        time.sleep(8)
        machine.succeed("systemctl is-active pool-backup-run-one || systemctl show -p ActiveState pool-backup-run-one | grep -q activating")
        unplug(machine, "slow", "SERIAL-ONE")
        machine.wait_until_succeeds("systemctl show -p ActiveState pool-backup.service | grep -q inactive", timeout=600)
        assert good("one") == before[0], "a broken run counts as good"
        assert good("two") > before[1], "the drop of disk one spoiled disk two"
        assert "dropped off" in problem("one"), problem("one")
        assert problem("two") == "", problem("two")
        print("after the drop:", problem("one"))
        assert any("SERIAL-ONE: the disk dropped off" in t for t in titles())
        system_disk_is_clean()

    with subtest("the disk comes back: the next run is good, the repository is sound"):
        machine.succeed("sleep 2")
        images["again"] = images["one"]
        plug(machine, "again", "SERIAL-ONE")
        machine.succeed("systemctl reset-failed; systemctl start pool-backup-run-one")
        assert problem("one") == ""
        machine.succeed("pool-backup check one repository data restore")
        assert any("storage recovered" in t and "SERIAL-ONE" in t for t in titles())

    with subtest("a run that is killed leaves a reason"):
        machine.succeed("head -c 200000000 /dev/urandom > /srv/pool/folder/large2.bin; systemctl start --no-block pool-backup-run-one")
        machine.wait_until_succeeds("pgrep -f '[b]org.*create'", timeout=60)
        machine.succeed("systemctl kill --kill-whom=main -s KILL pool-backup-run-one")
        machine.wait_until_succeeds("systemctl is-failed pool-backup-run-one", timeout=60)
        assert "stopped before it was done" in problem("one"), problem("one")
        machine.succeed("systemctl reset-failed; systemctl start pool-backup-run-one")

    with subtest("48 hours without a good backup is a message"):
        machine.succeed("echo $(($(date +%s) - 180000)) > /var/lib/pool-backup/two/last-good")
        sent = titles()
        assert any("SERIAL-TWO: last good backup 50 h ago" in t for t in sent), sent

    with subtest("a damaged repository fails the weekly check"):
        machine.succeed("systemctl start pool-backup-run-two")
        machine.succeed(f"mount {two}-part1 /mnt/used && f=$(ls -S /mnt/used/borg/data/0/* | head -1) && printf garbage | dd of=$f bs=1 seek=300000 conv=notrunc status=none; umount /mnt/used")
        machine.fail("pool-backup check two repository")
        assert "weekly check" in problem("two", "repository"), problem("two", "repository")

    with subtest("no passphrase in the journal"):
        machine.fail("journalctl -b | grep -qE '${passphrase}|${newPassphrase}'")

    # Disk two was damaged on purpose, so it gets a new repository.
    machine.succeed("pool-backup-format SERIAL-TWO --confirm erase-backup-SERIAL-TWO && pool-backup init two && systemctl reset-failed && systemctl start pool-backup-run-one pool-backup-run-two")
    # The files as they are on the pool, to compare on the other machine.
    wanted = machine.succeed("cd /srv/pool && find folder notes.txt -type f -print0 | sort -z | xargs -0 sha256sum")
    machine.succeed("sync")
    machine.shutdown()
    stranger.start()
    stranger.wait_for_unit("multi-user.target")

    for disk, serial in (("one", "SERIAL-ONE"), ("two", "SERIAL-TWO")):
        with subtest(f"another machine restores from disk {disk} alone, with the typed passphrase"):
            for path in ("/run/secrets", "/var/lib/pool-backup", "/root/.config/borg", "/root/.ssh/id_ed25519"):
                stranger.fail(f"test -e {path}")
            images[f"taken-{disk}"] = images[disk]
            plug(stranger, f"taken-{disk}", serial)
            stranger.succeed(f"mkdir -p /mnt/disk /tmp/back && mount -o ro LABEL=borg-{disk} /mnt/disk && test -s /mnt/disk/RESTORE.md")
            borg = "BORG_RELOCATED_REPO_ACCESS_IS_OK=yes borg --bypass-lock"
            stranger.fail(f"BORG_PASSPHRASE=${passphrase} {borg} list /mnt/disk/borg")
            last = stranger.succeed(f"BORG_PASSPHRASE=${newPassphrase} {borg} list --short --glob-archives 'machine-*' --last 1 /mnt/disk/borg").strip()
            # Typed on a terminal at Borg's own question.
            stranger.succeed(
                f"cd /tmp/back && (sleep 15; echo ${newPassphrase}; sleep 60) | script -qec '{borg} extract --sparse /mnt/disk/borg::{last}' /tmp/said >&2",
                timeout=300,
            )
            assert "Enter passphrase" in stranger.succeed("cat /tmp/said")
            got = stranger.succeed("cd /tmp/back && find folder notes.txt -type f -print0 | sort -z | xargs -0 sha256sum")
            assert got == wanted, got
            stranger.succeed("umount /mnt/disk; rm -rf /tmp/back /root/.cache/borg /root/.config/borg")
            unplug(stranger, f"taken-{disk}", serial)
  '';
}
