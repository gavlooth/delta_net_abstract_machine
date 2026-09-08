#!/usr/bin/env python3
import hashlib
import json
import os
from pathlib import Path
import subprocess
import sys
import time

if len(sys.argv) != 2:
    raise SystemExit("usage: sample.py OUTPUT_JSON")

WORKLOAD = "/tmp/mitos-cpu-cms6-drain-candidate/recursive-scale64-depth16.mitos"
TIME = "/usr/bin/time"
MODES = {"cpu1": 1, "cpu2": 2}
BINARIES = {
    "baseline": {
        "uninstrumented_cli": "/tmp/mitos-cpu-stripe0-baseline-diagnostic/output/mitos",
        "instrumented_cli": "/tmp/mitos-cpu-attribution-baseline/build/mitos",
        "uninstrumented_probe": "/tmp/mitos-cpu-stripe0-baseline-diagnostic/output/probe",
        "instrumented_probe": "/tmp/mitos-cpu-attribution-baseline/build/probe",
        "calibration": "/tmp/mitos-cpu-attribution-baseline/build/calibration",
    },
    "candidate": {
        "uninstrumented_cli": "/tmp/mitos-cpu-stripe0-candidate-diagnostic/output/mitos",
        "instrumented_cli": "/tmp/mitos-cpu-attribution-candidate/build/mitos",
        "uninstrumented_probe": "/tmp/mitos-cpu-stripe0-candidate-diagnostic/output/probe",
        "instrumented_probe": "/tmp/mitos-cpu-attribution-candidate/build/probe",
        "calibration": "/tmp/mitos-cpu-attribution-candidate/build/calibration",
    },
}


def run_timed(binary, args):
    timing_path = Path("/tmp/mitos-cpu-attribution-gnu-time.txt")
    if timing_path.exists():
        timing_path.unlink()
    command = [
        TIME,
        "-f",
        "elapsed_s=%e user_s=%U sys_s=%S maxrss_kb=%M",
        "-o",
        str(timing_path),
        binary,
        *args,
    ]
    started = time.perf_counter_ns()
    completed = subprocess.run(command, capture_output=True, text=True, timeout=120)
    wall_ns = time.perf_counter_ns() - started
    return {
        "argv": command,
        "returncode": completed.returncode,
        "wall_ns": wall_ns,
        "gnu_time": timing_path.read_text().strip() if timing_path.exists() else "",
        "stdout": completed.stdout,
        "stderr": completed.stderr,
    }


def run_probe(binary, mode):
    command = [binary, WORKLOAD, mode]
    started = time.perf_counter_ns()
    completed = subprocess.run(command, capture_output=True, text=True, timeout=120)
    wall_ns = time.perf_counter_ns() - started
    return {
        "argv": command,
        "returncode": completed.returncode,
        "wall_ns": wall_ns,
        "stdout": completed.stdout,
        "stderr": completed.stderr,
    }


def checked(record):
    if record["returncode"] != 0:
        raise RuntimeError(record)


raw = {
    "metadata": {
        "workload": WORKLOAD,
        "workload_sha256": hashlib.sha256(Path(WORKLOAD).read_bytes()).hexdigest(),
        "rounds": 3,
        "warmups_per_route": 1,
        "affinity": sorted(os.sched_getaffinity(0)),
        "loadavg_before": Path("/proc/loadavg").read_text().strip(),
        "note": "Observer-effect controls only; not a new scaling sample.",
    },
    "warmups": [],
    "cli": [],
    "probe": [],
    "calibration": [],
}

for implementation in ["baseline", "candidate"]:
    for mode in ["cpu1", "cpu2"]:
        for variant in ["uninstrumented", "instrumented"]:
            cli = run_timed(
                BINARIES[implementation][variant + "_cli"],
                ["run", WORKLOAD, "--threads", str(MODES[mode])],
            )
            checked(cli)
            cli.update({"implementation": implementation, "mode": mode, "variant": variant, "surface": "actual_cli"})
            raw["warmups"].append(cli)
            probe = run_probe(BINARIES[implementation][variant + "_probe"], mode)
            checked(probe)
            probe.update({"implementation": implementation, "mode": mode, "variant": variant, "surface": "supplemental_probe"})
            raw["warmups"].append(probe)

for round_index in range(3):
    mode_order = ["cpu1", "cpu2"] if round_index % 2 == 0 else ["cpu2", "cpu1"]
    variant_order = ["uninstrumented", "instrumented"] if round_index % 2 == 0 else ["instrumented", "uninstrumented"]
    for implementation in ["baseline", "candidate"]:
        for mode in mode_order:
            for variant in variant_order:
                record = run_timed(
                    BINARIES[implementation][variant + "_cli"],
                    ["run", WORKLOAD, "--threads", str(MODES[mode])],
                )
                checked(record)
                record.update({"round": round_index + 1, "implementation": implementation, "mode": mode, "variant": variant, "surface": "actual_cli"})
                raw["cli"].append(record)
    for implementation in ["baseline", "candidate"]:
        for mode in mode_order:
            for variant in reversed(variant_order):
                record = run_probe(BINARIES[implementation][variant + "_probe"], mode)
                checked(record)
                record.update({"round": round_index + 1, "implementation": implementation, "mode": mode, "variant": variant, "surface": "supplemental_probe"})
                raw["probe"].append(record)

for implementation in ["baseline", "candidate"]:
    for sample in range(7):
        record = run_timed(BINARIES[implementation]["calibration"], [])
        checked(record)
        record.update({"implementation": implementation, "sample": sample + 1})
        raw["calibration"].append(record)

raw["metadata"]["loadavg_after"] = Path("/proc/loadavg").read_text().strip()
Path(sys.argv[1]).write_text(json.dumps(raw, indent=2) + "\n")
print(f"saved {len(raw['cli'])} CLI, {len(raw['probe'])} probe, {len(raw['calibration'])} calibration records")
