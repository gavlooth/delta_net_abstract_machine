module delta_net_abstract_machine::executable_net_test;

import delta_net_abstract_machine;
import delta_net_abstract_machine::mitos_storage;
import std::io;
import std::atomic::types;
import std::thread;

fn void assert_net_result(String source, String expected,
 DeltaReductionStatus expected_status = DELTA_REDUCTION_DONE) @private
{
 mitos::MitosParseResult parsed = mitos::parse_program(source, mem);
 defer parsed.deinit();
 assert(parsed.ok());
 mitos::DeltaProgramBuildResult lowered = mitos::lower_delta_program(&parsed.program, mem);
 defer lowered.deinit();
 assert(lowered.ok());
 DeltaNetCompileResult compiled = delta_net_abstract_machine::compile_delta_nets(&lowered.program, &parsed.program, mem);
 defer compiled.deinit();
 foreach (diagnostic : compiled.diagnostics) { io::eprintfn("net compile: %s", diagnostic.message); }
 assert(compiled.ok());
 DeltaNetExecution execution;
 defer execution.deinit();
 bool initialized = execution.init(&lowered.program, &compiled.image, mem);
 if (!initialized) { io::eprintfn("net initialization: %s", execution.runtime.diagnostic.message); }
 assert(initialized);
 DeltaReductionStatus status = execution.drive();
 if (status != expected_status)
 {
  io::eprintfn("net reduction: %s; %s", execution.reduction.diagnostic, execution.runtime.diagnostic.message);
 }
 assert(status == expected_status);
 if (status != DELTA_REDUCTION_DONE) { return; }
 if (execution.formatted != expected) { io::eprintfn("net result: %s; expected: %s", execution.formatted, expected); }
 assert(execution.formatted == expected);
 // This is an architectural execution contract: calling a source method must
 // perform substitution in the graph, not evaluate a body and reify its value.
 assert(execution.reduction.counters.beta > 0);
}

fn void effect_control_requires_exact_metadata_admission_and_releases_once() @test
{
 mitos::MitosParseResult parsed = mitos::parse_program("main() of I64: 42 end", mem);
 defer parsed.deinit();
 assert(parsed.ok());
 mitos::DeltaProgramBuildResult lowered = mitos::lower_delta_program(&parsed.program, mem);
 defer lowered.deinit();
 assert(lowered.ok());
 DeltaNetCompileResult compiled = delta_net_abstract_machine::compile_delta_nets(
  &lowered.program, &parsed.program, mem);
 defer compiled.deinit();
 assert(compiled.ok());
 TrackingAllocator tracker;
 tracker.init(mem);
 defer tracker.free();
 DeltaNetExecution execution;
 assert(execution.init(&lowered.program, &compiled.image, &tracker));
 defer execution.deinit();
 usz graph_bytes;
 assert(delta_net_abstract_machine::replicator_net_owned_bytes(&execution.net, &graph_bytes));
 usz control_bytes = (usz)DeltaNetEffectControl::size
  + execution.runtime.effects.authorities.len * (usz)DeltaNetAuthority::size
  + execution.runtime.effects.aliases.len * (usz)DeltaNetAuthorityAlias::size;
 assert(control_bytes > 1 && execution.effect_control_bytes == control_bytes);
 ulong available = execution.metadata_available_bytes.load();
 ulong dynamic = execution.metadata_dynamic_bytes.load();
 usz committed = execution.reservation_metadata_committed;
 sz allocated = tracker.allocated();
 assert(available + dynamic + graph_bytes + execution.host.retained_static_bytes_unlocked()
  + control_bytes == execution.config.max_metadata_bytes,
  "Initial admission must include every live fixed effect-control allocation");
 for (usz cycle = 0; cycle < 2; cycle++)
 {
  assert(execution.runtime.effects.used == 0 && execution.runtime.effects.alias_count == 0
   && execution.runtime.effects.request_count == 0);
  delta_net_abstract_machine::delta_net_effects_deinit(&execution.runtime);
  assert(!execution.runtime.effects && execution.effect_control_bytes == 0);
  assert(execution.metadata_available_bytes.load() == available + control_bytes
   && execution.metadata_dynamic_bytes.load() == dynamic
   && execution.reservation_metadata_committed == committed
   && tracker.allocated() == allocated - (sz)control_bytes,
   "Retiring empty effect control must release exactly its allocation-sized credit");
  sz allocations = tracker.allocation_count();
  delta_net_abstract_machine::delta_net_effects_deinit(&execution.runtime);
  assert(execution.metadata_available_bytes.load() == available + control_bytes
   && execution.metadata_dynamic_bytes.load() == dynamic
   && tracker.allocated() == allocated - (sz)control_bytes
   && tracker.allocation_count() == allocations,
   "Repeated effect-control disposal must not refund the same credit twice");
  usz competing = (usz)available + 1;
  assert(execution.try_charge_native_metadata(competing));
  assert(execution.metadata_available_bytes.load() == control_bytes - 1);
  assert(!delta_net_abstract_machine::delta_net_effects_init(&execution.runtime));
  assert(!execution.runtime.effects && execution.effect_control_bytes == 0
   && !execution.runtime.failed
   && execution.metadata_available_bytes.load() == control_bytes - 1
   && execution.metadata_dynamic_bytes.load() == dynamic + competing
   && execution.reservation_metadata_committed == committed
   && tracker.allocated() == allocated - (sz)control_bytes
   && tracker.allocation_count() == allocations,
   "One-short effect admission must retain neither allocation nor metadata credit");
  execution.release_metadata_charge(1);
  competing--;
  assert(delta_net_abstract_machine::delta_net_effects_init(&execution.runtime));
  assert(execution.runtime.effects && execution.effect_control_bytes == control_bytes
   && execution.metadata_available_bytes.load() == 0
   && execution.metadata_dynamic_bytes.load() == dynamic + competing
   && execution.reservation_metadata_committed == committed
   && tracker.allocated() == allocated,
   "Exact effect-control admission must retain its static credit until disposal");
  assert(!execution.try_charge_native_metadata(1));
  execution.release_metadata_charge(competing);
  assert(execution.metadata_available_bytes.load() == available
   && execution.metadata_dynamic_bytes.load() == dynamic);
 }
 assert(execution.drive() == DELTA_REDUCTION_DONE);
 assert(execution.formatted == "42");
 assert(execution.deinit());
 assert(!execution.runtime.effects && execution.effect_control_bytes == 0
  && execution.metadata_dynamic_bytes.load() == 0
  && execution.reservation_metadata_committed == 0
  && tracker.allocated() == 0 && tracker.allocation_count() == 0,
  "Recovered execution teardown must release every effect-control and result owner");
 assert(execution.deinit());
 assert(tracker.allocated() == 0 && tracker.allocation_count() == 0
  && execution.effect_control_bytes == 0 && execution.metadata_dynamic_bytes.load() == 0);
}

fn NetRef advance_to_cell_creation(DeltaNetExecution* execution,
 mitos::TypeId* element, mitos::TypeId* cell_type) @private
{
 ulong step_limit = execution.config.max_steps;
 defer execution.config.max_steps = step_limit;
 while (execution.steps < step_limit)
 {
  for (SlotId id = 0; id < execution.net.nodes.next_id; id++)
  {
   if (!execution.net.nodes.contains_id(id)) { continue; }
   NetRef reference = execution.net.nodes.generation_ref(id);
   Node* node = execution.net.nodes.get_ref(reference);
   if (node.type != NET_OPERATION_AGENT) { continue; }
   PracticalAgent* operation = &node.agent.practical;
   DeltaNetOperation* op = &execution.runtime.image.operations[operation.descriptor];
   if (op.kind != NET_PERFORM
    || delta_net_abstract_machine::delta_net_cells_operation(
     &execution.runtime, op, element, cell_type) != 0) { continue; }
   bool connected = delta_net_abstract_machine::delta_net_peer(
    &execution.net, operation.principal) != delta_net_abstract_machine::INVALID_NET_REF;
   foreach (port : operation.auxiliaries)
   {
    connected = connected && delta_net_abstract_machine::delta_net_peer(
     &execution.net, port) != delta_net_abstract_machine::INVALID_NET_REF;
   }
   if (!connected) { continue; }
   DeltaLeafResult ready = delta_net_abstract_machine::delta_net_cell_rule(
    &execution.runtime, reference, 0, *element, *cell_type, false);
   if (ready.status == DELTA_LEAF_REWRITE) { return reference; }
   assert(!execution.runtime.failed);
  }
  execution.config.max_steps = execution.steps + 1;
  assert(execution.drive(false) == DELTA_REDUCTION_STEP_LIMIT);
 }
 unreachable("Cell creation did not become ready within the execution step limit");
}

