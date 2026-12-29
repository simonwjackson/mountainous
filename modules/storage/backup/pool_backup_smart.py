"""What the machine and its disks say about themselves: heat and self-tests.

Long work on a machine whose fan stopped can break it. So a run, a check and a
self-test begin only when every temperature is known and low enough, look again
all the time, and stop when one is too high or cannot be read any more.
"""

import contextlib
import json
import os
import signal
import subprocess
import sys
import threading
import time
from pathlib import Path

import pool_backup_disk as disks
from pool_backup_disk import Problem


class Hot(Problem):
    """Too hot, or nobody knows."""


def smart(path, *what, tool=None, bridge=False):
    """smartctl's report as JSON; its exit code is a set of flags, not a failure."""
    kind = ["-d", "sat"] if tool or bridge else []
    run = tool or (lambda *args, **kw: subprocess.run(args, text=True, check=False, **kw))
    try:
        return json.loads(run("smartctl", "--json", *what, *kind, path, capture_output=True, timeout=60).stdout)
    except (ValueError, OSError, subprocess.TimeoutExpired):
        return {}


# ------------------------------------------------------------- temperatures


def cpu(config):
    """The hottest sensor of the processor; None when there is none to read."""
    found = []
    for chip in Path(config["hwmon"]).glob("*"):
        try:
            if (chip / "name").read_text().strip() in ("coretemp", "k10temp", "zenpower"):
                found += [int(sensor.read_text()) / 1000 for sensor in chip.glob("temp*_input")]
        except (OSError, ValueError):
            return None
    return max(found, default=None)


def of_disk(path, bridge=False):
    try:
        found = smart(path, "-A", bridge=bridge)["temperature"]["current"]
    except (KeyError, TypeError):
        return None
    # A bridge that does not know says 0.
    return found if isinstance(found, int) and found > 0 else None


def watched(config, serial):
    """What gets warm by this work: (name, how to read it, its limit)."""
    limit = config["maxCelsius"]
    found = [("the processor", lambda: cpu(config), limit["cpu"])]
    # A disk that is not there is a message of its own.
    link = disks.by_id(config, serial)
    if Path(link).is_block_device():
        found.append((f"the disk {serial}", lambda: of_disk(link, bridge=True), limit["disk"]))
    for member in config["poolDisks"]:
        block = Path("/sys/class/block", os.path.basename(os.path.realpath(member)), "queue/rotational")
        ssd = block.is_file() and block.read_text().strip() == "0"
        found.append((f"the pool's disk {os.path.basename(member)}", lambda path=member: of_disk(path), limit["ssd" if ssd else "disk"]))
    return found


def heat(config, serial, wait):
    """Why the work must not go on; None when all is cool. `wait` lies between two
    looks, as one short peak or one lost answer is no reason."""
    def wrong(read, limit):
        now = read()
        return "cannot be read" if now is None else f"is {now:.0f} °C, over {limit}" if now > limit else None

    doubtful = [(name, read, limit) for name, read, limit in watched(config, serial) if wrong(read, limit)]
    if not doubtful or wait(5):
        return None
    # Gone in between: that is a disk that dropped off, not one that is hot.
    here = {name for name, _, _ in watched(config, serial)}
    left = [f"the temperature of {name} {text}" for name, read, limit in doubtful if name in here and (text := wrong(read, limit))]
    return "; ".join(left) or None


