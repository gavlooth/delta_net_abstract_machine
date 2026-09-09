module delta_net_abstract_machine::stable_slot_arena;
import std::atomic::types;
Atomic{ulong} stable_slot_service_identity @private;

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
	return stable_slot_unique_identity_from(&stable_slot_service_identity);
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

struct StableSlotReservationRecord
{
	bool active;
	ulong generation;
	StableSlotArena* arena;
	ulong arena_identity;
	ulong next_token;
	bool exhausted;
	usz metadata_bytes;
	StableSlotReservationEntry[] entries;
}

struct StableSlotReservationService
{
	Allocator allocator;
	ulong execution_identity;
	ulong service_identity;
	usz metadata_budget_bytes;
	usz metadata_bytes;
	bool live;
	StableSlotReservationRecord[] records;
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
	usz claimed;
	usz retired;
	usz free;
	usz allocated_pages;
	usz used_pages;
	usz spare_pages;
	usz unused_capacity_units;
	usz page_pointer_capacity;
	usz retained_bytes;
}

struct StableSlotReservationBinding
{
	StableSlotReservationService* service;
	StableSlotArena* arena;
	usz record;
	ulong generation;
	ulong arena_identity;
}

struct StableSlotReservation
{
	StableSlotReservationService* service;
	StableSlotArena* arena;
	usz record;
	ulong generation;
	ulong arena_identity;
	usz entry;
	ulong token;
}

// The owning thread keeps the actual mutex locked for an exclusive coordinator
// phase. Other threads still take the ordinary mutex path; no shared bypass
// flag can accidentally grant them unsynchronized slot access.
tlocal StableSlotArena* coordinator_arena @private;
tlocal bool coordinator_observation_blocked @private;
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

fn void StableSlotArena.begin_observation_block(&self)
{
	assert(self.has_coordinator(),
		"stable slot observation block requires coordinator lease");
	assert(!coordinator_observation_blocked,
		"stable slot observation block cannot nest");
	coordinator_observation_blocked = true;
}

fn void StableSlotArena.end_observation_block(&self)
{
	assert(self.has_coordinator(),
		"stable slot observation block requires coordinator lease");
	assert(coordinator_observation_blocked,
		"stable slot observation block is not active");
	coordinator_observation_blocked = false;
}

fn bool StableSlotArena.begin_observation_lease(&self, bool* owned)
{
	if (!owned) return false;
	*owned = false;
	if (self.has_coordinator()) return !coordinator_observation_blocked;
	self.begin_coordinator();
	*owned = true;
	return true;
}

fn void StableSlotArena.end_observation_lease(&self, bool owned)
{
	if (owned) self.end_coordinator();
}

