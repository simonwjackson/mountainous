import importlib.util
from pathlib import Path
import subprocess
import sys
import tempfile

script = Path(sys.argv[1])
spec = importlib.util.spec_from_file_location('egress', script)
egress = importlib.util.module_from_spec(spec)
spec.loader.exec_module(egress)
assert egress.advance(None, '2027-01', 'boot1', 5)['total'] == 5
current = egress.advance(None, '2027-01', 'boot1', 400)
assert egress.advance(current, '2027-01', 'boot1', 501)['total'] == 501
assert egress.advance(current, '2027-01', 'boot2', 120)['total'] == 520
assert egress.advance(current, '2027-02', 'boot1', 403)['total'] == 3

with tempfile.TemporaryDirectory() as root:
    root = Path(root)
    tx, boot, state = (root / name for name in ('tx', 'boot', 'state'))
    boot.write_text('first')
    tx.write_text(str(egress.WARN - 1))

    def run(action):
        return subprocess.run([sys.executable, script, action, '--state', state, '--tx-bytes', tx,
                               '--boot-id', boot], text=True, capture_output=True)

    assert run('check').returncode != 0
    assert run('sample').returncode == 0
    tx.write_text(str(egress.WARN))
    assert 'warning: 7 TB' in run('sample').stdout
    assert not run('sample').stdout
    tx.write_text(str(egress.STOP - 1))
    assert run('check').returncode == 0
    assert run('sample').returncode == 0
    boot.write_text('second')
    tx.write_text('1')
    assert '8 TB' in run('check').stderr
    assert run('sample').returncode == 0
    assert run('check').returncode != 0
    state.write_text('null')
    assert run('check').returncode != 0
print('egress checks passed')
