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
	SlotRef[257] refs;
	SlotRef[257] previous;
	ulong*[257] addresses;
	assert(arena.try_reserve(refs.len));
	assert(arena.pages.size == 2);
	StableSlotPage{ulong}* first_page = arena.pages[0];
	StableSlotPage{ulong}* second_page = arena.pages[1];
	usz retained_bytes = arena.lifecycle().retained_bytes;
	for (usz cycle = 0; cycle < 16; cycle++)
	{
		assert(arena.try_reserve(refs.len));
		for (usz index = 0; index < refs.len; index++)
		{
			SlotRef reference = arena.push((ulong)index);
			assert(reference.id < refs.len);
			usz id = (usz)reference.id;
			if (cycle)
			{
				assert(reference.generation == previous[id].generation + 1);
				assert(!arena.contains_ref(previous[id]));
				assert(!arena.erase(previous[id]));
				assert(arena.get_ref(reference) == addresses[id]);
			}
			else
			{
				assert(reference.generation == 1);
				addresses[id] = arena.get_ref(reference);
			}
			assert(arena.contains_ref(reference));
			previous[id] = reference;
			refs[index] = reference;
		}
		assert(arena.len() == refs.len && arena.free_slots() == 0);
		assert(arena.next_id == refs.len);
		assert(arena.pages.size == 2
			&& arena.pages[0] == first_page && arena.pages[1] == second_page);
		assert(arena.lifecycle().retained_bytes == retained_bytes);
		foreach (reference : refs)
		{
			assert(arena.erase(reference));
			assert(!arena.contains_ref(reference));
		}
		StableSlotLifecycle{ulong} state = arena.lifecycle();
		assert(state.live == 0 && state.free == refs.len);
		assert(state.retained_bytes == retained_bytes);
	}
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
	TrackingAllocator tracker;
	tracker.init(mem);
	defer tracker.free();
	StableSlotArena{ulong} arena;
	arena.init(&tracker);
	defer arena.free();
	StableSlotReservationService{ulong} service;
	assert(service.init(&tracker, 1));
	defer service.free();
	assert(arena.try_reserve(1));
	SlotRef live = arena.push(7);
	ulong* live_address = arena.get_ref(live);
	StableSlotReservationBinding{ulong} binding;
	assert(service.bind_arena(&arena, 1, (usz)StableSlotReservationEntry{ulong}::size, &binding));
	StableSlotReservationBinding{ulong} stale_binding = binding;
	StableSlotReservationRecord{ulong}* record = &service.records[0];
	record.next_token = ulong::max;
	usz next_before = (usz)arena.next_id;
	usz free_before = arena.free_slots();
	usz bytes_before = service.metadata_bytes;
	sz pages_before = arena.pages.size;
	usz retained_before = arena.lifecycle().retained_bytes;
	StableSlotReservation{ulong} reservation;
	assert(!service.reserve(&binding, 1, &reservation));
	assert(record.exhausted);
	assert((usz)arena.next_id == next_before);
	assert(arena.free_slots() == free_before);

	assert(service.metadata_bytes == bytes_before);
	// Unbinding the final admissible generation must retire this record forever.
	record.generation = ulong::max - 1;
	binding.generation = record.generation;
	StableSlotReservationBinding{ulong} final_binding = binding;
	assert(service.unbind_arena(&binding));
	assert(record.generation == ulong::max && !record.active);
	usz bytes_after_unbind = service.metadata_bytes;
	sz allocated_after_unbind = tracker.allocated();
	sz allocations_after_unbind = tracker.total_allocation_count();
	for (usz attempt = 0; attempt < 2; attempt++)
	{
		StableSlotReservationBinding{ulong} refused;
		assert(!service.bind_arena(
			&arena, 1, (usz)StableSlotReservationEntry{ulong}::size, &refused
		));
		assert(!refused.service && !refused.arena);
		assert(!service.reserve(&stale_binding, 1, &reservation));
		assert(!service.reserve(&final_binding, 1, &reservation));
		assert(!service.unbind_arena(&stale_binding));
		assert(!service.unbind_arena(&final_binding));
		assert(record.generation == ulong::max && !record.active && !record.entries.len);
		assert(service.metadata_bytes == bytes_after_unbind);
		assert(tracker.allocated() == allocated_after_unbind
			&& tracker.total_allocation_count() == allocations_after_unbind,
			"Exhausted binding generations must refuse before allocating a replacement ledger");
		assert(arena.next_id == next_before && arena.free_slots() == free_before);
		assert(arena.pages.size == pages_before
			&& arena.lifecycle().retained_bytes == retained_before);
		assert(arena.contains_ref(live) && arena.get_ref(live) == live_address);
		assert(*live_address == 7 && arena.len() == 1);
	}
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
		== (ulong)(execution.config.max_metadata_bytes - retained_graph - retained_host
			- execution.effect_control_bytes),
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
	assert(graph_bytes <= execution.config.max_metadata_bytes - host_bytes - execution.effect_control_bytes);
	ulong remaining = (ulong)(execution.config.max_metadata_bytes - host_bytes - graph_bytes
		- execution.effect_control_bytes);
	assert(dynamic_bytes <= remaining);
	assert(execution.metadata_available_bytes.load() == remaining - dynamic_bytes,
		"Completed graph ownership and available metadata credit must conserve the configured limit");
	assert(dynamic_bytes >= execution.formatted.len);
	usz committed = execution.reservation_metadata_committed;
	ulong available = execution.metadata_available_bytes.load();
	for (usz replacement = 0; replacement < 4; replacement++)
	{
		assert(execution.drive() == DELTA_REDUCTION_DONE);
		assert(execution.formatted == "\"hello\"");
		assert(execution.metadata_dynamic_bytes.load() == dynamic_bytes
			&& execution.reservation_metadata_committed == committed
			&& execution.metadata_available_bytes.load() == available,
			"Replacing the completed result must not accumulate formatter ownership");
	}
	execution.staging_active = true;
	DeltaReductionStatus guarded = execution.drive();
	bool disposed = execution.deinit();
	execution.staging_active = false;
	assert(guarded == DELTA_REDUCTION_RULE_ERROR && !disposed);
	assert(execution.formatted == "\"hello\""
		&& execution.metadata_dynamic_bytes.load() == dynamic_bytes
		&& execution.reservation_metadata_committed == committed
		&& execution.metadata_available_bytes.load() == available,
		"Refused drive and teardown must preserve the live result and its credit");

	usz formatted_bytes = execution.formatted.len;
	usz original_limit = execution.config.max_metadata_bytes;
	execution.config.max_metadata_bytes = execution.host.retained_bytes() + committed;
	DeltaReductionStatus limited = execution.drive();
	execution.config.max_metadata_bytes = original_limit;
	assert(limited == DELTA_REDUCTION_METADATA_LIMIT);
	assert(!execution.formatted.len
		&& execution.reservation_metadata_committed == committed - formatted_bytes - 512
		&& execution.metadata_dynamic_bytes.load() == dynamic_bytes - formatted_bytes - 512,
		"A valid drive must release the previous formatted result and diagnostic before budget refusal");
	assert(execution.drive() == DELTA_REDUCTION_DONE);
	assert(execution.formatted == "\"hello\"");
	assert(execution.metadata_dynamic_bytes.load() == dynamic_bytes);
	assert(execution.deinit());
	assert(!execution.formatted.len && execution.reservation_metadata_committed == 0
		&& execution.metadata_dynamic_bytes.load() == 0);
}

