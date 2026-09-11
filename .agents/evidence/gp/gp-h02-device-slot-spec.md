# GP-H02 — Device slot reservation and explicit free lists (specification)

Scope: specify the device lifecycle for the indexed reference's fixed-stride record storage
(nodes, ports, wires) so that an index can be reserved, initialized, published, claimed,
retired, erased and reused without a tracing collector, without host pointers, and without
relying on any atomic width the indexed device path does not already use. Input evidence:
`gp-h01-indexed-reference-inventory.md` (commit 260f5d05), especially its §3 ranked bare-index
sites and §4 host parity summary.

Status: GP-H02 only — a specification, not an implementation. No source, test, roadmap, session
report or other evidence file is modified; no builds, no tests, no VCS. Nothing here claims
GP-H03..GP-H07 work. Read-only research plus design; every ordering claim cites `file:line`;
design judgements that are not directly readable from the sources are labelled `[INFERENCE]`.

Read this together with `docs/DELTA_RUNTIME_PLAN.md:494-500` (INV-ARENA: stable slots, explicit
reclamation, no tracing GC; "A retired slot is not reusable until all relevant readers/claims and
retained resource uses have ended and explicit cleanup has completed"), `:564-567` ("Publish
initialized allocator slots before queue exposure; forbid retained unstable pointers, ABA reuse,
and reclamation before all readers/claims end"; "Handle allocation failure without exposing
half-rewrites"), `:1086-1089` (GP-C05: "no FREE transition while readers, claims, native users or
device uses remain; reuse changes generation and rejects ABA"), and `:1390` ("indexed-reference
lifecycle parity before concurrent device allocation" — concurrency is a later milestone, not
this one).

## 0. What exists today (the starting state this spec changes)

* The device allocator is append-only with no free list of any kind. Every record comes from a
  monotonic counter: `mv_node` (`csource/mitos_vulkan_rules.inc:49-56`, `id=d[H_NODES]++`),
  `mv_port` (`:57-64`, `d[H_PORTS]++`), `mv_connect` (`:65-70`, `d[H_WIRES]++`), and link words
  from `d[H_LINKS]` (`:52-53`, `:71`). The only "reservation" is the capacity preflight
  `mv_space` (`:45-48`), called before mutation at `:112`, `:126`, `:162`,
  `csource/mitos_vulkan_practical.inc:103`, `:196`, `:448`, and
  `csource/mitos_vulkan_dispatch_rules.inc:75`.
* Three call sites advance the link counter directly, bypassing `mv_node`:
  `csource/mitos_vulkan_dispatch_rules.inc:25`, `csource/mitos_vulkan_practical.inc:201`,
  `csource/mitos_vulkan_iteration.inc:201`.
* Retirement clears liveness and never returns storage: `mv_retire_pair`
  (`csource/mitos_vulkan_rules.inc:77-80`) sets the two principal ports, the two nodes and the
  wire to `live=0` and the claim words to 0; nothing links the index anywhere reusable.
* Records already carry a 64-bit generation in words +0/+1 (`mv_u64`/`mv_set64`,
  `csource/mitos_vulkan_rules.inc:26-27`; field comment `csource/mitos_vulkan_layout.h:154-159`),
  written from the host `SlotRef` generation at export (`src/delta_vulkan_image.c3:12` nodes,
  `:38` ports, `:49` wires). Only the frontier queue compares it
  (`csource/mitos_vulkan_frontier.inc:110`, `:213-217`; `csource/mitos_vulkan_net.c:226-227`) and
  the host boundary manifest (`csource/mitos_vulkan_schedule.inc:146-150`,
  `csource/mitos_vulkan_net.c:229-242`).
* The ABI states the inverse invariant: "Slot indices never recycle within a device lease"
  (`csource/mitos_vulkan_layout.h:3-6`); the shader repeats the append-only assumption
  (`shaders/delta_net.comp:33-34`). Withdrawing that invariant is what GP-H02 specifies and what
  GP-H06 versions.
* The device index space and the host slot id space are the same space: the export writes the
  host `next_id` into the device high-water (`src/delta_vulkan.c3:344`) and writes each live host
  slot at device index = host id (`src/delta_vulkan_image.c3:5-33`), leaving host-side holes
  zeroed; the import reads device index `i` back as host slot `i`
  (`src/delta_vulkan.c3:530`, `:554`, `:556`).
* **Every device allocation in the current scheduler is already single-owner.** The parallel
  phases are allocation-free: `mv_parallel_apply` (`csource/mitos_vulkan_frontier.inc:231-263`)
  only splices and retires. The allocating rules — `mv_rewrite`
  (`csource/mitos_vulkan_rules.inc:95-187`), `mv_merge`
  (`csource/mitos_vulkan_practical.inc:187-218`), `mv_leaf`/practical rules, `mv_generic` and
  `mv_instantiate` (`csource/mitos_vulkan_dispatch_rules.inc:23-81`) — run only on lane zero, in
  the serial branch of `mv_persistent_batch` (`shaders/delta_net.comp:117-124`). The C reference
  path is single-threaded by construction (`csource/mitos_vulkan_schedule.inc:36-101`).
  This is the load-bearing fact that lets the whole contract be ordered without a lock or a
  64-bit atomic.

## 1. Ordering contract

The device keeps the host state machine (`FREE → LIVE → CLAIMED → RETIRED → FREE`) with the host
transitions (`src/stable_slot_arena.c3:45-51`) but encodes it in words the indexed ABI already
has. One record, one life; a life is identified by `(index, generation64)`. The following
obligations are ordered: each MUST hold before the next is permitted.

State encoding (device record words; `live` = +2, `claim` = +3, generation64 = +0/+1):

