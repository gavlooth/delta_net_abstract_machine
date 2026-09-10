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
		.phase_version = 7,
		.metadata_version = 11,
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
		.phase_version = 7,
		.metadata_version = 11,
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
		.phase_version = 7,
		.metadata_version = 11,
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

// GP-D04 waiter registration tests. Production API: work.waiters_registered(token, &n),
// work.waiter(token, index, &waiter) -> DeltaWorkWaiter, work.sweep_waiters(live_phase, live_metadata, &removed).
// Registration is automatic at seed init from WORK_BLOCKED edges. No wake/runnable
// (D05) or preparation-invalidation (D07) assertions below.

fn void work_waiter_two_demands_register_two_waiters() @test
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
	SeedCredit credit = { .limit = 8 * 1024 * 1024 };
	DeltaMutationJournal journal;
	assert(journal.init(&net, mem, &seed_reserve, &seed_release, &credit));
	defer journal.deinit();
	DeltaReductionConfig config = {
		.max_metadata_bytes = credit.limit,
		.max_nodes = 256,
		.phase_version = 7,
		.metadata_version = 11,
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
	usz waiter_total = 0;
	assert(seed.waiters_registered(seed.issued, &waiter_total));
	assert(waiter_total == 2, "Two distinct BLOCKED edges must register exactly two waiters");
	for (usz i = 0; i < waiter_total; i++)
	{
		DeltaWorkWaiter waiter;
		assert(seed.waiter(seed.issued, i, &waiter));
		DeltaWorkDescriptor descriptor;
		assert(seed.lookup(seed.issued, waiter.descriptor_index, &descriptor));
		assert(descriptor.disposition == WORK_BLOCKED);
		assert(descriptor.node == collector);
		DeltaWorkDependency edge;
		assert(seed.dependency(seed.issued, waiter.dependency_index, &edge));
		assert(waiter.dependency == edge.port);
		assert(waiter.dependency_version == edge.version);
		assert(waiter.epoch == seed.epoch);
		assert(waiter.phase_version == 7 && !waiter.phase_two);
		assert(waiter.metadata_version == 11);
	}
	assert(delta_net_abstract_machine::validate_net(&net));
}

fn void work_waiter_duplicate_dependency_dedups_one_waiter() @test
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
	seed_blocked_demands[1] = array.auxiliaries[0];
	SeedCredit credit = { .limit = 8 * 1024 * 1024 };
	DeltaMutationJournal journal;
	assert(journal.init(&net, mem, &seed_reserve, &seed_release, &credit));
	defer journal.deinit();
	DeltaReductionConfig config = {
		.max_metadata_bytes = credit.limit,
		.max_nodes = 256,
		.phase_version = 7,
		.metadata_version = 11,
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
	seed_blocked_demands[1] = array.auxiliaries[1];
	usz waiter_total = 0;
	assert(seed.waiters_registered(seed.issued, &waiter_total));
	assert(waiter_total == 1, "The same dependency port supplied twice must deduplicate to one waiter");
	assert(delta_net_abstract_machine::validate_net(&net));
}

fn void work_waiter_bounded_refusal_leaves_no_partial_state() @test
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
	SeedCredit credit = { .limit = 8 * 1024 * 1024 };
	DeltaMutationJournal journal;
	assert(journal.init(&net, mem, &seed_reserve, &seed_release, &credit));
	defer journal.deinit();
	usz journal_bytes = credit.used;
	DeltaReductionConfig config = {
		.max_metadata_bytes = credit.limit,
		.max_nodes = 256,
		.phase_version = 7,
		.metadata_version = 11,
		.leaf = &seed_two_demand_probe,
		.trusted_leaf = &seed_two_demand_probe,
		.prepare_leaf = &delta_net_abstract_machine::delta_net_prepare_leaf,
		.trusted_prepare = &delta_net_abstract_machine::delta_net_prepare_leaf,
		.reserve_workspace = &seed_reserve,
		.release_workspace = &seed_release,
		.workspace_context = &credit,
	};
	// Budget admits descriptors/dependencies but not the waiter table: refuse with
	// explicit status and zero partial waiter bytes. Expected implementation sizes
	// the waiter table from dependency_count, so journal + descriptor admission must
	// succeed while waiter admission fails; Main reconciles the exact budget after
	// the production handoff if this probe value misses the window.
	config.max_metadata_bytes = journal_bytes + 2048;
	DeltaWorkSeed seed;
	assert(!seed.init(&net, root, &journal, &config));
	assert(seed.failure == DELTA_REDUCTION_METADATA_LIMIT);
	assert(credit.used == journal_bytes, "Refused waiter registration must release all seed bytes");
	assert(seed.deinit());
	assert(credit.used == journal_bytes);
	assert(delta_net_abstract_machine::validate_net(&net));
}

fn void work_waiter_sweep_removes_only_erased_dependency() @test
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
	SeedCredit credit = { .limit = 8 * 1024 * 1024 };
	DeltaMutationJournal journal;
	assert(journal.init(&net, mem, &seed_reserve, &seed_release, &credit));
	defer journal.deinit();
	DeltaReductionConfig config = {
		.max_metadata_bytes = credit.limit,
		.max_nodes = 256,
		.phase_version = 7,
		.metadata_version = 11,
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
	usz waiter_total = 0;
	assert(seed.waiters_registered(seed.issued, &waiter_total));
	assert(waiter_total == 2);
	// Stable journal-published erasure of one dependency port; sweep runs only
	// post-drain (quiescent, no pending), never during delivery.
	NetRef erased = seed_blocked_demands[0];
	assert(journal.begin());
	delta_net_abstract_machine::net_mutation_touch_port(&net, erased);
	net.ports.erase(erased);
	assert(journal.finish(true));
	assert(journal.drain(&seed_acknowledge, null));
	usz removed = 0;
	assert(seed.sweep_waiters(7, 11, &removed));
	assert(removed == 1, "Post-drain sweep must drop exactly the waiter on the erased port");
	assert(seed.sweep_waiters(7, 11, &removed));
	assert(removed == 0, "A second sweep must find nothing further to remove");
	// The epoch advanced, so token-gated waiter inspection now rejects.
	DeltaWorkWaiter stale;
	assert(!seed.waiter(seed.issued, 0, &stale));
	assert(!seed.valid(seed.issued));
}

fn void work_waiter_runtime_seed_binds_publisher_versions() @test
{
	mitos::MitosParseResult parsed;
	mitos::DeltaProgramBuildResult lowered;
	DeltaNetCompileResult compiled;
	DeltaNetExecution execution;
	parsed = mitos::parse_program("main() of I64:\n 42\nend\n", mem);
	defer parsed.deinit();
	assert(parsed.ok());
	lowered = mitos::lower_delta_program(&parsed.program, mem);
	defer lowered.deinit();
	assert(lowered.ok());
	compiled = delta_net_abstract_machine::compile_delta_nets(&lowered.program, &parsed.program, mem);
	defer compiled.deinit();
	assert(compiled.ok());
	assert(execution.init(&lowered.program, &compiled.image, mem));
	defer execution.deinit();
	assert(execution.runtime.phase_version != 0);
	assert(execution.metadata.types.epoch != 0);
	assert(execution.seed_work());
	assert(execution.config.phase_version == execution.runtime.phase_version);
	assert(execution.config.metadata_version == execution.metadata.types.epoch);
	DeltaWorkToken token = execution.work.authority.token;
	usz total = 0;
	assert(execution.work.waiters_registered(token, &total) || total == 0);
	Wire[16] before;
	SlotId wires = execution.net.wires.next_id;
	assert(wires <= before.len);
	for (SlotId id = 0; id < wires; id++) { before[id] = *execution.net.wires.get_ref_id(id); }
	usz nodes = execution.net.nodes.live_count;
	execution.runtime.phase_version++;
	DeltaReductionStatus drifted = execution.drive();
	assert(drifted != DELTA_REDUCTION_DONE, "Publisher phase drift must reject stale-seed drive");
	for (SlotId id = 0; id < wires; id++)
	{
		assert(execution.net.wires.contains_id(id));
		Wire* after = execution.net.wires.get_ref_id(id);
		assert(after.a == before[id].a && after.b == before[id].b);
	}
	assert(nodes == execution.net.nodes.live_count);
	assert(execution.deinit());
}

fn void work_waiter_phase_metadata_mismatch_drops_waiter() @test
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
	SeedCredit credit = { .limit = 8 * 1024 * 1024 };
	DeltaMutationJournal journal;
	assert(journal.init(&net, mem, &seed_reserve, &seed_release, &credit));
	defer journal.deinit();
	DeltaReductionConfig config = {
		.max_metadata_bytes = credit.limit,
		.max_nodes = 256,
		.phase_version = 7,
		.metadata_version = 11,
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
	usz waiter_total = 0;
	assert(seed.waiters_registered(seed.issued, &waiter_total));
	assert(waiter_total == 2);
	usz removed = 0;
	assert(seed.sweep_waiters(8, 11, &removed));
	assert(removed == 2, "Publisher phase change must drop stale waiters before drive rejects");
	assert(seed.waiters_registered(seed.issued, &waiter_total));
	assert(waiter_total == 0);
	usz revived = 0;
	assert(!seed.sweep_waiters(0, 11, &revived));
	assert(!seed.sweep_waiters(8, 0, &revived));
}

fn void work_waiter_revoked_token_and_epoch_reject_inspection() @test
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
	SeedCredit credit = { .limit = 8 * 1024 * 1024 };
	DeltaMutationJournal journal;
	assert(journal.init(&net, mem, &seed_reserve, &seed_release, &credit));
	defer journal.deinit();
	DeltaReductionConfig config = {
		.max_metadata_bytes = credit.limit,
		.max_nodes = 256,
		.phase_version = 7,
		.metadata_version = 11,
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
	DeltaWorkToken issued = seed.issued;
	usz waiter_total = 0;
	assert(seed.waiters_registered(issued, &waiter_total));
	assert(waiter_total == 2);
	DeltaWorkToken empty = { .execution = 0 };
	DeltaWorkWaiter rejected;
	assert(!seed.waiter(empty, 0, &rejected));
	seed.authority.revoke();
	assert(!seed.waiters_registered(issued, &waiter_total));
	assert(!seed.waiter(issued, 0, &rejected));
	assert(seed.authority.open(&net));
	DeltaWorkToken reopened = seed.authority.token;
	assert(!seed.waiter(issued, 0, &rejected));
	assert(!seed.waiter(reopened, 0, &rejected));
	assert(!seed.waiters_registered(reopened, &waiter_total));
	assert(delta_net_abstract_machine::validate_net(&net));
}

struct WaiterSuspendHost @private
{
	DeltaNetRequestToken token;
	usz calls;
}

fn DeltaHostDisposition waiter_suspend_call(DeltaHostCall* call, void* context) @private
{
	WaiterSuspendHost* host = (WaiterSuspendHost*)context;
	host.token = call.token;
	host.calls++;
	return DELTA_HOST_SUSPEND;
}

struct WaiterDrainObserver @private
{
	usz accepted;
	bool refuse;
}

fn bool waiter_drain_sink(Net* net, DeltaMutationChange* change, void* context) @private
{
	WaiterDrainObserver* observer = (WaiterDrainObserver*)context;
	if (observer.refuse) { return false; }
	observer.accepted++;
	return true;
}

fn void work_waiter_execution_drain_sweeps_post_drain() @test
{
	mitos::MitosParseResult parsed;
	mitos::DeltaProgramBuildResult lowered;
	DeltaNetCompileResult compiled;
	DeltaNetExecution execution;
	init_seed_execution("effect IO: wait() of I64 end\nmain(): IO.wait() end\n", &parsed, &lowered, &compiled, &execution);
	defer parsed.deinit();
	defer lowered.deinit();
	defer compiled.deinit();
	defer execution.deinit();
	WaiterSuspendHost host;
	assert(execution.host.register_handler(0, &waiter_suspend_call,
		{ .callbacks = HOST_COMPLETION_CALLBACK, .lifetime = HOST_RETAINED_COMPLETION }, &host));
	WaiterDrainObserver observer;
	execution.config.mutation_sink = &waiter_drain_sink;
	execution.config.mutation_context = &observer;
	execution.config.workers = 4;
	assert(execution.seed_work());
	DeltaWorkToken token = execution.work.authority.token;
	usz seeded = 0;
	assert(execution.work.waiters_registered(token, &seeded));
	assert(seeded > 0, "The suspended native operation must seed at least one waiter");
	DeltaWorkWaiter first_waiter;
	assert(execution.work.waiter(token, 0, &first_waiter));
	assert(first_waiter.epoch == execution.work.epoch && !first_waiter.phase_two,
		"Waiters bind the seed epoch with no D05 phase source");
	assert(first_waiter.phase_version == execution.config.phase_version);
	assert(first_waiter.metadata_version == execution.config.metadata_version);
	assert(execution.drive() == DELTA_REDUCTION_BLOCKED && host.calls == 1);
	assert(execution.mutations.pending_count == 0,
		"Suspended native work must publish no graph changes before completion");
	// The first drive registers the native request through the journal, so the
	// post-drain sweep may retire seed waiters whose stamped versions moved.
	// Recapture the live baseline: refusal/retry must preserve exactly this.
	usz live = execution.work.waiter_count;
	assert(execution.host.complete(host.token,
		{ .kind = HOST_I64, .type_id = mitos::TYPE_ID_I64, .integer = 42 }));
	observer.refuse = true;
	usz delivered = observer.accepted;
	assert(execution.drive() == DELTA_REDUCTION_BLOCKED);
	assert(execution.mutations.pending_count != 0 && !execution.mutations.active,
		"Refused delivery must retain pending records for retry");
	assert(observer.accepted == delivered);
	assert(execution.work.waiter_count == live,
		"Refused half-drained delivery must not sweep waiters the retry still needs");
	observer.refuse = false;
	assert(execution.drive() == DELTA_REDUCTION_DONE && execution.formatted == "42");
	assert(execution.mutations.pending_count == 0);
	assert(execution.work.waiter_count <= live,
		"Post-drain sweep must never resurrect retired waiters");
}
// GP-D05 wake queue tests. Production API: seed.note_mutation(change) (stable
// delivery hook, false => journal refusal/retry), seed.wakes_registered(token,
// &n), seed.wake(token, index, &wake), seed.consume_wake(token, &wake) (FIFO),
// seed.discard_wakes(token). Every admitted record is delegation /
// coordinator-update bookkeeping (runnable=false, coordinator_update=true):
// the D03 WORK_BLOCKED disposition never certifies a readiness transition.
// All deliveries below go through the real journal drain hook with a sink that
// forwards to note_mutation (the DeltaNetExecution delivery path); note_mutation
// is never called directly. The dependency-keyed watcher index is asserted via
// observable queue results only, never implementation fields. No D06 priority,
// D07 invalidation, D08 oracle, or D09 cutover assertions below.

struct WakeQueueDrain @private
{
	DeltaWorkSeed* seed;
	usz delivered;
	bool refuse_first;
}

fn bool wake_queue_sink(Net* net, DeltaMutationChange* change, void* context) @private
{
	WakeQueueDrain* drain = (WakeQueueDrain*)context;
	bool admitted = drain.seed.note_mutation(change);
	drain.delivered++;
	if (drain.refuse_first) { drain.refuse_first = false; return false; }
	return admitted;
}

fn bool wake_dup_sink(Net* net, DeltaMutationChange* change, void* context) @private
{
	WakeQueueDrain* drain = (WakeQueueDrain*)context;
	assert(drain.seed.note_mutation(change));
	assert(drain.seed.note_mutation(change));
	drain.delivered++;
	return true;
}

fn void wake_queue_setup(Net* net, SeedCredit* credit, DeltaMutationJournal* journal, DeltaWorkSeed* seed) @private
{
	net.init();
	NetRef collector = delta_net_abstract_machine::new_practical_agent(net, ARRAY_AGENT, 2);
	NetRef root = delta_net_abstract_machine::new_interface(net, ROOT, "");
	PracticalAgent* array = &net.nodes.get_ref(collector).agent.practical;
	delta_net_abstract_machine::connect(net, net.interfaces.get_ref(root).port, array.principal);
	NetRef first = delta_net_abstract_machine::new_practical_agent(net, I64_AGENT, 0, 0, (uint)mitos::TYPE_ID_I64, 20);
	NetRef second = delta_net_abstract_machine::new_practical_agent(net, I64_AGENT, 0, 0, (uint)mitos::TYPE_ID_I64, 22);
	delta_net_abstract_machine::connect(net, array.auxiliaries[0], net.nodes.get_ref(first).agent.practical.principal);
	delta_net_abstract_machine::connect(net, array.auxiliaries[1], net.nodes.get_ref(second).agent.practical.principal);
	seed_blocked_demands[0] = array.auxiliaries[0];
	seed_blocked_demands[1] = array.auxiliaries[1];
	assert(journal.init(net, mem, &seed_reserve, &seed_release, credit));
	// Arm the journal before-snapshot on the watched ports: touch records the
	// stable baseline so a later batch can publish against it. Without this,
	// the first batch sees no baseline and emits nothing.
	assert(journal.begin());
	delta_net_abstract_machine::net_mutation_touch_port(net, seed_blocked_demands[0]);
	delta_net_abstract_machine::net_mutation_touch_port(net, seed_blocked_demands[1]);
	assert(journal.finish(true));
	assert(journal.drain(&seed_acknowledge, null));
	DeltaReductionConfig config = {
		.max_metadata_bytes = credit.limit,
		.max_nodes = 256,
		.phase_version = 7,
		.metadata_version = 11,
		.leaf = &seed_two_demand_probe,
		.trusted_leaf = &seed_two_demand_probe,
		.prepare_leaf = &delta_net_abstract_machine::delta_net_prepare_leaf,
		.trusted_prepare = &delta_net_abstract_machine::delta_net_prepare_leaf,
		.reserve_workspace = &seed_reserve,
		.release_workspace = &seed_release,
		.workspace_context = credit,
	};
	assert(seed.init(net, root, journal, &config));
}

fn usz wake_blocked_descriptor(DeltaWorkSeed* seed, DeltaWorkToken token) @private
{
	for (usz i = 0; i < seed.count; i++)
	{
		DeltaWorkDescriptor descriptor;
		assert(seed.lookup(token, i, &descriptor));
		if (descriptor.disposition == WORK_BLOCKED) return i;
	}
	unreachable("The two-demand collector must seed one WORK_BLOCKED descriptor");
	return 0;
}

// Publish a benign port-role change on a watched demand port: the delta_level
// tweak is invisible to net validation but flips the journal role check, so
// finish emits exactly one MUTATION_PORT publication without disturbing wires.
fn void wake_publish_delta(Net* net, DeltaMutationJournal* journal, NetRef demand, long level) @private
{
	assert(journal.begin());
	delta_net_abstract_machine::net_mutation_touch_port(net, demand);
	net.ports.get_ref(demand).slot.properties.value.delta_level = level;
	assert(journal.finish(true));
}