fn void stable_slot_c07_final_formatter_exact_admission_retains_credit() @test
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
	execution.config.workers = 1;
	assert(execution.drive() == DELTA_REDUCTION_DONE);
	assert(execution.formatted == "42");
	NetObservationLease lease;
	execution.net.begin_observation_lease(&lease);
	defer execution.net.end_observation_lease(&lease);
	NetRef value = delta_net_value_at(&execution.net, execution.net.interfaces.get_ref(execution.root).port);
	usz output_bytes = execution.formatted.len;
	usz available = (usz)execution.metadata_available_bytes.load();
	ulong dynamic = execution.metadata_dynamic_bytes.load();
	usz committed = execution.reservation_metadata_committed;
	assert(available >= output_bytes);
	usz competing = available - output_bytes + 1;
	assert(execution.try_charge_metadata(competing));
	String refused = delta_net_format_value(&execution.runtime, value);
	assert(!refused.len && execution.runtime.failed,
		"The final formatter allocation must reject one byte below its exact size");
	assert(execution.metadata_available_bytes.load() == output_bytes - 1
		&& execution.metadata_dynamic_bytes.load() == dynamic + competing
		&& execution.reservation_metadata_committed == committed);
	execution.release_metadata_charge(1);
	competing--;
	execution.runtime.diagnostic.deinit();
	execution.runtime.failed = false;
	String rendered = delta_net_format_value(&execution.runtime, value);
	assert(!execution.runtime.failed && rendered == "42");
	assert(execution.metadata_available_bytes.load() == 0
		&& execution.metadata_dynamic_bytes.load() == dynamic + competing + output_bytes
		&& execution.reservation_metadata_committed == committed + output_bytes,
		"The returned String must retain exactly its allocation-sized credit");
	assert(!execution.try_charge_metadata(1),
		"A live formatted result must exclude competing admission");
	delta_net_free_string_bytes(&execution.runtime, (char[])rendered);
	assert(execution.try_charge_metadata(output_bytes),
		"Disposing the formatted result must make its exact credit reusable");
	execution.release_metadata_charge(output_bytes + competing);
	assert(execution.metadata_available_bytes.load() == available
		&& execution.metadata_dynamic_bytes.load() == dynamic
		&& execution.reservation_metadata_committed == committed);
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
	usz diagnostic_while_failed = execution.runtime.diagnostic.workspace_bytes;
	execution.net.node_payload_bytes = payload;
	execution.net.node_payload_bytes_accounted = accounted;
	// Even the pre-fix test restores its local lease before asserting failure,
	// so a failing regression cannot strand arena mutexes in the test runner.
	if (retained) { assert(execution.retry_failed_stage_cleanup()); }
	else { assert(delta_net_stage_reservation_release(&execution.runtime, &reservation)); }
	assert(!released && retained && held_credit == 1 && observation_blocked);
	assert(available_while_failed + diagnostic_while_failed == available - 1);
	assert(execution.observation_allowed());
	assert(execution.metadata_available_bytes.load() + execution.runtime.diagnostic.workspace_bytes == available);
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
	assert(execution.metadata_available_bytes.load() + execution.runtime.diagnostic.workspace_bytes == available);
}

fn void stable_slot_c08_published_rules_survive_failed_operand_retirement() @test
{
	String[3] sources = {
		`type Box of T:
  value of T
end
classify(value of Box of T) of I64:
  42
end
main():
  classify(Box(0))
end
`,
		`enum Choice:
  Pair(left of I64, rght of I64)
  Empty
end
main():
  match Pair(20, 22):
    Pair(left, rght): left + rght
    Empty: 0
  end
end
`,
		`main():
  ignored := forEach(arrayOf(I64, 1, 2), do(item of I64): item + 1 end)
  42
end
`,
	};
	foreach (scenario, source : sources)
	{
		MitosParseResult parsed = mitos::parse_program(source, mem);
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
		execution.config.workers = 1; // Direct retirement fault injection uses the serial reference.
		defer execution.deinit();
		ulong step_limit = execution.config.max_steps;
		NetRef operation = INVALID_NET_REF;
		while (operation == INVALID_NET_REF && execution.steps < step_limit)
		{
			for (SlotId id = 0; id < execution.net.nodes.next_id; id++)
			{
				if (!execution.net.nodes.contains_id(id)) { continue; }
				NetRef reference = execution.net.nodes.generation_ref(id);
				Node* node = execution.net.nodes.get_ref(reference);
				if (node.type != NET_OPERATION_AGENT
					|| execution.runtime.image.operations[node.agent.practical.descriptor].kind
						!= (scenario == 0 ? NET_GENERIC_CALL : scenario == 1 ? NET_MATCH : NET_FOR_EACH))
				{ continue; }
				DeltaLeafResult probe = scenario == 0
					? delta_net_generic_rule(&execution.runtime, reference, false)
					: scenario == 1 ? delta_net_match_rule(&execution.runtime, reference, false)
					: delta_net_for_each_begin(&execution.runtime, reference, false);
				assert(!execution.runtime.failed);
				if (probe.status == DELTA_LEAF_REWRITE) { operation = reference; break; }
			}
			if (operation != INVALID_NET_REF) { break; }
			execution.config.max_steps = execution.steps + 1;
			assert(execution.drive(false) == DELTA_REDUCTION_STEP_LIMIT);
		}
		execution.config.max_steps = step_limit;
		assert(operation != INVALID_NET_REF);
		PracticalAgent* original = &execution.net.nodes.get_ref(operation).agent.practical;
		NetRef consumer = delta_net_peer(&execution.net, original.principal);
		assert(consumer != INVALID_NET_REF);
		// Generic cleanup retires its dispatch operation. Match and forEach
		// first retire a destructured operand, before the final operation.
		NetRef claimed = scenario == 0 ? operation : delta_net_unwrap(
			&execution.net, delta_net_value_at(&execution.net, original.auxiliaries[0]));
		assert(execution.net.nodes.claim(claimed));
		DeltaLeafResult failed = scenario == 0
			? delta_net_generic_rule(&execution.runtime, operation, true)
			: scenario == 1 ? delta_net_match_rule(&execution.runtime, operation, true)
			: delta_net_for_each_begin(&execution.runtime, operation, true);
		bool retained = execution.failed_stage_retirements_len == 1
			&& execution.failed_stage_retirements[0].reference == claimed;
		bool observation_blocked = !execution.observation_allowed();
		NetRef replacement_port = delta_net_peer(&execution.net, consumer);
		NetRef replacement = replacement_port != INVALID_NET_REF
			? execution.net.ports.get_ref(replacement_port).node_id : INVALID_NET_REF;
		bool published = replacement != INVALID_NET_REF && replacement != operation
			&& execution.net.nodes.contains_ref(replacement);
		// Release the injected competing owner before any failing assertion.
		assert(execution.net.nodes.release_claim(claimed));
		assert(execution.retry_failed_stage_retirements());
		assert(failed.status == DELTA_LEAF_ERROR && execution.runtime.failed);
		assert(retained && observation_blocked && published,
			"Retirement failure must retain its owner without rolling back the published subnet");
		assert(!execution.net.nodes.contains_ref(claimed));
		assert(execution.observation_allowed());
		execution.runtime.diagnostic.deinit();
		execution.runtime.failed = false;
		assert(validate_net(&execution.net));
		assert(execution.drive() == DELTA_REDUCTION_DONE);
		assert(execution.formatted == "42");
	}
}

