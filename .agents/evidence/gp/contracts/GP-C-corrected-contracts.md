# GP-C corrected contracts (ledger, stash, ring) — supersedes prior claims

Owner: gp-runtime-implementation. Status: contract; implementation below it in
`src/stable_slot_arena.c3`; executable proof required before any adoption.
Prior GP-C01/C02/C05 comments in source overstated what the code enforced; the
findings below are accepted and designed out here, not relabeled.

## Accepted defects in the first attempt (Main review + read-only peer review)

1. Fresh-page credits unspendable: `reserve()` grew pages, but `spend()` popped
   only the free list, which fresh pages never join. Credits existed that no
   spend could consume.
2. Copied handle double-spend/release: `{arena,total,used}` lived in the caller
   handle, so two copies had independent `used` counters and independent
   releases subtracted unspent twice.
3. No arena-lifetime binding: after `free()`+`init` (possibly same address) or
   against a second arena via a copied handle, old credit counts still validated.
4. `offer()` checked RETIRED state only; RETIRED is set by `retire_claimed`
   before the caller's `destroy_node`-ordered payload cleanup, so state alone is
   not cleanup proof. `drain()` blocked behind a raced head with no retry path,
   and shifting the array was O(n^2).
5. `lifecycle().retained_bytes` omitted the page-pointer directory; retirement
   queue storage lived under a possibly foreign allocator; fail-closed
   `free()` on a nonempty queue was comment-only.

## C01 — lifecycle accounting (corrected)

`StableSlotLifecycle` reports `live` (LIVE+CLAIMED), `claimed` subset,
`retired`, `free`, `reserved` (outstanding exclusive credits, not slots),
`pages`, `retained_bytes`. `retained_bytes` = slot-page bytes
(`pages.size * page_size`) + page-pointer directory bytes
(`pages.capacity * sizeof(ptr)`); it never decreases on erase. The reservation
ledger is inline in the arena struct (no heap, nothing to add). Retirement
queues are caller-owned: their pending arrays are charged to the caller's
metadata budget at `init`, not to the arena. A decrease in `live` is never
reported as an RSS decrease. Added `is_quiescent()` (live, claimed, retired,
reserved all zero) for teardown gating (GP-C08).

## C02 — exclusive reservation ledger (corrected)

- Ledger: `reservations[16]` inline in the arena; each entry
  `{active, epoch, total, used, stash_head, stash_tail, stash_count}`.
  At most 16 concurrent reservations; `reserve()` fails when full.
- Handle: `{arena, slot, epoch}` — identity only. All mutable credit state is
  in the arena ledger, so copies of a handle share one entry: two copies spend
  two distinct credits, and release through one copy deactivates the entry so
  the other copy's release fails. Epoch zero is never issued; release zeroes
  the entry epoch, so stale copies fail authentication.
- Lifetime binding: each arena `init()` seeds `next_reservation_epoch` from a
  process-wide atomic block allocator (monotonic per arena type), so epochs are
  never reissued after `free()`+`init`, even at a reused address. `spend` and
  `release` require handle.arena == invoked arena, slot in range, entry active,
  entry.epoch == handle.epoch != 0. Cross-arena handles fail.
- Backing: every credit is backed by an actual FREE slot in a per-entry stash
  chained through the slots' own `next_free` fields (heads/tails in the
  ledger). `reserve()` pops reusable free entries off the main free list and
  mints fresh IDs as FREE (generation 0, zeroed value) for the remainder, all
  under one arena-lock hold; page growth precedes any list mutation, and growth
  failure publishes nothing (spare pages may be retained, as with
  `try_reserve`). `spend()` pops one stash entry, bumps its generation
  (0->1 for minted, n->n+1 for reused — identical to `push` fresh/reuse
  semantics), publishes LIVE. Ordinary `push()` sees only the main free list,
  so it can never consume reserved backing: exclusivity is structural, not a
  counter check. Global invariant: `reserved_count` == sum of stash counts.
- `try_reserve()` is unchanged and explicitly capacity-only: it guarantees
  pages exist but grants no exclusivity and excludes no ordinary push.
- `release()` splices the remaining stash chain back onto the main free list
  in O(1) via the stored tail, returns unspent credits, deactivates the epoch.
  Rollback returns unpublished credits only; published generations are never
  undone. Null-arena `spend()` returns false (no dereference).
- Failure modes (all without mutation): zero pushes, null out, ledger full,
  credit-count overflow, page-growth failure, corrupt free entry, exhausted
  entry, wrong arena, stale/released epoch, double release.

## C05 — retirement queue (corrected)

- Bound to one arena at `init(allocator, arena, capacity)`; `offer()` rejects
  any arena != bound arena (same id+generation on another arena is a different
  slot and can never enter this queue).
- `offer()` requires: capacity remaining, no duplicate (id+generation) already
  queued, and — under the arena lock — slot currently RETIRED with matching
  generation. RETIRED ordering is enforced; payload/storage/resource cleanup is
  explicitly the caller's duty BEFORE offer (the `destroy_node`-ordered
  disposal), and the contract states this instead of claiming the state proves
  it. Queued refs are neither FREE nor reusable until `drain()` erases them.
- Ring buffer (head index + count): O(1) offer/drain, no shifting.
- `drain()` erases FIFO and stops at the first ref `erase()` rejects (a raced
  entry blocks later ones, preserving order); `drop_head()` pops the head
  without erasing so the caller can resolve a raced entry off-queue and
  re-drive `drain()`.
- `free()` returns false and keeps the queue when entries remain (fail-closed);
  true only when fully drained.
- Duplicate offer is rejected, so a queue can never block its own head with
  itself.

## Out of scope for this slice

Deeper `destroy_node`/storage/caller integration (GP-C06), capacity/generation
exhaustion beyond ledger-full + zero-push + growth-failure paths (GP-C07
remainder: generation-maximum is unreachable through any public API — push of
an erased slot increments toward it but no public path sets or approaches
`ulong::max`; stated here, not tested), repeated-reduction reuse campaigns
(GP-C08), worker routing (nothing routes workers through this yet).