fn void cell_root_page_growth_requires_exact_metadata_admission() @test
{
 mitos::MitosParseResult parsed = mitos::parse_program(`effect Cells of T:
 create(initial of T) of Cell of T
 read(cell of Cell of T) of T
 write(cell of Cell of T, value of T) of Unit
 freeze(cell of Cell of T) of T
end
main() of I64 effect Cells of I64:
 first := Cells.create(41)
 value := Cells.freeze(first)
 second := Cells.create(value + 1)
 Cells.freeze(second)
end
`, mem);
 defer parsed.deinit();
 assert(parsed.ok());
 mitos::DeltaProgramBuildResult lowered = mitos::lower_delta_program(&parsed.program, mem);
 defer lowered.deinit();
 assert(lowered.ok());
 DeltaNetCompileResult compiled = delta_net_abstract_machine::compile_delta_nets(
  &lowered.program, &parsed.program, mem);
 defer compiled.deinit();
 assert(compiled.ok());
 DeltaNetExecution execution;
 assert(execution.init(&lowered.program, &compiled.image, mem));
 // This fixture commits and retires graph objects directly between drive
 // calls. Keep it on the unobserved serial reference; production CPU mutation
 // publication is exercised through ordinary source execution instead.
 execution.config.workers = 1;
 mitos::TypeId element;
 mitos::TypeId cell_type;
 NetRef operation = advance_to_cell_creation(&execution, &element, &cell_type);
 DeltaLeafResult budget = delta_net_abstract_machine::delta_net_cell_rule(
  &execution.runtime, operation, 0, element, cell_type, false);
 assert(budget.status == DELTA_LEAF_REWRITE);
 // Occupy the current interface pages, without allocating the next one.
 // These ownership roots hold real values and are removed before evaluation resumes.
 while (execution.net.interfaces.additional_retained_bytes(1) == 0)
 {
  assert(execution.net.ports.try_reserve(2));
  assert(execution.net.wires.try_reserve(1));
  NetRef value = delta_net_abstract_machine::delta_net_new_agent(
   &execution.runtime, I64_AGENT, 0, (uint)mitos::TYPE_ID_I64);
  assert(value != delta_net_abstract_machine::INVALID_NET_REF);
  NetRef root = delta_net_abstract_machine::new_interface(&execution.net, RESOURCE_ROOT, "");
  delta_net_abstract_machine::connect(&execution.net,
   execution.net.interfaces.get_ref(root).port,
   delta_net_abstract_machine::delta_net_principal(&execution.net, value));
 }
 usz root_growth = execution.net.interfaces.additional_retained_bytes(1);
 assert(root_growth != 0 && root_growth != usz::max);
 assert(execution.net.nodes.try_reserve(budget.nodes));
 assert(execution.net.ports.try_reserve(budget.ports + 1));
 assert(execution.net.wires.try_reserve(budget.wires));
 assert(execution.reconcile_graph_budget());
 assert(delta_net_abstract_machine::validate_net(&execution.net));
 DeltaNetEffectPlan warm;
 assert(warm.init(&execution.runtime, budget.nodes));
 warm.deinit();
 ulong available_before_plan = execution.metadata_available_bytes.load();
 assert(delta_net_abstract_machine::delta_net_effect_plan(&warm, &execution.runtime, budget));
 usz plan_charge = (usz)(available_before_plan - execution.metadata_available_bytes.load());
 warm.deinit();
 assert(execution.metadata_available_bytes.load() == available_before_plan);
 usz graph_before;
 assert(delta_net_abstract_machine::replicator_net_owned_bytes(&execution.net, &graph_before));
 usz nodes_before = execution.net.nodes.live_count;
 usz ports_before = execution.net.ports.live_count;
 usz wires_before = execution.net.wires.live_count;
 usz interfaces_before = execution.net.interfaces.live_count;
 usz authorities_before = execution.runtime.effects.used;
 usz aliases_before = execution.runtime.effects.alias_count;
 ulong ordered_before = execution.runtime.effects.ordered_commits;
 usz original_limit = execution.config.max_metadata_bytes;
 usz occupied = original_limit - (usz)execution.metadata_available_bytes.load();
 execution.config.max_metadata_bytes = occupied + plan_charge + root_growth - 1;
 DeltaLeafResult rejected = delta_net_abstract_machine::delta_net_cell_rule(
  &execution.runtime, operation, 0, element, cell_type, true);
 assert(rejected.status == DELTA_LEAF_ERROR && execution.runtime.failed);
 assert(execution.net.nodes.contains_ref(operation));
 assert(execution.net.nodes.live_count == nodes_before);
 assert(execution.net.ports.live_count == ports_before);
 assert(execution.net.wires.live_count == wires_before);
 assert(execution.net.interfaces.live_count == interfaces_before);
 assert(execution.runtime.effects.used == authorities_before);
 assert(execution.runtime.effects.alias_count == aliases_before);
 assert(execution.runtime.effects.ordered_commits == ordered_before);
 assert(execution.retirement_slots_reserved == 0 && execution.staged_graph_bytes == 0);
 usz graph_after;
 assert(delta_net_abstract_machine::replicator_net_owned_bytes(&execution.net, &graph_after));
 assert(graph_after == graph_before);
 assert(execution.net.interfaces.additional_retained_bytes(1) == root_growth);
 assert(execution.metadata_available_bytes.load() + execution.runtime.diagnostic.workspace_bytes
  == plan_charge + root_growth - 1);
 assert(delta_net_abstract_machine::validate_net(&execution.net));
 execution.runtime.diagnostic.deinit();
 execution.runtime.failed = false;
 execution.config.max_metadata_bytes++;
 DeltaLeafResult admitted = delta_net_abstract_machine::delta_net_cell_rule(
  &execution.runtime, operation, 0, element, cell_type, true);
 assert(admitted.status == DELTA_LEAF_REWRITE && !execution.runtime.failed);
 assert(execution.runtime.effects.ordered_commits == ordered_before + 1);
 NetRef first_root = execution.runtime.effects.authorities[authorities_before].root;
 assert(execution.net.interfaces.contains_ref(first_root));
 assert(execution.net.interfaces.live_count == interfaces_before + 1);
 assert(execution.net.interfaces.additional_retained_bytes(1) == 0);
 assert(delta_net_abstract_machine::replicator_net_owned_bytes(&execution.net, &graph_after));
 assert(execution.published_graph_bytes == graph_after);
 assert(execution.metadata_available_bytes.load() + execution.metadata_dynamic_bytes.load()
  == execution.config.max_metadata_bytes - graph_after - execution.host.retained_static_bytes_unlocked()
   - execution.effect_control_bytes);
 for (SlotId id = 0; id < execution.net.interfaces.next_id; id++)
 {
  if (!execution.net.interfaces.contains_id(id)) { continue; }
  NetRef reference = execution.net.interfaces.generation_ref(id);
  InterfacePort* boundary = execution.net.interfaces.get_ref(reference);
  if (boundary.type != RESOURCE_ROOT || reference == first_root) { continue; }
  NetRef value = delta_net_abstract_machine::delta_net_value_at(&execution.net, boundary.port);
  assert(value != delta_net_abstract_machine::INVALID_NET_REF);
  assert(delta_net_abstract_machine::delta_net_destroy_checked(&execution.runtime, null, value));
  execution.net.ports.erase(boundary.port);
  execution.net.interfaces.erase(reference);
 }
 execution.config.max_metadata_bytes = original_limit;
 operation = advance_to_cell_creation(&execution, &element, &cell_type);
 assert(!execution.net.interfaces.contains_ref(first_root));
 usz second_authority = execution.runtime.effects.used;
 admitted = delta_net_abstract_machine::delta_net_cell_rule(
  &execution.runtime, operation, 0, element, cell_type, true);
 assert(admitted.status == DELTA_LEAF_REWRITE && !execution.runtime.failed);
 NetRef second_root = execution.runtime.effects.authorities[second_authority].root;
 assert(second_root.id == first_root.id && second_root.generation > first_root.generation);
 assert(execution.drive() == DELTA_REDUCTION_DONE);
 assert(execution.formatted == "42");
 assert(!execution.net.interfaces.contains_ref(second_root));
 assert(delta_net_abstract_machine::validate_net(&execution.net));
 assert(execution.deinit());
}

fn void foreach_payload_admission_abort_preserves_live_operands() @test
{
 mitos::MitosParseResult parsed = mitos::parse_program(`main():
 ignored := forEach(arrayOf(I64, 1, 2), do(item of I64): item + 1 end)
 42
end
`, mem);
 defer parsed.deinit();
 assert(parsed.ok());
 mitos::DeltaProgramBuildResult lowered = mitos::lower_delta_program(&parsed.program, mem);
 defer lowered.deinit();
 assert(lowered.ok());
 DeltaNetCompileResult compiled = delta_net_abstract_machine::compile_delta_nets(
  &lowered.program, &parsed.program, mem);
 defer compiled.deinit();
 assert(compiled.ok());
 DeltaNetExecution execution;
 assert(execution.init(&lowered.program, &compiled.image, mem));
 execution.config.workers = 1; // Direct graph surgery uses the serial reference.
 ulong step_limit = execution.config.max_steps;
 NetRef operation = delta_net_abstract_machine::INVALID_NET_REF;
 DeltaLeafResult budget;
 while (operation == delta_net_abstract_machine::INVALID_NET_REF && execution.steps < step_limit)
 {
  for (SlotId id = 0; id < execution.net.nodes.next_id; id++)
  {
   if (!execution.net.nodes.contains_id(id)) { continue; }
   NetRef reference = execution.net.nodes.generation_ref(id);
   Node* node = execution.net.nodes.get_ref(reference);
   if (node.type != NET_OPERATION_AGENT
    || execution.runtime.image.operations[node.agent.practical.descriptor].kind != NET_FOR_EACH)
   { continue; }
   budget = delta_net_abstract_machine::delta_net_for_each_begin(&execution.runtime, reference, false);
   if (budget.status == DELTA_LEAF_REWRITE) { operation = reference; break; }
   assert(!execution.runtime.failed);
  }
  if (operation != delta_net_abstract_machine::INVALID_NET_REF) { break; }
  execution.config.max_steps = execution.steps + 1;
  assert(execution.drive(false) == DELTA_REDUCTION_STEP_LIMIT);
 }
 execution.config.max_steps = step_limit;
 assert(operation != delta_net_abstract_machine::INVALID_NET_REF);
 // Match reducer capacity admission, then isolate the leaf's payload budget.
 assert(execution.net.nodes.try_reserve(budget.nodes));
 assert(execution.net.ports.try_reserve(budget.ports));
 assert(execution.net.wires.try_reserve(budget.wires));
 assert(execution.reconcile_graph_budget());
 assert(delta_net_abstract_machine::validate_net(&execution.net));
 DeltaNetStage warm;
 assert(warm.init(&execution.runtime, budget.nodes));
 warm.deinit();
 ulong available_before = execution.metadata_available_bytes.load();
 assert(warm.init(&execution.runtime, budget.nodes));
 usz stage_charge = (usz)(available_before - execution.metadata_available_bytes.load());
 warm.deinit();
 assert(execution.metadata_available_bytes.load() == available_before);
 usz graph_before;
 assert(delta_net_abstract_machine::replicator_net_owned_bytes(&execution.net, &graph_before));
 usz nodes_before = execution.net.nodes.live_count;
 usz ports_before = execution.net.ports.live_count;
 usz wires_before = execution.net.wires.live_count;
 usz reservations_before = execution.reservation_metadata_committed;
 ulong dynamic_before = execution.metadata_dynamic_bytes.load();
 PracticalAgent* operands = &execution.net.nodes.get_ref(operation).agent.practical;
 NetRef array_peer = delta_net_abstract_machine::delta_net_peer(&execution.net, operands.auxiliaries[0]);
 NetRef callback_peer = delta_net_abstract_machine::delta_net_peer(&execution.net, operands.auxiliaries[1]);
 usz original_limit = execution.config.max_metadata_bytes;
 usz occupied = original_limit - (usz)execution.metadata_available_bytes.load();
 execution.config.max_metadata_bytes = occupied + stage_charge + budget.payload_bytes - 1;
 DeltaLeafResult rejected = delta_net_abstract_machine::delta_net_for_each_begin(&execution.runtime, operation, true);
 assert(rejected.status == DELTA_LEAF_ERROR && execution.runtime.failed);
 assert(execution.net.nodes.contains_ref(operation));
 assert(execution.net.nodes.live_count == nodes_before);
 assert(execution.net.ports.live_count == ports_before);
 assert(execution.net.wires.live_count == wires_before);
 assert(delta_net_abstract_machine::delta_net_peer(&execution.net, operands.auxiliaries[0]) == array_peer);
 assert(delta_net_abstract_machine::delta_net_peer(&execution.net, operands.auxiliaries[1]) == callback_peer);
 usz graph_after;
 assert(delta_net_abstract_machine::replicator_net_owned_bytes(&execution.net, &graph_after));
 assert(graph_after == graph_before);
 assert(execution.reservation_metadata_committed
  == reservations_before + execution.runtime.diagnostic.workspace_bytes);
 assert(execution.metadata_dynamic_bytes.load()
  == dynamic_before + execution.runtime.diagnostic.workspace_bytes);
 assert(execution.retirement_slots_reserved == 0 && execution.failed_stage_retirements_len == 0);
 assert(execution.staged_graph_bytes == 0 && execution.observation_allowed());
 assert(execution.metadata_available_bytes.load() + execution.runtime.diagnostic.workspace_bytes
  == stage_charge + budget.payload_bytes - 1);
 assert(delta_net_abstract_machine::validate_net(&execution.net));
 execution.runtime.diagnostic.deinit();
 execution.runtime.failed = false;
 execution.config.max_metadata_bytes = original_limit;
 DeltaLeafResult admitted = delta_net_abstract_machine::delta_net_for_each_begin(&execution.runtime, operation, true);
 assert(admitted.status == DELTA_LEAF_REWRITE && !execution.runtime.failed);
 assert(delta_net_abstract_machine::validate_net(&execution.net));
 assert(delta_net_abstract_machine::replicator_net_owned_bytes(&execution.net, &graph_after));
 assert(execution.published_graph_bytes == graph_after);
 execution.config.max_metadata_bytes = original_limit;
 assert(execution.drive() == DELTA_REDUCTION_DONE);
 assert(execution.formatted == "42");
 assert(execution.deinit());
}

