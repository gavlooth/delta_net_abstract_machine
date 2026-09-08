module delta_net_abstract_machine::stable_slot_arena;
import std::atomic::types;
Atomic{ulong} stable_slot_arena_identity @private;

fn ulong stable_slot_unique_identity_from(Atomic{ulong}* issuer) @private
{
	while (true)
	{
		ulong current = issuer.load();
		if (current >= ulong::max - 1) return 0;
		ulong expected = current;
		if (issuer.compare_exchange(&expected, current + 1))
		{
			return current + 1;
		}
	}
}

fn ulong stable_slot_unique_identity() @private
{
	return stable_slot_unique_identity_from(&stable_slot_arena_identity);
}

// Isolated seam for the identity terminal boundary. The local issuer is
// deliberately independent from the process-wide arena identity counter.
fn bool stable_slot_identity_test_rejects_max_seed()
{
	Atomic{ulong} isolated_issuer;
	isolated_issuer.store(ulong::max - 1);
	return stable_slot_unique_identity_from(&isolated_issuer) == 0;
}
alias SlotId = ulong;

const SlotId INVALID_SLOT_ID = ulong::max;
struct SlotRef
{
	SlotId id;
	ulong generation;
}

fn bool SlotRef.equals(self, SlotRef other) @operator(==) @inline
{
	return self.id == other.id && self.generation == other.generation;
}

module delta_net_abstract_machine::stable_slot_arena <Type>;

import std::collections::list;
import std::thread;

// Fixed inline fields added by the reservation ledger contract. The baseline
// arena/page budget remains unchanged; this explicit delta is charged once by
// each owning Net arena boundary.
const usz STABLE_SLOT_ARENA_INLINE_METADATA_BYTES =
	(usz)usz::size + (usz)ulong::size + (usz)void*::size;
const usz STABLE_SLOT_PAGE_CAPACITY = 256;

enum SlotState : char
{
	SLOT_STATE_FREE,
	SLOT_STATE_LIVE,
	SLOT_STATE_CLAIMED,
	SLOT_STATE_RETIRED,
}


struct StableSlot
{
	Type value;
	ulong generation;
	SlotId next_free;
	SlotState state;
}

struct StableSlotPage
{
	StableSlot[STABLE_SLOT_PAGE_CAPACITY] slots;
}

struct StableSlotReservationEntry
{
	bool active;
	bool revoked;
	ulong token;
	SlotId stash_head;
	SlotId stash_tail;
	usz remaining;
}

// Opt-in, heap-backed ledger. Arenas that never enable reservations pay no
// fixed per-arena entry-array cost; capacity is selected by the owner.
struct StableSlotReservationLedger
{
	Allocator allocator;
	ulong arena_identity;
	ulong ledger_identity;
	ulong execution_identity;
	ulong next_token;
	bool exhausted;
	usz metadata_bytes;
	StableSlotReservationEntry[] entries;
}

// Pages are individually allocated and are never relocated or released before
// arena.free(). The arena itself must not be copied or moved after init because
// it owns a Mutex.
struct StableSlotArena
{
	Allocator allocator;
	List{StableSlotPage*} pages;
	Mutex mutex;
	SlotId next_id;
	SlotId free_head;
	usz live_count;
	usz free_count;
	usz reserved_count;
	ulong identity;
	StableSlotReservationLedger* reservation_ledger;
}

// Point-in-time lifecycle accounting for GP-C01. Counts are derived from the
// existing slot states while the arena mutex is held: `live` is LIVE plus
// CLAIMED, `claimed` is its CLAIMED subset, and `retired`/`free` are distinct
// non-live states among the allocated high-water slots. Pages allocated ahead
// of `next_id` are reported as spare and remain retained until arena teardown.
// `retained_bytes` includes both slot pages and the page-pointer directory;
// opt-in reservation-ledger storage is separately owned/accounted by C02.
struct StableSlotLifecycle
{
	usz live;
	usz arena_inline_bytes;
	usz claimed;
	usz retired;
	usz free;
	usz reserved;
	usz reservation_ledger_bytes;
	usz allocated_pages;
	usz used_pages;
	usz spare_pages;
	// Capacity guaranteed by allocated pages but not exclusive ownership.
	usz unused_capacity_units;
	usz page_pointer_capacity;
	usz retained_bytes;
}