fn void stable_slot_c07_retirement_replacement_admits_old_and_new_backing() @test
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
	TrackingAllocator tracker;
	tracker.init(mem);
	defer tracker.free();
	DeltaNetExecution execution;
	assert(execution.init(&lowered.program, &compiled.image, &tracker));
	defer execution.deinit();
	NetObservationLease lease;
	execution.net.begin_observation_lease(&lease);
	defer execution.net.end_observation_lease(&lease);
	DeltaNetStage outstanding;
	assert(outstanding.init(&execution.runtime, 1));
	DeltaNetStage aborted;
	assert(aborted.init(&execution.runtime, 2));
	NetRef[2] retained;
	foreach (&reference : retained)
	{
		*reference = aborted.keep(delta_net_new_eraser(&execution.runtime, CHILD, &aborted));
		assert(*reference != INVALID_NET_REF && execution.net.nodes.claim(*reference));
	}
	aborted.deinit();
	assert(!aborted.cleanup_ok && execution.runtime.failed
		&& execution.failed_stage_retirements_len == retained.len);
	assert(execution.retirement_slots_reserved == outstanding.retirement_slots_reserved
		&& execution.retirement_slots_reserved > 0 && !execution.observation_allowed());
	DeltaNetRetirementRecord[2] records;
	records[..] = execution.failed_stage_retirements[:retained.len];
	DeltaNetRetirementRecord* old_backing = execution.failed_stage_retirements.ptr;
	usz old_capacity = execution.failed_stage_retirements_capacity;
	usz old_bytes = execution.failed_stage_retirements_bytes;
	usz reserved_slots = execution.retirement_slots_reserved;
	usz required = old_capacity + 1;
	usz new_bytes = required * (usz)DeltaNetRetirementRecord::size;
	usz available = (usz)execution.metadata_available_bytes.load();
	// The failed-stage diagnostic is a live owner included in this baseline.
	ulong dynamic = execution.metadata_dynamic_bytes.load();
	usz committed = execution.reservation_metadata_committed;
	sz allocated = tracker.allocated();
	sz allocations = tracker.allocation_count();
	assert(old_bytes > 0 && available >= new_bytes);
	usz competing = available - new_bytes + 1;
	assert(execution.try_charge_native_metadata(competing));
	bool refused = !execution.ensure_failed_retirement_capacity(required);
	bool preserved = execution.failed_stage_retirements.ptr == old_backing
		&& execution.failed_stage_retirements_capacity == old_capacity
		&& execution.failed_stage_retirements_bytes == old_bytes
		&& execution.failed_stage_retirements_len == retained.len
		&& execution.retirement_slots_reserved == reserved_slots
		&& execution.metadata_available_bytes.load() == new_bytes - 1
		&& execution.metadata_dynamic_bytes.load() == dynamic + competing
		&& execution.reservation_metadata_committed == committed
		&& tracker.allocated() == allocated && tracker.allocation_count() == allocations;
	foreach (index, record : records)
	{
		DeltaNetRetirementRecord current = execution.failed_stage_retirements[index];
		preserved = preserved && current.reference == record.reference
			&& current.status == record.status && current.claimed == record.claimed
			&& execution.net.nodes.contains_ref(record.reference);
	}
	// Remove competing graph claims before any regression assertion can unwind
	// with locked arena ownership. The execution still owns both failed records.
	foreach (reference : retained) { assert(execution.net.nodes.release_claim(reference)); }
	assert(refused && preserved,
		"One byte below the old-plus-new peak must preserve every retirement owner and reservation");
	execution.release_metadata_charge(1);
	competing--;
	assert(execution.ensure_failed_retirement_capacity(required));
	assert(execution.failed_stage_retirements_capacity == required
		&& execution.failed_stage_retirements_bytes == new_bytes
		&& execution.failed_stage_retirements_len == retained.len
		&& execution.retirement_slots_reserved == reserved_slots
		&& tracker.allocated() == allocated + (sz)(new_bytes - old_bytes)
		&& tracker.allocation_count() == allocations);
	foreach (index, record : records)
	{
		DeltaNetRetirementRecord current = execution.failed_stage_retirements[index];
		assert(current.reference == record.reference && current.status == record.status
			&& current.claimed == record.claimed
			&& execution.net.nodes.contains_ref(record.reference));
	}
	assert(execution.metadata_available_bytes.load() == old_bytes
		&& execution.metadata_dynamic_bytes.load() == dynamic + competing + new_bytes - old_bytes
		&& execution.reservation_metadata_committed == committed + new_bytes - old_bytes,
		"Exact peak admission must refund only the freed old array, retaining the replacement");
	assert(!execution.try_charge_native_metadata(old_bytes + 1));
	assert(execution.try_charge_native_metadata(old_bytes));
	sz allocated_before_retry = tracker.allocated();
	assert(execution.retry_failed_stage_retirements());
	assert(execution.failed_stage_retirements_len == 0
		&& execution.retirement_slots_reserved == reserved_slots
		&& execution.failed_stage_retirements_capacity == required
		&& execution.metadata_available_bytes.load() == 0
		&& tracker.allocated() == allocated_before_retry,
		"Failed-node retry must need no new credit and retain the replacement's reusable capacity");
	foreach (reference : retained) { assert(!execution.net.nodes.contains_ref(reference)); }
	execution.release_metadata_charge(competing + old_bytes);
	assert(execution.metadata_available_bytes.load() == available + old_bytes - new_bytes
		&& execution.metadata_dynamic_bytes.load() == dynamic + new_bytes - old_bytes
		&& execution.reservation_metadata_committed == committed + new_bytes - old_bytes);
	outstanding.deinit();
	assert(outstanding.cleanup_ok && execution.retirement_slots_reserved == 0);
	execution.runtime.diagnostic.deinit();
	execution.runtime.failed = false;
	assert(execution.observation_allowed() && validate_net(&execution.net));
	execution.net.end_observation_lease(&lease);
	assert(execution.deinit());
	assert(tracker.allocated() == 0 && tracker.allocation_count() == 0
		&& execution.metadata_dynamic_bytes.load() == 0
		&& execution.reservation_metadata_committed == 0,
		"Execution teardown must free every owner and refund the replacement exactly once");
}

fn void stable_slot_c08_check_nested_settlement(
	bool parent_first, bool parent_committed, bool child_committed,
	bool insufficient = false
)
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
	// Isolate payload ownership from retained arena-page growth.
	assert(execution.config.reserve_arenas(
		&execution.net, 2, 12, 0, execution.config.arena_reservation_context
	) == DELTA_REDUCTION_DONE);
	usz graph_before;
	assert(replicator_net_owned_bytes(&execution.net, &graph_before));
	DeltaNetStage parent;
	DeltaNetStage child;
	assert(parent.init(&execution.runtime, 1));
	assert(child.init(&execution.runtime, 1));
	usz parent_bytes = 7 * (usz)NetRef::size;
	usz child_bytes = 3 * (usz)NetRef::size;
	assert(parent.precharge_leaf({ .payload_bytes = parent_bytes }));
	assert(child.precharge_leaf({
		.payload_bytes = child_bytes - (insufficient ? (usz)1 : (usz)0),
	}));
	NetRef parent_node = parent.keep(delta_net_new_replicator(
		&execution.runtime, 7, CHILD, 0, false, 0, &parent));
	NetRef child_node = child.keep(delta_net_new_replicator(
		&execution.runtime, 3, CHILD, 0, false, 0, &child));
	assert(parent_node != INVALID_NET_REF && child_node != INVALID_NET_REF);
	usz current;
	assert(replicator_net_owned_bytes(&execution.net, &current));
	assert(current == graph_before + parent_bytes + child_bytes);
	if (insufficient)
	{
		ulong available = execution.metadata_available_bytes.load();
		ulong dynamic = execution.metadata_dynamic_bytes.load();
		usz staged = execution.staged_graph_bytes;
		usz published = execution.published_graph_bytes;
		assert(!execution.release_stage_graph_budget_reconciled(child_bytes - 1),
			"Growth above aggregate admission must not borrow available quota at settlement");
		assert(execution.metadata_available_bytes.load() == available
			&& execution.metadata_dynamic_bytes.load() == dynamic
			&& execution.staged_graph_bytes == staged
			&& execution.published_graph_bytes == published);
		assert(child.precharge_leaf({ .payload_bytes = 1 }));
	}
	parent.committed = parent_committed;
	child.committed = child_committed;
	DeltaNetStage* first = parent_first ? &parent : &child;
	DeltaNetStage* last = parent_first ? &child : &parent;
	first.deinit();
	assert(first.cleanup_ok && !execution.runtime.failed);
	assert(execution.staged_graph_bytes == (parent_first ? child_bytes : parent_bytes),
		"Settling one stage must preserve the other stage's admission");
	assert(replicator_net_owned_bytes(&execution.net, &current));
	assert(execution.published_graph_bytes <= current
		&& current - execution.published_graph_bytes <= execution.staged_graph_bytes);
	last.deinit();
	assert(last.cleanup_ok && !execution.runtime.failed);
	assert(execution.staged_graph_bytes == 0 && !execution.failed_stage_reservation_active);
	assert(replicator_net_owned_bytes(&execution.net, &current));
	assert(current == graph_before
		+ (parent_committed ? parent_bytes : (usz)0)
		+ (child_committed ? child_bytes : (usz)0));
	assert(execution.published_graph_bytes == current);
	usz host = execution.host.retained_static_bytes_unlocked();
	assert(execution.metadata_available_bytes.load() + execution.metadata_dynamic_bytes.load()
		== (ulong)(execution.config.max_metadata_bytes - current - host - execution.effect_control_bytes),
		"Nested commit and abort must conserve the exact final available credit");
	if (parent_committed) assert(delta_net_destroy_checked(&execution.runtime, null, parent_node));
	if (child_committed) assert(delta_net_destroy_checked(&execution.runtime, null, child_node));
}

fn void stable_slot_c08_nested_stage_settlement_conserves_credit_in_either_order() @test
{
	for (usz scenario = 0; scenario < 8; scenario++)
	{
		stable_slot_c08_check_nested_settlement(
			(scenario & 1) != 0, (scenario & 2) != 0, (scenario & 4) != 0
		);
	}
}

fn void stable_slot_c08_nested_stage_settlement_refuses_unadmitted_growth() @test
{
	stable_slot_c08_check_nested_settlement(false, true, true, true);
}