fn void source_calls_compute_by_fan_substitution() @test
{
 assert_net_result("double(value of I64) of I64:\n value + value\nend\nmain() of I64:\n double(21)\nend\n", "42");
}

fn void closed_lambda_captures_keep_spread_correlation() @test
{
 assert_net_result("main():\n shared := spread(1, 2)\n action := do(delta): shared + delta end\n gather(action(20) + action(20))\nend\n", "[42, 44]");
}

fn void dynamic_result_failure_releases_execution_safely() @test
{
 assert_net_result("bad(value) of I64:\n value\nend\nmain():\n bad(\"wrong\")\nend\n",
  "", DELTA_REDUCTION_RULE_ERROR);
}

fn void handler_return_binds_complete_effectful_spread() @test
{
 assert_net_result(`effect Reader:
 read() of I64
end
main():
 action := do(value of I64) of I64 effect Reader:
  Reader.read() + value
 end
 handle action(spread(1, 2)):
  Reader.read(): resume(40)
  return(value of Spread of I64): value
 end
end
`, "spread(41, 42)");
}

fn void bounded_template_budget_abort_preserves_graph_and_leases() @test
{
	mitos::MitosParseResult parsed = mitos::parse_program(
		"main() of I64:\n  42\nend\n", mem);
	defer parsed.deinit();
	assert(parsed.ok());
	mitos::DeltaProgramBuildResult lowered = mitos::lower_delta_program(&parsed.program, mem);
	defer lowered.deinit();
	assert(lowered.ok());
	DeltaNetCompileResult compiled = delta_net_abstract_machine::compile_delta_nets(
		&lowered.program, &parsed.program, mem);
	defer compiled.deinit();
	assert(compiled.ok());
	DeltaNetExecution execution;
	defer execution.deinit();
	assert(execution.init(&lowered.program, &compiled.image, mem));
	usz graph_before;
	assert(delta_net_abstract_machine::replicator_net_owned_bytes(
		&execution.net, &graph_before));
	usz payload_before = execution.net.node_payload_bytes;
	usz storage_before;
	assert(mitos_storage::retained_bytes(&execution.net.storage, &storage_before)
		== mitos_storage::StorageError.STORAGE_OK);
	usz committed_before = execution.reservation_metadata_committed;
	execution.config.max_metadata_bytes = graph_before;
	assert(!delta_net_abstract_machine::delta_net_instantiate(
		&execution.runtime, &compiled.image.entry, compiled.image.root,
		execution.net.interfaces.get_ref(execution.root).port));
	usz graph_after;
	assert(delta_net_abstract_machine::replicator_net_owned_bytes(
		&execution.net, &graph_after));
	usz storage_after;
	assert(mitos_storage::retained_bytes(&execution.net.storage, &storage_after)
		== mitos_storage::StorageError.STORAGE_OK);
	assert(graph_after == graph_before);
	assert(execution.net.node_payload_bytes == payload_before);
	assert(storage_after == storage_before);
	assert(execution.reservation_metadata_committed == committed_before);
	assert(delta_net_abstract_machine::validate_net(&execution.net));
}

fn void effect_payload_precharge_abort_releases_stage_ownership() @test
{
	mitos::MitosParseResult parsed = mitos::parse_program(
		"main() of I64:\n  42\nend\n", mem);
	defer parsed.deinit();
	assert(parsed.ok());
	mitos::DeltaProgramBuildResult lowered = mitos::lower_delta_program(&parsed.program, mem);
	defer lowered.deinit();
	assert(lowered.ok());
	DeltaNetCompileResult compiled = delta_net_abstract_machine::compile_delta_nets(
		&lowered.program, &parsed.program, mem);
	defer compiled.deinit();
	assert(compiled.ok());
	DeltaNetExecution execution;
	assert(execution.init(&lowered.program, &compiled.image, mem));
	// Prove the same Stage allocation succeeds before asking for an impossible
	// payload. Warm its reusable retirement backing before taking the baseline.
	DeltaNetEffectPlan probe;
	assert(probe.init(&execution.runtime, 1));
	probe.deinit();
	usz graph_before;
	assert(delta_net_abstract_machine::replicator_net_owned_bytes(
		&execution.net, &graph_before));
	usz payload_before = execution.net.node_payload_bytes;
	usz storage_before;
	assert(mitos_storage::retained_bytes(&execution.net.storage, &storage_before) == STORAGE_OK);
	usz committed_before = execution.reservation_metadata_committed;
	usz staged_before = execution.staged_graph_bytes;
	usz credits_before = execution.retirement_slots_reserved;
	usz pending_before = execution.failed_stage_retirements_len;
	NetRef root_port = execution.net.interfaces.get_ref(execution.root).port;
	NetRef root_peer = delta_net_abstract_machine::delta_net_peer(&execution.net, root_port);
	NetRef root_wire = execution.net.ports.get_ref(root_port).wire_id;
	DeltaNetEffectPlan plan;
	assert(!delta_net_abstract_machine::delta_net_effect_plan(
		&plan, &execution.runtime, { .nodes = 1, .wires = 1, .payload_bytes = usz::max }));
	assert(execution.runtime.failed);
	assert(execution.retirement_slots_reserved == credits_before);
	assert(execution.failed_stage_retirements_len == pending_before);
	assert(execution.reservation_metadata_committed
		== committed_before + execution.runtime.diagnostic.workspace_bytes);
	assert(execution.staged_graph_bytes == staged_before);
	usz graph_after;
	assert(delta_net_abstract_machine::replicator_net_owned_bytes(
		&execution.net, &graph_after));
	usz storage_after;
	assert(mitos_storage::retained_bytes(&execution.net.storage, &storage_after) == STORAGE_OK);
	assert(graph_after == graph_before && storage_after == storage_before);
	assert(execution.net.node_payload_bytes == payload_before);
	assert(execution.net.ports.get_ref(root_port).wire_id == root_wire);
	assert(delta_net_abstract_machine::delta_net_peer(&execution.net, root_port) == root_peer);
	assert(execution.observation_allowed());
	assert(delta_net_abstract_machine::validate_net(&execution.net));
	execution.runtime.diagnostic.deinit();
	execution.runtime.failed = false;
	assert(execution.drive() == DELTA_REDUCTION_DONE);
	assert(execution.formatted == "42");
	assert(execution.deinit());
}

fn void stage_node_list_requires_exact_temporary_metadata_credit() @test
{
	mitos::MitosParseResult parsed = mitos::parse_program(
		"main() of I64:\n  42\nend\n", mem);
	defer parsed.deinit();
	assert(parsed.ok());
	mitos::DeltaProgramBuildResult lowered = mitos::lower_delta_program(&parsed.program, mem);
	defer lowered.deinit();
	assert(lowered.ok());
	DeltaNetCompileResult compiled = delta_net_abstract_machine::compile_delta_nets(
		&lowered.program, &parsed.program, mem);
	defer compiled.deinit();
	assert(compiled.ok());
	DeltaNetExecution execution;
	assert(execution.init(&lowered.program, &compiled.image, mem));
	DeltaNetStage warm;
	assert(warm.init(&execution.runtime, 1));
	warm.deinit();
	usz graph_before;
	assert(delta_net_abstract_machine::replicator_net_owned_bytes(&execution.net, &graph_before));
	usz credits_before = execution.retirement_slots_reserved;
	usz reservations_before = execution.reservation_metadata_committed;
	usz staged_before = execution.staged_graph_bytes;
	ulong dynamic_before = execution.metadata_dynamic_bytes.load();
	usz original_limit = execution.config.max_metadata_bytes;
	usz occupied = original_limit - (usz)execution.metadata_available_bytes.load();
	usz temporary_bytes = 9 * (usz)DeltaNetRetirementRecord::size + (usz)NetRef::size;
	execution.config.max_metadata_bytes = occupied + temporary_bytes - 1;
	DeltaNetStage denied;
	assert(!denied.init(&execution.runtime, 1));
	assert(denied.nodes.len == 0 && denied.retirement_records.len == 0);
	assert(execution.runtime.failed);
	assert(execution.retirement_slots_reserved == credits_before);
	assert(execution.failed_stage_retirements_len == 0);
	assert(execution.reservation_metadata_committed
		== reservations_before + execution.runtime.diagnostic.workspace_bytes);
	assert(execution.staged_graph_bytes == staged_before);
	assert(execution.metadata_dynamic_bytes.load()
		== dynamic_before + execution.runtime.diagnostic.workspace_bytes);
	assert(execution.metadata_available_bytes.load() + execution.runtime.diagnostic.workspace_bytes
		== temporary_bytes - 1);
	usz graph_after;
	assert(delta_net_abstract_machine::replicator_net_owned_bytes(&execution.net, &graph_after));
	assert(graph_after == graph_before);
	assert(execution.observation_allowed());
	assert(delta_net_abstract_machine::validate_net(&execution.net));
	execution.runtime.diagnostic.deinit();
	execution.runtime.failed = false;
	execution.config.max_metadata_bytes++;
	DeltaNetStage admitted;
	assert(admitted.init(&execution.runtime, 1));
	assert(execution.metadata_available_bytes.load() == 0);
	admitted.deinit();
	assert(admitted.cleanup_ok);
	assert(execution.metadata_available_bytes.load() == temporary_bytes);
	assert(execution.metadata_dynamic_bytes.load() == dynamic_before);
	assert(execution.reservation_metadata_committed == reservations_before);
	assert(execution.retirement_slots_reserved == credits_before);
	execution.config.max_metadata_bytes = original_limit;
	assert(execution.drive() == DELTA_REDUCTION_DONE);
	assert(execution.formatted == "42");
	assert(execution.deinit());
}

