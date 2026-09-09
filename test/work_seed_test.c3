module delta_net_abstract_machine::work_seed_test;

import delta_net_abstract_machine;
import delta_net_abstract_machine::mitos;
import delta_net_abstract_machine::node_interaction_test;


fn void init_seed_execution(String source, mitos::MitosParseResult* parsed,
 mitos::DeltaProgramBuildResult* lowered, DeltaNetCompileResult* compiled,
 DeltaNetExecution* execution) @private
{
	*parsed = mitos::parse_program(source, mem);
	assert(parsed.ok());
	*lowered = mitos::lower_delta_program(&parsed.program, mem);
	assert(lowered.ok());
	*compiled = delta_net_abstract_machine::compile_delta_nets(
		&lowered.program, &parsed.program, mem);
	assert(compiled.ok());
	assert(execution.init(&lowered.program, &compiled.image, mem));
}

fn bool seed_descriptors_equal(DeltaWorkDescriptor* a,
 DeltaWorkDescriptor* b) @private
{
	return a.node == b.node && a.outgoing == b.outgoing
		&& a.incoming == b.incoming
		&& a.execution_token.execution == b.execution_token.execution
		&& a.dependencies_start == b.dependencies_start
		&& a.dependencies_count == b.dependencies_count
		&& a.order == b.order && a.speculative == b.speculative
		&& a.disposition == b.disposition;
}


struct SeedCredit @private
{
	usz used;
	usz limit;
}

fn bool seed_reserve(usz bytes, void* context) @private
{
	SeedCredit* credit = (SeedCredit*)context;
	if (credit.used > credit.limit || bytes > credit.limit - credit.used) { return false; }
	credit.used += bytes;
	return true;
}

fn void seed_release(usz bytes, void* context) @private
{
	SeedCredit* credit = (SeedCredit*)context;
	assert(bytes <= credit.used);
	credit.used -= bytes;
}

fn bool seed_acknowledge(Net* net, DeltaMutationChange* change, void* context) @private
{
	return true;
}

fn DeltaReductionConfig seed_fixture_config(SeedCredit* credit) @private
{
	return {
		.max_metadata_bytes = credit.limit,
		.max_nodes = 256,
		.leaf = &node_interaction_test::shared_collector_dependencies,
		.trusted_leaf = &node_interaction_test::shared_collector_dependencies,
		.prepare_leaf = &delta_net_abstract_machine::delta_net_prepare_leaf,
		.trusted_prepare = &delta_net_abstract_machine::delta_net_prepare_leaf,
		.reserve_workspace = &seed_reserve,
		.release_workspace = &seed_release,
		.workspace_context = credit,
	};
}

fn void work_seed_rejects_malformed_graph_without_retained_admission() @test
{
	Net net;
	net.init();
	defer net.free();
	NetRef root = delta_net_abstract_machine::new_interface(&net, ROOT, "");
	SeedCredit credit = { .limit = 1024 * 1024 };
	DeltaMutationJournal journal;
	assert(journal.init(&net, mem, &seed_reserve, &seed_release, &credit));
	defer journal.deinit();
	usz before = credit.used;
	DeltaReductionConfig config = seed_fixture_config(&credit);
	DeltaWorkSeed seed;
	assert(!seed.init(&net, root, &journal, &config));
	assert(seed.failure == DELTA_REDUCTION_INVALID_NET);
	assert(!seed.valid(seed.authority.token));
	assert(seed.deinit());
	assert(credit.used == before, "Rejected malformed input must release seed admission");
}

