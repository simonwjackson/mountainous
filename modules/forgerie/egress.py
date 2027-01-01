"""Count physical-interface transmit bytes by UTC calendar month."""
import argparse
from datetime import datetime, timezone
import json
import os
from pathlib import Path
import tempfile

WARN = 7 * 10**12
STOP = 8 * 10**12


def advance(previous, month, boot, sent):
    if sent < 0:
        raise ValueError('negative network counter')
    if previous is None:
        # On first use count this boot's bytes, even if it began last month.
        return dict(month=month, boot=boot, sent=sent, total=sent)
    old_month, old_boot, old_sent, old_total = (previous[k] for k in ('month', 'boot', 'sent', 'total'))
    if (type(old_sent) is not int or type(old_total) is not int or min(old_sent, old_total) < 0
            or not isinstance(old_boot, str) or not isinstance(old_month, str) or month < old_month):
        raise ValueError('invalid or future egress checkpoint')
    # When a poll crosses midnight, charge the whole interval to the new month.
    delta = sent - old_sent if boot == old_boot and sent >= old_sent else sent
    return dict(month=month, boot=boot, sent=sent, total=(old_total if month == old_month else 0) + delta)


def save(path, value):
    with tempfile.NamedTemporaryFile(mode='w', dir=path.parent, delete=False) as out:
        tmp = Path(out.name)
        try:
            json.dump(value, out)
            out.flush()
            os.fchmod(out.fileno(), 0o644)
            os.fsync(out.fileno())
            os.replace(tmp, path)
        finally:
            tmp.unlink(missing_ok=True)
    fd = os.open(path.parent, os.O_DIRECTORY)
    try:
        os.fsync(fd)
    finally:
        os.close(fd)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('action', choices=('sample', 'check'))
    parser.add_argument('--state', type=Path, required=True)
    parser.add_argument('--tx-bytes', type=Path, required=True)
    parser.add_argument('--boot-id', type=Path, default=Path('/proc/sys/kernel/random/boot_id'))
    args = parser.parse_args()
    try:
        try:
            previous = json.loads(args.state.read_text())
            if not isinstance(previous, dict):
                raise ValueError('invalid egress checkpoint')
        except FileNotFoundError:
            if args.action != 'sample':
                raise
            previous = None
        month = datetime.now(timezone.utc).strftime('%Y-%m')
        value = advance(previous, month, args.boot_id.read_text().strip(), int(args.tx_bytes.read_text()))
        if args.action == 'check':
            if value['total'] >= STOP:
                raise ValueError('monthly transmit counter reached 8 TB')
        else:
            save(args.state, value)
            if value['total'] >= WARN and (previous is None or previous['month'] != month or previous['total'] < WARN):
                print(f'<4>Fuji sent {value["total"] / 10**12:.3f} TB in {month} UTC (warning: 7 TB)')
    except (OSError, KeyError, TypeError, ValueError) as error:
        parser.exit(1, f'egress: {error}\n')


if __name__ == '__main__':
    main()