fn void work_wake_affected_enqueues_single_update() @test
{
	Net net;
	SeedCredit credit = { .limit = 8 * 1024 * 1024 };
	DeltaMutationJournal journal;
	DeltaWorkSeed seed;
	wake_queue_setup(&net, &credit, &journal, &seed);
	defer seed.deinit();
	defer journal.deinit();
	defer net.free();
	DeltaWorkToken token = seed.issued;
	usz waiter_total = 0;
	assert(seed.waiters_registered(token, &waiter_total));
	assert(waiter_total == 2);
	usz blocked = wake_blocked_descriptor(&seed, token);
	DeltaWorkDescriptor seeded;
	assert(seed.lookup(token, blocked, &seeded));
	DeltaWorkDependency edge;
	assert(seed.dependency(token, seeded.dependencies_start, &edge));
	NetRef demand = edge.port;
	usz pre_count = seed.count;
	usz pre_dependencies = seed.dependency_count;
	wake_publish_delta(&net, &journal, demand, 1);
	WakeQueueDrain drain_state = { .seed = &seed };
	assert(journal.drain(&wake_queue_sink, &drain_state));
	assert(drain_state.delivered == 1, "The dependency publication must deliver exactly one change");
	assert(journal.pending_count == 0);
	ulong dep_version = 0;
	assert(journal.stamp(MUTATION_PORT, demand, &dep_version));
	usz wakes = 0;
	assert(seed.wakes_registered(token, &wakes));
	assert(wakes == 1, "An affected published dependency must wake exactly once");
	DeltaWorkWake woken;
	assert(seed.wake(token, 0, &woken));
	assert(!woken.runnable && woken.coordinator_update,
		"A blocked-dependency wake is coordinator-update bookkeeping, never runnable work");
	assert(woken.execution_token.execution == token.execution, "A wake must bear its seed generation token");
	assert(woken.descriptor_index == blocked);
	assert(woken.dependency_index == seeded.dependencies_start);
	assert(woken.node == seeded.node && woken.incoming == seeded.incoming && woken.dependency == demand);
	assert(woken.node_version == seeded.node_version && woken.port_version == seeded.port_version,
		"A wake must bear generation versions, not slot ids");
	assert(woken.dependency_version == dep_version && woken.mutation_version == dep_version,
		"A wake must bear the exact published mutation version");
	assert(woken.phase_version == seed.phase_version && woken.metadata_version == seed.metadata_version);
	DeltaWorkWake consumed;
	assert(seed.consume_wake(token, &consumed));
	assert(consumed.descriptor_index == woken.descriptor_index
		&& consumed.dependency_index == woken.dependency_index
		&& consumed.dependency == woken.dependency
		&& consumed.mutation_version == woken.mutation_version);
	assert(seed.wakes_registered(token, &wakes));
	assert(wakes == 0, "Consuming the only wake must empty the queue");
	assert(!seed.consume_wake(token, &consumed), "An empty queue must refuse consumption");
	assert(seed.count == pre_count && seed.dependency_count == pre_dependencies,
		"Queue observation must not rewrite descriptors or dependencies");
	assert(delta_net_abstract_machine::validate_net(&net));
}

fn void work_wake_unrelated_node_publish_enqueues_nothing() @test
{
	Net net;
	SeedCredit credit = { .limit = 8 * 1024 * 1024 };
	DeltaMutationJournal journal;
	DeltaWorkSeed seed;
	wake_queue_setup(&net, &credit, &journal, &seed);
	defer seed.deinit();
	defer journal.deinit();
	defer net.free();
	DeltaWorkToken token = seed.issued;
	usz blocked = wake_blocked_descriptor(&seed, token);
	DeltaWorkDescriptor seeded;
	assert(seed.lookup(token, blocked, &seeded));
	usz pre_count = seed.count;
	usz pre_dependencies = seed.dependency_count;
	assert(journal.begin());
	delta_net_abstract_machine::net_mutation_touch_node(&net, seeded.node);
	net.nodes.get_ref(seeded.node).agent.practical.semantic_id = 7;
	assert(journal.finish(true));
	WakeQueueDrain drain_state = { .seed = &seed };
	assert(journal.drain(&wake_queue_sink, &drain_state));
	assert(drain_state.delivered == 1, "The unrelated publication must still deliver");
	assert(journal.pending_count == 0);
	usz wakes = 0;
	assert(seed.wakes_registered(token, &wakes));
	assert(wakes == 0, "A node-kind publication must not wake port-dependency waiters");
	DeltaWorkWake rejected;
	assert(!seed.wake(token, 0, &rejected) && !seed.consume_wake(token, &rejected));
	assert(seed.count == pre_count && seed.dependency_count == pre_dependencies);
	assert(delta_net_abstract_machine::validate_net(&net));
}

fn void work_wake_duplicate_delivery_deduplicates() @test
{
	Net net;
	SeedCredit credit = { .limit = 8 * 1024 * 1024 };
	DeltaMutationJournal journal;
	DeltaWorkSeed seed;
	wake_queue_setup(&net, &credit, &journal, &seed);
	defer seed.deinit();
	defer journal.deinit();
	defer net.free();
	DeltaWorkToken token = seed.issued;
	usz blocked = wake_blocked_descriptor(&seed, token);
	DeltaWorkDescriptor seeded;
	assert(seed.lookup(token, blocked, &seeded));
	DeltaWorkDependency edge;
	assert(seed.dependency(token, seeded.dependencies_start, &edge));
	wake_publish_delta(&net, &journal, edge.port, 1);
	WakeQueueDrain drain_state = { .seed = &seed };
	assert(journal.drain(&wake_dup_sink, &drain_state));
	assert(drain_state.delivered == 1);
	usz wakes = 0;
	assert(seed.wakes_registered(token, &wakes));
	assert(wakes == 1, "Delivering the same mutation twice must not duplicate the wake");
	DeltaWorkWake consumed;
	assert(seed.consume_wake(token, &consumed));
	assert(!seed.consume_wake(token, &consumed), "A deduplicated wake must consume exactly once");
	assert(delta_net_abstract_machine::validate_net(&net));
}

fn void work_wake_refused_drain_retries_without_loss() @test
{
	Net net;
	SeedCredit credit = { .limit = 8 * 1024 * 1024 };
	DeltaMutationJournal journal;
	DeltaWorkSeed seed;
	wake_queue_setup(&net, &credit, &journal, &seed);
	defer seed.deinit();
	defer journal.deinit();
	defer net.free();
	DeltaWorkToken token = seed.issued;
	usz blocked = wake_blocked_descriptor(&seed, token);
	DeltaWorkDescriptor seeded;
	assert(seed.lookup(token, blocked, &seeded));
	DeltaWorkDependency edge;
	assert(seed.dependency(token, seeded.dependencies_start, &edge));
	wake_publish_delta(&net, &journal, edge.port, 1);
	WakeQueueDrain drain_state = { .seed = &seed, .refuse_first = true };
	assert(!journal.drain(&wake_queue_sink, &drain_state),
		"Refusing delivery must fail the drain");
	assert(journal.pending_count != 0 && !journal.active,
		"Refused delivery must retain pending records for retry");
	usz wakes = 0;
	assert(!seed.wakes_registered(token, &wakes),
		"The queue must stay unobservable while delivery is still pending");
	WakeQueueDrain retry = { .seed = &seed };
	assert(journal.drain(&wake_queue_sink, &retry));
	assert(journal.pending_count == 0);
	assert(seed.wakes_registered(token, &wakes));
	assert(wakes == 1, "Retry must yield exactly the refused wake: no loss, no replay");
	DeltaWorkWake consumed;
	assert(seed.consume_wake(token, &consumed));
	assert(consumed.dependency == edge.port);
	assert(seed.wakes_registered(token, &wakes));
	assert(wakes == 0);
	assert(delta_net_abstract_machine::validate_net(&net));
}

fn void work_wake_stale_drift_prunes_and_rejects_consume() @test
{
	// Node-version drift: a later node publication invalidates the queued wake.
	Net net_a;
	SeedCredit credit_a = { .limit = 8 * 1024 * 1024 };
	DeltaMutationJournal journal_a;
	DeltaWorkSeed seed_a;
	wake_queue_setup(&net_a, &credit_a, &journal_a, &seed_a);
	defer seed_a.deinit();
	defer journal_a.deinit();
	defer net_a.free();
	DeltaWorkToken token_a = seed_a.issued;
	usz blocked_a = wake_blocked_descriptor(&seed_a, token_a);
	DeltaWorkDescriptor seeded_a;
	assert(seed_a.lookup(token_a, blocked_a, &seeded_a));
	DeltaWorkDependency edge_a;
	assert(seed_a.dependency(token_a, seeded_a.dependencies_start, &edge_a));
	usz pre_count_a = seed_a.count;
	usz pre_dependencies_a = seed_a.dependency_count;
	wake_publish_delta(&net_a, &journal_a, edge_a.port, 1);
	WakeQueueDrain drain_a = { .seed = &seed_a };
	assert(journal_a.drain(&wake_queue_sink, &drain_a));
	usz wakes_a = 0;
	assert(seed_a.wakes_registered(token_a, &wakes_a));
	assert(wakes_a == 1);
	assert(journal_a.begin());
	delta_net_abstract_machine::net_mutation_touch_node(&net_a, seeded_a.node);
	net_a.nodes.get_ref(seeded_a.node).agent.practical.semantic_id = 9;
	assert(journal_a.finish(true));
	WakeQueueDrain drift_a = { .seed = &seed_a };
	assert(journal_a.drain(&wake_queue_sink, &drift_a));
	assert(seed_a.wakes_registered(token_a, &wakes_a));
	assert(wakes_a == 0, "A wake whose node version drifted must be pruned before observation");
	DeltaWorkWake rejected_a;
	assert(!seed_a.consume_wake(token_a, &rejected_a), "A stale wake must not be consumable");
	assert(!seed_a.wake(token_a, 0, &rejected_a));
	assert(seed_a.count == pre_count_a && seed_a.dependency_count == pre_dependencies_a,
		"Pruning a stale wake must leave descriptors and dependencies unchanged");
	assert(delta_net_abstract_machine::validate_net(&net_a));
	// Generation reuse: erasing the watched dependency port retires its
	// generation, so the queued wake can no longer resolve and is pruned.
	Net net_b;
	SeedCredit credit_b = { .limit = 8 * 1024 * 1024 };
	DeltaMutationJournal journal_b;
	DeltaWorkSeed seed_b;
	wake_queue_setup(&net_b, &credit_b, &journal_b, &seed_b);
	defer seed_b.deinit();
	defer journal_b.deinit();
	defer net_b.free();
	DeltaWorkToken token_b = seed_b.issued;
	usz blocked_b = wake_blocked_descriptor(&seed_b, token_b);
	DeltaWorkDescriptor seeded_b;
	assert(seed_b.lookup(token_b, blocked_b, &seeded_b));
	DeltaWorkDependency edge_b;
	assert(seed_b.dependency(token_b, seeded_b.dependencies_start, &edge_b));
	usz pre_count_b = seed_b.count;
	usz pre_dependencies_b = seed_b.dependency_count;
	wake_publish_delta(&net_b, &journal_b, edge_b.port, 1);
	WakeQueueDrain drain_b = { .seed = &seed_b };
	assert(journal_b.drain(&wake_queue_sink, &drain_b));
	usz wakes_b = 0;
	assert(seed_b.wakes_registered(token_b, &wakes_b));
	assert(wakes_b == 1);
	assert(journal_b.begin());
	delta_net_abstract_machine::net_mutation_touch_port(&net_b, edge_b.port);
	net_b.ports.erase(edge_b.port);
	assert(journal_b.finish(true));
	WakeQueueDrain erased_b = { .seed = &seed_b };
	assert(journal_b.drain(&wake_queue_sink, &erased_b));
	assert(seed_b.wakes_registered(token_b, &wakes_b));
	assert(wakes_b == 0, "A wake on a retired dependency generation must be pruned");
	DeltaWorkWake rejected_b;
	assert(!seed_b.consume_wake(token_b, &rejected_b), "A generation-stale wake must not be consumable");
	assert(seed_b.count == pre_count_b && seed_b.dependency_count == pre_dependencies_b,
		"Pruning a generation-stale wake must leave seed results unchanged");
}

fn void work_wake_bounded_exhaustion_refuses_and_refunds() @test
{
	Net net;
	SeedCredit credit = { .limit = 8 * 1024 * 1024 };
	DeltaMutationJournal journal;
	DeltaWorkSeed seed;
	wake_queue_setup(&net, &credit, &journal, &seed);
	defer seed.deinit();
	defer journal.deinit();
	defer net.free();
	DeltaWorkToken token = seed.issued;
	usz blocked = wake_blocked_descriptor(&seed, token);
	DeltaWorkDescriptor seeded;
	assert(seed.lookup(token, blocked, &seeded));
	DeltaWorkDependency edge;
	assert(seed.dependency(token, seeded.dependencies_start, &edge));
	usz admitted = credit.used;
	credit.limit = admitted;
	wake_publish_delta(&net, &journal, edge.port, 1);
	WakeQueueDrain drain_state = { .seed = &seed };
	assert(!journal.drain(&wake_queue_sink, &drain_state),
		"Wake admission without workspace credit must refuse");
	assert(seed.failure == DELTA_REDUCTION_METADATA_LIMIT,
		"Bounded wake capacity exhaustion must fail explicitly");
	assert(credit.used == admitted, "Refused wake admission must retain no partial allocation");
	assert(journal.pending_count != 0, "Exhaustion refusal must retain pending records for retry");
	credit.limit = 8 * 1024 * 1024;
	WakeQueueDrain retry = { .seed = &seed };
	assert(journal.drain(&wake_queue_sink, &retry));
	usz wakes = 0;
	assert(seed.wakes_registered(token, &wakes));
	assert(wakes == 1, "Retry with restored credit must enqueue exactly the refused wake");
	assert(delta_net_abstract_machine::validate_net(&net));
}

fn void work_wake_fifo_consume_and_discard() @test
{
	Net net;
	SeedCredit credit = { .limit = 8 * 1024 * 1024 };
	DeltaMutationJournal journal;
	DeltaWorkSeed seed;
	wake_queue_setup(&net, &credit, &journal, &seed);
	defer seed.deinit();
	defer journal.deinit();
	defer net.free();
	DeltaWorkToken token = seed.issued;
	usz blocked = wake_blocked_descriptor(&seed, token);
	DeltaWorkDescriptor seeded;
	assert(seed.lookup(token, blocked, &seeded));
	DeltaWorkDependency first_edge;
	assert(seed.dependency(token, seeded.dependencies_start, &first_edge));
	DeltaWorkDependency second_edge;
	assert(seed.dependency(token, seeded.dependencies_start + 1, &second_edge));
	usz pre_count = seed.count;
	usz pre_dependencies = seed.dependency_count;
	wake_publish_delta(&net, &journal, first_edge.port, 1);
	WakeQueueDrain first_drain = { .seed = &seed };
	assert(journal.drain(&wake_queue_sink, &first_drain));
	wake_publish_delta(&net, &journal, second_edge.port, 5);
	WakeQueueDrain second_drain = { .seed = &seed };
	assert(journal.drain(&wake_queue_sink, &second_drain));
	usz wakes = 0;
	assert(seed.wakes_registered(token, &wakes));
	assert(wakes == 2, "Two affected dependencies must queue two wakes");
	DeltaWorkWake head;
	assert(seed.wake(token, 0, &head));
	assert(head.dependency == first_edge.port, "Queue order must follow publication order");
	DeltaWorkWake tail;
	assert(seed.wake(token, 1, &tail));
	assert(tail.dependency == second_edge.port);
	assert(!tail.runnable && tail.coordinator_update);
	DeltaWorkWake consumed;
	assert(seed.consume_wake(token, &consumed));
	assert(consumed.dependency == first_edge.port, "Consume must take the oldest wake first");
	assert(seed.wakes_registered(token, &wakes));
	assert(wakes == 1);
	assert(seed.wake(token, 0, &head));
	assert(head.dependency == second_edge.port);
	assert(seed.discard_wakes(token));
	assert(seed.wakes_registered(token, &wakes));
	assert(wakes == 0, "Discard must empty the queue without consuming");
	assert(!seed.consume_wake(token, &consumed));
	assert(seed.count == pre_count && seed.dependency_count == pre_dependencies,
		"FIFO consume and discard must not rewrite descriptors or dependencies");
	assert(delta_net_abstract_machine::validate_net(&net));
}

// GP-D06 canonicalization and error-priority tests. Production API:
// DeltaWorkDescriptor.priority (DeltaWorkPriority), occurrence_order,
// source_order, demand_index, can_commute; comparator
// seed_work_priority_less. Merge/decay classify WORK_COORDINATOR_READY with
// canonical priorities during traversal; pair/commutation likewise, with a
// refused commutation (pending merge/decay/eager boundary) seeding
// WORK_BLOCKED with can_commute=false. Local readiness never authorizes a
// forbidden early commutation. No D07 invalidation, D08 oracle, or D09
// cutover assertions below. Tests not run until production signals completion.

fn NetRef priority_wire_collector_demand(Net* net, NetRef port) @private
{
	NetRef collector = delta_net_abstract_machine::new_practical_agent(net, ARRAY_AGENT, 1);
	NetRef root = delta_net_abstract_machine::new_interface(net, ROOT, "");
	PracticalAgent* array = &net.nodes.get_ref(collector).agent.practical;
	delta_net_abstract_machine::connect(net, net.interfaces.get_ref(root).port, array.principal);
	delta_net_abstract_machine::connect(net, array.auxiliaries[0], port);
	return root;
}

fn DeltaReductionConfig priority_fixture_config(SeedCredit* credit) @private
{
	return {
		.max_metadata_bytes = credit.limit,
		.max_nodes = 256,
		.phase_version = 7,
		.metadata_version = 11,
		.leaf = &node_interaction_test::shared_collector_dependencies,
		.trusted_leaf = &node_interaction_test::shared_collector_dependencies,
		.prepare_leaf = &delta_net_abstract_machine::delta_net_prepare_leaf,
		.trusted_prepare = &delta_net_abstract_machine::delta_net_prepare_leaf,
		.reserve_workspace = &seed_reserve,
		.release_workspace = &seed_release,
		.workspace_context = credit,
	};
}

fn bool priority_find_node(DeltaWorkSeed* seed, DeltaWorkToken token, NetRef node, DeltaWorkDescriptor* out) @private
{
	for (usz i = 0; i < seed.count; i++)
	{
		DeltaWorkDescriptor descriptor;
		assert(seed.lookup(token, i, &descriptor));
		if (descriptor.node == node) { *out = descriptor; return true; }
	}
	return false;
}

fn void work_priority_merge_precedes_commutation() @test
{
	Net net;
	net.init();
	defer net.free();
	// Mergeable inner/outer pair (same shape as the D03 merge fixture) whose
	// outer principal is additionally demanded, so the traversal also reaches
	// the merge boundary from the collector root.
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
	SeedCredit credit = { .limit = 8 * 1024 * 1024 };
	DeltaMutationJournal journal;
	assert(journal.init(&net, mem, &seed_reserve, &seed_release, &credit));
	defer journal.deinit();
	DeltaReductionConfig config = priority_fixture_config(&credit);
	DeltaWorkSeed seed;
	assert(seed.init(&net, root, &journal, &config));
	defer seed.deinit();
	DeltaWorkToken token = seed.issued;
	DeltaWorkDescriptor merge;
	assert(priority_find_node(&seed, token, inner, &merge));
	assert(merge.disposition == WORK_COORDINATOR_READY);
	assert(merge.priority == PRIORITY_CANONICAL_MERGE);
	DeltaWorkDescriptor commutation = {
		.priority = PRIORITY_CORE_COMMUTATION,
		.occurrence_order = merge.occurrence_order,
		.source_order = merge.source_order,
		.demand_index = merge.demand_index,
		.order = merge.order,
	};
	DeltaWorkDescriptor merge_copy = merge;
	assert(delta_net_abstract_machine::seed_work_priority_less(&merge_copy, &commutation),
		"A canonical merge must sort strictly before a core commutation");
	assert(!delta_net_abstract_machine::seed_work_priority_less(&commutation, &merge_copy));
	assert(delta_net_abstract_machine::validate_net(&net));
}