struct StableSlotReservation
{
	StableSlotArena* arena;
	StableSlotReservationLedger* ledger;
	ulong arena_identity;
	ulong ledger_identity;
	ulong execution_identity;
	usz entry;
	ulong token;
}

// The owning thread keeps the actual mutex locked for an exclusive coordinator
// phase. Other threads still take the ordinary mutex path; no shared bypass
// flag can accidentally grant them unsynchronized slot access.
tlocal StableSlotArena* coordinator_arena @private;

fn void StableSlotArena.begin_coordinator(&self)
{
	assert(!coordinator_arena, "stable slot coordinator lease cannot nest");
	if (catch self.mutex.lock()) unreachable("failed to lock stable slot arena");
	coordinator_arena = self;
}

fn void StableSlotArena.end_coordinator(&self)
{
	assert(coordinator_arena == self, "stable slot coordinator lease owner mismatch");
	coordinator_arena = null;
	self.mutex.unlock();
}

fn bool StableSlotArena.has_coordinator(&self) @inline
{
	return coordinator_arena == self;
}

fn bool slot_state_is_active(SlotState state) @private
{
	return state == SLOT_STATE_LIVE || state == SLOT_STATE_CLAIMED;
}

fn void lock_arena(StableSlotArena* self) @private @inline
{
	if (coordinator_arena == self) return;
	if (catch self.mutex.lock()) unreachable("failed to lock stable slot arena");
}

fn void unlock_arena(StableSlotArena* self) @private @inline
{
	if (coordinator_arena == self) return;
	self.mutex.unlock();
}

fn StableSlot* slot_unlocked(StableSlotArena* self, SlotId id) @private
{
	if (id >= self.next_id) return null;
	usz raw_id = (usz)id;
	usz page_index = raw_id / STABLE_SLOT_PAGE_CAPACITY;
	usz slot_index = raw_id % STABLE_SLOT_PAGE_CAPACITY;
	return &self.pages[(sz)page_index].slots[slot_index];
}

fn StableSlotPage* allocate_page_unlocked(StableSlotArena* self) @private
{
	StableSlotPage* page = alloc::new_aligned(self.allocator, StableSlotPage)!!;
	self.pages.push(page);
	return page;
}

fn StableSlotArena* StableSlotArena.init(&self, Allocator allocator = mem)
{
	ulong identity = stable_slot_unique_identity();
	if (!identity) { unreachable("stable slot arena identity exhausted"); }
	*self = {
		.allocator = allocator,
		.free_head = INVALID_SLOT_ID,
		.identity = identity,
	};
	self.pages.init(allocator, 0);
	if (catch self.mutex.init())
	{
		self.pages.free();
		*self = { };
		unreachable("failed to initialize stable slot arena mutex");
	}
	return self;
}
// Isolated seam for proving the bounded token terminal state. It only mutates
// this freshly initialized ledger and never touches the process-wide identity
// issuer; production callers cannot select arbitrary token values.
fn bool StableSlotArena.reservation_ledger_test_seed_max_token(&self)
{
	assert(self.allocator != null, "stable slot arena is not initialized");
	lock_arena(self);
	defer unlock_arena(self);
	StableSlotReservationLedger* ledger = self.reservation_ledger;
	if (!ledger || ledger.exhausted || self.reserved_count != 0) return false;
	foreach (entry : ledger.entries) if (entry.active) return false;
	ledger.next_token = ulong::max - 1;
	return true;
}


// free() requires all users of the arena to have quiesced. Opt-in reservation
// state must be explicitly released first; teardown never strands detached
// FREE backing or revives stale handles.
fn void StableSlotArena.free(&self)
{
	if (!self.allocator) return;

	lock_arena(self);
	Allocator allocator = self.allocator;
	assert(self.reservation_ledger == null,
		"stable slot arena freed with an active reservation ledger");
	foreach (page : self.pages)
	{
		alloc::free_aligned(allocator, page);
	}
	self.pages.free();
	self.next_id = 0;
	self.free_count = 0;
	self.reserved_count = 0;
	self.live_count = 0;
	unlock_arena(self);
	self.mutex.destroy();
	*self = { };
}

