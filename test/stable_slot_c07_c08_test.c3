module delta_net_abstract_machine;
import delta_net_abstract_machine::mitos;
import std::atomic::types;
import std::thread;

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
struct StableSlotC08NativeRace
{
	DeltaNetExecution* execution;
	Atomic{uint} ready;
	Atomic{uint} go;
	Atomic{uint} completion_attempted;
	DeltaNetRequestToken token;
	Thread completion_thread;
	bool completion_started;
	bool completion_accepted;
}

fn DeltaHostDisposition stable_slot_c08_suspend_string(
	DeltaHostCall* call, void* context
)
{
	StableSlotC08NativeRace* state = (StableSlotC08NativeRace*)context;
	state.token = call.token;
	if (catch state.completion_thread.create(&stable_slot_c08_complete, state))
	{ call.diagnostic = "failed to start native completion race"; return DELTA_HOST_FAIL; }
	state.completion_started = true;
	state.ready.store(1);
	return DELTA_HOST_SUSPEND;
}

fn int stable_slot_c08_complete(void* context)
{
	StableSlotC08NativeRace* state = (StableSlotC08NativeRace*)context;
	while (!state.go.load()) { thread::yield(); }
	DeltaHostValue value = {
		.kind = HOST_STRING, .type_id = mitos::TYPE_ID_STRING,
		.bytes = (char[])"race"
	};
	state.completion_accepted = state.execution.host.complete(state.token, value);
	state.completion_attempted.store(1);
	return 0;
}


fn void stable_slot_c08_native_completion_races_stage_budget() @test
{
	MitosParseResult parsed = mitos::parse_program(`effect IO:
  wait() of String
end
main(): IO.wait() end
`, mem);
	defer parsed.deinit();
	assert(parsed.ok());
	mitos::DeltaProgramBuildResult lowered = mitos::lower_delta_program(
		&parsed.program, mem
	);
	defer lowered.deinit();
	assert(lowered.ok());
	DeltaNetCompileResult compiled = compile_delta_nets(
		&lowered.program, &parsed.program, mem
	);
	defer compiled.deinit();
	assert(compiled.ok());

	DeltaNetExecution execution;
	assert(execution.init(&lowered.program, &compiled.image, mem));
	defer execution.deinit();
	StableSlotC08NativeRace state = { .execution = &execution };
	usz binding_bytes = (usz)(execution.metadata.effects.operations[0].key.owner.canonical.len
		+ execution.metadata.effects.operations[0].key.name.len
		+ execution.metadata.effects.operations[0].key.canonical_signature.len);
	assert(binding_bytes > 0);
	usz original_limit = execution.config.max_metadata_bytes;
	ulong available_before_registration = execution.metadata_available_bytes.load();
	ulong dynamic_before_registration = execution.metadata_dynamic_bytes.load();
	execution.config.max_metadata_bytes = original_limit
		- (usz)available_before_registration + binding_bytes - 1;
	assert(!execution.host.register_handler(
		0, &stable_slot_c08_suspend_string,
		{ .callbacks = HOST_COMPLETION_CALLBACK, .lifetime = HOST_RETAINED_COMPLETION },
		&state
	));
	assert(execution.host.binding_bytes == 0);
	assert(execution.metadata_dynamic_bytes.load() == dynamic_before_registration);
	assert(!state.completion_started);
	execution.config.max_metadata_bytes = original_limit;
	assert(execution.host.register_handler(
		0, &stable_slot_c08_suspend_string,
		{ .callbacks = HOST_COMPLETION_CALLBACK, .lifetime = HOST_RETAINED_COMPLETION },
		&state
	));
	ulong available_after_registration = execution.metadata_available_bytes.load();
	assert(available_after_registration == available_before_registration - binding_bytes);
	assert(execution.host.register_handler(
		0, &stable_slot_c08_suspend_string,
		{ .callbacks = HOST_COMPLETION_CALLBACK, .lifetime = HOST_RETAINED_COMPLETION },
		&state
	));
	assert(execution.metadata_available_bytes.load() == available_after_registration);
	DeltaReductionStatus blocked = execution.drive();
	assert(blocked == DELTA_REDUCTION_BLOCKED);
	assert(state.ready.load() && state.completion_started);

	DeltaNetStageReservation stage;
	execution.staging_active = true;
	execution.begin_stage_observation(&stage);
	state.go.store(1);
	bool staged = execution.reserve_stage_graph_budget(
		(usz)StableSlotReservationEntry{Node}::size
	);
	if (catch state.completion_thread.join())
	{ unreachable("failed to join native completion race"); }
	assert(state.completion_attempted.load());
	assert(state.completion_accepted);
	assert(staged);
	execution.release_stage_graph_budget(
		(usz)StableSlotReservationEntry{Node}::size
	);
	assert(delta_net_stage_reservation_release(&execution.runtime, &stage));
	assert(execution.drive() == DELTA_REDUCTION_DONE);
	assert(execution.formatted == "\"race\"");
	assert(execution.host.counters.owned_bytes.load() == 0);
	usz retained_graph;
	assert(replicator_net_owned_bytes(&execution.net, &retained_graph));
	usz retained_host = execution.host.retained_static_bytes_unlocked();
	ulong retained_dynamic = execution.metadata_dynamic_bytes.load();
	assert(execution.metadata_available_bytes.load() + retained_dynamic
		== (ulong)(execution.config.max_metadata_bytes - retained_graph - retained_host),
		"Completed native calls must not leave uncharged graph or binding metadata");
}

