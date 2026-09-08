# GP-A02 — Semantic rule ownership inventory (source-only; not runtime proof)

Plan ref: GP-A02. Sources inspected read-only; no behavior executed.

## Core interaction rules → reference entrypoint (src/reductions.c3)
| family | entrypoint | mutation boundary | observation boundary |
|---|---|---|---|
| eraser-eraser | erase_redex / eraser_eraser_reduction | destroy_node_record ×2 must succeed before ports/wires erased | returns void; no observation |
| fan-eraser | fan_eraser_reduction | splices branches to erasers | — |
| fan-fan | fan_fan_reduction | splices matching auxiliary wires | — |
| replicator-fan | replicator_fan_reduction | bounded footprint checks (footprint_multiply/add, arena_growth) | — |
| replicator-replicator | replicator_replicator_reduction | cartesian expansion fits check | — |
| replicator-eraser | replicator_eraser_reduction | erases each auxiliary | — |
| practical-eraser | practical_eraser_reduction | storage-aware | — |
| practical-pair | practical_pair_consume / practical_pair_reduction | payload/storage leases | — |
| dispatch | interact (reductions.c3:871) | rejects retired generations; practical requires coordinator quiescence | — |

Nothing here is classified parallel-safe: confluence of names not claimed.

## Serial canonicalization / merge-decay-ordering phases (src/delta_serial.c3) — NOT net_validation
+ net_validation.c3 is a structural VALIDATOR (accept/reject wired nets + storage-owner
  uniqueness), not a canonicalization pass. Canonicalization lives in delta_serial.c3:
- delta_serial_merge (L418): fan/merge reduction entrypoint; unpaired_merge counter.
- delta_serial_decay (L503): eraser/decay entrypoint; unpaired_decay counter.
- delta_serial_pair (L567): pair interaction incl. practical rules; practical counter.
- delta_serial_collect (L736) + delta_serial_retained (L726): reachability/erasure sweep
  with retained-root guard; reachability_erasure counter.
- delta_serial_canonical (L816): canonical-form check gate.
- delta_serial_erasers_seed (L840) + delta_serial_practical_erase (L856): eraser seeding
  and practical erasure at the root interface.
- Ordering driver: delta_serial_checkpoint (L365) → delta_serial_run (L926) →
  delta_reduce_net_internal (L1186) / delta_reduce_net (L1200); coordinator
  begin/end (L242/250), reserve (L188), trusted-leaf gate (L237).

## Practical rule families → reference entrypoints
- Demand/call/stage: delta_net_demand_rule, delta_net_call_rule, delta_net_stage_call,
  delta_net_stage_continuation, delta_net_instantiate (src/mitos_net_runtime.c3).
- Effects: delta_net_authorize (mitos_net_effects.c3:136), authority kinds
  NET_AUTH_RESUME/CELL/RESOURCE with states LIVE/USED/RELEASED.
- Host/foreign: mitos_net_host.c3 job states FREE/QUEUED/RUNNING/RETAINED/COMPLETE;
  delta_host_retire; resource lease counting (leases++ on publish).
- Storage: allocate_bytes / allocate_shared_bytes / allocate_affine_bytes / publish_allocation /
  replicate / freeze / release (src/mitos_storage.c3).
- Iteration/calls/captures/handlers: mitos_net_iteration.c3, mitos_net_values.c3.
- Device mirror: csource/mitos_vulkan_rules.inc (append + dead-mark; NO generational reuse —
  per plan §902-906, must not be described as having host slot lifecycle).

## Executable templates
- Finite callee Fan-template instantiation via delta_net_instantiate / delta_net_stage_template
  (mitos_net_runtime.c3:385-497) — legitimate call-entry mechanism, not a per-branch whole-program copy.

## Canonical contracts
- mitos_syntax.md (c64db299…), tasks/prd-mitos-typed-delta.md (8d54319d…),
  docs/DELTA_NETS.md (f6877909…). Syntax reference records current language behavior.

Limit: source-only inventory; executable ownership proof belongs to GP-B/C + runtime owner tests.
