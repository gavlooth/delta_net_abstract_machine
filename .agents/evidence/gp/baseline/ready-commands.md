# Ready-to-run existing focused-test / public-smoke commands (for runtime owner; NOT executed here)

Ownership: gp-runtime-implementation holds the exclusive build/test lease. These are existing
commands collected from evidence + repo; no new harnesses invented.

## Focused C3 tests (existing names)
c3c test --test-filter affine_cells_freeze_and_reject_implicit_replication -O2 --safe=yes --single-module=yes
c3c test --test-filter ready_string_and_type_results_validate_the_full_host_shape -O2 --safe=yes --single-module=yes
c3c test  # full 171-test suite (proves nothing by itself; run via assurance below)
# Arena/adversary subset (names from test/node_interaction_test.c3; verify with --list-tests first):
c3c test --test-filter retired_slots_become_reusable_only_after_erase -O2 --safe=yes --single-module=yes
c3c test --test-filter destroy_node_removes_owned_ports_and_incident_wires -O2 --safe=yes --single-module=yes
c3c test --test-filter cartesian_reductions_preserve_reuse_and_payload_accounting -O2 --safe=yes --single-module=yes

## Full assurance (existing entrypoint)
scripts/run-assurance.sh
# Env overrides: MITOS_C3C, MITOS_PYTHON, MITOS_BIN (default build/mitos),
# MITOS_FUZZ_MAX_EXAMPLES=10 MITOS_FUZZ_STEPS=12 MITOS_FUZZ_TIMEOUT=20 MITOS_FUZZ_WORKERS=1,2

## Public-route smoke (patterns from cms5 manifest; exact current CLI flags to confirm from --help)
# Serial / CPU4 / JIT / Vulkan / source-free AOT over:
#   examples/symbolic/main.mitos, examples/cells.mitos, examples/state.mitos,
#   examples/typed_dispatch.mitos, examples/spread.mitos, examples/effects.mitos
# build/mitos <route> <file> ...  (do not invent flags; confirm against CLI help)
# AOT: compile to .aot, delete copied module sources, execute source-free (per plan §66-74).

## Frozen comparator runs (runtime owner only; record binary+shader+flags+raw output)
/tmp/mitos-cms5/ fixtures are TEMP PATHS (may not survive reboot) — see rebuild-requirements.md.
# CPU: .agents/evidence/cms6/sources/recursive-scale64-depth16.mitos — serial, 1-worker, CPU2/4/8
# GPU: .agents/evidence/cms7/recursive_nat_closure.mitos — serial, low-width CPU, Vulkan K1/K8
# Record: steps/parallel/peak/submits + wall time + binary & shader hashes per run.

## TSan / Memcheck subsets (historical precedent, not current proof)
# 56 focused graph/native/classifier tests under TSan; 8 serial/CPU4 Memcheck workload runs;
# 6-mode dispatch regression; 12 allocation/erasure + 28 injected-failure cases (plan §§101-174).
