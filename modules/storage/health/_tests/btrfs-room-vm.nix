# A real btrfs in the state that Yakushi's was in on 2026-12-27: every chunk given out, the data chunks half empty.
{ pkgs, service }:
pkgs.testers.runNixOSTest {
  name = "btrfs-room";
  skipLint = true;
  skipTypeCheck = true;
  nodes.machine = {
    imports = [ service ];
    environment.systemPackages = [ pkgs.btrfs-progs ];
    boot.supportedFilesystems.btrfs = true;
    virtualisation.emptyDiskImages = [ 6000 ];
    virtualisation.memorySize = 1536;
  };
  testScript = ''
    machine.wait_for_unit("multi-user.target")
    machine.succeed("mkfs.btrfs -q -m dup /dev/vdb; mkdir /disk; mount -o nodiscard /dev/vdb /disk")

    def unused():
        return int(machine.succeed("btrfs filesystem usage -b /disk | awk '/Device unallocated/ { print $3 }'"))

    def fill():
        """Fills every chunk, then leaves a tenth of each: `df` shows room, btrfs has no chunk to give."""
        machine.execute("i=0; while head -c 8M /dev/urandom > /disk/f$i 2>/dev/null; do i=$((i + 1)); done; sync")
        machine.succeed("cd /disk; for f in f*; do case $f in *0) ;; *) rm $f ;; esac; done; sync; btrfs filesystem sync /disk")

    def run():
        machine.execute("systemctl start btrfs-room.service")
        log = machine.succeed("journalctl -u btrfs-room -o cat --no-pager -n 14")
        print("CASE", log)
        return machine.succeed("systemctl show btrfs-room -p Result --value").strip()

    with subtest("room enough: it only looks"):
        assert run() == "success"
        machine.fail("ls /var/lib/btrfs-room/*-*")

    with subtest("no chunk left, half-empty data: it repairs, and loses nothing"):
        fill()
        before = unused()
        sums = machine.succeed("cd /disk; sha256sum f*")
        assert run() == "success"
        print(f"MEASURED in no chunk: {before / 1e9:.2f} GB before, {unused() / 1e9:.2f} after")
        assert before < 512 * 2**20 <= unused(), (before, unused())
        assert machine.succeed("cd /disk; sha256sum f*") == sums
        machine.succeed("ls /var/lib/btrfs-room/*-*; btrfs device stats --check /disk")

    with subtest("at most one repair an hour"):
        fill()
        before = unused()
        run()
        assert unused() <= before, "it repaired again"
        machine.succeed("touch -d '-2 hours' /var/lib/btrfs-room/*-*")
        run()
        assert unused() > before

    with subtest("full of data: nothing to put together, and that is no failure while metadata has room"):
        machine.succeed("touch -d '-2 hours' /var/lib/btrfs-room/*-*")
        machine.execute("i=0; while head -c 8M /dev/urandom > /disk/g$i 2>/dev/null; do i=$((i + 1)); done; sync")
        assert run() == "success"
  '';
}
