#!/usr/bin/env python3
import json
from pathlib import Path
import subprocess

workload = "/tmp/mitos-cpu-cms6-drain-candidate/recursive-scale64-depth16.mitos"
cases = {
    "baseline": {
        "binary": "/tmp/mitos-cpu-attribution-baseline/build/quota",
        "thresholds": {"cpu1": (1, 21_515_296), "cpu2": (2, 21_580_928)},
    },
    "candidate": {
        "binary": "/tmp/mitos-cpu-attribution-candidate/build/quota",
        "thresholds": {"cpu1": (1, 21_449_672), "cpu2": (2, 21_515_304)},
    },
}
records = []
for implementation, spec in cases.items():
    for mode, (workers, threshold) in spec["thresholds"].items():
        for boundary, quota in [("threshold_minus_one", threshold - 1), ("threshold", threshold)]:
            argv = [spec["binary"], workload, str(workers), str(quota)]
            completed = subprocess.run(argv, capture_output=True, text=True, timeout=120)
            record = {
                "implementation": implementation,
                "mode": mode,
                "boundary": boundary,
                "argv": argv,
                "returncode": completed.returncode,
                "stdout": completed.stdout,
                "stderr": completed.stderr,
            }
            records.append(record)
            if completed.returncode != 0:
                raise RuntimeError(record)
            expected = "status=DELTA_REDUCTION_METADATA_LIMIT" if boundary == "threshold_minus_one" else "status=DELTA_REDUCTION_DONE"
            if expected not in completed.stdout:
                raise RuntimeError((expected, record))
Path("/tmp/mitos-cpu-attribution/quota.json").write_text(json.dumps(records, indent=2) + "\n")
print("quota boundary checks passed: 8/8")
