"""Erase one of the backup disks and format it for pool-backup, by hand.

  pool-backup-format SERIAL                          look, change nothing
  pool-backup-format SERIAL --confirm wipe-SERIAL    erase the disk and format it

It takes only the serial numbers in the configuration, only at their exact size,
and no disk that something uses. The disk has to have passed a long self-test
(smartctl -t long): one that still runs, was interrupted or found an error is not
enough. A disk that already holds this backup's file system needs
--confirm erase-backup-SERIAL.

It opens the disk once, checks that handle, and erases and formats through it
(pool_backup_disk.py), so a disk that drops off cannot be mistaken for another.
"""

import json
import os
import sys
from pathlib import Path

import pool_backup_disk as disks

CONFIG = json.loads(Path(os.environ["POOL_BACKUP_CONFIG"]).read_text())


def refuse(why):
    sys.exit(f"refused, nothing was changed: {why}")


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


def smart(disk):
    """The disk's own report, through the handle. Reading it disturbs no self-test."""
    drive = disk.tool("smartctl", "--json", "--capabilities", "--log=selftest", "-d", "sat", disk.path, capture_output=True)
    try:
        return json.loads(drive.stdout)
    except ValueError:
        return {}


def main(args):
    if os.geteuid() != 0:
        sys.exit("only root can do this")
    if not args or len(args) not in (1, 3) or (len(args) == 3 and args[1] != "--confirm"):
        sys.exit(__doc__)
    serial = args[0]
    names = {facts["serial"]: name for name, facts in CONFIG["disks"].items()}
    if serial not in names:
        refuse(f"{serial} is not one of {', '.join(names)}")
    name = names[serial]
    want = CONFIG["disks"][name]["uuid"]
    changing = False
    try:
        with disks.hold(CONFIG, serial, exclusive=True) as disk:
            if CONFIG["idPrefix"].startswith("ata-"):
                if reason := self_test(smart(disk)):
                    refuse(reason)
            if len(disk.ranges()) > 1:
                with disk.partition() as part:
                    holds = part.holds()
            else:
                holds = disk.holds()
            backup = holds.get("UUID") == want
            word = f"erase-backup-{serial}" if backup else f"wipe-{serial}"
            print(f"{serial}: {CONFIG['bytes']} bytes, holds {holds.get('TYPE', 'no file system')} {holds.get('LABEL', '')} {holds.get('UUID', '')}")
            if backup:
                print("This disk holds the backup.")
            if len(args) == 1:
                print(f"Nothing was changed. To erase it: pool-backup-format {serial} --confirm {word}")
                return
            if args[2] != word:
                refuse(f"to erase it, say --confirm {word}")
            changing = True
            disks.make_filesystem(disk, f"borg-{name}", want)
    except (disks.Problem, OSError) as error:
        if not changing:
            refuse(str(error))
        sys.exit(f"it broke off: {error}. No other disk was touched. Start again when {serial} is back.")
    print(f"{serial} is formatted. Next: pool-backup init {name}")


if __name__ == "__main__":
    main(sys.argv[1:])