fn void run_seed_core_topology(bool intersecting) @private
{
	Net net;
	net.init();
	defer net.free();
	// Same concrete collector topology as the CPU shared-boundary regression.
	NetRef collector = delta_net_abstract_machine::new_practical_agent(&net, ARRAY_AGENT, 6);
	NetRef root = delta_net_abstract_machine::new_interface(&net, ROOT, "");
	PracticalAgent* array = &net.nodes.get_ref(collector).agent.practical;
	delta_net_abstract_machine::connect(&net, net.interfaces.get_ref(root).port, array.principal);
	NetRef[6] applications;
	NetRef[6] variables;
	NetRef[6] arguments;
	for (usz i = 0; i < 6; i++)
	{
		NetRef value = delta_net_abstract_machine::new_practical_agent(
			&net, I64_AGENT, 0, 0, (uint)mitos::TYPE_ID_I64, 20 + (long)i * 2);
		NetRef lambda = delta_net_abstract_machine::new_fan(&net, PARENT);
		NetRef application = delta_net_abstract_machine::new_fan(&net, CHILD);
		applications[i] = application;
		Fan a = net.nodes.get_ref(lambda).agent.fan;
		Fan b = net.nodes.get_ref(application).agent.fan;
		if (intersecting)
		{
			delta_net_abstract_machine::connect(&net, a.left, net.nodes.get_ref(value).agent.practical.principal);
			variables[i] = a.right;
			arguments[i] = b.right;
		}
		else
		{
			delta_net_abstract_machine::connect(&net, a.left, a.right);
			delta_net_abstract_machine::connect(&net, b.right, net.nodes.get_ref(value).agent.practical.principal);
		}
		delta_net_abstract_machine::connect(&net, a.principal, b.principal);
		delta_net_abstract_machine::connect(&net, b.left, array.auxiliaries[i]);
	}
	if (intersecting)
	{
		for (usz i = 0; i < 6; i++)
		{ delta_net_abstract_machine::connect(&net, variables[i], arguments[i ^ 1]); }
	}
	Wire[32] before;
	SlotId wires = net.wires.next_id;
	assert(wires <= before.len);
	for (SlotId id = 0; id < wires; id++) { before[id] = *net.wires.get_ref_id(id); }
	usz nodes = net.nodes.live_count;
	SeedCredit credit = { .limit = 8 * 1024 * 1024 };
	DeltaMutationJournal journal;
	assert(journal.init(&net, mem, &seed_reserve, &seed_release, &credit));
	defer journal.deinit();
	assert(journal.begin());
	delta_net_abstract_machine::net_mutation_touch_node(&net, collector);
	array.semantic_id = 42;
	assert(journal.finish(true));
	assert(journal.drain(&seed_acknowledge, null));
	ulong collector_version;
	assert(journal.stamp(MUTATION_NODE, collector, &collector_version));
	assert(collector_version != collector.generation,
		"The witness must distinguish mutation versions from slot generations");
	DeltaReductionConfig config = seed_fixture_config(&credit);
	DeltaWorkSeed seed;
	assert(seed.init(&net, root, &journal, &config));
	defer seed.deinit();
	bool[6] found;
	usz ready = 0;
	for (usz i = 0; i < seed.count; i++)
	{
		DeltaWorkDescriptor descriptor;
		assert(seed.lookup(seed.issued, i, &descriptor));
		if (descriptor.node == collector)
		{
			assert(descriptor.node_version == collector_version,
				"A seed must capture same-generation mutation freshness");
		}
		if (descriptor.disposition != WORK_CORE_READY) { continue; }
		usz matched = 0;
		foreach (index, application : applications)
		{
			if (descriptor.node != application) { continue; }
			assert(!found[index]);
			found[index] = true;
			matched++;
		}
		assert(matched == 1, "Only the six demanded beta pairs are initially core-ready");
		ready++;
	}
	assert(ready == 6, "Every demanded beta pair must remain discoverable, including shared-boundary conflicts");
	assert(net.nodes.live_count == nodes && net.wires.next_id == wires);
	for (SlotId id = 0; id < wires; id++)
	{
		assert(net.wires.contains_id(id));
		Wire* after = net.wires.get_ref_id(id);
		assert(after.a == before[id].a && after.b == before[id].b,
			"Seeding must not rewrite any collector or redex wire");
	}
	assert(delta_net_abstract_machine::validate_net(&net));
}

fn void work_seed_core_redexes_are_independent_and_rewrite_free() @test
{
	run_seed_core_topology(false);
}

fn void work_seed_retains_conflicting_boundary_candidates() @test
{
	run_seed_core_topology(true);
}

fn DeltaLeafResult seed_observable_peer_probe(Net* net, NetRef incoming, bool commit, void* context) @private
{
	Node* node = net.nodes.get_ref(net.ports.get_ref(incoming).node_id);
	if (node.type == REPLICATOR && node.agent.replicator.observable) return { .status = DELTA_LEAF_DONE };
	return node_interaction_test::shared_collector_dependencies(net, incoming, commit, context);
}