// Coordinator reservation: allocate every page needed by the next bounded
// rewrite before it mutates connectivity. Failure may retain spare capacity,
// but never publishes a slot or changes a generation.
fn bool StableSlotArena.try_reserve(&self, usz pushes)
{
	if (!self.allocator) return false;
	lock_arena(self);
	defer unlock_arena(self);
	return try_reserve_unlocked(self, pushes);
}

fn bool try_reserve_unlocked(StableSlotArena* self, usz pushes) @private
{
	usz appended = pushes > self.free_count ? pushes - self.free_count : 0;
	if (self.next_id > (SlotId)sz::max
		|| appended > (usz)sz::max - (usz)self.next_id) return false;
	usz final_id = (usz)self.next_id + appended;
	usz required = final_id / STABLE_SLOT_PAGE_CAPACITY;
	if (final_id % STABLE_SLOT_PAGE_CAPACITY) required++;
	if (required > (usz)sz::max / (usz)StableSlotPage*::size) return false;
	SlotId free_id = self.free_head;
	usz remaining = pushes < self.free_count ? pushes : self.free_count;
	while (remaining)
	{
		remaining--;
		StableSlot* slot = slot_unlocked(self, free_id);
		if (!slot || slot.state != SLOT_STATE_FREE
			|| slot.generation == ulong::max) return false;
		free_id = slot.next_free;
	}
	if (required > (usz)self.pages.capacity)
	{
		StableSlotPage**? pending_entries = (StableSlotPage**)alloc::realloc_try(
			self.allocator, self.pages.entries,
			(sz)required * StableSlotPage*::size);
		if (catch pending_entries) { return false; }
		StableSlotPage** entries = pending_entries;
		self.pages.entries = entries;
		self.pages.capacity = (sz)required;
	}
	while ((usz)self.pages.size < required)
	{
		StableSlotPage*? pending_page = alloc::new_aligned(self.allocator, StableSlotPage);
		if (catch pending_page) { return false; }
		StableSlotPage* page = pending_page;
		self.pages.entries[self.pages.size++] = page;
	}
	return true;
}

// Enable a bounded reservation ledger for one execution identity. This is
// opt-in heap state; ordinary arenas pay no fixed ledger overhead.
fn bool StableSlotArena.reservation_ledger_init(
	&self, ulong execution_identity, usz capacity, usz metadata_budget_bytes
)
{
	assert(self.allocator != null, "stable slot arena is not initialized");
	if (!execution_identity || !capacity || capacity > (usz)sz::max) return false;
	if (capacity > (usz::max - (usz)StableSlotReservationLedger::size)
		/ (usz)StableSlotReservationEntry::size) return false;
	usz metadata_bytes = (usz)StableSlotReservationLedger::size
		+ capacity * (usz)StableSlotReservationEntry::size;
	if (metadata_bytes > metadata_budget_bytes) return false;
	lock_arena(self);
	defer unlock_arena(self);
	if (self.reservation_ledger != null) return false;
	StableSlotReservationLedger*? pending_ledger =
		alloc::new_aligned(self.allocator, StableSlotReservationLedger);
	if (catch pending_ledger) return false;
	StableSlotReservationEntry[]? pending_entries =
		alloc::new_array_try(self.allocator, StableSlotReservationEntry, (sz)capacity);
	if (catch pending_entries)
	{
		alloc::free_aligned(self.allocator, pending_ledger);
		return false;
	}
	ulong ledger_identity = stable_slot_unique_identity();
	if (!ledger_identity)
	{
		alloc::free(self.allocator, pending_entries);
		alloc::free_aligned(self.allocator, pending_ledger);
		return false;
	}
	StableSlotReservationLedger* ledger = pending_ledger;
	ledger.allocator = self.allocator;
	ledger.arena_identity = self.identity;
	ledger.ledger_identity = ledger_identity;
	ledger.execution_identity = execution_identity;
	ledger.next_token = 1;
	ledger.exhausted = false;
	ledger.metadata_bytes = metadata_bytes;
	ledger.entries = pending_entries;
	for (usz index = 0; index < (usz)ledger.entries.len; index++)
	{
		ledger.entries[index] = {
			.active = false,
			.revoked = true,
			.token = 0,
			.stash_head = INVALID_SLOT_ID,
			.stash_tail = INVALID_SLOT_ID,
			.remaining = 0,
		};
	}
	self.reservation_ledger = ledger;
	return true;
}