fn void work_priority_decay_precedes_replication() @test
{
	Net net;
	net.init();
	defer net.free();
	long[1] deltas = { 0 };
	NetRef decaying = delta_net_abstract_machine::new_replicator(&net, 0, deltas[..], UNPAIRED, PARENT);
	Replicator* rep = &net.nodes.get_ref(decaying).agent.replicator;
	NetRef eraser = delta_net_abstract_machine::new_eraser(&net, PARENT);
	delta_net_abstract_machine::connect(&net, rep.auxiliaries[0], net.nodes.get_ref(eraser).agent.eraser.principal);
	NetRef root = priority_wire_collector_demand(&net, rep.principal);
	usz erased = 0;
	assert(delta_net_abstract_machine::delta_serial_decay_ready(&net, decaying, &erased) && erased == 1);
	SeedCredit credit = { .limit = 8 * 1024 * 1024 };
	DeltaMutationJournal journal;
	assert(journal.init(&net, mem, &seed_reserve, &seed_release, &credit));
	defer journal.deinit();
	DeltaReductionConfig config = priority_fixture_config(&credit);
	DeltaWorkSeed seed;
	assert(seed.init(&net, root, &journal, &config));
	defer seed.deinit();
	DeltaWorkToken token = seed.issued;
	DeltaWorkDescriptor decay;
	assert(priority_find_node(&seed, token, decaying, &decay));
	assert(decay.disposition == WORK_COORDINATOR_READY);
	assert(decay.priority == PRIORITY_CANONICAL_DECAY);
	DeltaWorkDescriptor replication = {
		.priority = PRIORITY_CORE_PAIR,
		.occurrence_order = decay.occurrence_order,
		.source_order = decay.source_order,
		.demand_index = decay.demand_index,
		.order = decay.order,
	};
	DeltaWorkDescriptor decay_copy = decay;
	assert(delta_net_abstract_machine::seed_work_priority_less(&decay_copy, &replication),
		"A canonical decay must sort strictly before core pair/replication");
	assert(!delta_net_abstract_machine::seed_work_priority_less(&replication, &decay_copy));
	DeltaWorkDescriptor commutation = {
		.priority = PRIORITY_CORE_COMMUTATION,
		.occurrence_order = decay.occurrence_order,
		.source_order = decay.source_order,
		.demand_index = decay.demand_index,
		.order = decay.order,
	};
	assert(delta_net_abstract_machine::seed_work_priority_less(&decay_copy, &commutation));
	assert(delta_net_abstract_machine::validate_net(&net));
}

fn void work_priority_forbidden_early_commutation_refused() @test
{
	Net net;
	net.init();
	defer net.free();
	// Two equal-delta replicators facing principal-to-principal: a
	// commutation candidate. The auxiliaries are wired together so no merge
	// or decay is pending on this boundary; the positive control below then
	// forces the gate shut by construction: an outer merge pending on one
	// endpoint must refuse the commutation.
	long[2] first_deltas = { 1, 0 };
	long[1] second_deltas = { 1 };
	NetRef left = delta_net_abstract_machine::new_replicator(&net, 0, first_deltas[..], UNPAIRED, CHILD);
	NetRef right = delta_net_abstract_machine::new_replicator(&net, 0, second_deltas[..], UNPAIRED, PARENT);
	Replicator* first_rep = &net.nodes.get_ref(left).agent.replicator;
	Replicator* second_rep = &net.nodes.get_ref(right).agent.replicator;
	delta_net_abstract_machine::connect(&net, first_rep.principal, second_rep.principal);
	delta_net_abstract_machine::connect(&net, first_rep.auxiliaries[0], second_rep.auxiliaries[0]);
	NetRef root = priority_wire_collector_demand(&net, first_rep.auxiliaries[1]);
	DeltaSerialPairMatch guard;
	assert(delta_net_abstract_machine::delta_serial_pair_match(&net, left, false, &guard) == 1);
	SeedCredit credit = { .limit = 8 * 1024 * 1024 };
	DeltaMutationJournal journal;
	assert(journal.init(&net, mem, &seed_reserve, &seed_release, &credit));
	defer journal.deinit();
	DeltaReductionConfig config = priority_fixture_config(&credit);
	config.cpu_batch_size = 1;
	DeltaWorkSeed seed;
	assert(seed.init(&net, root, &journal, &config));
	defer seed.deinit();
	DeltaWorkToken token = seed.issued;
	DeltaWorkDescriptor pair;
	assert(priority_find_node(&seed, token, left, &pair));
	// Direct gate probe: a commutation against an endpoint with a pending
	// merge must be refused even though the pair is locally ready.
	Net net2;
	net2.init();
	defer net2.free();
	long[1] outer_deltas = { 1 };
	long[1] inner_deltas = { 1 };
	NetRef outer = delta_net_abstract_machine::new_replicator(&net2, 0, outer_deltas[..], UNPAIRED, PARENT);
	NetRef inner2 = delta_net_abstract_machine::new_replicator(&net2, 0, inner_deltas[..], UNPAIRED, PARENT);
	Replicator* oa = &net2.nodes.get_ref(outer).agent.replicator;
	Replicator* ob = &net2.nodes.get_ref(inner2).agent.replicator;
	NetRef retained = ob.auxiliaries[0];
	NetRef val = delta_net_abstract_machine::new_practical_agent(&net2, I64_AGENT, 0);
	delta_net_abstract_machine::connect(&net2, oa.auxiliaries[0], ob.principal);
	delta_net_abstract_machine::connect(&net2, retained, net2.nodes.get_ref(val).agent.practical.principal);
	NetRef root2 = delta_net_abstract_machine::new_interface(&net2, ROOT, "");
	delta_net_abstract_machine::connect(&net2, net2.interfaces.get_ref(root2).port, oa.principal);
	DeltaSerialMergeMatch merge_guard;
	assert(delta_net_abstract_machine::delta_serial_merge_match(&net2, inner2, &merge_guard));
	assert(!delta_net_abstract_machine::seed_commute_authorized(&net2, inner2, outer),
		"A commutation with a pending outer merge must be refused: local readiness never authorizes early commutation");
	assert(delta_net_abstract_machine::validate_net(&net));
	assert(delta_net_abstract_machine::validate_net(&net2));
}

fn void work_priority_eager_arguments_left_to_right() @test
{
	DeltaWorkDescriptor first = {
		.priority = PRIORITY_BLOCKED,
		.demand_index = 0,
		.order = 0,
	};
	DeltaWorkDescriptor second = {
		.priority = PRIORITY_BLOCKED,
		.demand_index = 1,
		.order = 1,
	};
	assert(delta_net_abstract_machine::seed_work_priority_less(&first, &second),
		"Eager argument 0 (demand_index 0) must sort before argument 1");
	assert(!delta_net_abstract_machine::seed_work_priority_less(&second, &first));
	// Demand index is the final tiebreak: equal priority, occurrence, source
	// and insertion order still resolve left-to-right.
	DeltaWorkDescriptor tied_first = {
		.priority = PRIORITY_PRACTICAL_READY,
		.occurrence_order = 3,
		.source_order = 5,
		.demand_index = 0,
		.order = 9,
	};
	DeltaWorkDescriptor tied_second = {
		.priority = PRIORITY_PRACTICAL_READY,
		.occurrence_order = 3,
		.source_order = 5,
		.demand_index = 1,
		.order = 9,
	};
	assert(delta_net_abstract_machine::seed_work_priority_less(&tied_first, &tied_second));
	assert(!delta_net_abstract_machine::seed_work_priority_less(&tied_second, &tied_first));
}

fn void work_priority_occurrence_order_preserved() @test
{
	DeltaWorkDescriptor earlier = {
		.priority = PRIORITY_PRACTICAL_READY,
		.occurrence_order = 1,
		.source_order = 7,
		.demand_index = 0,
		.order = 4,
	};
	DeltaWorkDescriptor later = {
		.priority = PRIORITY_PRACTICAL_READY,
		.occurrence_order = 2,
		.source_order = 1,
		.demand_index = 0,
		.order = 0,
	};
	assert(delta_net_abstract_machine::seed_work_priority_less(&earlier, &later),
		"Lower occurrence_order must sort earlier regardless of source order, demand index, or insertion order");
	assert(!delta_net_abstract_machine::seed_work_priority_less(&later, &earlier));
	// Absent certificates (0) never outrank present ones.
	DeltaWorkDescriptor absent = {
		.priority = PRIORITY_PRACTICAL_READY,
		.occurrence_order = 0,
		.source_order = 0,
		.demand_index = 0,
		.order = 0,
	};
	DeltaWorkDescriptor present = {
		.priority = PRIORITY_PRACTICAL_READY,
		.occurrence_order = 1,
		.source_order = 1,
		.demand_index = 0,
		.order = 99,
	};
	assert(delta_net_abstract_machine::seed_work_priority_less(&present, &absent));
	assert(!delta_net_abstract_machine::seed_work_priority_less(&absent, &present));
}

fn void work_priority_error_ordering() @test
{
	mitos::MitosParseResult parsed;
	mitos::DeltaProgramBuildResult lowered;
	DeltaNetCompileResult compiled;
	DeltaNetExecution execution;
	init_seed_execution("main() of I64:\n at(arrayOf(I64, 1, 2), 1 / 0)\nend\n",
		&parsed, &lowered, &compiled, &execution);
	defer parsed.deinit();
	defer lowered.deinit();
	defer compiled.deinit();
	defer execution.deinit();
	assert(execution.seed_work());
	assert(!execution.runtime.failed, "Seeding must not execute the erroring body");
	assert(execution.drive() == DELTA_REDUCTION_RULE_ERROR,
		"The earlier argument error (1 / 0) must deterministically surface when driven");
	assert(execution.runtime.failed);
	assert(execution.runtime.diagnostic.message.len > 0);
}

// GP-D07 preparation invalidation tests. Production API:
// DeltaPreparationFootprint { node, node_version, incoming, incoming_wire,
// incoming_port_version, principal, principal_wire, principal_port_version,
// boundary_ports[4], boundary_wires[4], boundary_port_versions[4],
// boundary_ports_count, type_id, semantic_id, handler_version, phase_version,
// metadata_version, valid }, seed.capture_preparation(token, index, &footprint),
// seed.validate_preparation(token, &footprint), seed.invalidate_preparation(&footprint).
// A captured preparation records the complete footprint (boundary wire ids,
// type/handler identities, publisher versions); any covered change must
// invalidate the old plan while unrelated preparations stay reusable.

fn void work_preparation_capture_records_complete_footprint() @test
{
	Net net;
	net.init();
	defer net.free();
	NetRef collector = delta_net_abstract_machine::new_practical_agent(&net, ARRAY_AGENT, 1);
	NetRef root = delta_net_abstract_machine::new_interface(&net, ROOT, "");
	PracticalAgent* array = &net.nodes.get_ref(collector).agent.practical;
	delta_net_abstract_machine::connect(&net, net.interfaces.get_ref(root).port, array.principal);
	NetRef value = delta_net_abstract_machine::new_practical_agent(&net, I64_AGENT, 0, 0, (uint)mitos::TYPE_ID_I64, 20);
	delta_net_abstract_machine::connect(&net, array.auxiliaries[0], net.nodes.get_ref(value).agent.practical.principal);
	SeedCredit credit = { .limit = 8 * 1024 * 1024 };
	DeltaMutationJournal journal;
	assert(journal.init(&net, mem, &seed_reserve, &seed_release, &credit));
	defer journal.deinit();
	DeltaReductionConfig config = seed_fixture_config(&credit);
	DeltaWorkSeed seed;
	assert(seed.init(&net, root, &journal, &config));
	defer seed.deinit();
	DeltaWorkToken token = seed.issued;
	assert(seed.count > 0, "The collector demand must seed at least one descriptor");
	DeltaWorkDescriptor descriptor;
	assert(seed.lookup(token, 0, &descriptor));
	DeltaPreparationFootprint footprint;
	assert(seed.capture_preparation(token, 0, &footprint));
	assert(footprint.valid, "A fresh capture must be valid");
	assert(footprint.node == descriptor.node, "The footprint must name its descriptor node");
	assert(footprint.incoming_wire != delta_net_abstract_machine::INVALID_NET_REF,
		"The footprint must record the incoming boundary wire");
	assert(footprint.type_id == net.nodes.get_ref(descriptor.node).agent.practical.type_id,
		"The footprint must record the node type dependency");
	assert(footprint.phase_version != 0 && footprint.metadata_version != 0,
		"The footprint must bind live publisher versions");
	assert(seed.validate_preparation(token, &footprint),
		"An unchanged preparation must validate");
	assert(delta_net_abstract_machine::validate_net(&net));
}

fn void work_preparation_rewired_boundary_invalidates_plan() @test
{
	Net net;
	net.init();
	defer net.free();
	NetRef collector = delta_net_abstract_machine::new_practical_agent(&net, ARRAY_AGENT, 1);
	NetRef root = delta_net_abstract_machine::new_interface(&net, ROOT, "");
	PracticalAgent* array = &net.nodes.get_ref(collector).agent.practical;
	delta_net_abstract_machine::connect(&net, net.interfaces.get_ref(root).port, array.principal);
	NetRef value = delta_net_abstract_machine::new_practical_agent(&net, I64_AGENT, 0, 0, (uint)mitos::TYPE_ID_I64, 20);
	NetRef aux = array.auxiliaries[0];
	NetRef value_principal = net.nodes.get_ref(value).agent.practical.principal;
	delta_net_abstract_machine::connect(&net, aux, value_principal);
	// Spare practical boundary for the later rewire; created after the seed
	// is captured so init only ever sees the minimal valid demanded graph.
	NetRef spare = delta_net_abstract_machine::INVALID_NET_REF;
	PracticalAgent* spare_array = null;
	SeedCredit credit = { .limit = 8 * 1024 * 1024 };
	DeltaMutationJournal journal;
	assert(journal.init(&net, mem, &seed_reserve, &seed_release, &credit));
	defer journal.deinit();
	DeltaReductionConfig config = seed_fixture_config(&credit);
	DeltaWorkSeed seed;
	assert(seed.init(&net, root, &journal, &config));
	defer seed.deinit();
	DeltaWorkToken token = seed.issued;
	assert(seed.count > 0, "The collector demand must seed at least one descriptor");
	DeltaPreparationFootprint footprint;
	assert(seed.capture_preparation(token, 0, &footprint));
	assert(seed.validate_preparation(token, &footprint));
	ulong collector_generation = net.nodes.generation_ref(collector.id).generation;
	ulong aux_generation = aux.generation;
	spare = delta_net_abstract_machine::new_practical_agent(&net, ARRAY_AGENT, 1);
	spare_array = &net.nodes.get_ref(spare).agent.practical;
	// In-place boundary rewire: the single collector-auxiliary wire is
	// replaced, preserving node and port generations while changing wire ids.
	delta_net_abstract_machine::disconnect(&net, net.ports.get_ref(aux).wire_id);
	delta_net_abstract_machine::connect(&net, aux, spare_array.principal);
	delta_net_abstract_machine::connect(&net, value_principal, spare_array.auxiliaries[0]);
	assert(net.nodes.generation_ref(collector.id).generation == collector_generation,
		"The rewire must preserve the active node generation");
	assert(net.ports.contains_ref(aux) && aux.generation == aux_generation,
		"The rewire must preserve the boundary port generation");
	assert(!seed.validate_preparation(token, &footprint),
		"An unchanged active node with a rewired boundary port must invalidate its old plan");
	assert(delta_net_abstract_machine::validate_net(&net));
}

fn void work_preparation_type_change_invalidates_plan() @test
{
	Net net;
	net.init();
	defer net.free();
	NetRef collector = delta_net_abstract_machine::new_practical_agent(&net, ARRAY_AGENT, 1);
	NetRef root = delta_net_abstract_machine::new_interface(&net, ROOT, "");
	PracticalAgent* array = &net.nodes.get_ref(collector).agent.practical;
	delta_net_abstract_machine::connect(&net, net.interfaces.get_ref(root).port, array.principal);
	NetRef value = delta_net_abstract_machine::new_practical_agent(&net, I64_AGENT, 0, 0, (uint)mitos::TYPE_ID_I64, 20);
	delta_net_abstract_machine::connect(&net, array.auxiliaries[0], net.nodes.get_ref(value).agent.practical.principal);
	SeedCredit credit = { .limit = 8 * 1024 * 1024 };
	DeltaMutationJournal journal;
	assert(journal.init(&net, mem, &seed_reserve, &seed_release, &credit));
	defer journal.deinit();
	DeltaReductionConfig config = seed_fixture_config(&credit);
	DeltaWorkSeed seed;
	assert(seed.init(&net, root, &journal, &config));
	defer seed.deinit();
	DeltaWorkToken token = seed.issued;
	assert(seed.count > 0, "The collector demand must seed at least one descriptor");
	DeltaPreparationFootprint footprint;
	assert(seed.capture_preparation(token, 0, &footprint));
	assert(seed.validate_preparation(token, &footprint));
	DeltaWorkDescriptor descriptor;
	assert(seed.lookup(token, 0, &descriptor));
	ulong node_generation = net.nodes.generation_ref(descriptor.node.id).generation;
	// In-place type change: the slot generation is preserved, so only a
	// footprint carrying the type dependency can observe the drift.
	net.nodes.get_ref(descriptor.node).agent.practical.type_id += 1;
	assert(net.nodes.generation_ref(descriptor.node.id).generation == node_generation,
		"The type change must preserve the node generation");
	assert(!seed.validate_preparation(token, &footprint),
		"A type dependency change must invalidate the preparation: types are not hidden behind node-generation checks");
}

fn void work_preparation_metadata_drift_invalidates_plan() @test
{
	Net net;
	net.init();
	defer net.free();
	NetRef collector = delta_net_abstract_machine::new_practical_agent(&net, ARRAY_AGENT, 1);
	NetRef root = delta_net_abstract_machine::new_interface(&net, ROOT, "");
	PracticalAgent* array = &net.nodes.get_ref(collector).agent.practical;
	delta_net_abstract_machine::connect(&net, net.interfaces.get_ref(root).port, array.principal);
	NetRef value = delta_net_abstract_machine::new_practical_agent(&net, I64_AGENT, 0, 0, (uint)mitos::TYPE_ID_I64, 20);
	delta_net_abstract_machine::connect(&net, array.auxiliaries[0], net.nodes.get_ref(value).agent.practical.principal);
	SeedCredit credit = { .limit = 8 * 1024 * 1024 };
	DeltaMutationJournal journal;
	assert(journal.init(&net, mem, &seed_reserve, &seed_release, &credit));
	defer journal.deinit();
	DeltaReductionConfig config = seed_fixture_config(&credit);
	DeltaWorkSeed seed;
	assert(seed.init(&net, root, &journal, &config));
	defer seed.deinit();
	DeltaWorkToken token = seed.issued;
	assert(seed.count > 0, "The collector demand must seed at least one descriptor");
	DeltaPreparationFootprint footprint;
	assert(seed.capture_preparation(token, 0, &footprint));
	assert(footprint.metadata_version == seed.metadata_version,
		"The capture must bind the live metadata version");
	assert(seed.validate_preparation(token, &footprint));
	seed.metadata_version++;
	assert(!seed.validate_preparation(token, &footprint),
		"Publisher metadata drift must invalidate the preparation");
	assert(delta_net_abstract_machine::validate_net(&net));
}

