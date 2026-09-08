# GP-B — Ownership, readiness and observation protocols (executable contracts)

Owner: gp-runtime-implementation. Status: specified; implementation follows in GP-C/D/E.
Grounding: `src/stable_slot_arena.c3` (446 lines), `src/net_model.c3`,
`src/net_operations.c3` (`destroy_node_record`, `destroy_node`, `practical_agent_drop`),
`src/delta_serial.c3` (`delta_serial_reserve`, coordinator begin/end),
`src/delta_cpu.c3` (coordinator claim wave, generation revalidation).
Baseline: `.agents/evidence/gp/baseline/GP-A-matrix.md` + GP-A01..06.

## B01 — Execution-local work descriptors (DECIDED)

A work descriptor is an execution-local value, never a stored graph pointer:

- `run_id`: (net identity, root interface ref incl. generation, config hash identity
  for trusted/practical entrypoints). Stale check: `net.interfaces.contains_ref(root)`
  plus `net.nodes/ports/wires.contains_ref` on every dependency ref at admission.
- `target`: generation-bearing `SlotRef`/`NetRef` (id + generation). A bare `SlotId`
  is never a descriptor identity (cf. `get_ref_id` is coordinator-only cleanup path).
- `deps`: generation-bearing refs + metadata versions where the producing rule
  versions them (effect epoch, occurrence order, handler scope identity). Node
  generation alone is insufficient for boundary-rewire invalidation (see B03/D).
- `phase`: one of blocked/ready → prepared → reserved → claimed → executing →
  published → retiring/disposed, matching the plan table. Scheduler-descriptor
  states are distinct from arena `FREE/LIVE/CLAIMED/RETIRED`.
- `occurrence`: `occurrence_order`/`source_order` pair where the rule carries one;
  otherwise the discovery order of the admitting wave. Used for first-error
  precedence (B06), not as a semantic root.

Rule: a descriptor from run R1 (old root, old image, old generation) presented to
run R2 is rejected at admission by `contains_ref` failing on at least one ref.
Queued work never keeps a dead net alive: descriptors hold no arena lease; only
CLAIMED slots and explicitly retained payload/resource leases pin lifetime.

## B02 — Admissibility without changing evaluation (DECIDED)

- Needed work: demanded frontier per `delta_cpu_frontier`/`delta_serial` demand
  order (serial oracle unchanged; it is not adapted to the scheduler).
- Safe pure speculation: core annihilation/identity pairs whose complete footprint
  (B03) is admitted and generation-validated, with no practical/error/effect
  boundary crossed. `speculative` flag on `DeltaCpuJob` already marks off-order
  admission; single-`speculative`-only waves stay coordinator-serialized today.
- Canonicalization priority: `delta_serial_merge`/`delta_serial_pair` (merge, decay,
  eraser enablement) has precedence over local readiness; eager argument
  dependencies and occurrence order gate practical commits.
- Ordered observations: practical callbacks off the serial path require an explicit
  non-erroring classifier; `prepare_leaf`/`leaf` run only at coordinator-known
  boundaries with `delta_serial_checkpoint` when untrusted. No HVM eagerness or
  lambda weak-normalization replaces Mitos eager spread/error semantics.

## B03 — Complete read and write footprints (DECIDED)

For a core interaction occurrence the footprint is:

- read: every rewritten agent node record, every incident wire record, both wire
  endpoints (ports), every observed value compared at admission (node type,
  principal/aux identities, port node/wire/slot/polarity, wire endpoints).
  This is exactly what `delta_cpu_claim` revalidates after claiming.
- write: the splice mutations (`delta_cpu_splice`/`delta_cpu_commit`), dead-wire
  marks, and the post-join erasures (`wires.erase`, `ports.erase`,
  `destroy_node_record`). Boundary owner node records are neither read nor
  written during commit; distinct boundary ports alone are not a conflict
  (`delta_cpu_conflict` compares wire sets only).
- conflict rule: two occurrences sharing any wire ref conflict. Two occurrences
  sharing only a boundary owner node via distinct ports are compatible. Consuming
  that owner node claims all its ports and therefore conflicts with any
  occurrence touching it. Any future footprint that mutates a boundary owner
  record must declare it a write and conflict accordingly — no silent widening.