fn bool StableSlotArena.reservation_ledger_free(&self)
{
	assert(self.allocator != null, "stable slot arena is not initialized");
	lock_arena(self);
	defer unlock_arena(self);
	StableSlotReservationLedger* ledger = self.reservation_ledger;
	if (!ledger) return true;
	if (ledger.exhausted) { /* revoked entries may still be released */ }
	foreach (entry : ledger.entries) if (entry.active) return false;
	assert(self.reserved_count == 0,
		"stable slot reservation ledger has detached FREE backing");
	alloc::free(self.allocator, ledger.entries);
	alloc::free_aligned(self.allocator, ledger);
	self.reservation_ledger = null;
	return true;
}

fn bool reservation_handle_valid(
	StableSlotArena* arena, StableSlotReservation* reservation
) @private
{
	if (!arena || !reservation || !reservation.arena || !reservation.ledger) return false;
	if (reservation.arena != arena || reservation.arena_identity != arena.identity) return false;
	StableSlotReservationLedger* ledger = arena.reservation_ledger;
	if (!ledger || reservation.ledger != ledger
		|| ledger.arena_identity != arena.identity
		|| reservation.ledger_identity != ledger.ledger_identity
		|| reservation.execution_identity != ledger.execution_identity) return false;
	if (reservation.entry >= (usz)ledger.entries.len) return false;
	StableSlotReservationEntry* entry = &ledger.entries[reservation.entry];
	return entry.active && !entry.revoked
		&& entry.token != 0 && entry.token == reservation.token;
}

fn void append_reservation_stash_unlocked(
	StableSlotArena* arena, StableSlotReservationEntry* entry, SlotId id
) @private
{
	StableSlot* slot = slot_unlocked(arena, id);
	assert(slot != null && slot.state == SLOT_STATE_FREE,
		"stable slot reservation stash entry is invalid");
	slot.next_free = INVALID_SLOT_ID;
	if (entry.stash_head == INVALID_SLOT_ID) { entry.stash_head = id; }
	else { slot_unlocked(arena, entry.stash_tail).next_free = id; }
	entry.stash_tail = id;
	entry.remaining++;
}
fn void return_reservation_stash_unlocked(
	StableSlotArena* arena, StableSlotReservationEntry* entry
) @private
{
	if (entry.stash_head == INVALID_SLOT_ID) return;
	StableSlot* tail = slot_unlocked(arena, entry.stash_tail);
	assert(tail != null && tail.state == SLOT_STATE_FREE,
		"stable slot reservation stash tail is invalid");
	tail.next_free = arena.free_head;
	arena.free_head = entry.stash_head;
	arena.free_count += entry.remaining;
	assert(arena.reserved_count >= entry.remaining,
		"stable slot reservation count underflow");
	arena.reserved_count -= entry.remaining;
	entry.stash_head = INVALID_SLOT_ID;
	entry.stash_tail = INVALID_SLOT_ID;
	entry.remaining = 0;
}