| Device state | `live` | `claim` | `generation` | free-link word |
|---|---|---|---|---|
| FREE-initialized (never published) | 0 | 0 | 0 | 0 |
| LIVE | 1 | 0 | ≥1 | 0 |
| CLAIMED | 1 | ≠0 | ≥1 | 0 |
| RETIRED (awaiting erase) | 0 | 0 | ≥1 | 0 |
| FREE (on the free list) | 0 | 0 | ≥1 | next index or `MV_NONE` |
| permanently unreusable (generation exhausted) | 0 | 0 | `0xffff_ffff_ffff_ffff` | 0 |

**O1 — reserve.** *Obligation:* before any record of a class is published, the allocating owner
computes the exact demand `(n_nodes, n_ports, n_wires, n_link_words)` and proves it is satisfiable
from `spare_k = CAP_k − HIGH_k` plus the class free list, with no mutation on failure. The
existing capacity half of this is `mv_space` (`csource/mitos_vulkan_rules.inc:45-48`) and it
MUST be extended to count records that will come from the free list rather than only from
`CAP_k − HIGH_k`. *Failure mode:* a rule mutates part of a rewrite, then cannot obtain a record;
the exported graph carries a live record with an uninitialized or missing neighbour
(`mv_node` currently publishes the record address before it initializes it,
`csource/mitos_vulkan_rules.inc:50-53`, so a partial rewrite is observable to the following
phase). *Grounding for the host contract:* `StableSlotArena.try_reserve`
(`src/stable_slot_arena.c3:293-299`) and its comment "Failure may retain spare capacity, but never
publishes a slot or changes a generation" (`:290-292`).

**O2 — initialize (FREE, generation 0).** *Obligation:* every index taken from spare capacity —
and every index taken from the free list — MUST be written to the FREE-initialized state before
it is published: both generation words 0, `live=0`, `claim=0`, free-link word 0, and all
class-specific fields reset (`mv_node`'s full-record zeroing loop,
`csource/mitos_vulkan_rules.inc:51`; the port/wire equivalents `:59`, `:67`). *Failure mode:* a
reused record inherits a previous life's `kind`/`principal`/aux base/count/level/origin words, and
the import validator rejects it (`csource/mitos_vulkan_net.c:136-138`) or, worse, the device
interprets it as a different kind. *Grounding:* host reservation creates fresh slots with
`.generation = 0; .state = SLOT_STATE_FREE` (`src/stable_slot_arena.c3:635-636`).

**O3 — publish / spend (generation bump, LIVE).** *Obligation:* the owner writes the complete
record, then advances the class high-water (fresh capacity only, `csource/mitos_vulkan_rules.inc:50`),
then sets the generation to `old+1` (0→1 for a never-published index), then sets `live=1`, then
publishes the references that make the index reachable (principal port backreference,
`csource/mitos_vulkan_rules.inc:54`; aux links `:71`). The order *initialize → publish* is
inverted relative to today's `d[H_NODES]++`-first sequence. *Failure mode:* a reader in the same
phase or the next phase observes an in-range record with `live=1` and zeroed `kind`/`principal`,
or a record whose generation does not match the edge that names it. *Grounding:* host `spend`
bumps generation and sets LIVE as one transition (`src/stable_slot_arena.c3:672-681`); plan
obligation "publish initialized allocator slots before queue exposure"
(`docs/DELTA_RUNTIME_PLAN.md:564`).

**O4 — claim.** *Obligation:* a record may be claimed (the existing per-phase priority word,
`mv_footprint` at `csource/mitos_vulkan_frontier.inc:184-192`, logged at `:185-189`) only while
LIVE, and while `claim≠0` the record MUST NOT be retired or erased. The claim word is *not* an
identity; it is an in-phase exclusion token. *Failure mode:* a claimed record is retired and its
index recycled while its claimant is still forming a footprint, so the claimant's later writes
land in a different life (ABA). *Grounding:* host `claim` requires `LIVE` and moves to `CLAIMED`
(`src/stable_slot_arena.c3:890-901`); host `erase` refuses `CLAIMED` (`:942-943`); the device
retirement pass clears every claim word before the next round
(`csource/mitos_vulkan_frontier.inc:266-279`).

**O5 — retire.** *Obligation:* retirement MUST clear every reference it can prove dead in the
same step and then clear liveness: `mv_retire_pair` (`csource/mitos_vulkan_rules.inc:77-80`)
already clears both principal ports, both nodes and the wire; the same obligation applies to the
other retirement paths (`mv_drop`, `csource/mitos_vulkan_practical.inc:14-24`; `mv_cell_release`,
`csource/mitos_vulkan_authority.inc:1-16`). A RETIRED record MUST NOT be reusable yet.
*Failure mode:* an index is recycled while a live rule still names it through a bare index
(`mv_n`/`mv_p`/`mv_w`/`mv_aux`/`mv_other`, `csource/mitos_vulkan_rules.inc:22-31`), which H01 §3
ranks second. *Grounding:* host `retire_claimed` requires `CLAIMED` and moves to `RETIRED`
without linking the slot (`src/stable_slot_arena.c3:916-932`).

**O6 — erase (publish to the free list).** *Obligation:* erase is performed by the single
allocating owner after the phase in which all claims were cleared, and requires
`live=0 && claim=0 && generation≠0 && free-link=0` (i.e. RETIRED and not already linked). It sets
the record's free-link word to the class free-list head and publishes the new head. *Failure
mode:* a record that is still live, still claimed, or already on the list is linked, producing a
cycle or a double-linked index that hands the same record to two lives. *Grounding:* host `erase`
refuses `FREE`/`CLAIMED`, zeroes the value, pushes the id, and increments the free count
(`src/stable_slot_arena.c3:934-958`); host free-list consistency invariant
`(free_head == INVALID_SLOT_ID) == (free_count == 0)` (`:750-751`, `:973-974`).

