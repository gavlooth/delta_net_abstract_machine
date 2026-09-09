module delta_net_abstract_machine;

fn void stable_slot_c07_page_boundary_free_list_and_stable_addresses() @test
{
	StableSlotArena{ulong} arena;
	arena.init(mem);
	defer arena.free();
	assert(arena.try_reserve(STABLE_SLOT_PAGE_CAPACITY{ulong}));
	SlotRef first = arena.push(1);
	ulong* first_address = arena.get_ref(first);
	for (usz index = 1; index < STABLE_SLOT_PAGE_CAPACITY{ulong}; index++)
	{ arena.push((ulong)index); }
	assert(first.id == 0 && first.generation == 1);
	assert(arena.pages.size == 1);
	assert(arena.try_reserve(1));
	SlotRef boundary = arena.push(999);
	assert(boundary.id == STABLE_SLOT_PAGE_CAPACITY{ulong});
	assert(arena.pages.size == 2);
	assert(arena.get_ref(first) == first_address);
	assert(arena.erase(first));
	assert(arena.free_slots() == 1);
	assert(arena.try_reserve(1));
	SlotRef reused = arena.push(1000);
	assert(reused.id == first.id && reused.generation == first.generation + 1);
	assert(!arena.contains_ref(first));
	assert(arena.contains_ref(reused));
	StableSlotLifecycle{ulong} state = arena.lifecycle();
	assert(state.live == STABLE_SLOT_PAGE_CAPACITY{ulong} + 1);
	assert(state.free == 0 && state.retained_bytes > 0);
}

fn void stable_slot_c07_repeat_cycles_conserve_live_free_and_pages() @test
{
	StableSlotArena{ulong} arena;
	arena.init(mem);
	defer arena.free();
	for (usz cycle = 0; cycle < 16; cycle++)
	{
		assert(arena.try_reserve(STABLE_SLOT_PAGE_CAPACITY{ulong} + 1));
		SlotRef[] refs = alloc::new_array(mem, SlotRef, STABLE_SLOT_PAGE_CAPACITY{ulong} + 1);
		for (usz index = 0; index < (usz)refs.len; index++)
		{ refs[index] = arena.push((ulong)index); }
		assert(arena.len() == refs.len);
		foreach (reference : refs) assert(arena.erase(reference));
		assert(arena.len() == 0);
		assert(arena.free_slots() >= refs.len);
		alloc::free(mem, refs);
	}
	StableSlotLifecycle{ulong} state = arena.lifecycle();
	assert(state.live == 0);
	assert(state.free == (usz)arena.next_id);
	assert(state.retained_bytes >= (usz)StableSlotPage{ulong}::size);
}

fn void stable_slot_c07_overflow_and_generation_boundaries_fail_atomically() @test
{
	StableSlotArena{ulong} arena;
	arena.init(mem);
	defer arena.free();
	usz next_before = (usz)arena.next_id;
	usz pages_before = (usz)arena.pages.size;
	usz free_before = arena.free_slots();
	assert(!arena.try_reserve(usz::max));
	assert((usz)arena.next_id == next_before);
	assert((usz)arena.pages.size == pages_before);
	assert(arena.free_slots() == free_before);
	assert(arena.try_reserve(1));
	SlotRef reference = arena.push(7);
	StableSlot{ulong}* slot = &arena.pages[(sz)(reference.id / STABLE_SLOT_PAGE_CAPACITY{ulong})].slots[
		(sz)(reference.id % STABLE_SLOT_PAGE_CAPACITY{ulong})];
	slot.generation = ulong::max;
	reference.generation = ulong::max;
	assert(arena.erase(reference));
	usz free_after_erase = arena.free_slots();
	assert(!arena.try_reserve(1));
	assert(arena.free_slots() == free_after_erase);
}

fn void stable_slot_c08_issuer_and_token_exhaustion_preserve_ledger() @test
{
	StableSlotArena{ulong} arena;
	arena.init(mem);
	defer arena.free();
	StableSlotReservationService{ulong} service;
	assert(service.init(mem, 1));
	defer service.free();
	StableSlotReservationBinding{ulong} binding;
	assert(service.bind_arena(&arena, 1, (usz)StableSlotReservationEntry{ulong}::size, &binding));
	StableSlotReservationRecord{ulong}* record = &service.records[0];
	record.next_token = ulong::max;
	usz next_before = (usz)arena.next_id;
	usz free_before = arena.free_slots();
	usz bytes_before = service.metadata_bytes;
	StableSlotReservation{ulong} reservation;
	assert(!service.reserve(&binding, 1, &reservation));
	assert(record.exhausted);
	assert((usz)arena.next_id == next_before);
	assert(arena.free_slots() == free_before);
	assert(service.metadata_bytes == bytes_before);
	assert(service.unbind_arena(&binding));
}