fn bool StableSlotArena.reserve(
	&self, ulong execution_identity, usz pushes, StableSlotReservation* out
)
{
	assert(self.allocator != null, "stable slot arena is not initialized");
	if (!out || !pushes) return false;
	if (out.arena || out.ledger || out.token) return false;
	*out = { };
	lock_arena(self);
	defer unlock_arena(self);
	StableSlotReservationLedger* ledger = self.reservation_ledger;
	if (!ledger || !execution_identity
		|| ledger.execution_identity != execution_identity
		|| ledger.exhausted) return false;
	usz entry_index = usz::max;
	foreach (index, entry : ledger.entries)
	{
		if (!entry.active) { entry_index = (usz)index; break; }
	}
	if (entry_index == usz::max) return false;
	ulong token = ledger.next_token;
	if (!token || token == ulong::max) { ledger.exhausted = true; return false; }
	if (!try_reserve_unlocked(self, pushes)) return false;
	StableSlotReservationEntry* entry = &ledger.entries[(sz)entry_index];
	usz reuse = pushes < self.free_count ? pushes : self.free_count;
	for (usz index = 0; index < reuse; index++)
	{
		SlotId id = self.free_head;
		StableSlot* slot = slot_unlocked(self, id);
		assert(slot != null && slot.state == SLOT_STATE_FREE
			&& slot.generation < ulong::max,
			"stable slot free list is corrupt");
		self.free_head = slot.next_free;
		self.free_count--;
		append_reservation_stash_unlocked(self, entry, id);
	}
	for (usz index = reuse; index < pushes; index++)
	{
		assert(self.next_id < INVALID_SLOT_ID, "stable slot ID space exhausted");
		SlotId id = self.next_id;
		usz page_index = (usz)id / STABLE_SLOT_PAGE_CAPACITY;
		StableSlot* slot = slot_unlocked(self, id);
		if (!slot)
		{
			usz slot_index = (usz)id % STABLE_SLOT_PAGE_CAPACITY;
			slot = &self.pages[(sz)page_index].slots[slot_index];
		}
		self.next_id++;
		slot.value = { };
		slot.generation = 0;
		slot.state = SLOT_STATE_FREE;
		append_reservation_stash_unlocked(self, entry, id);
	}
	entry.active = true;
	entry.revoked = false;
	entry.token = token;
	ledger.next_token++;
	if (ledger.next_token == 0) ledger.exhausted = true;
	assert(self.reserved_count <= usz::max - pushes,
		"stable slot reservation count overflow");
	self.reserved_count += pushes;
	*out = {
		.arena = self,
		.ledger = ledger,
		.arena_identity = self.identity,
		.ledger_identity = ledger.ledger_identity,
		.execution_identity = execution_identity,
		.entry = entry_index,
		.token = token,
	};
	return true;
}
fn bool StableSlotArena.spend_reservation(
	&self, StableSlotReservation* reservation, Type value, SlotRef* out
)
{
	assert(self.allocator != null, "stable slot arena is not initialized");
	if (!out) return false;
	*out = { };
	lock_arena(self);
	defer unlock_arena(self);
	if (!reservation_handle_valid(self, reservation)) return false;
	StableSlotReservationEntry* entry =
		&self.reservation_ledger.entries[(sz)reservation.entry];
	if (!entry.remaining || entry.stash_head == INVALID_SLOT_ID) return false;
	SlotId id = entry.stash_head;
	StableSlot* slot = slot_unlocked(self, id);
	if (!slot || slot.state != SLOT_STATE_FREE || slot.generation == ulong::max) return false;
	entry.stash_head = slot.next_free;
	if (entry.stash_head == INVALID_SLOT_ID) entry.stash_tail = INVALID_SLOT_ID;
	entry.remaining--;
	assert(self.reserved_count > 0, "stable slot reservation count underflow");
	self.reserved_count--;
	slot.generation++;
	slot.value = value;
	slot.next_free = INVALID_SLOT_ID;
	slot.state = SLOT_STATE_LIVE;
	self.live_count++;
	*out = { .id = id, .generation = slot.generation };
	return true;
}

fn bool StableSlotArena.release_reservation(&self, StableSlotReservation* reservation)
{
	assert(self.allocator != null, "stable slot arena is not initialized");
	lock_arena(self);
	defer unlock_arena(self);
	if (!reservation_handle_valid(self, reservation)) return false;
	StableSlotReservationEntry* entry =
		&self.reservation_ledger.entries[(sz)reservation.entry];
	return_reservation_stash_unlocked(self, entry);
	entry.active = false;
	entry.revoked = true;
	entry.token = 0;
	*reservation = { };
	return true;
}

fn SlotRef StableSlotArena.push(&self, Type value)
{
	assert(self.allocator != null, "stable slot arena is not initialized");
	lock_arena(self);
	defer unlock_arena(self);

	SlotId id;
	StableSlot* slot;
	assert((self.free_head == INVALID_SLOT_ID) == (self.free_count == 0),
		"stable slot arena free-list metadata is inconsistent");
	if (self.free_head != INVALID_SLOT_ID)
	{
		id = self.free_head;
		slot = slot_unlocked(self, id);
		assert(slot != null && slot.state == SLOT_STATE_FREE,
			"stable slot arena free list is corrupt");
		assert(self.free_count > 0,
			"stable slot arena free count is corrupt");
		self.free_count--;
		self.free_head = slot.next_free;
		assert(slot.generation < ulong::max,
			"stable slot generation exhausted");
		slot.generation++;
	}
	else
	{
		assert(self.next_id < INVALID_SLOT_ID, "stable slot ID space exhausted");
		id = self.next_id;
		usz page_index = (usz)id / STABLE_SLOT_PAGE_CAPACITY;
		if (page_index == (usz)self.pages.size) allocate_page_unlocked(self);
		slot = slot_unlocked(self, id);
		// slot_unlocked excludes next_id until it is published.
		if (!slot)
		{
			usz slot_index = (usz)id % STABLE_SLOT_PAGE_CAPACITY;
			slot = &self.pages[(sz)page_index].slots[slot_index];
		}
		self.next_id++;
		slot.generation = 1;
	}

	slot.value = value;
	slot.next_free = INVALID_SLOT_ID;
	slot.state = SLOT_STATE_LIVE;
	self.live_count++;
	return { .id = id, .generation = slot.generation };
}