**O7 — reuse.** *Obligation:* a reusable index is taken only from the class free-list head at the
next O1/O3; reuse performs the O2 reset, then O3's generation bump. The new life MUST be
distinguishable from the old one by every retained structure that can hold the index: the
frontier queue carries the generation copy (`csource/mitos_vulkan_frontier.inc:110`, compared at
`:213-217`), the host boundary manifest carries it (`csource/mitos_vulkan_schedule.inc:146-150`),
and the remaining retained sites MUST be closed by the rules in §4. *Failure mode:* a stale copy
of `(index, generation)` is accepted as the new life — silently, with no diagnostic, exactly as
H01's R2 warning describes for a queue row whose wire generation was not bumped. *Grounding:*
host `push` bumps the generation on every free-list reuse and starts fresh ids at 1
(`src/stable_slot_arena.c3:752-764`, `:784-786`).

**H2.0 — single-owner ledger.** *Obligation:* the ledger shared by O1..O7 (class high-waters,
free-list heads and counts, and any reservation state) MUST be mutated by exactly one
participant per phase — lane zero of the persistent batch in the device scheduler
(`shaders/delta_net.comp:117-124`) and the single thread in the C reference path
(`csource/mitos_vulkan_schedule.inc:36-101`); the parallel phases
(`shaders/delta_net.comp:110-116`) MUST stay allocation-free, as they are today
(`mv_parallel_apply`, `csource/mitos_vulkan_frontier.inc:231-263`). *Failure mode:* two lanes
publish the same index or one lane observes a half-published record. [INFERENCE: no existing
device rule allocates outside lane zero — this obligation is what keeps it that way and is stated
because H01 §3 ranks bare-index dereference second.]

**H2.1 — reservation is not a stash (device-appropriate simplification).** *Obligation:* because
the allocating owner executes O1 and O3 inside one uninterrupted critical section (no phase
barrier between them), the device reservation is a preflight plus a ledger mark, not a detached
stash of indices: no pools, no tokens, no separate reservation array. *Rationale:* the host needs
`StableSlotReservationService.reserve/spend/release` (`src/stable_slot_arena.c3:582-702`) because
several workers and a coordinator can interleave with a bounded commit; the device has one owner,
so the host's stash mechanism
(`append_reservation_stash_unlocked`/`return_reservation_stash_unlocked`, `:552-580`) has no
counterpart to protect. *Failure mode if this is ignored:* an unbounded or capacity-sized pool in
the private descriptor, i.e. exactly the unbounded growth this ticket forbids. [INFERENCE: if H03
finds a rule whose demand is data-dependent across a barrier, a bounded detach must be added and
sized from a constant, never from live count.]

**H2.2 — no tracing collector.** *Obligation:* reclamation is the explicit O6 publication only.
No mark/sweep, no reference counting, no reachability pass may gate reuse. *Grounding and
motivation:* `docs/DELTA_RUNTIME_PLAN.md:494-500` (INV-ARENA) and `:1086-1089` (GP-C05).

**H2.3 — no host pointers.** *Obligation:* every device reference is a `uint` index or a pair of
`uint` generation words; no address, handle, token or pointer crosses the boundary in either
direction. *Grounding:* `csource/mitos_vulkan_layout.h:2` ("no host pointers");
`csource/mitos_vulkan_layout.h:154-160` (records are indices and words); the only host-authored
device values are indices and generations (`src/delta_vulkan_image.c3:12`, `:38`, `:49`, `:66-67`).

## 2. Storage and atomic-width choices

Each choice states the assumption and how it is *queried or enforced* rather than assumed.

