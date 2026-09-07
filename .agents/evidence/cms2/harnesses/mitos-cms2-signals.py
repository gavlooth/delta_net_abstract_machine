import os
import signal
import subprocess
import time
from pathlib import Path

repo = Path('/home/heefoo/Documents/code/c3-experiments/mito')
workspace = Path('/tmp/mitos-cms2-run.C1YHM4/safety')
package = repo / 'scripts/package-symbolic.sh'
runtime = repo / 'build/mitos'
blocking_c3c = workspace / 'blocking-c3c'
shader = Path('/tmp/mitos-cms5/delta_net.spv')

for signal_name, signal_number, expected in (
    ('HUP', signal.SIGHUP, 129),
    ('INT', signal.SIGINT, 130),
    ('TERM', signal.SIGTERM, 143),
):
    parent = workspace / f'python-signal-{signal_name}'
    parent.mkdir()
    marker = parent / 'native-build-entered'
    output = parent / 'output'
    log_path = parent / 'publisher.log'
    environment = os.environ.copy()
    environment.update({
        'SIGNAL_MARKER': str(marker),
        'MITOS_BIN': str(runtime),
        'MITOS_C3C': str(blocking_c3c),
        'MITOS_VULKAN_SHADER': str(shader),
        'LC_ALL': 'C',
    })
    command = [
        'bash', str(package), '--output-dir', str(output),
        '--native', 'binary',
    ]
    with log_path.open('wb') as log:
        process = subprocess.Popen(
            command,
            cwd=repo,
            env=environment,
            stdout=log,
            stderr=subprocess.STDOUT,
            start_new_session=True,
        )
        deadline = time.monotonic() + 30
        while not marker.is_file() and process.poll() is None and time.monotonic() < deadline:
            time.sleep(0.01)
        if not marker.is_file():
            process.kill()
            raise AssertionError(f'{signal_name} publisher never reached native build')
        os.killpg(process.pid, signal_number)
        status = process.wait(timeout=30)
    residue = sorted(
        list(parent.glob('.mitos-symbolic-stage.*'))
        + list(parent.glob('.mitos-symbolic-relocated.*'))
    )
    print(f'signal={signal_name} status={status} marker={marker.read_text().strip()} residue={residue}')
    assert status == expected
    assert not output.exists() and not output.is_symlink()
    assert not residue

print('HUP/INT/TERM exact status and owned-stage cleanup passed')
