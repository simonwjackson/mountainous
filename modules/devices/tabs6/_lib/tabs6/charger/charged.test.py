"""tabs6-charged, built with -DFAKE_CHIP, against files for the chip and /sys."""
import os
import signal
import socket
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
        # Plugged in: 1800 mA, 100 mA, 4.20 V.
        for reg, value in {"08": 0x21, "09": 0x08, "0c": 0xB5, "0d": 0x80 | 68,
                           "10": 0x40, "12": 0x40 | 21, "15": 0x2C, "pin": 0}.items():
            (self.chip / reg).write_text(f"{value}\n")
        self.systemd = socket.socket(socket.AF_UNIX, socket.SOCK_DGRAM | socket.SOCK_NONBLOCK)
        self.systemd.bind(str(self.sys / "notify"))
        self.addCleanup(self.systemd.close)
        self.temp(25000)
        (self.iio / "in_temp_charger_therm_input").write_text("35000\n")
        self.battery(3900, 1500)

    def temp(self, value):
        (self.iio / "in_temp_battery_therm_input").write_text(f"{value}\n")

    def battery(self, mv, ma):
        (self.gauge / "voltage_now").write_text(f"{mv * 1000}\n")
        (self.gauge / "current_now").write_text(f"{ma * 1000}\n")

    def volt(self):
        return self.reg("12") & 0x3F

    def writes(self):
        log = self.chip / "writes"
        lines = log.read_text().split("\n")[:-1] if log.exists() else []
        return [(r, int(v)) for r, v in (line.split() for line in lines)]

    def reg(self, name):
        return int((self.chip / name).read_text())

    def run_it(self, *args):
        self.proc = subprocess.Popen([PROGRAM, *args], stdin=subprocess.PIPE,
                                     stdout=subprocess.PIPE, text=True,
                                     env={**os.environ, "TABS6_SYSFS": str(self.sys),
                                          "NOTIFY_SOCKET": str(self.sys / "notify")})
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

    def test_normal_charge_keeps_the_other_bits(self):
        self.assertIn("charging: input 2000 mA, battery 2000 mA", self.run_it())
        self.assertEqual(self.limits(), (76, 38))
        self.assertEqual(self.reg("0d") & 0x80, 0x80)
        self.assertEqual(self.reg("10") & 0x40, 0x40)
        self.assertEqual(self.reg("12"), 0x40 | 16)  # 4.15 V, auto-stop stays
        self.tick(2)
        self.assertEqual(self.reg("12"), 0x40 | 36)  # 4.35 V
        self.assertEqual(self.reg("pin"), 0)

    def test_it_never_writes_more_than_4350_mv(self):
        (self.chip / "12").write_text(str(0x40 | 63))
        self.run_it()
        self.tick(20)
        self.assertEqual(self.volt(), 36)
        self.assertLessEqual(max(v & 0x3F for r, v in self.writes() if r == "12"), 36)

    def count(self, text=None):
        file = self.sys / "var/lib/tabs6-charge/charged-mah"
        if text is not None:
            file.parent.mkdir(parents=True, exist_ok=True)
            file.write_text(text)
        return file.read_text()

    def test_the_count_picks_the_full_voltage(self):
        cases = {"0\n": 36, f"{178 * 7040 - 100}\n": 36, f"{178 * 7040}\n": 34, f"{278 * 7040}\n": 32,
                 f"{578 * 7040}\n": 30, f"{878 * 7040}\n": 25,
                 # Unknown is old.
                 "": 25, "\n": 25, "-5\n": 25, "unknown\n": 25, "12": 25, "9" * 30 + "\n": 25}
        for text, volt in cases.items():
            with self.subTest(text):
                self.setUp()
                self.count(text)
                self.run_it()
                self.assertEqual(self.volt(), 16)
                self.tick(3)
                self.assertEqual(self.volt(), volt)
                if not text.strip().isdigit():
                    self.assertEqual(self.count(), text)

    def test_a_count_that_vanished_is_unknown(self):
        mark = self.sys / "var/lib/tabs6-charge-counted"
        folder = self.sys / "var/lib/tabs6-charge"

        def again():
            self.proc.kill()
            self.proc.wait(5)
            said = self.run_it()
            self.tick(3)
            return said

        # The first start ever: 122 cycles, also a second time before a save.
        folder.mkdir(parents=True)
        self.assertIn("122 cycles", self.run_it())
        self.assertIn("122 cycles", again())
        self.assertEqual((self.volt(), mark.exists()), (36, False))
        self.tick(20)
        self.assertEqual((self.count(), mark.exists()), ("70\n", True))
        self.assertIn("122 cycles", again())
        # The file gone, then its whole directory; and it stays unknown.
        (folder / "charged-mah").unlink()
        self.assertIn("full at 4240 mV", again())
        self.assertEqual(self.volt(), 25)
        self.tick(40)
        self.assertFalse((folder / "charged-mah").exists())
        folder.rmdir()
        self.assertIn("full at 4240 mV", again())
        # A number put back by hand counts again.
        self.count("7040\n")
        self.assertIn("123 cycles", again())
        self.assertEqual(self.volt(), 36)
        # A count from before the mark leaves one.
        mark.unlink()
        again()
        self.assertTrue(mark.exists())

    def test_it_counts_what_goes_in(self):
        self.count("1000\n")
        self.run_it()
        self.tick(16)  # 1500 mA for 160 s: 66 mAh
        self.assertEqual(self.count(), "1000\n")
        self.tick()
        self.assertEqual(self.count(), "1070\n")
        # Out of the battery is not in, and unplugging saves the rest.
        self.tick(5)
        self.battery(3900, -800)
        self.tick(20)
        self.assertEqual(self.count(), "1070\n")
        (self.chip / "08").write_text(str(0x22))
        self.tick()
        self.assertEqual(self.count(), "1091\n")
        # It goes on from there.
        self.proc.kill()
        self.proc.wait(5)
        (self.chip / "08").write_text(str(0x21))
        self.battery(3900, 1500)
        self.run_it()
        self.tick(17)
        self.assertEqual(self.count(), "1161\n")

    def test_no_place_for_the_count(self):
        self.run_it()
        self.tick(40)
        self.assertEqual((*self.limits(), self.volt()), (76, 38, 36))

    def test_it_pauses_at_41_and_resumes_at_39(self):
        self.battery(4100, 1500)
        self.run_it()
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
        self.run_it()
        for adc in (34000, 42500):
            self.temp(adc)
            self.tick()
        self.assertEqual(self.reg("pin"), 0)
        self.assertEqual(self.reg("10") & 0x3F, 34)  # 1800 mA
        self.assertEqual(self.reg("12") & 0x3F, 16)  # 4.15 V
        # And back: the chip keeps what it is told, so it must be raised again.
        for adc in (36000, 30000):
            self.temp(adc)
            self.tick()
            self.assertEqual(self.volt(), 16)
        self.tick()
        self.assertEqual(self.volt(), 36)
        self.assertEqual(self.limits(), (76, 38))

    def test_a_lost_reading_and_back(self):
        self.run_it()
        self.tick(2)
        self.assertEqual(self.volt(), 36)
        sensor = self.iio / "in_temp_battery_therm_input"
        sensor.unlink()
        self.tick()
        self.assertEqual((*self.limits(), self.volt()), (15, 7, 16))
        self.temp(25000)
        self.tick()
        self.assertEqual((*self.limits(), self.volt()), (76, 38, 16))
        self.tick(2)
        self.assertEqual(self.volt(), 36)

    def test_replug(self):
        self.run_it()
        self.tick(2)
        self.assertEqual(self.volt(), 36)
        (self.chip / "08").write_text(str(0x22))
        self.tick()
        self.assertEqual((*self.limits(), self.volt()), (15, 7, 16))
        (self.chip / "08").write_text(str(0x21))
        self.tick(2)
        self.assertEqual(self.volt(), 16)
        self.tick()
        self.assertEqual((*self.limits(), self.volt()), (76, 38, 36))

    def test_killed_and_started_again_in_each_state(self):
        # name: temperature, mV, mA, then pin, charge code and volt code at the end
        states = {
            "normal": (25000, 3900, 1500, 0, 38, 36),
            "paused": (40609, 4100, 0, 1, 2, 16),
            "warm": (43000, 3900, 1500, 0, 34, 16),
            "hot": (52000, 3900, 0, 1, 2, 16),
            "cold": (7000, 4100, 0, 1, 2, 16),
            "lost": (None, 3900, 400, 0, 7, 16),
        }
        for name, (adc, mv, ma, pin, charge, volt) in states.items():
            with self.subTest(name):
                self.battery(mv, ma)
                if adc is None:
                    (self.iio / "in_temp_battery_therm_input").unlink()
                else:
                    self.temp(adc)
                for _ in range(2):
                    self.run_it()
                    self.assertEqual(self.volt(), 16)
                    self.tick(3)
                    self.assertEqual((self.reg("pin"), self.reg("10") & 0x3F, self.volt()),
                                     (pin, charge, volt))
                    # As systemd does: kill, then ExecStopPost.
                    self.proc.kill()
                    self.proc.wait(5)
                    self.safe()
                    self.assertEqual((*self.limits(), self.volt()), (15, 7, 16))
                    self.assertEqual(self.reg("pin"), pin)

    def test_a_write_that_does_not_stick_stops_the_charge(self):
        for reg in ("0d", "10", "12"):
            with self.subTest(reg):
                self.setUp()
                (self.chip / f"stuck-{reg}").write_text("1")
                self.run_it()
                self.assertEqual(self.reg("pin"), 1)
                self.tick(3)
                self.assertEqual(self.reg("pin"), 1)
                (self.chip / f"stuck-{reg}").unlink()
                self.tick()
                self.assertEqual((self.reg("pin"), self.volt()), (0, 16))
                self.tick(3)
                self.assertEqual(self.volt(), 36)

    def reports(self):
        n = 0
        while True:
            try:
                self.assertEqual(self.systemd.recv(64), b"WATCHDOG=1")
            except BlockingIOError:
                return n
            n += 1

    def test_it_reports_only_whole_rounds(self):
        self.run_it()
        self.assertEqual(self.reports(), 1)
        self.tick(3)
        self.assertEqual(self.reports(), 3)
        # Paused is a whole round.
        self.battery(4100, 0)
        for adc in (33000, 41700):
            self.temp(adc)
            self.tick()
        self.assertEqual((self.reg("pin"), self.reports()), (1, 2))
        # A limit that does not stick is not.
        (self.chip / "10").write_text("60")
        (self.chip / "stuck-10").write_text("1")
        self.tick(2)
        self.assertEqual(self.reports(), 0)
        (self.chip / "stuck-10").unlink()
        self.tick()
        self.assertEqual(self.reports(), 1)
        # Unplugged, and while the chip sources VBUS.
        (self.chip / "08").write_text(str(0x22))
        self.tick()
        (self.chip / "0c").write_text("7")
        self.tick()
        self.assertEqual(self.reports(), 2)

    def test_a_stopped_program_reports_nothing(self):
        self.run_it()
        self.reports()
        self.proc.send_signal(signal.SIGSTOP)
        self.proc.stdin.write("\n" * 5)
        self.proc.stdin.flush()
        self.systemd.settimeout(1)
        with self.assertRaises(TimeoutError):
            self.systemd.recv(64)
        self.assertEqual(self.limits(), (76, 38))
        self.proc.kill()
        self.proc.wait(5)
        self.safe()
        self.assertEqual((*self.limits(), self.volt()), (15, 7, 16))

    def source(self, state=21, flags=0x99, devt="400000", amps=3, position=1):
        pdo = 100 << 10 | amps * 100
        for name, value in {
            "muic-000a": devt, "s2mm005-0020": bytes([state, 0, 0, flags]).hex(),
            "s2mm005-0260": (b"\x61\x51\0\0" + pdo.to_bytes(4, "little")).hex(),
            "s2mm005-0240": (b"\x42\x10\0\0" + (position << 28).to_bytes(4, "little")).hex(),
        }.items():
            (self.chip / name).write_text(value + "\n")

    def fast(self):
        self.source()
        said = self.run_it() + self.tick(80)
        self.assertEqual((*self.limits(), self.volt()), (116, 58, 36))
        return said

    def test_it_goes_to_3_a_in_steps(self):
        said = self.fast()
        self.assertIn("source: 3 A by Power Delivery", said)
        ups = [(v & 0x7F) * 25 + 100 for r, v in self.writes() if r == "0d"]
        self.assertEqual(ups, [2000, 2200, 2400, 2600, 2800, 3000])
        ups = [(v & 0x3F) * 50 + 100 for r, v in self.writes() if r == "10"]
        self.assertEqual(ups, [2000, 2200, 2400, 2600, 2800, 3000])

    def test_no_offer_no_more_than_2_a(self):
        cases = {"computer": {"devt": "040000"}, "1.5 A": {"flags": 0x91}, "default": {"flags": 0x89},
                 "2 A by PD": {"amps": 2}, "9 V": {"position": 2}, "detached": {"state": 0}}
        for name, case in cases.items():
            with self.subTest(name):
                self.setUp()
                self.source(**case)
                self.run_it()
                self.tick(40)
                self.assertEqual(self.limits(), (76, 38))
        with self.subTest("AICL off"):
            self.setUp()
            self.source()
            (self.chip / "15").write_text(str(0x0C))
            self.assertIn("AICL is off", self.run_it())
            self.tick(40)
            self.assertEqual(self.limits(), (76, 38))

    def test_what_changes_goes_down_within_a_second(self):
        changes = {
            "pull-up": lambda: self.source(flags=0x91),
            "unreadable": lambda: (self.chip / "s2mm005-0020").unlink(),
            "list": lambda: self.source(amps=2),
            "suspect": lambda: self.source(flags=0xFF),
            "AICL off": lambda: (self.chip / "15").write_text("0"),
            "by hand": lambda: ((self.sys / "run").mkdir(),
                                (self.sys / "run/tabs6-charge-2a").touch()),
        }
        for name, change in changes.items():
            with self.subTest(name):
                self.setUp()
                self.fast()
                change()
                self.tick()
                self.assertEqual(self.limits(), (76, 38))
        with self.subTest("unplugged"):
            self.setUp()
            self.fast()
            (self.chip / "08").write_text(str(0x22))
            self.tick()
            self.assertEqual((*self.limits(), self.volt()), (15, 7, 16))

    def test_a_sag_steps_down_and_stays(self):
        self.fast()
        (self.chip / "09").write_text(str(0x09))
        self.tick(4)
        self.assertEqual(self.limits()[0] * 25 + 100, 2600)
        (self.chip / "09").write_text(str(0x08))
        self.tick(300)
        self.assertEqual(self.limits()[0] * 25 + 100, 2600)
        # The next cable starts over.
        (self.chip / "08").write_text(str(0x22))
        self.tick()
        (self.chip / "08").write_text(str(0x21))
        self.tick(80)
        self.assertEqual(self.limits(), (116, 58))

    def test_killed_at_3_a(self):
        self.fast()
        self.proc.kill()
        self.proc.wait(5)
        self.safe()
        self.assertEqual((*self.limits(), self.volt()), (15, 7, 16))
        self.run_it()
        self.assertEqual(self.limits(), (76, 38))

    def test_a_step_up_that_does_not_stick(self):
        self.source()
        self.run_it()
        self.tick(2)
        (self.chip / "stuck-0d").write_text("1")
        self.tick()
        self.assertEqual(self.reg("pin"), 1)
        (self.chip / "stuck-0d").unlink()
        self.tick(10)  # one round
        self.assertEqual((self.reg("pin"), *self.limits()), (0, 76, 38))

    def test_what_goes_down_is_written_first(self):
        # Down in voltage, up in both currents.
        (self.chip / "12").write_text(str(0x40 | 36))
        self.run_it()
        self.assertEqual([r for r, _ in self.writes()], ["12", "10", "0d"])
        # Currents down, voltage up.
        (self.chip / "0d").write_text("100")
        (self.chip / "10").write_text("60")
        self.tick()
        (self.chip / "writes").unlink()
        (self.chip / "0d").write_text("100")
        (self.chip / "10").write_text("60")
        self.tick()
        self.assertEqual([r for r, _ in self.writes()], ["10", "0d", "12"])

    def test_no_sensor_means_safe_limits(self):
        (self.iio / "in_temp_battery_therm_input").unlink()
        self.assertIn("a sensor is missing", self.run_it())
        self.assertEqual(self.limits(), (15, 7))
        self.assertEqual(self.reg("12") & 0x3F, 16)

    def test_no_charger_sensor_means_safe_limits(self):
        for name, text in {"gone": None, "empty": "", "open": "-40000\n", "shorted": "125000\n"}.items():
            with self.subTest(name):
                self.setUp()
                sensor = self.iio / "in_temp_charger_therm_input"
                self.source()
                self.run_it()
                self.tick(80)
                self.assertEqual((*self.limits(), self.volt()), (116, 58, 36))
                sensor.unlink() if text is None else sensor.write_text(text)
                self.assertIn("a sensor is missing", self.tick(10))
                self.assertEqual((*self.limits(), self.volt(), self.reg("pin")), (15, 7, 16, 0))
                self.tick(20)
                self.assertEqual((*self.limits(), self.volt()), (15, 7, 16))
                sensor.write_text("35000\n")
                self.tick()
                self.assertEqual((*self.limits(), self.volt()), (76, 38, 16))

    def test_an_open_sensor_stops(self):
        self.temp(-40000)
        self.assertIn("not plausible", self.run_it())
        self.assertEqual(self.reg("pin"), 1)

    def test_a_chip_that_sources_vbus_is_left_alone(self):
        (self.chip / "0c").write_text(str(0xB7))
        before = {f.name: f.read_text() for f in self.chip.iterdir()}
        self.run_it()
        self.tick(3)
        self.assertEqual(before, {f.name: f.read_text() for f in self.chip.iterdir()})

    def test_unplugged_waits_at_safe_limits(self):
        self.run_it()
        (self.chip / "08").write_text(str(0x22))
        self.tick()
        self.assertEqual(self.limits(), (15, 7))

    def test_a_silent_chip_stops_the_charge(self):
        self.run_it()
        (self.chip / "09").unlink()
        self.tick()
        self.assertEqual(self.reg("pin"), 1)

    def safe(self, code=0):
        env = {**os.environ, "TABS6_SYSFS": str(self.sys)}
        self.assertEqual(subprocess.run([PROGRAM, "--safe"], env=env).returncode, code)

    def test_safe(self):
        (self.chip / "12").write_text(str(0x40 | 36))
        self.safe()
        self.assertEqual((*self.limits(), self.volt()), (15, 7, 16))
        # Nothing is written while the chip powers a USB device.
        (self.chip / "0c").write_text("7")
        (self.chip / "writes").unlink()
        self.safe()
        self.assertEqual(self.writes(), [])
        (self.chip / "0c").write_text("5")
        (self.chip / "12").write_text(str(0x40 | 36))
        (self.chip / "stuck-12").write_text("1")
        self.safe(1)
        self.assertEqual(self.reg("pin"), 1)

    def test_it_takes_no_setting(self):
        env = {**os.environ, "TABS6_SYSFS": str(self.sys)}
        self.assertEqual(subprocess.run([PROGRAM, "0"], env=env, stderr=subprocess.DEVNULL).returncode, 2)


if __name__ == "__main__":
    unittest.main()