fn void work_seed_observable_replicator_peer_revisits_without_coordinator_ready() @test
{
	Net net;
	net.init();
	defer net.free();
	NetRef collector = delta_net_abstract_machine::new_practical_agent(&net, ARRAY_AGENT, 1);
	NetRef root = delta_net_abstract_machine::new_interface(&net, ROOT, "");
	PracticalAgent* array = &net.nodes.get_ref(collector).agent.practical;
	delta_net_abstract_machine::connect(&net, net.interfaces.get_ref(root).port, array.principal);
	NetRef application = delta_net_abstract_machine::new_fan(&net, CHILD);
	Fan app = net.nodes.get_ref(application).agent.fan;
	long[1] deltas = { 0 };
	NetRef sharing = delta_net_abstract_machine::new_replicator(&net, 0, deltas[..], UNPAIRED, PARENT, true, 101);
	Replicator* rep = &net.nodes.get_ref(sharing).agent.replicator;
	NetRef first = delta_net_abstract_machine::new_practical_agent(&net, I64_AGENT, 0, 0, (uint)mitos::TYPE_ID_I64, 20);
	NetRef second = delta_net_abstract_machine::new_practical_agent(&net, I64_AGENT, 0, 0, (uint)mitos::TYPE_ID_I64, 22);
	delta_net_abstract_machine::connect(&net, app.left, array.auxiliaries[0]);
	delta_net_abstract_machine::connect(&net, app.principal, rep.principal);
	delta_net_abstract_machine::connect(&net, app.right, net.nodes.get_ref(second).agent.practical.principal);
	delta_net_abstract_machine::connect(&net, rep.auxiliaries[0], net.nodes.get_ref(first).agent.practical.principal);
	Wire[16] before;
	SlotId wires = net.wires.next_id;
	assert(wires <= before.len);
	for (SlotId id = 0; id < wires; id++) { before[id] = *net.wires.get_ref_id(id); }
	usz nodes = net.nodes.live_count;
	SeedCredit credit = { .limit = 8 * 1024 * 1024 };
	DeltaMutationJournal journal;
	assert(journal.init(&net, mem, &seed_reserve, &seed_release, &credit));
	defer journal.deinit();
	DeltaReductionConfig config = {
		.max_metadata_bytes = credit.limit,
		.max_nodes = 256,
		.leaf = &seed_observable_peer_probe,
		.trusted_leaf = &seed_observable_peer_probe,
		.prepare_leaf = &delta_net_abstract_machine::delta_net_prepare_leaf,
		.trusted_prepare = &delta_net_abstract_machine::delta_net_prepare_leaf,
		.reserve_workspace = &seed_reserve,
		.release_workspace = &seed_release,
		.workspace_context = &credit,
	};
	DeltaWorkSeed seed;
	assert(seed.init(&net, root, &journal, &config));
	defer seed.deinit();
	bool saw_sharing_value = false;
	for (usz i = 0; i < seed.count; i++)
	{
		DeltaWorkDescriptor descriptor;
		assert(seed.lookup(seed.issued, i, &descriptor));
		assert(!(descriptor.node == application && descriptor.disposition == WORK_COORDINATOR_READY),
			"An observable-replicator peer must revisit from the practical endpoint, not admit core work");
		if (descriptor.node == sharing && descriptor.disposition == WORK_VALUE) saw_sharing_value = true;
	}
	assert(saw_sharing_value, "Traversal must reach the observable peer through the FAN principal");
	assert(net.nodes.live_count == nodes && net.wires.next_id == wires);
	for (SlotId id = 0; id < wires; id++)
	{
		assert(net.wires.contains_id(id));
		Wire* after = net.wires.get_ref_id(id);
		assert(after.a == before[id].a && after.b == before[id].b,
			"Seeding must not rewrite wires while classifying the observable peer");
	}
	assert(delta_net_abstract_machine::validate_net(&net));
}