fn void stable_slot_c08_limit_shrink_preserves_debt() @test
{
	MitosParseResult parsed = mitos::parse_program(
		"main() of I64:\n  42\nend\n", mem
	);
	defer parsed.deinit();
	assert(parsed.ok());
	mitos::DeltaProgramBuildResult lowered = mitos::lower_delta_program(
		&parsed.program, mem
	);
	defer lowered.deinit();
	assert(lowered.ok());
	DeltaNetCompileResult compiled = compile_delta_nets(
		&lowered.program, &parsed.program, mem
	);
	defer compiled.deinit();
	assert(compiled.ok());
	DeltaNetExecution execution;
	assert(execution.init(&lowered.program, &compiled.image, mem));
	defer execution.deinit();
	ulong available = execution.metadata_available_bytes.load();
	usz old_limit = execution.config.max_metadata_bytes;
	assert(available > 64);
	assert(execution.try_charge_metadata(64));
	execution.config.max_metadata_bytes = 0;
	assert(!execution.try_charge_metadata(1));
	execution.release_metadata_charge(64);
	execution.config.max_metadata_bytes = old_limit;
	assert(!execution.try_charge_metadata(available + 1));
	assert(execution.metadata_available_bytes.load() == available);
}

fn void stable_slot_c08_completed_execution_conserves_metadata_credit() @test
{
	MitosParseResult parsed = mitos::parse_program(
		"main() of String:\n  \"hello\"\nend\n", mem
	);
	defer parsed.deinit();
	assert(parsed.ok());
	mitos::DeltaProgramBuildResult lowered = mitos::lower_delta_program(
		&parsed.program, mem
	);
	defer lowered.deinit();
	assert(lowered.ok());
	DeltaNetCompileResult compiled = compile_delta_nets(
		&lowered.program, &parsed.program, mem
	);
	defer compiled.deinit();
	assert(compiled.ok());
	DeltaNetExecution execution;
	assert(execution.init(&lowered.program, &compiled.image, mem));
	defer execution.deinit();
	execution.config.workers = 1;
	assert(execution.drive() == DELTA_REDUCTION_DONE);
	assert(execution.formatted == "\"hello\"");
	usz graph_bytes;
	assert(replicator_net_owned_bytes(&execution.net, &graph_bytes));
	usz host_bytes = execution.host.retained_static_bytes_unlocked();
	ulong dynamic_bytes = execution.metadata_dynamic_bytes.load();
	assert(graph_bytes <= execution.config.max_metadata_bytes - host_bytes);
	ulong remaining = (ulong)(execution.config.max_metadata_bytes - host_bytes - graph_bytes);
	assert(dynamic_bytes <= remaining);
	assert(execution.metadata_available_bytes.load() == remaining - dynamic_bytes,
		"Completed graph ownership and available metadata credit must conserve the configured limit");
}

