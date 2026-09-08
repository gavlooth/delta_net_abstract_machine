# GP-A preservation matrix (baseline evidence, 2026-09-08)

Scope: GP-A01..06 EVIDENCE DELIVERABLES ONLY. Read-only collection; no builds, tests,
benchmarks, source/roadmap/SESSION_REPORT edits. Runtime edits + exclusive build/test/profile
lease held by gp-runtime-implementation. Source-only evidence is explicitly NOT runtime proof.

| item | file | coverage | missing / not runtime proof |
|---|---|---|---|
| GP-A01 baseline pin | GP-A01-baseline-pin.md | 19 source + 4 contract + 3 test + 17 example hashes; binary hashes + mtimes; cross-checks vs cms5/cms7 pins; frozen fixture hashes; jj + toolchain text | build/mitos flag provenance UNVERIFIED (hash ≠ flag proof); sanitizer binaries unpinned; /tmp fixtures volatile; no fresh build (runtime-owner lease) |
| GP-A02 rule ownership | GP-A02-rule-ownership.md | core/canonical/practical/device rule → entrypoint + mutation/observation boundaries; device append-only vs host lifecycle distinguished | source-only; executable ownership proof is GP-B/C scope |
| GP-A03 destruction lifecycle | GP-A03-destruction-lifecycle.md | slot-state table; per-kind retire/clean/reuse owners; no-GC/explicit-erase; payload/Cell/lease cleanup | source-declared; executable proof is GP-C+ scope |
| GP-A04 semantic witnesses | GP-A04-semantic-witnesses.md | 11 selected existing witnesses with paths/hashes + expected outcomes separated from work counts | outcomes historical; current-tree rerun is runtime-owner scope |
| GP-A05 adversaries | GP-A05-adversaries.md | 11 selected existing adversaries incl. generation-reuse, claim conflict, alloc-failure, cancel, retained-native, aliasing | historical passes; current rerun is runtime-owner scope |
| GP-A06 comparators | GP-A06-workload-comparators.md | frozen CPU64×d16 (f2c830c1) + GPU 6631-step (73b01e42) + controls + hygiene rules | current-tree measurements NOT DONE (runtime-owner lease) |
| ready commands | ready-commands.md | existing focused-test/public-smoke/assurance/comparator/TSan-Memcheck commands | NOT executed here |
| rebuild reqs | rebuild-requirements.md | rebuild + re-pin + fixture-restore steps for runtime owner | — |

Invariants respected: core Delta / no-GC / StableSlotArena / explicit retirement / genreps /
non-moving pages / payload-Cell-native-lease cleanup; no new roadmap, no paper downloads,
no old-experiment reruns, no others'-evidence edits, limits declared above.

Artifacts: .agents/evidence/gp/baseline/{GP-A01-baseline-pin,GP-A02-rule-ownership,GP-A03-destruction-lifecycle,GP-A04-semantic-witnesses,GP-A05-adversaries,GP-A06-workload-comparators,ready-commands,rebuild-requirements}.md