fn NetRef seed_wire_collector_demand(Net* net, NetRef port) @private
{
	NetRef collector = delta_net_abstract_machine::new_practical_agent(net, ARRAY_AGENT, 1);
	NetRef root = delta_net_abstract_machine::new_interface(net, ROOT, "");
	PracticalAgent* array = &net.nodes.get_ref(collector).agent.practical;
	delta_net_abstract_machine::connect(net, net.interfaces.get_ref(root).port, array.principal);
	delta_net_abstract_machine::connect(net, array.auxiliaries[0], port);
	return root;
}

fn void seed_assert_unmodified(Net* net, Wire[] before, SlotId wires, usz nodes) @private
{
	assert(net.nodes.live_count == nodes && net.wires.next_id == wires);
	for (SlotId id = 0; id < wires; id++)
	{
		assert(net.wires.contains_id(id));
		Wire* after = net.wires.get_ref_id(id);
		assert(after.a == before[id].a && after.b == before[id].b,
			"Seeding must not rewrite the graph while classifying coordinator work");
	}
	assert(delta_net_abstract_machine::validate_net(net));
}

fn bool seed_has_coordinator_ready(DeltaWorkSeed* seed, NetRef node) @private
{
	for (usz i = 0; i < seed.count; i++)
	{
		DeltaWorkDescriptor descriptor;
		assert(seed.lookup(seed.issued, i, &descriptor));
		if (descriptor.node == node && descriptor.disposition == WORK_COORDINATOR_READY) return true;
	}
	return false;
}

fn void work_seed_merge_match_admits_coordinator_ready() @test
{
	Net net;
	net.init();
	defer net.free();
	NetRef collector = delta_net_abstract_machine::new_practical_agent(&net, ARRAY_AGENT, 2);
	NetRef root = delta_net_abstract_machine::new_interface(&net, ROOT, "");
	PracticalAgent* array = &net.nodes.get_ref(collector).agent.practical;
	delta_net_abstract_machine::connect(&net, net.interfaces.get_ref(root).port, array.principal);
	NetRef earlier = delta_net_abstract_machine::new_practical_agent(&net, I64_AGENT, 0);
	delta_net_abstract_machine::connect(&net, array.auxiliaries[0], net.nodes.get_ref(earlier).agent.practical.principal);
	long[1] outer_deltas = { 1 };
	long[1] inner_deltas = { 1 };
	NetRef outer = delta_net_abstract_machine::new_replicator(&net, 0, outer_deltas[..], UNPAIRED, PARENT);
	NetRef inner = delta_net_abstract_machine::new_replicator(&net, 0, inner_deltas[..], UNPAIRED, PARENT);
	NetRef value = delta_net_abstract_machine::new_practical_agent(&net, I64_AGENT, 0);
	Replicator* a = &net.nodes.get_ref(outer).agent.replicator;
	Replicator* b = &net.nodes.get_ref(inner).agent.replicator;
	NetRef retained_auxiliary = b.auxiliaries[0];
	delta_net_abstract_machine::connect(&net, array.auxiliaries[1], a.principal);
	delta_net_abstract_machine::connect(&net, a.auxiliaries[0], b.principal);
	delta_net_abstract_machine::connect(&net, retained_auxiliary, net.nodes.get_ref(value).agent.practical.principal);
	DeltaSerialMergeMatch guard;
	assert(delta_net_abstract_machine::delta_serial_merge_match(&net, inner, &guard));
	Wire[32] before;
	SlotId wires = net.wires.next_id;
	assert(wires <= before.len);
	for (SlotId id = 0; id < wires; id++) { before[id] = *net.wires.get_ref_id(id); }
	usz nodes = net.nodes.live_count;
	SeedCredit credit = { .limit = 8 * 1024 * 1024 };
	DeltaMutationJournal journal;
	assert(journal.init(&net, mem, &seed_reserve, &seed_release, &credit));
	defer journal.deinit();
	DeltaReductionConfig config = seed_fixture_config(&credit);
	DeltaWorkSeed seed;
	assert(seed.init(&net, root, &journal, &config));
	defer seed.deinit();
	assert(seed_has_coordinator_ready(&seed, inner), "A merge-matched inner replicator must seed WORK_COORDINATOR_READY");
	seed_assert_unmodified(&net, before[..], wires, nodes);
}

