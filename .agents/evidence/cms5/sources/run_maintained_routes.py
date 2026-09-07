#!/usr/bin/env python3
import pathlib
import shutil
import subprocess

REPO = pathlib.Path("/home/heefoo/Documents/code/c3-experiments/mito")
CLI = REPO / "build/mitos"
SHADER = pathlib.Path("/tmp/mitos-cms5/delta_net.spv")
EVIDENCE = REPO / ".agents/evidence/cms5/typed-dispatch-routes.txt"
FIXTURES = [REPO / "examples/typed_dispatch.mitos"]


def invoke(label, command):
    completed = subprocess.run([str(item) for item in command], text=True, capture_output=True)
    record = (
        f"=== {label} ===\n$ {' '.join(str(item) for item in command)}\n"
        f"exit={completed.returncode}\n--- stdout ---\n{completed.stdout}"
        f"--- stderr ---\n{completed.stderr}\n"
    )
    print(f"{label}: exit={completed.returncode}", flush=True)
    return completed, record


def main():
    records = []
    failures = 0
    for source in FIXTURES:
        routes = [
            ("serial", [CLI, "run", source, "--threads", "1"]),
            ("cpu4", [CLI, "run", source, "--threads", "4"]),
            ("jit", [CLI, "jit", source]),
            ("vulkan", [CLI, "vulkan", source, SHADER]),
        ]
        outputs = []
        for route, command in routes:
            completed, record = invoke(f"{source.name} {route}", command)
            records.append(record)
            outputs.append(completed.stdout)
            if completed.returncode:
                failures += 1
        disposable = pathlib.Path("/tmp/mitos-cms5") / f"source-free-{source.name}"
        artifact = pathlib.Path("/tmp/mitos-cms5") / f"{source.stem}.maintained.aot"
        shutil.copyfile(source, disposable)
        built, record = invoke(f"{source.name} aot-build", [CLI, "aot", disposable, artifact])
        records.append(record)
        if built.returncode:
            failures += 1
        else:
            disposable.unlink()
            executed, record = invoke(f"{source.name} aot-run-source-free", [CLI, "aot-run", artifact])
            records.append(record)
            outputs.append(executed.stdout)
            if executed.returncode:
                failures += 1
        if len(set(outputs)) != 1:
            failures += 1
            records.append(f"MISMATCH {source.name}: {outputs!r}\n")
    EVIDENCE.write_text("\n".join(records))
    print(f"wrote={EVIDENCE} failures={failures}")
    return 1 if failures else 0


if __name__ == "__main__":
    raise SystemExit(main())