| # | Choice | Assumption | How it is queried / enforced | Failure mode if assumed wrongly |
|---|---|---|---|---|
| S1 | Record storage stays a single `uint32` std430 scalar array of fixed 32/16/8-word records (`csource/mitos_vulkan_layout.h:12-17`, `:154-159`) | Little-endian, 32-bit words, no padding, host-visible memory | `little_endian()` probe (`csource/mitos_vulkan_net.c:31`); ABI size check `d[H_WORDS]!=count` (`:60`); canonical-offset check (`:64-65`); capacity-arithmetic overflow checks in `layout()` (`:32-43`) | Misparsed records, silent truncation of the high generation word |
| S2 | Generation is a 64-bit value stored as two `uint32` words, bumped in the record at publish and compared as a pair (`csource/mitos_vulkan_rules.inc:26-27`; `csource/mitos_vulkan_frontier.inc:110`, `:214-216`) | Only scalar 64-bit *arithmetic* (`shaderInt64`), never 64-bit *atomics* | `shaderInt64` is required and re-checked (`csource/mitos_vulkan_dispatch.inc:153`, enabled at `:158`; probed at `csource/mitos_vulkan_bridge.c:324`); the docs state "Runtime requires Vulkan >=1.2 and shaderInt64, not any 64-bit atomics" (`csource/mitos_vulkan_bridge.h:197`) | A proposed 64-bit CAS on the generation pair, which is unavailable or needs an extension this path does not enable |
| S3 | No new atomic primitive. Free-list push/pop, generation bump and high-water advance are plain stores by the single owner (H2.0); the only atomics anywhere remain the existing 32-bit `atomicAdd`/`atomicMax`/`atomicExchange` on `uint` SSBO/shared words | 32-bit atomic RMW on the storage buffer is available (core Vulkan compute); 64-bit atomics are not required | Existing usage confines itself to `uint`: `MV_COUNT` = `atomicAdd(d[index],1u)` (`shaders/delta_net.comp:5`), claim (`csource/mitos_vulkan_frontier.inc:185`), counters (`:228`, `:256-258`); the 64-bit capability is probed and then deliberately unused (`csource/mitos_vulkan_bridge.c:303-327` fills `shader_buffer_int64_atomics`/`shader_shared_int64_atomics`; no dispatch path consumes them) | A free-list machine that needs a 64-bit CAS: unsupported on a device without `VK_KHR_shader_atomic_int64`, i.e. exactly the "unsupported atomic-width assumption" this checklist forbids |
| S4 | Free-list links are intrusive: one reserved record word per class (node +15, port +14/+15, wire +7). Storing `next_free` in the record costs no memory because the ABI already reserves those words | The reserved words carry no current meaning for any reader | Field comment `csource/mitos_vulkan_layout.h:154-159` ("rotated, reserved"; "reserved[3]"; "reserved[2]"); export writes none of them (`src/delta_vulkan_image.c3:5-33`); the validator reads none of them (`csource/mitos_vulkan_net.c:134-186` nodes, `:194-198` ports, `:199-204` wires); grep over `csource/`, `src/`, `shaders/` finds no reader of `+15u]`/`d[p+14u]`/`w+7` | The ABI's reserved words stay unvalidated, so a corrupt link word could only be caught by a new rule (GP-H06), not today |
| S5 | Free-list heads and free counts live in the **private scheduler descriptor**, never in the graph buffer: they are per-lease device bookkeeping, not imported state | The descriptor is private, device-only, and versioned separately from the ABI | Descriptor header comment (`shaders/delta_net_kernels.h:3-6`, `MV_SCHEDULER_VERSION`); layout `MV_SCRATCH_WORDS` (`:7`); the scratch SSBO is zeroed per lease (`csource/mitos_vulkan_dispatch.inc:264`) and loaded/saved across dispatches (`shaders/delta_net.comp:142`, `:149`); `S_EPOCH==0` already means "new lease" (`shaders/delta_net_kernels.h:19-21`, `csource/mitos_vulkan_schedule.inc:111-117`) | Putting the heads in the ABI header would need three currently-unused words; only two exist (53 and 78 are unread; 62 is used at `csource/mitos_vulkan_iteration.inc:22`, `:46` and `src/delta_vulkan.c3:348`), so the header layout would change anyway — the descriptor keeps that change out of the ABI |
| S6 | Bounded private state only: a fixed number of descriptor words (heads, counts, a one-shot initialization marker). Nothing sized by live count, capacity or work | The descriptor layout is fixed at compile time and its size is declared to the device | `MV_SCRATCH_WORDS` is a compile-time constant (`shaders/delta_net_kernels.h:7`) reported by `mitos_vulkan_net_scratch_bytes` (`csource/mitos_vulkan_dispatch.inc:4`); the buffer must fit `maxStorageBufferRange` (`:114-115`) | A descriptor array sized by capacity: unbounded growth and a hard device-limit failure |
| S7 | Shared-memory use is unchanged in kind; any lifecycle word cached in shared memory must be inside `MV_SCHEDULER_SHARED_BYTES`, whose bound is queried against the device | The device supports at least the byte count the shader declares | `shared uint s[MV_SCHEDULER_SHARED_BYTES<=32768u?S_CLAIM_WORDS:0u]` (`shaders/delta_net.comp:22`); the host compares `maxComputeSharedMemorySize` (`csource/mitos_vulkan_dispatch.inc:116-119`, probed at `csource/mitos_vulkan_bridge.c:370`) | "requires N bytes of compute shared memory" failure at session creation, or a shader that silently does not compile its scratch |
| S8 | Coherence/visibility: free-list publication and the state transitions above are published by the existing phase barrier, and host readback uses explicit flush/invalidate when the mapping is not coherent | `memoryBarrierBuffer` + `memoryBarrierShared` + `barrier()` order buffer and shared stores within the workgroup; the host-visible mapping is either coherent or explicitly ranged | `mv_phase_barrier` (`shaders/delta_net.comp:91`) at `:107`, `:111`, `:113`, `:115`, `:126`, `:143`, `:150`; the memory-type query rejects AMD device-coherent memory and prefers cached host-visible memory with explicit ranges (`csource/mitos_vulkan_dispatch.inc:246-262`, ranges built at `:274-276`) | A reclaimed index observed before its free-link store lands, i.e. a second life handed the same record |

Query summary: the device path **queries** endianness, ABI size, capacities, storage-buffer range,
shared-memory size, memory type/coherence, `shaderInt64`, and the 64-bit atomic features (which it
then never uses); it **enforces** word width by the `uint`-only declaration and by using only
32-bit atomics; and it **assumes nothing** about host pointers because the ABI is a flat index
space (`csource/mitos_vulkan_layout.h:2`).

## 3. What must hold at each phase barrier

Barriers are the existing ones in `mv_persistent_batch` (`shaders/delta_net.comp:91`, called at
`:107`, `:111`, `:113`, `:115`, `:126`), plus the two main-entry barriers (`:143`, `:150`). Each
entry below states the post-condition that makes the next phase's work well-defined.

**B0 — after the main-entry scratch load (`shaders/delta_net.comp:142-143`).** The descriptor's
lifecycle words MUST be either the saved state of this lease or freshly initialized: heads =
`MV_NONE`, counts = 0, one-shot flags = 0, set on the `S_EPOCH==0` path
(`csource/mitos_vulkan_schedule.inc:111-117`, `shaders/delta_net_kernels.h:19-21`). Otherwise a
stale head from a previous dispatch names an index whose record has a different life.
*[INFERENCE]*: the descriptor is per lease and zeroed at creation (`csource/mitos_vulkan_dispatch.inc:263-264`),
so the only non-zero case is a mid-lease dispatch, where the previous dispatch's save
(`shaders/delta_net.comp:149`) is authoritative.

**B1 — after claim (`shaders/delta_net.comp:110-111`).** Every winner's footprint words hold a
nonzero priority and are logged (`csource/mitos_vulkan_frontier.inc:184-192`); no record is
retired, erased or recycled in this segment. Post-condition that matters for reuse: a claim
observed at B1 names a life that is still LIVE.

**B2 — after select (`shaders/delta_net.comp:112-113`).** The winner set is fixed
(`H_INFLIGHT`, `csource/mitos_vulkan_frontier.inc:227-229`) and its footprints are disjoint. No
allocation has happened (`mv_parallel_apply` only splices and retires,
`csource/mitos_vulkan_frontier.inc:231-263`), so the ledger read by the next phase is exactly the
ledger published at the previous cycle's B5.