fn void work_seed_decay_ready_admits_coordinator_ready() @test
{
	Net net;
	net.init();
	defer net.free();
	long[1] deltas = { 0 };
	NetRef decaying = delta_net_abstract_machine::new_replicator(&net, 0, deltas[..], UNPAIRED, PARENT);
	Replicator* rep = &net.nodes.get_ref(decaying).agent.replicator;
	NetRef eraser = delta_net_abstract_machine::new_eraser(&net, PARENT);
	delta_net_abstract_machine::connect(&net, rep.auxiliaries[0], net.nodes.get_ref(eraser).agent.eraser.principal);
	NetRef root = seed_wire_collector_demand(&net, rep.principal);
	usz erased = 0;
	assert(delta_net_abstract_machine::delta_serial_decay_ready(&net, decaying, &erased) && erased == 1);
	Wire[16] before;
	SlotId wires = net.wires.next_id;
	assert(wires <= before.len);
	for (SlotId id = 0; id < wires; id++) { before[id] = *net.wires.get_ref_id(id); }
	usz nodes = net.nodes.live_count;
	SeedCredit credit = { .limit = 8 * 1024 * 1024 };
	DeltaMutationJournal journal;
	assert(journal.init(&net, mem, &seed_reserve, &seed_release, &credit));
	defer journal.deinit();
	DeltaReductionConfig config = seed_fixture_config(&credit);
	DeltaWorkSeed seed;
	assert(seed.init(&net, root, &journal, &config));
	defer seed.deinit();
	assert(seed_has_coordinator_ready(&seed, decaying), "A decay-ready replicator must seed WORK_COORDINATOR_READY");
	seed_assert_unmodified(&net, before[..], wires, nodes);
}

fn void work_seed_pair_match_admits_coordinator_ready() @test
{
	Net net;
	net.init();
	defer net.free();
	long[2] first_deltas = { 1, 0 };
	long[1] second_deltas = { 1 };
	NetRef left = delta_net_abstract_machine::new_replicator(&net, 0, first_deltas[..], UNPAIRED, CHILD);
	NetRef right = delta_net_abstract_machine::new_replicator(&net, 0, second_deltas[..], UNPAIRED, PARENT);
	Replicator* first_rep = &net.nodes.get_ref(left).agent.replicator;
	Replicator* second_rep = &net.nodes.get_ref(right).agent.replicator;
	delta_net_abstract_machine::connect(&net, first_rep.principal, second_rep.principal);
	delta_net_abstract_machine::connect(&net, first_rep.auxiliaries[0], second_rep.auxiliaries[0]);
	NetRef root = seed_wire_collector_demand(&net, first_rep.auxiliaries[1]);
	DeltaSerialPairMatch guard;
	assert(delta_net_abstract_machine::delta_serial_pair_match(&net, left, false, &guard) == 1);
	Wire[16] before;
	SlotId wires = net.wires.next_id;
	assert(wires <= before.len);
	for (SlotId id = 0; id < wires; id++) { before[id] = *net.wires.get_ref_id(id); }
	usz nodes = net.nodes.live_count;
	SeedCredit credit = { .limit = 8 * 1024 * 1024 };
	DeltaMutationJournal journal;
	assert(journal.init(&net, mem, &seed_reserve, &seed_release, &credit));
	defer journal.deinit();
	DeltaReductionConfig config = seed_fixture_config(&credit);
	config.cpu_batch_size = 1;
	DeltaWorkSeed seed;
	assert(seed.init(&net, root, &journal, &config));
	defer seed.deinit();
	assert(seed_has_coordinator_ready(&seed, left), "A pair-matched replicator must seed WORK_COORDINATOR_READY");
	seed_assert_unmodified(&net, before[..], wires, nodes);
}

NetRef[2] seed_blocked_demands @private;

fn DeltaLeafResult seed_two_demand_probe(Net* net, NetRef incoming, bool commit, void* context) @private
{
	assert(!commit, "Seed probes must never commit a practical rewrite");
	Node* node = net.nodes.get_ref(net.ports.get_ref(incoming).node_id);
	if (node.type == I64_AGENT) return { .status = DELTA_LEAF_DONE };
	assert(node.type == ARRAY_AGENT);
	return { .status = DELTA_LEAF_BLOCKED, .demand_ports = seed_blocked_demands[..] };
}