fn void stable_slot_c08_tail_compaction_preflights_claims_and_preserves_connectors() @test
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
	Net* net = &execution.net;
	DeltaNetStage setup;
	assert(setup.init(&execution.runtime, 5));
	assert(setup.precharge_leaf({ .payload_bytes = 4 * (usz)NetRef::size }));
	NetRef function = setup.keep(delta_net_new_agent(&execution.runtime,
		NET_FUNCTION_AGENT, 1, 0, 0, execution.runtime.image.continuation_signature, &setup));
	NetRef fan = setup.keep(delta_net_new_fan(&execution.runtime, PARENT, &setup));
	NetRef[3] carriers;
	long[3] deltas = { 4, -7, 5 };
	foreach (index, &reference : carriers)
	{
		*reference = setup.keep(delta_net_new_replicator(
			&execution.runtime, 1, CHILD, (ulong)index + 10, false, 0, &setup));
		assert(*reference != INVALID_NET_REF);
		net.ports.get_ref(net.nodes.get_ref(*reference).agent.replicator.auxiliaries[0])
			.slot.properties.value.delta_level = deltas[index];
	}
	assert(function != INVALID_NET_REF && fan != INVALID_NET_REF);
	assert(delta_net_stage_precharge_growth(&setup, 0, 0, 4));
	assert(net.wires.try_reserve(4));
	NetRef external = net.nodes.get_ref(function).agent.practical.auxiliaries[0];
	NetRef transferred = net.nodes.get_ref(carriers[0]).agent.replicator.auxiliaries[0];
	NetRef survivor_principal = net.nodes.get_ref(carriers[2]).agent.replicator.principal;
	NetRef body = net.nodes.get_ref(fan).agent.fan.principal;
	NetRef external_wire = connect(net, external, transferred);
	for (usz index = 0; index < 2; index++)
	{
		connect(net, net.nodes.get_ref(carriers[index]).agent.replicator.principal,
			net.nodes.get_ref(carriers[index + 1]).agent.replicator.auxiliaries[0]);
	}
	NetRef body_wire = connect(net, survivor_principal, body);
	setup.committed = true;
	setup.deinit();
	assert(setup.cleanup_ok);
	DeltaNetStage stage;
	assert(stage.init(&execution.runtime, 0));
	usz payload = net.node_payload_bytes;
	usz ports = net.ports.len();
	usz wires = net.wires.len();
	// The later carrier must be checked before even the first is destroyed.
	foreach (claimed : carriers)
	{
		assert(net.nodes.claim(claimed));
		bool compacted = delta_net_compact_tail_carriers(&execution.runtime, function, true, &stage);
		assert(net.nodes.release_claim(claimed));
		assert(!compacted);
		assert(net.node_payload_bytes == payload && net.ports.len() == ports && net.wires.len() == wires);
		NetRef[3] unchanged;
		usz count;
		assert(delta_net_tail_first_fan(&execution.runtime, function, unchanged[..], &count) == fan);
		assert(count == 3);
		foreach (index, reference : unchanged) assert(reference == carriers[index]);
	}
	assert(!delta_net_compact_tail_carriers(&execution.runtime, function, true),
		"Mutation requires the caller's active cleanup owner");
	assert(delta_net_compact_tail_carriers(&execution.runtime, function, true, &stage));
	assert(!net.nodes.contains_ref(carriers[0]) && !net.nodes.contains_ref(carriers[1]));
	Replicator* survivor = &net.nodes.get_ref(carriers[2]).agent.replicator;
	assert(survivor.auxiliaries[0] == transferred && survivor.principal == survivor_principal);
	assert(survivor.delta_level == 12);
	assert(net.ports.get_ref(transferred).node_id == carriers[2]
		&& net.ports.get_ref(transferred).slot.properties.value.delta_level == 2);
	assert(delta_net_peer(net, external) == transferred && delta_net_peer(net, body) == survivor_principal);
	assert(net.ports.get_ref(external).wire_id == external_wire
		&& net.ports.get_ref(body).wire_id == body_wire);
	assert(net.node_payload_bytes == payload - 2 * (usz)NetRef::size);
	assert(delta_net_destroy_checked(&execution.runtime, &stage, function));
	assert(delta_net_destroy_checked(&execution.runtime, &stage, carriers[2]));
	assert(delta_net_destroy_checked(&execution.runtime, &stage, fan));
	stage.committed = true;
	stage.deinit();
	assert(stage.cleanup_ok && !execution.runtime.failed);
	assert(execution.reconcile_graph_budget());
}

fn void stable_slot_c08_core_replication_admits_payload_without_page_growth() @test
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
	Net* net = &execution.net;
	DeltaNetStage setup;
	assert(setup.init(&execution.runtime, 4));
	usz original_payload = 2 * (usz)NetRef::size;
	assert(setup.precharge_leaf({ .payload_bytes = original_payload }));
	NetRef replicator = setup.keep(delta_net_new_replicator(
		&execution.runtime, 2, CHILD, 3, false, 0, &setup));
	NetRef fan = setup.keep(delta_net_new_fan(&execution.runtime, PARENT, &setup));
	NetRef first_eraser = setup.keep(delta_net_new_eraser(&execution.runtime, CHILD, &setup));
	NetRef second_eraser = setup.keep(delta_net_new_eraser(&execution.runtime, CHILD, &setup));
	assert(replicator != INVALID_NET_REF && fan != INVALID_NET_REF
		&& first_eraser != INVALID_NET_REF && second_eraser != INVALID_NET_REF);
	// Unknown pairing keeps this a principal replication rather than an
	// unpaired-erasure shortcut. The closed subnet has no loose endpoints.
	net.nodes.get_ref(replicator).agent.replicator.status = UNKNOWN;
	Replicator* rep = &net.nodes.get_ref(replicator).agent.replicator;
	Fan* original_fan = &net.nodes.get_ref(fan).agent.fan;
	NetRef[8] endpoints = {
		rep.principal, original_fan.principal, rep.auxiliaries[0],
		net.nodes.get_ref(first_eraser).agent.eraser.principal,
		rep.auxiliaries[1], net.nodes.get_ref(second_eraser).agent.eraser.principal,
		original_fan.left, original_fan.right,
	};
	assert(delta_net_stage_precharge_growth(&setup, 0, 0, 4));
	assert(net.wires.try_reserve(4));
	for (usz index = 0; index < endpoints.len; index += 2)
	{ connect(net, endpoints[index], endpoints[index + 1]); }
	setup.committed = true;
	setup.deinit();
	assert(setup.cleanup_ok && validate_net(net));
	// Reserve the core rule's complete peak arena footprint first. Only its
	// two auxiliary arrays may need admission during the actual rewrite.
	assert(execution.config.reserve_arenas(
		net, 4, 8, 4, execution.config.arena_reservation_context
	) == DELTA_REDUCTION_DONE);
	assert(delta_net_arena_growth_bytes(net, 4, 8, 4) == 0);
	usz graph_before;
	assert(replicator_net_owned_bytes(net, &graph_before));
	usz payload_before = net.node_payload_bytes;
	usz nodes_before = net.nodes.len();
	usz ports_before = net.ports.len();
	usz wires_before = net.wires.len();
	SlotId next_node = net.nodes.next_id;
	SlotId next_port = net.ports.next_id;
	SlotId next_wire = net.wires.next_id;
	Port[8] ports;
	foreach (index, endpoint : endpoints) { ports[index] = *net.ports.get_ref(endpoint); }
	ulong available = execution.metadata_available_bytes.load();
	ulong dynamic = execution.metadata_dynamic_bytes.load();
	usz admission = 2 * original_payload;
	assert(available > admission);
	// A competing metadata owner leaves exactly one byte less than the
	// conservative payload peak, without reducing the graph-only size limit.
	usz competing = (usz)available - admission + 1;
	assert(execution.try_charge_metadata(competing));
	defer execution.release_metadata_charge(competing);
	assert(execution.metadata_available_bytes.load() == admission - 1);
	DeltaReductionResult refused;
	assert(delta_serial_pair(net, replicator, &execution.config, &refused, 0) == -1);
	assert(refused.status == DELTA_REDUCTION_METADATA_LIMIT && refused.steps == 0);
	assert(net.nodes.contains_ref(replicator) && net.nodes.contains_ref(fan)
		&& net.nodes.contains_ref(first_eraser) && net.nodes.contains_ref(second_eraser));
	assert(net.nodes.next_id == next_node && net.ports.next_id == next_port
		&& net.wires.next_id == next_wire);
	assert(net.nodes.len() == nodes_before && net.ports.len() == ports_before
		&& net.wires.len() == wires_before && net.node_payload_bytes == payload_before);
	foreach (index, endpoint : endpoints)
	{
		assert(net.ports.contains_ref(endpoint) && net.wires.contains_ref(ports[index].wire_id));
		Port* current = net.ports.get_ref(endpoint);
		assert(current.node_id == ports[index].node_id
			&& current.wire_id == ports[index].wire_id
			&& current.slot.type == ports[index].slot.type
			&& current.polarity == ports[index].polarity);
		assert(delta_net_peer(net, endpoint) == endpoints[index ^ 1]);
	}
	usz graph_after;
	assert(replicator_net_owned_bytes(net, &graph_after) && graph_after == graph_before);
	assert(execution.published_graph_bytes == graph_before && execution.staged_graph_bytes == 0);
	assert(execution.metadata_available_bytes.load() == admission - 1
		&& execution.metadata_dynamic_bytes.load() == dynamic + competing);
	assert(validate_net(net));
	execution.release_metadata_charge(1);
	competing--;
	assert(execution.metadata_available_bytes.load() == admission);
	DeltaReductionResult accepted;
	assert(delta_serial_pair(net, replicator, &execution.config, &accepted, 0) == 1);
	assert(accepted.steps == 1 && accepted.counters.fan_replication == 1);
	assert(!net.nodes.contains_ref(replicator) && !net.nodes.contains_ref(fan)
		&& !net.ports.contains_ref(endpoints[0]) && !net.ports.contains_ref(endpoints[1])
		&& !net.wires.contains_ref(ports[0].wire_id));
	NetRef left_copy = net.ports.get_ref(endpoints[6]).node_id;
	NetRef right_copy = net.ports.get_ref(endpoints[7]).node_id;
	assert(left_copy != right_copy && net.nodes.get_ref(left_copy).type == REPLICATOR
		&& net.nodes.get_ref(right_copy).type == REPLICATOR);
	assert(net.nodes.get_ref(left_copy).agent.replicator.auxiliaries.len == 2
		&& net.nodes.get_ref(right_copy).agent.replicator.auxiliaries.len == 2);
	for (usz index = 2; index < endpoints.len; index++)
	{
		assert(net.ports.contains_ref(endpoints[index])
			&& net.ports.get_ref(endpoints[index]).wire_id == ports[index].wire_id
			&& delta_net_peer(net, endpoints[index]) == endpoints[index ^ 1]);
	}
	assert(validate_net(net));
	assert(net.node_payload_bytes == payload_before + original_payload);
	assert(replicator_net_owned_bytes(net, &graph_after)
		&& graph_after == graph_before + original_payload,
		"Core replication must grow only auxiliary payload, not retained arena pages");
	assert(execution.published_graph_bytes == graph_after && execution.staged_graph_bytes == 0
		&& execution.observation_allowed() && !execution.runtime.failed);
	assert(execution.metadata_dynamic_bytes.load() == dynamic + competing
		&& execution.metadata_available_bytes.load() == admission - original_payload,
		"Settlement must retain the new arrays and return only the unused peak admission");
	execution.release_metadata_charge(competing);
	competing = 0;
	usz host = execution.host.retained_static_bytes_unlocked();
	assert(execution.metadata_available_bytes.load() == available - original_payload);
	assert(execution.metadata_available_bytes.load() + execution.metadata_dynamic_bytes.load()
		== (ulong)(execution.config.max_metadata_bytes - graph_after - host - execution.effect_control_bytes));
}