Open proof obligation (GP-D07): boundary-port rewiring without node replacement
invalidates cached admissibility even when node generations survive; hence dep
versions must include boundary port generations, not just node generations.

## B04 — Preparation ownership transitions (DECIDED)

One occurrence's preparation (immutable observations, footprint, required
slots/bytes, result/error contract, retained leases) is owned by exactly one
preparer at a time:

- `prepared` → `reserved` acquires arena-owned credits (GP-C02) under the arena
  authority; capacity reservation alone grants no mutation rights.
- `reserved` → `claimed` claims generation-bearing slots; failed claim disposes
  the preparation without mutation (current `delta_cpu_claim` + release path).
- `claimed` → `executing` publishes stable pointers to the executing wave only.
- `executing` → `published` joins all observers before any erasure/reuse.
- Invalidation (mutation of any dep version): `prepared`/`reserved` preparations
  are disposed (credits returned per B05/C04) or rebased by re-observation; never
  patched in place. Two preparations coexist in disjoint owned scratch; the
  shared borrowed prepare slot (`leaf(false)` probe vs `leaf(true)` commit) is
  the thing GP-E02 replaces for the admitted family — until then, commit of one
  admitted occurrence precedes any further probe (current `delta_cpu_frontier`
  already serializes this).
- A pure probe (`prepare_leaf` false path) issues no host request and mutates no
  graph; unknown/replaced callbacks run unlocked and are never treated as owned.

## B05 — Shared resource credits (DECIDED)

Credits are arena-owned, bounded, and conserved across success and every failure:

- `delta_serial_reserve` is the current credit gate: step budget, peak node
  budget, graph+metadata byte budget (owned bytes + scratch + payload + arena
  growth for nodes/ports/wires), then `try_reserve` capacity on all three arenas.
  Zero budgets are literal zero.
- Worker count never multiplies a global allowance: `delta_reduce_net_cpu`
  subtracts worker stacks + job records from `max_metadata_bytes` once, and
  every reserve (serial/practical/wave) charges against the reduced budget.
- GP-C02 adds explicit per-plan exclusive slot credits on top: after `try_reserve`
  provides capacity, a plan acquires enumerated free-slot/byte credits under the
  existing arena authority; unspent credits return on abort (GP-C04). Rollback
  concerns unpublished work and ownership return, never undoing published
  generations.

## B06 — Cancellation and ordered failure publication (DECIDED)

- Earlier effects/errors dominate later speculative work: `off_order` siblings
  behind a pending host request or error boundary stay speculative; the oldest
  coordinator-only rule and its positioned error cannot be postponed by later
  preparations or alternating waves (current frontier fairness comments).
- Uncommitted plans release ownership on cancel/fail: claimed slots released,
  staged values destroyed via `destroy_node`-ordered disposal, external leases
  intact, no partial publication. `delta_serial_checkpoint` + error paths already
  enforce atomic reject (e.g. oversized Cartesian expansion rejects atomically).
- Never issued speculatively, repeated, or undone: native effects. Result
  buffering does not restore ordering; unknown contracts take the conservative
  ordered path (INV-FFI). Graph erasure is not native cancellation; retained
  buffers/callbacks/libraries live until acknowledged retirement.

## B07 — Quiescence and servicing progress (DECIDED)

DONE requires all of: no running work, no unserviced producers/notifications,
no outstanding reservations, no pending retirements, no unacknowledged native
requests/device submissions. Empty queues alone never mean DONE. Allocation
service requests are refilled through the arena authority before mutation claims;
a worker never waits for a service that needs its held claims (GP-F05 designs
the worker-local path; current coordinator path already orders reserve → claim).

## B08 — Bounded local progress and fairness (DECIDED)

Quantum: semantic steps (`max_steps`) + bounded administrative work/bytes
(`max_metadata_bytes`, `DELTA_CPU_FRONTIER_INTERVAL` fairness interval today).
Yield points: wave join barrier, `delta_cpu_prepared` quiescent callback
boundary, checkpoint/cancel polls. Cancellation, the oldest ordered operation,
and allocator-service requests cannot be starved by a long local reduction
stream — the frontier interval forces a fairness turn, and waves cap at batch
size. GP-F03 will put worker-local draining inside the same quantum, not outside.
