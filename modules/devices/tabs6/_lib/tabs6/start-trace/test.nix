# Starts that end well, die and hang, in a VM with the service as rokko runs
# it. Only the limit is shorter and the PMIC is a file.
{ pkgs }:
let
  pmic = pkgs.runCommand "pmic-registers" { } ''
    ${pkgs.gawk}/bin/awk 'BEGIN { for (i = 0; i < 2304; i++)
      printf "%04x: %02x\n", i, i == 2240 ? 64 : i == 2138 ? 4 : 0 }' > $out
  '';
in
pkgs.testers.runNixOSTest {
  name = "tabs6-start-trace";
  nodes.machine = { lib, pkgs, ... }: {
    imports = [ ./start-trace.nix ];
    virtualisation.cores = 2;
    boot.kernelModules = [ "dm_mod" "loop" ];
    environment.systemPackages = [ pkgs.lvm2 pkgs.e2fsprogs ];
    services.openssh.enable = true;
    systemd.services.tabs6-start-trace.environment = {
      TRACE_LIMIT = lib.mkForce "60";
      TRACE_PMIC = "${pmic}";
    };
    # Before sysinit.target, as a driver that never comes back.
    systemd.services.trouble = {
      wantedBy = [ "sysinit.target" ];
      before = [ "sysinit.target" ];
      unitConfig.DefaultDependencies = false;
      path = [ pkgs.coreutils ];
      serviceConfig = { Type = "oneshot"; TimeoutStartSec = "infinity"; };
      script = ''
        if [ -e /var/die ]; then
          rm /var/die; sync
          sleep 2
          echo "last words" > /dev/kmsg
          sleep 1
          echo b > /proc/sysrq-trigger
        fi
        # Denial's name, on a start that never gets to "ready".
        if [ -e /var/denial ]; then
          rm /var/denial; sync
          # A script's process has the name of its file.
          ${pkgs.writeShellScriptBin "deniald" "sleep infinity; true"}/bin/deniald &
          echo "denial runs" > /dev/kmsg
          sleep infinity
        fi
        n=$(cat /var/hang 2>/dev/null || echo 0)
        if [ "$n" -gt 0 ]; then
          echo $((n - 1)) > /var/hang; sync
          echo "hanging" > /dev/kmsg
          sleep infinity
        fi
      '';
    };
  };
  testScript = ''
    import time

    def listed():
        out = machine.succeed("tabs6-start-trace list")
        print(out)
        return [line.split()[2].rstrip(":") for line in out.splitlines()]

    machine.start(allow_reboot=True)
    with subtest("a good start"):
        machine.wait_for_unit("multi-user.target")
        machine.wait_until_succeeds("tabs6-start-trace list | grep -q good", timeout=90)
        shown = machine.succeed("tabs6-start-trace show")
        assert "Linux version" in shown and "ready for login" in shown, shown
        assert "PON 40000000000000000000000000000000 0400" in shown, shown
        pid = machine.succeed("systemctl show -P MainPID tabs6-start-trace").strip()
        print(machine.succeed(f"cat /proc/{pid}/io /proc/{pid}/stat; wc -c /var/lib/tabs6-start-trace/*"))
        print(shown[-400:])

    with subtest("a clean stop, then a sudden death"):
        machine.succeed("touch /var/die; sync")
        machine.shutdown()
        machine.start(allow_reboot=True)
        machine.wait_for_console_text("last words")
        machine.wait_for_unit("multi-user.target")
        states = listed()
        assert states[1:] == ["starting", "stopped"], states
        shown = machine.succeed("tabs6-start-trace show 2")
        print(shown[-400:])
        assert "last words" in shown, shown

    with subtest("two restarts of a hung start, the third is left alone"):
        machine.succeed("echo 3 > /var/hang; sync")
        machine.shutdown()
        machine.start(allow_reboot=True)
        for _ in range(3):
            machine.wait_for_console_text("Show Blocked State", timeout=400)
        # No shell in a start that hangs: wait here, longer than the limit.
        time.sleep(75)
        machine.crash()
        machine.start(allow_reboot=True)
        machine.wait_for_unit("multi-user.target")
        states = listed()
        assert states[1:4] == ["left", "forced", "forced"], states
        shown = machine.succeed("tabs6-start-trace show 4")
        print(shown[-2500:])
        assert "hanging" in shown and "trouble.service" in shown, shown
        tsv = machine.succeed("cat /var/lib/tabs6-start-trace/starts.tsv")
        print(tsv)
        # Start 2 died after 3 s, perhaps before the registers were read.
        told = {line.split("\t")[0] for line in tsv.splitlines()[1:]}
        assert told | {"2"} == {str(n) for n in range(1, 8)}, tsv

    with subtest("no restart while Denial runs"):
        machine.succeed("touch /var/denial; sync")
        machine.shutdown()
        machine.start(allow_reboot=True)
        machine.wait_for_console_text("denial runs")
        time.sleep(100)
        machine.crash()
        machine.start(allow_reboot=True)
        machine.wait_for_unit("multi-user.target")
        states = listed()
        assert states[1] == "left", states
        shown = machine.succeed("tabs6-start-trace show 8")
        assert "no restart: deniald" in shown and "forced restart" not in shown, shown[-2500:]

    # The program by hand, on disks of its own. Were it wrong, the VM would restart.
    unit = machine.succeed("systemctl show -P ExecStart tabs6-start-trace")
    program = unit.split("path=")[1].split()[0]
    boot = machine.succeed("cat /proc/sys/kernel/random/boot_id")
    def by_hand(where, name):
        machine.succeed(
            f"systemd-run --unit={name} -E TRACE_FILE={where}/ring -E TRACE_HISTORY={where}/starts.tsv "
            f"-E TRACE_DONE=/run/never -E TRACE_LIMIT=20 -E TRACE_PMIC=${pmic} -E TRACE_ALIVE=nobody {program} run")

    with subtest("no restart when the count cannot be written"):
        machine.succeed(
            "truncate -s 64M /root/bad.img; losetup /dev/loop7 /root/bad.img",
            "echo \"0 131072 linear /dev/loop7 0\" | dmsetup create bad; mkfs.ext4 -q /dev/mapper/bad",
            "mkdir -p /mnt/bad; mount -o nodelalloc /dev/mapper/bad /mnt/bad; truncate -s 8M /mnt/bad/ring",
            "dd if=/dev/zero of=/mnt/bad/ring bs=1M count=8 conv=notrunc,fsync")
        by_hand("/mnt/bad", "bad")
        machine.sleep(6)
        machine.succeed("dmsetup suspend --noflush --nolockfs bad; echo \"0 131072 error\" | dmsetup load bad; dmsetup resume bad")
        machine.sleep(40)
        assert machine.succeed("cat /proc/sys/kernel/random/boot_id") == boot
        machine.succeed("journalctl -u bad | grep 'no restart: the count is not on flash'")

    with subtest("a full disk: no file, no restart"):
        machine.succeed(
            "truncate -s 6M /root/full.img; mkfs.ext4 -q /root/full.img; mkdir -p /mnt/full; mount -o loop /root/full.img /mnt/full")
        by_hand("/mnt/full", "full")
        machine.sleep(30)
        machine.succeed("journalctl -u full | grep 'No space left'; test ! -e /mnt/full/ring")
        assert machine.succeed("cat /proc/sys/kernel/random/boot_id") == boot
  '';
}