struct StableSlotC08WaveSettlement
{
	DeltaNetExecution* execution;
	DeltaCpuPool* pool;
	NetRef[2] identities;
	usz settled;
	bool fail;
}

fn DeltaReductionStatus stable_slot_c08_wave_reserve(Net* net, usz bytes, void* context)
{
	StableSlotC08WaveSettlement* state = (StableSlotC08WaveSettlement*)context;
	assert(bytes == 0 && state.execution.metadata_available_bytes.load() == 0);
	foreach (reference : state.identities) assert(net.nodes.contains_ref(reference));
	return delta_net_reserve_execution_core_payload(net, bytes, state.execution);
}

fn DeltaReductionStatus stable_slot_c08_wave_settle(Net* net, usz bytes, void* context)
{
	StableSlotC08WaveSettlement* state = (StableSlotC08WaveSettlement*)context;
	assert(bytes == 0 && net.nodes.has_coordinator());
	assert(state.pool.active.load() == 0 && state.pool.finished == 2);
	assert(net.nodes.lifecycle().claimed == 0 && net.ports.lifecycle().claimed == 0
		&& net.wires.lifecycle().claimed == 0);
	foreach (reference : state.identities) assert(!net.nodes.contains_ref(reference));
	assert(state.execution.metadata_available_bytes.load() == 0,
		"Worker publication and retirement must not expose payload credit before settlement");
	state.settled++;
	if (state.fail) return DELTA_REDUCTION_METADATA_LIMIT;
	return delta_net_settle_execution_core_payload(net, bytes, state.execution);
}

fn void stable_slot_c08_check_wave_settlement(bool coordinator, bool fail = false)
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
	Net* net = &execution.net;
	DeltaCpuPool pool;
	assert(delta_cpu_start(&pool, 2, 2, mem));
	defer delta_cpu_stop(&pool);
	pool.net = net;
	StableSlotC08WaveSettlement state = { .execution = &execution, .pool = &pool, .fail = fail };
	// Construct two disjoint unary identities on a shared collector, as in the
	// existing mixed CPU-wave witness. Account fixture ownership before admission.
	NetRef collector = new_practical_agent(net, ARRAY_AGENT, 2);
	NetRef root = new_interface(net, RESOURCE_ROOT, "");
	PracticalAgent* array = &net.nodes.get_ref(collector).agent.practical;
	connect(net, net.interfaces.get_ref(root).port, array.principal);
	NetRef[2] values;
	long[1] deltas = { 0 };
	foreach (index, &reference : state.identities)
	{
		*reference = new_replicator(net, 0, deltas[..], UNPAIRED, PARENT);
		values[index] = new_practical_agent(net, I64_AGENT, 0, 0, (uint)mitos::TYPE_ID_I64, 20 + (long)index);
		Replicator* rep = &net.nodes.get_ref(*reference).agent.replicator;
		connect(net, rep.principal, array.auxiliaries[index]);
		connect(net, rep.auxiliaries[0], net.nodes.get_ref(values[index]).agent.practical.principal);
	}
	assert(validate_net(net) && execution.reconcile_graph_budget());
	usz graph_before;
	assert(replicator_net_owned_bytes(net, &graph_before));
	usz competing = (usz)execution.metadata_available_bytes.load();
	assert(competing > 2 * (usz)NetRef::size && execution.try_charge_metadata(competing));
	defer execution.release_metadata_charge(competing);
	DeltaReductionConfig config = execution.config;
	config.reserve_core_payload = &stable_slot_c08_wave_reserve;
	config.settle_core_payload = &stable_slot_c08_wave_settle;
	config.core_payload_context = &state;
	foreach (index, reference : state.identities)
		assert(delta_cpu_job(net, reference, net.nodes.get_ref(reference), &config, &pool.jobs[index]));
	pool.count = 2;
	if (coordinator) delta_serial_coordinator_begin(net);
	DeltaReductionResult reduced;
	int action = delta_cpu_wave(&pool, &config, &reduced, 0);
	bool retained_coordinator = net.nodes.has_coordinator();
	if (coordinator) delta_serial_coordinator_end(net);
	assert(retained_coordinator == coordinator);
	assert(state.settled == 1 && reduced.steps == 2 && reduced.cpu.rewrites == 2);
	foreach (index, port : array.auxiliaries)
		assert(delta_net_peer(net, port) == net.nodes.get_ref(values[index]).agent.practical.principal);
	assert(validate_net(net));
	if (fail)
	{
		assert(action == -1 && reduced.status == DELTA_REDUCTION_METADATA_LIMIT
			&& reduced.core_payload_settlement_failed,
			"A joined mutation with failed settlement must never advertise ordinary progress");
		assert(execution.metadata_available_bytes.load() == 0);
		return;
	}
	assert(action == 1 && !reduced.core_payload_settlement_failed);
	usz released = 2 * (usz)NetRef::size;
	assert(execution.published_graph_bytes == graph_before - released
		&& execution.metadata_available_bytes.load() == released
		&& execution.staged_graph_bytes == 0);
	// Spend the refund immediately through the production admission contract,
	// without graph reconciliation, drive(), or another unrelated stage cleanup.
	assert(!execution.try_charge_metadata(released + 1));
	assert(execution.config.reserve_core_payload(net, released,
		execution.config.core_payload_context) == DELTA_REDUCTION_DONE);
	assert(execution.metadata_available_bytes.load() == 0);
	NetRef next = new_replicator(net, 0, deltas[..], UNPAIRED, PARENT);
	NetRef last = new_replicator(net, 0, deltas[..], UNPAIRED, CHILD);
	Replicator* first_rep = &net.nodes.get_ref(next).agent.replicator;
	Replicator* last_rep = &net.nodes.get_ref(last).agent.replicator;
	connect(net, first_rep.principal, last_rep.principal);
	connect(net, first_rep.auxiliaries[0], last_rep.auxiliaries[0]);
	assert(execution.config.settle_core_payload(net, released,
		execution.config.core_payload_context) == DELTA_REDUCTION_DONE);
	assert(execution.published_graph_bytes == graph_before
		&& execution.metadata_available_bytes.load() == 0 && validate_net(net),
		"Only the actual freed auxiliary bytes may fund subsequent payload publication");
}

