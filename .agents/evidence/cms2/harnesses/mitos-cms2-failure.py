import os
import stat
import subprocess
from pathlib import Path

repo = Path('/home/heefoo/Documents/code/c3-experiments/mito')
workspace = Path('/tmp/mitos-cms2-run.C1YHM4/safety')
package = repo / 'scripts/package-symbolic.sh'
runtime = repo / 'build/mitos'
shader = Path('/tmp/mitos-cms5/delta_net.spv')
failing_c3c = workspace / 'failing-c3c'
failing_c3c.write_text('#!/usr/bin/env bash\nif [[ \"${1:-}\" == \"--version\" ]]; then printf \"fake-c3c 1\\n\"; exit 0; fi\nexit 23\n')
failing_c3c.chmod(failing_c3c.stat().st_mode | stat.S_IXUSR)

source_builds_before = {str(path) for path in Path('/tmp').glob('mitos-symbolic-source-build.*')}
for mode in ('binary', 'sources'):
    parent = workspace / f'failure-build-{mode}'
    parent.mkdir()
    output = parent / 'output'
    environment = os.environ.copy()
    environment.update({
        'MITOS_BIN': str(runtime),
        'MITOS_C3C': str(failing_c3c),
        'MITOS_PYTHON': 'python3',
        'MITOS_VULKAN_SHADER': str(shader),
        'LC_ALL': 'C',
    })
    result = subprocess.run(
        ['bash', str(package), '--output-dir', str(output), '--native', mode],
        cwd=repo,
        env=environment,
        text=True,
        stdout=subprocess.PIPE,
        stderr=subprocess.STDOUT,
        check=False,
    )
    residue = sorted(
        list(parent.glob('.mitos-symbolic-stage.*'))
        + list(parent.glob('.mitos-symbolic-relocated.*'))
    )
    final_line = result.stdout.rstrip().splitlines()[-1] if result.stdout.rstrip() else '(no output)'
    print(f'mode={mode} status={result.returncode} final={final_line} residue={residue}')
    assert result.returncode == 23
    assert not output.exists() and not output.is_symlink()
    assert not residue

source_builds_after = {str(path) for path in Path('/tmp').glob('mitos-symbolic-source-build.*')}
print(f'source-build residue delta={sorted(source_builds_after - source_builds_before)}')
assert source_builds_after == source_builds_before
print('binary/sources failure EXIT cleanup passed')
