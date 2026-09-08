# GP-A05 — Memory and schedule adversaries (selected existing; each capable of failing a later ownership transition)

Plan ref: GP-A05. Test/function sources; expected outcomes from existing evidence, NOT rerun.

| adversary | location | what it can fail | expected outcome (prior) |
|---|---|---|---|
| retired_slots_become_reusable_only_after_erase | test/node_interaction_test.c3 | RETIRED→FREE without erase; generation-slot reuse | passes in 171-test suite (cms5 final-assurance.txt) |
| stale refs / generation mismatch | node_interaction validators; interact retired-generation guard (reductions.c3:873) | use-after-retire dereference | rejected before dereference |
| claim conflicts | delta_cpu.c3:224-241 admission; coordinator quiescence | overlapping worker footprints | failed claim leaves wave uncommitted; prefix released |
| allocation failure | try_reserve gates (delta_serial.c3:228; delta_vulkan.c3:557; replicator footprint fns) | unbounded growth | ATOMIC reject; 28 injected alloc failures under Memcheck pass (plan §172-174); oversized cartesian rejects atomically |
| cancellation | mitos_net_host.c3 cancel paths; adverse lifecycle (foreign-direct.mitos) | lost cancel / double release | completion-then-cancel + cancel-before-completion pass; exactly one final release; duplicate rejected |
| retained-native | foreign-normal 12/12; resource-capacity 256/257; forged/duplicate release rejection (cms5) | lease leak / forged release | accepted256/rejected257, retains256/releases256 |
| storage aliasing | runtime_contract_test: storage_views_freeze…, storage_quota…, identical_live_storage_owner_alias_pair rejected | dual ownership / quota escape | fail-closed per test names |
| affine duplicate (Cell ownership, NOT correlation) | test/runtime_contract_test.c3 `affine_cells_freeze_and_reject_implicit_replication` (L4924); /tmp/mitos-cms5/cell-parallel-duplicate.mitos | same authority via distinct root ordinals | status 7 serial + Vulkan (cms5 manifest) |
| Cell identity pre-fix | cms5 pre-fix-cell-identity.txt | canonical signature bypass | rejected pre-fix (documents the hole that was closed) |
| device malformed/saturation/epoch-wrap | plan §§200-208 boundary checks | corrupt import / wrap aliasing | pass per plan; no predecessor fallback on control |
| 171-test suite + TSan subset | scripts/run-assurance.sh; 56 focused tests under TSan | regressions | pass per cms5 final-assurance.txt (historical, not current proof) |

Coverage claim limited: these witnesses exist and previously passed; current-tree rerun is the
runtime owner's lease (see ready-commands.md). Source-only listing is not runtime proof.