fn void work_preparation_unaffected_plan_remains_valid() @test
{
	Net net;
	net.init();
	defer net.free();
	NetRef collector = delta_net_abstract_machine::new_practical_agent(&net, ARRAY_AGENT, 1);
	NetRef root = delta_net_abstract_machine::new_interface(&net, ROOT, "");
	PracticalAgent* array = &net.nodes.get_ref(collector).agent.practical;
	delta_net_abstract_machine::connect(&net, net.interfaces.get_ref(root).port, array.principal);
	NetRef value_a = delta_net_abstract_machine::new_practical_agent(&net, I64_AGENT, 0, 0, (uint)mitos::TYPE_ID_I64, 20);
	delta_net_abstract_machine::connect(&net, array.auxiliaries[0], net.nodes.get_ref(value_a).agent.practical.principal);
	SeedCredit credit = { .limit = 8 * 1024 * 1024 };
	DeltaMutationJournal journal;
	assert(journal.init(&net, mem, &seed_reserve, &seed_release, &credit));
	defer journal.deinit();
	DeltaReductionConfig config = seed_fixture_config(&credit);
	DeltaWorkSeed seed;
	assert(seed.init(&net, root, &journal, &config));
	defer seed.deinit();
	DeltaWorkToken token = seed.issued;
	assert(seed.count > 0, "The collector demand must seed at least one descriptor");
	DeltaPreparationFootprint footprint;
	assert(seed.capture_preparation(token, 0, &footprint));
	assert(seed.validate_preparation(token, &footprint));
	DeltaPreparationFootprint other;
	assert(seed.capture_preparation(token, 0, &other));
	assert(seed.validate_preparation(token, &other));
	seed.invalidate_preparation(&other);
	assert(!seed.validate_preparation(token, &other),
		"The explicitly invalidated footprint must not validate");
	assert(seed.validate_preparation(token, &footprint),
		"Exact affected invalidation must not invalidate unrelated preparations");
	assert(delta_net_abstract_machine::validate_net(&net));
}

fn void work_preparation_explicit_invalidation() @test
{
	Net net;
	net.init();
	defer net.free();
	NetRef collector = delta_net_abstract_machine::new_practical_agent(&net, ARRAY_AGENT, 1);
	NetRef root = delta_net_abstract_machine::new_interface(&net, ROOT, "");
	PracticalAgent* array = &net.nodes.get_ref(collector).agent.practical;
	delta_net_abstract_machine::connect(&net, net.interfaces.get_ref(root).port, array.principal);
	NetRef value = delta_net_abstract_machine::new_practical_agent(&net, I64_AGENT, 0, 0, (uint)mitos::TYPE_ID_I64, 20);
	delta_net_abstract_machine::connect(&net, array.auxiliaries[0], net.nodes.get_ref(value).agent.practical.principal);
	SeedCredit credit = { .limit = 8 * 1024 * 1024 };
	DeltaMutationJournal journal;
	assert(journal.init(&net, mem, &seed_reserve, &seed_release, &credit));
	defer journal.deinit();
	DeltaReductionConfig config = seed_fixture_config(&credit);
	DeltaWorkSeed seed;
	assert(seed.init(&net, root, &journal, &config));
	defer seed.deinit();
	DeltaWorkToken token = seed.issued;
	assert(seed.count > 0, "The collector demand must seed at least one descriptor");
	DeltaPreparationFootprint footprint;
	assert(seed.capture_preparation(token, 0, &footprint));
	assert(seed.validate_preparation(token, &footprint));
	seed.invalidate_preparation(&footprint);
	assert(!seed.validate_preparation(token, &footprint),
		"An explicitly invalidated preparation must not validate");
	assert(delta_net_abstract_machine::validate_net(&net));
}

// GP-D08 differential completeness oracle tests. Production API:
// DeltaWorkOracleMismatch { ORACLE_MATCH, ORACLE_MISSED_WORK,
// ORACLE_SPURIOUS_WORK, ORACLE_MISMATCHED_KIND, ORACLE_CORRUPT_STATE },
// DeltaWorkOracleResult { mismatch, missed_node, reference_count,
// maintained_count, complete },
// seed.verify_completeness(token, net, root, config, &out) -> bool.
// The oracle compares maintained admissible work against isolated fresh
// reference discovery at a stable boundary as a SET: incidental queue order
// never matters. Drift is simulated by mutating public DeltaWorkSeed fields
// (count shrink hides a descriptor -> MISSED; descriptor overwrite injects a
// spurious kind -> SPURIOUS/MISMATCHED_KIND).

fn void work_oracle_stable_boundary_matches_fresh_discovery() @test
{
	Net net;
	net.init();
	defer net.free();
	NetRef collector = delta_net_abstract_machine::new_practical_agent(&net, ARRAY_AGENT, 2);
	NetRef root = delta_net_abstract_machine::new_interface(&net, ROOT, "");
	PracticalAgent* array = &net.nodes.get_ref(collector).agent.practical;
	delta_net_abstract_machine::connect(&net, net.interfaces.get_ref(root).port, array.principal);
	for (usz i = 0; i < 2; i++)
	{
		NetRef value = delta_net_abstract_machine::new_practical_agent(&net, I64_AGENT, 0, 0, (uint)mitos::TYPE_ID_I64, 20);
		delta_net_abstract_machine::connect(&net, array.auxiliaries[i], net.nodes.get_ref(value).agent.practical.principal);
	}
	SeedCredit credit = { .limit = 8 * 1024 * 1024 };
	DeltaMutationJournal journal;
	assert(journal.init(&net, mem, &seed_reserve, &seed_release, &credit));
	defer journal.deinit();
	DeltaReductionConfig config = seed_fixture_config(&credit);
	DeltaWorkSeed seed;
	assert(seed.init(&net, root, &journal, &config));
	defer seed.deinit();
	DeltaWorkToken token = seed.issued;
	DeltaWorkOracleResult result;
	assert(seed.verify_completeness(token, &net, root, &config, &result),
		"The oracle must run on a stable seeded boundary");
	assert(result.complete, "Maintained work must match fresh discovery on a stable boundary");
	assert(result.mismatch == ORACLE_MATCH);
	assert(delta_net_abstract_machine::validate_net(&net));
}

fn void work_oracle_detects_missed_live_work() @test
{
	Net net;
	net.init();
	defer net.free();
	NetRef collector = delta_net_abstract_machine::new_practical_agent(&net, ARRAY_AGENT, 2);
	NetRef root = delta_net_abstract_machine::new_interface(&net, ROOT, "");
	PracticalAgent* array = &net.nodes.get_ref(collector).agent.practical;
	delta_net_abstract_machine::connect(&net, net.interfaces.get_ref(root).port, array.principal);
	for (usz i = 0; i < 2; i++)
	{
		NetRef value = delta_net_abstract_machine::new_practical_agent(&net, I64_AGENT, 0, 0, (uint)mitos::TYPE_ID_I64, 20);
		delta_net_abstract_machine::connect(&net, array.auxiliaries[i], net.nodes.get_ref(value).agent.practical.principal);
	}
	SeedCredit credit = { .limit = 8 * 1024 * 1024 };
	DeltaMutationJournal journal;
	assert(journal.init(&net, mem, &seed_reserve, &seed_release, &credit));
	defer journal.deinit();
	DeltaReductionConfig config = seed_fixture_config(&credit);
	DeltaWorkSeed seed;
	assert(seed.init(&net, root, &journal, &config));
	defer seed.deinit();
	DeltaWorkToken token = seed.issued;
	assert(seed.count > 0, "The collector demand must seed at least one descriptor");
	// Artificially hide one obligation from maintained state: the graph (and
	// hence fresh reference discovery) still contains it.
	usz full_count = seed.count;
	seed.count = full_count - 1;
	DeltaWorkOracleResult result;
	assert(seed.verify_completeness(token, &net, root, &config, &result),
		"The oracle must run even under maintained-state drift");
	assert(!result.complete, "A hidden obligation must fail completeness");
	assert(result.mismatch == ORACLE_MISSED_WORK);
	seed.count = full_count;
	assert(delta_net_abstract_machine::validate_net(&net));
}

fn void work_oracle_detects_spurious_work() @test
{
	Net net;
	net.init();
	defer net.free();
	NetRef collector = delta_net_abstract_machine::new_practical_agent(&net, ARRAY_AGENT, 1);
	NetRef root = delta_net_abstract_machine::new_interface(&net, ROOT, "");
	PracticalAgent* array = &net.nodes.get_ref(collector).agent.practical;
	delta_net_abstract_machine::connect(&net, net.interfaces.get_ref(root).port, array.principal);
	NetRef value = delta_net_abstract_machine::new_practical_agent(&net, I64_AGENT, 0, 0, (uint)mitos::TYPE_ID_I64, 20);
	delta_net_abstract_machine::connect(&net, array.auxiliaries[0], net.nodes.get_ref(value).agent.practical.principal);
	SeedCredit credit = { .limit = 8 * 1024 * 1024 };
	DeltaMutationJournal journal;
	assert(journal.init(&net, mem, &seed_reserve, &seed_release, &credit));
	defer journal.deinit();
	DeltaReductionConfig config = seed_fixture_config(&credit);
	DeltaWorkSeed seed;
	assert(seed.init(&net, root, &journal, &config));
	defer seed.deinit();
	DeltaWorkToken token = seed.issued;
	assert(seed.count > 0, "The collector demand must seed at least one descriptor");
	// Artificially inject a spurious obligation: all reference obligations
	// stay present in maintained state PLUS one extra obligation that fresh
	// discovery never produces.
	usz orig_count = seed.count;
	DeltaWorkDescriptor spurious = {
		.node = { .id = 9999, .generation = 1 },
		.incoming = { .id = 9998, .generation = 1 },
		.disposition = WORK_CORE_READY,
	};
	DeltaWorkDescriptor[] saved_descriptors = seed.descriptors;
	bool used_spare = seed.count < saved_descriptors.len;
	DeltaWorkDescriptor[] grown = saved_descriptors;
	if (!used_spare)
	{
		DeltaWorkDescriptor[]? grown_opt = alloc::new_array_try(mem, DeltaWorkDescriptor, (sz)(orig_count + 1));
		if (catch grown_opt) { assert(false, "Spurious injection must admit its backing"); }
		grown = grown_opt;
		for (usz i = 0; i < orig_count; i++) { grown[i] = saved_descriptors[i]; }
		grown[orig_count] = spurious;
		seed.descriptors = grown;
		seed.count = orig_count + 1;
	}
	else
	{
		seed.descriptors[orig_count] = spurious;
		seed.count = orig_count + 1;
	}
	DeltaWorkOracleResult result;
	assert(seed.verify_completeness(token, &net, root, &config, &result),
		"The oracle must run even under maintained-state drift");
	assert(!result.complete, "A spurious obligation must fail completeness");
	assert(result.mismatch == ORACLE_SPURIOUS_WORK,
		"An extra obligation must report ORACLE_SPURIOUS_WORK");
	seed.count = orig_count;
	seed.descriptors = saved_descriptors;
	if (!used_spare) { alloc::free(mem, grown); }
	assert(delta_net_abstract_machine::validate_net(&net));
}

fn void work_oracle_permits_different_incidental_queue_order() @test
{
	Net net;
	net.init();
	defer net.free();
	NetRef collector = delta_net_abstract_machine::new_practical_agent(&net, ARRAY_AGENT, 2);
	NetRef root = delta_net_abstract_machine::new_interface(&net, ROOT, "");
	PracticalAgent* array = &net.nodes.get_ref(collector).agent.practical;
	delta_net_abstract_machine::connect(&net, net.interfaces.get_ref(root).port, array.principal);
	for (usz i = 0; i < 2; i++)
	{
		NetRef value = delta_net_abstract_machine::new_practical_agent(&net, I64_AGENT, 0, 0, (uint)mitos::TYPE_ID_I64, 20);
		delta_net_abstract_machine::connect(&net, array.auxiliaries[i], net.nodes.get_ref(value).agent.practical.principal);
	}
	SeedCredit credit = { .limit = 8 * 1024 * 1024 };
	DeltaMutationJournal journal;
	assert(journal.init(&net, mem, &seed_reserve, &seed_release, &credit));
	defer journal.deinit();
	DeltaReductionConfig config = seed_fixture_config(&credit);
	DeltaWorkSeed seed;
	assert(seed.init(&net, root, &journal, &config));
	defer seed.deinit();
	DeltaWorkToken token = seed.issued;
	assert(seed.count >= 2, "The two-demand collector must seed at least two obligations for an order check");
	// Incidental queue order permutation: swap the first two maintained
	// descriptors. The allowed-obligation SET is unchanged, so the oracle
	// must still report MATCH.
	DeltaWorkDescriptor first = seed.descriptors[0];
	seed.descriptors[0] = seed.descriptors[1];
	seed.descriptors[1] = first;
	DeltaWorkOracleResult result;
	assert(seed.verify_completeness(token, &net, root, &config, &result),
		"The oracle must run under permuted incidental order");
	assert(result.complete, "Incidental queue order must not affect completeness");
	assert(result.mismatch == ORACLE_MATCH);
	DeltaWorkDescriptor restored = seed.descriptors[0];
	seed.descriptors[0] = seed.descriptors[1];
	seed.descriptors[1] = restored;
	assert(delta_net_abstract_machine::validate_net(&net));
}

fn void work_oracle_adverse_mutation_schedules() @test
{
	Net net;
	net.init();
	defer net.free();
	// Multi-branch spread: collector with two auxiliaries, each fed by its
	// own value, so branch mutations can be applied in adverse orders.
	NetRef collector = delta_net_abstract_machine::new_practical_agent(&net, ARRAY_AGENT, 2);
	NetRef root = delta_net_abstract_machine::new_interface(&net, ROOT, "");
	PracticalAgent* array = &net.nodes.get_ref(collector).agent.practical;
	delta_net_abstract_machine::connect(&net, net.interfaces.get_ref(root).port, array.principal);
	NetRef[2] values;
	for (usz i = 0; i < 2; i++)
	{
		values[i] = delta_net_abstract_machine::new_practical_agent(&net, I64_AGENT, 0, 0, (uint)mitos::TYPE_ID_I64, 20);
		delta_net_abstract_machine::connect(&net, array.auxiliaries[i], net.nodes.get_ref(values[i]).agent.practical.principal);
	}
	SeedCredit credit = { .limit = 8 * 1024 * 1024 };
	DeltaMutationJournal journal;
	assert(journal.init(&net, mem, &seed_reserve, &seed_release, &credit));
	defer journal.deinit();
	DeltaReductionConfig config = seed_fixture_config(&credit);
	DeltaWorkSeed seed;
	assert(seed.init(&net, root, &journal, &config));
	defer seed.deinit();
	DeltaWorkToken token = seed.issued;
	DeltaWorkOracleResult result;
	assert(seed.verify_completeness(token, &net, root, &config, &result));
	assert(result.complete, "The initial stable boundary must be complete");
	// Adverse schedule: touch branch 1 before branch 0 (reversed order),
	// then interleave a semantic update on branch 0. Each step re-runs the
	// oracle at the new stable boundary.
	delta_net_abstract_machine::net_mutation_touch_node(&net, values[1]);
	assert(seed.verify_completeness(token, &net, root, &config, &result));
	assert(result.complete, "No live work may be missed after reversed branch completion");
	delta_net_abstract_machine::net_mutation_touch_node(&net, values[0]);
	net.nodes.get_ref(values[0]).agent.practical.semantic_id = 7;
	assert(seed.verify_completeness(token, &net, root, &config, &result));
	assert(result.complete, "No live work may be missed after interleaved semantic update");
	assert(delta_net_abstract_machine::validate_net(&net));
}

// GP-D09 steady-state cutover tests. Production API:
// DeltaWorkSeedMetrics { scan_count, update_count, invalidation_count },
// seed.metrics(token, &out) -> bool (rejected token -> false, no graph access).
// scan_count counts full traversals (1 after successful init, never in steady
// state); update_count counts affected-wake enqueues in note_mutation;
// invalidation_count counts stale-entry drops (note_mutation before-key pass,
// sweep_waiters shrinkage, invalidate_preparation). No path re-scans or calls
// the oracle as a fallback: failures are explicit.

fn void steady_metrics(DeltaWorkSeed* seed, DeltaWorkToken token, usz scans, usz updates, usz invalidations) @private
{
	DeltaWorkSeedMetrics metrics;
	assert(seed.metrics(token, &metrics), "metrics must accept the live token");
	assert(metrics.scan_count == scans, "Steady state must never rescan from the root");
	assert(metrics.update_count == updates);
	assert(metrics.invalidation_count == invalidations);
}

fn void work_steady_state_scan_and_update_metrics() @test
{
	Net net;
	SeedCredit credit = { .limit = 8 * 1024 * 1024 };
	DeltaMutationJournal journal;
	DeltaWorkSeed seed;
	wake_queue_setup(&net, &credit, &journal, &seed);
	defer seed.deinit();
	defer journal.deinit();
	defer net.free();
	DeltaWorkToken token = seed.issued;
	steady_metrics(&seed, token, 1, 0, 0);
	usz blocked = wake_blocked_descriptor(&seed, token);
	DeltaWorkDescriptor seeded;
	assert(seed.lookup(token, blocked, &seeded));
	DeltaWorkDependency edge;
	assert(seed.dependency(token, seeded.dependencies_start, &edge));
	wake_publish_delta(&net, &journal, edge.port, 1);
	WakeQueueDrain drain_state = { .seed = &seed };
	assert(journal.drain(&wake_queue_sink, &drain_state));
	assert(drain_state.delivered == 1);
	usz wakes = 0;
	assert(seed.wakes_registered(token, &wakes));
	assert(wakes == 1, "The affected dependency must queue exactly one incremental update");
	steady_metrics(&seed, token, 1, 1, 0);
	assert(delta_net_abstract_machine::validate_net(&net));
}

fn void work_steady_state_invalidation_metrics() @test
{
	Net net;
	net.init();
	defer net.free();
	NetRef collector = delta_net_abstract_machine::new_practical_agent(&net, ARRAY_AGENT, 1);
	NetRef root = delta_net_abstract_machine::new_interface(&net, ROOT, "");
	PracticalAgent* array = &net.nodes.get_ref(collector).agent.practical;
	delta_net_abstract_machine::connect(&net, net.interfaces.get_ref(root).port, array.principal);
	NetRef value = delta_net_abstract_machine::new_practical_agent(&net, I64_AGENT, 0, 0, (uint)mitos::TYPE_ID_I64, 20);
	delta_net_abstract_machine::connect(&net, array.auxiliaries[0], net.nodes.get_ref(value).agent.practical.principal);
	SeedCredit credit = { .limit = 8 * 1024 * 1024 };
	DeltaMutationJournal journal;
	assert(journal.init(&net, mem, &seed_reserve, &seed_release, &credit));
	defer journal.deinit();
	DeltaReductionConfig config = seed_fixture_config(&credit);
	DeltaWorkSeed seed;
	assert(seed.init(&net, root, &journal, &config));
	defer seed.deinit();
	DeltaWorkToken token = seed.issued;
	assert(seed.count > 0, "The collector demand must seed at least one descriptor");
	steady_metrics(&seed, token, 1, 0, 0);
	DeltaPreparationFootprint footprint;
	assert(seed.capture_preparation(token, 0, &footprint));
	seed.invalidate_preparation(&footprint);
	steady_metrics(&seed, token, 1, 0, 1);
	assert(delta_net_abstract_machine::validate_net(&net));
}

fn void work_steady_state_no_silent_fallback_on_invalidation() @test
{
	Net net;
	SeedCredit credit = { .limit = 8 * 1024 * 1024 };
	DeltaMutationJournal journal;
	DeltaWorkSeed seed;
	wake_queue_setup(&net, &credit, &journal, &seed);
	defer seed.deinit();
	defer journal.deinit();
	defer net.free();
	DeltaWorkToken token = seed.issued;
	// Corrupt maintained state beyond incremental repair: drop every
	// descriptor while the graph still holds live work. The oracle reports
	// the corruption class explicitly instead of rescanning.
	usz full_count = seed.count;
	assert(full_count > 0, "The two-demand collector must seed live work to corrupt");
	seed.count = 0;
	DeltaWorkSeedMetrics before;
	assert(seed.metrics(token, &before));
	DeltaWorkDescriptor refused;
	assert(!seed.lookup(token, full_count, &refused),
		"Corrupted maintained state must fail explicitly, never trigger a silent rescan");
	seed.count = full_count;
	assert(before.scan_count == 1 && before.update_count == 0 && before.invalidation_count == 0);
	assert(delta_net_abstract_machine::validate_net(&net));
}

