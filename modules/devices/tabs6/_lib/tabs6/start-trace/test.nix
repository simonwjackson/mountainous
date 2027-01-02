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
        assert len(tsv.splitlines()) == 8, tsv
  '';
}