fn void stable_slot_c08_joined_wave_refunds_payload_before_next_admission() @test
{
	stable_slot_c08_check_wave_settlement(false);
	stable_slot_c08_check_wave_settlement(true);
}

fn void stable_slot_c08_joined_wave_settlement_failure_is_terminal() @test
{
	stable_slot_c08_check_wave_settlement(false, true);
}

struct StableSlotC08FrontierSettlement
{
	NetRef earlier;
	usz earlier_commits;
	usz settlements;
}

fn DeltaLeafResult stable_slot_c08_ordered_frontier_leaf(
	Net* net, NetRef incoming, bool commit, void* context
)
{
	StableSlotC08FrontierSettlement* state = (StableSlotC08FrontierSettlement*)context;
	NetRef reference = net.ports.get_ref(incoming).node_id;
	Node* node = net.nodes.get_ref(reference);
	if (reference == state.earlier)
	{
		if (!commit) return { .status = DELTA_LEAF_REWRITE };
		state.earlier_commits++;
		return { .status = DELTA_LEAF_ERROR, .diagnostic = "ordered earlier failure" };
	}
	assert(!commit);
	if (node.type == ARRAY_AGENT)
	{
		return { .status = DELTA_LEAF_BLOCKED,
			.demand_port = node.agent.practical.auxiliaries[0],
			.demand_ports = node.agent.practical.auxiliaries };
	}
	return { .status = DELTA_LEAF_DONE };
}

fn DeltaReductionStatus stable_slot_c08_frontier_reserve(Net* net, usz bytes, void* context)
{
	return DELTA_REDUCTION_DONE;
}

fn DeltaReductionStatus stable_slot_c08_frontier_settle(Net* net, usz bytes, void* context)
{
	StableSlotC08FrontierSettlement* state = (StableSlotC08FrontierSettlement*)context;
	state.settlements++;
	return DELTA_REDUCTION_METADATA_LIMIT;
}

fn void stable_slot_c08_frontier_preserves_prepublication_error_order_but_closes_failed_settlement() @test
{
	for (usz scenario = 0; scenario < 2; scenario++)
	{
		bool prepublication = scenario == 0;
		Net net;
		net.init();
		defer net.free();
		StableSlotC08FrontierSettlement state;
		NetRef collector = new_practical_agent(&net, ARRAY_AGENT, 2);
		NetRef root = new_interface(&net, ROOT, "");
		PracticalAgent* array = &net.nodes.get_ref(collector).agent.practical;
		connect(&net, net.interfaces.get_ref(root).port, array.principal);
		state.earlier = new_practical_agent(&net, I64_AGENT, 0);
		connect(&net, array.auxiliaries[0], net.nodes.get_ref(state.earlier).agent.practical.principal);
		// The second demand exposes an administrative unpaired merge, not an
		// allocation-free worker identity. Signed overflow rejects before publish.
		long[1] outer_deltas = { prepublication ? long::max : 1 };
		long[1] inner_deltas = { 1 };
		NetRef outer = new_replicator(&net, 0, outer_deltas[..], UNPAIRED, PARENT);
		NetRef inner = new_replicator(&net, 0, inner_deltas[..], UNPAIRED, PARENT);
		NetRef value = new_practical_agent(&net, I64_AGENT, 0);
		Replicator* a = &net.nodes.get_ref(outer).agent.replicator;
		Replicator* b = &net.nodes.get_ref(inner).agent.replicator;
		NetRef retained_auxiliary = b.auxiliaries[0];
		connect(&net, array.auxiliaries[1], a.principal);
		connect(&net, a.auxiliaries[0], b.principal);
		connect(&net, retained_auxiliary, net.nodes.get_ref(value).agent.practical.principal);
		assert(validate_net(&net));
		DeltaReductionResult reduced = delta_reduce_net_cpu(&net, root, {
			.workers = 2, .cpu_batch_size = 2, .max_steps = 16,
			.max_nodes = 256, .max_metadata_bytes = 8 * 1024 * 1024,
			.leaf = &stable_slot_c08_ordered_frontier_leaf, .leaf_context = &state,
			.reserve_core_payload = &stable_slot_c08_frontier_reserve,
			.settle_core_payload = &stable_slot_c08_frontier_settle,
			.core_payload_context = &state,
		}, mem);
		defer reduced.deinit();
		if (prepublication)
		{
			assert(reduced.status == DELTA_REDUCTION_RULE_ERROR
				&& reduced.diagnostic == "ordered earlier failure");
			assert(state.earlier_commits == 1 && state.settlements == 0 && reduced.steps == 0);
			assert(net.nodes.contains_ref(inner) && !reduced.core_payload_settlement_failed,
				"Speculative merge overflow must not replace the earlier ordered error");
		}
		else
		{
			assert(reduced.status == DELTA_REDUCTION_METADATA_LIMIT
				&& reduced.core_payload_settlement_failed);
			assert(state.earlier_commits == 0 && state.settlements == 1
				&& reduced.steps == 1 && reduced.counters.unpaired_merge == 1);
			assert(!net.nodes.contains_ref(inner)
				&& net.ports.get_ref(retained_auxiliary).node_id == outer,
				"Published merge settlement failure must stop before another mutation");
		}
		assert(validate_net(&net));
	}
}

fn bool stable_slot_c07_cancel_workspace_probe(void* context)
{
	return true;
}

