# ../_lib/tries.nix: starts by hand are never refused, a short failure is no alert,
# and a long one is one alert.
{ pkgs }:
pkgs.testers.runNixOSTest {
  name = "vault-backup-tries";
  nodes.machine =
    { config, lib, ... }:
    {
      systemd.services.copy = lib.mkMerge [
        (import ../_lib/tries.nix {
          inherit lib;
          systemd = config.systemd.package;
          unit = "copy";
          alert = "tell";
          pause = "2s";
        })
        {
          serviceConfig.Type = "oneshot";
          script = "echo run >>/tmp/runs; test ! -e /tmp/broken";
        }
      ];
      systemd.services.tell = {
        serviceConfig.Type = "oneshot";
        script = "echo told >>/tmp/told";
      };
    };
  testScript = ''
    def lines(f):
        return int(machine.succeed(f"cat {f} 2>/dev/null | wc -l"))

    machine.wait_for_unit("multi-user.target")
    machine.succeed("touch /tmp/runs /tmp/told")
    with subtest("eight starts by hand, one after the other"):
        for _ in range(8):
            machine.succeed("systemctl start copy")
        assert lines("/tmp/runs") == 8 and lines("/tmp/told") == 0
    with subtest("two failures and then well: no alert"):
        machine.succeed("touch /tmp/broken; systemctl start --no-block copy")
        machine.wait_until_succeeds("test $(wc -l </tmp/runs) = 10")
        machine.succeed("rm /tmp/broken")
        machine.wait_until_succeeds("systemctl show -P Result copy | grep -x success && systemctl show -P ActiveState copy | grep -x inactive")
        assert lines("/tmp/told") == 0
    with subtest("it stays broken: three tries, one alert, and it stops"):
        machine.succeed("echo -n >/tmp/runs; touch /tmp/broken")
        print(machine.execute("timeout 60 systemctl start copy 2>&1"))
        machine.sleep(12)
        print(machine.succeed("systemctl show copy -p ActiveState -p SubState -p Result -p NRestarts"))
        assert (lines("/tmp/runs"), lines("/tmp/told")) == (3, 1), (lines("/tmp/runs"), lines("/tmp/told"))
        machine.fail("systemctl is-active copy")
    with subtest("the timer comes again: three tries more, and no second alert"):
        machine.succeed("systemctl start --no-block copy")
        machine.sleep(12)
        assert (lines("/tmp/runs"), lines("/tmp/told")) == (6, 1), (lines("/tmp/runs"), lines("/tmp/told"))
    with subtest("well again: a start by hand is not refused, and says so"):
        machine.succeed("rm /tmp/broken; systemctl start copy")
        machine.succeed("systemctl show -P Result copy | grep -x success")
    with subtest("a second time it is told again"):
        machine.succeed("touch /tmp/broken; systemctl start --no-block copy")
        machine.wait_until_succeeds("test $(wc -l </tmp/told) = 2", timeout=60)
  '';
}