// Worker-safe membership: both generation and active lifecycle state must match.
fn bool StableSlotArena.contains_ref(&self, SlotRef reference) @inline
{
	assert(self.allocator != null, "stable slot arena is not initialized");
	lock_arena(self);
	defer unlock_arena(self);
	StableSlot* slot = slot_unlocked(self, reference.id);
	return slot != null
		&& slot.generation == reference.generation
		&& slot_state_is_active(slot.state);
}

// Coordinator-only migration path. It intentionally does not protect against a
// stale ID being reused; worker code must use contains_ref().
fn bool StableSlotArena.contains_id(&self, SlotId id)
{
	assert(self.allocator != null, "stable slot arena is not initialized");
	lock_arena(self);
	defer unlock_arena(self);
	StableSlot* slot = slot_unlocked(self, id);
	return slot != null && slot_state_is_active(slot.state);
}

fn Type StableSlotArena.get(&self, SlotRef reference)
{
	assert(self.allocator != null, "stable slot arena is not initialized");
	lock_arena(self);
	defer unlock_arena(self);
	StableSlot* slot = slot_unlocked(self, reference.id);
	assert(slot != null
		&& slot.generation == reference.generation
		&& slot_state_is_active(slot.state),
		"cannot access an invalid stable slot reference");
	return slot.value;
}

// The returned address never moves. A worker that retains it across calls must
// hold the corresponding claim until it is done with the value.
fn Type* StableSlotArena.get_ref(&self, SlotRef reference) @inline
{
	assert(self.allocator != null, "stable slot arena is not initialized");
	lock_arena(self);
	defer unlock_arena(self);
	StableSlot* slot = slot_unlocked(self, reference.id);
	assert(slot != null
		&& slot.generation == reference.generation
		&& slot_state_is_active(slot.state),
		"cannot access an invalid stable slot reference");
	return &slot.value;
}

// Nullable lookup retains the same active-generation check and pointer lifetime
// as get_ref: retained worker pointers still require the corresponding claim.
fn Type* StableSlotArena.find_ref(&self, SlotRef reference) @inline
{
	assert(self.allocator != null, "stable slot arena is not initialized");
	lock_arena(self);
	defer unlock_arena(self);
	StableSlot* slot = slot_unlocked(self, reference.id);
	if (!slot || slot.generation != reference.generation
		|| !slot_state_is_active(slot.state)) return null;
	return &slot.value;
}

// Coordinator-only migration path. Unlike get_ref(), this accepts a retired
// slot so its value can be cleaned up before erase(). It must not be used by
// workers because it cannot detect an ID that was freed and reused.
fn Type* StableSlotArena.get_ref_id(&self, SlotId id)
{
	assert(self.allocator != null, "stable slot arena is not initialized");
	lock_arena(self);
	defer unlock_arena(self);
	StableSlot* slot = slot_unlocked(self, id);
	assert(slot != null && slot.state != SLOT_STATE_FREE,
		"cannot access an unallocated stable slot ID");
	return &slot.value;
}

fn SlotRef StableSlotArena.generation_ref(&self, SlotId id)
{
	assert(self.allocator != null, "stable slot arena is not initialized");
	lock_arena(self);
	defer unlock_arena(self);
	StableSlot* slot = slot_unlocked(self, id);
	assert(slot != null && slot_state_is_active(slot.state),
		"cannot create a reference for an inactive stable slot ID");
	return { .id = id, .generation = slot.generation };
}