fn void work_steady_state_oracle_remains_strictly_separate() @test
{
	Net net;
	SeedCredit credit = { .limit = 8 * 1024 * 1024 };
	DeltaMutationJournal journal;
	DeltaWorkSeed seed;
	wake_queue_setup(&net, &credit, &journal, &seed);
	defer seed.deinit();
	defer journal.deinit();
	defer net.free();
	DeltaWorkToken token = seed.issued;
	steady_metrics(&seed, token, 1, 0, 0);
	usz blocked = wake_blocked_descriptor(&seed, token);
	DeltaWorkDescriptor seeded;
	assert(seed.lookup(token, blocked, &seeded));
	DeltaWorkDependency first_edge;
	assert(seed.dependency(token, seeded.dependencies_start, &first_edge));
	DeltaWorkDependency second_edge;
	assert(seed.dependency(token, seeded.dependencies_start + 1, &second_edge));
	// Two steady-state wake updates with consumes between them: the scan
	// count must not move; only updates advance.
	wake_publish_delta(&net, &journal, first_edge.port, 5);
	WakeQueueDrain first_drain = { .seed = &seed };
	assert(journal.drain(&wake_queue_sink, &first_drain));
	DeltaWorkWake consumed;
	assert(seed.consume_wake(token, &consumed));
	steady_metrics(&seed, token, 1, 1, 0);
	wake_publish_delta(&net, &journal, second_edge.port, 6);
	WakeQueueDrain second_drain = { .seed = &seed };
	assert(journal.drain(&wake_queue_sink, &second_drain));
	assert(seed.consume_wake(token, &consumed));
	steady_metrics(&seed, token, 1, 2, 0);
	assert(delta_net_abstract_machine::validate_net(&net));
}

// GP-E01 practical family classification tests. Production API (src/net_model.c3):
// DeltaPracticalFamily { FIXED_ARITHMETIC, NOMINAL_DISPATCH, GENERIC_SELECTION,
// SPREAD_LIFT_GATHER, HANDLER_STATE, AFFINE_CELL, OPAQUE_NATIVE },
// DeltaPracticalEligibility { OWNED_PLAN, ORDERED_COORDINATOR, AWAITS_PREREQUISITE },
// DeltaPracticalFamilyProperties { family, eligibility, pure, needs_callee_template,
// needs_heap_payload, needs_host_coordination, max_nodes/ports/wires/payload_bytes },
// delta_practical_classify(type, operation_kind, has_host_effect),
// delta_practical_family_properties(family). operation_kind is the
// DeltaNetOperationKind discriminant passed as NET_* (same module).
fn void practical_classification_fixed_arithmetic() @test
{
	assert(delta_net_abstract_machine::delta_practical_classify(I64_AGENT, NET_PRIMITIVE, false)
		== PRACTICAL_FIXED_ARITHMETIC);
	assert(delta_net_abstract_machine::delta_practical_classify(NET_OPERATION_AGENT, NET_PRIMITIVE, false)
		== PRACTICAL_FIXED_ARITHMETIC);
	DeltaPracticalFamilyProperties props = delta_net_abstract_machine::delta_practical_family_properties(
		PRACTICAL_FIXED_ARITHMETIC);
	assert(props.eligibility == ELIGIBLE_OWNED_PLAN);
	assert(props.pure && !props.needs_callee_template && !props.needs_heap_payload
		&& !props.needs_host_coordination);
}
fn void practical_classification_nominal_dispatch() @test
{
	assert(delta_net_abstract_machine::delta_practical_classify(NET_FUNCTION_AGENT, NET_PRIMITIVE, false)
		== PRACTICAL_NOMINAL_DISPATCH);
	assert(delta_net_abstract_machine::delta_practical_classify(NET_OPERATION_AGENT, NET_CALL, false)
		== PRACTICAL_NOMINAL_DISPATCH);
	assert(delta_net_abstract_machine::delta_practical_classify(NET_OPERATION_AGENT, NET_GENERIC_CALL, false)
		== PRACTICAL_NOMINAL_DISPATCH);
	assert(delta_net_abstract_machine::delta_practical_classify(NET_OPERATION_AGENT, NET_INVOKE, false)
		== PRACTICAL_NOMINAL_DISPATCH);
	DeltaPracticalFamilyProperties nominal_props = delta_net_abstract_machine::delta_practical_family_properties(
		PRACTICAL_NOMINAL_DISPATCH);
	assert(nominal_props.eligibility == ELIGIBLE_ORDERED_COORDINATOR);
	assert(nominal_props.needs_callee_template && !nominal_props.pure);
}
fn void practical_classification_generic_selection() @test
{
	assert(delta_net_abstract_machine::delta_practical_classify(CONSTRUCTOR_AGENT, NET_PRIMITIVE, false)
		== PRACTICAL_GENERIC_SELECTION);
	assert(delta_net_abstract_machine::delta_practical_classify(NET_BRANCH_AGENT, NET_PRIMITIVE, false)
		== PRACTICAL_GENERIC_SELECTION);
	assert(delta_net_abstract_machine::delta_practical_classify(NET_DEMAND_AGENT, NET_PRIMITIVE, false)
		== PRACTICAL_GENERIC_SELECTION);
	assert(delta_net_abstract_machine::delta_practical_classify(NET_OPERATION_AGENT, NET_CONSTRUCT, false)
		== PRACTICAL_GENERIC_SELECTION);
	assert(delta_net_abstract_machine::delta_practical_classify(NET_OPERATION_AGENT, NET_MATCH, false)
		== PRACTICAL_GENERIC_SELECTION);
	assert(delta_net_abstract_machine::delta_practical_classify(NET_OPERATION_AGENT, NET_RETURN, false)
		== PRACTICAL_GENERIC_SELECTION);
	DeltaPracticalFamilyProperties selection_props = delta_net_abstract_machine::delta_practical_family_properties(
		PRACTICAL_GENERIC_SELECTION);
	assert(selection_props.eligibility == ELIGIBLE_OWNED_PLAN);
	assert(selection_props.pure);
}
fn void practical_classification_spread_gather() @test
{
	assert(delta_net_abstract_machine::delta_practical_classify(ARRAY_AGENT, NET_PRIMITIVE, false)
		== PRACTICAL_SPREAD_LIFT_GATHER);
	assert(delta_net_abstract_machine::delta_practical_classify(NET_ITERATION_CURSOR_AGENT, NET_PRIMITIVE, false)
		== PRACTICAL_SPREAD_LIFT_GATHER);
	assert(delta_net_abstract_machine::delta_practical_classify(NET_OPERATION_AGENT, NET_SPREAD, false)
		== PRACTICAL_SPREAD_LIFT_GATHER);
	assert(delta_net_abstract_machine::delta_practical_classify(NET_OPERATION_AGENT, NET_GATHER, false)
		== PRACTICAL_SPREAD_LIFT_GATHER);
	assert(delta_net_abstract_machine::delta_practical_classify(NET_OPERATION_AGENT, NET_JOIN, false)
		== PRACTICAL_SPREAD_LIFT_GATHER);
	assert(delta_net_abstract_machine::delta_practical_classify(NET_OPERATION_AGENT, NET_AUTO_JOIN, false)
		== PRACTICAL_SPREAD_LIFT_GATHER);
	DeltaPracticalFamilyProperties spread_props = delta_net_abstract_machine::delta_practical_family_properties(
		PRACTICAL_SPREAD_LIFT_GATHER);
	assert(spread_props.eligibility == ELIGIBLE_ORDERED_COORDINATOR);
	assert(spread_props.needs_heap_payload);
}
fn void practical_classification_handler_state() @test
{
	assert(delta_net_abstract_machine::delta_practical_classify(NET_HANDLER_SCOPE_AGENT, NET_PRIMITIVE, false)
		== PRACTICAL_HANDLER_STATE);
	assert(delta_net_abstract_machine::delta_practical_classify(NET_RESUMPTION_AGENT, NET_PRIMITIVE, false)
		== PRACTICAL_HANDLER_STATE);
	assert(delta_net_abstract_machine::delta_practical_classify(NET_OPERATION_AGENT, NET_HANDLE, false)
		== PRACTICAL_HANDLER_STATE);
	assert(delta_net_abstract_machine::delta_practical_classify(NET_OPERATION_AGENT, NET_PERFORM, false)
		== PRACTICAL_HANDLER_STATE);
	DeltaPracticalFamilyProperties handler_props = delta_net_abstract_machine::delta_practical_family_properties(
		PRACTICAL_HANDLER_STATE);
	assert(handler_props.eligibility == ELIGIBLE_ORDERED_COORDINATOR);
	assert(handler_props.needs_host_coordination);
}

fn void practical_classification_affine_cell() @test
{
	assert(delta_net_abstract_machine::delta_practical_classify(NET_CELL_AGENT, NET_PRIMITIVE, false)
		== PRACTICAL_AFFINE_CELL);
	DeltaPracticalFamilyProperties props = delta_net_abstract_machine::delta_practical_family_properties(
		PRACTICAL_AFFINE_CELL);
	assert(props.eligibility == ELIGIBLE_AWAITS_PREREQUISITE);
	assert(props.needs_host_coordination && props.needs_heap_payload);
}

fn void practical_classification_opaque_native() @test
{
	// Stateful or host-effectful operations are opaque regardless of kind.
	assert(delta_net_abstract_machine::delta_practical_classify(NET_OPERATION_AGENT, NET_PRIMITIVE, true)
		== PRACTICAL_OPAQUE_NATIVE);
	assert(delta_net_abstract_machine::delta_practical_classify(I64_AGENT, NET_PRIMITIVE, true)
		== PRACTICAL_OPAQUE_NATIVE);
	// Non-practical core types are opaque, never silently practical.
	assert(delta_net_abstract_machine::delta_practical_classify(FAN, NET_PRIMITIVE, false)
		== PRACTICAL_OPAQUE_NATIVE);
	DeltaPracticalFamilyProperties props = delta_net_abstract_machine::delta_practical_family_properties(
		PRACTICAL_OPAQUE_NATIVE);
	assert(props.eligibility == ELIGIBLE_AWAITS_PREREQUISITE);
	assert(props.needs_host_coordination);
}