fn bool StableSlotArena.observation_allowed(&self) @inline
{
	lock_arena(self);
	defer unlock_arena(self);
	return !coordinator_observation_blocked;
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
	*self = {
		.allocator = allocator,
		.free_head = INVALID_SLOT_ID,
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


// free() requires all users of the arena to have quiesced. The owning
// reservation service must unbind before calling free().
fn void StableSlotArena.free(&self)
{
	if (!self.allocator) return;

	lock_arena(self);
	Allocator allocator = self.allocator;
	foreach (page : self.pages)
	{
		alloc::free_aligned(allocator, page);
	}
	self.pages.free();
	self.next_id = 0;
	self.free_count = 0;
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

// Predicts the retained arena bytes that a bounded coordinator reservation may
// add. It does not mutate the arena; callers can charge the delta globally
// before invoking try_reserve or a typed slot reservation.
fn usz StableSlotArena.additional_retained_bytes(&self, usz pushes)
{
	if (!self.allocator) return usz::max;
	lock_arena(self);
	defer unlock_arena(self);
	usz appended = pushes > self.free_count ? pushes - self.free_count : 0;
	if (self.next_id > (SlotId)sz::max || appended > usz::max - (usz)self.next_id) return usz::max;
	usz final_id = (usz)self.next_id + appended;
	usz required = final_id / STABLE_SLOT_PAGE_CAPACITY;
	if (final_id % STABLE_SLOT_PAGE_CAPACITY) required++;
	if (required > usz::max / (usz)StableSlotPage::size) return usz::max;
	usz page_delta = required > (usz)self.pages.size
		? (required - (usz)self.pages.size) * (usz)StableSlotPage::size : 0;
	usz pointer_delta = 0;
	if (required > (usz)self.pages.capacity)
	{
		usz pointer_count = required - (usz)self.pages.capacity;
		if (pointer_count > usz::max / (usz)StableSlotPage*::size) return usz::max;
		pointer_delta = pointer_count * (usz)StableSlotPage*::size;
	}
	if (page_delta > usz::max - pointer_delta) return usz::max;
	return page_delta + pointer_delta;
}

fn bool StableSlotReservationService.init(
	&self, Allocator allocator = mem, usz record_capacity = 4,
	usz metadata_budget_bytes = usz::max
)
{
	if (self.live || !allocator || !record_capacity) return false;
	if (record_capacity > (usz)sz::max / (usz)StableSlotReservationRecord::size)
	{
		return false;
	}
	usz table_bytes = record_capacity * (usz)StableSlotReservationRecord::size;
	if (table_bytes > metadata_budget_bytes) return false;
	StableSlotReservationRecord[]? pending =
		alloc::new_array_try(allocator, StableSlotReservationRecord, (sz)record_capacity);
	if (catch pending) return false;
	ulong service_identity = stable_slot_unique_identity();
	if (!service_identity)
	{
		alloc::free(allocator, pending);
		return false;
	}
	StableSlotReservationRecord[] records = pending;
	for (usz index = 0; index < (usz)records.len; index++)
	{
		records[index] = { .generation = 1 };
	}
	*self = {
		.allocator = allocator,
		.execution_identity = service_identity,
		.service_identity = service_identity,
		.metadata_budget_bytes = metadata_budget_bytes,
		.metadata_bytes = table_bytes,
		.live = true,
		.records = records,
	};
	return true;
}

fn void StableSlotReservationService.free(&self)
{
	if (!self.live) return;
	foreach (record : self.records)
	{
		assert(!record.active, "reservation service freed with active binding");
		assert(record.entries.len == 0,
			"reservation service freed with live sidecar metadata");
	}
	alloc::free(self.allocator, self.records);
	*self = { };
}

fn bool StableSlotReservationService.bind_arena(
	&self, StableSlotArena* arena, usz capacity,
	usz metadata_budget_bytes, StableSlotReservationBinding* out
)
{
	if (!self.live || !arena || !arena.allocator || !capacity || !out) return false;
	if (out.service || out.arena) return false;
	if (capacity > (usz)sz::max / (usz)StableSlotReservationEntry::size) return false;
	usz ledger_bytes = capacity * (usz)StableSlotReservationEntry::size;
	if (ledger_bytes > metadata_budget_bytes
		|| ledger_bytes > self.metadata_budget_bytes
		|| self.metadata_bytes > self.metadata_budget_bytes - ledger_bytes) return false;
	usz record_index = usz::max;
	foreach (index, record : self.records)
	{
		if (!record.active)
		{
			if (record.generation == ulong::max) continue;
			record_index = (usz)index;
			break;
		}
	}
	if (record_index == usz::max) return false;
	StableSlotReservationEntry[]? pending =
		alloc::new_array_try(self.allocator, StableSlotReservationEntry, (sz)capacity);
	if (catch pending) return false;
	ulong arena_identity = stable_slot_unique_identity();
	if (!arena_identity)
	{
		alloc::free(self.allocator, pending);
		return false;
	}
	StableSlotReservationRecord* record = &self.records[(sz)record_index];
	record.active = true;
	record.arena = arena;
	record.arena_identity = arena_identity;
	record.next_token = 1;
	record.exhausted = false;
	record.metadata_bytes = ledger_bytes;
	record.entries = pending;
	for (usz index = 0; index < (usz)record.entries.len; index++)
	{
		record.entries[index] = {
			.active = false,
			.revoked = true,
			.token = 0,
			.stash_head = INVALID_SLOT_ID,
			.stash_tail = INVALID_SLOT_ID,
			.remaining = 0,
		};
	}
	self.metadata_bytes += ledger_bytes;
	*out = {
		.service = self,
		.arena = arena,
		.record = record_index,
		.generation = record.generation,
		.arena_identity = arena_identity,
	};
	return true;
}

fn bool reservation_binding_valid(
	StableSlotReservationService* authority,
	StableSlotReservationBinding* binding,
	StableSlotReservationRecord** out_record
) @private
{
	if (!authority || !authority.live || !binding
		|| binding.service != authority || !binding.arena) return false;
	if (binding.record >= (usz)authority.records.len) return false;
	StableSlotReservationRecord* record = &authority.records[(sz)binding.record];
	if (!record.active || record.generation != binding.generation
		|| record.arena != binding.arena
		|| record.arena_identity != binding.arena_identity) return false;
	if (out_record) *out_record = record;
	return true;
}

// Unbind is an execution-owner teardown operation under the existing
// all-users-quiesced precondition; reservation operations cannot run during it.
fn bool StableSlotReservationService.unbind_arena(
	&self, StableSlotReservationBinding* binding
)
{
	StableSlotReservationRecord* record;
	if (!reservation_binding_valid(self, binding, &record)) return false;
	foreach (entry : record.entries)
	{
		if (entry.active || entry.remaining) return false;
	}
	alloc::free(self.allocator, record.entries);
	record.entries = {};
	record.active = false;
	record.arena = null;
	record.arena_identity = 0;
	record.next_token = 0;
	record.exhausted = true;
	assert(self.metadata_bytes >= record.metadata_bytes,
		"reservation service metadata accounting underflow");
	self.metadata_bytes -= record.metadata_bytes;
	record.metadata_bytes = 0;
	assert(record.generation < ulong::max,
		"reservation service binding generation exhausted");
	record.generation++;
	*binding = { };
	return true;
}

fn bool reservation_handle_valid(
	StableSlotReservationService* authority,
	StableSlotReservationBinding* binding,
	StableSlotReservation* reservation,
	StableSlotReservationRecord** out_record
) @private
{
	if (!authority || !authority.live || !binding
		|| binding.service != authority
		|| !reservation || !reservation.service || !reservation.arena) return false;
	if (reservation.service != authority
		|| reservation.arena != binding.arena
		|| reservation.record != binding.record
		|| reservation.generation != binding.generation
		|| reservation.arena_identity != binding.arena_identity) return false;
	StableSlotReservationRecord* record;
	if (!reservation_binding_valid(authority, binding, &record)) return false;
	if (reservation.entry >= (usz)record.entries.len) return false;
	StableSlotReservationEntry* entry = &record.entries[(sz)reservation.entry];
	if (!entry.active || entry.revoked || !entry.token
		|| entry.token != reservation.token) return false;
	if (out_record) *out_record = record;
	return true;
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
	entry.stash_head = INVALID_SLOT_ID;
	entry.stash_tail = INVALID_SLOT_ID;
	entry.remaining = 0;
}

fn bool StableSlotReservationService.reserve(
	&self, StableSlotReservationBinding* binding, usz pushes,
	StableSlotReservation* out
)
{
	if (!self.live || !out || !pushes) return false;
	if (out.service || out.arena || out.token) return false;
	StableSlotReservationRecord* record;
	if (!reservation_binding_valid(self, binding, &record)) return false;
	*out = { };
	StableSlotArena* arena = binding.arena;
	lock_arena(arena);
	defer unlock_arena(arena);
	if (record.exhausted) return false;
	usz entry_index = usz::max;
	foreach (index, entry : record.entries)
	{
		if (!entry.active) { entry_index = (usz)index; break; }
	}
	if (entry_index == usz::max) return false;
	ulong token = record.next_token;
	if (!token || token == ulong::max)
	{
		record.exhausted = true;
		return false;
	}
	if (!try_reserve_unlocked(arena, pushes)) return false;
	StableSlotReservationEntry* entry = &record.entries[(sz)entry_index];
	usz reuse = pushes < arena.free_count ? pushes : arena.free_count;
	for (usz index = 0; index < reuse; index++)
	{
		SlotId id = arena.free_head;
		StableSlot* slot = slot_unlocked(arena, id);
		assert(slot != null && slot.state == SLOT_STATE_FREE
			&& slot.generation < ulong::max,
			"stable slot free list is corrupt");
		arena.free_head = slot.next_free;
		arena.free_count--;
		append_reservation_stash_unlocked(arena, entry, id);
	}
	for (usz index = reuse; index < pushes; index++)
	{
		assert(arena.next_id < INVALID_SLOT_ID, "stable slot ID space exhausted");
		SlotId id = arena.next_id;
		usz page_index = (usz)id / STABLE_SLOT_PAGE_CAPACITY;
		StableSlot* slot = slot_unlocked(arena, id);
		if (!slot)
		{
			usz slot_index = (usz)id % STABLE_SLOT_PAGE_CAPACITY;
			slot = &arena.pages[(sz)page_index].slots[slot_index];
		}
		arena.next_id++;
		slot.value = { };
		slot.generation = 0;
		slot.state = SLOT_STATE_FREE;
		append_reservation_stash_unlocked(arena, entry, id);
	}
	entry.active = true;
	entry.revoked = false;
	entry.token = token;
	record.next_token++;
	if (record.next_token == 0) record.exhausted = true;
	*out = {
		.service = self,
		.arena = arena,
		.record = binding.record,
		.generation = binding.generation,
		.arena_identity = binding.arena_identity,
		.entry = entry_index,
		.token = token,
	};
	return true;
}

fn bool StableSlotReservationService.spend(
	&self, StableSlotReservationBinding* binding,
	StableSlotReservation* reservation, Type value, SlotRef* out
)
{
	if (!self.live || !out || out.id || out.generation) return false;
	StableSlotReservationRecord* record;
	StableSlotArena* arena = binding ? binding.arena : null;
	if (!reservation_handle_valid(self, binding, reservation, &record)) return false;
	*out = { };
	lock_arena(arena);
	defer unlock_arena(arena);
	StableSlotReservationEntry* entry = &record.entries[(sz)reservation.entry];
	if (!entry.remaining || entry.stash_head == INVALID_SLOT_ID) return false;
	SlotId id = entry.stash_head;
	StableSlot* slot = slot_unlocked(arena, id);
	if (!slot || slot.state != SLOT_STATE_FREE || slot.generation == ulong::max) return false;
	entry.stash_head = slot.next_free;
	if (entry.stash_head == INVALID_SLOT_ID) entry.stash_tail = INVALID_SLOT_ID;
	entry.remaining--;
	slot.generation++;
	slot.value = value;
	slot.next_free = INVALID_SLOT_ID;
	slot.state = SLOT_STATE_LIVE;
	arena.live_count++;
	*out = { .id = id, .generation = slot.generation };
	return true;
}

fn bool StableSlotReservationService.release(
	&self, StableSlotReservationBinding* binding,
	StableSlotReservation* reservation
)
{
	if (!self.live) return false;
	StableSlotReservationRecord* record;
	if (!reservation_handle_valid(self, binding, reservation, &record)) return false;
	lock_arena(binding.arena);
	defer unlock_arena(binding.arena);
	StableSlotReservationEntry* entry = &record.entries[(sz)reservation.entry];
	return_reservation_stash_unlocked(binding.arena, entry);
	entry.active = false;
	entry.revoked = true;
	entry.token = 0;
	*reservation = { };
	return true;
}

fn bool StableSlotReservationService.lifecycle(
	&self, StableSlotReservationBinding* binding,
	usz* reserved, usz* ledger_bytes
)
{
	StableSlotReservationRecord* record;
	if (!reservation_binding_valid(self, binding, &record)
		|| !reserved || !ledger_bytes) return false;
	lock_arena(binding.arena);
	defer unlock_arena(binding.arena);
	*reserved = 0;
	foreach (entry : record.entries)
	{
		if (entry.remaining > usz::max - *reserved) return false;
		*reserved += entry.remaining;
	}
	*ledger_bytes = record.metadata_bytes;
	return true;
}
// Combined accounting is explicit at the service boundary. The generic arena
// lifecycle counts every FREE slot, including FREE slots detached into a
// reservation stash; callers must use this quiescent service view to split
// ordinary free from reserved backing.
fn bool StableSlotReservationService.combined_lifecycle(
	&self, StableSlotReservationBinding* binding,
	StableSlotLifecycle* arena_state, usz* ordinary_free,
	usz* reserved, usz* ledger_bytes
)
{
	if (!binding || !arena_state || !ordinary_free
		|| !reserved || !ledger_bytes) return false;
	*arena_state = binding.arena.lifecycle();
	if (!self.lifecycle(binding, reserved, ledger_bytes)
		|| arena_state.free < *reserved) return false;
	*ordinary_free = arena_state.free - *reserved;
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

fn SlotState StableSlotArena.state_of(&self, SlotRef reference)
{
	assert(self.allocator != null, "stable slot arena is not initialized");
	lock_arena(self);
	defer unlock_arena(self);
	StableSlot* slot = slot_unlocked(self, reference.id);
	if (!slot || slot.generation != reference.generation)
	{ return SLOT_STATE_FREE; }
	return slot.state;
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
	assert(!coordinator_observation_blocked,
		"stable slot observation is blocked during staged graph ownership");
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
	assert(!coordinator_observation_blocked,
		"stable slot observation is blocked during staged graph ownership");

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
	assert(high_water == live + retired + free,
		"stable slot arena lifecycle state accounting is not conserved");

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
		.claimed = claimed,
		.retired = retired,
		.free = free,
		.allocated_pages = allocated_pages,
		.used_pages = used_pages,
		.spare_pages = allocated_pages - used_pages,
		.unused_capacity_units = capacity_units - high_water,
		.page_pointer_capacity = page_pointer_capacity,
		.retained_bytes = page_bytes + directory_bytes,
	};
}
