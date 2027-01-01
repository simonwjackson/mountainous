"""tabs6-charged, built with -DFAKE_CHIP, against files for the chip and /sys."""
import os
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

PROGRAM = sys.argv.pop(1)


class Charged(unittest.TestCase):
    def setUp(self):
        self.sys = Path(tempfile.mkdtemp())
        self.chip = self.sys / "chip"
        self.iio = self.sys / "bus/iio/devices/iio:device1"
        self.gauge = self.sys / "class/power_supply/sm5705-fuelgauge"
        for d in (self.chip, self.iio, self.gauge):
            d.mkdir(parents=True)
        # Plugged in, as the boot firmware leaves it: 1800 mA, 100 mA, 4.20 V.
        for reg, value in {"08": 0x21, "09": 0x08, "0c": 0xB5, "0d": 0x80 | 68,
                           "10": 0x40, "12": 0x40 | 21, "pin": 0}.items():
            (self.chip / reg).write_text(f"{value}\n")
        self.temp(25000)
        (self.iio / "in_temp_charger_therm_input").write_text("35000\n")
        self.battery(3900, 1500)

    def temp(self, value):
        (self.iio / "in_temp_battery_therm_input").write_text(f"{value}\n")

    def battery(self, mv, ma):
        (self.gauge / "voltage_now").write_text(f"{mv * 1000}\n")
        (self.gauge / "current_now").write_text(f"{ma * 1000}\n")

    def reg(self, name):
        return int((self.chip / name).read_text())

    def run_it(self, *args):
        self.proc = subprocess.Popen([PROGRAM, *args], stdin=subprocess.PIPE,
                                     stdout=subprocess.PIPE, text=True,
                                     env={**os.environ, "TABS6_SYSFS": str(self.sys)})
        self.addCleanup(lambda: (self.proc.stdin.close(), self.proc.wait(5),
                                 self.proc.stdout.close()))
        return self.wait()

    def wait(self):
        lines = []
        while not (line := self.proc.stdout.readline()).startswith("next "):
            self.assertTrue(line, "it ended")
            lines.append(line)
        return "".join(lines)

    def tick(self, n=1):
        said = ""
        for _ in range(n):
            self.proc.stdin.write("\n")
            self.proc.stdin.flush()
            said += self.wait()
        return said

    def limits(self):
        return self.reg("0d") & 0x7F, self.reg("10") & 0x3F

    def test_normal_charge_keeps_the_other_bits_and_never_raises_the_voltage(self):
        self.assertIn("charging: input 2000 mA, battery 2000 mA", self.run_it("0"))
        self.assertEqual(self.limits(), (76, 38))
        self.assertEqual(self.reg("0d") & 0x80, 0x80)
        self.assertEqual(self.reg("10") & 0x40, 0x40)
        self.assertEqual(self.reg("12"), 0x40 | 21)
        self.assertEqual(self.reg("pin"), 0)

    def test_an_unknown_age_lowers_a_high_voltage(self):
        (self.chip / "12").write_text(str(0x40 | 36))
        self.run_it()
        self.assertEqual(self.reg("12"), 0x40 | 25)  # 4.24 V

    def test_it_pauses_at_41_and_resumes_at_39(self):
        self.battery(4100, 1500)
        self.run_it("0")
        for adc in (33000, 40609, 41500):
            self.temp(adc)
            self.tick()
            self.assertEqual(self.reg("pin"), 0)
        self.temp(41647)  # 41.0 C on Samsung's table
        self.assertIn("stopped, battery warm", self.tick())
        self.assertEqual(self.reg("pin"), 1)
        self.assertEqual(self.limits(), (76, 2))
        self.battery(4050, 0)
        self.temp(40100)
        self.tick()
        self.assertEqual(self.reg("pin"), 1)
        self.temp(39600)
        self.assertIn("charging:", self.tick())
        self.assertEqual(self.reg("pin"), 0)
        self.assertEqual(self.limits(), (76, 38))

    def test_a_warm_low_battery_charges_slower_to_less(self):
        (self.chip / "12").write_text(str(0x40 | 36))
        self.run_it("0")
        for adc in (34000, 42500):
            self.temp(adc)
            self.tick()
        self.assertEqual(self.reg("pin"), 0)
        self.assertEqual(self.reg("10") & 0x3F, 34)  # 1800 mA
        self.assertEqual(self.reg("12") & 0x3F, 16)  # 4.15 V

    def test_no_sensor_means_safe_limits(self):
        (self.iio / "in_temp_battery_therm_input").unlink()
        self.assertIn("a sensor is missing", self.run_it("0"))
        self.assertEqual(self.limits(), (15, 7))
        self.assertEqual(self.reg("12") & 0x3F, 16)

    def test_an_open_sensor_stops(self):
        self.temp(-40000)
        self.assertIn("not plausible", self.run_it("0"))
        self.assertEqual(self.reg("pin"), 1)

    def test_a_chip_that_sources_vbus_is_left_alone(self):
        (self.chip / "0c").write_text(str(0xB7))
        before = {f.name: f.read_text() for f in self.chip.iterdir()}
        self.run_it("0")
        self.tick(3)
        self.assertEqual(before, {f.name: f.read_text() for f in self.chip.iterdir()})

    def test_unplugged_waits_at_safe_limits(self):
        self.run_it("0")
        (self.chip / "08").write_text(str(0x22))
        self.tick()
        self.assertEqual(self.limits(), (15, 7))

    def test_a_silent_chip_stops_the_charge(self):
        self.run_it("0")
        (self.chip / "09").unlink()
        self.tick()
        self.assertEqual(self.reg("pin"), 1)

    def test_safe(self):
        env = {**os.environ, "TABS6_SYSFS": str(self.sys)}
        self.assertEqual(subprocess.run([PROGRAM, "--safe"], env=env).returncode, 0)
        self.assertEqual(self.limits(), (15, 7))
        (self.chip / "0c").write_text("7")
        (self.chip / "0d").write_text("76")
        self.assertEqual(subprocess.run([PROGRAM, "--safe"], env=env).returncode, 0)
        self.assertEqual(self.reg("0d"), 76)
        self.assertEqual(subprocess.run([PROGRAM, "x"], env=env, stderr=subprocess.DEVNULL).returncode, 2)


if __name__ == "__main__":
    unittest.main()