**B3 — after rewrite (`shaders/delta_net.comp:114-115`).** Every record published during the
rewrite phase is fully initialized, LIVE and reachable by exactly the references the rule
created (O2, O3); every record retired by the phase is RETIRED (`live=0`, `claim=0`,
`generation≠0`) and no longer referenced by any LIVE record that the phase did not also retire
(O5). `H_ACTIVE_REWRITES` is back to 0 (`csource/mitos_vulkan_frontier.inc:256-258`).

**B4 — after the all-lane retirement pass (`shaders/delta_net.comp:116`).** All claim words for
the retired records are 0 — the pass already implements this by clearing the logged words or the
whole table (`csource/mitos_vulkan_frontier.inc:266-279`). This is the gate for O6: erase MUST
NOT be published before every claim word it could observe is 0. The shader's own contract states
the requirement: "Retirement must finish on every lane before epoch advancement, claim reuse, or
another coordinator scan" (`shaders/delta_net.comp:124-126`).

**B5 — end of cycle (`shaders/delta_net.comp:126`), before the next claim round or the next
dispatch.** The reclamation publication (O6) MUST be complete and consistent: each class free
list contains exactly the RETIRED-and-erased records, no LIVE record is reachable from a list,
and the counts agree with the heads. The epoch/eraser bookkeeping that reuse invalidates MUST
already be updated (rules R3/R4 below), because the next cycle's discovery trusts
`S_ERASER_VALID`/`S_ERASER_SCANNED` (`csource/mitos_vulkan_frontier.inc:123-124`) and
`mv_traversal_begin` advances the epoch only when the coordinator is idle
(`csource/mitos_vulkan_schedule.inc:111-118`).

**B6 — serial (lane-zero) segment (`shaders/delta_net.comp:117-124`).** Inside this segment O1
through O7 are the same participant's straight-line work; no barrier separates them, so the
reservation of H2.1 is valid. If a future rule in this segment needs to allocate after a barrier,
it MUST take its reservation before that barrier.

## 4. Minimum rule set closing each ranked H01 risk

Rules are stated as obligations. "Rank" refers to `gp-h01-indexed-reference-inventory.md` §3.

**H2-R1 (rank 1, H01 R12) — import binding compares the exported generation.**
At `src/delta_vulkan.c3:530` (nodes), `:554` (ports), `:556` (wires) the import currently binds
device index `i` to `net.<class>.generation_ref(i)` without comparing the generation the export
wrote (`src/delta_vulkan_image.c3:12`, `:38`, `:49`). *Obligation:* binding of an index below the
host high-water is permitted only when the exported generation equals the host slot's current
generation and the slot is active (`contains_ref`, `src/stable_slot_arena.c3:791-801`); when the
exported generation is **newer** than the host slot's life (the device recycled a host-retired
index), the import MUST erase the host slot by its current generation and push a fresh slot,
recording the new `SlotRef` in the remap array (`nodes[i]`/`ports[i]`/`wires[i]`); when the
exported generation is older, the import MUST fail rather than rebind. *Failure mode:* a device
edge or root silently rebinds to a recycled host slot and the imported graph is wrong with no
error (H01 rank 1). *Grounding for the pattern:* the import already erases by the *exported*
generation and says why — "a newly allocated mapping may have reused an originally free ID, so
`contains_id` alone cannot identify retired originals" (`src/delta_vulkan.c3:613-624`); the queue
validator already rejects a stale generation (`csource/mitos_vulkan_net.c:226-227`).

