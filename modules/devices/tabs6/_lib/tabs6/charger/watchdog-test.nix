# A charge program that hangs, under the real systemd with rokko's own settings
# for the unit. Only the program's chip and /sys are files.
{ pkgs, serviceConfig }:
let
  fake = pkgs.runCommandCC "tabs6-charged-fake" { } ''
    mkdir -p $out/bin
    $CC -std=gnu11 -Wall -Wextra -Werror -O2 -DFAKE_CHIP -I${./.} ${./tabs6-charged.c} -o $out/bin/tabs6-charged
  '';
in
pkgs.testers.runNixOSTest {
  name = "tabs6-charge-watchdog";
  nodes.machine.systemd.services.tabs6-charge = {
    environment.TABS6_SYSFS = "/root/sys";
    serviceConfig = serviceConfig // {
      ExecStart = "${fake}/bin/tabs6-charged";
      ExecStopPost = "${fake}/bin/tabs6-charged --safe";
    };
  };
  testScript = ''
    chip = "/root/sys/chip"

    def show(name):
        return machine.succeed(f"systemctl show -P {name} tabs6-charge").strip()

    def limits(volt, charge, power):
        return (f"test $(( $(cat {chip}/12) & 63 )) = {volt} -a "
                f"$(( $(cat {chip}/10) & 63 )) = {charge} -a $(( $(cat {chip}/0d) & 127 )) = {power}")

    machine.wait_for_unit("multi-user.target")
    machine.succeed(
        f"mkdir -p {chip} /root/sys/bus/iio/devices/iio:device1 /root/sys/class/power_supply/sm5705-fuelgauge",
        "cd /root/sys/bus/iio/devices/iio:device1; echo 25000 > in_temp_battery_therm_input; echo 35000 > in_temp_charger_therm_input",
        "cd /root/sys/class/power_supply/sm5705-fuelgauge; echo 3900000 > voltage_now; echo 1500000 > current_now",
        f"cd {chip}; echo 33 > 08; echo 24 > 09; echo 5 > 0c; echo 76 > 0d; echo 40 > 10; echo 100 > 12; echo 0 > pin",
    )
    with subtest("it runs longer than its watchdog"):
        machine.succeed("systemctl start tabs6-charge")
        machine.wait_until_succeeds(limits(25, 38, 76), timeout=40)
        machine.sleep(75)
        assert show("NRestarts") == "0", show("NRestarts")

    with subtest("stopped by SIGSTOP"):
        # Keep what --safe leaves, before the next start raises it.
        machine.succeed("systemctl kill -s SIGSTOP --kill-whom=main tabs6-charge")
        machine.wait_until_succeeds(limits(16, 7, 15), timeout=80)
        machine.wait_until_succeeds(limits(25, 38, 76), timeout=60)
        assert show("NRestarts") == "1", show("NRestarts")
        machine.succeed("journalctl -u tabs6-charge | grep -q 'Watchdog timeout'")

    with subtest("the bus hangs, and --safe with it"):
        machine.succeed(f"mv {chip}/12 {chip}/12.old; mkfifo {chip}/12")
        machine.wait_until_succeeds("test $(systemctl show -P NRestarts tabs6-charge) -ge 2", timeout=150)
        machine.succeed(f"mv {chip}/12.old {chip}/12")
        machine.wait_until_succeeds(limits(25, 38, 76), timeout=150)
  '';
}