fn void work_seed_blocked_copies_two_owned_demand_ports() @test
{
	Net net;
	net.init();
	defer net.free();
	NetRef collector = delta_net_abstract_machine::new_practical_agent(&net, ARRAY_AGENT, 2);
	NetRef root = delta_net_abstract_machine::new_interface(&net, ROOT, "");
	PracticalAgent* array = &net.nodes.get_ref(collector).agent.practical;
	delta_net_abstract_machine::connect(&net, net.interfaces.get_ref(root).port, array.principal);
	NetRef first = delta_net_abstract_machine::new_practical_agent(&net, I64_AGENT, 0, 0, (uint)mitos::TYPE_ID_I64, 20);
	NetRef second = delta_net_abstract_machine::new_practical_agent(&net, I64_AGENT, 0, 0, (uint)mitos::TYPE_ID_I64, 22);
	delta_net_abstract_machine::connect(&net, array.auxiliaries[0], net.nodes.get_ref(first).agent.practical.principal);
	delta_net_abstract_machine::connect(&net, array.auxiliaries[1], net.nodes.get_ref(second).agent.practical.principal);
	seed_blocked_demands[0] = array.auxiliaries[0];
	seed_blocked_demands[1] = array.auxiliaries[1];
	Wire[16] before;
	SlotId wires = net.wires.next_id;
	assert(wires <= before.len);
	for (SlotId id = 0; id < wires; id++) { before[id] = *net.wires.get_ref_id(id); }
	usz nodes = net.nodes.live_count;
	SeedCredit credit = { .limit = 8 * 1024 * 1024 };
	DeltaMutationJournal journal;
	assert(journal.init(&net, mem, &seed_reserve, &seed_release, &credit));
	defer journal.deinit();
	DeltaReductionConfig config = {
		.max_metadata_bytes = credit.limit,
		.max_nodes = 256,
		.leaf = &seed_two_demand_probe,
		.trusted_leaf = &seed_two_demand_probe,
		.prepare_leaf = &delta_net_abstract_machine::delta_net_prepare_leaf,
		.trusted_prepare = &delta_net_abstract_machine::delta_net_prepare_leaf,
		.reserve_workspace = &seed_reserve,
		.release_workspace = &seed_release,
		.workspace_context = &credit,
	};
	DeltaWorkSeed seed;
	assert(seed.init(&net, root, &journal, &config));
	defer seed.deinit();
	bool found = false;
	for (usz i = 0; i < seed.count; i++)
	{
		DeltaWorkDescriptor descriptor;
		assert(seed.lookup(seed.issued, i, &descriptor));
		if (descriptor.node != collector || descriptor.disposition != WORK_BLOCKED) continue;
		assert(descriptor.dependencies_count == 2, "A two-demand BLOCKED probe must copy both owned ports");
		found = true;
		ulong[2] stamped;
		assert(journal.stamp(MUTATION_PORT, seed_blocked_demands[0], &stamped[0]));
		assert(journal.stamp(MUTATION_PORT, seed_blocked_demands[1], &stamped[1]));
		for (usz edge = 0; edge < 2; edge++)
		{
			DeltaWorkDependency dependency;
			assert(seed.dependency(seed.issued, descriptor.dependencies_start + edge, &dependency));
			assert(dependency.port == seed_blocked_demands[edge]);
			assert(dependency.version == stamped[edge]);
		}
	}
	assert(found, "The two-demand collector must seed one WORK_BLOCKED descriptor");
	seed_assert_unmodified(&net, before[..], wires, nodes);
}

fn void work_seed_defers_errors_in_uninstantiated_bodies() @test
{
	mitos::MitosParseResult parsed;
	mitos::DeltaProgramBuildResult lowered;
	DeltaNetCompileResult compiled;
	DeltaNetExecution execution;
	init_seed_execution("main(): 1 / 0 end\n", &parsed, &lowered, &compiled, &execution);
	defer parsed.deinit();
	defer lowered.deinit();
	defer compiled.deinit();
	defer execution.deinit();
	assert(execution.seed_work());
	assert(!execution.runtime.failed, "Seeding must not execute the main body");
	assert(execution.drive() == DELTA_REDUCTION_RULE_ERROR,
		"The body error must remain observable when the program executes");
}