fn void stable_slot_c07_serial_workspace_admission_and_result_lifetime() @test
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
	Net* net = &execution.net;
	DeltaReductionConfig config = execution.config;
	config.cancelled = &stable_slot_c07_cancel_workspace_probe;
	ulong available = execution.metadata_available_bytes.load();
	ulong dynamic = execution.metadata_dynamic_bytes.load();
	usz committed = execution.reservation_metadata_committed;
	usz graph_before;
	assert(replicator_net_owned_bytes(net, &graph_before));
	SlotId next_node = net.nodes.next_id;
	SlotId next_port = net.ports.next_id;
	SlotId next_wire = net.wires.next_id;
	usz nodes = net.nodes.len();
	usz ports = net.ports.len();
	usz wires = net.wires.len();
	NetRef root_port = net.interfaces.get_ref(execution.root).port;
	NetRef root_peer = delta_net_peer(net, root_port);
	for (usz missing = 0; missing < 2; missing++)
	{
		DeltaReductionConfig unpaired = config;
		if (missing == 0) { unpaired.reserve_workspace = null; }
		else { unpaired.release_workspace = null; }
		DeltaReductionResult refused = delta_reduce_net(net, execution.root, unpaired);
		assert(refused.status == DELTA_REDUCTION_RULE_ERROR && refused.steps == 0
			&& !refused.diagnostic_buffer.len,
			"An incomplete workspace contract must fail before allocating a diagnostic");
		refused.deinit();
		assert(execution.metadata_available_bytes.load() == available
			&& execution.metadata_dynamic_bytes.load() == dynamic
			&& execution.reservation_metadata_committed == committed);
	}
	usz competing = (usz)available - 511;
	assert(execution.try_charge_native_metadata(competing));
	DeltaReductionResult refused = delta_reduce_net(net, execution.root, config);
	assert(refused.status == DELTA_REDUCTION_METADATA_LIMIT && refused.steps == 0
		&& !refused.diagnostic_buffer.len);
	refused.deinit();
	assert(execution.metadata_available_bytes.load() == 511
		&& execution.metadata_dynamic_bytes.load() == dynamic + competing
		&& execution.reservation_metadata_committed == committed);
	execution.release_metadata_charge(competing);

	DeltaReductionResult result = delta_reduce_net(net, execution.root, config);
	defer result.deinit();
	assert(result.status == DELTA_REDUCTION_CANCELLED && result.steps == 0
		&& result.diagnostic.len > 0 && result.diagnostic_buffer.len == 512);
	assert(execution.metadata_available_bytes.load() == available - 512
		&& execution.metadata_dynamic_bytes.load() == dynamic + 512
		&& execution.reservation_metadata_committed == committed + 512,
		"The reducer's returned diagnostic must retain its allocation credit");

	usz walk_bytes;
	assert(delta_serial_walk_bytes((usz)net.ports.next_id + 1,
		(usz)net.nodes.next_id, true, &walk_bytes));
	usz walk_credit = walk_bytes - 512;
	assert(walk_credit > 0 && available > walk_bytes);
	competing = (usz)available - 512 - walk_credit + 1;
	assert(execution.try_charge_native_metadata(competing));
	DeltaSerialWalk walk;
	assert(!delta_serial_walk_init(net, &walk, &config, &result));
	assert(result.status == DELTA_REDUCTION_METADATA_LIMIT && !walk.allocator);
	assert(execution.metadata_available_bytes.load() == walk_credit - 1
		&& execution.reservation_metadata_committed == committed + 512);
	execution.release_metadata_charge(1);
	competing--;
	assert(delta_serial_walk_init(net, &walk, &config, &result));
	assert(execution.metadata_available_bytes.load() == 0
		&& execution.metadata_dynamic_bytes.load() == dynamic + competing + walk_bytes
		&& execution.reservation_metadata_committed == committed + walk_bytes,
		"The walk estimate already includes the diagnostic: exact admission must not charge it twice");
	assert(!execution.try_charge_native_metadata(1));
	config.reserve_workspace = null;
	config.release_workspace = null;
	config.workspace_context = null;
	walk.free();
	assert(execution.metadata_available_bytes.load() == walk_credit
		&& execution.reservation_metadata_committed == committed + 512,
		"Walk disposal must refund through its original owner, not the changed config");
	execution.release_metadata_charge(competing);
	config = execution.config;

	usz validation_bytes = net.nodes.live_count * 2 * (usz)ObservableOriginArity::size
		+ (usz)net.ports.next_id;
	usz owner_slots = 0;
	for (SlotId id = 0; id < net.nodes.next_id; id++)
	{
		if (!net.nodes.contains_id(id)) continue;
		Node* node = net.nodes.get_ref_id(id);
		if (!is_practical_agent_type(node.type)
			|| node.agent.practical.storage == mitos_storage::INVALID_STORAGE_HANDLE) continue;
		usz owner = (usz)node.agent.practical.storage.id;
		if (owner_slots <= owner) owner_slots = owner + 1;
	}
	validation_bytes += owner_slots;
	assert(validation_bytes > 0 && available > validation_bytes + 512);
	competing = (usz)available - 512 - validation_bytes + 1;
	assert(execution.try_charge_native_metadata(competing));
	assert(!delta_serial_checkpoint(net, execution.root, &config, &result, 512));
	assert(result.status == DELTA_REDUCTION_METADATA_LIMIT
		&& execution.metadata_available_bytes.load() == validation_bytes - 1
		&& execution.reservation_metadata_committed == committed + 512);
	execution.release_metadata_charge(1);
	competing--;
	assert(delta_serial_checkpoint(net, execution.root, &config, &result, 512));
	assert(execution.metadata_available_bytes.load() == validation_bytes
		&& execution.metadata_dynamic_bytes.load() == dynamic + competing + 512
		&& execution.reservation_metadata_committed == committed + 512,
		"Successful validation must release all temporary arrays before returning");
	execution.release_metadata_charge(competing);
	usz graph_after;
	assert(replicator_net_owned_bytes(net, &graph_after) && graph_after == graph_before);
	assert(net.nodes.next_id == next_node && net.ports.next_id == next_port
		&& net.wires.next_id == next_wire && net.nodes.len() == nodes
		&& net.ports.len() == ports && net.wires.len() == wires
		&& net.interfaces.get_ref(execution.root).port == root_port
		&& delta_net_peer(net, root_port) == root_peer && validate_net(net),
		"Workspace admission failure and cancellation must preserve graph generations and connectivity");
	// Only the diagnostic is live now; a native producer cannot spend its credit.
	assert(!execution.try_charge_native_metadata((usz)available - 511));
	execution.config.reserve_workspace = null;
	execution.config.release_workspace = null;
	execution.config.workspace_context = null;
	result.deinit();
	assert(execution.metadata_available_bytes.load() == available
		&& execution.metadata_dynamic_bytes.load() == dynamic
		&& execution.reservation_metadata_committed == committed);
	result.deinit();
	assert(execution.metadata_available_bytes.load() == available
		&& execution.metadata_dynamic_bytes.load() == dynamic
		&& execution.reservation_metadata_committed == committed,
		"Repeated result disposal must not refund diagnostic credit twice");
}

struct StableSlotC08PoolWorkspace
{
	DeltaNetExecution* execution;
	TrackingAllocator* tracker;
	NetRef[2] identities;
	usz available;
	usz committed;
	usz pool_bytes;
	usz walk_bytes;
	usz settlements;
	usz pool_refunds;
}

fn DeltaLeafResult stable_slot_c08_workspace_collector(
	Net* net, NetRef incoming, bool commit, void* context
)
{
	assert(!commit);
	Node* node = net.nodes.get_ref(net.ports.get_ref(incoming).node_id);
	if (node.type == ARRAY_AGENT)
	{
		foreach (port : node.agent.practical.auxiliaries)
		{
			if (net.nodes.get_ref(net.ports.get_ref(delta_net_peer(net, port)).node_id).type != I64_AGENT)
			{
				return { .status = DELTA_LEAF_BLOCKED, .demand_port = port,
					.demand_ports = node.agent.practical.auxiliaries };
			}
		}
	}
	return { .status = DELTA_LEAF_DONE };
}

fn DeltaReductionStatus stable_slot_c08_workspace_wave_settle(Net* net, usz bytes, void* context)
{
	StableSlotC08PoolWorkspace* state = (StableSlotC08PoolWorkspace*)context;
	assert(bytes == 0 && net.nodes.has_coordinator());
	assert(net.nodes.lifecycle().claimed == 0 && net.ports.lifecycle().claimed == 0
		&& net.wires.lifecycle().claimed == 0);
	foreach (reference : state.identities) assert(!net.nodes.contains_ref(reference));
	assert(state.execution.reservation_metadata_committed
		== state.committed + state.pool_bytes + state.walk_bytes);
	assert(state.execution.metadata_available_bytes.load()
		== state.available - state.pool_bytes - state.walk_bytes,
		"Worker quiescence must not refund the still-live pool, stacks, walk or diagnostic");
	assert(!state.execution.try_charge_native_metadata(
		state.available - state.pool_bytes - state.walk_bytes + 1));
	state.settlements++;
	return delta_net_settle_execution_core_payload(net, bytes, state.execution);
}

fn DeltaReductionStatus stable_slot_c08_workspace_wave_reserve(Net* net, usz bytes, void* context)
{
	StableSlotC08PoolWorkspace* state = (StableSlotC08PoolWorkspace*)context;
	return delta_net_reserve_execution_core_payload(net, bytes, state.execution);
}

fn bool stable_slot_c08_pool_workspace_reserve(usz bytes, void* context)
{
	StableSlotC08PoolWorkspace* state = (StableSlotC08PoolWorkspace*)context;
	return delta_net_reserve_execution_workspace(bytes, state.execution);
}

