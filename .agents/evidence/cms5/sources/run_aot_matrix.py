#!/usr/bin/env python3
import pathlib
import shutil
import subprocess

ROOT = pathlib.Path("/tmp/mitos-cms5")
EVIDENCE = pathlib.Path("/home/heefoo/Documents/code/c3-experiments/mito/.agents/evidence/cms5")
PROBE = ROOT / "output/cms5-resource-probe"
CASES = [
    ("cell-tail-008.mitos", "42"),
    ("cell-tail-032.mitos", "42"),
    ("cell-tail-128.mitos", "42"),
    ("cell-nontail-008.mitos", "50"),
    ("cell-nontail-032.mitos", "74"),
    ("cell-nontail-128.mitos", "170"),
]
records = []
failures = 0
for name, expected in CASES:
    source = ROOT / f"source-free-{name}"
    artifact = ROOT / f"{name}.aot"
    shutil.copyfile(EVIDENCE / "sources" / name, source)
    command = [str(PROBE), "aot-cell", str(source), str(artifact), expected]
    completed = subprocess.run(command, text=True, capture_output=True)
    records.append(
        f"=== {name} ===\n$ {' '.join(command)}\nexit={completed.returncode}\n"
        f"source_exists_after_load={source.exists()}\n--- stdout ---\n{completed.stdout}"
        f"--- stderr ---\n{completed.stderr}\n"
    )
    print(f"{name}: exit={completed.returncode} source_exists={source.exists()}", flush=True)
    if completed.returncode or source.exists():
        failures += 1
(EVIDENCE / "aot-cell-recursion-source-free.txt").write_text("\n".join(records))
print(f"cases={len(records)} failures={failures}")
raise SystemExit(1 if failures else 0)
