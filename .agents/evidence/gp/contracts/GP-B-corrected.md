# GP-B — Corrected ownership, readiness and observation protocols

Owner: gp-runtime-implementation. Status: CONTRACT FOR MAIN ACCEPTANCE — no
behavior implementation in production until GP-A/B accepted.
Grounding: `src/stable_slot_arena.c3` @ pin `aabd2435` (446 lines, restored and
verified: `sha256sum` matches
`.agents/evidence/gp/baseline/SHA256SUMS-machine.txt`; `c3c --safe=yes
--single-module=yes -O2` links `build/mitos`; `native_math.mitos` returns 42
serial and `--threads 4`).
GP-C draft is isolated at `/tmp/gp-candidate/` (NOT in production, NOT
claimed passing).
Corrections applied from Main review + gp-baseline-evidence corrections
(lifecycle direction, witness mapping, K1/K8 end-to-end scope, canonicalization
vs validator, machine manifests).

## B01 — Execution-local work descriptors (CORRECTED)

Prior error: `(id, generation)` can collide across fresh arenas, and the
arena/root/image/config tuple can repeat across runs. Every descriptor carries
an authority-issued execution token checked before any arena access.

- `exec_token`: an execution epoch issued by a dedicated execution-authority
  ledger for every new run, even when the same arena set, root, image, and
  configuration are reused. The authority ledger records active/revoked
  tokens, refuses epoch overflow, and validates the token before touching an
  arena. A revoked, unknown, or wrong-run token is discarded without arena
  access. Arena lifetime identity is separately renewed when an arena is
  reinitialized.
- `target`/`deps`: generation-bearing `SlotRef`/`NetRef`. A bare `SlotId` is
  never a descriptor identity (`get_ref_id` remains coordinator-only cleanup).
- Phase fields are separate: `sched_phase` is blocked/ready → prepared →
  reserved → claimed → executing → published → retiring/disposed; `delta_phase`
  is the Delta evaluation/canonicalization phase (interaction,
  canonicalization, practical, erasure). Scheduler lifecycle and calculus
  phase never share one enum.
- Ordering under stealing uses a stable semantic order certificate, never wave
  discovery order: `occurrence_order`/`source_order` from the executable image
  where provided, otherwise the serial-oracle demand-order certificate, plus
  the dependency version vector. First-error precedence is decided by
  certificate comparison at publication.

Queued work holds no arena lease and never keeps a dead net alive. Authority
validation and arena generation validation are independent gates: a matching
`(id,generation)` in two fresh arenas is insufficient.
## B02 — Admissibility without changing evaluation (unchanged, restated)

Needed work (serial-oracle demand order, oracle itself unchanged and never
adapted to the scheduler); safe pure speculation (core annihilation/identity
pairs with complete admitted footprints, no practical/error/effect boundary
crossed); canonicalization priority (`delta_serial_merge`/`pair` incl.
merge/decay/eraser enablement before local readiness); ordered observations
(explicit classifier-gated practical callbacks at coordinator-known boundaries
with checkpoint when untrusted). Mitos eager spread/error semantics stand; no
HVM eagerness or lambda weak-normalization.

## B03 — Complete footprints (CORRECTED)

Prior error: "boundary port generations detect rewiring" is FALSE — an
in-place port mutation preserves (id, generation) while changing connectivity.
Correction: footprints carry connectivity/mutation-version stamps plus fresh
complete claim revalidation.

- Read set: rewritten agent records, incident wire records, both wire
  endpoints, every observed value compared at admission (node type,
  principal/aux identities, port node/wire/slot/polarity, wire endpoints).
- Write set: splice mutations, dead-wire marks, post-join erasures.
- Stamps: footprints record per-record/per-port connectivity and mutation
  stamps (including the observed `wire_id`) plus a coordinator-captured
  arena mutation version as a conservative quick check. The arena version is
  NOT a permanent global invalidation: only readiness-changing mutations
  increment it, emit exact changed refs, and update the touched record/port
  stamps. A version mismatch triggers exact dependency/footprint comparison;
  unaffected preparations whose complete stamps and dependency versions still
  match may remain valid. Admission then freshly claims every footprint slot
  and compares all stamped values; the executing wave holds claims through
  commit. A boundary rewiring that preserves generations still changes its
  connectivity stamp and exact notification, so reuse fails or is explicitly
  rebased — without invalidating the whole frontier forever.