fn void stage_node_list_credit_is_separate_from_retained_graph_settlement() @test
{
	mitos::MitosParseResult parsed = mitos::parse_program(
		"main() of I64:\n  42\nend\n", mem);
	defer parsed.deinit();
	assert(parsed.ok());
	mitos::DeltaProgramBuildResult lowered = mitos::lower_delta_program(&parsed.program, mem);
	defer lowered.deinit();
	assert(lowered.ok());
	DeltaNetCompileResult compiled = delta_net_abstract_machine::compile_delta_nets(
		&lowered.program, &parsed.program, mem);
	defer compiled.deinit();
	assert(compiled.ok());
	DeltaNetExecution execution;
	assert(execution.init(&lowered.program, &compiled.image, mem));
	// Keep page growth out of this boundary: only the fresh auxiliary vector
	// remains graph-owned after commit; the Stage node list never does.
	assert(execution.net.nodes.try_reserve(1));
	assert(execution.net.ports.try_reserve(2));
	assert(execution.reconcile_graph_budget());
	DeltaNetStage warm;
	assert(warm.init(&execution.runtime, 1));
	warm.deinit();
	usz graph_before;
	assert(delta_net_abstract_machine::replicator_net_owned_bytes(&execution.net, &graph_before));
	usz reservations_before = execution.reservation_metadata_committed;
	ulong dynamic_before = execution.metadata_dynamic_bytes.load();
	usz original_limit = execution.config.max_metadata_bytes;
	usz occupied = original_limit - (usz)execution.metadata_available_bytes.load();
	usz temporary_bytes = 9 * (usz)DeltaNetRetirementRecord::size + (usz)NetRef::size;
	usz payload_bytes = (usz)NetRef::size;
	execution.config.max_metadata_bytes = occupied + temporary_bytes + payload_bytes;
	// Exercise abort, ordinary commit, and commit with transferred graph credit.
	for (uint phase = 0; phase < 3; phase++)
	{
		DeltaNetStageReservation reservation;
		DeltaNetStage stage;
		if (phase == 2)
		{
			assert(execution.prepare_stage_reservation(0, 0, 0, payload_bytes, &reservation));
			assert(stage.init(&execution.runtime, 1, &reservation));
		}
		else
		{
			assert(stage.init(&execution.runtime, 1));
			assert(stage.precharge_leaf({ .payload_bytes = payload_bytes }));
		}
		assert(execution.metadata_available_bytes.load() == 0);
		NetRef value = stage.keep(delta_net_abstract_machine::delta_net_new_agent(
			&execution.runtime, ARRAY_AGENT, 1, 0, 0, 0, &stage));
		assert(value != delta_net_abstract_machine::INVALID_NET_REF);
		stage.committed = phase != 0;
		stage.deinit();
		assert(stage.cleanup_ok);
		assert(execution.observation_allowed());
		assert(execution.staged_graph_bytes == 0);
		assert(execution.retirement_slots_reserved == 0);
		assert(execution.reservation_metadata_committed == reservations_before);
		assert(execution.metadata_dynamic_bytes.load() == dynamic_before);
		usz retained = phase == 0 ? 0 : payload_bytes;
		assert(execution.metadata_available_bytes.load() == temporary_bytes + payload_bytes - retained);
		usz graph_after;
		assert(delta_net_abstract_machine::replicator_net_owned_bytes(&execution.net, &graph_after));
		assert(graph_after == graph_before + retained);
		assert(execution.published_graph_bytes == graph_after);
		if (phase != 0)
		{
			assert(execution.net.nodes.contains_ref(value));
			assert(delta_net_abstract_machine::delta_net_destroy_checked(&execution.runtime, null, value));
		}
		else { assert(!execution.net.nodes.contains_ref(value)); }
		assert(execution.metadata_available_bytes.load() == temporary_bytes + payload_bytes);
	}
	assert(delta_net_abstract_machine::validate_net(&execution.net));
	execution.config.max_metadata_bytes = original_limit;
	assert(execution.drive() == DELTA_REDUCTION_DONE);
	assert(execution.formatted == "42");
	assert(execution.deinit());
}

fn void finish_retirement_failure_preserves_publication_boundary() @test
{
 mitos::MitosParseResult parsed = mitos::parse_program(
  "main() of I64:\n  42 + 1\nend\n", mem);
 defer parsed.deinit();
 assert(parsed.ok());
 mitos::DeltaProgramBuildResult lowered = mitos::lower_delta_program(&parsed.program, mem);
 defer lowered.deinit();
 assert(lowered.ok());
 DeltaNetCompileResult compiled = delta_net_abstract_machine::compile_delta_nets(
  &lowered.program, &parsed.program, mem);
 defer compiled.deinit();
 assert(compiled.ok());
 for (uint phase = 0; phase < 2; phase++)
 {
  DeltaNetExecution execution;
  assert(execution.init(&lowered.program, &compiled.image, mem));
  execution.config.workers = 1; // Direct graph surgery uses the serial reference.
  ulong step_limit = execution.config.max_steps;
  NetRef operation = delta_net_abstract_machine::INVALID_NET_REF;
  NetRef value = delta_net_abstract_machine::INVALID_NET_REF;
  while (operation == delta_net_abstract_machine::INVALID_NET_REF && execution.steps < step_limit)
  {
   for (SlotId id = 0; id < execution.net.nodes.next_id; id++)
   {
    if (!execution.net.nodes.contains_id(id)) { continue; }
    Node* node = execution.net.nodes.get_ref_id(id);
    if (node.type != NET_OPERATION_AGENT
     || execution.runtime.image.operations[node.agent.practical.descriptor].kind != NET_PRIMITIVE)
    { continue; }
    NetRef candidate = delta_net_abstract_machine::delta_net_value_at(
     &execution.net, node.agent.practical.auxiliaries[0]);
    if (candidate == delta_net_abstract_machine::INVALID_NET_REF
     || execution.net.nodes.get_ref(candidate).type != I64_AGENT) { continue; }
    operation = execution.net.nodes.generation_ref(id);
    value = candidate;
    break;
   }
   if (operation != delta_net_abstract_machine::INVALID_NET_REF) { break; }
   execution.config.max_steps = execution.steps + 1;
   assert(execution.drive(false) == DELTA_REDUCTION_STEP_LIMIT);
  }
  execution.config.max_steps = step_limit;
  assert(operation != delta_net_abstract_machine::INVALID_NET_REF);
  DeltaNetFinish finish;
  assert(delta_net_abstract_machine::delta_net_prepare_finish(&execution.runtime, operation, &finish));
  NetRef call = finish.call;
  NetRef principal = execution.net.nodes.get_ref(operation).agent.practical.principal;
  NetRef peer = delta_net_abstract_machine::delta_net_peer(&execution.net, principal);
  NetRef claimed = phase == 0 ? finish.erasers[0] : operation;
  assert(execution.net.nodes.claim(claimed));
  assert(!delta_net_abstract_machine::delta_net_commit_finish(&finish, value));
  assert(execution.failed_stage_retirements_len == 1);
  assert(!execution.observation_allowed());
  if (phase == 0)
  {
   assert(!execution.net.nodes.contains_ref(call));
   assert(delta_net_abstract_machine::delta_net_peer(&execution.net, principal) == peer);
  }
  else
  {
   assert(execution.net.nodes.contains_ref(call));
   assert(delta_net_abstract_machine::delta_net_peer(&execution.net,
    execution.net.nodes.get_ref(call).agent.practical.principal) == peer);
  }
  assert(execution.net.nodes.release_claim(claimed));
  assert(execution.retry_failed_stage_retirements());
  execution.runtime.diagnostic.deinit();
  execution.runtime.failed = false;
  assert(delta_net_abstract_machine::validate_net(&execution.net));
  assert(execution.drive() == DELTA_REDUCTION_DONE);
  assert(execution.formatted == (phase == 0 ? "43" : "42"));
  assert(execution.deinit());
 }
}

