# GP-A01 — Pinned unchanged reference baseline (read-only, 2026-09-08)

Plan ref: docs/DELTA_RUNTIME_PLAN.md GP-A01 (lines ~959-962), preservation boundary §883-916.
Method: read-only `sha256sum`/`stat`; NO builds, tests, benchmarks. No old build hash is
presented as proof of current compiler flags — flags are recorded separately as config text.

## Source identities — authoritative machine manifest

Authoritative identities are the verbatim machine-generated file
SHA256SUMS-machine.txt (30 lines, all 64-hex validated, `sha256sum -c` clean at pin
time EXCEPT as noted below). Do NOT use any hash transcribed into this prose file;
the manifest is the reference. Files covered: 19 src + csource/mitos_mir_bridge.c +
csource/mitos_vulkan_rules.inc + shaders/delta_net.comp + project.json + mitos_syntax.md +
tasks/prd-mitos-typed-delta.md + docs/DELTA_NETS.md + docs/DELTA_RUNTIME_PLAN.md +
3 test files.

POST-PIN CHANGES (runtime owner, from ~12:58Z 2026-09-08, still editing): src/stable_slot_arena.c3
edited (GP-C01/C02 accounting + claimed/retired/reserved counters). Pin-time hash aabd2435…
(in manifest) is PRESERVED as the GP-A reference; working-tree hash changed (fcc06b84…,
then 4afda708… — still moving). See file header note; do NOT amend the manifest. All other
manifest entries still match (`sha256sum -c`: only stable_slot_arena.c3 FAILED).

Cross-check: manifest src/delta_serial.c3 101efe9… matches
.agents/evidence/cms5/current-source-hashes.sha256; delta_vulkan_effects.c3, rules .inc
and shader match too. cms6 candidate delta_serial (5579e9c0…) was an experiment, not tree.

## Artifact identities (pre-existing temp binaries; NOT rebuilt; NOT compiler-flag proof)
| artifact | sha256 | mtime/size | note |
|---|---|---|---|
| build/mitos | 4f5db7d17f551b6385b08335fda48b8b88b796c5c7b5b5250d5f19a21d03fd8c | 2026-09-08 06:01 +0300, 8016056 B | pre-existing; flag provenance NOT established by hash |
| build/delta_net.spv | 383ed2158567f028ffc2cfd12e5669998ec834eca20372955ccdad3a5b14aa15 | 2026-09-08 03:23 +0300, 588872 B | matches cms5 + cms7 final_measurements.json shader pin |
| build/mitos-address | MISSING (hash not taken) | 2026-09-06, 10408560 B | present but unpinned; runtime owner re-hashes if needed |
| build/mitos-memory | MISSING (hash not taken) | 2026-09-03, 29576648 B | ditto |
| build/mitos-thread | MISSING (hash not taken) | 2026-09-06, 12150744 B | ditto |
| build/delta_net_abstract_machine | MISSING | 2025-08-31 | stale, pre-plan; do not use as reference |

Prior pinned binaries now superseded (recorded, not valid as current reference):
cms6 baseline_public_cli d8f489ed… / candidate 2f42f606…; cms7 mitos-k1 b29b9c8b… /
mitos-k8 26160568… — all from older trees/flags, retained only in their own evidence dirs.

## Toolchain / config text (not proven by any binary hash)
- c3c 0.8.2, git 9516a396c25782cd5616572c9bc3d77e13919218, LLVM 22.1.8 (observed `c3c --version`).
- Documented optimized build flags per plan: `-O2 --safe=yes --single-module=yes` (plan lines ~124-130);
  verification that build/mitos was produced with exactly these flags is MISSING — rebuild
  requirement for runtime owner (see rebuild-requirements.md).
- jj head at pin: mmntuuow (empty, no description) over mqpqryuw "Plan granular Delta execution
  improvements…"; prior doc-only commits qqslzmrt/rtzuuyuw/muzmysrr. No runtime change in head stack.

## Frozen comparators selected (identities; rerun owned by runtime owner, NOT rerun here)
- CPU: .agents/evidence/cms6/sources/recursive-scale64-depth16.mitos
  f2c830c156c30973452a74c70d41a595fdf6585e15e2401ad5529bcb7c640cec
  (identical hash in cpu-stripe0/sources/ — same fixture).
- GPU: .agents/evidence/cms7/recursive_nat_closure.mitos
  73b01e4222703fda9b19dd90cf3f8e889824cb151f371188edffab49e3e545b1
  with 6,631 steps / 311 parallel / peak 2 per cms7 final_measurements.json + bhsa-summary.json.

## Missing / rebuild requirements (passed to runtime owner, not done here)
1. No fresh build from pinned tree under recorded flags; build/mitos provenance unverified.
2. Unpinned sanitizer/thread binaries (hashes not taken — read-only hashes permitted later).
3. No rerun of preserved experiments (per GP-A01 check: deliberately not rerun).