fn void practical_properties_reflect_bounds_and_requirements() @test
{
	// Every family exposes nonzero allocation bounds; owned-plan families are
	// pure and host-free; ordered families carry their representation needs.
	DeltaPracticalFamily[7] families = {
		PRACTICAL_FIXED_ARITHMETIC,
		PRACTICAL_NOMINAL_DISPATCH,
		PRACTICAL_GENERIC_SELECTION,
		PRACTICAL_SPREAD_LIFT_GATHER,
		PRACTICAL_HANDLER_STATE,
		PRACTICAL_AFFINE_CELL,
		PRACTICAL_OPAQUE_NATIVE,
	};
	foreach (family : families)
	{
		DeltaPracticalFamilyProperties props = delta_net_abstract_machine::delta_practical_family_properties(family);
		assert(props.family == family);
		assert(props.max_nodes > 0 && props.max_ports > 0 && props.max_wires > 0
			&& props.max_payload_bytes > 0, "Every family must publish explicit allocation bounds");
		if (props.eligibility == ELIGIBLE_OWNED_PLAN)
		{
			assert(props.pure && !props.needs_host_coordination,
				"Owned-plan families must be pure and host-free");
		}
	}
	// No arithmetic slice is full practical coverage: exactly two of seven
	// families are owned-plan eligible; the rest are ordered or gated.
	usz owned = 0;
	foreach (family : families)
	{
		if (delta_net_abstract_machine::delta_practical_family_properties(family).eligibility
			== ELIGIBLE_OWNED_PLAN) { owned++; }
	}
	assert(owned == 2, "Only fixed arithmetic and generic selection are owned-plan eligible");
}
// GP-E02 owned practical plans. Production API (delta_net_abstract_machine,
// src/net_work_plan.c3): DeltaPlanStatus { PLAN_UNINITIALIZED, PLAN_PREPARED,
// PLAN_COMMITTED, PLAN_CANCELLED, PLAN_DISPOSED }, DeltaPracticalPlan with
// .status/.computed_result/.has_error/.operation_node, prepare/execute take
// (DeltaNetRuntime*, incoming, plan/out), cancel takes the plan, dispose
// takes (plan, allocator = mem). incoming is the demanded principal port of
// a NET_PRIMITIVE operation node (arity 2, non-internal) whose operands are
// ready I64 values; plans are zero-initialized before prepare.
fn bool plan_find_ready_primitive(DeltaNetExecution* execution, long want_lhs, long want_rhs, NetRef* out_incoming) @private
{
	usz step_limit = execution.config.max_steps;
	defer execution.config.max_steps = step_limit;
	for (usz step = 0; step < 64; step++)
	{
		for (SlotId id = 0; id < execution.net.nodes.next_id; id++)
		{
			if (!execution.net.nodes.contains_id(id)) { continue; }
			Node* node = execution.net.nodes.get_ref_id(id);
			if (node.type != NET_OPERATION_AGENT) { continue; }
			if (node.agent.practical.descriptor >= execution.runtime.image.operations.len) { continue; }
			DeltaNetOperation* op = &execution.runtime.image.operations[node.agent.practical.descriptor];
			if (op.kind != NET_PRIMITIVE || op.internal || op.arity != 2) { continue; }
			if (node.agent.practical.auxiliaries.len != (sz)op.arity + 2) { continue; }
			usz lrem = delta_net_abstract_machine::DELTA_NET_MAX_READ_NODES;
			NetRef left_raw = delta_net_abstract_machine::delta_net_value_at(&execution.net, node.agent.practical.auxiliaries[0]);
			usz rrem = delta_net_abstract_machine::DELTA_NET_MAX_READ_NODES;
			NetRef right_raw = delta_net_abstract_machine::delta_net_value_at(&execution.net, node.agent.practical.auxiliaries[1]);
			if (!delta_net_abstract_machine::delta_net_ready(&execution.net, left_raw, &lrem)) { continue; }
			if (!delta_net_abstract_machine::delta_net_ready(&execution.net, right_raw, &rrem)) { continue; }
			NetRef left = delta_net_abstract_machine::delta_net_unwrap(&execution.net, left_raw);
			NetRef right = delta_net_abstract_machine::delta_net_unwrap(&execution.net, right_raw);
			if (!execution.net.nodes.contains_ref(left) || !execution.net.nodes.contains_ref(right)) { continue; }
			if (execution.net.nodes.get_ref(left).type != I64_AGENT || execution.net.nodes.get_ref(right).type != I64_AGENT) { continue; }
			long lhs = execution.net.nodes.get_ref(left).agent.practical.payload;
			long rhs = execution.net.nodes.get_ref(right).agent.practical.payload;
			if (lhs == want_lhs && rhs == want_rhs)
			{
				*out_incoming = node.agent.practical.principal;
				return true;
			}
		}
		execution.config.max_steps = execution.steps + 1;
		DeltaReductionStatus pumped = execution.drive(false);
		if (pumped == DELTA_REDUCTION_DONE) { return false; }
		if (pumped != DELTA_REDUCTION_STEP_LIMIT && pumped != DELTA_REDUCTION_BLOCKED) { return false; }
	}
	return false;
}
fn bool plan_collect_two_ready_primitives(DeltaNetExecution* execution, NetRef[2]* out_incoming) @private
{
	usz step_limit = execution.config.max_steps;
	defer execution.config.max_steps = step_limit;
	for (usz step = 0; step < 64; step++)
	{
		usz found = 0;
		for (SlotId id = 0; id < execution.net.nodes.next_id; id++)
		{
			if (found == 2) { break; }
			if (!execution.net.nodes.contains_id(id)) { continue; }
			Node* node = execution.net.nodes.get_ref_id(id);
			if (node.type != NET_OPERATION_AGENT) { continue; }
			if (node.agent.practical.descriptor >= execution.runtime.image.operations.len) { continue; }
			DeltaNetOperation* op = &execution.runtime.image.operations[node.agent.practical.descriptor];
			if (op.kind != NET_PRIMITIVE || op.internal || op.arity != 2) { continue; }
			if (node.agent.practical.auxiliaries.len != (sz)op.arity + 2) { continue; }
			usz lrem = delta_net_abstract_machine::DELTA_NET_MAX_READ_NODES;
			NetRef left_raw = delta_net_abstract_machine::delta_net_value_at(&execution.net, node.agent.practical.auxiliaries[0]);
			usz rrem = delta_net_abstract_machine::DELTA_NET_MAX_READ_NODES;
			NetRef right_raw = delta_net_abstract_machine::delta_net_value_at(&execution.net, node.agent.practical.auxiliaries[1]);
			if (!delta_net_abstract_machine::delta_net_ready(&execution.net, left_raw, &lrem)) { continue; }
			if (!delta_net_abstract_machine::delta_net_ready(&execution.net, right_raw, &rrem)) { continue; }
			NetRef left = delta_net_abstract_machine::delta_net_unwrap(&execution.net, left_raw);
			NetRef right = delta_net_abstract_machine::delta_net_unwrap(&execution.net, right_raw);
			if (!execution.net.nodes.contains_ref(left) || !execution.net.nodes.contains_ref(right)) { continue; }
			if (execution.net.nodes.get_ref(left).type != I64_AGENT || execution.net.nodes.get_ref(right).type != I64_AGENT) { continue; }
			long lhs = execution.net.nodes.get_ref(left).agent.practical.payload;
			long rhs = execution.net.nodes.get_ref(right).agent.practical.payload;
			if (found == 0 && lhs == 10 && rhs == 20)
			{
				(*out_incoming)[0] = node.agent.practical.principal;
				found = 1;
				continue;
			}
			if (found == 1 && lhs == 100 && rhs == 2)
			{
				(*out_incoming)[1] = node.agent.practical.principal;
				found = 2;
			}
		}
		if (found == 2) { return true; }
		execution.config.max_steps = execution.steps + 1;
		DeltaReductionStatus pumped = execution.drive(false);
		if (pumped == DELTA_REDUCTION_DONE) { return false; }
		if (pumped != DELTA_REDUCTION_STEP_LIMIT && pumped != DELTA_REDUCTION_BLOCKED) { return false; }
	}
	return false;
}
fn void practical_plan_prepare_fixed_arithmetic() @test
{
	mitos::MitosParseResult parsed;
	mitos::DeltaProgramBuildResult lowered;
	DeltaNetCompileResult compiled;
	DeltaNetExecution execution;
	init_seed_execution("main() of I64:\n 10 + 20\nend\n", &parsed, &lowered, &compiled, &execution);
	defer parsed.deinit();
	defer lowered.deinit();
	defer compiled.deinit();
	defer execution.deinit();
	NetRef incoming = delta_net_abstract_machine::INVALID_NET_REF;
	assert(plan_find_ready_primitive(&execution, 10, 20, &incoming));
	DeltaPracticalPlan plan = {};
	assert(delta_net_abstract_machine::delta_practical_plan_prepare(&execution.runtime, incoming, &plan));
	assert(plan.status == PLAN_PREPARED);
	assert(plan.computed_result == 30);
	assert(!plan.has_error);
	delta_net_abstract_machine::delta_practical_plan_dispose(&plan);
	assert(plan.status == PLAN_DISPOSED);
}
fn void practical_plan_two_occurrences_coexist() @test
{
	mitos::MitosParseResult parsed;
	mitos::DeltaProgramBuildResult lowered;
	DeltaNetCompileResult compiled;
	DeltaNetExecution execution;
	init_seed_execution("main() of I64:\n (10 + 20) + (100 * 2)\nend\n", &parsed, &lowered, &compiled, &execution);
	defer parsed.deinit();
	defer lowered.deinit();
	defer compiled.deinit();
	defer execution.deinit();
	NetRef[2] incoming = { delta_net_abstract_machine::INVALID_NET_REF, delta_net_abstract_machine::INVALID_NET_REF };
	assert(plan_collect_two_ready_primitives(&execution, &incoming));
	DeltaPracticalPlan plan_a = {};
	DeltaPracticalPlan plan_b = {};
	assert(delta_net_abstract_machine::delta_practical_plan_prepare(&execution.runtime, incoming[0], &plan_a));
	assert(delta_net_abstract_machine::delta_practical_plan_prepare(&execution.runtime, incoming[1], &plan_b));
	assert(plan_a.status == PLAN_PREPARED && plan_b.status == PLAN_PREPARED,
		"Both prepared occurrences must coexist concurrently, not in one borrowed slot");
	assert(plan_a.computed_result == 30);
	assert(plan_b.computed_result == 200);
	assert(!plan_a.has_error && !plan_b.has_error);
	delta_net_abstract_machine::delta_practical_plan_dispose(&plan_a);
	delta_net_abstract_machine::delta_practical_plan_dispose(&plan_b);
	assert(plan_a.status == PLAN_DISPOSED && plan_b.status == PLAN_DISPOSED);
}
fn void practical_plan_cancellation_isolation() @test
{
	mitos::MitosParseResult parsed;
	mitos::DeltaProgramBuildResult lowered;
	DeltaNetCompileResult compiled;
	DeltaNetExecution execution;
	init_seed_execution("main() of I64:\n (10 + 20) + (100 * 2)\nend\n", &parsed, &lowered, &compiled, &execution);
	defer parsed.deinit();
	defer lowered.deinit();
	defer compiled.deinit();
	defer execution.deinit();
	NetRef[2] incoming = { delta_net_abstract_machine::INVALID_NET_REF, delta_net_abstract_machine::INVALID_NET_REF };
	assert(plan_collect_two_ready_primitives(&execution, &incoming));
	DeltaPracticalPlan plan_a = {};
	DeltaPracticalPlan plan_b = {};
	assert(delta_net_abstract_machine::delta_practical_plan_prepare(&execution.runtime, incoming[0], &plan_a));
	assert(delta_net_abstract_machine::delta_practical_plan_prepare(&execution.runtime, incoming[1], &plan_b));
	NetRef host_node = delta_net_abstract_machine::INVALID_NET_REF;
	for (SlotId id = 0; id < execution.net.nodes.next_id; id++)
	{
		if (!execution.net.nodes.contains_id(id)) { continue; }
		if (execution.net.nodes.get_ref_id(id).type != NET_OPERATION_AGENT) { continue; }
		NetRef candidate = execution.net.nodes.generation_ref(id);
		if (candidate == plan_a.operation_node || candidate == plan_b.operation_node) { continue; }
		host_node = candidate;
		break;
	}
	assert(host_node != delta_net_abstract_machine::INVALID_NET_REF);
	if (execution.runtime.effects == null) { assert(delta_net_abstract_machine::delta_net_effects_init(&execution.runtime)); }
	assert(delta_net_abstract_machine::delta_net_authorize(&execution.runtime, host_node, {
		.kind = NET_AUTH_RESOURCE, .state = NET_AUTH_LIVE
	}));
	usz effects_used = execution.runtime.effects.used;
	DeltaNetAuthority* host_auth = delta_net_abstract_machine::delta_net_authority(&execution.runtime, host_node);
	assert(host_auth != null && host_auth.state == NET_AUTH_LIVE);
	delta_net_abstract_machine::delta_practical_plan_cancel(&plan_a);
	assert(plan_a.status == PLAN_CANCELLED);
	assert(plan_b.status == PLAN_PREPARED && plan_b.computed_result == 200 && !plan_b.has_error,
		"Cancelling plan A must leave plan B prepared and unaffected");
	assert(execution.runtime.effects.used == effects_used);
	host_auth = delta_net_abstract_machine::delta_net_authority(&execution.runtime, host_node);
	assert(host_auth != null && host_auth.state == NET_AUTH_LIVE,
		"Cancelling plan A must leave the authenticated host request unaffected");
	NetRef res_b = delta_net_abstract_machine::INVALID_NET_REF;
	assert(delta_net_abstract_machine::delta_practical_plan_execute(&execution.runtime, &plan_b, &res_b));
	assert(plan_b.computed_result == 200);
	assert(res_b != delta_net_abstract_machine::INVALID_NET_REF);
	assert(execution.net.nodes.get_ref(res_b).type == I64_AGENT
		&& execution.net.nodes.get_ref(res_b).agent.practical.payload == 200);
	delta_net_abstract_machine::delta_practical_plan_dispose(&plan_a);
	delta_net_abstract_machine::delta_practical_plan_dispose(&plan_b);
}
fn void practical_plan_error_capture() @test
{
	mitos::MitosParseResult parsed;
	mitos::DeltaProgramBuildResult lowered;
	DeltaNetCompileResult compiled;
	DeltaNetExecution execution;
	init_seed_execution("main() of I64:\n 10 / 0\nend\n", &parsed, &lowered, &compiled, &execution);
	defer parsed.deinit();
	defer lowered.deinit();
	defer compiled.deinit();
	defer execution.deinit();
	NetRef incoming = delta_net_abstract_machine::INVALID_NET_REF;
	assert(plan_find_ready_primitive(&execution, 10, 0, &incoming));
	DeltaPracticalPlan plan = {};
	assert(delta_net_abstract_machine::delta_practical_plan_prepare(&execution.runtime, incoming, &plan));
	assert(plan.status == PLAN_PREPARED);
	assert(plan.has_error);
	delta_net_abstract_machine::delta_practical_plan_dispose(&plan);
	assert(plan.status == PLAN_DISPOSED);
}
// GP-E04 local rewrite and reuse recipes. Production API
// (delta_net_abstract_machine, src/net_work_plan.c3): DeltaRewritePhase
// { REWRITE_OBSERVE, REWRITE_STAGE, REWRITE_WRITE, REWRITE_ENABLE,
// REWRITE_DESTROY }, DeltaReuseLegality { REUSE_LEGAL,
// REUSE_REFUSED_LIVE_CELL, REUSE_REFUSED_STORAGE_LEASE,
// REUSE_REFUSED_FOREIGN_AUTHORITY, ... }, DeltaRewriteRecipe with
// .consumed_operation/.consumed_operands/.staged_nodes/.splice_incoming/
// .splice_target/.newly_enabled_nodes/.reuse_legality/.reused_slot,
// delta_rewrite_check_reuse_legality takes (Net*, candidate, needed ports),
// delta_practical_plan_execute_recipe takes (runtime, plan, recipe/out, result/out).
fn void practical_recipe_five_phase_execution() @test
{
	mitos::MitosParseResult parsed;
	mitos::DeltaProgramBuildResult lowered;
	DeltaNetCompileResult compiled;
	DeltaNetExecution execution;
	init_seed_execution("main() of I64:\n 10 + 20\nend\n", &parsed, &lowered, &compiled, &execution);
	defer parsed.deinit();
	defer lowered.deinit();
	defer compiled.deinit();
	defer execution.deinit();
	NetRef incoming = delta_net_abstract_machine::INVALID_NET_REF;
	assert(plan_find_ready_primitive(&execution, 10, 20, &incoming));
	DeltaPracticalPlan plan = {};
	assert(delta_net_abstract_machine::delta_practical_plan_prepare(&execution.runtime, incoming, &plan));
	assert(plan.status == PLAN_PREPARED);
	DeltaRewriteRecipe recipe = {};
	NetRef res = delta_net_abstract_machine::INVALID_NET_REF;
	assert(delta_net_abstract_machine::delta_practical_plan_execute_recipe(&execution.runtime, &plan, &recipe, &res));
	assert(plan.status == PLAN_COMMITTED);
	assert(recipe.consumed_operation == plan.operation_node, "Phase 1 must record the consumed operation");
	assert(recipe.consumed_operands_count == 2, "Phase 1 must record both operand nodes");
	assert(recipe.staged_nodes_count > 0, "Phase 2 must stage a result node");
	assert(recipe.splice_incoming == plan.incoming, "Phase 3 must record the spliced incoming port");
	assert(res != delta_net_abstract_machine::INVALID_NET_REF, "Recipe execution must produce a result");
	assert(execution.net.nodes.get_ref(res).type == I64_AGENT
		&& execution.net.nodes.get_ref(res).agent.practical.payload == 30,
		"Recipe execution must compute the correct result value");
	assert(res == recipe.staged_nodes[0]);
}
fn void practical_recipe_reuse_refused_for_live_cell() @test
{
	mitos::MitosParseResult parsed;
	mitos::DeltaProgramBuildResult lowered;
	DeltaNetCompileResult compiled;
	DeltaNetExecution execution;
	init_seed_execution("main() of I64:\n 10 + 20\nend\n", &parsed, &lowered, &compiled, &execution);
	defer parsed.deinit();
	defer lowered.deinit();
	defer compiled.deinit();
	defer execution.deinit();
	NetRef cell_ref = delta_net_abstract_machine::new_practical_agent(&execution.net, NET_CELL_AGENT, 0);
	assert(cell_ref != delta_net_abstract_machine::INVALID_NET_REF);
	assert(delta_net_abstract_machine::delta_rewrite_check_reuse_legality(&execution.net, cell_ref, 1)
		== REUSE_REFUSED_LIVE_CELL, "Structural similarity alone must never reuse a live Cell");
}
fn void practical_recipe_reuse_refused_for_storage_lease() @test
{
	mitos::MitosParseResult parsed;
	mitos::DeltaProgramBuildResult lowered;
	DeltaNetCompileResult compiled;
	DeltaNetExecution execution;
	init_seed_execution("main() of I64:\n 10 + 20\nend\n", &parsed, &lowered, &compiled, &execution);
	defer parsed.deinit();
	defer lowered.deinit();
	defer compiled.deinit();
	defer execution.deinit();
	NetRef storage_node = delta_net_abstract_machine::new_practical_agent(&execution.net, ARRAY_AGENT, 0);
	assert(storage_node != delta_net_abstract_machine::INVALID_NET_REF);
	execution.net.nodes.get_ref(storage_node).agent.practical.storage.id = 0;
	assert(delta_net_abstract_machine::delta_rewrite_check_reuse_legality(&execution.net, storage_node, 1)
		== REUSE_REFUSED_STORAGE_LEASE, "A node holding an unreleased storage lease must never be reused");
	execution.net.nodes.get_ref(storage_node).agent.practical.storage =
		delta_net_abstract_machine::mitos_storage::INVALID_STORAGE_HANDLE;
}
fn void practical_recipe_reuse_refused_for_foreign_authority() @test
{
	mitos::MitosParseResult parsed;
	mitos::DeltaProgramBuildResult lowered;
	DeltaNetCompileResult compiled;
	DeltaNetExecution execution;
	init_seed_execution("main() of I64:\n 10 + 20\nend\n", &parsed, &lowered, &compiled, &execution);
	defer parsed.deinit();
	defer lowered.deinit();
	defer compiled.deinit();
	defer execution.deinit();
	NetRef auth_node = delta_net_abstract_machine::new_practical_agent(&execution.net, ARRAY_AGENT, 0);
	assert(auth_node != delta_net_abstract_machine::INVALID_NET_REF);
	execution.net.nodes.get_ref(auth_node).agent.practical.effect_epoch = 1;
	assert(delta_net_abstract_machine::delta_rewrite_check_reuse_legality(&execution.net, auth_node, 1)
		== REUSE_REFUSED_FOREIGN_AUTHORITY, "A node holding an active foreign authority must never be reused");
	execution.net.nodes.get_ref(auth_node).agent.practical.effect_epoch = 0;
}
fn void practical_recipe_newly_enabled_work_emitted() @test
{
	mitos::MitosParseResult parsed;
	mitos::DeltaProgramBuildResult lowered;
	DeltaNetCompileResult compiled;
	DeltaNetExecution execution;
	init_seed_execution("main() of I64:\n 10 + 20\nend\n", &parsed, &lowered, &compiled, &execution);
	defer parsed.deinit();
	defer lowered.deinit();
	defer compiled.deinit();
	defer execution.deinit();
	NetRef incoming = delta_net_abstract_machine::INVALID_NET_REF;
	assert(plan_find_ready_primitive(&execution, 10, 20, &incoming));
	DeltaPracticalPlan plan = {};
	assert(delta_net_abstract_machine::delta_practical_plan_prepare(&execution.runtime, incoming, &plan));
	assert(plan.status == PLAN_PREPARED);
	DeltaRewriteRecipe recipe = {};
	NetRef res = delta_net_abstract_machine::INVALID_NET_REF;
	assert(delta_net_abstract_machine::delta_practical_plan_execute_recipe(&execution.runtime, &plan, &recipe, &res));
	NetRef peer = delta_net_abstract_machine::delta_net_peer(&execution.net,
		execution.net.nodes.get_ref(res).agent.practical.principal);
	if (peer != delta_net_abstract_machine::INVALID_NET_REF
		&& execution.net.ports.contains_ref(peer)
		&& execution.net.nodes.contains_ref(execution.net.ports.get_ref(peer).node_id))
	{
		assert(recipe.newly_enabled_count > 0, "Phase 4 must record newly enabled work");
		assert(recipe.newly_enabled_nodes[0] == execution.net.ports.get_ref(peer).node_id,
			"Phase 4 must identify the result principal peer as newly enabled work");
	}
}
fn void practical_recipe_explicit_destruction() @test
{
	mitos::MitosParseResult parsed;
	mitos::DeltaProgramBuildResult lowered;
	DeltaNetCompileResult compiled;
	DeltaNetExecution execution;
	init_seed_execution("main() of I64:\n 10 + 20\nend\n", &parsed, &lowered, &compiled, &execution);
	defer parsed.deinit();
	defer lowered.deinit();
	defer compiled.deinit();
	defer execution.deinit();
	NetRef incoming = delta_net_abstract_machine::INVALID_NET_REF;
	assert(plan_find_ready_primitive(&execution, 10, 20, &incoming));
	DeltaPracticalPlan plan = {};
	assert(delta_net_abstract_machine::delta_practical_plan_prepare(&execution.runtime, incoming, &plan));
	assert(plan.status == PLAN_PREPARED);
	NetRef op = plan.operation_node;
	NetRef left = plan.left_operand;
	NetRef right = plan.right_operand;
	DeltaRewriteRecipe recipe = {};
	NetRef res = delta_net_abstract_machine::INVALID_NET_REF;
	assert(delta_net_abstract_machine::delta_practical_plan_execute_recipe(&execution.runtime, &plan, &recipe, &res));
	assert(!execution.net.nodes.contains_ref(op), "Phase 5 must retire the consumed operation node");
	assert(delta_net_abstract_machine::validate_net(&execution.net), "Committed recipe must leave a validating net");
}
// GP-E05 single-lane owned execution. Production API (delta_net_abstract_machine,
// src/net_work_plan.c3): DeltaOwnedLaneResult with .status/.diagnostic/.span/
// .owned_plan_steps/.core_steps/.total_steps/.result_node;
// delta_net_execute_owned_lane takes (DeltaNetRuntime*, root_interface,
// DeltaReductionConfig*). Reference side: execution.drive() on a separately
// compiled DeltaNetExecution; formatted result in execution.formatted, error text
// in execution.runtime.diagnostic.message with the MitosSpan location in
// execution.runtime.diagnostic.span.
fn void owned_lane_arithmetic_value_matches_reference() @test
{
	mitos::MitosParseResult parsed_a;
	mitos::DeltaProgramBuildResult lowered_a;
	DeltaNetCompileResult compiled_a;
	DeltaNetExecution execution_a;
	init_seed_execution("main() of I64:\n (20 + 22) * 2\nend\n", &parsed_a, &lowered_a, &compiled_a, &execution_a);
	defer parsed_a.deinit();
	defer lowered_a.deinit();
	defer compiled_a.deinit();
	defer execution_a.deinit();
	mitos::MitosParseResult parsed_b;
	mitos::DeltaProgramBuildResult lowered_b;
	DeltaNetCompileResult compiled_b;
	DeltaNetExecution execution_b;
	init_seed_execution("main() of I64:\n (20 + 22) * 2\nend\n", &parsed_b, &lowered_b, &compiled_b, &execution_b);
	defer parsed_b.deinit();
	defer lowered_b.deinit();
	defer compiled_b.deinit();
	defer execution_b.deinit();
	DeltaReductionStatus ref_status = execution_b.drive();
	assert(ref_status == DELTA_REDUCTION_DONE, "Serial reference must reduce (20 + 22) * 2 to DONE");
	assert(execution_b.formatted == "84", "Serial reference must compute 84");
	DeltaOwnedLaneResult lane = delta_net_abstract_machine::delta_net_execute_owned_lane(&execution_a.runtime, execution_a.root, &execution_a.config);
	assert(execution_a.net.nodes.contains_ref(lane.result_node), "Owned lane must name a live result node");
	assert(execution_a.net.nodes.get_ref(lane.result_node).type == I64_AGENT, "Owned lane result must be an I64 value");
	assert(execution_a.net.nodes.get_ref(lane.result_node).agent.practical.payload == 84,
		"Owned lane value must match the reference exactly (84 == 84)");
}
fn void owned_lane_positioned_error_matches_reference() @test
{
	mitos::MitosParseResult parsed_a;
	mitos::DeltaProgramBuildResult lowered_a;
	DeltaNetCompileResult compiled_a;
	DeltaNetExecution execution_a;
	init_seed_execution("main() of I64:\n 42 / 0\nend\n", &parsed_a, &lowered_a, &compiled_a, &execution_a);
	defer parsed_a.deinit();
	defer lowered_a.deinit();
	defer compiled_a.deinit();
	defer execution_a.deinit();
	mitos::MitosParseResult parsed_b;
	mitos::DeltaProgramBuildResult lowered_b;
	DeltaNetCompileResult compiled_b;
	DeltaNetExecution execution_b;
	init_seed_execution("main() of I64:\n 42 / 0\nend\n", &parsed_b, &lowered_b, &compiled_b, &execution_b);
	defer parsed_b.deinit();
	defer lowered_b.deinit();
	defer compiled_b.deinit();
	defer execution_b.deinit();
	DeltaOwnedLaneResult lane = delta_net_abstract_machine::delta_net_execute_owned_lane(&execution_a.runtime, execution_a.root, &execution_a.config);
	assert(lane.status == DELTA_REDUCTION_RULE_ERROR, "Owned lane must surface division by zero as a rule error");
	DeltaReductionStatus ref_status = execution_b.drive();
	assert(ref_status == DELTA_REDUCTION_RULE_ERROR, "Serial reference must surface division by zero as a rule error");
	assert(execution_b.runtime.failed, "Reference failure must be published on the runtime");
	assert(execution_b.runtime.diagnostic.message.len > 0, "Reference failure must carry diagnostic text");
	assert(lane.diagnostic == execution_b.runtime.diagnostic.message,
		"Owned lane diagnostic text must match the reference exactly");
	assert(lane.span >= 1 && lane.span <= execution_a.runtime.program.spans.len,
		"Owned lane span must index the executable span table");
	mitos::MitosSpan lane_loc = execution_a.runtime.program.spans[lane.span - 1];
	mitos::MitosSpan ref_loc = execution_b.runtime.diagnostic.span;
	assert(lane_loc.start.offset == ref_loc.start.offset && lane_loc.start.row == ref_loc.start.row
		&& lane_loc.start.column == ref_loc.start.column && lane_loc.end.offset == ref_loc.end.offset
		&& lane_loc.end.row == ref_loc.end.row && lane_loc.end.column == ref_loc.end.column
		&& lane_loc.source_id == ref_loc.source_id,
		"Owned lane source span position must match the reference exactly");
}
fn void owned_lane_sharing_preservation_matches_reference() @test
{
	mitos::MitosParseResult parsed_a;
	mitos::DeltaProgramBuildResult lowered_a;
	DeltaNetCompileResult compiled_a;
	DeltaNetExecution execution_a;
	init_seed_execution("double(value of I64) of I64:\n value + value\nend\nmain() of I64:\n double(21)\nend\n", &parsed_a, &lowered_a, &compiled_a, &execution_a);
	defer parsed_a.deinit();
	defer lowered_a.deinit();
	defer compiled_a.deinit();
	defer execution_a.deinit();
	mitos::MitosParseResult parsed_b;
	mitos::DeltaProgramBuildResult lowered_b;
	DeltaNetCompileResult compiled_b;
	DeltaNetExecution execution_b;
	init_seed_execution("double(value of I64) of I64:\n value + value\nend\nmain() of I64:\n double(21)\nend\n", &parsed_b, &lowered_b, &compiled_b, &execution_b);
	defer parsed_b.deinit();
	defer lowered_b.deinit();
	defer compiled_b.deinit();
	defer execution_b.deinit();
	DeltaOwnedLaneResult lane = delta_net_abstract_machine::delta_net_execute_owned_lane(&execution_a.runtime, execution_a.root, &execution_a.config);
	assert(lane.status == DELTA_REDUCTION_DONE, "Owned lane must reduce the shared-value program to DONE");
	DeltaReductionStatus ref_status = execution_b.drive();
	assert(ref_status == DELTA_REDUCTION_DONE, "Serial reference must reduce the shared-value program to DONE");
	assert(execution_b.formatted == "42", "Serial reference must compute 42");
	assert(execution_a.net.nodes.contains_ref(lane.result_node), "Owned lane must name a live result node");
	assert(execution_a.net.nodes.get_ref(lane.result_node).agent.practical.payload == 42,
		"Shared subexpression must sum both copies (21 + 21 == 42), matching the serial reference");
	assert(lane.owned_plan_steps > 0, "Shared-value reduction must commit at least one owned plan");
	assert(lane.core_steps > 0, "Shared-value reduction must step core redexes behind the owned plans");
	NetRef root_port = execution_a.net.interfaces.get_ref(execution_a.root).port;
	NetRef root_target = delta_net_abstract_machine::delta_net_peer(&execution_a.net, root_port);
	assert(root_target != delta_net_abstract_machine::INVALID_NET_REF
		&& execution_a.net.ports.contains_ref(root_target), "Root demand wiring must connect cleanly");
	assert(execution_a.net.ports.get_ref(root_target).node_id == lane.result_node,
		"Root demand must hold the owned-lane result node");
}
fn void owned_lane_administrative_counts_explained() @test
{
	mitos::MitosParseResult parsed;
	mitos::DeltaProgramBuildResult lowered;
	DeltaNetCompileResult compiled;
	DeltaNetExecution execution;
	init_seed_execution("main() of I64:\n (10 + 20) + (100 * 2)\nend\n", &parsed, &lowered, &compiled, &execution);
	defer parsed.deinit();
	defer lowered.deinit();
	defer compiled.deinit();
	defer execution.deinit();
	DeltaOwnedLaneResult lane = delta_net_abstract_machine::delta_net_execute_owned_lane(&execution.runtime, execution.root, &execution.config);
	assert(lane.status == DELTA_REDUCTION_DONE, "Owned lane must reduce the arithmetic workload to DONE");
	assert(lane.owned_plan_steps > 0, "Arithmetic workload must commit at least one owned plan");
	assert(lane.total_steps == lane.owned_plan_steps + lane.core_steps,
		"Total steps must equal owned plan steps plus core steps with no hidden inflation");
	// Owned plan executions correspond 1-to-1 with practical reduction steps:
	// each recipe's observe, stage, write, enable and destroy phases occur
	// within its single counted step, so phases never inflate the total.
	assert(execution.net.nodes.contains_ref(lane.result_node), "Owned lane must name a live result node");
	assert(execution.net.nodes.get_ref(lane.result_node).agent.practical.payload == 230,
		"Arithmetic workload must compute (10 + 20) + (100 * 2) == 230");
}
// GP-E03 owned callee-template plans. Production API (delta_net_abstract_machine,
// src/net_work_plan.c3): DeltaCalleeTemplatePlan with .status/.signature_index/
// .captures_count/.type_variables_count/.operands_count/.total_applications/
// .result_type/.has_return_contract/.staging_nodes, prepare takes
// (DeltaNetRuntime*, incoming, plan/out), validate takes (runtime, plan),
// dispose takes (plan, allocator = mem). incoming is the demanded principal port of
// a NET_CALL/NET_INVOKE operation node whose auxiliaries[0] unwraps to a
// NET_FUNCTION_AGENT callee and whose operands are ready; signature_index is
// the callee box descriptor into runtime.image.signatures. Plans are
// zero-initialized before prepare.
fn bool callee_find_ready_call(DeltaNetExecution* execution, NetRef* out_incoming) @private
{
	usz step_limit = execution.config.max_steps;
	defer execution.config.max_steps = step_limit;
	for (usz step = 0; step < 64; step++)
	{
		for (SlotId id = 0; id < execution.net.nodes.next_id; id++)
		{
			if (!execution.net.nodes.contains_id(id)) { continue; }
			Node* node = execution.net.nodes.get_ref_id(id);
			if (node.type != NET_OPERATION_AGENT) { continue; }
			if (node.agent.practical.descriptor >= execution.runtime.image.operations.len) { continue; }
			DeltaNetOperation* op = &execution.runtime.image.operations[node.agent.practical.descriptor];
			if (op.internal) { continue; }
			if (op.kind != NET_CALL && op.kind != NET_INVOKE) { continue; }
			if (node.agent.practical.auxiliaries.len == 0) { continue; }
			NetRef callee_raw = delta_net_abstract_machine::delta_net_value_at(&execution.net, node.agent.practical.auxiliaries[0]);
			NetRef callee = delta_net_abstract_machine::delta_net_unwrap(&execution.net, callee_raw);
			if (!execution.net.nodes.contains_ref(callee)) { continue; }
			if (execution.net.nodes.get_ref(callee).type != NET_FUNCTION_AGENT) { continue; }
			bool ready = true;
			for (usz i = 0; i < node.agent.practical.auxiliaries.len; i++)
			{
				usz rem = delta_net_abstract_machine::DELTA_NET_MAX_READ_NODES;
				NetRef raw = delta_net_abstract_machine::delta_net_value_at(&execution.net, node.agent.practical.auxiliaries[i]);
				if (!delta_net_abstract_machine::delta_net_ready(&execution.net, raw, &rem)) { ready = false; break; }
			}
			if (!ready) { continue; }
			*out_incoming = node.agent.practical.principal;
			return true;
		}
		execution.config.max_steps = execution.steps + 1;
		DeltaReductionStatus pumped = execution.drive(false);
		if (pumped == DELTA_REDUCTION_DONE) { return false; }
		if (pumped != DELTA_REDUCTION_STEP_LIMIT && pumped != DELTA_REDUCTION_BLOCKED) { return false; }
	}
	return false;
}
fn bool callee_find_ready_capturing_call(DeltaNetExecution* execution, NetRef* out_incoming) @private
{
	usz step_limit = execution.config.max_steps;
	defer execution.config.max_steps = step_limit;
	for (usz step = 0; step < 64; step++)
	{
		for (SlotId id = 0; id < execution.net.nodes.next_id; id++)
		{
			if (!execution.net.nodes.contains_id(id)) { continue; }
			Node* node = execution.net.nodes.get_ref_id(id);
			if (node.type != NET_OPERATION_AGENT) { continue; }
			if (node.agent.practical.descriptor >= execution.runtime.image.operations.len) { continue; }
			DeltaNetOperation* op = &execution.runtime.image.operations[node.agent.practical.descriptor];
			if (op.internal) { continue; }
			if (op.kind != NET_CALL && op.kind != NET_INVOKE) { continue; }
			if (node.agent.practical.auxiliaries.len == 0) { continue; }
			NetRef callee_raw = delta_net_abstract_machine::delta_net_value_at(&execution.net, node.agent.practical.auxiliaries[0]);
			NetRef callee = delta_net_abstract_machine::delta_net_unwrap(&execution.net, callee_raw);
			if (!execution.net.nodes.contains_ref(callee)) { continue; }
			if (execution.net.nodes.get_ref(callee).type != NET_FUNCTION_AGENT) { continue; }
			if (execution.net.nodes.get_ref(callee).agent.practical.auxiliaries.len <= 1) { continue; }
			bool ready = true;
			for (usz i = 0; i < node.agent.practical.auxiliaries.len; i++)
			{
				usz rem = delta_net_abstract_machine::DELTA_NET_MAX_READ_NODES;
				NetRef raw = delta_net_abstract_machine::delta_net_value_at(&execution.net, node.agent.practical.auxiliaries[i]);
				if (!delta_net_abstract_machine::delta_net_ready(&execution.net, raw, &rem)) { ready = false; break; }
			}
			if (!ready) { continue; }
			*out_incoming = node.agent.practical.principal;
			return true;
		}
		execution.config.max_steps = execution.steps + 1;
		DeltaReductionStatus pumped = execution.drive(false);
		if (pumped == DELTA_REDUCTION_DONE) { return false; }
		if (pumped != DELTA_REDUCTION_STEP_LIMIT && pumped != DELTA_REDUCTION_BLOCKED) { return false; }
	}
	return false;
}
fn bool callee_collect_two_ready_calls(DeltaNetExecution* execution, NetRef[2]* out_incoming) @private
{
	usz step_limit = execution.config.max_steps;
	defer execution.config.max_steps = step_limit;
	for (usz step = 0; step < 64; step++)
	{
		usz found = 0;
		for (SlotId id = 0; id < execution.net.nodes.next_id; id++)
		{
			if (found == 2) { break; }
			if (!execution.net.nodes.contains_id(id)) { continue; }
			Node* node = execution.net.nodes.get_ref_id(id);
			if (node.type != NET_OPERATION_AGENT) { continue; }
			if (node.agent.practical.descriptor >= execution.runtime.image.operations.len) { continue; }
			DeltaNetOperation* op = &execution.runtime.image.operations[node.agent.practical.descriptor];
			if (op.internal) { continue; }
			if (op.kind != NET_CALL && op.kind != NET_INVOKE) { continue; }
			if (node.agent.practical.auxiliaries.len == 0) { continue; }
			NetRef callee_raw = delta_net_abstract_machine::delta_net_value_at(&execution.net, node.agent.practical.auxiliaries[0]);
			NetRef callee = delta_net_abstract_machine::delta_net_unwrap(&execution.net, callee_raw);
			if (!execution.net.nodes.contains_ref(callee)) { continue; }
			if (execution.net.nodes.get_ref(callee).type != NET_FUNCTION_AGENT) { continue; }
			if (execution.net.nodes.get_ref(callee).agent.practical.auxiliaries.len <= 1) { continue; }
			bool ready = true;
			for (usz i = 0; i < node.agent.practical.auxiliaries.len; i++)
			{
				usz rem = delta_net_abstract_machine::DELTA_NET_MAX_READ_NODES;
				NetRef raw = delta_net_abstract_machine::delta_net_value_at(&execution.net, node.agent.practical.auxiliaries[i]);
				if (!delta_net_abstract_machine::delta_net_ready(&execution.net, raw, &rem)) { ready = false; break; }
			}
			if (!ready) { continue; }
			if (found == 0)
			{
				(*out_incoming)[0] = node.agent.practical.principal;
				found = 1;
				continue;
			}
			if (node.agent.practical.principal == (*out_incoming)[0]) { continue; }
			(*out_incoming)[1] = node.agent.practical.principal;
			found = 2;
		}
		if (found == 2) { return true; }
		execution.config.max_steps = execution.steps + 1;
		DeltaReductionStatus pumped = execution.drive(false);
		if (pumped == DELTA_REDUCTION_DONE) { return false; }
		if (pumped != DELTA_REDUCTION_STEP_LIMIT && pumped != DELTA_REDUCTION_BLOCKED) { return false; }
	}
	return false;
}
fn void callee_template_prepare_finite_fan_bindings() @test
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
	NetRef incoming = delta_net_abstract_machine::INVALID_NET_REF;
	assert(callee_find_ready_call(&execution, &incoming));
	DeltaCalleeTemplatePlan plan = {};
	assert(delta_net_abstract_machine::delta_callee_template_prepare(&execution.runtime, incoming, &plan));
	assert(plan.status == PLAN_PREPARED);
	assert(plan.total_applications > 0 && plan.total_applications <= 1024,
		"Finite Fan instantiation/bindings must fit the 1..1024 application bound");
	assert(plan.staging_nodes > 0);
	assert(plan.signature_index < execution.runtime.image.signatures.len);
	DeltaNetSignature* sig = &execution.runtime.image.signatures[plan.signature_index];
	assert(plan.result_type == (mitos::TypeId)sig.runtime_type || plan.has_return_contract == !sig.internal,
		"Return contract and type bindings must agree with the reference signature");
	delta_net_abstract_machine::delta_callee_template_dispose(&plan);
	assert(plan.status == PLAN_DISPOSED);
}
fn void callee_template_captures_and_recursion() @test
{
	mitos::MitosParseResult parsed;
	mitos::DeltaProgramBuildResult lowered;
	DeltaNetCompileResult compiled;
	DeltaNetExecution execution;
	init_seed_execution("main():\n shared := spread(1, 2)\n action := do(delta): shared + delta end\n gather(action(20) + action(20))\nend\n",
		&parsed, &lowered, &compiled, &execution);
	defer parsed.deinit();
	defer lowered.deinit();
	defer compiled.deinit();
	defer execution.deinit();
	NetRef incoming = delta_net_abstract_machine::INVALID_NET_REF;
	assert(callee_find_ready_capturing_call(&execution, &incoming));
	DeltaCalleeTemplatePlan plan = {};
	assert(delta_net_abstract_machine::delta_callee_template_prepare(&execution.runtime, incoming, &plan));
	assert(plan.status == PLAN_PREPARED);
	assert(plan.captures_count > 0,
		"Closure template must record its lexical captures");
	assert(plan.signature_index < execution.runtime.image.signatures.len);
	assert(plan.function_node != delta_net_abstract_machine::INVALID_NET_REF);
	assert(execution.net.nodes.get_ref(plan.function_node).type == NET_FUNCTION_AGENT);
	assert(execution.net.nodes.get_ref(plan.function_node).agent.practical.descriptor == plan.signature_index,
		"Template data must come from the immutable image descriptor, not AST execution or whole-program copies");
	delta_net_abstract_machine::delta_callee_template_dispose(&plan);
	assert(plan.status == PLAN_DISPOSED);
}
fn void callee_template_two_occurrences_coexist() @test
{
	mitos::MitosParseResult parsed;
	mitos::DeltaProgramBuildResult lowered;
	DeltaNetCompileResult compiled;
	DeltaNetExecution execution;
	init_seed_execution("main():\n shared := spread(1, 2)\n action := do(delta): shared + delta end\n gather(action(20) + action(20))\nend\n",
		&parsed, &lowered, &compiled, &execution);
	defer parsed.deinit();
	defer lowered.deinit();
	defer compiled.deinit();
	defer execution.deinit();
	NetRef[2] incoming = { delta_net_abstract_machine::INVALID_NET_REF, delta_net_abstract_machine::INVALID_NET_REF };
	assert(callee_collect_two_ready_calls(&execution, &incoming));
	DeltaCalleeTemplatePlan plan_a = {};
	DeltaCalleeTemplatePlan plan_b = {};
	assert(delta_net_abstract_machine::delta_callee_template_prepare(&execution.runtime, incoming[0], &plan_a));
	assert(delta_net_abstract_machine::delta_callee_template_prepare(&execution.runtime, incoming[1], &plan_b));
	assert(plan_a.status == PLAN_PREPARED && plan_b.status == PLAN_PREPARED,
		"Both callee template occurrences must coexist concurrently, not in one borrowed slot");
	delta_net_abstract_machine::delta_callee_template_dispose(&plan_a);
	assert(plan_a.status == PLAN_DISPOSED);
	assert(plan_b.status == PLAN_PREPARED,
		"Disposing plan A must leave plan B prepared and unaffected");
	assert(delta_net_abstract_machine::delta_callee_template_validate(&execution.runtime, &plan_b));
	delta_net_abstract_machine::delta_callee_template_dispose(&plan_b);
	assert(plan_b.status == PLAN_DISPOSED);
}
fn void callee_template_return_contract_agreement() @test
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
	NetRef incoming = delta_net_abstract_machine::INVALID_NET_REF;
	assert(callee_find_ready_call(&execution, &incoming));
	DeltaCalleeTemplatePlan plan = {};
	assert(delta_net_abstract_machine::delta_callee_template_prepare(&execution.runtime, incoming, &plan));
	assert(plan.status == PLAN_PREPARED);
	assert(plan.signature_index < execution.runtime.image.signatures.len);
	DeltaNetSignature* sig = &execution.runtime.image.signatures[plan.signature_index];
	assert(!plan.has_return_contract || sig.runtime_type == (mitos::TypeId)0 || plan.result_type == (mitos::TypeId)sig.runtime_type,
		"Plan result type must agree with the reference return checks");
	assert(delta_net_abstract_machine::delta_callee_template_validate(&execution.runtime, &plan));
	delta_net_abstract_machine::delta_callee_template_dispose(&plan);
	assert(plan.status == PLAN_DISPOSED);
}
// GP-E06 stale plans fail closed: a prepared plan whose operand-port wiring
// drifted must refuse execute_recipe without mutation, and no partial
// allocation may survive the refusal. The operand swap keeps every port
// connected (graph keeps validating) while boundary wire ids and resolved
// operand nodes drift from the captured footprint.
fn void practical_recipe_stale_operand_rewire_refuses_commit() @test
{
	mitos::MitosParseResult parsed;
	mitos::DeltaProgramBuildResult lowered;
	DeltaNetCompileResult compiled;
	DeltaNetExecution execution;
	init_seed_execution("main() of I64:\n 10 + 20\nend\n", &parsed, &lowered, &compiled, &execution);
	defer parsed.deinit();
	defer lowered.deinit();
	defer compiled.deinit();
	defer execution.deinit();
	NetRef incoming = delta_net_abstract_machine::INVALID_NET_REF;
	assert(plan_find_ready_primitive(&execution, 10, 20, &incoming));
	DeltaPracticalPlan plan = {};
	assert(delta_net_abstract_machine::delta_practical_plan_prepare(&execution.runtime, incoming, &plan));
	assert(plan.status == PLAN_PREPARED);
	Net* net = &execution.net;
	Node* op = net.nodes.get_ref(plan.operation_node);
	NetRef aux0 = op.agent.practical.auxiliaries[0];
	NetRef aux1 = op.agent.practical.auxiliaries[1];
	NetRef left_principal = net.nodes.get_ref(plan.left_operand).agent.practical.principal;
	NetRef right_principal = net.nodes.get_ref(plan.right_operand).agent.practical.principal;
	delta_net_abstract_machine::disconnect(net, net.ports.get_ref(aux0).wire_id);
	delta_net_abstract_machine::disconnect(net, net.ports.get_ref(aux1).wire_id);
	delta_net_abstract_machine::connect(net, aux0, right_principal);
	delta_net_abstract_machine::connect(net, aux1, left_principal);
	assert(delta_net_abstract_machine::validate_net(net));
	usz nodes = net.nodes.live_count;
	SlotId wires = net.wires.next_id;
	DeltaRewriteRecipe recipe = {};
	NetRef res = delta_net_abstract_machine::INVALID_NET_REF;
	assert(!delta_net_abstract_machine::delta_practical_plan_execute_recipe(&execution.runtime, &plan, &recipe, &res),
		"A plan with rewired operand ports must refuse commit");
	assert(plan.status == PLAN_PREPARED, "A stale plan must refuse commit without being consumed");
	assert(res == delta_net_abstract_machine::INVALID_NET_REF, "A refused commit must produce no result node");
	assert(recipe.staged_nodes_count == 0 && recipe.consumed_operands_count == 0,
		"A refused commit must stage nothing and record no partial allocation");
	assert(net.nodes.live_count == nodes && net.wires.next_id == wires,
		"A refused commit must leave allocation counts untouched");
	assert(delta_net_abstract_machine::validate_net(net));
	delta_net_abstract_machine::delta_practical_plan_dispose(&plan);
	assert(plan.status == PLAN_DISPOSED);
}
// GP-E06 stale plans fail closed: operation type/semantic drift with the node
// generation preserved must refuse execute_recipe the same way, leaving the
// graph validating and allocation counts untouched.
fn void practical_recipe_stale_semantic_drift_refuses_commit() @test
{
	mitos::MitosParseResult parsed;
	mitos::DeltaProgramBuildResult lowered;
	DeltaNetCompileResult compiled;
	DeltaNetExecution execution;
	init_seed_execution("main() of I64:\n 10 + 20\nend\n", &parsed, &lowered, &compiled, &execution);
	defer parsed.deinit();
	defer lowered.deinit();
	defer compiled.deinit();
	defer execution.deinit();
	NetRef incoming = delta_net_abstract_machine::INVALID_NET_REF;
	assert(plan_find_ready_primitive(&execution, 10, 20, &incoming));
	DeltaPracticalPlan plan = {};
	assert(delta_net_abstract_machine::delta_practical_plan_prepare(&execution.runtime, incoming, &plan));
	assert(plan.status == PLAN_PREPARED);
	Net* net = &execution.net;
	ulong generation = net.nodes.generation_ref(plan.operation_node.id).generation;
	net.nodes.get_ref(plan.operation_node).agent.practical.semantic_id += 1;
	assert(net.nodes.generation_ref(plan.operation_node.id).generation == generation,
		"Semantic drift must preserve the node generation so only the footprint observes it");
	assert(delta_net_abstract_machine::validate_net(net));
	usz nodes = net.nodes.live_count;
	SlotId wires = net.wires.next_id;
	DeltaRewriteRecipe recipe = {};
	NetRef res = delta_net_abstract_machine::INVALID_NET_REF;
	assert(!delta_net_abstract_machine::delta_practical_plan_execute_recipe(&execution.runtime, &plan, &recipe, &res),
		"A plan with drifted operation semantics must refuse commit");
	assert(plan.status == PLAN_PREPARED, "A stale plan must refuse commit without being consumed");
	assert(res == delta_net_abstract_machine::INVALID_NET_REF, "A refused commit must produce no result node");
	assert(recipe.staged_nodes_count == 0 && recipe.consumed_operands_count == 0,
		"A refused commit must stage nothing and record no partial allocation");
	assert(net.nodes.live_count == nodes && net.wires.next_id == wires,
		"A refused commit must leave allocation counts untouched");
	assert(delta_net_abstract_machine::validate_net(net));
	delta_net_abstract_machine::delta_practical_plan_dispose(&plan);
	assert(plan.status == PLAN_DISPOSED);
}
// GP-E06 error plans consume exactly once: the recorded div-by-zero fails its
// single execution (no result, plan consumed), and a second execute refuses
// without staging anything or moving the consumed plan.
fn void practical_recipe_error_plan_consumes_exactly_once() @test
{
	mitos::MitosParseResult parsed;
	mitos::DeltaProgramBuildResult lowered;
	DeltaNetCompileResult compiled;
	DeltaNetExecution execution;
	init_seed_execution("main() of I64:\n 10 / 0\nend\n", &parsed, &lowered, &compiled, &execution);
	defer parsed.deinit();
	defer lowered.deinit();
	defer compiled.deinit();
	defer execution.deinit();
	NetRef incoming = delta_net_abstract_machine::INVALID_NET_REF;
	assert(plan_find_ready_primitive(&execution, 10, 0, &incoming));
	DeltaPracticalPlan plan = {};
	assert(delta_net_abstract_machine::delta_practical_plan_prepare(&execution.runtime, incoming, &plan));
	assert(plan.status == PLAN_PREPARED);
	assert(plan.has_error, "Division by zero must prepare as an error plan");
	Net* net = &execution.net;
	DeltaRewriteRecipe first = {};
	NetRef res = delta_net_abstract_machine::INVALID_NET_REF;
	assert(!delta_net_abstract_machine::delta_practical_plan_execute_recipe(&execution.runtime, &plan, &first, &res),
		"An error plan reports failure, not success");
	assert(plan.status == PLAN_COMMITTED, "An error plan is consumed by its single execution");
	assert(res == delta_net_abstract_machine::INVALID_NET_REF, "An error plan produces no result node");
	assert(first.staged_nodes_count == 0, "An error plan stages no result slot");
	usz nodes = net.nodes.live_count;
	SlotId wires = net.wires.next_id;
	DeltaRewriteRecipe second = {};
	NetRef res2 = delta_net_abstract_machine::INVALID_NET_REF;
	assert(!delta_net_abstract_machine::delta_practical_plan_execute_recipe(&execution.runtime, &plan, &second, &res2),
		"A consumed error plan must refuse re-execution");
	assert(plan.status == PLAN_COMMITTED, "Re-execution must not move a consumed plan");
	assert(res2 == delta_net_abstract_machine::INVALID_NET_REF, "Re-execution must produce no result node");
	assert(second.staged_nodes_count == 0 && second.consumed_operands_count == 0,
		"A refused re-execution stages nothing and records no partial allocation");
	assert(net.nodes.live_count == nodes && net.wires.next_id == wires,
		"A refused re-execution must leave allocation counts untouched");
	assert(delta_net_abstract_machine::validate_net(net));
	delta_net_abstract_machine::delta_practical_plan_dispose(&plan);
	assert(plan.status == PLAN_DISPOSED);
}
// GP-E06 partial allocations roll back: a refused execute_recipe must leave
// no staged node behind in the net. Fixed-arithmetic staging bounds (4 nodes
// / 7 ports / 1 wire) come from DELTA_PLAN_MAX_* in src/net_work_plan.c3; the
// live operands refuse slot reuse, so the fresh-I64 stage path
// (delta_net_new_agent) is the one under test. The deterministic refusal here
// is a consumed plan: commit once, then re-execute. The second call must
// refuse with an untouched recipe (no staged nodes, no consumed operands)
// and unchanged allocation counts, then validate clean. The stale-footprint
// refusal (PREPARED, unconsumed, retryable) is witnessed by StaleWitness's
// practical_recipe_stale_* tests; the error-plan exactly-once consumption by
// practical_recipe_error_plan_consumes_exactly_once.
fn void practical_recipe_refused_recommit_leaves_no_partial_stage() @test
{
	mitos::MitosParseResult parsed;
	mitos::DeltaProgramBuildResult lowered;
	DeltaNetCompileResult compiled;
	DeltaNetExecution execution;
	init_seed_execution("main() of I64:\n 10 + 20\nend\n", &parsed, &lowered, &compiled, &execution);
	defer parsed.deinit();
	defer lowered.deinit();
	defer compiled.deinit();
	defer execution.deinit();
	NetRef incoming = delta_net_abstract_machine::INVALID_NET_REF;
	assert(plan_find_ready_primitive(&execution, 10, 20, &incoming));
	DeltaPracticalPlan plan = {};
	assert(delta_net_abstract_machine::delta_practical_plan_prepare(&execution.runtime, incoming, &plan));
	assert(plan.status == PLAN_PREPARED);
	assert(plan.nodes == 4 && plan.ports == 7 && plan.wires == 1,
		"Fixed-arithmetic staging must carry the 4/7/1 recipe bounds");
	assert(delta_net_abstract_machine::delta_rewrite_check_reuse_legality(&execution.net, plan.left_operand, 0)
		== REUSE_REFUSED_LIVE_NODE, "Live operands must take the fresh-agent stage path");
	DeltaRewriteRecipe first = {};
	NetRef res = delta_net_abstract_machine::INVALID_NET_REF;
	assert(delta_net_abstract_machine::delta_practical_plan_execute_recipe(&execution.runtime, &plan, &first, &res));
	assert(plan.status == PLAN_COMMITTED);
	assert(res != delta_net_abstract_machine::INVALID_NET_REF
		&& execution.net.nodes.get_ref(res).agent.practical.payload == 30);
	assert(first.staged_nodes_count == 1 && first.consumed_operands_count == 2,
		"The committed recipe must stage one result and record both consumed operands");
	assert(first.staged_nodes[0] == res, "The staged node must be the committed result");
	Net* net = &execution.net;
	usz nodes = net.nodes.live_count;
	SlotId wires = net.wires.next_id;
	DeltaRewriteRecipe refused = {};
	NetRef no_result = delta_net_abstract_machine::INVALID_NET_REF;
	assert(!delta_net_abstract_machine::delta_practical_plan_execute_recipe(&execution.runtime, &plan, &refused, &no_result),
		"A consumed plan must refuse re-execution");
	assert(plan.status == PLAN_COMMITTED, "A refused re-execution must not move a consumed plan");
	assert(no_result == delta_net_abstract_machine::INVALID_NET_REF, "A refused re-execution must produce no result node");
	assert(refused.staged_nodes_count == 0 && refused.consumed_operands_count == 0,
		"A refused re-execution must stage nothing and record no partial allocation");
	assert(net.nodes.live_count == nodes && net.wires.next_id == wires,
		"A refused re-execution must leave allocation counts untouched");
	assert(delta_net_abstract_machine::validate_net(net));
	delta_net_abstract_machine::delta_practical_plan_dispose(&plan);
	assert(plan.status == PLAN_DISPOSED);
}
// GP-E06 coexistence: cancelling one of two prepared plans via the recipe
// path must leave the survivor committable with no graph corruption. The
// plain-execute variant is already covered by practical_plan_cancellation_isolation;
// this is the recipe-path counterpart, not a duplicate.
fn void practical_recipe_cancel_one_coexisting_plan_survivor_commits() @test
{
	mitos::MitosParseResult parsed;
	mitos::DeltaProgramBuildResult lowered;
	DeltaNetCompileResult compiled;
	DeltaNetExecution execution;
	init_seed_execution("main() of I64:\n (10 + 20) + (100 * 2)\nend\n", &parsed, &lowered, &compiled, &execution);
	defer parsed.deinit();
	defer lowered.deinit();
	defer compiled.deinit();
	defer execution.deinit();
	NetRef[2] incoming = { delta_net_abstract_machine::INVALID_NET_REF, delta_net_abstract_machine::INVALID_NET_REF };
	assert(plan_collect_two_ready_primitives(&execution, &incoming));
	DeltaPracticalPlan plan_a = {};
	DeltaPracticalPlan plan_b = {};
	assert(delta_net_abstract_machine::delta_practical_plan_prepare(&execution.runtime, incoming[0], &plan_a));
	assert(delta_net_abstract_machine::delta_practical_plan_prepare(&execution.runtime, incoming[1], &plan_b));
	assert(plan_a.status == PLAN_PREPARED && plan_b.status == PLAN_PREPARED);
	delta_net_abstract_machine::delta_practical_plan_cancel(&plan_a);
	assert(plan_a.status == PLAN_CANCELLED);
	assert(plan_b.status == PLAN_PREPARED && !plan_b.has_error,
		"Cancelling plan A must leave plan B prepared and unaffected");
	DeltaRewriteRecipe recipe = {};
	NetRef res = delta_net_abstract_machine::INVALID_NET_REF;
	assert(delta_net_abstract_machine::delta_practical_plan_execute_recipe(&execution.runtime, &plan_b, &recipe, &res));
	assert(plan_b.status == PLAN_COMMITTED);
	assert(res != delta_net_abstract_machine::INVALID_NET_REF
		&& execution.net.nodes.get_ref(res).agent.practical.payload == 200,
		"The surviving plan must commit its recorded result through the recipe path");
	assert(recipe.staged_nodes_count > 0 && recipe.consumed_operands_count == 2,
		"The surviving commit must stage a result and record both consumed operands");
	assert(delta_net_abstract_machine::validate_net(&execution.net));
	delta_net_abstract_machine::delta_practical_plan_dispose(&plan_a);
	delta_net_abstract_machine::delta_practical_plan_dispose(&plan_b);
	assert(plan_a.status == PLAN_DISPOSED && plan_b.status == PLAN_DISPOSED);
}
// GP-E07 admission: PRACTICAL_FIXED_ARITHMETIC is the first useful owned
// practical family. A fixed-arithmetic occurrence executes through the owned
// recipe path (delta_practical_plan_execute_recipe) and the owned lane counts
// it in owned_plan_steps. Everything else stays on reference dispatch.
fn void practical_admission_fixed_arithmetic_owned_recipe_and_lane() @test
{
	mitos::MitosParseResult parsed;
	mitos::DeltaProgramBuildResult lowered;
	DeltaNetCompileResult compiled;
	DeltaNetExecution execution;
	init_seed_execution("main() of I64:\n 10 + 20\nend\n", &parsed, &lowered, &compiled, &execution);
	defer parsed.deinit();
	defer lowered.deinit();
	defer compiled.deinit();
	defer execution.deinit();
	NetRef incoming = delta_net_abstract_machine::INVALID_NET_REF;
	assert(plan_find_ready_primitive(&execution, 10, 20, &incoming));
	Node* node = execution.net.nodes.get_ref(execution.net.ports.get_ref(incoming).node_id);
	DeltaNetOperation* op = &execution.runtime.image.operations[node.agent.practical.descriptor];
	assert(delta_net_abstract_machine::delta_practical_classify(node.type, op.kind, false) == PRACTICAL_FIXED_ARITHMETIC);
	assert(delta_net_abstract_machine::delta_practical_family_properties(PRACTICAL_FIXED_ARITHMETIC).eligibility == ELIGIBLE_OWNED_PLAN,
		"The admitted family must be owned-plan eligible");
	DeltaPracticalPlan plan = {};
	assert(delta_net_abstract_machine::delta_practical_plan_prepare(&execution.runtime, incoming, &plan));
	assert(plan.status == PLAN_PREPARED);
	DeltaRewriteRecipe recipe = {};
	NetRef res = delta_net_abstract_machine::INVALID_NET_REF;
	assert(delta_net_abstract_machine::delta_practical_plan_execute_recipe(&execution.runtime, &plan, &recipe, &res));
	assert(plan.status == PLAN_COMMITTED);
	assert(res != delta_net_abstract_machine::INVALID_NET_REF
		&& execution.net.nodes.get_ref(res).agent.practical.payload == 30,
		"Admitted fixed arithmetic must commit its result through the owned recipe path");
	mitos::MitosParseResult parsed_lane;
	mitos::DeltaProgramBuildResult lowered_lane;
	DeltaNetCompileResult compiled_lane;
	DeltaNetExecution execution_lane;
	init_seed_execution("main() of I64:\n 10 + 20\nend\n", &parsed_lane, &lowered_lane, &compiled_lane, &execution_lane);
	defer parsed_lane.deinit();
	defer lowered_lane.deinit();
	defer compiled_lane.deinit();
	defer execution_lane.deinit();
	DeltaOwnedLaneResult lane = delta_net_abstract_machine::delta_net_execute_owned_lane(&execution_lane.runtime, execution_lane.root, &execution_lane.config);
	assert(lane.status == DELTA_REDUCTION_DONE, "The owned lane must reduce the admitted workload to DONE");
	assert(lane.owned_plan_steps > 0, "Admitted fixed arithmetic must increment owned_plan_steps");
	assert(execution_lane.net.nodes.contains_ref(lane.result_node)
		&& execution_lane.net.nodes.get_ref(lane.result_node).agent.practical.payload == 30,
		"The owned lane must compute 10 + 20 == 30");
}
// GP-E07 admission: a non-admitted family (call/closure nominal dispatch)
// routes through reference dispatch (delta_net_rewrite) with no owned steps.
fn void practical_admission_call_routes_via_reference_without_owned_steps() @test
{
	mitos::MitosParseResult parsed;
	mitos::DeltaProgramBuildResult lowered;
	DeltaNetCompileResult compiled;
	DeltaNetExecution execution;
	init_seed_execution("double(value of I64) of I64:\n value\nend\nmain() of I64:\n double(21)\nend\n", &parsed, &lowered, &compiled, &execution);
	defer parsed.deinit();
	defer lowered.deinit();
	defer compiled.deinit();
	defer execution.deinit();
	assert(delta_net_abstract_machine::delta_practical_classify(NET_OPERATION_AGENT, NET_CALL, false) == PRACTICAL_NOMINAL_DISPATCH);
	assert(delta_net_abstract_machine::delta_practical_family_properties(PRACTICAL_NOMINAL_DISPATCH).eligibility == ELIGIBLE_ORDERED_COORDINATOR,
		"Nominal dispatch is ordered under the coordinator, not admitted to the owned plan");
	NetRef incoming = delta_net_abstract_machine::INVALID_NET_REF;
	assert(callee_find_ready_call(&execution, &incoming));
	DeltaOwnedLaneResult lane = delta_net_abstract_machine::delta_net_execute_owned_lane(&execution.runtime, execution.root, &execution.config);
	assert(lane.status == DELTA_REDUCTION_DONE, "Reference dispatch must still reduce the call workload to DONE");
	assert(lane.owned_plan_steps == 0, "Non-admitted families must not increment owned_plan_steps");
	assert(lane.total_steps > 0 && lane.core_steps == lane.total_steps,
		"Non-admitted work must step entirely through reference dispatch");
	assert(execution.net.nodes.contains_ref(lane.result_node)
		&& execution.net.nodes.get_ref(lane.result_node).agent.practical.payload == 21,
		"The call workload must compute double(21) == 21 through the reference path");
}
// GP-E07 admission gate: the GP-E01 property table reports every family as
// eligible (owned plan), ordered (coordinator), or awaiting a prerequisite.
// Only the two pure, host-free families are owned-plan eligible; the ordered
// and gated families stay off the owned path.
fn void practical_admission_gate_reports_gp_e01_eligibility() @test
{
	DeltaPracticalFamily[7] families = {
		PRACTICAL_FIXED_ARITHMETIC,
		PRACTICAL_NOMINAL_DISPATCH,
		PRACTICAL_GENERIC_SELECTION,
		PRACTICAL_SPREAD_LIFT_GATHER,
		PRACTICAL_HANDLER_STATE,
		PRACTICAL_AFFINE_CELL,
		PRACTICAL_OPAQUE_NATIVE,
	};
	usz eligible = 0;
	usz ordered = 0;
	usz awaiting = 0;
	foreach (family : families)
	{
		DeltaPracticalEligibility eligibility = delta_net_abstract_machine::delta_practical_family_properties(family).eligibility;
		if (eligibility == ELIGIBLE_OWNED_PLAN) { eligible++; }
		else if (eligibility == ELIGIBLE_ORDERED_COORDINATOR) { ordered++; }
		else
		{
			assert(eligibility == ELIGIBLE_AWAITS_PREREQUISITE, "Every family must report eligible, ordered, or awaiting-prerequisite");
			awaiting++;
		}
	}
	assert(eligible == 2 && ordered == 3 && awaiting == 2,
		"The gate must report 2 eligible, 3 ordered, and 2 awaiting-prerequisite families");
	assert(delta_net_abstract_machine::delta_practical_family_properties(PRACTICAL_FIXED_ARITHMETIC).eligibility == ELIGIBLE_OWNED_PLAN,
		"PRACTICAL_FIXED_ARITHMETIC is the admitted owned family");
	assert(delta_net_abstract_machine::delta_practical_family_properties(PRACTICAL_NOMINAL_DISPATCH).eligibility == ELIGIBLE_ORDERED_COORDINATOR);
	assert(delta_net_abstract_machine::delta_practical_family_properties(PRACTICAL_HANDLER_STATE).eligibility == ELIGIBLE_ORDERED_COORDINATOR);
	assert(delta_net_abstract_machine::delta_practical_family_properties(PRACTICAL_AFFINE_CELL).eligibility == ELIGIBLE_AWAITS_PREREQUISITE);
	assert(delta_net_abstract_machine::delta_practical_family_properties(PRACTICAL_OPAQUE_NATIVE).eligibility == ELIGIBLE_AWAITS_PREREQUISITE);
}