fn void value_sharing_cleanup_attempts_both_consumed_owners() @test
{
 String[3] sources = {
  "main():\n shared := 21\n shared + shared\nend\n",
  "main():\n at(arrayOf(I64, 7, 42), 1)\nend\n",
  "main():\n shared := spread(1, 2)\n gather(shared + shared)\nend\n",
 };
 String[3] expected = { "42", "42", "[2, 4]" };
 foreach (scenario, source : sources)
 {
  mitos::MitosParseResult parsed = mitos::parse_program(source, mem);
  defer parsed.deinit();
  assert(parsed.ok());
  mitos::DeltaProgramBuildResult lowered = mitos::lower_delta_program(&parsed.program, mem);
  defer lowered.deinit();
  assert(lowered.ok());
  DeltaNetCompileResult compiled = delta_net_abstract_machine::compile_delta_nets(
   &lowered.program, &parsed.program, mem);
  defer compiled.deinit();
  assert(compiled.ok());
  DeltaNetExecution execution;
  assert(execution.init(&lowered.program, &compiled.image, mem));
  execution.config.workers = 1; // Direct graph surgery uses the serial reference.
  ulong step_limit = execution.config.max_steps;
  NetRef value = delta_net_abstract_machine::INVALID_NET_REF;
  NetRef sharing = delta_net_abstract_machine::INVALID_NET_REF;
  while (value == delta_net_abstract_machine::INVALID_NET_REF && execution.steps < step_limit)
  {
   for (SlotId id = 0; id < execution.net.nodes.next_id; id++)
   {
    if (!execution.net.nodes.contains_id(id)) { continue; }
    Node* node = execution.net.nodes.get_ref_id(id);
    if (scenario == 0 && (node.type != I64_AGENT || node.agent.practical.payload != 21)
     || scenario == 1 && (node.type != I64_AGENT || node.agent.practical.payload != 7)
     || scenario == 2 && (node.type != REPLICATOR || !node.agent.replicator.observable))
    { continue; }
    NetRef reference = execution.net.nodes.generation_ref(id);
    NetRef peer = delta_net_abstract_machine::delta_net_peer(&execution.net,
     delta_net_abstract_machine::delta_net_principal(&execution.net, reference));
    if (peer == delta_net_abstract_machine::INVALID_NET_REF) { continue; }
    Port* port = execution.net.ports.get_ref(peer);
    if (port.slot.type != PRINCIPAL || !execution.net.nodes.contains_ref(port.node_id)) { continue; }
    Node* other = execution.net.nodes.get_ref(port.node_id);
    if (scenario == 1 ? other.type != ERASER
     : other.type != REPLICATOR || other.agent.replicator.observable || other.agent.replicator.auxiliaries.len < 2)
    { continue; }
    value = reference;
    sharing = port.node_id;
    break;
   }
   if (value != delta_net_abstract_machine::INVALID_NET_REF) { break; }
   execution.config.max_steps = execution.steps + 1;
   assert(execution.drive(false) == DELTA_REDUCTION_STEP_LIMIT);
  }
  execution.config.max_steps = step_limit;
  assert(value != delta_net_abstract_machine::INVALID_NET_REF);
  NetRef[16] boundaries;
  usz boundary_count = 0;
  NetRef[] ports = scenario == 1 ? execution.net.nodes.get_ref(value).agent.practical.auxiliaries
   : execution.net.nodes.get_ref(sharing).agent.replicator.auxiliaries;
  foreach (port : ports)
  {
   assert(boundary_count < boundaries.len);
   boundaries[boundary_count++] = delta_net_abstract_machine::delta_net_peer(&execution.net, port);
  }
  assert(execution.net.nodes.claim(value));
  assert(execution.net.nodes.claim(sharing));
  DeltaLeafResult failed = scenario == 0
   ? delta_net_abstract_machine::delta_net_share_rule(&execution.runtime, value, sharing, 0, true)
   : scenario == 1
    ? delta_net_abstract_machine::delta_net_erase_rule(&execution.runtime, value, sharing, true)
    : delta_net_abstract_machine::delta_net_observable_share(&execution.runtime, value, sharing, true);
  assert(failed.status == DELTA_LEAF_ERROR && execution.runtime.failed);
  assert(execution.failed_stage_retirements_len == 2 && !execution.observation_allowed());
  foreach (boundary : boundaries[:boundary_count])
  {
   NetRef peer = delta_net_abstract_machine::delta_net_peer(&execution.net, boundary);
   assert(peer != delta_net_abstract_machine::INVALID_NET_REF);
   NetRef replacement = execution.net.ports.get_ref(peer).node_id;
   assert(replacement != value && replacement != sharing && execution.net.nodes.contains_ref(replacement));
  }
  assert(!execution.retry_failed_stage_retirements());
  assert(execution.net.nodes.release_claim(value));
  assert(execution.net.nodes.release_claim(sharing));
  assert(execution.retry_failed_stage_retirements());
  assert(!execution.net.nodes.contains_ref(value) && !execution.net.nodes.contains_ref(sharing));
  execution.runtime.diagnostic.deinit();
  execution.runtime.failed = false;
  assert(delta_net_abstract_machine::validate_net(&execution.net));
  assert(execution.drive() == DELTA_REDUCTION_DONE);
  assert(execution.formatted == expected[scenario]);
  assert(execution.deinit());
 }
}

fn void collect_cleanup_claims(Net* net, NetRef value, bool spreads,
 NetRef[] owners, usz* used) @private
{
 Node* node = net.nodes.get_ref(value);
 NetRef[] children;
 if (node.type == NET_BRANCH_AGENT) { children = node.agent.practical.auxiliaries; }
 else if (spreads && node.type == REPLICATOR) { children = node.agent.replicator.auxiliaries; }
 else { return; }
 assert(*used < owners.len);
 owners[(*used)++] = value;
 foreach (aux : children)
 {
  collect_cleanup_claims(net, delta_net_abstract_machine::delta_net_value_at(net, aux),
   spreads, owners, used);
 }
}

fn void nested_value_cleanup_failure_preserves_all_published_owners() @test
{
 String[4] sources = {
  "main():\n gather(spread(spread(1, 2), spread(3, 4)))\nend\n",
  "main():\n at(arrayOf(I64, 40, 42, 44), 1)\nend\n",
  "main():\n gather(spread(1, 2) + 40)\nend\n",
  "type Pair:\n left of I64\n right of I64\nend\nmain():\n shared := spread(1, 2)\n gather(Pair(shared, shared + 10))\nend\n",
 };
 String[4] expected = { "[1, 2, 3, 4]", "42", "[41, 42]", "[Pair(1, 11), Pair(2, 12)]" };
 DeltaNetOperationKind[4] kinds = { NET_GATHER, NET_ARRAY_AT, NET_PRIMITIVE, NET_CONSTRUCT };
 foreach (scenario, source : sources)
 {
  mitos::MitosParseResult parsed = mitos::parse_program(source, mem);
  defer parsed.deinit();
  assert(parsed.ok());
  mitos::DeltaProgramBuildResult lowered = mitos::lower_delta_program(&parsed.program, mem);
  defer lowered.deinit();
  assert(lowered.ok());
  DeltaNetCompileResult compiled = delta_net_abstract_machine::compile_delta_nets(
   &lowered.program, &parsed.program, mem);
  defer compiled.deinit();
  assert(compiled.ok());
  DeltaNetExecution execution;
  assert(execution.init(&lowered.program, &compiled.image, mem));
  execution.config.workers = 1; // Direct graph surgery uses the serial reference.
  ulong step_limit = execution.config.max_steps;
  NetRef operation = delta_net_abstract_machine::INVALID_NET_REF;
  while (operation == delta_net_abstract_machine::INVALID_NET_REF && execution.steps < step_limit)
  {
   for (SlotId id = 0; id < execution.net.nodes.next_id; id++)
   {
    if (!execution.net.nodes.contains_id(id)) { continue; }
    Node* node = execution.net.nodes.get_ref_id(id);
    if (node.type != NET_OPERATION_AGENT
     || execution.runtime.image.operations[node.agent.practical.descriptor].kind != kinds[scenario])
    { continue; }
    NetRef reference = execution.net.nodes.generation_ref(id);
    DeltaLeafResult ready = delta_net_abstract_machine::delta_net_data_operation(
     &execution.runtime, reference, false);
    assert(!execution.runtime.failed);
    if (ready.status != DELTA_LEAF_REWRITE) { continue; }
    if (scenario == 2 || scenario == 3)
    {
     NetRef input = delta_net_abstract_machine::delta_net_value_at(
      &execution.net, node.agent.practical.auxiliaries[0]);
     NetRef bare = delta_net_abstract_machine::delta_net_unwrap(&execution.net, input);
     if (scenario == 2 && execution.net.nodes.get_ref(bare).type != REPLICATOR) { continue; }
     // Exercise aggregate cleanup, not the preceding spread-lift rewrite.
     if (scenario == 3)
     {
      bool fields_only = input != bare;
      foreach (aux : node.agent.practical.auxiliaries[:2])
      {
       NetRef field = delta_net_abstract_machine::delta_net_unwrap(&execution.net,
        delta_net_abstract_machine::delta_net_value_at(&execution.net, aux));
       if (execution.net.nodes.get_ref(field).type == REPLICATOR) { fields_only = false; }
      }
      if (!fields_only) { continue; }
     }
    }
    operation = reference;
    break;
   }
   if (operation != delta_net_abstract_machine::INVALID_NET_REF) { break; }
   execution.config.max_steps = execution.steps + 1;
   assert(execution.drive(false) == DELTA_REDUCTION_STEP_LIMIT);
  }
  execution.config.max_steps = step_limit;
  assert(operation != delta_net_abstract_machine::INVALID_NET_REF);
  PracticalAgent* original = &execution.net.nodes.get_ref(operation).agent.practical;
  NetRef continuation = delta_net_abstract_machine::delta_net_peer(&execution.net, original.principal);
  NetRef[64] owners;
  usz used = 1;
  owners[0] = operation;
  if (scenario == 3)
  {
   foreach (aux : original.auxiliaries[:2])
   {
    collect_cleanup_claims(&execution.net,
     delta_net_abstract_machine::delta_net_value_at(&execution.net, aux), false, owners[..], &used);
   }
  }
  else
  {
   NetRef input = delta_net_abstract_machine::delta_net_value_at(&execution.net, original.auxiliaries[0]);
   collect_cleanup_claims(&execution.net, input, scenario == 0, owners[..], &used);
   if (scenario != 0)
   { owners[used++] = delta_net_abstract_machine::delta_net_unwrap(&execution.net, input); }
  }
  assert(used > 1);
  foreach (owner : owners[:used]) { assert(execution.net.nodes.claim(owner)); }
  DeltaLeafResult failed = delta_net_abstract_machine::delta_net_data_operation(
   &execution.runtime, operation, true);
  assert(failed.status == DELTA_LEAF_ERROR && execution.runtime.failed);
  assert(execution.failed_stage_retirements_len == used);
  assert(!execution.observation_allowed());
  NetRef replacement_port = delta_net_abstract_machine::delta_net_peer(&execution.net, continuation);
  assert(replacement_port != delta_net_abstract_machine::INVALID_NET_REF);
  NetRef replacement = execution.net.ports.get_ref(replacement_port).node_id;
  assert(replacement != operation && execution.net.nodes.contains_ref(replacement));
  foreach (owner : owners[:used]) { assert(execution.net.nodes.contains_ref(owner)); }
  assert(execution.net.nodes.release_claim(operation));
  assert(!execution.retry_failed_stage_retirements());
  assert(!execution.observation_allowed());
  foreach (owner : owners[1:used - 1]) { assert(execution.net.nodes.release_claim(owner)); }
  assert(execution.retry_failed_stage_retirements());
  foreach (owner : owners[:used]) { assert(!execution.net.nodes.contains_ref(owner)); }
  assert(execution.net.nodes.contains_ref(replacement));
  assert(execution.failed_stage_retirements_len == 0 && execution.observation_allowed());
  execution.runtime.diagnostic.deinit();
  execution.runtime.failed = false;
  assert(delta_net_abstract_machine::validate_net(&execution.net));
  assert(execution.drive() == DELTA_REDUCTION_DONE);
  assert(execution.formatted == expected[scenario]);
  assert(execution.deinit());
 }
}