- Mutation coverage is exhaustive and release-blocking: wiring, node kind/value
  changes, templates, sharing, erasure, handlers, suspension, native
  completion, and indexed import all publish exact notifications after
  validated rewrite publication. Any raw readiness-changing write without a
  notification is a correctness failure, not a cache exception.
- Conflict rule: shared wire ref ⇒ conflict. Shared boundary owner via
  distinct ports ⇒ compatible ONLY while the owner record is untouched; any
  footprint mutating the owner declares it a write and conflicts.

## B04 — Preparation ownership transitions (unchanged semantics, restated)

One preparer per occurrence; invalidate by disposal or re-observation (never
in-place patch); reserve→claim→execute→publish→retire with failed claims
disposing without mutation; pure probes issue no host request; commit of one
admitted occurrence precedes any further probe until GP-E02 replaces the
borrowed slot for the admitted family.

## B05 — Shared resource credits (CORRECTED)

Prior gap: current `delta_serial_reserve` checks budgets/capacity only — there
is no concurrently-exclusive global credit pool, and `try_reserve` is
explicitly capacity-only. Define the actual ledger before enabling concurrent
reservation.

- Ledger: execution-owned, bounded, opt-in reservation service. “Zero overhead
  when unused” means an unbound arena retains the baseline `StableSlotArena`
  layout and StorageState aggregate; no service binding, entry array, or ledger
  allocation is charged to it. The service sidecar is owned outside Net and
  StorageState, has an explicit binding capacity and byte budget, and charges
  its table/entry metadata exactly once when allocated. Generational binding
  records are reused and stale handles fail before arena access. The ledger
  has active/revoked entries, service-issued tokens, overflow-fail-closed
  behavior, and explicit allocator/accounting ownership.
- Conservation: credits are created only by reserve and backed one-for-one by
  detached FREE backing slots removed from the ordinary free list. `reserved`
  means the count of reserved FREE detached slots, not an additional count of
  abstract credits or capacity. Spend changes one detached FREE slot to LIVE;
  release returns only the remaining detached FREE slots to the ordinary free
  list and revokes the entry. Every ledger mutation (create/spend/release) is
  atomic under the arena mutex or coordinator lease; the invariant
  `reserved == detached_reserved_free_slots` is checked at every transition.
- `try_reserve` remains capacity-only and grants no exclusivity. Ordinary
  `push` cannot consume detached reserved slots because they are structurally
  absent from the ordinary free list. Worker count never multiplies a global
  allowance (existing `max_metadata_bytes` subtraction retained).
- Rollback returns unpublished detached FREE slots only; published generations
  are never undone. No concurrent reservation path is enabled until this
  ledger has executable proof.

## B06/B07/B08 — (unchanged, restated briefly)

Earlier effects/errors dominate speculative work; uncommitted plans release
ownership on cancel/fail; native effects never speculative/repeated/undone;
unknown contracts conservative. DONE = running + notifications +
reservations + retirements + native/device all drained (empty queues
insufficient); allocation service refills through arena authority before
mutation claims. Quantum = steps + bounded admin work/bytes with wave-join /
quiescent-callback / checkpoint yield points; oldest ordered work, cancel,
and allocator service cannot starve.

## Explicitly NOT accepted

GP-A (pending fast-worker corrections), GP-B (this document — needs Main
acceptance), any GP-C behavior (draft isolated in /tmp, production clean).
No worker routing changes. No performance claims.

## Subsequent acceptance record — 2026-09-09

The preceding pending-status paragraph is the historical state when this
corrected specification was handed off. Main subsequently accepted the corrected
GP-A inventory and GP-B specification gate before admitting the bounded C01
implementation. That acceptance is specification acceptance, not evidence that
all described scheduling, global credit, or fairness mechanisms are implemented.

The current canonical package status is recorded in `docs/DELTA_RUNTIME_PLAN.md`.
C01 through C08 now have separate implementation checkpoints and executable
host-arena proofs under `.agents/evidence/gp/`. The earlier recovery checkpoint
`fb87f3a1` restored accidental semantic omissions and passed 189-test assurance;
the host-exit checkpoint `6f6f1d3e` passed 229-test assurance plus the producer,
identity and lifecycle witnesses in `main-dispatch-exit-proof.txt`. Persistent
type-registry and indexed backend ownership remain the explicit D/H obligations.
Neither specification nor host-arena acceptance proves CPU scaling, Vulkan
performance or a change in user scope.
