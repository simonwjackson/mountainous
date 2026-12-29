"""Erase one of the backup disks and format it for pool-backup, by hand.

  pool-backup-format SERIAL                          look, change nothing
  pool-backup-format SERIAL --confirm wipe-SERIAL    erase the disk and format it

It takes only the serial numbers in the configuration, only at their exact size,
and no disk that something uses. The disk has to have passed a long self-test
(pool-backup-selftest-DISK.service): one that still runs, was interrupted or found an error is not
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
from pool_backup_smart import report, self_test

CONFIG = json.loads(Path(os.environ["POOL_BACKUP_CONFIG"]).read_text())


def refuse(why):
    sys.exit(f"refused, nothing was changed: {why}")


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
                if reason := self_test(report(disk)):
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
