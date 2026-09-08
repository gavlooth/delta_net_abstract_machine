#!/usr/bin/env python3
import json
from pathlib import Path
import re
import statistics
import sys

if len(sys.argv) != 3:
    raise SystemExit("usage: analyze.py RAW_JSON SUMMARY_JSON")

raw = json.loads(Path(sys.argv[1]).read_text())


def integers(text):
    return {key: int(value) for key, value in re.findall(r"([a-zA-Z0-9_]+)=(-?[0-9]+)", text)}


def median(values):
    return statistics.median(values)

def probe_semantic(text):
    lines = text.splitlines()
    return "\n".join(lines[1:2] + lines[3:])


def semantic_output(text, surface):
    return probe_semantic(text) if surface == "supplemental_probe" else text


def paired(records, implementation, mode, surface):
    selected = [row for row in records if row["implementation"] == implementation and row["mode"] == mode and row["surface"] == surface]
    result = {}
    for row in selected:
        result.setdefault(row["round"], {})[row["variant"]] = row
    if set(result) != {1, 2, 3} or any(set(pair) != {"instrumented", "uninstrumented"} for pair in result.values()):
        raise RuntimeError((implementation, mode, surface, result))
    return result


summary = {
    "status": "observer-effect attribution diagnostic; not a scaling gate",
    "semantic_mismatches": [],
    "observer_effect": {},
    "attribution": {},
    "calibration": {},
}

for surface, records in [("actual_cli", raw["cli"]), ("supplemental_probe", raw["probe"])]:
    for implementation in ["baseline", "candidate"]:
        for mode in ["cpu1", "cpu2"]:
            pairs = paired(records, implementation, mode, surface)
            wall_ratios = []
            for round_index, pair in sorted(pairs.items()):
                if semantic_output(pair["instrumented"]["stdout"], surface) != semantic_output(pair["uninstrumented"]["stdout"], surface):
                    summary["semantic_mismatches"].append([surface, implementation, mode, round_index, "stdout"])
                wall_ratios.append(pair["instrumented"]["wall_ns"] / pair["uninstrumented"]["wall_ns"])
            summary["observer_effect"][f"{surface}:{implementation}:{mode}"] = {
                "instrumented_over_uninstrumented_wall_ratios": wall_ratios,
                "median_ratio": median(wall_ratios),
                "min_ratio": min(wall_ratios),
                "max_ratio": max(wall_ratios),
            }

