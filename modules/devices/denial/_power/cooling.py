"""Only unmasked maxima are safe to acquire or restore.

Both pinned kernels publish aggregate QoS, not the last sysfs request.
A different writer requesting exactly our value cannot be distinguished.
Never remove the service while restore.json exists: recovery needs the unit
and this boot's journal. An interrupted submission needs operator review.
"""
from pathlib import Path


def cooling(root: Path, domain):
    thermal = root / 'class/thermal'
    if domain.id == 'gpu':
        types = {'devfreq-3d00000.gpu'}
    else:
        cpus = domain.cpus() or [int(domain.id.removeprefix('policy'))]
        types = {f'cpufreq-cpu{cpu}' for cpu in cpus}
    found = False
    for device in thermal.glob('cooling_device*'):
        if (device / 'type').read_text().strip() not in types:
            continue
        found = True
        if (device / 'cur_state').read_text().strip() != '0':
            return True
    if not found:
        raise ValueError(f'{domain.id} cooling state unavailable')
    return False


def guard(root, domain):
    if cooling(root, domain):
        raise ValueError(f'{domain.id} cooling active; retry when cool')