fn void work_seed_rejects_foreign_execution_token() @test
{
	mitos::MitosParseResult parsed_a;
	mitos::DeltaProgramBuildResult lowered_a;
	DeltaNetCompileResult compiled_a;
	DeltaNetExecution execution_a;
	init_seed_execution(`main():
 shared := spread(1, 2)
 action := do(delta): shared + delta end
 gather(action(20) + action(20))
end
`, &parsed_a, &lowered_a, &compiled_a, &execution_a);
	defer parsed_a.deinit();
	defer lowered_a.deinit();
	defer compiled_a.deinit();
	defer execution_a.deinit();
	mitos::MitosParseResult parsed_b;
	mitos::DeltaProgramBuildResult lowered_b;
	DeltaNetCompileResult compiled_b;
	DeltaNetExecution execution_b;
	init_seed_execution(`main():
 shared := spread(1, 2)
 action := do(delta): shared + delta end
 gather(action(20) + action(20))
end
`, &parsed_b, &lowered_b, &compiled_b, &execution_b);
	defer parsed_b.deinit();
	defer lowered_b.deinit();
	defer compiled_b.deinit();
	defer execution_b.deinit();
	assert(execution_a.seed_work() && execution_b.seed_work());
	// Same source lowers to matching slot highwater, so token identity (not
	// slot ids) must discriminate the two seeds.
	assert(execution_a.net.nodes.next_id == execution_b.net.nodes.next_id);
	DeltaWorkToken token_a = execution_a.work.authority.token;
	DeltaWorkToken token_b = execution_b.work.authority.token;
	assert(token_a.execution != 0 && token_b.execution != 0
		&& token_a.execution != token_b.execution);
	assert(execution_a.work.valid(token_a));
	assert(execution_b.work.valid(token_b));
	assert(!execution_a.work.valid(token_b));
	assert(!execution_b.work.valid(token_a));
	DeltaWorkToken empty = { .execution = 0 };
	assert(!execution_a.work.valid(empty));
	if (execution_a.work.count > 0)
	{
		DeltaWorkDescriptor control;
		assert(execution_a.work.lookup(token_a, 0, &control));
		DeltaWorkDescriptor rejected;
		assert(!execution_a.work.lookup(token_b, 0, &rejected));
		assert(!execution_b.work.lookup(token_a, 0, &rejected));
	}
	if (execution_a.work.dependency_count > 0)
	{
		DeltaWorkDependency edge;
		assert(!execution_a.work.dependency(token_b, 0, &edge));
	}
}

fn void work_seed_rejects_revoked_and_reopened_authority() @test
{
	mitos::MitosParseResult parsed;
	mitos::DeltaProgramBuildResult lowered;
	DeltaNetCompileResult compiled;
	DeltaNetExecution execution;
	init_seed_execution("main() of I64:\n 42\nend\n",
		&parsed, &lowered, &compiled, &execution);
	defer parsed.deinit();
	defer lowered.deinit();
	defer compiled.deinit();
	defer execution.deinit();
	assert(execution.seed_work());
	DeltaWorkToken issued = execution.work.authority.token;
	assert(execution.work.valid(issued));
	DeltaWorkSeed copied = execution.work;
	assert(!copied.valid(issued));
	assert(!copied.deinit());
	assert(execution.work.valid(issued), "A rejected copy cannot revoke or free the owner");
	execution.work.authority.revoke();
	assert(!execution.work.valid(issued));
	if (execution.work.count > 0)
	{
		DeltaWorkDescriptor rejected;
		assert(!execution.work.lookup(issued, 0, &rejected));
	}
	if (execution.work.dependency_count > 0)
	{
		DeltaWorkDependency edge;
		assert(!execution.work.dependency(issued, 0, &edge));
	}
	assert(execution.work.authority.open(&execution.net));
	DeltaWorkToken reopened = execution.work.authority.token;
	assert(reopened.execution != issued.execution);
	assert(!execution.work.valid(issued),
		"Revoked tokens never become valid again, even after reopening");
	assert(!execution.work.valid(reopened),
		"Reopening authority cannot rebind old seed records to a new execution");
}