@contextlib.contextmanager
def kept_cool(config, serial):
    """Runs the body only while it is cool: else its children end and Hot comes up."""
    done = threading.Event()
    if why := heat(config, serial, done.wait):
        raise Hot(f"not started: {why}")
    reason = []

    def stop(*_):
        for stat in Path("/proc").glob("[0-9]*/stat"):
            with contextlib.suppress(OSError):
                if int(stat.read_text().rpartition(")")[2].split()[1]) == os.getpid():
                    os.kill(int(stat.parent.name), signal.SIGTERM)
        raise Hot(f"stopped: {reason[0]}")

    def watch():
        while not done.wait(config["watchSeconds"]):
            try:
                why = heat(config, serial, done.wait)
            except Exception as error:  # noqa: BLE001 - no watch is no work
                why = f"the temperatures cannot be watched: {error}"
            if why and not done.is_set():
                print(f"too hot or not known: {why}", file=sys.stderr, flush=True)
                reason.append(why)
                os.kill(os.getpid(), signal.SIGUSR1)
                return

    before = signal.signal(signal.SIGUSR1, stop)
    guard = threading.Thread(target=watch, daemon=True)
    guard.start()
    try:
        yield
    finally:
        done.set()
        guard.join()
        signal.signal(signal.SIGUSR1, before)


# ------------------------------------------------------------- self-test


def self_test(report):
    """Why a disk's SMART report does not allow formatting; None when it does."""
    try:
        status = report["ata_smart_data"]["self_test"]["status"]["value"]
    except (KeyError, TypeError):
        return "the disk does not say whether a self-test runs"
    # The high four bits are the state, the low four what is left in tens of
    # percent. A test in its last part has nothing left and still runs.
    if status >> 4 == 15:
        return f"the disk still runs a self-test, {(status & 15) * 10} % to go"
    if status >> 4 != 0:
        return f"the last self-test did not end well: {report['ata_smart_data']['self_test']['status'].get('string', status)}"
    try:
        last = report["ata_smart_self_test_log"]["standard"]["table"][0]
        long, ended = last["type"]["value"] & 0x7F == 2, last["status"]["value"] >> 4 == 0
    except (KeyError, IndexError, TypeError):
        return "the disk has no finished long self-test in its log"
    return None if long and ended else "the last self-test in the disk's log is not a long one that ended without error"


def report(disk):
    """The disk's own report, through the handle. Reading it disturbs no self-test."""
    return smart(disk.path, "--capabilities", "--log=selftest", tool=disk.tool)


def runs(answer):
    try:
        return answer["ata_smart_data"]["self_test"]["status"]["value"] >> 4 == 15
    except (KeyError, TypeError):
        return None


GOES_ON = "THE TEST MAY STILL RUN IN THE DISK: switch the disk off"


def end_test(disk):
    """Ends a self-test and looks whether it ended; what to add to the message."""
    for _ in range(3):
        with contextlib.suppress(subprocess.TimeoutExpired):
            disk.tool("smartctl", "-X", "-d", "sat", disk.path, capture_output=True, timeout=60)
        if runs(report(disk)) is False:
            return ""
        time.sleep(1)
    return f"; {GOES_ON}"


def long_test(config, serial, wait):
    """One long self-test from its start to its end, only while it is cool."""
    with disks.hold(config, serial) as disk:
        if why := heat(config, serial, wait):
            raise Hot(f"not started: {why}")
        if runs(report(disk)) is not False:
            raise Problem("the disk runs a self-test already, or does not say")
        try:
            if disk.tool("smartctl", "-t", "long", "-d", "sat", disk.path, capture_output=True, timeout=60).returncode & 7:
                raise Problem("the disk did not take the order for a self-test")
            silent = 0
            while True:
                wait(config["watchSeconds"])
                if not disk.attached():
                    raise Problem("the disk dropped off during its self-test")
                if why := heat(config, serial, wait):
                    raise Hot(f"self-test stopped: {why}")
                going = runs(answer := report(disk))
                silent = silent + 1 if going is None else 0
                if going is False:
                    break
                if silent > 3:
                    raise Problem("the disk does not say any more how its self-test goes")
        except Exception as error:
            # A test goes on inside the disk, also without us.
            raise (Hot if isinstance(error, Hot) else Problem)(f"{error}{end_test(disk)}") from error
        if why := self_test(answer):
            raise Problem(why)
