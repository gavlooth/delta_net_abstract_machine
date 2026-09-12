module delta_net_abstract_machine;

fn NetRef traversal_contract_chain(Net* net, usz depth, long tail)
{
	NetRef value = new_practical_agent(net, I64_AGENT, 0, 0, (uint)mitos::TYPE_ID_I64, tail);
	for (usz i = 0; i < depth; i++)
	{
		NetRef parent = new_practical_agent(net, ARRAY_AGENT, 1);
		PracticalAgent* p = &net.nodes.get_ref(parent).agent.practical;
		connect(net, p.auxiliaries[0], delta_net_principal(net, value));
		value = parent;
	}
	return value;
}

fn void traversal_depth_case(Net* net, DeltaNetRuntime* runtime, usz depth)
{
	NetRef left = traversal_contract_chain(net, depth, 1);
	NetRef right = traversal_contract_chain(net, depth, 2);
	assert(delta_net_ready(runtime, left) == DELTA_NET_READY);
	assert(delta_net_ready(runtime, right) == DELTA_NET_READY);
	assert(delta_net_preparable_value(runtime, left));
	assert(!delta_net_equal(runtime, left, right));
	assert(!runtime.failed);
}

fn void traversal_readiness_and_equality_cross_old_depth_boundary() @test
{
	Net net;
	net.init();
	defer net.free();
	DeltaNetRuntime runtime = { .allocator = mem, .net = &net };
	traversal_depth_case(&net, &runtime, 511);
	traversal_depth_case(&net, &runtime, 512);
	traversal_depth_case(&net, &runtime, 768);
}

fn void traversal_readiness_resource_exhaustion_is_explicit_and_non_mutating() @test
{
	Net net;
	net.init();
	defer net.free();
	DeltaNetRuntime runtime = { .allocator = mem, .net = &net };
	NetRef value = traversal_contract_chain(&net, 8, 1);
	NetRef scalar = traversal_contract_chain(&net, 0, 1);
	usz nodes_before = net.nodes.live_count;
	usz ports_before = net.ports.live_count;
	runtime.allocator = null;
	assert(delta_net_ready(&runtime, scalar) == DELTA_NET_READY);
	assert(delta_net_ready(&runtime, value) == DELTA_NET_RESOURCE_EXHAUSTED);
	assert(net.nodes.live_count == nodes_before && net.ports.live_count == ports_before);
	runtime.allocator = mem;
	assert(delta_net_ready(&runtime, value) == DELTA_NET_READY);
}