**H2-R2 (rank 2, H01 R1) — an index is recyclable only when its references were cleared.**
*Obligation:* O6 is permitted only for records whose referring records were cleared by the same
retirement step (O5); where a retained reference can outlive the retirement of its target — the
eraser list (rank 3), the suspended scan (rank 4), the authority owner/holder/root indices
(rank 8) — the reference MUST carry a generation witness or the target index MUST NOT be
recycled. *Failure mode:* a stale bare index resolves to a LIVE but different record
(`mv_n`/`mv_p`/`mv_w`/`mv_aux`/`mv_other`, `csource/mitos_vulkan_rules.inc:22-31`) and a rule
consumes the wrong agent, as H01 rank 2 states. *Constraint:* this rule deliberately does **not**
add a generation to every edge; H01 offers the heavier alternative ("edges carry endpoint
generations, or every record carries a lease-epoch word compared at each `mv_other`/`mv_p`") and
that cost is not taken here. [INFERENCE: that the lighter form is sufficient for the rules that
retire their own references is a design judgement, not a proof; H03 owns the per-rule proof.]

**H2-R3 (rank 3, H01 R3) — the eraser index list is purged on recycle.**
*Obligation:* when node index `i` is recycled (O7), every entry of the retained eraser list equal
to `i` MUST be removed before the new life can become an ERASER; the list is bounded at
`MV_ERASER_CAPACITY` (`shaders/delta_net_kernels.h:52-53`), so the purge is a bounded scan; if the
list is invalid or oversaturated, the existing invalidation fallback is the backstop
(`S_ERASER_VALID=0`, `shaders/delta_net.comp:41`, `:56`, full rescan at `:52-59`, descending
fallback at `csource/mitos_vulkan_schedule.inc:26-36`). *Failure mode:* an entry for the previous
occupant is accepted as work for the new occupant whenever the new occupant is also live and kind
ERASER — the lookup re-checks liveness and kind only (`csource/mitos_vulkan_schedule.inc:13-23`,
`csource/mitos_vulkan_frontier.inc:140-141`), so the eraser is processed as if the old work still
existed (H01 rank 3). *Grounding:* the watermark completeness argument depends on the list
describing live occupants only (`shaders/delta_net.comp:45-59`,
`csource/mitos_vulkan_frontier.inc:120-124`).

**H2-R4 (rank 4, H01 R4) — a suspended scan is abandoned or generation-checked on recycle.**
*Obligation:* `S_NODE`, `S_ROOT` and the `S_PENDING[512]` port stack (layout at
`shaders/delta_net_kernels.h:10`, `:13`, `:28`) MUST NOT be trusted across a recycle. The
minimum acceptable rule is abandonment: on any recycle, force the already-defined return to idle
and a fresh rooted scan (`S_MODE=S_IDLE`, `csource/mitos_vulkan_schedule.inc:162-167`;
re-entered from the root at `:155-161`). The stronger alternative is to store `(index,
generation64)` for `S_NODE`/`S_ROOT` and each pending port and to compare before use. *Failure
mode:* a resumed scan walks into a recycled index; `mv_serial_valid` checks the queued wire and
its generation and the node's liveness, but not the node's identity
(`csource/mitos_vulkan_schedule.inc:221-229`, `S_NODE` is a bare index at `:222`). *Grounding:*
H01 R4 column (e); the wire half of the check is already generation-bearing
(`csource/mitos_vulkan_schedule.inc:225-226`).

**H2-R5 (rank 5, H01 R5) — claims and marks are cleared as part of the publish step.**
*Obligation:* the reuse publish (O2/O3) MUST clear the record's claim word, the port/wire epoch
marks and the node visit mark in the same barrier-separated step as today's retirement pass:
claim words `csource/mitos_vulkan_frontier.inc:266-279`, port marks
`csource/mitos_vulkan_schedule.inc:113-117`, node visit marks
`csource/mitos_vulkan_effects.inc:29`, `:49`, `:58`. *Failure mode:* a reused record inherits a
stale claim or epoch and is skipped (or double-claimed) by the next phase. *Grounding:* H01 R5
column (d)/(e) — these are offsets and counters, not identities, so the only requirement is that
they do not survive reuse.

**H2-R6 (rank 6, H01 R6) — a reused record never inherits an extent.**
*Obligation:* on publish, the reused record's link base/count words (+6/+7) MUST be rewritten to
the extent reserved for the new life, never left at the previous life's value
(`csource/mitos_vulkan_rules.inc:52-53` is the only writer today); link words and String payload
extents stay append-only within the lease (see §5), so the reuse also consumes fresh link words
through a reservation that includes `n_link_words`. *Failure mode:* a reused node aliases another
node's aux link run, and the validator's link-bounds/ownership checks
(`csource/mitos_vulkan_net.c:136-137`, `:178-185`) either reject the graph or, for a legal-but-wrong run,
accept it. *Deferred accounting:* per-extent ownership and extent free lists are GP-H04's
deliverable (H01 rank 6, last sentence).

**H2-R7 (rank 7, H01 R7) — arithmetic relocation is never served from the free list.**
*Obligation:* any rule that relocates records by `base + local_index` arithmetic
(`mv_instantiate`, `csource/mitos_vulkan_dispatch_rules.inc:23-49`, bases captured at `:24-25`)
MUST take a **contiguous** run from the class high-water, never from the free list, because a
free-list hand-out of an index below the base silently aliases a live record. Free-list reuse
inside an instantiated template body is permitted only if the body is copied record-by-record
with an explicit index remap. *Failure mode:* template-local indices resolve into unrelated live
records; the template's local topology witnesses are all satisfied locally
(`csource/mitos_vulkan_template_validation.inc`, cited by H01 R7), so nothing detects the alias.

**H2-R8 (rank 8, H01 R8) — authority words are reset on reuse, and owner records are not
reusable yet.**
*Obligation:* the O2 reset MUST clear the authority fields of a reused node (+22 holder/resumption
identity, +23, +24 root index, +25 alias count, +28 type, +29 owner index, +30 flags, +31 visit
mark) so a new life cannot inherit authority. Reuse of a node that is the *owner* of a live alias
chain is forbidden in GP-H02: the owner record is retained after its alias retires by design
("append-only owner node stores shared resumption authority after its ordinary graph slot
retires", `csource/mitos_vulkan_effects.inc:1-3`; validator anchoring at
`csource/mitos_vulkan_net.c:159-172`; host-side anchor `src/delta_vulkan_effects.c3:109-126`).
*Failure mode:* a recycled slot resurrects dead authority or drops a resource lease still held by
native work — the GP-H05 check. *Deferral:* the reconciliation rules themselves are GP-H05.

**H2-R9 (rank 9, H01 R9/R10/R11/R13/R14) — no change required, but do not regress.**
The host boundary manifest (`csource/mitos_vulkan_schedule.inc:141-153`,
`csource/mitos_vulkan_net.c:229-242`, `src/delta_vulkan_image.c3:405-429`), the request/resource
token authentication (H01 ranks 9 and §4), the host eraser work table
(`src/delta_serial.c3:1209-1216` via `find_ref`, `src/stable_slot_arena.c3:843-852`) and the AOT
dense-renumbering boundary (`src/mitos_net_image.c3:8-13`, `:64-153`, `:167-190`, `:277-278`) are already
generation- or authority-validated. *Obligation:* the reuse rules above MUST NOT remove or weaken
any of those checks, and the AOT artifact MUST NOT gain free-list or reservation state.

**H2-R10 — capacity and identifier bounds are unchanged.**
*Obligation:* `H_NODES`/`H_PORTS`/`H_WIRES` remain high-water marks over `[0, CAP)` so that every
existing loop and bound stays correct (`csource/mitos_vulkan_rules.inc:46-47`,
`csource/mitos_vulkan_frontier.inc:138`, `:272-274`,
`csource/mitos_vulkan_schedule.inc:173`, `csource/mitos_vulkan_effects.inc:29`);
`H_LINKS` stays a high-water over `[0, H_LCAP)`; the bounded identifier structures keep their
current capacities (`MV_CLAIM_WORD_CAPACITY 8192`, `MV_ERASER_CAPACITY 512`, `S_HOST_CAP 64`,
512-word pending stacks; `shaders/delta_net_kernels.h:52-55`, `:26-28`). Reuse changes liveness,
not any capacity and not any loop bound. *Failure mode:* clamping a loop to "live count" makes
discovery miss live records, and raising a bound to cover churn is unbounded growth.

## 5. What stays append-only and why

| Storage | Carve-out | Why | Grounding |
|---|---|---|---|
| Auxiliary link words (`H_LOFF`, word stride 1) | Append-only within a lease; `H_LINKS` is a high-water over `H_LCAP` | Variable-sized extents have no per-extent owner or reuse rule today; reuse without extent accounting can hide unbounded link growth — explicitly GP-H04's deliverable | `csource/mitos_vulkan_rules.inc:52-53`, `:71`; `csource/mitos_vulkan_practical.inc:196-201`; `csource/mitos_vulkan_iteration.inc:201`; `csource/mitos_vulkan_dispatch_rules.inc:25`; validator bounds `csource/mitos_vulkan_net.c:136-137` |
| String payload bytes in metadata (`+24/+25`) | Append-only, immutable once written | Payload is written once at export and only read afterwards; ownership/charging is GP-H04 | `src/delta_vulkan_image.c3:121-133`; `csource/mitos_vulkan_net.c:175-176` (String bounds) |
| Immutable metadata (op/sig/type/template/unary/type-flag regions) | Immutable; device may only append interned type records | These are image/session-immutable and carry local indices and one ROOT, never machine pointers or arena indices | `csource/mitos_vulkan_layout.h:95-115` (comments), `csource/mitos_vulkan_net.c:70-127` (bounds), `csource/mitos_vulkan_template_validation.inc` |
| Template table and template bodies | Immutable; instantiated, never recycled | Relocation is by arithmetic base (H2-R7); the artifact pattern is explicitly "one ROOT, local slot indices" | `src/delta_vulkan_image.c3:99-108`; `csource/mitos_vulkan_dispatch_rules.inc:23-49` |
| Device TypeId intern records (`H_TYPE_EXT`) | Append-only during a lease | Interning must never modify original descriptors | `csource/mitos_vulkan_layout.h:112-113` ("device interning appends without modifying original records"); `src/delta_vulkan_image.c3:298-340` |
| Root slots (`H_ROFF`, `H_ROOTS`, `H_ROOT_CAP`) | Append-only in GP-H02; retirement of a root clears its live bit but its slot is not recycled | Root indices are referenced from authority records (+24) and from the import remap array; root reuse is an authority-reconciliation question (GP-H05) | `csource/mitos_vulkan_cells.inc:24-26`; `csource/mitos_vulkan_authority.inc:5-16`; `src/delta_vulkan.c3:625-629` |
| Queue slots, host-boundary manifest, claim log, eraser list, epoch marks, visit marks | No reuse semantics; bounded and rebuilt/invalidated per lease or per phase | They are offsets/counters, not identities (H01 R5); reuse only requires that they not survive a recycle (H2-R5, H2-R3, H2-R4) | `shaders/delta_net_kernels.h:7`, `:52-55`; `csource/mitos_vulkan_frontier.inc:266-279`; `csource/mitos_vulkan_schedule.inc:111-118` |

## 6. What is NOT decided here (GP-H03..GP-H07)

* **GP-H03 (implementation of node/port/wire reuse).** Which rules may recycle which class, the
  exact placement of O6 inside the retirement segment, the per-class free-head/count descriptor
  words, the purge/abandon hooks for H2-R3/H2-R4, and every code change. Acceptance is H03's:
  "stale queued generations fail, live adjacency is preserved, and partial allocation cannot
  publish a malformed graph" (`docs/DELTA_RUNTIME_PLAN.md:1420-1423`).
* **GP-H04 (auxiliary links and payload extents).** Per-extent ownership, extent free lists, and
  the charging of every extent, free-list entry and staging buffer (`:1424-1427`). GP-H02 only
  fixes the interface: a reused record must be re-extended, never inherit (H2-R6), and link words
  stay append-only until H04 lands.
* **GP-H05 (host/device authority reconciliation).** Owner/holder/root index reconciliation,
  resumption identities, Cell ownership and genuine foreign resource leases across reuse and
  import (`:1428-1431`). GP-H02 only fixes the record reset (H2-R8) and forbids recycling owner
  records in the meantime.
* **GP-H06 (versioning).** The ABI version bump that withdrawing "slot indices never recycle
  within a device lease" (`csource/mitos_vulkan_layout.h:3-6`) requires; the meaning and
  validation of the free-link record words; the private-descriptor version bump for any new
  lifecycle words (`shaders/delta_net_kernels.h:4-6`); producer/validator/consumer/shader updates
  in one change; clear failure for incompatible old modules; and the invariant that source-free
  AOT stays a static image and never serializes free lists or live reservations
  (`:1432-1435`, and H01's R14 note, `src/mitos_net_image.c3:8-13`). This document deliberately
  does not name a version number.
* **GP-H07 (bounded lifetime verification).** Repeated-reuse campaigns, tiny capacities, wrap
  boundaries and failure injection; explicit live/high-water/free/payload growth; and the note
  that the old status-4 trace-capacity negatives are not silently called fixed (`:1436-1439`).
  GP-H02 states the accounting identities the verification will check (O6 free-list consistency,
  §5 bounds, H2-R10) but produces no measurements.
* **Concurrency and performance.** Grid-wide ordering, multi-workgroup epochs (GP-I), and any
  device speed or scaling claim are out of scope; the roadmap's own exit for this section is
  "indexed-reference lifecycle parity before concurrent device allocation" (`:1390`).

## Confirmed vs inference

Confirmed by direct reading, with the citation in the text above:

* the append-only device allocator and the absence of any device free list or reservation
  structure (`csource/mitos_vulkan_rules.inc:45-71`; the only preflight is `mv_space`, `:45-48`);
* the three direct link-counter bumps that bypass `mv_node`
  (`csource/mitos_vulkan_dispatch_rules.inc:25`, `csource/mitos_vulkan_practical.inc:201`,
  `csource/mitos_vulkan_iteration.inc:201`);
* retirement clears liveness and claims but publishes nothing reusable
  (`csource/mitos_vulkan_rules.inc:77-80`);
* generation64 already exists in every node/port/wire record and is exported from the host
  `SlotRef` (`csource/mitos_vulkan_layout.h:154-159`, `src/delta_vulkan_image.c3:12`, `:38`, `:49`),
  and the frontier queue and host-boundary manifest already compare it
  (`csource/mitos_vulkan_frontier.inc:110`, `:213-217`; `csource/mitos_vulkan_schedule.inc:146-150`;
  `csource/mitos_vulkan_net.c:226-227`, `:229-242`);
* the import binds existing slots through `generation_ref` without comparing the exported
  generation, while it erases by the exported generation and documents why
  (`src/delta_vulkan.c3:530`, `:554`, `:556`, `:568-569`, `:613-624`);
* device index space equals the host id space at export (`src/delta_vulkan.c3:344`,
  `src/delta_vulkan_image.c3:5-33`);
* the eraser list is retained in the private descriptor, is bounded at 512, is invalidated on
  saturation, and is trusted on liveness+kind only (`shaders/delta_net_kernels.h:52-55`,
  `shaders/delta_net.comp:35-60`, `csource/mitos_vulkan_schedule.inc:13-23`,
  `csource/mitos_vulkan_frontier.inc:140-141`);
* `mv_serial_valid` checks the queued wire generation and the node's liveness but not the node's
  identity (`csource/mitos_vulkan_schedule.inc:221-229`); `S_NODE`/`S_ROOT`/`S_PENDING` are bare
  indices (`:222`, `:159-160`, `:191`, `:208`);
* claim words, port/wire epoch marks and node visit marks are cleared by the retirement pass or
  the epoch start, not by any per-record reset
  (`csource/mitos_vulkan_frontier.inc:266-279`, `csource/mitos_vulkan_schedule.inc:111-118`,
  `csource/mitos_vulkan_effects.inc:29`, `:49`, `:58`);
* the template relocation is arithmetic over append-only bases
  (`csource/mitos_vulkan_dispatch_rules.inc:23-49`, `:71-78`);
* the device's parallel phases do not allocate and all allocating rules run on lane zero
  (`csource/mitos_vulkan_frontier.inc:231-263`, `shaders/delta_net.comp:114-124`);
* the host lifecycle the spec mirrors: state enum and transitions
  (`src/stable_slot_arena.c3:45-51`, `:890-958`), generation bump on reuse and fresh ids at 1
  (`:752-764`, `:784-786`), generation-checked access (`:791-801`, `:843-852`, `:854-866`),
  coordinator-only `contains_id`/`get_ref_id` (`:804-811`, `:868-877`), reservation semantics
  (`:290-299`, `:552-580`, `:582-702`), and the lifecycle conservation identity
  `high_water == live + retired + free` (`:1064-1065`);
* the device-side capability story: little-endian probe and ABI checks
  (`csource/mitos_vulkan_net.c:31`, `:60`, `:64-65`), `shaderInt64` required, 64-bit atomics not
  (`csource/mitos_vulkan_bridge.h:197`, `csource/mitos_vulkan_dispatch.inc:114-119`, `:153`,
  `:158`), the 64-bit atomic features probed and unused (`csource/mitos_vulkan_bridge.c:303-327`),
  memory-type/coherence query and mapped-memory handling
  (`csource/mitos_vulkan_dispatch.inc:246-264`, `:274-276`), shared-memory bound
  (`shaders/delta_net.comp:22`, `shaders/delta_net_kernels.h:58`);
* the reserved record words node +15, port +14/+15, wire +7, and header words 53 and 78 carry no
  reader in `csource/`, `src/`, `shaders/`, while word 62 is used
  (`csource/mitos_vulkan_iteration.inc:22`, `:46`, `src/delta_vulkan.c3:348`);
* the accepted plan constraints the spec must not contradict (INV-ARENA, publish-before-expose,
  GP-C05's ABA rule, the lifecycle-parity exit condition) at
  `docs/DELTA_RUNTIME_PLAN.md:494-500`, `:564-567`, `:1086-1089`, `:1390`.

Inference (design reasoning over the confirmed code, not exercised; no build, test or device run
was permitted for this ticket):

1. that the ordered chain O1..O7 plus H2.0/H2.1 is sufficient for correctness: no rule was
   executed against a recycling allocator, so every failure mode listed above is derived from the
   absence of a check rather than from a reproduction;
2. that the descriptor is the right home for the free heads/counts and that no ABI header word is
   needed for them — a design judgement about where the change belongs, not a measured result;
3. that the intrusive free-link word in node +15 / port +14 / wire +7 is safe because those words
   are unread today — safety under H06's new validator is not yet established;
4. that "the lighter form" of H2-R2 (clear references at retirement instead of adding a
   generation to every edge) is sufficient for each retiring rule; H03 owns the per-rule proof;
5. that the parallel phases can stay allocation-free for H03's purposes, and that any future
   allocating rule can always take its reservation before the barrier it needs;
6. any statement about which rule is "minimum", and the exact descriptor word count for the new
   lifecycle block, are design choices, not measurements;
7. that the import generation comparison of H2-R1 needs a remap push for the "device generation
   newer" case depends on the exact interleaving the host permits between export and import; the
   current lease is synchronous and quiescent, so the case cannot be triggered today and remains a
   latent-unsafe rule until H03/H05 exercise it.

Not covered by this ticket: any GP-H03..GP-H07 implementation, any ABI or descriptor version
number, any measurement, and any claim about device performance, portability or scaling. Nothing
here should be read as claiming those.
