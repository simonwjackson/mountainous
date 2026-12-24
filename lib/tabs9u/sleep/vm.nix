# The sleep of ../sleep.nix in a virtual machine: a good one, one that is refused, and one
# that hangs. The machine has none of the tablet's hardware, so Wi-Fi, the sensors and the
# cameras are not in this.
{ pkgs }:
pkgs.testers.runNixOSTest {
  name = "tabs9u-sleep";
  nodes.machine = { config, lib, pkgs, ... }: let
    inherit (config.boot.kernelPackages) kernel;
    guard = pkgs.runCommandCC "sleep-guard-vm" { nativeBuildInputs = kernel.moduleBuildDependencies; } ''
      cp ${./sleep_guard.c} sleep_guard.c
      echo 'obj-m := sleep_guard.o' > Makefile
      make -C ${kernel.dev}/lib/modules/${kernel.modDirVersion}/build M=$PWD modules
      install -D sleep_guard.ko -t $out
    '';
  in {
    imports = [ ../sleep.nix ];
    options.mountainous.tabs9u.kernel = lib.mkOption { default = "perpetua"; };
    config = {
      mountainous.tabs9u.sleep.guard = "${guard}/sleep_guard.ko";
      # As ../../tabs6/configuration.nix has it.
      systemd.sleep.settings.Sleep.AllowSuspend = "no";
      virtualisation = {
        memorySize = 1024;
        # virtio-fs cannot sleep, so nothing is shared with the machine.
        useNixStoreImage = true;
        sharedDirectories = lib.mkForce { };
      };
      environment.systemPackages = [ pkgs.jq ];
    };
  };
  testScript = ''
    can = "busctl call org.freedesktop.login1 /org/freedesktop/login1 org.freedesktop.login1.Manager CanSuspend"
    mark = "/var/lib/tabs9u/sleep-started"
    count = "cat /sys/power/suspend_stats/success"

    machine.start(allow_reboot=True)
    machine.wait_for_unit("multi-user.target")
    assert "yes" in machine.succeed(can)

    with subtest("not in the first two minutes"):
        machine.fail("systemctl start systemd-suspend.service")
        machine.succeed("journalctl -b -u tabs9u-sleep | grep 'has just started'")
        assert machine.succeed(count).strip() == "0"
        machine.succeed(f"test ! -e {mark}; test ! -e /run/tabs9u-sleep")
        machine.wait_until_succeeds("[ $(cut -d. -f1 /proc/uptime) -ge 121 ]", timeout=200)

    with subtest("a good sleep"):
        machine.succeed("systemctl suspend --no-block")
        import time
        for _ in range(60):
            if "suspended" in machine.send_monitor_command("info status"):
                break
            time.sleep(1)
        else:
            raise Exception("the machine did not fall asleep")
        time.sleep(3)
        machine.send_monitor_command("system_wakeup")
        machine.wait_until_succeeds("journalctl -b | grep 'tabs9u-sleep: back; the storage works'", timeout=90)
        machine.wait_until_succeeds("test ! -e /run/tabs9u-sleep", timeout=30)
        assert machine.succeed(count).strip() == "1"
        machine.succeed(f"test ! -e {mark}; test ! -e {mark}.write")
        machine.fail("lsmod | grep sleep_guard")
        assert "deep" in machine.succeed("journalctl -b -k | grep 'suspend entry'")

    with subtest("after a sleep that did not come back"):
        machine.succeed(f"echo 80 > {mark}")
        machine.fail("systemctl start systemd-suspend.service")
        machine.succeed(f"test -e {mark}")
        machine.succeed("systemctl start tabs9u-sleep-off")
        assert "no" in machine.succeed(can)
        assert machine.succeed(count).strip() == "1"
        machine.succeed(f"rm {mark} /run/systemd/sleep.conf.d/tabs9u.conf; systemctl stop tabs9u-sleep-off")
        assert "yes" in machine.succeed(can)

    with subtest("a hang restarts the machine, and sleep stays off"):
        boot = machine.succeed("cat /proc/sys/kernel/random/boot_id")
        # The kernel's own test stops for a minute with the devices down.
        machine.succeed("echo devices > /sys/power/pm_test; echo 100 > /sys/module/suspend/parameters/pm_test_delay")
        machine.succeed("systemctl suspend --no-block")
        time.sleep(75)
        machine.connected = False
        machine.wait_for_unit("multi-user.target")
        assert boot != machine.succeed("cat /proc/sys/kernel/random/boot_id")
        machine.succeed(f"test -e {mark}")
        machine.wait_until_succeeds("journalctl -b -u tabs9u-sleep-off | grep 'so sleep is off'", timeout=60)
        assert "no" in machine.succeed(can)
  '';
}