fn void function_lift_cleanup_failure_keeps_capture_replacement_live() @test
{
 mitos::MitosParseResult parsed = mitos::parse_program(
  "main():\n shared := spread(1, 2)\n action := do(delta): shared + delta end\n gather(action(40))\nend\n", mem);
 defer parsed.deinit();
 assert(parsed.ok());
 mitos::DeltaProgramBuildResult lowered = mitos::lower_delta_program(&parsed.program, mem);
 defer lowered.deinit();
 assert(lowered.ok());
 DeltaNetCompileResult compiled = delta_net_abstract_machine::compile_delta_nets(
  &lowered.program, &parsed.program, mem);
 defer compiled.deinit();
 assert(compiled.ok());
 DeltaNetExecution execution;
 assert(execution.init(&lowered.program, &compiled.image, mem));
 execution.config.workers = 1; // Direct graph surgery uses the serial reference.
 ulong step_limit = execution.config.max_steps;
 NetRef function = delta_net_abstract_machine::INVALID_NET_REF;
 while (function == delta_net_abstract_machine::INVALID_NET_REF && execution.steps < step_limit)
 {
  for (SlotId id = 0; id < execution.net.nodes.next_id; id++)
  {
   if (!execution.net.nodes.contains_id(id)) { continue; }
   Node* node = execution.net.nodes.get_ref_id(id);
   if (node.type != NET_FUNCTION_AGENT) { continue; }
   NetRef reference = execution.net.nodes.generation_ref(id);
   DeltaLeafResult ready = delta_net_abstract_machine::delta_net_function_lift(
    &execution.runtime, reference, false);
   assert(!execution.runtime.failed);
   if (ready.status != DELTA_LEAF_REWRITE) { continue; }
   function = reference;
   break;
  }
  if (function != delta_net_abstract_machine::INVALID_NET_REF) { break; }
  execution.config.max_steps = execution.steps + 1;
  assert(execution.drive(false) == DELTA_REDUCTION_STEP_LIMIT);
 }
 execution.config.max_steps = step_limit;
 assert(function != delta_net_abstract_machine::INVALID_NET_REF);
 PracticalAgent* original = &execution.net.nodes.get_ref(function).agent.practical;
 NetRef continuation = delta_net_abstract_machine::delta_net_peer(&execution.net, original.principal);
 NetRef[64] owners;
 usz used = 1;
 owners[0] = function;
 foreach (aux : original.auxiliaries[1..])
 {
  NetRef input = delta_net_abstract_machine::delta_net_value_at(&execution.net, aux);
  NetRef bare = delta_net_abstract_machine::delta_net_unwrap(&execution.net, input);
  if (execution.net.nodes.get_ref(bare).type != REPLICATOR) { continue; }
  collect_cleanup_claims(&execution.net, input, false, owners[..], &used);
  owners[used++] = bare;
  break;
 }
 assert(used > 1);
 foreach (owner : owners[:used]) { assert(execution.net.nodes.claim(owner)); }
 DeltaLeafResult failed = delta_net_abstract_machine::delta_net_function_lift(
  &execution.runtime, function, true);
 assert(failed.status == DELTA_LEAF_ERROR && execution.runtime.failed);
 assert(execution.failed_stage_retirements_len == used && !execution.observation_allowed());
 NetRef replacement_port = delta_net_abstract_machine::delta_net_peer(&execution.net, continuation);
 assert(replacement_port != delta_net_abstract_machine::INVALID_NET_REF);
 NetRef replacement = execution.net.ports.get_ref(replacement_port).node_id;
 assert(execution.net.nodes.get_ref(replacement).type == REPLICATOR);
 assert(!execution.retry_failed_stage_retirements());
 foreach (owner : owners[:used]) { assert(execution.net.nodes.release_claim(owner)); }
 assert(execution.retry_failed_stage_retirements());
 foreach (owner : owners[:used]) { assert(!execution.net.nodes.contains_ref(owner)); }
 assert(execution.net.nodes.contains_ref(replacement));
 execution.runtime.diagnostic.deinit();
 execution.runtime.failed = false;
 assert(delta_net_abstract_machine::validate_net(&execution.net));
 assert(execution.drive() == DELTA_REDUCTION_DONE);
 assert(execution.formatted == "[41, 42]");
 assert(execution.deinit());
}

fn void effect_empty_eraser_retirement_failure_precedes_wire_moves() @test
{
	mitos::MitosParseResult parsed = mitos::parse_program(
		"main() of I64:\n  42\nend\n", mem);
	defer parsed.deinit();
	assert(parsed.ok());
	mitos::DeltaProgramBuildResult lowered = mitos::lower_delta_program(&parsed.program, mem);
	defer lowered.deinit();
	assert(lowered.ok());
	DeltaNetCompileResult compiled = delta_net_abstract_machine::compile_delta_nets(
		&lowered.program, &parsed.program, mem);
	defer compiled.deinit();
	assert(compiled.ok());
	DeltaNetExecution execution;
	assert(execution.init(&lowered.program, &compiled.image, mem));
	NetRef root_port = execution.net.interfaces.get_ref(execution.root).port;
	NetRef root_peer = delta_net_abstract_machine::delta_net_peer(&execution.net, root_port);
	NetRef root_wire = execution.net.ports.get_ref(root_port).wire_id;
	NetRef empty_source = delta_net_abstract_machine::delta_net_new_eraser(&execution.runtime, CHILD);
	assert(empty_source != delta_net_abstract_machine::INVALID_NET_REF);
	DeltaNetEffectPlan plan;
	assert(plan.init(&execution.runtime, 3));
	assert(plan.erase(root_port));
	assert(plan.erase(delta_net_abstract_machine::INVALID_NET_REF));
	assert(plan.erase(delta_net_abstract_machine::delta_net_principal(&execution.net, empty_source)));
	NetRef retired = plan.stage.nodes[1];
	NetRef claimed = plan.stage.nodes[2];
	assert(execution.net.nodes.claim(claimed));
	assert(!plan.commit());
	assert(!plan.stage.committed);
	assert(execution.runtime.failed);
	assert(!execution.net.nodes.contains_ref(retired));
	assert(execution.net.ports.get_ref(root_port).wire_id == root_wire);
	assert(delta_net_abstract_machine::delta_net_peer(&execution.net, root_port) == root_peer);
	plan.deinit();
	assert(execution.retirement_slots_reserved == 0);
	assert(execution.failed_stage_retirements_len == 1);
	assert(!execution.observation_allowed());
	assert(execution.net.nodes.release_claim(claimed));
	assert(execution.retry_failed_stage_retirements());
	assert(execution.failed_stage_retirements_len == 0);
	assert(delta_net_abstract_machine::delta_net_destroy_checked(&execution.runtime, null, empty_source));
	execution.runtime.diagnostic.deinit();
	execution.runtime.failed = false;
	assert(delta_net_abstract_machine::validate_net(&execution.net));
	assert(execution.drive() == DELTA_REDUCTION_DONE);
	assert(execution.formatted == "42");
	assert(execution.deinit());
}

fn void effect_stale_source_is_not_an_empty_eraser_input() @test
{
	mitos::MitosParseResult parsed = mitos::parse_program(
		"main() of I64:\n  42\nend\n", mem);
	defer parsed.deinit();
	assert(parsed.ok());
	mitos::DeltaProgramBuildResult lowered = mitos::lower_delta_program(&parsed.program, mem);
	defer lowered.deinit();
	assert(lowered.ok());
	DeltaNetCompileResult compiled = delta_net_abstract_machine::compile_delta_nets(
		&lowered.program, &parsed.program, mem);
	defer compiled.deinit();
	assert(compiled.ok());
	DeltaNetExecution execution;
	assert(execution.init(&lowered.program, &compiled.image, mem));
	NetRef source = delta_net_abstract_machine::delta_net_new_eraser(&execution.runtime, CHILD);
	assert(source != delta_net_abstract_machine::INVALID_NET_REF);
	NetRef stale = delta_net_abstract_machine::delta_net_principal(&execution.net, source);
	assert(delta_net_abstract_machine::delta_net_destroy_checked(&execution.runtime, null, source));
	NetRef root_port = execution.net.interfaces.get_ref(execution.root).port;
	NetRef root_peer = delta_net_abstract_machine::delta_net_peer(&execution.net, root_port);
	DeltaNetEffectPlan plan;
	assert(plan.init(&execution.runtime, 2));
	assert(plan.erase(root_port));
	assert(plan.erase(stale));
	assert(!plan.commit());
	assert(!plan.stage.committed && execution.runtime.failed);
	assert(delta_net_abstract_machine::delta_net_peer(&execution.net, root_port) == root_peer);
	plan.deinit();
	assert(execution.retirement_slots_reserved == 0);
	assert(execution.failed_stage_retirements_len == 0);
	assert(execution.observation_allowed());
	assert(delta_net_abstract_machine::validate_net(&execution.net));
	assert(execution.deinit());
}

fn void bounded_template_abort_does_not_publish_staged_eraser() @test
{
	mitos::MitosParseResult parsed = mitos::parse_program(
		"main() of I64:\n  42\nend\n", mem);
	defer parsed.deinit();
	assert(parsed.ok());
	mitos::DeltaProgramBuildResult lowered = mitos::lower_delta_program(&parsed.program, mem);
	defer lowered.deinit();
	assert(lowered.ok());
	DeltaNetCompileResult compiled = delta_net_abstract_machine::compile_delta_nets(
		&lowered.program, &parsed.program, mem);
	defer compiled.deinit();
	assert(compiled.ok());
	DeltaNetExecution execution;
	defer execution.deinit();
	assert(execution.init(&lowered.program, &compiled.image, mem));
	bool template_has_eraser = false;
	for (SlotId id = 0; id < compiled.image.entry.nodes.next_id; id++)
	{
		if (compiled.image.entry.nodes.contains_id(id)
			&& compiled.image.entry.nodes.get_ref_id(id).type == ERASER)
		{ template_has_eraser = true; break; }
	}
	assert(template_has_eraser);
	assert(compiled.image.entry.wires.try_reserve(1));
	compiled.image.entry.wires.push({ .a = delta_net_abstract_machine::INVALID_NET_REF,
		.b = delta_net_abstract_machine::INVALID_NET_REF });
	usz graph_before;
	assert(delta_net_abstract_machine::replicator_net_owned_bytes(
		&execution.net, &graph_before));
	usz payload_before = execution.net.node_payload_bytes;
	usz storage_before;
	assert(mitos_storage::retained_bytes(&execution.net.storage, &storage_before)
		== mitos_storage::StorageError.STORAGE_OK);
	usz eraser_used_before = execution.net.eraser_work
		? execution.net.eraser_work.used : 0;
	bool eraser_rebuild_before = execution.net.eraser_work
		? execution.net.eraser_work.rebuild : false;
	assert(!delta_net_abstract_machine::delta_net_instantiate(
		&execution.runtime, &compiled.image.entry, compiled.image.root,
		execution.net.interfaces.get_ref(execution.root).port));
	usz graph_after;
	assert(delta_net_abstract_machine::replicator_net_owned_bytes(
		&execution.net, &graph_after));
	usz storage_after;
	assert(mitos_storage::retained_bytes(&execution.net.storage, &storage_after)
		== mitos_storage::StorageError.STORAGE_OK);
	assert(graph_after == graph_before);
	assert(execution.net.node_payload_bytes == payload_before);
	assert(storage_after == storage_before);
	assert((execution.net.eraser_work ? execution.net.eraser_work.used : 0)
		== eraser_used_before);
	assert((execution.net.eraser_work ? execution.net.eraser_work.rebuild : false)
		== eraser_rebuild_before);
	assert(delta_net_abstract_machine::validate_net(&execution.net));
}