fn void work_seed_rejects_post_mutation_epoch_after_stable_reinspection() @test
{
	mitos::MitosParseResult parsed;
	mitos::DeltaProgramBuildResult lowered;
	DeltaNetCompileResult compiled;
	DeltaNetExecution execution;
	init_seed_execution("double(value of I64) of I64:\n value + value\nend\nmain() of I64:\n double(21)\nend\n",
		&parsed, &lowered, &compiled, &execution);
	defer parsed.deinit();
	defer lowered.deinit();
	defer compiled.deinit();
	defer execution.deinit();
	assert(execution.seed_work());
	DeltaWorkToken token = execution.work.authority.token;
	ulong epoch = execution.work.epoch;
	assert(execution.mutations_initialized
		&& execution.mutations.epoch == epoch);
	assert(execution.work.valid(token));
	if (execution.work.count > 0)
	{
		DeltaWorkDescriptor first;
		assert(execution.work.lookup(token, 0, &first));
		DeltaWorkDescriptor repeat;
		assert(execution.work.lookup(token, 0, &repeat));
		assert(seed_descriptors_equal(&first, &repeat));
	}
	assert(execution.drive() == DELTA_REDUCTION_DONE);
	assert(execution.formatted == "42");
	assert(execution.reduction.counters.beta > 0);
	assert(execution.mutations.epoch != epoch,
		"Reduction must advance the journal past the initial seed epoch");
	if (execution.work.count > 0)
	{
		DeltaWorkDescriptor stale;
		assert(!execution.work.lookup(token, 0, &stale));
	}
	if (execution.work.dependency_count > 0)
	{
		DeltaWorkDependency edge;
		assert(!execution.work.dependency(token, 0, &edge));
	}
}

fn void work_seed_bounded_refusal_refunds_and_trusts_exact_config() @test
{
	mitos::MitosParseResult parsed;
	mitos::DeltaProgramBuildResult lowered;
	DeltaNetCompileResult compiled;
	parsed = mitos::parse_program("main() of I64:\n 42\nend\n", mem);
	defer parsed.deinit();
	assert(parsed.ok());
	lowered = mitos::lower_delta_program(&parsed.program, mem);
	defer lowered.deinit();
	assert(lowered.ok());
	compiled = delta_net_abstract_machine::compile_delta_nets(
		&lowered.program, &parsed.program, mem);
	defer compiled.deinit();
	assert(compiled.ok());
	TrackingAllocator tracker;
	tracker.init(mem);
	defer tracker.free();
	DeltaNetExecution execution;
	assert(execution.init(&lowered.program, &compiled.image, &tracker));
	defer execution.deinit();
	sz baseline = tracker.allocated();
	usz full_budget = execution.config.max_metadata_bytes;
	execution.config.max_metadata_bytes = 1;
	assert(!execution.seed_work(),
		"Seed admission without metadata credit must refuse");
	assert(tracker.allocated() == baseline,
		"Refused seed admission must retain no partial allocation");
	execution.config.max_metadata_bytes = full_budget;
	DeltaLeafPreparation trusted = execution.config.prepare_leaf;
	execution.config.prepare_leaf = null;
	assert(!execution.seed_work(),
		"Seeding without the exact trusted callback config must refuse");
	assert(!execution.work_requested && !execution.mutations_initialized,
		"A refused seed must leave ordinary drive behavior unchanged");
	assert(execution.drive() == DELTA_REDUCTION_DONE);
	assert(execution.formatted == "42");
	assert(execution.deinit());
	assert(tracker.allocated() == 0 && tracker.allocation_count() == 0);
	DeltaNetExecution reseeded;
	assert(reseeded.init(&lowered.program, &compiled.image, &tracker));
	defer reseeded.deinit();
	assert(reseeded.seed_work());
	DeltaWorkToken token = reseeded.work.authority.token;
	assert(reseeded.work.valid(token));
	assert(reseeded.work.failure == DELTA_REDUCTION_DONE);
	assert(reseeded.deinit());
	assert(tracker.allocated() == 0 && tracker.allocation_count() == 0);
	assert(reseeded.deinit());
	assert(tracker.allocated() == 0 && tracker.allocation_count() == 0);
}