fn bool StableSlotArena.claim(&self, SlotRef reference)
{
	assert(self.allocator != null, "stable slot arena is not initialized");
	lock_arena(self);
	defer unlock_arena(self);
	StableSlot* slot = slot_unlocked(self, reference.id);
	if (!slot
		|| slot.generation != reference.generation
		|| slot.state != SLOT_STATE_LIVE) return false;
	slot.state = SLOT_STATE_CLAIMED;
	return true;
}

fn bool StableSlotArena.release_claim(&self, SlotRef reference)
{
	assert(self.allocator != null, "stable slot arena is not initialized");
	lock_arena(self);
	defer unlock_arena(self);
	StableSlot* slot = slot_unlocked(self, reference.id);
	if (!slot
		|| slot.generation != reference.generation
		|| slot.state != SLOT_STATE_CLAIMED) return false;
	slot.state = SLOT_STATE_LIVE;
	return true;
}

fn bool StableSlotArena.retire_claimed(&self, SlotRef reference)
{
	assert(self.allocator != null, "stable slot arena is not initialized");
	lock_arena(self);
	defer unlock_arena(self);
	StableSlot* slot = slot_unlocked(self, reference.id);
	if (!slot
		|| slot.generation != reference.generation
		|| slot.state != SLOT_STATE_CLAIMED) return false;
	slot.state = SLOT_STATE_RETIRED;
	assert(self.live_count > 0, "stable slot arena length underflow");
	self.live_count--;
	return true;
}

// Coordinator-only removal. A claimed slot cannot be stolen from its owner.
// Erasing a retired slot publishes it to the free list; erasing a live slot is
// also allowed when the coordinator has established global quiescence.
fn bool StableSlotArena.erase(&self, SlotRef reference)
{
	assert(self.allocator != null, "stable slot arena is not initialized");
	lock_arena(self);
	defer unlock_arena(self);
	StableSlot* slot = slot_unlocked(self, reference.id);
	if (!slot
		|| slot.generation != reference.generation
		|| slot.state == SLOT_STATE_FREE
		|| slot.state == SLOT_STATE_CLAIMED) return false;

	assert(self.free_count < usz::max,
		"stable slot arena free count overflow");
	if (slot.state == SLOT_STATE_LIVE)
	{
		assert(self.live_count > 0, "stable slot arena length underflow");
		self.live_count--;
	}
	slot.value = { };
	slot.state = SLOT_STATE_FREE;
	slot.next_free = self.free_head;
	self.free_count++;
	self.free_head = reference.id;
	return true;
}

fn usz StableSlotArena.len(&self) @operator(len)
{
	assert(self.allocator != null, "stable slot arena is not initialized");
	lock_arena(self);
	defer unlock_arena(self);
	return self.live_count;
}

fn usz StableSlotArena.free_slots(&self)
{
	assert(self.allocator != null, "stable slot arena is not initialized");
	lock_arena(self);
	defer unlock_arena(self);
	assert((self.free_head == INVALID_SLOT_ID) == (self.free_count == 0),
		"stable slot arena free-list metadata is inconsistent");
	return self.free_count;
}

fn bool StableSlotArena.is_empty(&self)
{
	assert(self.allocator != null, "stable slot arena is not initialized");
	lock_arena(self);
	defer unlock_arena(self);
	return self.live_count == 0;
}

// The callback receives (SlotRef, Type*) for every active slot while the arena
// mutex is held. It must not call arena methods, and it must not retain the
// pointer across retirement. Callers inspecting claimed values must separately
// ensure the claim owner is quiescent.
macro void StableSlotArena.each_snapshot(&self, callback)
{
	assert(self.allocator != null, "stable slot arena is not initialized");
	lock_arena(self);
	defer unlock_arena(self);
	for (SlotId id = 0; id < self.next_id; id++)
	{
		StableSlot* slot = slot_unlocked(self, id);
		if (!slot_state_is_active(slot.state)) continue;
		SlotRef reference = { .id = id, .generation = slot.generation };
		callback(reference, &slot.value);
	}
}

