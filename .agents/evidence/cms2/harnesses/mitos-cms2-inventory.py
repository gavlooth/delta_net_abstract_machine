import hashlib
import json
import re
from pathlib import Path

repo = Path('/home/heefoo/Documents/code/c3-experiments/mito')
workspace = Path('/tmp/mitos-cms2-run.C1YHM4')
runtime = (repo / 'build/mitos').resolve()
c3c = Path('/home/heefoo/.c3/c3c').resolve()

symbolic_names = {
    'collections.mitos', 'core.mitos', 'division_error.mitos', 'main.mitos',
    'missing_dispatch.mitos', 'native.mitos', 'native_main.mitos',
    'native_min_error.mitos', 'neg.mitos',
}
forbidden = {'.git', '.jj', '.omp', '.agents', 'test', 'tests', 'history', 'histories'}

def digest(path: Path) -> str:
    hasher = hashlib.sha256()
    with path.open('rb') as stream:
        for block in iter(lambda: stream.read(1024 * 1024), b''):
            hasher.update(block)
    return hasher.hexdigest()

def parse_manifest(path: Path):
    fields = {}
    inventory = {}
    in_inventory = False
    for line in path.read_text().splitlines():
        if line == 'inventory_sha256:':
            in_inventory = True
            continue
        if in_inventory:
            match = re.fullmatch(r'([0-9a-f]{64})  (\./.+)', line)
            assert match, line
            inventory[match.group(2)] = match.group(1)
        elif '=' in line:
            key, value = line.split('=', 1)
            fields[key] = value
    return fields, inventory

for mode in ('none', 'binary', 'sources'):
    bundle = workspace / f'relocated-{mode}'
    all_files = {path.relative_to(bundle).as_posix(): path for path in bundle.rglob('*') if path.is_file()}
    for relative in all_files:
        assert not (set(Path(relative).parts) & forbidden), relative

    fields, inventory = parse_manifest(bundle / 'MANIFEST.txt')
    assert fields['expected_aot_container'] == '6.0'
    assert fields['expected_delta_schema'] == '6.0'
    assert fields['expected_host_abi'] == '3.0'
    assert fields['native_mode'] == mode
    assert Path(fields['aot_producer']).resolve() == runtime
    assert fields['aot_producer_sha256'] == digest(runtime)
    assert fields['main_aot_sha256'] == digest(bundle / 'pure/main.aot')
    if mode == 'none':
        assert fields['c3c_producer'] == 'not used for --native none'
        assert fields['c3c_producer_sha256'] == 'not used for --native none'
    else:
        assert Path(fields['c3c_producer']).resolve() == c3c
        assert fields['c3c_producer_sha256'] == digest(c3c)

    actual_inventory = {
        f'./{relative}': digest(path)
        for relative, path in all_files.items()
        if relative != 'MANIFEST.txt'
    }
    assert inventory == actual_inventory

    pure_expected = {f'pure/{name}' for name in symbolic_names} | {'pure/main.aot', 'pure/check-pure.sh'}
    assert {name for name in all_files if name.startswith('pure/')} == pure_expected
    licenses = {path.name for path in (bundle / 'LICENSES').iterdir() if path.is_file()}
    if mode == 'none':
        assert licenses == {'Mitos.LICENSE'}
    else:
        assert licenses == {'Mitos.LICENSE', 'MIR.LICENSE', 'MPC.LICENSE.md'}

    if mode == 'binary':
        native_expected = {f'native/app/{name}' for name in symbolic_names} | {
            'native/symbolic-embedding', 'native/check-native.sh', 'native/BUILD-RECIPE.txt',
        }
        assert {name for name in all_files if name.startswith('native/')} == native_expected
    elif mode == 'sources':
        full = bundle / 'full'
        project = json.loads((full / 'examples/symbolic/project.json').read_text())
        target = project['targets']['symbolic-embedding']
        for relative in target['sources-override']:
            assert (full / 'examples/symbolic' / relative).resolve().is_file(), relative
        for relative in project['c-sources']:
            assert (full / 'examples/symbolic' / relative).resolve().is_file(), relative

        allowed = {
            'full/check-native.sh', 'full/BUILD-RECIPE.txt', 'full/LICENSE',
            'full/examples/symbolic/native_embedding.c3',
            'full/examples/symbolic/project.json',
            'full/shaders/delta_net_kernels.h',
            'full/lib/mir/LICENSE',
            'full/lib/mpc.c3l/manifest.json',
            'full/lib/mpc.c3l/LICENSE.md',
        }
        allowed |= {f'full/examples/symbolic/{name}' for name in symbolic_names}
        allowed |= {f'full/src/{Path(relative).name}' for relative in target['sources-override'] if relative.startswith('../../src/')}
        allowed |= {f'full/csource/{path.name}' for pattern in ('*.c', '*.h', '*.inc') for path in (repo / 'csource').glob(pattern)}
        allowed |= {f'full/lib/mir/{path.name}' for pattern in ('*.c', '*.h') for path in (repo / 'lib/mir').glob(pattern)}
        allowed |= {f'full/lib/mpc.c3l/src/{path.name}' for path in (repo / 'lib/mpc.c3l/src').glob('*.c3')}
        actual_full = {name for name in all_files if name.startswith('full/')}
        assert actual_full == allowed, sorted(actual_full ^ allowed)

        include_dirs = [full / 'csource', full / 'lib/mir']
        include_pattern = re.compile(r'^\s*#\s*include\s+"([^"]+)"', re.MULTILINE)
        checked_includes = 0
        for source in list((full / 'csource').glob('*')) + list((full / 'lib/mir').glob('*')):
            if not source.is_file() or source.suffix not in {'.c', '.h', '.inc'}:
                continue
            for included in include_pattern.findall(source.read_text(errors='strict')):
                candidates = [source.parent / included] + [directory / included for directory in include_dirs]
                assert any(candidate.resolve().is_file() for candidate in candidates), (source, included)
                checked_includes += 1
        assert checked_includes > 0
        assert (full / 'lib/mir/LICENSE').read_bytes() == (repo / 'lib/mir/LICENSE').read_bytes()
        assert (full / 'lib/mpc.c3l/LICENSE.md').read_bytes() == (repo / 'lib/mpc.c3l/LICENSE.md').read_bytes()

    print(f'mode={mode} files={len(all_files)} inventory={len(inventory)} licenses={sorted(licenses)}')

print('manifest hashes, exact allowlists, declared sources, include closure, licenses, and forbidden-path checks passed')
