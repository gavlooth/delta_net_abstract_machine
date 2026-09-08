# GP-A03 — Explicit destruction / allocator lifecycle table (source-only)

Pin-time src/stable_slot_arena.c3 aabd2435… (machine manifest SHA256SUMS-machine.txt).
NOTE 2026-09-08T12:58Z+: working tree src/stable_slot_arena.c3 changed under runtime
owner (GP-C01/C02 lifecycle accounting + claimed/retired/reserved counters; hash moved
aabd2435… → fcc06b84… → 4afda708…, still editing). This file describes PIN-TIME
symbols/lines unless labeled [post-pin].

## Arena lifecycle (StableSlotArena, stable_slot_arena.c3)
States: SLOT_STATE_FREE / LIVE / CLAIMED / RETIRED.
| transition | exact symbol | effect (pin-time source) |
|---|---|---|
| fresh-id → LIVE (gen 1) | StableSlotArena.push (L197; fresh branch L234-235) | new id path sets slot.generation = 1, state LIVE |
| reuse → LIVE (gen++) | StableSlotArena.push (L197; reuse branch L207-219) | free-list head popped; slot.generation++ (L219); ONLY reuse increments generation |
| LIVE → CLAIMED | StableSlotArena.claim | generation-checked; [post-pin] claimed_count++ |
| CLAIMED → LIVE | StableSlotArena.release_claim (NOT "release") | generation-checked; [post-pin] claimed_count-- |
| CLAIMED → RETIRED | StableSlotArena.retire_claimed (L414) | live_count--; [post-pin] claimed_count--, retired_count++; NOT on free list |
| RETIRED → FREE (no gen change) | StableSlotArena.erase (L435) | generation UNCHANGED by erase; value cleared, state FREE, free-list push; [post-pin] retired_count-- |
| LIVE → FREE (no gen change) | StableSlotArena.erase (L435) | coordinator-quiescence-gated; live_count--; same mechanics, no generation change |
| capacity only | StableSlotArena.try_reserve | reserves page capacity, NOT slot ownership (plan §897) |
| teardown | arena free | pages freed only at arena teardown; pages never move (256 slots/page) |

## Destruction obligations by allocation kind
| allocation | who retires | who cleans payload/storage | who reuses slot |
|---|---|---|---|
| Node record | reduction rule via destroy_node_record (net_operations.c3:680); frees replicator auxiliaries | practical_agent_retire_storage → practical_agent_free_allocations + net_account_node_payload_free; destroy_node_record frees remaining | erase (reuse via LATER push increments gen) — semantic cleanup precedes reuse |
| Node (full) | destroy_node (net_operations.c3:710) | payload/storage obligations released before slot reuse | erase |
| Ports/wires | rule after successful node retirement (erase_redex order) | n/a (no payload) | ports.erase / wires.erase |
| Interface ports | Net.free enumerates live generation refs; ROOT/FREE_VARIABLE/RESOURCE_ROOT (net_model.c3) | RESOURCE_ROOT is runtime-owned boundary | interfaces arena erase |
| Stored values (StorageRuntime) | owner via release / replicate / freeze | StorageRuntime stable arenas for layouts/records/owners/views; authenticated lifetimes; leases | generation-safe handles; quota + recycled-alias fail-closed (runtime_contract_test) |
| Inline String payload | practical_agent payload accounting (net_account_node_payload_free) | transfer-to-first-replica only after fallible staging (plan §164-174); failure leaves source intact | arena erase |
| Cells | Cell authority (NET_AUTH_CELL/LIVE) | holder + authority release; affine duplicate rejected status 7 (cms5) | slot erase after release |
| Foreign resources | DeltaNetAuthority NET_AUTH_RESOURCE/LIVE + DeltaHostService leases | exactly-once release; retained-completion probes; forged/duplicate release rejected | delta_host_retire; resource slot leases-- |
| Continuations/resumptions | NET_AUTH_RESUME authority | forged/consumed/cancelled rejected | authority USED/RELEASED, not reused as LIVE |
| Device records | indexed C/GLSL append + dead-mark (mitos_vulkan_rules.inc) | NO generational reuse on device (plan §902-906) | host import path only (delta_vulkan.c3:568-572 destroy_node_record on dead) |
| Native worker jobs | coordinator | HOST_JOB_RETAINED/RUNNING gate teardown; cancel acknowledgement | delta_host_retire; FREE on completion |

No tracing collector anywhere: all reuse is explicit erase/free-list return.
Core invariants respected: no-GC, StableSlotArena, explicit retirement, generation refs,
non-moving pages, payload/Cell/native-lease cleanup.

Limit: table is source-declared ownership; executable lifecycle proof is runtime-owner scope (GP-C+).