struct StageObserverContext
{
	Net* net;
	Atomic{uint} ready;
	Atomic{uint} go;
	Atomic{uint} attempted;
	Atomic{uint} done;
}

fn int stage_observer_lifecycle_worker(void* argument)
{
	StageObserverContext* context = (StageObserverContext*)argument;
	context.ready.store(1);
	while (!context.go.load()) { thread::sleep_ms(1)!!; }
	context.attempted.store(1);
	(void)context.net.lifecycle_snapshot();
	context.done.store(1);
	return 0;
}

fn void bounded_reserved_constructor_partial_failures_are_atomic() @test
{
	mitos::MitosParseResult parsed = mitos::parse_program(
		"main() of I64:\n  42\nend\n", mem);
	defer parsed.deinit();
	assert(parsed.ok());
	mitos::DeltaProgramBuildResult lowered = mitos::lower_delta_program(&parsed.program, mem);
	defer lowered.deinit();
	assert(lowered.ok());
	DeltaNetCompileResult compiled = delta_net_abstract_machine::compile_delta_nets(
		&lowered.program, &parsed.program, mem);
	defer compiled.deinit();
	assert(compiled.ok());
	DeltaNetExecution execution;
	defer execution.deinit();
	assert(execution.init(&lowered.program, &compiled.image, mem));
	usz graph_before;
	assert(delta_net_abstract_machine::replicator_net_owned_bytes(
		&execution.net, &graph_before));
	usz payload_before = execution.net.node_payload_bytes;
	usz metadata_before = execution.reservation_metadata_committed;

	delta_net_abstract_machine::DeltaNetStageReservation context;
	assert(execution.prepare_stage_reservation(1, 0, 0, 0, &context));
	assert(!execution.observation_allowed());
	assert(!execution.net.nodes.observation_allowed()
		&& !execution.net.ports.observation_allowed()
		&& !execution.net.wires.observation_allowed()
		&& !execution.net.interfaces.observation_allowed());
	assert(!delta_net_abstract_machine::validate_net(&execution.net));
	StageObserverContext observer_context = { .net = &execution.net };
	Thread observer_thread;
	if (catch observer_thread.create(&stage_observer_lifecycle_worker,
		&observer_context, { .stack_size = 64 * 1024 }))
	{ unreachable("failed to start staged observer"); }
	for (uint i = 0; i < 5000 && !observer_context.ready.load(); i++)
	{ thread::sleep_ms(1)!!; }
	assert(observer_context.ready.load() != 0);
	observer_context.go.store(1);
	for (uint i = 0; i < 5000 && !observer_context.attempted.load(); i++)
	{ thread::sleep_ms(1)!!; }
	assert(observer_context.attempted.load() != 0);
	assert(observer_context.done.load() == 0);
	assert(execution.drive(false) == DELTA_REDUCTION_RULE_ERROR);
	assert(delta_net_abstract_machine::delta_net_stage_new_eraser(
		&execution.runtime, CHILD, &context)
		== delta_net_abstract_machine::INVALID_NET_REF);
	assert(delta_net_abstract_machine::delta_net_stage_reservation_release(
		&execution.runtime, &context));
	(void)observer_thread.join();
	assert(observer_context.done.load() != 0);
	assert(execution.observation_allowed());
	execution.runtime.diagnostic.deinit();
	execution.runtime.failed = false;

	assert(execution.prepare_stage_reservation(1, 1, 0, 0, &context));
	assert(delta_net_abstract_machine::delta_net_stage_new_fan(
		&execution.runtime, PARENT, &context)
		== delta_net_abstract_machine::INVALID_NET_REF);
	assert(delta_net_abstract_machine::delta_net_stage_reservation_release(
		&execution.runtime, &context));
	execution.runtime.diagnostic.deinit();
	execution.runtime.failed = false;

	assert(execution.prepare_stage_reservation(1, 1, 0, 0, &context));
	assert(delta_net_abstract_machine::delta_net_stage_new_agent(
		&execution.runtime, TYPE_VALUE_AGENT, 1, 0, 0, 0, &context)
		== delta_net_abstract_machine::INVALID_NET_REF);
	assert(delta_net_abstract_machine::delta_net_stage_reservation_release(
		&execution.runtime, &context));
	execution.runtime.diagnostic.deinit();
	execution.runtime.failed = false;

	assert(execution.prepare_stage_reservation(1, 1, 0, 0, &context));
	assert(delta_net_abstract_machine::delta_net_stage_new_replicator(
		&execution.runtime, 1, CHILD, 0, false, 0, &context)
		== delta_net_abstract_machine::INVALID_NET_REF);
	assert(delta_net_abstract_machine::delta_net_stage_reservation_release(
		&execution.runtime, &context));
	usz graph_after;
	assert(delta_net_abstract_machine::replicator_net_owned_bytes(
		&execution.net, &graph_after));
	assert(graph_after == graph_before);
	assert(execution.net.node_payload_bytes == payload_before);
	assert(execution.reservation_metadata_committed
		== metadata_before + execution.runtime.diagnostic.workspace_bytes);
	assert(delta_net_abstract_machine::validate_net(&execution.net));
}

fn void bounded_template_commit_publishes_only_surviving_eraser_generations() @test
{
	mitos::MitosParseResult parsed = mitos::parse_program(
		"main() of I64:\n  42\nend\n", mem);
	defer parsed.deinit();
	assert(parsed.ok());
	mitos::DeltaProgramBuildResult lowered = mitos::lower_delta_program(&parsed.program, mem);
	defer lowered.deinit();
	assert(lowered.ok());
	DeltaNetCompileResult compiled = delta_net_abstract_machine::compile_delta_nets(
		&lowered.program, &parsed.program, mem);
	defer compiled.deinit();
	assert(compiled.ok());
	DeltaNetExecution execution;
	defer execution.deinit();
	assert(execution.init(&lowered.program, &compiled.image, mem));
	usz graph_before;
	assert(delta_net_abstract_machine::replicator_net_owned_bytes(
		&execution.net, &graph_before));
	usz live_before = execution.net.nodes.live_count;
	for (usz cycle = 0; cycle < 16; cycle++)
	{
		delta_net_abstract_machine::DeltaNetStageReservation context;
		assert(execution.prepare_stage_reservation(1, 1, 0, 0, &context));
		delta_net_abstract_machine::DeltaNetStage stage;
		assert(stage.init(&execution.runtime, 1, &context));
		NetRef published = stage.keep(delta_net_abstract_machine::delta_net_stage_new_eraser(
			&execution.runtime, CHILD, &context));
		assert(published != delta_net_abstract_machine::INVALID_NET_REF);
		stage.committed = true;
		stage.deinit();
		assert(stage.cleanup_ok);
		assert(execution.net.nodes.contains_ref(published));
		assert(execution.net.nodes.get_ref(published).type == ERASER);
		assert(delta_net_abstract_machine::delta_net_destroy_checked(
			&execution.runtime, null, published));
		assert(execution.net.nodes.live_count == live_before);
		usz graph_after;
		assert(delta_net_abstract_machine::replicator_net_owned_bytes(
			&execution.net, &graph_after));
		assert(graph_after == graph_before);
	}

}
fn void committed_stage_failed_retirement_is_handed_off_before_free() @test
{
	mitos::MitosParseResult parsed = mitos::parse_program(
		"main() of I64:\n  42\nend\n", mem);
	defer parsed.deinit();
	assert(parsed.ok());
	mitos::DeltaProgramBuildResult lowered = mitos::lower_delta_program(&parsed.program, mem);
	defer lowered.deinit();
	assert(lowered.ok());
	DeltaNetCompileResult compiled = delta_net_abstract_machine::compile_delta_nets(
		&lowered.program, &parsed.program, mem);
	defer compiled.deinit();
	assert(compiled.ok());
	DeltaNetExecution execution;
	assert(execution.init(&lowered.program, &compiled.image, mem));
	usz graph_before;
	assert(delta_net_abstract_machine::replicator_net_owned_bytes(
		&execution.net, &graph_before));
	execution.config.max_metadata_bytes = 0;
	DeltaNetStage oom_stage;
	assert(!oom_stage.init(&execution.runtime, 1));
	assert(oom_stage.nodes.len == 0 && oom_stage.retirement_records.len == 0);
	usz graph_after;
	assert(delta_net_abstract_machine::replicator_net_owned_bytes(
		&execution.net, &graph_after));
	assert(graph_after == graph_before);
	execution.runtime.diagnostic.deinit();
	execution.runtime.failed = false;
	execution.config.max_metadata_bytes = 256 * 1024 * 1024;
	DeltaNetStage stage;
	assert(stage.init(&execution.runtime, 1));
	NetRef eraser = stage.keep(delta_net_abstract_machine::delta_net_new_eraser(
		&execution.runtime, CHILD));
	assert(eraser != delta_net_abstract_machine::INVALID_NET_REF);
	assert(stage.record_failed_retirement(
		eraser, DELTA_RETIREMENT_STORAGE_PENDING));
	stage.committed = true;
	stage.deinit();
	assert(execution.failed_stage_retirements_len == 1);
	assert(!execution.observation_allowed());
	assert(!execution.deinit());
	assert(execution.retry_failed_stage_retirements());
	assert(execution.failed_stage_retirements_len == 0);
	assert(execution.observation_allowed());
	assert(execution.deinit());
}