fn void stable_slot_c08_pool_workspace_release(usz bytes, void* context)
{
	StableSlotC08PoolWorkspace* state = (StableSlotC08PoolWorkspace*)context;
	if (bytes == state.pool_bytes)
	{
		assert(state.settlements == 1 && state.pool_refunds == 0);
		assert(state.tracker.allocation_count() == 1 && state.tracker.allocated() == 512,
			"Pool credit cannot be refunded before stop/join frees the worker and job arrays");
		assert(state.execution.metadata_available_bytes.load()
			== state.available + 2 * (usz)NetRef::size - state.pool_bytes - 512);
		state.pool_refunds++;
	}
	delta_net_release_execution_workspace(bytes, state.execution);
}

fn void stable_slot_c08_cpu_workspace_survives_joined_wave_until_pool_stop() @test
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
	Net* net = &execution.net;
	TrackingAllocator tracker;
	tracker.init(mem);
	defer tracker.free();
	StableSlotC08PoolWorkspace state = { .execution = &execution, .tracker = &tracker };
	NetRef collector = new_practical_agent(net, ARRAY_AGENT, 2);
	net.interfaces.get_ref(execution.root).type = RESOURCE_ROOT;
	NetRef root = new_interface(net, ROOT, "");
	PracticalAgent* array = &net.nodes.get_ref(collector).agent.practical;
	connect(net, net.interfaces.get_ref(root).port, array.principal);
	NetRef[2] values;
	long[1] deltas = { 0 };
	foreach (index, &reference : state.identities)
	{
		*reference = new_replicator(net, 0, deltas[..], UNPAIRED, PARENT);
		values[index] = new_practical_agent(net, I64_AGENT, 0, 0, (uint)mitos::TYPE_ID_I64, 20 + (long)index);
		Replicator* rep = &net.nodes.get_ref(*reference).agent.replicator;
		connect(net, rep.principal, array.auxiliaries[index]);
		connect(net, rep.auxiliaries[0], net.nodes.get_ref(values[index]).agent.practical.principal);
	}
	assert(validate_net(net) && execution.reconcile_graph_budget());
	usz graph_before;
	assert(replicator_net_owned_bytes(net, &graph_before));
	ulong dynamic = execution.metadata_dynamic_bytes.load();
	state.available = (usz)execution.metadata_available_bytes.load();
	state.committed = execution.reservation_metadata_committed;
	state.pool_bytes = 2 * ((usz)DeltaCpuWorker::size + DELTA_CPU_STACK_BYTES)
		+ 2 * (usz)DeltaCpuJob::size + (usz)DeltaCpuPool::size
		// GP-F02: bag records plus bag index storage (capacity 2 over 2 workers
		// gives one index slot per lane) are admitted with the job array.
		+ 2 * (usz)DeltaCpuWorkBag::size + 2 * (usz)usz::size;
	assert(delta_serial_walk_bytes((usz)net.ports.next_id + 1,
		(usz)net.nodes.next_id, true, &state.walk_bytes));
	DeltaReductionConfig config = execution.config;
	config.workers = 2;
	config.cpu_batch_size = 2;
	config.leaf = &stable_slot_c08_workspace_collector;
	config.leaf_context = &state;
	config.prepare_leaf = null;
	config.reserve_core_payload = &stable_slot_c08_workspace_wave_reserve;
	config.settle_core_payload = &stable_slot_c08_workspace_wave_settle;
	config.core_payload_context = &state;
	config.reserve_workspace = &stable_slot_c08_pool_workspace_reserve;
	config.release_workspace = &stable_slot_c08_pool_workspace_release;
	config.workspace_context = &state;
	usz competing = state.available - state.pool_bytes + 1;
	assert(execution.try_charge_native_metadata(competing));
	DeltaReductionResult refused = delta_reduce_net_cpu(net, root, config, &tracker);
	assert(refused.status == DELTA_REDUCTION_METADATA_LIMIT && refused.steps == 0
		&& refused.cpu.workers_started == 0 && state.settlements == 0);
	refused.deinit();
	assert(tracker.allocation_count() == 0 && state.pool_refunds == 0);
	foreach (index, reference : state.identities)
	{
		assert(net.nodes.contains_ref(reference));
		Replicator* rep = &net.nodes.get_ref(reference).agent.replicator;
		assert(delta_net_peer(net, array.auxiliaries[index]) == rep.principal
			&& delta_net_peer(net, rep.auxiliaries[0])
				== net.nodes.get_ref(values[index]).agent.practical.principal);
	}
	usz graph_after;
	assert(replicator_net_owned_bytes(net, &graph_after) && graph_after == graph_before);
	assert(execution.metadata_available_bytes.load() == state.pool_bytes - 1
		&& execution.metadata_dynamic_bytes.load() == dynamic + competing
		&& execution.reservation_metadata_committed == state.committed && validate_net(net));
	execution.release_metadata_charge(competing);
	DeltaReductionResult result = delta_reduce_net_cpu(net, root, config, &tracker);
	defer result.deinit();
	assert(result.status == DELTA_REDUCTION_DONE && result.cpu.workers_started == 2
		&& result.cpu.workers_used == 2 && result.cpu.rewrites == 2
		&& result.steps == 2 && state.settlements == 1 && state.pool_refunds == 1);
	foreach (index, port : array.auxiliaries)
		assert(delta_net_peer(net, port) == net.nodes.get_ref(values[index]).agent.practical.principal);
	usz released = 2 * (usz)NetRef::size;
	assert(replicator_net_owned_bytes(net, &graph_after) && graph_after == graph_before - released);
	assert(execution.metadata_available_bytes.load() == state.available + released - 512
		&& execution.metadata_dynamic_bytes.load() == dynamic + 512
		&& execution.reservation_metadata_committed == state.committed + 512,
		"Returning after worker stop must refund the pool and walk, retaining only the result diagnostic");
	result.deinit();
	result.deinit();
	assert(tracker.allocation_count() == 0 && state.pool_refunds == 1);
	assert(execution.metadata_available_bytes.load() == state.available + released
		&& execution.metadata_dynamic_bytes.load() == dynamic
		&& execution.reservation_metadata_committed == state.committed);
	assert(execution.metadata_available_bytes.load() + execution.metadata_dynamic_bytes.load()
		== (ulong)(execution.config.max_metadata_bytes - graph_after
			- execution.host.retained_static_bytes_unlocked() - execution.effect_control_bytes) && validate_net(net));
}

fn void stable_slot_c07_workspace_growth_uses_exact_credit_when_spare_is_unavailable() @test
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
	Net* net = &execution.net;
	DeltaReductionConfig config = execution.config;
	config.cancelled = &stable_slot_c07_cancel_workspace_probe;
	DeltaReductionResult result = delta_reduce_net(net, execution.root, config);
	defer result.deinit();
	assert(result.status == DELTA_REDUCTION_CANCELLED);
	DeltaSerialWalk walk;
	assert(delta_serial_walk_init(net, &walk, &config, &result));
	defer if (walk.allocator) walk.free();

	NetRef retained_root = new_interface(net, RESOURCE_ROOT, "");
	NetRef retained_value = new_practical_agent(net, I64_AGENT, 0, 0,
		(uint)mitos::TYPE_ID_I64, 7);
	connect(net, net.interfaces.get_ref(retained_root).port,
		net.nodes.get_ref(retained_value).agent.practical.principal);
	assert(validate_net(net) && execution.reconcile_graph_budget());
	usz exact;
	assert(delta_serial_walk_bytes((usz)net.ports.next_id + 1,
		(usz)net.nodes.next_id, true, &exact));
	usz needed = exact - 512;
	usz prior_walk = walk.workspace_bytes;
	assert(needed > prior_walk);
	usz available = (usz)execution.metadata_available_bytes.load();
	usz competing = available + prior_walk - needed;
	assert(execution.try_charge_native_metadata(competing));
	defer execution.release_metadata_charge(competing);
	usz nodes_before = net.nodes.len();
	usz ports_before = net.ports.len();
	usz wires_before = net.wires.len();
	NetRef root_peer = delta_net_peer(net, net.interfaces.get_ref(execution.root).port);
	// Optional geometric spare capacity is not a reason to reject a workspace
	// whose actual requirement fits beside already admitted native ownership.
	assert(delta_serial_walk_init(net, &walk, &config, &result));
	assert(execution.metadata_available_bytes.load() == 0);
	assert(net.nodes.len() == nodes_before && net.ports.len() == ports_before
		&& net.wires.len() == wires_before && net.nodes.contains_ref(retained_value)
		&& delta_net_peer(net, net.interfaces.get_ref(execution.root).port) == root_peer
		&& validate_net(net));
	walk.free();
	assert(execution.metadata_available_bytes.load() == needed);
}