fn void stable_slot_c08_native_result_retains_credit_until_graph_release() @test
{
	MitosParseResult parsed = mitos::parse_program(
		"main() of String:\n  \"hello\"\nend\n", mem
	);
	defer parsed.deinit();
	assert(parsed.ok());
	mitos::DeltaProgramBuildResult lowered = mitos::lower_delta_program(&parsed.program, mem);
	defer lowered.deinit();
	assert(lowered.ok());
	DeltaNetCompileResult compiled = compile_delta_nets(&lowered.program, &parsed.program, mem);
	defer compiled.deinit();
	assert(compiled.ok());
	DeltaNetExecution execution;
	assert(execution.init(&lowered.program, &compiled.image, mem));
	defer execution.deinit();
	NetObservationLease lease;
	execution.net.begin_observation_lease(&lease);
	defer execution.net.end_observation_lease(&lease);
	usz graph_before;
	assert(replicator_net_owned_bytes(&execution.net, &graph_before));
	ulong available_before = execution.metadata_available_bytes.load();
	ulong dynamic_before = execution.metadata_dynamic_bytes.load();
	DeltaHostValue value = {
		.kind = HOST_STRING, .type_id = mitos::TYPE_ID_STRING,
		.bytes = (char[])"retained native result"
	};
	NetRef result = delta_host_result_node(&execution.host, &value);
	assert(result != INVALID_NET_REF);
	usz graph_after;
	assert(replicator_net_owned_bytes(&execution.net, &graph_after));
	assert(graph_after > graph_before);
	assert(execution.metadata_available_bytes.load()
		+ execution.metadata_dynamic_bytes.load() + (ulong)graph_after
		== available_before + dynamic_before + (ulong)graph_before,
		"A returned native graph value must retain its payload credit before publication");
	assert(delta_net_destroy_checked(&execution.runtime, null, result));
}

fn void stable_slot_c07_reducer_capacity_admission_is_atomic() @test
{
	MitosParseResult parsed = mitos::parse_program("main() of I64: 42 end", mem);
	defer parsed.deinit();
	assert(parsed.ok());
	mitos::DeltaProgramBuildResult lowered = mitos::lower_delta_program(&parsed.program, mem);
	defer lowered.deinit();
	assert(lowered.ok());
	DeltaNetCompileResult compiled = compile_delta_nets(&lowered.program, &parsed.program, mem);
	defer compiled.deinit();
	assert(compiled.ok());
	DeltaNetExecution execution;
	assert(execution.init(&lowered.program, &compiled.image, mem));
	defer execution.deinit();
	NetObservationLease lease;
	execution.net.begin_observation_lease(&lease);
	defer execution.net.end_observation_lease(&lease);
	NetRef root_port = execution.net.interfaces.get_ref(execution.root).port;
	Port* stable_address = execution.net.ports.get_ref(root_port);
	StableSlotLifecycle{Port} before = execution.net.ports.lifecycle();
	usz requested = (usz)execution.net.ports.pages.capacity * STABLE_SLOT_PAGE_CAPACITY{Port}
		- (usz)execution.net.ports.next_id + execution.net.ports.free_count + 1;
	usz growth = execution.net.ports.additional_retained_bytes(requested);
	assert(growth > 1);
	usz limit = execution.config.max_metadata_bytes;
	ulong available = execution.metadata_available_bytes.load();
	ulong dynamic = execution.metadata_dynamic_bytes.load();
	execution.config.max_metadata_bytes = limit - (usz)available + growth - 1;
	assert(execution.config.reserve_arenas(
		&execution.net, 0, requested, 0, execution.config.arena_reservation_context
	) == DELTA_REDUCTION_METADATA_LIMIT);
	assert(execution.net.ports.lifecycle().retained_bytes == before.retained_bytes);
	assert(execution.metadata_dynamic_bytes.load() == dynamic);
	execution.config.max_metadata_bytes = limit;
	assert(execution.config.reserve_arenas(
		&execution.net, 0, requested, 0, execution.config.arena_reservation_context
	) == DELTA_REDUCTION_DONE);
	StableSlotLifecycle{Port} after = execution.net.ports.lifecycle();
	assert(after.retained_bytes == before.retained_bytes + growth);
	assert(after.page_pointer_capacity > before.page_pointer_capacity);
	assert(execution.metadata_available_bytes.load() == available - growth);
	assert(execution.metadata_dynamic_bytes.load() == dynamic);
	assert(execution.net.ports.get_ref(root_port) == stable_address);
}