fn void generic_stage_false_destroy_retains_parked_storage_until_ack() @test
{
	mitos::MitosParseResult parsed = mitos::parse_program(
		"main() of I64:\n  42\nend\n", mem);
	defer parsed.deinit();
	assert(parsed.ok());
	mitos::DeltaProgramBuildResult lowered = mitos::lower_delta_program(&parsed.program, mem);
	defer lowered.deinit();
	assert(lowered.ok());
	DeltaNetCompileResult compiled = delta_net_abstract_machine::compile_delta_nets(
		&lowered.program, &parsed.program, mem);
	defer compiled.deinit();
	assert(compiled.ok());
	DeltaNetExecution execution;
	assert(execution.init(&lowered.program, &compiled.image, mem));

	ModuleKey owner = mitos::core_module_key(mem);
	defer owner.deinit(mem);
	LayoutDescriptor descriptor = {
		.kind = LAYOUT_SEQUENCE, .copy_policy = COPY_SHARED_IMMUTABLE,
		.sized = false, .alignment = 1, .element_type = mitos::TYPE_ID_I64,
		.stable_key = mitos::symbol_key(
			&owner, SYMBOL_TYPE, "C06ParkedStageStorage", 0, "", mem
		)
	};
	defer descriptor.deinit(mem);
	LayoutHandleResult registered =
		mitos_storage::register_layout(
			&execution.net.storage, (mitos::TypeId)63, &descriptor);
	assert(registered.error == STORAGE_OK);
	char[1] bytes = { 7 };
	StorageHandleResult allocated = mitos_storage::allocate_shared_bytes(
		&execution.net.storage, registered.handle, bytes[..], 1, 1, 1);
	assert(allocated.error == STORAGE_OK);
	NetRef practical = delta_net_abstract_machine::new_practical_agent(
		&execution.net, ARRAY_AGENT, 0, 0, 63);
	assert(practical != delta_net_abstract_machine::INVALID_NET_REF);
	assert(delta_net_abstract_machine::practical_agent_take_storage(
		&execution.net, practical, &allocated.handle, 1, 1));
	StorageViewResult parked = mitos_storage::view(
		&execution.net.storage,
		execution.net.nodes.get_ref(practical).agent.practical.storage,
		0, 1, 1, 1);
	assert(parked.error == STORAGE_OK);

	DeltaNetStage overflow_stage;
	assert(!overflow_stage.init(&execution.runtime, usz::max));
	assert(overflow_stage.nodes.len == 0 && overflow_stage.retirement_records.len == 0);
	execution.runtime.diagnostic.deinit();
	execution.runtime.failed = false;
	DeltaNetStage stage;
	assert(stage.init(&execution.runtime, 1));
	assert(execution.net.nodes.claim(practical));
	assert(!delta_net_abstract_machine::delta_net_destroy_checked(
		&execution.runtime, &stage, practical));
	stage.committed = true;
	stage.deinit();
	assert(execution.failed_stage_retirements_len == 1);
	assert(!execution.retry_failed_stage_retirements());
	assert(execution.net.nodes.contains_ref(practical));
	assert(mitos_storage::close_view(&execution.net.storage, &parked.view) == STORAGE_OK);
	assert(execution.net.nodes.release_claim(practical));
	assert(execution.retry_failed_stage_retirements());
	assert(execution.failed_stage_retirements_len == 0);
	DeltaNetStage first_stage;
	DeltaNetStage second_stage;
	assert(first_stage.init(&execution.runtime, 1));
	assert(second_stage.init(&execution.runtime, 1));
	first_stage.committed = false;
	second_stage.committed = false;
	NetRef first_node = delta_net_abstract_machine::new_eraser(&execution.net, CHILD);
	NetRef second_node = delta_net_abstract_machine::new_eraser(&execution.net, CHILD);
	assert(execution.net.nodes.claim(first_node));
	assert(execution.net.nodes.claim(second_node));
	first_stage.keep(first_node);
	second_stage.keep(second_node);
	assert(!delta_net_abstract_machine::destroy_node(&execution.net, first_node));
	assert(!delta_net_abstract_machine::destroy_node(&execution.net, second_node));
	assert(first_stage.record_failed_retirement(
		first_node, DELTA_RETIREMENT_STORAGE_PENDING, true));
	first_stage.committed = true;
	first_stage.deinit();
	second_stage.deinit();
	assert(execution.failed_stage_retirements_len == 2);
	assert(execution.net.nodes.release_claim(first_node));
	assert(execution.net.nodes.release_claim(second_node));
	assert(execution.retry_failed_stage_retirements());
	assert(execution.failed_stage_retirements_len == 0);
	DeltaNetStage claimed_overflow_stage;
	assert(claimed_overflow_stage.init(&execution.runtime, 1));
	NetRef overflow_node = delta_net_abstract_machine::new_eraser(&execution.net, CHILD);
	assert(execution.net.nodes.claim(overflow_node));
	claimed_overflow_stage.retirement_used = claimed_overflow_stage.retirement_records.len;
	assert(claimed_overflow_stage.record_failed_retirement(
		overflow_node, DELTA_RETIREMENT_STORAGE_PENDING, true));
	assert(claimed_overflow_stage.retirement_overflow_active
		&& claimed_overflow_stage.retirement_overflow.claimed);
	claimed_overflow_stage.retirement_used = 0;
	claimed_overflow_stage.committed = true;
	claimed_overflow_stage.deinit();
	usz overflow_index = execution.failed_stage_retirements_len - 1;
	assert(execution.failed_stage_retirements[overflow_index].reference == overflow_node
		&& execution.failed_stage_retirements[overflow_index].claimed);
	assert(execution.net.nodes.release_claim(overflow_node));
	assert(execution.retry_failed_stage_retirements());
	assert(execution.failed_stage_retirements_len == 0);
	execution.runtime.diagnostic.deinit();
	execution.runtime.failed = false;
	assert(execution.ensure_failed_retirement_capacity(256));
	DeltaNetRetirementRecord[] records = execution.failed_stage_retirements;
	for (usz i = 0; i < 256; i++)
	{
		records[i] = { .reference = delta_net_abstract_machine::INVALID_NET_REF,
			.status = DELTA_RETIREMENT_STALE_GENERATION };
	}
	execution.failed_stage_retirements_len = 256;
	DeltaNetStage rejected_stage;
	assert(!rejected_stage.init(&execution.runtime, 1));
	assert(execution.failed_stage_retirements_len == 256
		&& execution.failed_stage_retirements[0].status == DELTA_RETIREMENT_STALE_GENERATION
		&& execution.failed_stage_retirements[255].status == DELTA_RETIREMENT_STALE_GENERATION);
	execution.failed_stage_retirements_len = 0;
	usz queue_capacity = execution.failed_stage_retirements_capacity;
	execution.config.max_metadata_bytes = execution.reservation_metadata_committed;
	DeltaNetStage budget_rejected;
	assert(!budget_rejected.init(&execution.runtime, queue_capacity));
	assert(execution.failed_stage_retirements_len == 0
		&& execution.failed_stage_retirements_capacity == queue_capacity);
	execution.config.max_metadata_bytes = 256 * 1024 * 1024;
	execution.runtime.diagnostic.deinit();
	execution.runtime.failed = false;
	DeltaNetStage large_stage;
	assert(large_stage.init(&execution.runtime, 300));
	assert(execution.failed_stage_retirements_capacity >= 308);
	large_stage.deinit();
	assert(execution.observation_allowed());
	NetRef old = delta_net_abstract_machine::new_eraser(&execution.net, CHILD);
	assert(execution.net.nodes.claim(old));
	assert(delta_net_abstract_machine::destroy_node_with_claim(&execution.net, old, true));
	NetRef fresh = delta_net_abstract_machine::new_eraser(&execution.net, CHILD);
	NetRef overflow = delta_net_abstract_machine::new_eraser(&execution.net, CHILD);
	assert(execution.net.nodes.claim(overflow));
	execution.failed_stage_retirements_len = execution.failed_stage_retirements_capacity;
	execution.config.max_metadata_bytes = execution.reservation_metadata_committed;
	assert(!delta_net_abstract_machine::delta_net_destroy_checked(
		&execution.runtime, null, overflow));
	assert(execution.failed_retirement_overflow_active
		&& execution.net.nodes.contains_ref(overflow));
	assert(!execution.deinit());
	execution.failed_stage_retirements_len = 0;
	execution.config.max_metadata_bytes = 256 * 1024 * 1024;
	assert(execution.net.nodes.release_claim(overflow));
	assert(execution.retry_failed_stage_retirements());
	assert(!execution.failed_retirement_overflow_active
		&& !execution.net.nodes.contains_ref(overflow));
	execution.runtime.diagnostic.deinit();
	execution.runtime.failed = false;
	assert(fresh.id == old.id && fresh.generation != old.generation);
	assert(execution.retain_failed_retirement(old, DELTA_RETIREMENT_STORAGE_PENDING));
	assert(!execution.retry_failed_stage_retirements());
	assert(execution.net.nodes.contains_ref(fresh));
	execution.failed_stage_retirements_len = 0;
	assert(delta_net_abstract_machine::destroy_node(&execution.net, fresh));
	execution.runtime.failed = false;
	assert(execution.deinit());
}

fn void runtime_diagnostic_retains_admitted_message_or_reports_resource_failure() @test
{
 mitos::MitosParseResult parsed = mitos::parse_program("main() of I64:\n 42\nend\n", mem);
 defer parsed.deinit();
 assert(parsed.ok());
 mitos::DeltaProgramBuildResult lowered = mitos::lower_delta_program(&parsed.program, mem);
 defer lowered.deinit();
 assert(lowered.ok());
 DeltaNetCompileResult compiled = delta_net_abstract_machine::compile_delta_nets(
  &lowered.program, &parsed.program, mem);
 defer compiled.deinit();
 assert(compiled.ok());
 DeltaNetExecution execution;
 assert(execution.init(&lowered.program, &compiled.image, mem));
 usz available = (usz)execution.metadata_available_bytes.load();
 ulong dynamic = execution.metadata_dynamic_bytes.load();
 String first_error = "original execution failure";
 usz competing = available - first_error.len + 1;
 assert(execution.try_charge_native_metadata(competing));
 delta_net_abstract_machine::delta_net_fail(&execution.runtime, first_error);
 assert(execution.runtime.failed && execution.runtime.diagnostic.message.len
  && execution.runtime.diagnostic.message != first_error);
 assert(execution.metadata_available_bytes.load() == first_error.len - 1
  && execution.metadata_dynamic_bytes.load() == dynamic + competing);
 execution.runtime.diagnostic.deinit();
 execution.runtime.diagnostic.deinit();
 assert(execution.metadata_available_bytes.load() == first_error.len - 1);
 execution.runtime.failed = false;
 execution.release_metadata_charge(1);
 competing--;
 delta_net_abstract_machine::delta_net_fail(&execution.runtime, first_error);
 assert(execution.runtime.failed && execution.runtime.diagnostic.message == first_error);
 assert(execution.metadata_available_bytes.load() == 0);
 assert(!execution.try_charge_native_metadata(1));
 delta_net_abstract_machine::delta_net_fail(&execution.runtime, "later execution failure");
 assert(execution.runtime.diagnostic.message == first_error
  && execution.metadata_available_bytes.load() == 0);
 execution.staging_active = true;
 assert(!execution.deinit());
 assert(execution.runtime.diagnostic.message == first_error
  && execution.metadata_available_bytes.load() == 0);
 execution.staging_active = false;
 execution.runtime.diagnostic.deinit();
 execution.runtime.diagnostic.deinit();
 assert(execution.metadata_available_bytes.load() == first_error.len
  && execution.metadata_dynamic_bytes.load() == dynamic + competing);
 execution.release_metadata_charge(competing);
 assert(execution.metadata_available_bytes.load() == available);
 execution.runtime.failed = false;
 assert(execution.drive() == DELTA_REDUCTION_DONE);
 assert(execution.formatted == "42");
 assert(execution.deinit());
}