for implementation in ["baseline", "candidate"]:
    calibration = [integers(row["stdout"]) for row in raw["calibration"] if row["implementation"] == implementation]
    summary["calibration"][implementation] = {
        "samples": len(calibration),
        "median_switch_mean_ns": median([row["switch_mean_ns"] for row in calibration]),
        "min_switch_mean_ns": min(row["switch_mean_ns"] for row in calibration),
        "max_switch_mean_ns": max(row["switch_mean_ns"] for row in calibration),
        "median_lane_mean_ns": median([row["lane_mean_ns"] for row in calibration]),
        "min_lane_mean_ns": min(row["lane_mean_ns"] for row in calibration),
        "max_lane_mean_ns": max(row["lane_mean_ns"] for row in calibration),
        "raw": calibration,
    }
    for mode in ["cpu1", "cpu2"]:
        rows = [row for row in raw["probe"] if row["implementation"] == implementation and row["mode"] == mode and row["variant"] == "instrumented"]
        attrs = [integers(row["stderr"]) for row in rows]
        probes = [integers(row["stdout"]) for row in rows]
        categories = [
            "driver_ns", "frontier_ns", "serial_core_ns", "serial_practical_ns",
            "prepare_probe_ns", "leaf_probe_ns", "reserve_ns", "commit_ns",
            "wave_claim_ns", "wave_join_ns", "wave_reclaim_ns",
        ]
        entry = {
            "samples": len(rows),
            "median_probe_drive_ns": median([row["drive_ns"] for row in probes]),
            "median_coordinator_total_ns": median([row["coordinator_total_ns"] for row in attrs]),
            "median_closure_residual_ns": median([probe["drive_ns"] - attr["coordinator_total_ns"] for probe, attr in zip(probes, attrs)]),
            "closure_residual_ns_range": {
                "min": min(probe["drive_ns"] - attr["coordinator_total_ns"] for probe, attr in zip(probes, attrs)),
                "max": max(probe["drive_ns"] - attr["coordinator_total_ns"] for probe, attr in zip(probes, attrs)),
            },
            "coordinator_category_sum_residual_ns_range": {
                "min": min(attr["coordinator_total_ns"] - sum(attr[category] for category in categories) for attr in attrs),
                "max": max(attr["coordinator_total_ns"] - sum(attr[category] for category in categories) for attr in attrs),
            },
            "median_categories_ns": {category: median([row[category] for row in attrs]) for category in categories},
            "median_switches": median([row["switches"] for row in attrs]),
            "median_lane_elapsed_ns": {
                "lane0": median([row["lane0_elapsed_ns"] for row in attrs]),
                "lane1": median([row["lane1_elapsed_ns"] for row in attrs]),
            },
            "median_lane_max_stripe_ns": {
                "lane0": median([row["lane0_max_stripe_ns"] for row in attrs]),
                "lane1": median([row["lane1_max_stripe_ns"] for row in attrs]),
            },
            "median_lane_stripes": {
                "lane0": median([row["lane0_stripes"] for row in attrs]),
                "lane1": median([row["lane1_stripes"] for row in attrs]),
            },
            "median_lane_jobs": {
                "lane0": median([row["lane0_jobs"] for row in attrs]),
                "lane1": median([row["lane1_jobs"] for row in attrs]),
            },
            "median_contention": {
                "overlaps": median([row["cpu_overlaps"] for row in probes]),
                "conflicts": median([row["cpu_conflicts"] for row in probes]),
                "preparations": median([row["cpu_preparations"] for row in probes]),
            },
        }
        switch_bracket = summary["calibration"][implementation]["max_switch_mean_ns"]
        lane_bracket = summary["calibration"][implementation]["max_lane_mean_ns"]
        entry["conservative_timer_overhead_bound_ns"] = median([
            attr["switches"] * switch_bracket
            + (attr["lane0_stripes"] + attr["lane1_stripes"]) * lane_bracket
            for attr in attrs
        ])
        entry["note"] = "Lane elapsed spans overlap and include descheduling; they are not CPU busy time and are never added to coordinator wall."
        summary["attribution"][f"{implementation}:{mode}"] = entry

candidate_cpu1 = summary["attribution"]["candidate:cpu1"]
candidate_cpu2 = summary["attribution"]["candidate:cpu2"]
coordinator_delta = candidate_cpu2["median_coordinator_total_ns"] - candidate_cpu1["median_coordinator_total_ns"]
category_delta = {
    category: candidate_cpu2["median_categories_ns"][category] - candidate_cpu1["median_categories_ns"][category]
    for category in candidate_cpu1["median_categories_ns"]
}
summary["candidate_cpu2_minus_cpu1"] = {
    "median_probe_drive_delta_ns": candidate_cpu2["median_probe_drive_ns"] - candidate_cpu1["median_probe_drive_ns"],
    "median_coordinator_delta_ns": coordinator_delta,
    "category_delta_ns": category_delta,
    "category_share_of_coordinator_delta": {
        category: elapsed / coordinator_delta for category, elapsed in category_delta.items()
    },
    "join_plus_reclaim_delta_ns": category_delta["wave_join_ns"] + category_delta["wave_reclaim_ns"],
    "join_plus_reclaim_share_of_coordinator_delta": (
        category_delta["wave_join_ns"] + category_delta["wave_reclaim_ns"]
    ) / coordinator_delta,
    "note": "Three observer-effect samples only; this is measured diagnostic attribution, not an independent scaling claim.",
}

if summary["semantic_mismatches"]:
    raise RuntimeError(summary["semantic_mismatches"])
Path(sys.argv[2]).write_text(json.dumps(summary, indent=2) + "\n")
print(json.dumps(summary, indent=2))
