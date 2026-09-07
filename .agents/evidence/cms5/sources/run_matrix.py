#!/usr/bin/env python3
import pathlib
import subprocess
import sys

ROOT = pathlib.Path("/tmp/mitos-cms5")
PROBE = ROOT / "output/cms5-resource-probe"
SHADER = ROOT / "delta_net.spv"
EVIDENCE = pathlib.Path("/home/heefoo/Documents/code/c3-experiments/mito/.agents/evidence/cms5")

CELL_CASES = [
    ("cell-inline.mitos", "42"),
    ("cell-tail-008.mitos", "42"),
    ("cell-tail-032.mitos", "42"),
    ("cell-tail-128.mitos", "42"),
    ("cell-nontail-008.mitos", "50"),
    ("cell-nontail-032.mitos", "74"),
    ("cell-nontail-128.mitos", "170"),
]
FOREIGN_CASES = ["foreign-tail-008.mitos", "foreign-tail-032.mitos", "foreign-tail-128.mitos"]


def cell_commands(mode, backends):
    for source, expected in CELL_CASES:
        for backend in backends:
            command = [str(PROBE), mode, str(ROOT / source), backend, expected]
            if backend == "vulkan":
                command.append(str(SHADER))
            yield f"{mode} {source} {backend}", command


def foreign_commands(mode, backends):
    for source in FOREIGN_CASES:
        for backend in backends:
            command = [str(PROBE), mode, str(ROOT / source), backend]
            if backend == "vulkan":
                command.append(str(SHADER))
            yield f"{mode} {source} {backend}", command


def commands(category):
    if category == "cell-normal":
        return cell_commands("cell-normal", ["serial", "cpu4", "jit", "vulkan"])
    if category == "cell-trace-host":
        return cell_commands("cell-trace", ["serial", "cpu4", "jit"])
    if category == "cell-trace-vulkan":
        return cell_commands("cell-trace", ["vulkan"])
    if category == "foreign-normal":
        return foreign_commands("foreign-normal", ["serial", "cpu4", "jit", "vulkan"])
    if category == "foreign-trace-host":
        return foreign_commands("foreign-trace", ["serial", "cpu4", "jit"])
    if category == "foreign-trace-vulkan":
        return foreign_commands("foreign-trace", ["vulkan"])
    if category == "foreign-direct-vulkan":
        return iter([("foreign-normal foreign-direct.mitos vulkan", [str(PROBE), "foreign-normal", str(ROOT / "foreign-direct.mitos"), "vulkan", str(SHADER)])])
    if category == "affine-duplicate":
        source = str(ROOT / "cell-parallel-duplicate.mitos")
        return iter([
            ("duplicate authority serial", [str(PROBE), "cell-normal", source, "serial", "42"]),
            ("duplicate authority vulkan", [str(PROBE), "cell-normal", source, "vulkan", "42", str(SHADER)]),
        ])
    raise SystemExit(f"unknown category: {category}")


def main():
    if len(sys.argv) != 2:
        raise SystemExit("usage: run_matrix.py CATEGORY")
    category = sys.argv[1]
    records = []
    failures = 0
    for label, command in commands(category):
        completed = subprocess.run(command, text=True, capture_output=True)
        records.append(
            f"=== {label} ===\n"
            f"$ {' '.join(command)}\n"
            f"exit={completed.returncode}\n"
            f"--- stdout ---\n{completed.stdout}"
            f"--- stderr ---\n{completed.stderr}\n"
        )
        print(f"{label}: exit={completed.returncode}", flush=True)
        expected = 18 if category == "affine-duplicate" else 0
        if completed.returncode != expected:
            failures += 1
    output = EVIDENCE / f"{category}.txt"
    output.write_text("\n".join(records))
    print(f"wrote={output} cases={len(records)} failures={failures}")
    return 1 if failures else 0


if __name__ == "__main__":
    raise SystemExit(main())