fn void stable_slot_c08_failed_graph_settlement_retains_retry_owner() @test
{
	MitosParseResult parsed = mitos::parse_program("main() of I64: 42 end", mem);
	defer parsed.deinit();
	assert(parsed.ok());
	mitos::DeltaProgramBuildResult lowered = mitos::lower_delta_program(&parsed.program, mem);
	defer lowered.deinit();
	assert(lowered.ok());
	DeltaNetCompileResult compiled = compile_delta_nets(&lowered.program, &parsed.program, mem);
	defer compiled.deinit();
	assert(compiled.ok());
	DeltaNetExecution execution;
	assert(execution.init(&lowered.program, &compiled.image, mem));
	defer execution.deinit();
	ulong available = execution.metadata_available_bytes.load();
	DeltaNetStageReservation reservation;
	assert(execution.prepare_stage_reservation(0, 0, 0, 1, &reservation));
	usz payload = execution.net.node_payload_bytes;
	bool accounted = execution.net.node_payload_bytes_accounted;
	execution.net.node_payload_bytes = usz::max;
	execution.net.node_payload_bytes_accounted = true;
	bool released = delta_net_stage_reservation_release(&execution.runtime, &reservation);
	bool retained = execution.failed_stage_reservation_active;
	usz held_credit = execution.failed_stage_reservation.graph_bytes;
	bool observation_blocked = !execution.observation_allowed();
	ulong available_while_failed = execution.metadata_available_bytes.load();
	execution.net.node_payload_bytes = payload;
	execution.net.node_payload_bytes_accounted = accounted;
	// Even the pre-fix test restores its local lease before asserting failure,
	// so a failing regression cannot strand arena mutexes in the test runner.
	if (retained) { assert(execution.retry_failed_stage_cleanup()); }
	else { assert(delta_net_stage_reservation_release(&execution.runtime, &reservation)); }
	assert(!released && retained && held_credit == 1 && observation_blocked);
	assert(available_while_failed == available - 1);
	assert(execution.observation_allowed());
	assert(execution.metadata_available_bytes.load() == available);
}

fn void stable_slot_c08_stage_init_failure_releases_transferred_reservation() @test
{
	MitosParseResult parsed = mitos::parse_program("main() of I64: 42 end", mem);
	defer parsed.deinit();
	assert(parsed.ok());
	mitos::DeltaProgramBuildResult lowered = mitos::lower_delta_program(&parsed.program, mem);
	defer lowered.deinit();
	assert(lowered.ok());
	DeltaNetCompileResult compiled = compile_delta_nets(&lowered.program, &parsed.program, mem);
	defer compiled.deinit();
	assert(compiled.ok());
	DeltaNetExecution execution;
	assert(execution.init(&lowered.program, &compiled.image, mem));
	defer execution.deinit();
	DeltaNetStageReservation reservation;
	assert(execution.prepare_stage_reservation(0, 0, 0, 0, &reservation));
	usz limit = execution.config.max_metadata_bytes;
	ulong available = execution.metadata_available_bytes.load();
	usz reserved_slots = execution.retirement_slots_reserved;
	execution.config.max_metadata_bytes = 0;
	DeltaNetStage stage;
	bool initialized = stage.init(&execution.runtime, 1, &reservation);
	bool released = execution.observation_allowed();
	execution.config.max_metadata_bytes = limit;
	// Restore the pre-fix lease before assertion failure to keep the runner safe.
	if (initialized) { stage.deinit(); }
	else if (!released) { assert(delta_net_stage_reservation_release(&execution.runtime, &reservation)); }
	assert(!initialized && released,
		"Failed initialization must dispose the reservation whose ownership it accepted");
	assert(execution.retirement_slots_reserved == reserved_slots);
	assert(execution.metadata_available_bytes.load() == available);
}