fn StableSlotLifecycle StableSlotArena.lifecycle(&self)
{
	assert(self.allocator != null, "stable slot arena is not initialized");
	lock_arena(self);
	defer unlock_arena(self);

	assert(self.pages.size >= 0 && self.pages.capacity >= self.pages.size,
		"stable slot arena page directory metadata is invalid");
	usz allocated_pages = (usz)self.pages.size;
	usz page_pointer_capacity = (usz)self.pages.capacity;
	assert(self.next_id <= (SlotId)usz::max,
		"stable slot arena ID high-water mark exceeds lifecycle counter width");
	usz high_water = (usz)self.next_id;
	usz used_pages = high_water / STABLE_SLOT_PAGE_CAPACITY;
	if (high_water % STABLE_SLOT_PAGE_CAPACITY) used_pages++;
	assert(used_pages <= allocated_pages,
		"stable slot arena high-water mark exceeds allocated pages");
	assert(allocated_pages <= usz::max / STABLE_SLOT_PAGE_CAPACITY,
		"stable slot arena capacity unit accounting overflow");
	usz capacity_units = allocated_pages * STABLE_SLOT_PAGE_CAPACITY;
	assert(high_water <= capacity_units,
		"stable slot arena high-water exceeds capacity units");

	usz live = 0;
	usz claimed = 0;
	usz retired = 0;
	usz free = 0;
	for (SlotId id = 0; id < self.next_id; id++)
	{
		StableSlot* slot = slot_unlocked(self, id);
		assert(slot != null, "stable slot arena lifecycle found a missing slot");
		switch (slot.state)
		{
		case SLOT_STATE_LIVE:
			assert(live < usz::max, "stable slot arena live count overflow");
			live++;
			break;
		case SLOT_STATE_CLAIMED:
			assert(live < usz::max && claimed < usz::max,
				"stable slot arena claimed count overflow");
			live++;
			claimed++;
			break;
		case SLOT_STATE_RETIRED:
			assert(retired < usz::max,
				"stable slot arena retired count overflow");
			retired++;
			break;
		case SLOT_STATE_FREE:
			assert(free < usz::max, "stable slot arena free count overflow");
			free++;
			break;
		default:
			unreachable("stable slot arena lifecycle found an invalid slot state");
		}
	}
	usz reserved = self.reserved_count;
	assert(free >= reserved,
		"stable slot arena reserved FREE count exceeds FREE states");
	free -= reserved;
	assert(high_water == live + retired + free + reserved,
		"stable slot arena lifecycle state accounting is not conserved");
	usz reservation_ledger_bytes = 0;
	if (self.reservation_ledger)
	{
		usz entries = (usz)self.reservation_ledger.entries.len;
		assert(entries <= (usz::max - (usz)StableSlotReservationLedger::size)
			/ (usz)StableSlotReservationEntry::size,
			"stable slot reservation metadata accounting overflow");
		reservation_ledger_bytes = (usz)StableSlotReservationLedger::size
			+ entries * (usz)StableSlotReservationEntry::size;
		assert(reservation_ledger_bytes == self.reservation_ledger.metadata_bytes,
			"stable slot reservation metadata accounting mismatch");
	}

	usz page_bytes = 0;
	if (allocated_pages)
	{
		assert(allocated_pages <= usz::max / (usz)StableSlotPage::size,
			"stable slot arena page byte accounting overflow");
		page_bytes = allocated_pages * (usz)StableSlotPage::size;
	}
	usz directory_bytes = 0;
	if (page_pointer_capacity)
	{
		assert(page_pointer_capacity <= usz::max / (usz)StableSlotPage*::size,
			"stable slot arena page directory byte accounting overflow");
		directory_bytes = page_pointer_capacity * (usz)StableSlotPage*::size;
	}
	assert(page_bytes <= usz::max - directory_bytes,
		"stable slot arena retained byte accounting overflow");
	return {
		.live = live,
		.arena_inline_bytes = STABLE_SLOT_ARENA_INLINE_METADATA_BYTES,
		.claimed = claimed,
		.retired = retired,
		.free = free,
		.reserved = reserved,
		.reservation_ledger_bytes = reservation_ledger_bytes,
		.allocated_pages = allocated_pages,
		.used_pages = used_pages,
		.spare_pages = allocated_pages - used_pages,
		.unused_capacity_units = capacity_units - high_water,
		.page_pointer_capacity = page_pointer_capacity,
		.retained_bytes = page_bytes + directory_bytes,
	};
}
