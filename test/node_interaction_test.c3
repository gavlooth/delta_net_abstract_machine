module delta_net_abstract_machine::node_interaction_test;

import delta_net_abstract_machine;
import delta_net_abstract_machine::mitos;
import delta_net_abstract_machine::mitos_storage;
import std::atomic::types;
import std::thread;

fn Polarity opposite(Polarity polarity)
{
	return polarity == PARENT ? CHILD : PARENT;
}

fn void connect(Net* net, NetRef first, NetRef second)
{
	NetRef wire = net.wires.push({ .a = first, .b = second });
	net.ports.get_ref(first).wire_id = wire;
	net.ports.get_ref(second).wire_id = wire;
}

fn NetRef add_external_port(Net* net, Polarity polarity = PARENT)
{
	// Final nets require every live port to have exactly one graph owner.
	// A dormant eraser is a neutral, fully owned boundary for interaction tests.
	NetRef boundary = delta_net_abstract_machine::new_eraser(net, polarity);
	return net.nodes.get_ref(boundary).agent.eraser.principal;
}
fn LayoutHandle register_shared_layout(
	Net* net,
	mitos::TypeId type_id,
	String name,
	mitos::TypeId element_type = mitos::TYPE_ID_I64,
	usz alignment = 8
)
{
	ModuleKey owner = mitos::core_module_key(mem);
	defer owner.deinit(mem);
	LayoutDescriptor descriptor = {
		.kind = LAYOUT_SEQUENCE,
		.copy_policy = COPY_SHARED_IMMUTABLE,
		.sized = false,
		.alignment = alignment,
		.element_type = element_type,
		.stable_key = mitos::symbol_key(
			&owner, SYMBOL_TYPE, name, 0, "", mem
		),
	};
	defer descriptor.deinit(mem);
	LayoutHandleResult registered =
		mitos_storage::register_layout(&net.storage, type_id, &descriptor);
	assert(registered.error == STORAGE_OK);
	return registered.handle;
}

fn StorageHandle allocate_shared_storage(
	Net* net,
	LayoutHandle layout,
	char[] bytes,
	usz stride
)
{
	StorageHandleResult allocated = mitos_storage::allocate_shared_bytes(
		&net.storage, layout, bytes, stride, stride, stride
	);
	assert(allocated.error == STORAGE_OK);
	return allocated.handle;
}

fn bool wire_connects(Net* net, NetRef wire_id, NetRef first, NetRef second)
{
	if (!net.wires.contains_ref(wire_id)) return false;
	Wire* wire = net.wires.get_ref(wire_id);
	return (wire.a == first && wire.b == second)
		|| (wire.a == second && wire.b == first);
}

fn void assert_port_preserved(Net* net, NetRef reference, Port expected)
{
	assert(net.ports.contains_ref(reference));
	Port* current = net.ports.get_ref(reference);
	assert(current.node_id == expected.node_id);
	assert(current.wire_id == expected.wire_id);
	assert(current.slot.type == expected.slot.type);
	assert(current.slot.properties.has_value
		== expected.slot.properties.has_value);
	if (expected.slot.properties.has_value)
	{
		assert(current.slot.properties.value.position
			== expected.slot.properties.value.position);
		assert(current.slot.properties.value.delta_level
			== expected.slot.properties.value.delta_level);
	}
	assert(current.polarity == expected.polarity);
}

fn void assert_wire_preserved(Net* net, NetRef reference, Wire expected)
{
	assert(net.wires.contains_ref(reference));
	Wire* current = net.wires.get_ref(reference);
	assert(current.a == expected.a);
	assert(current.b == expected.b);
}

fn void assert_practical_preserved(
	Net* net,
	NetRef reference,
	AgentType expected_type,
	PracticalAgent expected
)
{
	assert(net.nodes.contains_ref(reference));
	Node* node = net.nodes.get_ref(reference);
	assert(node.type == expected_type);
	PracticalAgent* current = &node.agent.practical;
	assert(current.principal == expected.principal);
	assert(current.auxiliaries.ptr == expected.auxiliaries.ptr);
	assert(current.auxiliaries.len == expected.auxiliaries.len);
	assert(current.semantic_id == expected.semantic_id);
	assert(current.type_id == expected.type_id);
	assert(current.payload == expected.payload);
	assert(current.text == expected.text);
	assert(current.owns_text == expected.owns_text);
	assert(current.storage == expected.storage);
	assert(current.storage_policy == expected.storage_policy);
	assert(current.storage_count == expected.storage_count);
	assert(current.storage_stride == expected.storage_stride);
	assert(current.occurrence_order == expected.occurrence_order);
	assert(current.descriptor == expected.descriptor);
	assert(current.source_order == expected.source_order);
	assert(current.effect_epoch == expected.effect_epoch);
}

fn void set_auxiliary_delta(Net* net, NetRef auxiliary, long delta)
{
	Port* port = net.ports.get_ref(auxiliary);
	usz position = port.slot.properties.has_value
		? port.slot.properties.value.position : 0;
	port.slot.properties = {
		.value = { .position = position, .delta_level = delta },
		.has_value = true
	};
}

fn void assert_split_fan(Net* net, NetRef former_auxiliary,
	NetRef left_copy_auxiliary, NetRef right_copy_auxiliary)
{
	Node* fan = net.nodes.get_ref(net.ports.get_ref(former_auxiliary).node_id);
	assert(net.ports.get_ref(former_auxiliary).slot.type == PRINCIPAL);
	assert(fan.type == FAN);
	assert(wire_connects(net, net.ports.get_ref(fan.agent.fan.left).wire_id,
		fan.agent.fan.left, left_copy_auxiliary));
	assert(wire_connects(net, net.ports.get_ref(fan.agent.fan.right).wire_id,
		fan.agent.fan.right, right_copy_auxiliary));
	assert(net.ports.get_ref(left_copy_auxiliary).wire_id
		== net.ports.get_ref(fan.agent.fan.left).wire_id);
	assert(net.ports.get_ref(right_copy_auxiliary).wire_id
		== net.ports.get_ref(fan.agent.fan.right).wire_id);
}

fn void assert_replicated_auxiliary_metadata(Net* net,
	NetRef former_auxiliary, PortSlot expected, NetRef left_auxiliary,
	NetRef right_auxiliary)
{
	PortSlot left_slot = net.ports.get_ref(left_auxiliary).slot;
	PortSlot right_slot = net.ports.get_ref(right_auxiliary).slot;
	assert(left_slot.properties.has_value && right_slot.properties.has_value);
	assert(left_slot.properties.value.position == expected.properties.value.position);
	assert(right_slot.properties.value.position == expected.properties.value.position);
	assert(left_slot.properties.value.delta_level
		== expected.properties.value.delta_level);
	assert(right_slot.properties.value.delta_level
		== expected.properties.value.delta_level);

	// The original auxiliary is now a fan principal, so its metadata must have
	// followed the replicated auxiliary role rather than remaining on this port.
	PortSlot former_auxiliary_slot = net.ports.get_ref(former_auxiliary).slot;
	assert(former_auxiliary_slot.type == PRINCIPAL);
	assert(!former_auxiliary_slot.properties.has_value);
}

fn void assert_replicator_fan_result(Net* net, NetRef replicator, NetRef fan,
	NetRef fan_left, NetRef fan_right, NetRef first_auxiliary,
	NetRef second_auxiliary)
{
	assert(!net.nodes.contains_ref(replicator));
	assert(!net.nodes.contains_ref(fan));
	assert(net.nodes.len() == 8);
	assert(net.wires.len() == 8);

	Node* left_copy = net.nodes.get_ref(net.ports.get_ref(fan_left).node_id);
	Node* right_copy = net.nodes.get_ref(net.ports.get_ref(fan_right).node_id);
	assert(net.ports.get_ref(fan_left).slot.type == PRINCIPAL);
	assert(net.ports.get_ref(fan_right).slot.type == PRINCIPAL);
	assert(left_copy.type == REPLICATOR);
	assert(right_copy.type == REPLICATOR);
	assert(left_copy.agent.replicator.delta_level == 3);
	assert(right_copy.agent.replicator.delta_level == 3);
	assert(left_copy.agent.replicator.auxiliaries.len == 2);
	assert(right_copy.agent.replicator.auxiliaries.len == 2);

	foreach (idx, left_auxiliary : left_copy.agent.replicator.auxiliaries)
	{
		NetRef right_auxiliary = right_copy.agent.replicator.auxiliaries[idx];
		assert(left_auxiliary != right_auxiliary);
		assert(left_auxiliary != first_auxiliary && left_auxiliary != second_auxiliary);
		assert(right_auxiliary != first_auxiliary && right_auxiliary != second_auxiliary);
		assert(net.ports.get_ref(left_auxiliary).polarity
			== opposite(net.ports.get_ref(fan_left).polarity));
		assert(net.ports.get_ref(right_auxiliary).polarity
			== opposite(net.ports.get_ref(fan_right).polarity));
	}

	assert_split_fan(net, first_auxiliary,
		left_copy.agent.replicator.auxiliaries[0],
		right_copy.agent.replicator.auxiliaries[0]);
	assert_split_fan(net, second_auxiliary,
		left_copy.agent.replicator.auxiliaries[1],
		right_copy.agent.replicator.auxiliaries[1]);
	assert(delta_net_abstract_machine::validate_net(net));
}

fn NetRef add_eraser(Net* net, Polarity principal_polarity = CHILD)
{
	NetRef principal = net.ports.push({
		.node_id = delta_net_abstract_machine::INVALID_NET_REF,
		.wire_id = delta_net_abstract_machine::INVALID_NET_REF,
		.slot = { .type = PRINCIPAL },
		.polarity = principal_polarity
	});
	NetRef node = net.nodes.push({
		.agent = { .eraser = { .principal = principal } },
		.type = ERASER
	});
	net.ports.get_ref(principal).node_id = node;
	return node;
}

fn NetRef add_fan(Net* net, Polarity principal_polarity = PARENT)
{
	NetRef principal = net.ports.push({
		.node_id = delta_net_abstract_machine::INVALID_NET_REF,
		.wire_id = delta_net_abstract_machine::INVALID_NET_REF,
		.slot = { .type = PRINCIPAL },
		.polarity = principal_polarity
	});
	NetRef left = net.ports.push({
		.node_id = delta_net_abstract_machine::INVALID_NET_REF,
		.wire_id = delta_net_abstract_machine::INVALID_NET_REF,
		.slot = { .type = LEFT },
		.polarity = opposite(principal_polarity)
	});
	NetRef right = net.ports.push({
		.node_id = delta_net_abstract_machine::INVALID_NET_REF,
		.wire_id = delta_net_abstract_machine::INVALID_NET_REF,
		.slot = { .type = RIGHT },
		.polarity = principal_polarity
	});
	NetRef node = net.nodes.push({
		.agent = { .fan = { .principal = principal, .left = left, .right = right } },
		.type = FAN
	});
	net.ports.get_ref(principal).node_id = node;
	net.ports.get_ref(left).node_id = node;
	net.ports.get_ref(right).node_id = node;
	return node;
}

fn NetRef add_replicator(Net* net, ulong level, sz arity,
	Polarity principal_polarity = CHILD, ReplicatorStatus status = UNPAIRED)
{
	NetRef principal = net.ports.push({
		.node_id = delta_net_abstract_machine::INVALID_NET_REF,
		.wire_id = delta_net_abstract_machine::INVALID_NET_REF,
		.slot = { .type = PRINCIPAL },
		.polarity = principal_polarity
	});
	NetRef[] auxiliaries = mem::alloc_array(NetRef, arity);
	NetRef node = net.nodes.push({
		.agent = { .replicator = {
			.principal = principal,
			.auxiliaries = auxiliaries,
			.delta_level = level,
			.status = status
		} },
		.type = REPLICATOR
	});
	net.ports.get_ref(principal).node_id = node;
	for (sz idx = 0; idx < arity; idx++)
	{
		NetRef auxiliary = net.ports.push({
			.node_id = node,
			.wire_id = delta_net_abstract_machine::INVALID_NET_REF,
			.slot = { .type = AUXILIARY, .properties = {
				.value = { .position = (usz)idx, .delta_level = 0 },
				.has_value = true
			} },
			.polarity = principal_polarity == PARENT ? CHILD : PARENT
		});
		auxiliaries[idx] = auxiliary;
	}
	return node;
}

fn NetRef principal(Net* net, NetRef node)
{
	Node* value = net.nodes.get_ref(node);
	switch (value.type)
	{
	case ERASER: return value.agent.eraser.principal;
	case FAN: return value.agent.fan.principal;
	case REPLICATOR: return value.agent.replicator.principal;
	default: return delta_net_abstract_machine::INVALID_NET_REF;
	}
}

fn void eraser_eraser_interaction_removes_both_agents() @test
{
	Net net;
	net.init();
	defer net.free();

	NetRef first = add_eraser(&net);
	NetRef second = add_eraser(&net, PARENT);
	NetRef first_port = principal(&net, first);
	NetRef second_port = principal(&net, second);
	connect(&net, first_port, second_port);
	NetRef wire = net.ports.get_ref(first_port).wire_id;

	delta_net_abstract_machine::interact(&net, wire);

	assert(net.nodes.is_empty());
	assert(net.ports.is_empty());
	assert(net.wires.is_empty());
	assert(delta_net_abstract_machine::validate_net(&net));
}

fn void fan_eraser_interaction_replaces_branches_with_erasers() @test
{
	Net net;
	net.init();
	defer net.free();

	NetRef fan = add_fan(&net);
	NetRef eraser = add_eraser(&net);
	NetRef fan_principal = principal(&net, fan);
	NetRef eraser_principal = principal(&net, eraser);
	NetRef left = net.nodes.get_ref(fan).agent.fan.left;
	NetRef right = net.nodes.get_ref(fan).agent.fan.right;
	connect(&net, fan_principal, eraser_principal);
	connect(&net, left, add_external_port(&net, PARENT));
	connect(&net, right, add_external_port(&net, CHILD));
	NetRef wire = net.ports.get_ref(fan_principal).wire_id;

	delta_net_abstract_machine::interact(&net, wire);

	assert(!net.nodes.contains_ref(fan));
	assert(!net.nodes.contains_ref(eraser));
	assert(net.nodes.len() == 4);
	assert(net.ports.get_ref(left).slot.type == PRINCIPAL);
	assert(net.ports.get_ref(right).slot.type == PRINCIPAL);
	assert(net.nodes.get_ref(net.ports.get_ref(left).node_id).type == ERASER);
	assert(net.nodes.get_ref(net.ports.get_ref(right).node_id).type == ERASER);
	assert(delta_net_abstract_machine::validate_net(&net));
}

fn void eraser_fan_interaction_replaces_branches_with_erasers() @test
{
	Net net;
	net.init();
	defer net.free();

	NetRef eraser = add_eraser(&net);
	NetRef fan = add_fan(&net);
	NetRef eraser_principal = principal(&net, eraser);
	NetRef fan_principal = principal(&net, fan);
	NetRef left = net.nodes.get_ref(fan).agent.fan.left;
	NetRef right = net.nodes.get_ref(fan).agent.fan.right;
	connect(&net, eraser_principal, fan_principal);
	connect(&net, left, add_external_port(&net, PARENT));
	connect(&net, right, add_external_port(&net, CHILD));

	delta_net_abstract_machine::interact(&net, net.ports.get_ref(eraser_principal).wire_id);

	assert(!net.nodes.contains_ref(eraser));
	assert(!net.nodes.contains_ref(fan));
	assert(net.nodes.len() == 4);
	assert(net.ports.get_ref(left).slot.type == PRINCIPAL);
	assert(net.ports.get_ref(right).slot.type == PRINCIPAL);
	assert(net.nodes.get_ref(net.ports.get_ref(left).node_id).type == ERASER);
	assert(net.nodes.get_ref(net.ports.get_ref(right).node_id).type == ERASER);
	assert(delta_net_abstract_machine::validate_net(&net));
}

fn void fan_fan_interaction_splices_matching_auxiliary_wires() @test
{
	Net net;
	net.init();
	defer net.free();

	// The fans are facing only in a drawing. These fields remain aux1/aux2 on
	// both agents, so this fixture must reduce left<-->left and right<-->right.
	NetRef first = delta_net_abstract_machine::new_fan(&net, PARENT);
	NetRef second = delta_net_abstract_machine::new_fan(&net, CHILD);
	NetRef first_principal = principal(&net, first);
	NetRef second_principal = principal(&net, second);
	NetRef first_left = net.nodes.get_ref(first).agent.fan.left;
	NetRef first_right = net.nodes.get_ref(first).agent.fan.right;
	NetRef second_left = net.nodes.get_ref(second).agent.fan.left;
	NetRef second_right = net.nodes.get_ref(second).agent.fan.right;
	NetRef first_left_external = add_external_port(&net, PARENT);
	NetRef first_right_external = add_external_port(&net, CHILD);
	NetRef second_left_external = add_external_port(&net, CHILD);
	NetRef second_right_external = add_external_port(&net, PARENT);
	connect(&net, first_principal, second_principal);
	connect(&net, first_left, first_left_external);
	connect(&net, first_right, first_right_external);
	connect(&net, second_left, second_left_external);
	connect(&net, second_right, second_right_external);
	NetRef principal_wire = net.ports.get_ref(first_principal).wire_id;
	NetRef body_wire = net.ports.get_ref(first_left).wire_id;
	NetRef variable_wire = net.ports.get_ref(first_right).wire_id;
	assert(delta_net_abstract_machine::validate_net(&net));

	delta_net_abstract_machine::interact(&net, principal_wire);

	assert(net.nodes.len() == 4);
	assert(!net.wires.contains_ref(principal_wire));
	assert(net.wires.len() == 2);
	assert(wire_connects(&net, body_wire, first_left_external, second_left_external));
	assert(wire_connects(&net, variable_wire, first_right_external, second_right_external));
	assert(net.ports.get_ref(second_left_external).wire_id == body_wire);
	assert(net.ports.get_ref(second_right_external).wire_id == variable_wire);
	assert(delta_net_abstract_machine::validate_net(&net));
}

fn void fan_fan_interaction_splices_matching_auxiliaries_when_endpoint_order_is_reversed() @test
{
	Net net;
	net.init();
	defer net.free();

	NetRef first = delta_net_abstract_machine::new_fan(&net, PARENT);
	NetRef second = delta_net_abstract_machine::new_fan(&net, CHILD);
	NetRef first_principal = principal(&net, first);
	NetRef second_principal = principal(&net, second);
	NetRef first_left = net.nodes.get_ref(first).agent.fan.left;
	NetRef first_right = net.nodes.get_ref(first).agent.fan.right;
	NetRef second_left = net.nodes.get_ref(second).agent.fan.left;
	NetRef second_right = net.nodes.get_ref(second).agent.fan.right;
	NetRef first_left_external = add_external_port(&net, PARENT);
	NetRef first_right_external = add_external_port(&net, CHILD);
	NetRef second_left_external = add_external_port(&net, CHILD);
	NetRef second_right_external = add_external_port(&net, PARENT);
	connect(&net, second_principal, first_principal);
	connect(&net, first_left, first_left_external);
	connect(&net, first_right, first_right_external);
	connect(&net, second_left, second_left_external);
	connect(&net, second_right, second_right_external);
	NetRef principal_wire = net.ports.get_ref(first_principal).wire_id;
	NetRef body_wire = net.ports.get_ref(first_left).wire_id;
	NetRef variable_wire = net.ports.get_ref(first_right).wire_id;
	assert(delta_net_abstract_machine::validate_net(&net));

	delta_net_abstract_machine::interact(&net, principal_wire);

	assert(net.nodes.len() == 4);
	assert(!net.wires.contains_ref(principal_wire));
	assert(net.wires.len() == 2);
	assert(wire_connects(&net, body_wire, first_left_external, second_left_external));
	assert(wire_connects(&net, variable_wire, first_right_external, second_right_external));
	assert(net.ports.get_ref(first_left_external).wire_id == body_wire);
	assert(net.ports.get_ref(first_right_external).wire_id == variable_wire);
	assert(delta_net_abstract_machine::validate_net(&net));
}

fn void replicator_eraser_interaction_erases_each_auxiliary() @test
{
	Net net;
	net.init();
	defer net.free();

	NetRef replicator = add_replicator(&net, 0, 2);
	NetRef eraser = add_eraser(&net, PARENT);
	NetRef replicator_principal = principal(&net, replicator);
	NetRef eraser_principal = principal(&net, eraser);
	NetRef first_auxiliary = net.nodes.get_ref(replicator).agent.replicator.auxiliaries[0];
	NetRef second_auxiliary = net.nodes.get_ref(replicator).agent.replicator.auxiliaries[1];
	connect(&net, replicator_principal, eraser_principal);
	connect(&net, first_auxiliary, add_external_port(&net, CHILD));
	connect(&net, second_auxiliary, add_external_port(&net, CHILD));
	NetRef wire = net.ports.get_ref(replicator_principal).wire_id;

	delta_net_abstract_machine::interact(&net, wire);

	assert(!net.nodes.contains_ref(replicator));
	assert(!net.nodes.contains_ref(eraser));
	assert(net.nodes.len() == 4);
	assert(net.ports.get_ref(first_auxiliary).slot.type == PRINCIPAL);
	assert(net.ports.get_ref(second_auxiliary).slot.type == PRINCIPAL);
	assert(delta_net_abstract_machine::validate_net(&net));
}

fn void eraser_replicator_interaction_erases_each_auxiliary() @test
{
	Net net;
	net.init();
	defer net.free();

	NetRef eraser = add_eraser(&net, PARENT);
	NetRef replicator = add_replicator(&net, 0, 2);
	NetRef eraser_principal = principal(&net, eraser);
	NetRef replicator_principal = principal(&net, replicator);
	NetRef first_auxiliary = net.nodes.get_ref(replicator).agent.replicator.auxiliaries[0];
	NetRef second_auxiliary = net.nodes.get_ref(replicator).agent.replicator.auxiliaries[1];
	connect(&net, eraser_principal, replicator_principal);
	connect(&net, first_auxiliary, add_external_port(&net, CHILD));
	connect(&net, second_auxiliary, add_external_port(&net, CHILD));

	delta_net_abstract_machine::interact(&net, net.ports.get_ref(eraser_principal).wire_id);

	assert(!net.nodes.contains_ref(eraser));
	assert(!net.nodes.contains_ref(replicator));
	assert(net.nodes.len() == 4);
	assert(net.ports.get_ref(first_auxiliary).slot.type == PRINCIPAL);
	assert(net.ports.get_ref(second_auxiliary).slot.type == PRINCIPAL);
	assert(delta_net_abstract_machine::validate_net(&net));
}

fn void replicator_fan_interaction_copies_replicator_across_fan() @test
{
	Net net;
	net.init();
	defer net.free();

	NetRef replicator = add_replicator(&net, 3, 2);
	NetRef fan = add_fan(&net);
	NetRef replicator_principal = principal(&net, replicator);
	NetRef fan_principal = principal(&net, fan);
	NetRef fan_left = net.nodes.get_ref(fan).agent.fan.left;
	NetRef fan_right = net.nodes.get_ref(fan).agent.fan.right;
	NetRef first_auxiliary = net.nodes.get_ref(replicator).agent.replicator.auxiliaries[0];
	NetRef second_auxiliary = net.nodes.get_ref(replicator).agent.replicator.auxiliaries[1];
	connect(&net, first_auxiliary, add_external_port(&net, CHILD));
	connect(&net, second_auxiliary, add_external_port(&net, CHILD));
	connect(&net, fan_left, add_external_port(&net, PARENT));
	connect(&net, fan_right, add_external_port(&net, CHILD));
	connect(&net, replicator_principal, fan_principal);

	delta_net_abstract_machine::interact(&net, net.ports.get_ref(replicator_principal).wire_id);
	assert_replicator_fan_result(&net, replicator, fan, fan_left, fan_right,
		first_auxiliary, second_auxiliary);
}

fn void fan_replicator_interaction_copies_replicator_across_fan() @test
{
	Net net;
	net.init();
	defer net.free();

	NetRef fan = add_fan(&net);
	NetRef replicator = add_replicator(&net, 3, 2);
	NetRef fan_principal = principal(&net, fan);
	NetRef replicator_principal = principal(&net, replicator);
	NetRef fan_left = net.nodes.get_ref(fan).agent.fan.left;
	NetRef fan_right = net.nodes.get_ref(fan).agent.fan.right;
	NetRef first_auxiliary = net.nodes.get_ref(replicator).agent.replicator.auxiliaries[0];
	NetRef second_auxiliary = net.nodes.get_ref(replicator).agent.replicator.auxiliaries[1];
	connect(&net, first_auxiliary, add_external_port(&net, CHILD));
	connect(&net, second_auxiliary, add_external_port(&net, CHILD));
	connect(&net, fan_left, add_external_port(&net, PARENT));
	connect(&net, fan_right, add_external_port(&net, CHILD));
	connect(&net, fan_principal, replicator_principal);

	delta_net_abstract_machine::interact(&net, net.ports.get_ref(fan_principal).wire_id);

	assert_replicator_fan_result(&net, replicator, fan, fan_left, fan_right,
		first_auxiliary, second_auxiliary);
}

fn void replicator_fan_interaction_preserves_status_and_auxiliary_metadata() @test
{
	Net net;
	net.init();
	defer net.free();

	NetRef replicator = add_replicator(&net, 3, 2, CHILD, UNKNOWN);
	NetRef fan = add_fan(&net);
	NetRef replicator_principal = principal(&net, replicator);
	NetRef fan_principal = principal(&net, fan);
	NetRef fan_left = net.nodes.get_ref(fan).agent.fan.left;
	NetRef fan_right = net.nodes.get_ref(fan).agent.fan.right;
	NetRef first_source_auxiliary = net.nodes.get_ref(replicator)
		.agent.replicator.auxiliaries[0];
	NetRef second_source_auxiliary = net.nodes.get_ref(replicator)
		.agent.replicator.auxiliaries[1];
	set_auxiliary_delta(&net, first_source_auxiliary, -1);
	set_auxiliary_delta(&net, second_source_auxiliary, 2);
	PortSlot first_source_slot = net.ports.get_ref(first_source_auxiliary).slot;
	PortSlot second_source_slot = net.ports.get_ref(second_source_auxiliary).slot;

	connect(&net, first_source_auxiliary, add_external_port(&net, CHILD));
	connect(&net, second_source_auxiliary, add_external_port(&net, CHILD));
	connect(&net, fan_left, add_external_port(&net, PARENT));
	connect(&net, fan_right, add_external_port(&net, CHILD));
	connect(&net, replicator_principal, fan_principal);
	assert(delta_net_abstract_machine::validate_net(&net));

	delta_net_abstract_machine::interact(
		&net, net.ports.get_ref(replicator_principal).wire_id);

	Node* left_copy = net.nodes.get_ref(net.ports.get_ref(fan_left).node_id);
	Node* right_copy = net.nodes.get_ref(net.ports.get_ref(fan_right).node_id);
	assert(left_copy.type == REPLICATOR && right_copy.type == REPLICATOR);
	assert(left_copy.agent.replicator.status == UNKNOWN);
	assert(right_copy.agent.replicator.status == UNKNOWN);
	assert_replicated_auxiliary_metadata(&net, first_source_auxiliary,
		first_source_slot, left_copy.agent.replicator.auxiliaries[0],
		right_copy.agent.replicator.auxiliaries[0]);
	assert_replicated_auxiliary_metadata(&net, second_source_auxiliary,
		second_source_slot, left_copy.agent.replicator.auxiliaries[1],
		right_copy.agent.replicator.auxiliaries[1]);
	assert(delta_net_abstract_machine::validate_net(&net));
}

fn void run_inactive_wire_guard_case(usz guard, bool mutate_second)
{
	Net net;
	net.init();
	defer net.free();

	NetRef first = delta_net_abstract_machine::new_eraser(&net, PARENT);
	NetRef second = delta_net_abstract_machine::new_eraser(&net, CHILD);
	NetRef first_principal = principal(&net, first);
	NetRef second_principal = principal(&net, second);
	NetRef active_wire = delta_net_abstract_machine::connect(
		&net, first_principal, second_principal
	);
	assert(delta_net_abstract_machine::validate_net(&net));

	NetRef endpoint = mutate_second ? second_principal : first_principal;
	if (guard == 0)
	{
		net.ports.get_ref(endpoint).wire_id =
			delta_net_abstract_machine::INVALID_NET_REF;
	}
	else if (guard == 1)
	{
		net.ports.get_ref(endpoint).slot.type = AUXILIARY;
	}
	else if (guard == 2)
	{
		net.ports.get_ref(endpoint).node_id =
			delta_net_abstract_machine::INVALID_NET_REF;
	}
	else
	{
		assert(guard == 3);
		Node* owner = net.nodes.get_ref(mutate_second ? second : first);
		owner.agent.eraser.principal =
			mutate_second ? first_principal : second_principal;
	}

	Eraser first_before = net.nodes.get_ref(first).agent.eraser;
	Eraser second_before = net.nodes.get_ref(second).agent.eraser;
	Port first_port_before = *net.ports.get_ref(first_principal);
	Port second_port_before = *net.ports.get_ref(second_principal);
	Wire wire_before = *net.wires.get_ref(active_wire);
	usz node_count = net.nodes.len();
	usz port_count = net.ports.len();
	usz wire_count = net.wires.len();
	usz interface_count = net.interfaces.len();
	SlotId node_next = net.nodes.next_id;
	SlotId port_next = net.ports.next_id;
	SlotId wire_next = net.wires.next_id;
	SlotId interface_next = net.interfaces.next_id;

	assert(!delta_net_abstract_machine::interact(&net, active_wire));

	assert(net.nodes.len() == node_count);
	assert(net.ports.len() == port_count);
	assert(net.wires.len() == wire_count);
	assert(net.interfaces.len() == interface_count);
	assert(net.nodes.next_id == node_next);
	assert(net.ports.next_id == port_next);
	assert(net.wires.next_id == wire_next);
	assert(net.interfaces.next_id == interface_next);
	assert(net.nodes.contains_ref(first));
	assert(net.nodes.contains_ref(second));
	assert(net.nodes.get_ref(first).type == ERASER);
	assert(net.nodes.get_ref(second).type == ERASER);
	assert(net.nodes.get_ref(first).agent.eraser.principal
		== first_before.principal);
	assert(net.nodes.get_ref(second).agent.eraser.principal
		== second_before.principal);
	assert_port_preserved(&net, first_principal, first_port_before);
	assert_port_preserved(&net, second_principal, second_port_before);
	assert_wire_preserved(&net, active_wire, wire_before);
}

fn void inactive_wire_rejects_each_endpoint_back_reference_mismatch() @test
{
	run_inactive_wire_guard_case(0, false);
	run_inactive_wire_guard_case(0, true);
}

fn void inactive_wire_rejects_each_nonprincipal_endpoint() @test
{
	run_inactive_wire_guard_case(1, false);
	run_inactive_wire_guard_case(1, true);
}

fn void inactive_wire_rejects_each_missing_endpoint_owner() @test
{
	run_inactive_wire_guard_case(2, false);
	run_inactive_wire_guard_case(2, true);
}

fn void inactive_wire_rejects_each_unreferenced_node_port() @test
{
	run_inactive_wire_guard_case(3, false);
	run_inactive_wire_guard_case(3, true);
}

fn void run_equal_replicator_case(
	bool reverse_endpoints,
	bool first_principal_is_parent
)
{
	Net net;
	net.init();
	defer net.free();

	Polarity first_polarity =
		first_principal_is_parent ? PARENT : CHILD;
	Polarity second_polarity = opposite(first_polarity);
	NetRef first = add_replicator(&net, 2, 2, first_polarity);
	NetRef second = add_replicator(&net, 2, 2, second_polarity);
	NetRef first_principal = principal(&net, first);
	NetRef second_principal = principal(&net, second);
	NetRef first_left = net.nodes.get_ref(first).agent.replicator.auxiliaries[0];
	NetRef first_right = net.nodes.get_ref(first).agent.replicator.auxiliaries[1];
	NetRef second_left = net.nodes.get_ref(second).agent.replicator.auxiliaries[0];
	NetRef second_right = net.nodes.get_ref(second).agent.replicator.auxiliaries[1];
	NetRef first_left_external = add_external_port(
		&net, opposite(net.ports.get_ref(first_left).polarity)
	);
	NetRef first_right_external = add_external_port(
		&net, opposite(net.ports.get_ref(first_right).polarity)
	);
	NetRef second_left_external = add_external_port(
		&net, opposite(net.ports.get_ref(second_left).polarity)
	);
	NetRef second_right_external = add_external_port(
		&net, opposite(net.ports.get_ref(second_right).polarity)
	);
	connect(&net, first_left, first_left_external);
	connect(&net, first_right, first_right_external);
	connect(&net, second_left, second_left_external);
	connect(&net, second_right, second_right_external);
	NetRef first_left_wire = net.ports.get_ref(first_left).wire_id;
	NetRef first_right_wire = net.ports.get_ref(first_right).wire_id;
	NetRef second_left_wire = net.ports.get_ref(second_left).wire_id;
	NetRef second_right_wire = net.ports.get_ref(second_right).wire_id;
	if (reverse_endpoints)
	{
		connect(&net, second_principal, first_principal);
	}
	else
	{
		connect(&net, first_principal, second_principal);
	}

	delta_net_abstract_machine::interact(
		&net, net.ports.get_ref(first_principal).wire_id
	);

	// Equal-coordinate annihilation retains the auxiliaries belonging to wire.a.
	NetRef surviving_left_wire =
		reverse_endpoints ? second_left_wire : first_left_wire;
	NetRef surviving_right_wire =
		reverse_endpoints ? second_right_wire : first_right_wire;
	assert(net.nodes.len() == 4);
	assert(net.wires.len() == 2);
	assert(wire_connects(
		&net, surviving_left_wire, first_left_external, second_left_external
	));
	assert(wire_connects(
		&net, surviving_right_wire, first_right_external, second_right_external
	));
	assert(net.ports.get_ref(first_left_external).wire_id
		== surviving_left_wire);
	assert(net.ports.get_ref(first_right_external).wire_id
		== surviving_right_wire);
	assert(net.ports.get_ref(second_left_external).wire_id
		== surviving_left_wire);
	assert(net.ports.get_ref(second_right_external).wire_id
		== surviving_right_wire);
	assert(delta_net_abstract_machine::validate_net(&net));
}

fn void equal_replicators_annihilate_for_each_endpoint_order_and_polarity() @test
{
	run_equal_replicator_case(false, false);
	run_equal_replicator_case(false, true);
	run_equal_replicator_case(true, false);
	run_equal_replicator_case(true, true);
}

fn void run_unequal_replicator_case(bool higher_first)
{
	Net net;
	net.init();
	defer net.free();

	NetRef higher = add_replicator(&net, 4, 2);
	NetRef lower = add_replicator(&net, 1, 2, PARENT);
	NetRef higher_principal = principal(&net, higher);
	NetRef lower_principal = principal(&net, lower);
	NetRef higher_first_auxiliary = net.nodes.get_ref(higher).agent.replicator.auxiliaries[0];
	NetRef higher_second_auxiliary = net.nodes.get_ref(higher).agent.replicator.auxiliaries[1];
	NetRef lower_first_auxiliary = net.nodes.get_ref(lower).agent.replicator.auxiliaries[0];
	NetRef lower_second_auxiliary = net.nodes.get_ref(lower).agent.replicator.auxiliaries[1];
	set_auxiliary_delta(&net, higher_first_auxiliary, 0);
	set_auxiliary_delta(&net, higher_second_auxiliary, 1);
	set_auxiliary_delta(&net, lower_first_auxiliary, -1);
	set_auxiliary_delta(&net, lower_second_auxiliary, 2);
	connect(&net, higher_first_auxiliary, add_external_port(&net, CHILD));
	connect(&net, higher_second_auxiliary, add_external_port(&net, CHILD));
	connect(&net, lower_first_auxiliary, add_external_port(&net, PARENT));
	connect(&net, lower_second_auxiliary, add_external_port(&net, PARENT));
	if (higher_first)
	{
		connect(&net, higher_principal, lower_principal);
	}
	else
	{
		connect(&net, lower_principal, higher_principal);
	}

	delta_net_abstract_machine::interact(&net, net.ports.get_ref(higher_principal).wire_id);

	assert(!net.nodes.contains_ref(higher));
	assert(!net.nodes.contains_ref(lower));
	assert(net.nodes.len() == 8);
	assert(net.wires.len() == 8);

	Node* first_higher_copy = net.nodes.get_ref(net.ports.get_ref(lower_first_auxiliary).node_id);
	Node* second_higher_copy = net.nodes.get_ref(net.ports.get_ref(lower_second_auxiliary).node_id);
	Node* first_lower_copy = net.nodes.get_ref(net.ports.get_ref(higher_first_auxiliary).node_id);
	Node* second_lower_copy = net.nodes.get_ref(net.ports.get_ref(higher_second_auxiliary).node_id);
	assert(first_higher_copy.type == REPLICATOR);
	assert(second_higher_copy.type == REPLICATOR);
	assert(first_lower_copy.type == REPLICATOR);
	assert(second_lower_copy.type == REPLICATOR);
	assert(first_higher_copy.agent.replicator.delta_level == 3);
	assert(second_higher_copy.agent.replicator.delta_level == 6);
	assert(first_lower_copy.agent.replicator.delta_level == 1);
	assert(second_lower_copy.agent.replicator.delta_level == 1);
	assert(first_higher_copy.agent.replicator.auxiliaries.len == 2);
	assert(second_higher_copy.agent.replicator.auxiliaries.len == 2);
	assert(first_lower_copy.agent.replicator.auxiliaries.len == 2);
	assert(second_lower_copy.agent.replicator.auxiliaries.len == 2);

	assert(delta_net_abstract_machine::validate_net(&net));
	assert(wire_connects(&net,
		net.ports.get_ref(first_higher_copy.agent.replicator.auxiliaries[0]).wire_id,
		first_higher_copy.agent.replicator.auxiliaries[0],
		first_lower_copy.agent.replicator.auxiliaries[0]));
	assert(wire_connects(&net,
		net.ports.get_ref(first_higher_copy.agent.replicator.auxiliaries[1]).wire_id,
		first_higher_copy.agent.replicator.auxiliaries[1],
		second_lower_copy.agent.replicator.auxiliaries[0]));
	assert(wire_connects(&net,
		net.ports.get_ref(second_higher_copy.agent.replicator.auxiliaries[0]).wire_id,
		second_higher_copy.agent.replicator.auxiliaries[0],
		first_lower_copy.agent.replicator.auxiliaries[1]));
	assert(wire_connects(&net,
		net.ports.get_ref(second_higher_copy.agent.replicator.auxiliaries[1]).wire_id,
		second_higher_copy.agent.replicator.auxiliaries[1],
		second_lower_copy.agent.replicator.auxiliaries[1]));
}

fn void unequal_replicators_commute_as_a_cartesian_product() @test
{
	run_unequal_replicator_case(true);
}

fn void unequal_replicators_commute_when_endpoint_order_is_reversed() @test
{
	run_unequal_replicator_case(false);
}


fn void oversized_different_coordinate_replicator_expansion_rejects_atomically() @test
{
	// 1_414² Cartesian cells have a logical footprint of 10_004_050,
	// just beyond DELTA_MAX_EVALUATION_STEPS, while the fixture stays small.
	const sz ARITY = 1_414;
	Net net;
	net.init();
	defer net.free();

	NetRef earlier = add_replicator(&net, 4, ARITY);
	NetRef later = add_replicator(&net, 1, ARITY, PARENT);
	Replicator* earlier_value =
		&net.nodes.get_ref(earlier).agent.replicator;
	Replicator* later_value =
		&net.nodes.get_ref(later).agent.replicator;
	earlier_value.observable = true;
	earlier_value.origin = 101;
	later_value.observable = true;
	later_value.origin = 202;
	NetRef earlier_principal = earlier_value.principal;
	NetRef later_principal = later_value.principal;
	connect(&net, earlier_principal, later_principal);
	NetRef principal_wire = net.ports.get_ref(earlier_principal).wire_id;

	Replicator earlier_snapshot = *earlier_value;
	Replicator later_snapshot = *later_value;
	Port earlier_port = *net.ports.get_ref(earlier_principal);
	Port later_port = *net.ports.get_ref(later_principal);
	Wire wire = *net.wires.get_ref(principal_wire);
	usz node_count = net.nodes.len();
	usz port_count = net.ports.len();
	usz wire_count = net.wires.len();

	assert(!delta_net_abstract_machine::interact(&net, principal_wire));
	assert(net.nodes.len() == node_count);
	assert(net.ports.len() == port_count);
	assert(net.wires.len() == wire_count);
	assert(net.nodes.contains_ref(earlier));
	assert(net.nodes.contains_ref(later));
	Replicator* retained_earlier =
		&net.nodes.get_ref(earlier).agent.replicator;
	Replicator* retained_later =
		&net.nodes.get_ref(later).agent.replicator;
	assert(retained_earlier.principal == earlier_snapshot.principal);
	assert(retained_earlier.auxiliaries.ptr
		== earlier_snapshot.auxiliaries.ptr);
	assert(retained_earlier.auxiliaries.len
		== earlier_snapshot.auxiliaries.len);
	assert(retained_earlier.origin == earlier_snapshot.origin);
	assert(retained_earlier.delta_level == earlier_snapshot.delta_level);
	assert(retained_earlier.status == earlier_snapshot.status);
	assert(retained_earlier.observable == earlier_snapshot.observable);
	assert(retained_later.principal == later_snapshot.principal);
	assert(retained_later.auxiliaries.ptr == later_snapshot.auxiliaries.ptr);
	assert(retained_later.auxiliaries.len
		== later_snapshot.auxiliaries.len);
	assert(retained_later.origin == later_snapshot.origin);
	assert(retained_later.delta_level == later_snapshot.delta_level);
	assert(retained_later.status == later_snapshot.status);
	assert(retained_later.observable == later_snapshot.observable);
	assert_port_preserved(&net, earlier_principal, earlier_port);
	assert_port_preserved(&net, later_principal, later_port);
	assert_wire_preserved(&net, principal_wire, wire);
}

fn void run_out_of_range_cartesian_level_case(
	ulong higher_level,
	long lower_delta
)
{
	Net net;
	net.init();
	defer net.free();

	NetRef higher = add_replicator(&net, higher_level, 1);
	NetRef lower = add_replicator(&net, 0, 1, PARENT);
	Replicator* higher_value =
		&net.nodes.get_ref(higher).agent.replicator;
	Replicator* lower_value =
		&net.nodes.get_ref(lower).agent.replicator;
	NetRef higher_principal = higher_value.principal;
	NetRef lower_principal = lower_value.principal;
	NetRef higher_auxiliary = higher_value.auxiliaries[0];
	NetRef lower_auxiliary = lower_value.auxiliaries[0];
	set_auxiliary_delta(&net, lower_auxiliary, lower_delta);
	connect(&net, higher_auxiliary, add_external_port(&net, CHILD));
	connect(&net, lower_auxiliary, add_external_port(&net, PARENT));
	connect(&net, higher_principal, lower_principal);
	NetRef principal_wire = net.ports.get_ref(higher_principal).wire_id;
	NetRef higher_wire = net.ports.get_ref(higher_auxiliary).wire_id;
	NetRef lower_wire = net.ports.get_ref(lower_auxiliary).wire_id;

	Replicator higher_snapshot = *higher_value;
	Replicator lower_snapshot = *lower_value;
	Port higher_principal_snapshot = *net.ports.get_ref(higher_principal);
	Port lower_principal_snapshot = *net.ports.get_ref(lower_principal);
	Port higher_auxiliary_snapshot = *net.ports.get_ref(higher_auxiliary);
	Port lower_auxiliary_snapshot = *net.ports.get_ref(lower_auxiliary);
	Wire principal_wire_snapshot = *net.wires.get_ref(principal_wire);
	Wire higher_wire_snapshot = *net.wires.get_ref(higher_wire);
	Wire lower_wire_snapshot = *net.wires.get_ref(lower_wire);
	usz node_count = net.nodes.len();
	usz port_count = net.ports.len();
	usz wire_count = net.wires.len();
	assert(delta_net_abstract_machine::validate_net(&net));

	assert(!delta_net_abstract_machine::interact(&net, principal_wire));
	assert(net.nodes.len() == node_count);
	assert(net.ports.len() == port_count);
	assert(net.wires.len() == wire_count);
	assert(net.nodes.contains_ref(higher));
	assert(net.nodes.contains_ref(lower));
	Replicator* retained_higher =
		&net.nodes.get_ref(higher).agent.replicator;
	Replicator* retained_lower =
		&net.nodes.get_ref(lower).agent.replicator;
	assert(retained_higher.principal == higher_snapshot.principal);
	assert(retained_higher.auxiliaries.ptr == higher_snapshot.auxiliaries.ptr);
	assert(retained_higher.auxiliaries.len == higher_snapshot.auxiliaries.len);
	assert(retained_higher.delta_level == higher_snapshot.delta_level);
	assert(retained_lower.principal == lower_snapshot.principal);
	assert(retained_lower.auxiliaries.ptr == lower_snapshot.auxiliaries.ptr);
	assert(retained_lower.auxiliaries.len == lower_snapshot.auxiliaries.len);
	assert(retained_lower.delta_level == lower_snapshot.delta_level);
	assert_port_preserved(
		&net, higher_principal, higher_principal_snapshot
	);
	assert_port_preserved(
		&net, lower_principal, lower_principal_snapshot
	);
	assert_port_preserved(
		&net, higher_auxiliary, higher_auxiliary_snapshot
	);
	assert_port_preserved(
		&net, lower_auxiliary, lower_auxiliary_snapshot
	);
	assert_wire_preserved(&net, principal_wire, principal_wire_snapshot);
	assert_wire_preserved(&net, higher_wire, higher_wire_snapshot);
	assert_wire_preserved(&net, lower_wire, lower_wire_snapshot);
	assert(delta_net_abstract_machine::validate_net(&net));
}

fn void out_of_range_cartesian_derived_levels_reject_atomically() @test
{
	run_out_of_range_cartesian_level_case(1, -2);
	run_out_of_range_cartesian_level_case(ulong::max, 1);
}

fn void storage_retained_bytes_bound_cartesian_growth_atomically() @test
{
	const sz ARITY = 500;
	const sz LIVE_STORAGE_BYTES = 48 * 1024 * 1024;
	// The 500² expansion fits the per-rewrite limits in isolation, but not
	// alongside storage that the Net must retain throughout the rewrite.
	Net net;
	net.init();
	defer net.free();

	mitos::TypeId ballast_type = (mitos::TypeId)9_001;
	LayoutHandle ballast_layout = register_shared_layout(
		&net, ballast_type, "CartesianStorageBallast"
	);
	char[] ballast_bytes = mem::alloc_array(char, LIVE_STORAGE_BYTES);
	defer mem::free(ballast_bytes);
	foreach (&byte : ballast_bytes) *byte = 0;
	StorageHandle ballast_storage = allocate_shared_storage(
		&net, ballast_layout, ballast_bytes, 8
	);
	NetRef ballast = delta_net_abstract_machine::new_practical_agent(
		&net, ARRAY_AGENT, 0, 0, (uint)ballast_type
	);
	assert(delta_net_abstract_machine::practical_agent_take_storage(
		&net,
		ballast,
		&ballast_storage,
		(usz)LIVE_STORAGE_BYTES / 8,
		8
	));
	PracticalAgent* ballast_value =
		&net.nodes.get_ref(ballast).agent.practical;
	connect(
		&net,
		ballast_value.principal,
		add_external_port(&net, CHILD)
	);
	usz retained_storage_bytes;
	assert(mitos_storage::retained_bytes(
		&net.storage, &retained_storage_bytes
	) == STORAGE_OK);
	assert(retained_storage_bytes >= (usz)LIVE_STORAGE_BYTES);

	NetRef higher = add_replicator(&net, 2, ARITY);
	NetRef lower = add_replicator(&net, 1, ARITY, PARENT);
	Replicator* higher_value =
		&net.nodes.get_ref(higher).agent.replicator;
	Replicator* lower_value =
		&net.nodes.get_ref(lower).agent.replicator;
	foreach (auxiliary : higher_value.auxiliaries)
		connect(&net, auxiliary, add_external_port(&net, CHILD));
	foreach (auxiliary : lower_value.auxiliaries)
		connect(&net, auxiliary, add_external_port(&net, PARENT));
	NetRef higher_principal = higher_value.principal;
	NetRef lower_principal = lower_value.principal;
	connect(&net, higher_principal, lower_principal);
	NetRef principal_wire = net.ports.get_ref(higher_principal).wire_id;

	PracticalAgent ballast_snapshot = *ballast_value;
	Replicator higher_snapshot = *higher_value;
	Replicator lower_snapshot = *lower_value;
	Port higher_port_snapshot = *net.ports.get_ref(higher_principal);
	Port lower_port_snapshot = *net.ports.get_ref(lower_principal);
	Wire wire_snapshot = *net.wires.get_ref(principal_wire);
	usz node_count = net.nodes.len();
	usz port_count = net.ports.len();
	usz wire_count = net.wires.len();
	SlotId node_next = net.nodes.next_id;
	SlotId port_next = net.ports.next_id;
	SlotId wire_next = net.wires.next_id;
	usz node_free = net.nodes.free_slots();
	usz port_free = net.ports.free_slots();
	usz wire_free = net.wires.free_slots();
	usz payload_bytes = net.node_payload_bytes;
	assert(delta_net_abstract_machine::validate_net(&net));

	assert(!delta_net_abstract_machine::interact(&net, principal_wire));
	assert(net.nodes.len() == node_count);
	assert(net.ports.len() == port_count);
	assert(net.wires.len() == wire_count);
	assert(net.nodes.next_id == node_next);
	assert(net.ports.next_id == port_next);
	assert(net.wires.next_id == wire_next);
	assert(net.nodes.free_slots() == node_free);
	assert(net.ports.free_slots() == port_free);
	assert(net.wires.free_slots() == wire_free);
	assert(net.node_payload_bytes == payload_bytes);
	assert_practical_preserved(
		&net, ballast, ARRAY_AGENT, ballast_snapshot
	);
	usz retained_after_failure;
	assert(mitos_storage::retained_bytes(
		&net.storage, &retained_after_failure
	) == STORAGE_OK);
	assert(retained_after_failure == retained_storage_bytes);
	assert(net.nodes.contains_ref(higher));
	assert(net.nodes.contains_ref(lower));
	Replicator* retained_higher =
		&net.nodes.get_ref(higher).agent.replicator;
	Replicator* retained_lower =
		&net.nodes.get_ref(lower).agent.replicator;
	assert(retained_higher.principal == higher_snapshot.principal);
	assert(retained_higher.auxiliaries.ptr == higher_snapshot.auxiliaries.ptr);
	assert(retained_higher.auxiliaries.len == higher_snapshot.auxiliaries.len);
	assert(retained_higher.delta_level == higher_snapshot.delta_level);
	assert(retained_lower.principal == lower_snapshot.principal);
	assert(retained_lower.auxiliaries.ptr == lower_snapshot.auxiliaries.ptr);
	assert(retained_lower.auxiliaries.len == lower_snapshot.auxiliaries.len);
	assert(retained_lower.delta_level == lower_snapshot.delta_level);
	assert_port_preserved(&net, higher_principal, higher_port_snapshot);
	assert_port_preserved(&net, lower_principal, lower_port_snapshot);
	assert_wire_preserved(&net, principal_wire, wire_snapshot);
	assert(delta_net_abstract_machine::validate_net(&net));
}

fn void assert_net_allocation_counters_exact(Net* net)
{
	assert(net.nodes.free_slots() + net.nodes.len()
		== (usz)net.nodes.next_id);
	assert(net.ports.free_slots() + net.ports.len()
		== (usz)net.ports.next_id);
	assert(net.wires.free_slots() + net.wires.len()
		== (usz)net.wires.next_id);

	usz accounted_payload_bytes = 0;
	for (SlotId id = 0; id < net.nodes.next_id; id++)
	{
		if (!net.nodes.contains_id(id)) continue;
		Node* node = net.nodes.get_ref(net.nodes.generation_ref(id));
		assert(node.accounted_payload_bytes
			<= usz::max - accounted_payload_bytes);
		accounted_payload_bytes += node.accounted_payload_bytes;
	}
	assert(net.node_payload_bytes == accounted_payload_bytes);
}

fn void cartesian_reductions_preserve_reuse_and_payload_accounting() @test
{
	const usz ITERATIONS = 4;
	long[2] deltas = { 0, 1 };
	Net net;
	net.init();
	defer net.free();

	NetRef practical = delta_net_abstract_machine::new_practical_agent(
		&net, I64_AGENT, 3
	);
	assert(net.nodes.get_ref(practical).accounted_payload_bytes
		== 3 * (usz)NetRef::size);
	assert(net.node_payload_bytes == 3 * (usz)NetRef::size);
	NetLifecycleSnapshot allocated = net.lifecycle_snapshot();
	assert(allocated.node_payload_bytes == 3 * (usz)NetRef::size);
	assert(allocated.node_payload_bytes_accounted);
	assert(allocated.nodes.live == 1);
	delta_net_abstract_machine::destroy_node(&net, practical);
	assert(net.node_payload_bytes == 0);
	assert(net.nodes.free_slots() == 1);
	assert_net_allocation_counters_exact(&net);
	NetLifecycleSnapshot dropped = net.lifecycle_snapshot();
	assert(dropped.node_payload_bytes == 0);
	assert(dropped.node_payload_bytes_accounted);
	assert(dropped.nodes.live == 0);

	for (usz iteration = 0; iteration < ITERATIONS; iteration++)
	{
		usz payload_before = net.node_payload_bytes;
		SlotId node_next_before = net.nodes.next_id;
		usz node_free_before = net.nodes.free_slots();
		if (iteration)
		{
			assert(node_free_before == 2);
		}

		NetRef higher = delta_net_abstract_machine::new_replicator(
			&net, 2, deltas[..], UNKNOWN, CHILD
		);
		NetRef lower = delta_net_abstract_machine::new_replicator(
			&net, 1, deltas[..], UNKNOWN, PARENT
		);
		assert(net.node_payload_bytes
			== payload_before + 4 * (usz)NetRef::size);
		if (iteration)
		{
			assert(net.nodes.next_id == node_next_before);
			assert(net.nodes.free_slots() == node_free_before - 2);
		}

		Replicator* higher_value =
			&net.nodes.get_ref(higher).agent.replicator;
		Replicator* lower_value =
			&net.nodes.get_ref(lower).agent.replicator;
		foreach (auxiliary : higher_value.auxiliaries)
			connect(&net, auxiliary, add_external_port(&net, CHILD));
		foreach (auxiliary : lower_value.auxiliaries)
			connect(&net, auxiliary, add_external_port(&net, PARENT));
		connect(&net, higher_value.principal, lower_value.principal);
		NetRef principal_wire =
			net.ports.get_ref(higher_value.principal).wire_id;

		assert(delta_net_abstract_machine::interact(
			&net, principal_wire
		));
		// Four live Cartesian copies each retain two auxiliary references.
		assert(net.node_payload_bytes
			== payload_before + 8 * (usz)NetRef::size);
		assert(net.nodes.free_slots() == 2);
		assert_net_allocation_counters_exact(&net);
		assert(delta_net_abstract_machine::validate_net(&net));
	}

	// Raw test construction deliberately bypasses the production charge path.
	// Teardown must free its owned allocation without subtracting forged bytes.
	usz payload_before_forgery = net.node_payload_bytes;
	usz free_before_forgery = net.nodes.free_slots();
	NetRef forged = add_replicator(&net, 9, 3);
	assert(net.nodes.get_ref(forged).accounted_payload_bytes == 0);
	assert(net.node_payload_bytes == payload_before_forgery);
	delta_net_abstract_machine::destroy_node(&net, forged);
	assert(!net.nodes.contains_ref(forged));
	assert(net.node_payload_bytes == payload_before_forgery);
	assert(net.nodes.free_slots() == free_before_forgery);
	assert_net_allocation_counters_exact(&net);
	assert(delta_net_abstract_machine::validate_net(&net));

	NetRef forged_practical =
		delta_net_abstract_machine::new_practical_agent(
			&net, STRING_AGENT, 0, 0, (uint)mitos::TYPE_ID_STRING
		);
	PracticalAgent* forged_value =
		&net.nodes.get_ref(forged_practical).agent.practical;
	char[] forged_text = mem::alloc_array(char, 16);
	forged_value.text = (String)forged_text;
	forged_value.owns_text = true;
	assert(forged_value.text.len == 16);
	assert(net.nodes.get_ref(forged_practical).accounted_payload_bytes == 0);
	delta_net_abstract_machine::destroy_node(&net, forged_practical);
	assert(!net.nodes.contains_ref(forged_practical));
	assert(net.node_payload_bytes == payload_before_forgery);
	assert_net_allocation_counters_exact(&net);
	assert(delta_net_abstract_machine::validate_net(&net));
}

fn void retired_slots_become_reusable_only_after_erase() @test
{
	Net net;
	net.init();
	defer net.free();

	NetRef first = net.interfaces.push({ });
	SlotId next = net.interfaces.next_id;
	assert(net.interfaces.len() == 1);
	assert(net.interfaces.free_slots() == 0);
	assert(net.interfaces.find_ref(first) != null);
	assert(net.interfaces.find_ref({ .id = first.id, .generation = first.generation + 1 }) == null);
	assert(net.interfaces.claim(first));
	assert(net.interfaces.free_slots() == 0);
	assert(net.interfaces.find_ref(first) != null);
	assert(net.interfaces.retire_claimed(first));
	assert(net.interfaces.len() == 0);
	assert(net.interfaces.free_slots() == 0);
	assert(net.interfaces.find_ref(first) == null);

	assert(net.interfaces.erase(first));
	assert(net.interfaces.free_slots() == 1);
	assert(net.interfaces.find_ref(first) == null);
	NetRef reused = net.interfaces.push({ });
	assert(reused.id == first.id);
	assert(reused.generation != first.generation);
	assert(net.interfaces.next_id == next);
	assert(net.interfaces.find_ref(first) == null);
	assert(net.interfaces.find_ref(reused) != null);
	assert(net.interfaces.len() == 1);
	assert(net.interfaces.free_slots() == 0);
	assert(net.interfaces.erase(reused));
	assert(net.interfaces.free_slots() == 1);
	assert(net.interfaces.is_empty());
}

fn void stable_slot_lifecycle_snapshot_tracks_states_and_spare_pages() @test
{
	Net net;
	net.init();
	defer net.free();

	StableSlotLifecycle{InterfacePort} fresh = net.interfaces.lifecycle();
	assert(fresh.live == 0 && fresh.claimed == 0
		&& fresh.retired == 0 && fresh.free == 0);
	assert(fresh.allocated_pages == 0 && fresh.used_pages == 0
		&& fresh.spare_pages == 0 && fresh.page_pointer_capacity == 0);
	assert(fresh.retained_bytes == 0);
	NetLifecycleSnapshot fresh_net = net.lifecycle_snapshot();
	assert(fresh_net.node_payload_bytes == 0);
	assert(fresh_net.node_payload_bytes_accounted);
	assert(fresh_net.unused_capacity_units == 0);
	assert(fresh_net.retained_bytes == 0);
	assert(fresh_net.ports.live == 0 && fresh_net.ports.free == 0
		&& fresh_net.ports.unused_capacity_units == 0);
	assert(fresh_net.wires.live == 0 && fresh_net.wires.free == 0
		&& fresh_net.wires.unused_capacity_units == 0);
	assert(fresh_net.nodes.live == 0 && fresh_net.nodes.free == 0
		&& fresh_net.nodes.unused_capacity_units == 0);
	assert(fresh_net.interfaces.live == 0 && fresh_net.interfaces.free == 0
		&& fresh_net.interfaces.unused_capacity_units == 0);

	// Capacity-only reservations grow each graph arena independently. Distinct
	// requests cross-check that the aggregate does not copy one arena's view.
	assert(net.ports.try_reserve(1));
	assert(net.wires.try_reserve(257));
	assert(net.nodes.try_reserve(513));
	assert(net.interfaces.try_reserve(769));
	StableSlotLifecycle{Port} ports_spare = net.ports.lifecycle();
	StableSlotLifecycle{Wire} wires_spare = net.wires.lifecycle();
	StableSlotLifecycle{Node} nodes_spare = net.nodes.lifecycle();
	StableSlotLifecycle{InterfacePort} spare = net.interfaces.lifecycle();
	assert(ports_spare.live == 0 && ports_spare.free == 0
		&& ports_spare.unused_capacity_units == STABLE_SLOT_PAGE_CAPACITY{Port});
	assert(wires_spare.live == 0 && wires_spare.free == 0
		&& wires_spare.unused_capacity_units == 2 * STABLE_SLOT_PAGE_CAPACITY{Wire});
	assert(ports_spare.retained_bytes
		== ports_spare.allocated_pages * StableSlotPage{Port}::size
		+ ports_spare.page_pointer_capacity * StableSlotPage{Port}*::size);
	assert(wires_spare.retained_bytes
		== wires_spare.allocated_pages * StableSlotPage{Wire}::size
		+ wires_spare.page_pointer_capacity * StableSlotPage{Wire}*::size);
	assert(nodes_spare.retained_bytes
		== nodes_spare.allocated_pages * StableSlotPage{Node}::size
		+ nodes_spare.page_pointer_capacity * StableSlotPage{Node}*::size);
	assert(nodes_spare.live == 0 && nodes_spare.free == 0
		&& nodes_spare.unused_capacity_units == 3 * STABLE_SLOT_PAGE_CAPACITY{Node});
	assert(spare.live == 0 && spare.free == 0
		&& spare.unused_capacity_units == 4 * STABLE_SLOT_PAGE_CAPACITY{InterfacePort});
	usz expected_retained = spare.allocated_pages * StableSlotPage{InterfacePort}::size
		+ spare.page_pointer_capacity * StableSlotPage{InterfacePort}*::size;
	assert(spare.retained_bytes == expected_retained);
	NetLifecycleSnapshot spare_net = net.lifecycle_snapshot();
	assert(spare_net.node_payload_bytes == 0);
	assert(spare_net.unused_capacity_units
		== ports_spare.unused_capacity_units + wires_spare.unused_capacity_units
		+ nodes_spare.unused_capacity_units + spare.unused_capacity_units);
	assert(spare_net.retained_bytes
		== ports_spare.retained_bytes + wires_spare.retained_bytes
		+ nodes_spare.retained_bytes + spare.retained_bytes);
	assert(spare_net.ports.unused_capacity_units == ports_spare.unused_capacity_units);
	assert(spare_net.wires.unused_capacity_units == wires_spare.unused_capacity_units);
	assert(spare_net.nodes.unused_capacity_units == nodes_spare.unused_capacity_units);
	assert(spare_net.interfaces.unused_capacity_units == spare.unused_capacity_units);
	NetRef first = net.interfaces.push({ });
	StableSlotLifecycle{InterfacePort} live = net.interfaces.lifecycle();
	assert(live.live == 1 && live.claimed == 0
		&& live.retired == 0 && live.free == 0);
	assert(live.allocated_pages == 4 && live.used_pages == 1
		&& live.spare_pages == 3);
	assert(live.unused_capacity_units == spare.unused_capacity_units - 1);
	assert(live.retained_bytes == expected_retained);
	NetLifecycleSnapshot live_net = net.lifecycle_snapshot();
	assert(live_net.unused_capacity_units + 1 == spare_net.unused_capacity_units);
	assert(live_net.interfaces.live == 1
		&& live_net.interfaces.unused_capacity_units
		== spare_net.interfaces.unused_capacity_units - 1);

	assert(net.interfaces.claim(first));
	StableSlotLifecycle{InterfacePort} claimed = net.interfaces.lifecycle();
	assert(claimed.live == 1 && claimed.claimed == 1
		&& claimed.retired == 0 && claimed.free == 0);
	assert(net.interfaces.release_claim(first));
	StableSlotLifecycle{InterfacePort} released = net.interfaces.lifecycle();
	assert(released.live == 1 && released.claimed == 0);

	assert(net.interfaces.claim(first));
	assert(net.interfaces.retire_claimed(first));
	StableSlotLifecycle{InterfacePort} retired = net.interfaces.lifecycle();
	assert(retired.live == 0 && retired.claimed == 0
		&& retired.retired == 1 && retired.free == 0);

	assert(net.interfaces.erase(first));
	StableSlotLifecycle{InterfacePort} reusable = net.interfaces.lifecycle();
	assert(reusable.live == 0 && reusable.claimed == 0
		&& reusable.retired == 0 && reusable.free == 1);
	assert(reusable.retained_bytes == expected_retained);

	NetRef reused = net.interfaces.push({ });
	StableSlotLifecycle{InterfacePort} reused_live = net.interfaces.lifecycle();
	assert(reused.id == first.id && reused.generation != first.generation);
	assert(reused_live.live == 1 && reused_live.claimed == 0
		&& reused_live.retired == 0 && reused_live.free == 0);
	assert(reused_live.unused_capacity_units == spare.unused_capacity_units - 1);
	assert(reused_live.retained_bytes == expected_retained);
	assert(net.interfaces.erase(reused));
	StableSlotLifecycle{InterfacePort} final = net.interfaces.lifecycle();
	assert(final.live == 0 && final.claimed == 0
		&& final.retired == 0 && final.free == 1);
	assert(final.retained_bytes == expected_retained);
}
struct StableSlotReservationConcurrencyContext
{
	StableSlotReservationService{InterfacePort}* service;
	StableSlotReservationBinding{InterfacePort}* binding;
	Atomic{uint} failures;
}

fn int stable_slot_reservation_concurrency_worker(void* argument)
{
	StableSlotReservationConcurrencyContext* context =
		(StableSlotReservationConcurrencyContext*)argument;
	for (usz iteration = 0; iteration < 32; iteration++)
	{
		StableSlotReservation{InterfacePort} reservation;
		if (!context.service.reserve(context.binding, 2, &reservation))
		{
			context.failures.add(1);
			continue;
		}
		NetRef ordinary = context.binding.arena.push({ });
		NetRef reserved;
		bool spent = context.service.spend(context.binding, &reservation, { }, &reserved);
		bool ordinary_erased = context.binding.arena.erase(ordinary);
		bool reserved_erased = !spent || context.binding.arena.erase(reserved);
		bool released = context.service.release(context.binding, &reservation);
		if (!spent || !ordinary_erased || !reserved_erased || !released)
		{
			context.failures.add(1);
		}
	}
	return 0;
}

fn void stable_slot_reservations_are_mutex_safe_under_concurrent_pushes() @test
{
	Net net;
	net.init();
	defer net.free();
	StableSlotReservationService{InterfacePort} service;
	assert(service.init(mem, 2, 2 * (usz)StableSlotReservationRecord{InterfacePort}::size
		+ 8 * (usz)StableSlotReservationEntry{InterfacePort}::size));
	StableSlotReservationBinding{InterfacePort} binding;
	assert(service.bind_arena(&net.interfaces, 8,
		8 * (usz)StableSlotReservationEntry{InterfacePort}::size, &binding));
	StableSlotReservationConcurrencyContext first_context = {
		.service = &service,
		.binding = &binding,
	};
	StableSlotReservationConcurrencyContext second_context = {
		.service = &service,
		.binding = &binding,
	};
	Thread first;
	Thread second;
	if (catch first.create(&stable_slot_reservation_concurrency_worker, &first_context,
		{ .stack_size = 64 * 1024 })) unreachable("failed to start first reservation worker");
	if (catch second.create(&stable_slot_reservation_concurrency_worker, &second_context,
		{ .stack_size = 64 * 1024 }))
	{
		(void)first.join();
		unreachable("failed to start second reservation worker");
	}
	(void)first.join();
	(void)second.join();
	assert(first_context.failures.load() == 0);
	assert(second_context.failures.load() == 0);
	StableSlotLifecycle{InterfacePort} state = net.interfaces.lifecycle();
	assert(state.live == 0 && state.claimed == 0
		&& state.retired == 0 && state.free > 0);
	usz reserved;
	usz ledger_bytes;
	assert(service.lifecycle(&binding, &reserved, &ledger_bytes));
	assert(reserved == 0 && ledger_bytes > 0);
	assert(service.unbind_arena(&binding));
	service.free();
}


fn void stable_slot_reservation_ledger_handles_mixed_push_copy_abort_and_reset() @test
{
	Net net;
	net.init();
	defer net.free();
	Net second;
	second.init();
	defer second.free();

	usz record_table_bytes = 4 * (usz)StableSlotReservationRecord{InterfacePort}::size;
	usz entry_bytes = (usz)StableSlotReservationEntry{InterfacePort}::size;
	usz ledger_bytes = 4 * entry_bytes;
	StableSlotReservationService{InterfacePort} service;
	assert(service.init(mem, 4, record_table_bytes + ledger_bytes));
	StableSlotReservationBinding{InterfacePort} oversized;
	assert(!service.bind_arena(&net.interfaces, 1024, usz::max, &oversized));
	assert(oversized.service == null && service.metadata_bytes == record_table_bytes);
	StableSlotReservationBinding{InterfacePort} binding;
	assert(!service.bind_arena(&net.interfaces, 4, ledger_bytes - 1, &binding));
	assert(binding.service == null && service.metadata_bytes == record_table_bytes);
	assert(service.bind_arena(&net.interfaces, 4, ledger_bytes, &binding));
	usz reserved;
	usz reported_ledger_bytes;
	assert(service.lifecycle(&binding, &reserved, &reported_ledger_bytes));
	assert(reserved == 0 && reported_ledger_bytes == ledger_bytes);

	StableSlotReservation{InterfacePort} owner;
	assert(!service.reserve(&binding, 0, &owner));
	assert(service.reserve(&binding, 3, &owner));
	StableSlotReservation{InterfacePort} copy = owner;
	assert(!service.reserve(&binding, 1, &owner));
	StableSlotLifecycle{InterfacePort} combined_state;
	usz ordinary_free;
	usz sidecar_reserved;
	usz sidecar_ledger_bytes;
	assert(service.combined_lifecycle(&binding, &combined_state,
		&ordinary_free, &sidecar_reserved, &sidecar_ledger_bytes));
	assert(sidecar_reserved == 3
		&& ordinary_free + sidecar_reserved == combined_state.free
		&& sidecar_ledger_bytes == ledger_bytes);
	NetRef reserved_first;
	NetRef reserved_second;
	assert(service.spend(&binding, &copy, { }, &reserved_first));
	assert(service.spend(&binding, &owner, { }, &reserved_second));

	// Detached FREE backing is invisible to ordinary push.
	NetRef ordinary = net.interfaces.push({ });
	NetRef reserved_third;
	assert(service.spend(&binding, &copy, { }, &reserved_third));
	assert(!service.spend(&binding, &owner, { }, &ordinary));
	assert(service.release(&binding, &owner));
	assert(!service.release(&binding, &copy));
	assert(service.lifecycle(&binding, &reserved, &reported_ledger_bytes));
	assert(reserved == 0 && reported_ledger_bytes == ledger_bytes);
	assert(net.interfaces.erase(reserved_first));
	assert(net.interfaces.erase(reserved_second));
	assert(net.interfaces.erase(reserved_third));
	assert(net.interfaces.erase(ordinary));

	// Reuse ordinary FREE backing through the sidecar, then abort.
	StableSlotReservation{InterfacePort} reused_owner;
	assert(service.reserve(&binding, 1, &reused_owner));
	NetRef reused;
	assert(service.spend(&binding, &reused_owner, { }, &reused));
	assert(net.interfaces.erase(reused));
	NetRef old_free = reused;
	assert(service.release(&binding, &reused_owner));
	StableSlotReservation{InterfacePort} aborted;
	assert(service.reserve(&binding, 2, &aborted));
	assert(!net.interfaces.erase(old_free));
	StableSlotReservation{InterfacePort} aborted_copy = aborted;
	assert(service.release(&binding, &aborted));
	assert(!service.release(&binding, &aborted_copy));
	NetRef after_abort = net.interfaces.push({ });
	assert(net.interfaces.erase(after_abort));

	// Independent plans must coexist; revoking one cannot expose the other's
	// detached backing to ordinary allocation or invalidate its spend authority.
	StableSlotReservation{InterfacePort} left_plan;
	StableSlotReservation{InterfacePort} right_plan;
	assert(service.reserve(&binding, 2, &left_plan));
	assert(service.reserve(&binding, 2, &right_plan));
	assert(service.lifecycle(&binding, &reserved, &reported_ledger_bytes));
	assert(reserved == 4);
	NetRef left_live;
	NetRef right_live;
	assert(service.spend(&binding, &left_plan, { }, &left_live));
	assert(service.spend(&binding, &right_plan, { }, &right_live));
	assert(left_live != right_live);
	StableSlotReservation{InterfacePort} revoked_left = left_plan;
	assert(service.release(&binding, &left_plan));
	assert(!service.release(&binding, &revoked_left));
	assert(service.lifecycle(&binding, &reserved, &reported_ledger_bytes));
	assert(reserved == 1);
	NetRef concurrent_ordinary = net.interfaces.push({ });
	NetRef right_remaining;
	assert(service.spend(&binding, &right_plan, { }, &right_remaining));
	assert(right_remaining != concurrent_ordinary && right_remaining != left_live
		&& right_remaining != right_live && concurrent_ordinary != left_live
		&& concurrent_ordinary != right_live);
	assert(service.release(&binding, &right_plan));
	assert(service.lifecycle(&binding, &reserved, &reported_ledger_bytes));
	assert(reserved == 0);
	assert(net.interfaces.erase(left_live));
	assert(net.interfaces.erase(right_live));
	assert(net.interfaces.erase(concurrent_ordinary));
	assert(net.interfaces.erase(right_remaining));

	// Service ownership is an authority gate; another service cannot consume
	// or release a handle from this binding.
	StableSlotReservationService{InterfacePort} second_service;
	usz second_table_bytes = 2 * (usz)StableSlotReservationRecord{InterfacePort}::size;
	usz second_ledger_bytes = 2 * entry_bytes;
	assert(second_service.init(mem, 2, second_table_bytes + second_ledger_bytes));
	StableSlotReservationBinding{InterfacePort} second_binding;
	assert(second_service.bind_arena(&second.interfaces, 2, second_ledger_bytes,
		&second_binding));
	StableSlotReservationBinding{InterfacePort} wrong_binding = binding;
	StableSlotReservation{InterfacePort} wrong_handle;
	usz wrong_reserved;
	usz wrong_ledger_bytes;
	assert(!second_service.unbind_arena(&wrong_binding));
	assert(!second_service.reserve(&wrong_binding, 1, &wrong_handle));
	assert(!second_service.lifecycle(&wrong_binding,
		&wrong_reserved, &wrong_ledger_bytes));
	StableSlotReservation{InterfacePort} cross_owner;
	assert(service.reserve(&binding, 1, &cross_owner));
	NetRef wrong_ref;
	assert(!second_service.spend(&second_binding, &cross_owner, { }, &wrong_ref));
	assert(!second_service.release(&second_binding, &cross_owner));
	assert(service.release(&binding, &cross_owner));

	// Rebinding reuses a bounded record with a new generation.
	StableSlotReservation{InterfacePort} stale;
	assert(service.reserve(&binding, 1, &stale));
	StableSlotReservation{InterfacePort} stale_copy = stale;
	assert(service.release(&binding, &stale));
	assert(service.unbind_arena(&binding));
	assert(service.bind_arena(&net.interfaces, 2, 2 * entry_bytes, &binding));
	NetRef rejected;
	assert(!service.spend(&binding, &stale_copy, { }, &rejected));
	for (usz cycle = 0; cycle < 8; cycle++)
	{
		assert(service.unbind_arena(&binding));
		assert(service.metadata_bytes == record_table_bytes);
		assert(service.bind_arena(&net.interfaces, 2, 2 * entry_bytes, &binding));
		assert(service.metadata_bytes == record_table_bytes + 2 * entry_bytes);
	}
	assert(service.unbind_arena(&binding));
	assert(second_service.unbind_arena(&second_binding));
	service.free();
	second_service.free();
	assert(!service.spend(&binding, &stale_copy, { }, &rejected));
}

fn void net_validator_accepts_a_fully_wired_fan_and_boundaries() @test
{
	Net net;
	net.init();
	defer net.free();

	NetRef fan = add_fan(&net);
	Node* node = net.nodes.get_ref(fan);
	connect(&net, node.agent.fan.principal, add_external_port(&net, CHILD));
	connect(&net, node.agent.fan.left, add_external_port(&net, PARENT));
	connect(&net, node.agent.fan.right, add_external_port(&net, CHILD));

	assert(delta_net_abstract_machine::validate_net(&net));
}

fn void net_validator_rejects_a_dangling_wire_endpoint() @test
{
	Net net;
	net.init();
	defer net.free();

	NetRef fan = add_fan(&net);
	Node* node = net.nodes.get_ref(fan);
	NetRef external_principal = add_external_port(&net);
	connect(&net, node.agent.fan.principal, external_principal);
	net.ports.get_ref(external_principal).polarity = CHILD;
	connect(&net, node.agent.fan.left, add_external_port(&net, PARENT));
	connect(&net, node.agent.fan.right, add_external_port(&net, CHILD));
	net.ports.erase(external_principal);

	assert(!delta_net_abstract_machine::validate_net(&net));
}

fn void net_validator_rejects_an_invalid_node_port_slot() @test
{
	Net net;
	net.init();
	defer net.free();

	NetRef fan = add_fan(&net);
	Node* node = net.nodes.get_ref(fan);
	connect(&net, node.agent.fan.principal, add_external_port(&net, CHILD));
	connect(&net, node.agent.fan.left, add_external_port(&net, PARENT));
	connect(&net, node.agent.fan.right, add_external_port(&net, CHILD));
	node.agent.fan.left = node.agent.fan.principal;

	assert(!delta_net_abstract_machine::validate_net(&net));
}

fn void net_validator_rejects_replicator_auxiliary_with_principal_polarity() @test
{
	Net net;
	net.init();
	defer net.free();

	NetRef replicator = add_replicator(&net, 0, 2);
	Node* node = net.nodes.get_ref(replicator);
	connect(&net, node.agent.replicator.principal, add_external_port(&net, PARENT));
	NetRef mutated_auxiliary = node.agent.replicator.auxiliaries[0];
	NetRef mutated_boundary = add_external_port(&net, CHILD);
	connect(&net, mutated_auxiliary, mutated_boundary);
	for (usz index = 1; index < node.agent.replicator.auxiliaries.len; index++)
	{
		connect(
			&net,
			node.agent.replicator.auxiliaries[index],
			add_external_port(&net, CHILD)
		);
	}
	assert(delta_net_abstract_machine::validate_net(&net));

	net.ports.get_ref(mutated_auxiliary).polarity = CHILD;
	net.ports.get_ref(mutated_boundary).polarity = PARENT;

	assert(!delta_net_abstract_machine::validate_net(&net));
}

fn void graph_constructors_populate_owned_ports_and_metadata() @test
{
	Net net;
	net.init();
	defer net.free();

	NetRef fan_id = delta_net_abstract_machine::new_fan(&net);
	NetRef eraser_id = delta_net_abstract_machine::new_eraser(&net);
	long[] deltas = mem::alloc_array(long, 2);
	defer mem::free(deltas);
	deltas[0] = -1;
	deltas[1] = 2;
	NetRef replicator_id = delta_net_abstract_machine::new_replicator(
		&net, 4, deltas, UNKNOWN, PARENT);
	NetRef root_id = delta_net_abstract_machine::new_interface(&net, ROOT, "");
	NetRef free_id = delta_net_abstract_machine::new_interface(
		&net, FREE_VARIABLE, "x");
	assert(net.ports.get_ref(net.interfaces.get_ref(root_id).port).polarity
		== CHILD);
	assert(net.ports.get_ref(net.interfaces.get_ref(free_id).port).polarity
		== PARENT);

	Node* fan = net.nodes.get_ref(fan_id);
	assert(fan.type == FAN);
	assert(net.ports.get_ref(fan.agent.fan.principal).node_id == fan_id);
	assert(net.ports.get_ref(fan.agent.fan.left).slot.type == LEFT);
	assert(net.ports.get_ref(fan.agent.fan.right).slot.type == RIGHT);
	assert(net.ports.get_ref(fan.agent.fan.principal).polarity == PARENT);
	assert(net.ports.get_ref(fan.agent.fan.left).polarity == CHILD);
	assert(net.ports.get_ref(fan.agent.fan.right).polarity == PARENT);

	Node* eraser = net.nodes.get_ref(eraser_id);
	assert(eraser.type == ERASER);
	assert(net.ports.get_ref(eraser.agent.eraser.principal).node_id == eraser_id);

	Node* replicator = net.nodes.get_ref(replicator_id);
	assert(replicator.type == REPLICATOR);
	assert(replicator.agent.replicator.delta_level == 4);
	assert(replicator.agent.replicator.status == UNKNOWN);
	assert(net.ports.get_ref(replicator.agent.replicator.principal).polarity
		== PARENT);
	assert(replicator.agent.replicator.auxiliaries.len == 2);
	foreach (idx, auxiliary : replicator.agent.replicator.auxiliaries)
	{
		Port* port = net.ports.get_ref(auxiliary);
		assert(port.node_id == replicator_id);
		assert(port.slot.type == AUXILIARY);
		assert(port.slot.properties.has_value);
		assert(port.slot.properties.value.position == (usz)idx);
		assert(port.slot.properties.value.delta_level == deltas[idx]);
		assert(port.polarity == CHILD);
	}

	assert(!net.interfaces.get_ref(root_id).name.has_value);
	assert(net.interfaces.get_ref(free_id).name.has_value);
	assert(net.interfaces.get_ref(free_id).name.value == "x");
}

fn void wire_mutations_preserve_endpoint_back_references() @test
{
	Net net;
	net.init();
	defer net.free();

	NetRef first = delta_net_abstract_machine::new_eraser(&net);
	NetRef second = delta_net_abstract_machine::new_eraser(&net);
	NetRef third = delta_net_abstract_machine::new_eraser(&net);
	NetRef fourth = delta_net_abstract_machine::new_eraser(&net);
	NetRef first_port = principal(&net, first);
	NetRef second_port = principal(&net, second);
	NetRef third_port = principal(&net, third);
	NetRef fourth_port = principal(&net, fourth);
	net.ports.get_ref(second_port).polarity = PARENT;
	net.ports.get_ref(fourth_port).polarity = PARENT;

	NetRef first_wire = delta_net_abstract_machine::connect(
		&net, first_port, second_port);
	NetRef second_wire = delta_net_abstract_machine::connect(
		&net, third_port, fourth_port);
	assert(delta_net_abstract_machine::other_endpoint(
		&net, first_wire, first_port) == second_port);

	NetRef surviving_wire = delta_net_abstract_machine::splice(
		&net, second_port, third_port);
	assert(surviving_wire == first_wire);
	assert(!net.wires.contains_ref(second_wire));
	assert(wire_connects(&net, surviving_wire, first_port, fourth_port));
	assert(net.ports.get_ref(first_port).wire_id == surviving_wire);
	assert(net.ports.get_ref(fourth_port).wire_id == surviving_wire);
	assert(net.ports.get_ref(second_port).wire_id
		== delta_net_abstract_machine::INVALID_NET_REF);
	assert(net.ports.get_ref(third_port).wire_id
		== delta_net_abstract_machine::INVALID_NET_REF);

	delta_net_abstract_machine::disconnect(&net, surviving_wire);
	assert(net.wires.is_empty());
	assert(net.ports.get_ref(first_port).wire_id
		== delta_net_abstract_machine::INVALID_NET_REF);
	assert(net.ports.get_ref(fourth_port).wire_id
		== delta_net_abstract_machine::INVALID_NET_REF);
}

fn void destroy_node_removes_owned_ports_and_incident_wires() @test
{
	Net net;
	net.init();
	defer net.free();

	NetRef fan = delta_net_abstract_machine::new_fan(&net);
	NetRef eraser = delta_net_abstract_machine::new_eraser(&net);
	NetRef fan_principal = principal(&net, fan);
	NetRef eraser_principal = principal(&net, eraser);
	delta_net_abstract_machine::connect(&net, fan_principal, eraser_principal);

	delta_net_abstract_machine::destroy_node(&net, fan);

	assert(!net.nodes.contains_ref(fan));
	assert(net.nodes.contains_ref(eraser));
	assert(net.ports.len() == 1);
	assert(net.wires.is_empty());
	assert(net.ports.get_ref(eraser_principal).wire_id
		== delta_net_abstract_machine::INVALID_NET_REF);

	delta_net_abstract_machine::destroy_node(&net, eraser);
	assert(net.nodes.is_empty());
	assert(net.ports.is_empty());
}

fn void net_validator_rejects_equal_endpoint_polarities() @test
{
	Net net;
	net.init();
	defer net.free();

	NetRef first = add_external_port(&net, PARENT);
	NetRef second = add_external_port(&net, PARENT);
	connect(&net, first, second);

	assert(!delta_net_abstract_machine::validate_net(&net));
}

fn void port_clones_copy_semantics_but_not_connections() @test
{
	Net net;
	net.init();
	defer net.free();

	long[] deltas = mem::alloc_array(long, 2);
	defer mem::free(deltas);
	deltas[0] = -3;
	deltas[1] = 5;
	NetRef source_node = delta_net_abstract_machine::new_replicator(
		&net, 7, deltas, UNKNOWN, PARENT);
	NetRef target_node = delta_net_abstract_machine::new_eraser(&net);
	NetRef interface_id = delta_net_abstract_machine::new_interface(
		&net, FREE_VARIABLE, "clone-source");
	NetRef interface_port = net.interfaces.get_ref(interface_id).port;
	NetRef[] sources =
		net.nodes.get_ref(source_node).agent.replicator.auxiliaries;
	NetRef source_wire = delta_net_abstract_machine::connect(
		&net, sources[0], interface_port);

	NetRef single_clone = delta_net_abstract_machine::clone_port(
		&net, sources[0], target_node);
	Port* source = net.ports.get_ref(sources[0]);
	Port* clone = net.ports.get_ref(single_clone);
	assert(clone.node_id == target_node);
	assert(clone.wire_id == delta_net_abstract_machine::INVALID_NET_REF);
	assert(clone.slot.type == source.slot.type);
	assert(clone.slot.properties.has_value);
	assert(clone.slot.properties.value.position
		== source.slot.properties.value.position);
	assert(clone.slot.properties.value.delta_level
		== source.slot.properties.value.delta_level);
	assert(clone.polarity == source.polarity);
	assert(source.wire_id == source_wire);

	NetRef[] clones = delta_net_abstract_machine::clone_ports(
		&net, sources, target_node);
	defer mem::free(clones);
	assert(clones.len == sources.len);
	foreach (idx, clone_id : clones)
	{
		Port* original = net.ports.get_ref(sources[idx]);
		Port* copied = net.ports.get_ref(clone_id);
		assert(clone_id != sources[idx]);
		assert(copied.node_id == target_node);
		assert(copied.wire_id
			== delta_net_abstract_machine::INVALID_NET_REF);
		assert(copied.slot.type == original.slot.type);
		assert(copied.slot.properties.has_value
			== original.slot.properties.has_value);
		assert(copied.slot.properties.value.delta_level
			== original.slot.properties.value.delta_level);
		assert(copied.polarity == original.polarity);
	}
}

fn void net_validator_rejects_an_ownerless_connected_port() @test
{
	Net net;
	net.init();
	defer net.free();

	NetRef root = delta_net_abstract_machine::new_interface(&net, ROOT, "");
	NetRef free = delta_net_abstract_machine::new_interface(
		&net, FREE_VARIABLE, "ownerless-peer"
	);
	NetRef root_port = net.interfaces.get_ref(root).port;
	NetRef free_port = net.interfaces.get_ref(free).port;
	delta_net_abstract_machine::connect(&net, root_port, free_port);
	assert(delta_net_abstract_machine::validate_net(&net));

	net.interfaces.erase(root);
	assert(!delta_net_abstract_machine::validate_net(&net));
}

fn void net_validator_rejects_practical_storage_type_mismatch() @test
{
	Net net;
	net.init();
	defer net.free();

	LayoutHandle backing_layout = register_shared_layout(
		&net, (mitos::TypeId)41, "NodeTestBackingType"
	);
	(void)register_shared_layout(
		&net, (mitos::TypeId)42, "NodeTestAdvertisedType"
	);
	char[16] bytes;
	foreach (index, &byte : bytes) *byte = (char)index;
	StorageHandle storage =
		allocate_shared_storage(&net, backing_layout, bytes[..], 8);
	NetRef value = delta_net_abstract_machine::new_practical_agent(
		&net, ARRAY_AGENT, 0, 0, 41
	);
	PracticalAgent* practical = &net.nodes.get_ref(value).agent.practical;
	assert(delta_net_abstract_machine::practical_agent_take_storage(
		&net, value, &storage, 2, 8
	));
	delta_net_abstract_machine::connect(
		&net, practical.principal, add_external_port(&net, CHILD)
	);
	assert(delta_net_abstract_machine::validate_net(&net));

	practical.type_id = 42;
	assert(!delta_net_abstract_machine::validate_net(&net));
}

fn void net_validator_rejects_practical_storage_stride_mismatch() @test
{
	Net net;
	net.init();
	defer net.free();

	LayoutHandle layout = register_shared_layout(
		&net, (mitos::TypeId)43, "NodeTestStride"
	);
	char[16] bytes;
	foreach (index, &byte : bytes) *byte = (char)(index + 1);
	StorageHandle storage =
		allocate_shared_storage(&net, layout, bytes[..], 8);
	NetRef value = delta_net_abstract_machine::new_practical_agent(
		&net, ARRAY_AGENT, 0, 0, 43
	);
	PracticalAgent* practical = &net.nodes.get_ref(value).agent.practical;
	assert(delta_net_abstract_machine::practical_agent_take_storage(
		&net, value, &storage, 2, 8
	));
	delta_net_abstract_machine::connect(
		&net, practical.principal, add_external_port(&net, CHILD)
	);
	assert(delta_net_abstract_machine::validate_net(&net));

	// Preserve the same total byte length while advertising a different layout.
	practical.storage_count = 4;
	practical.storage_stride = 4;
	assert(!delta_net_abstract_machine::validate_net(&net));
}

fn void net_validator_rejects_dual_practical_payload_authority() @test
{
	Net net;
	net.init();
	defer net.free();

	LayoutHandle layout = register_shared_layout(
		&net, (mitos::TypeId)44, "NodeTestDualPayload"
	);
	char[8] bytes;
	foreach (index, &byte : bytes) *byte = (char)(index + 3);
	StorageHandle storage =
		allocate_shared_storage(&net, layout, bytes[..], 8);
	NetRef value = delta_net_abstract_machine::new_practical_agent(
		&net, ARRAY_AGENT, 0, 0, 44
	);
	PracticalAgent* practical = &net.nodes.get_ref(value).agent.practical;
	assert(delta_net_abstract_machine::practical_agent_take_storage(
		&net, value, &storage, 1, 8
	));
	delta_net_abstract_machine::connect(
		&net, practical.principal, add_external_port(&net, CHILD)
	);
	assert(delta_net_abstract_machine::validate_net(&net));

	practical.text = "conflicting-payload".copy(mem);
	practical.owns_text = true;
	assert(!delta_net_abstract_machine::validate_net(&net));
}

fn void practical_storage_attachment_consumes_one_owner_lease() @test
{
	Net net;
	net.init();
	defer net.free();

	LayoutHandle layout = register_shared_layout(
		&net, (mitos::TypeId)45, "NodeTestUniqueLease"
	);
	char[8] bytes;
	foreach (index, &byte : bytes) *byte = (char)(index + 5);
	StorageHandle source =
		allocate_shared_storage(&net, layout, bytes[..], 8);
	StorageHandle copied_alias = source;
	NetRef first = delta_net_abstract_machine::new_practical_agent(
		&net, ARRAY_AGENT, 0, 0, 45
	);
	NetRef second = delta_net_abstract_machine::new_practical_agent(
		&net, ARRAY_AGENT, 0, 0, 45
	);
	PracticalAgent* first_value = &net.nodes.get_ref(first).agent.practical;
	PracticalAgent* second_value = &net.nodes.get_ref(second).agent.practical;
	assert(delta_net_abstract_machine::practical_agent_take_storage(
		&net, first, &source, 1, 8
	));
	assert(source == mitos_storage::INVALID_STORAGE_HANDLE);
	assert(!delta_net_abstract_machine::practical_agent_take_storage(
		&net, second, &copied_alias, 1, 8
	));
	delta_net_abstract_machine::connect(
		&net, first_value.principal, add_external_port(&net, CHILD)
	);
	delta_net_abstract_machine::connect(
		&net, second_value.principal, add_external_port(&net, CHILD)
	);
	assert(delta_net_abstract_machine::validate_net(&net));

	// Deliberately duplicate the still-live attached owner at the validation
	// boundary. Each node is individually well-formed; only owner uniqueness
	// makes the combined net invalid.
	second_value.storage = first_value.storage;
	second_value.storage_policy = first_value.storage_policy;
	second_value.storage_count = first_value.storage_count;
	second_value.storage_stride = first_value.storage_stride;
	assert(!delta_net_abstract_machine::validate_net(&net));

	// Restore single ownership before cleanup so the lease is released once.
	second_value.storage = mitos_storage::INVALID_STORAGE_HANDLE;
	second_value.storage_policy = COPY_TRIVIAL;
	second_value.storage_count = 0;
	second_value.storage_stride = 0;
	assert(delta_net_abstract_machine::validate_net(&net));
}

fn void identical_live_storage_owner_alias_pair_is_rejected_atomically() @test
{
	Net net;
	net.init();
	defer net.free();

	mitos::TypeId array_type = (mitos::TypeId)55;
	LayoutHandle layout = register_shared_layout(
		&net, array_type, "NodeTestIdenticalLiveOwnerAliasPair"
	);
	char[16] bytes;
	foreach (index, &byte : bytes) *byte = (char)(index + 61);
	StorageHandle source =
		allocate_shared_storage(&net, layout, bytes[..], 8);
	NetRef first = delta_net_abstract_machine::new_practical_agent(
		&net, ARRAY_AGENT, 0, 0, (uint)array_type
	);
	NetRef second = delta_net_abstract_machine::new_practical_agent(
		&net, ARRAY_AGENT, 0, 0, (uint)array_type
	);
	PracticalAgent* first_value = &net.nodes.get_ref(first).agent.practical;
	PracticalAgent* second_value = &net.nodes.get_ref(second).agent.practical;
	assert(delta_net_abstract_machine::practical_agent_take_storage(
		&net, first, &source, 2, 8
	));
	assert(source == mitos_storage::INVALID_STORAGE_HANDLE);
	second_value.storage = first_value.storage;
	second_value.storage_policy = first_value.storage_policy;
	second_value.storage_count = first_value.storage_count;
	second_value.storage_stride = first_value.storage_stride;
	net.ports.get_ref(second_value.principal).polarity = CHILD;
	NetRef active_wire = delta_net_abstract_machine::connect(
		&net, first_value.principal, second_value.principal
	);
	assert(!delta_net_abstract_machine::validate_net(&net));

	PracticalAgent first_before = *first_value;
	PracticalAgent second_before = *second_value;
	Port first_port_before = *net.ports.get_ref(first_before.principal);
	Port second_port_before = *net.ports.get_ref(second_before.principal);
	Wire wire_before = *net.wires.get_ref(active_wire);
	usz node_count = net.nodes.len();
	usz port_count = net.ports.len();
	usz wire_count = net.wires.len();
	usz interface_count = net.interfaces.len();
	SlotId node_next = net.nodes.next_id;
	SlotId port_next = net.ports.next_id;
	SlotId wire_next = net.wires.next_id;
	SlotId interface_next = net.interfaces.next_id;
	mitos_storage::StorageMetadata metadata;
	assert(mitos_storage::storage_metadata(
		&net.storage, first_before.storage, &metadata
	) == STORAGE_OK);
	assert(metadata.owner_count == 1);

	assert(!delta_net_abstract_machine::interact(&net, active_wire));

	assert(net.nodes.len() == node_count);
	assert(net.ports.len() == port_count);
	assert(net.wires.len() == wire_count);
	assert(net.interfaces.len() == interface_count);
	assert(net.nodes.next_id == node_next);
	assert(net.ports.next_id == port_next);
	assert(net.wires.next_id == wire_next);
	assert(net.interfaces.next_id == interface_next);
	assert_practical_preserved(&net, first, ARRAY_AGENT, first_before);
	assert_practical_preserved(&net, second, ARRAY_AGENT, second_before);
	assert_port_preserved(&net, first_before.principal, first_port_before);
	assert_port_preserved(&net, second_before.principal, second_port_before);
	assert_wire_preserved(&net, active_wire, wire_before);
	assert(mitos_storage::storage_metadata(
		&net.storage, first_before.storage, &metadata
	) == STORAGE_OK);
	assert(metadata.owner_count == 1);

	// Restore the deliberately forged alias before the single real owner frees.
	second_value.storage = mitos_storage::INVALID_STORAGE_HANDLE;
	second_value.storage_policy = COPY_TRIVIAL;
	second_value.storage_count = 0;
	second_value.storage_stride = 0;
	assert(delta_net_abstract_machine::validate_net(&net));
}

fn void unequal_stored_array_payloads_preserve_the_active_pair() @test
{
	Net net;
	net.init();
	defer net.free();

	LayoutHandle layout = register_shared_layout(
		&net, (mitos::TypeId)46, "NodeTestUnequalArrayPair"
	);
	char[16] left_bytes;
	char[16] right_bytes;
	foreach (index, &byte : left_bytes) *byte = (char)(index + 11);
	foreach (index, &byte : right_bytes) *byte = (char)(index + 11);
	right_bytes[15] = (char)99;
	StorageHandle left_storage =
		allocate_shared_storage(&net, layout, left_bytes[..], 8);
	StorageHandle right_storage =
		allocate_shared_storage(&net, layout, right_bytes[..], 8);
	NetRef left = delta_net_abstract_machine::new_practical_agent(
		&net, ARRAY_AGENT, 0, 0, 46
	);
	NetRef right = delta_net_abstract_machine::new_practical_agent(
		&net, ARRAY_AGENT, 0, 0, 46
	);
	PracticalAgent* left_value = &net.nodes.get_ref(left).agent.practical;
	PracticalAgent* right_value = &net.nodes.get_ref(right).agent.practical;
	assert(delta_net_abstract_machine::practical_agent_take_storage(
		&net, left, &left_storage, 2, 8
	));
	assert(delta_net_abstract_machine::practical_agent_take_storage(
		&net, right, &right_storage, 2, 8
	));
	net.ports.get_ref(right_value.principal).polarity = CHILD;
	NetRef active_wire = delta_net_abstract_machine::connect(
		&net, left_value.principal, right_value.principal
	);
	assert(delta_net_abstract_machine::validate_net(&net));

	assert(!delta_net_abstract_machine::interact(&net, active_wire));
	assert(net.nodes.contains_ref(left));
	assert(net.nodes.contains_ref(right));
	assert(net.wires.contains_ref(active_wire));
	assert(delta_net_abstract_machine::validate_net(&net));
}

fn void equal_stored_array_payloads_consume_the_pair_and_release_leases() @test
{
	Net net;
	net.init();
	defer net.free();

	LayoutHandle layout = register_shared_layout(
		&net, (mitos::TypeId)47, "NodeTestEqualArrayPair"
	);
	char[16] bytes;
	foreach (index, &byte : bytes) *byte = (char)(index + 19);
	StorageHandle left_storage =
		allocate_shared_storage(&net, layout, bytes[..], 8);
	StorageHandle right_storage =
		allocate_shared_storage(&net, layout, bytes[..], 8);
	NetRef left = delta_net_abstract_machine::new_practical_agent(
		&net, ARRAY_AGENT, 0, 0, 47
	);
	NetRef right = delta_net_abstract_machine::new_practical_agent(
		&net, ARRAY_AGENT, 0, 0, 47
	);
	PracticalAgent* left_value = &net.nodes.get_ref(left).agent.practical;
	PracticalAgent* right_value = &net.nodes.get_ref(right).agent.practical;
	assert(delta_net_abstract_machine::practical_agent_take_storage(
		&net, left, &left_storage, 2, 8
	));
	assert(delta_net_abstract_machine::practical_agent_take_storage(
		&net, right, &right_storage, 2, 8
	));
	StorageHandle retired_left = left_value.storage;
	StorageHandle retired_right = right_value.storage;
	net.ports.get_ref(right_value.principal).polarity = CHILD;
	NetRef active_wire = delta_net_abstract_machine::connect(
		&net, left_value.principal, right_value.principal
	);
	assert(delta_net_abstract_machine::validate_net(&net));

	assert(delta_net_abstract_machine::interact(&net, active_wire));
	assert(!net.nodes.contains_ref(left));
	assert(!net.nodes.contains_ref(right));
	assert(!net.wires.contains_ref(active_wire));
	mitos_storage::StorageMetadata metadata;
	assert(mitos_storage::storage_metadata(
		&net.storage, retired_left, &metadata
	) == STORAGE_INVALID_HANDLE);
	assert(mitos_storage::storage_metadata(
		&net.storage, retired_right, &metadata
	) == STORAGE_INVALID_HANDLE);
	assert(delta_net_abstract_machine::validate_net(&net));
}

fn void destroying_a_stored_array_releases_its_lease_immediately() @test
{
	Net net;
	net.init();
	defer net.free();

	LayoutHandle layout = register_shared_layout(
		&net, (mitos::TypeId)48, "NodeTestDestroyArray"
	);
	char[8] bytes;
	foreach (index, &byte : bytes) *byte = (char)(index + 23);
	StorageHandle storage =
		allocate_shared_storage(&net, layout, bytes[..], 8);
	NetRef value = delta_net_abstract_machine::new_practical_agent(
		&net, ARRAY_AGENT, 0, 0, 48
	);
	assert(delta_net_abstract_machine::practical_agent_take_storage(
		&net, value, &storage, 1, 8
	));
	StorageHandle retired =
		net.nodes.get_ref(value).agent.practical.storage;

	delta_net_abstract_machine::destroy_node(&net, value);

	assert(!net.nodes.contains_ref(value));
	mitos_storage::StorageMetadata metadata;
	assert(mitos_storage::storage_metadata(
		&net.storage, retired, &metadata
	) == STORAGE_INVALID_HANDLE);
	assert(delta_net_abstract_machine::validate_net(&net));
}

fn void storage_attachment_rejects_scalar_and_foreign_refs_without_consuming_source() @test
{
	Net net;
	net.init();
	defer net.free();
	Net foreign_net;
	foreign_net.init();
	defer foreign_net.free();

	LayoutHandle layout = register_shared_layout(
		&net, (mitos::TypeId)49, "NodeTestRejectedAttachment"
	);
	char[8] bytes;
	foreach (index, &byte : bytes) *byte = (char)(index + 29);
	StorageHandle source =
		allocate_shared_storage(&net, layout, bytes[..], 8);
	StorageHandle source_lease = source;
	NetRef scalar = delta_net_abstract_machine::new_practical_agent(
		&net, I64_AGENT, 0, 0, 49
	);
	NetRef foreign = delta_net_abstract_machine::new_practical_agent(
		&foreign_net, ARRAY_AGENT, 0, 0, 49
	);
	delta_net_abstract_machine::destroy_node(&foreign_net, foreign);
	foreign = delta_net_abstract_machine::new_practical_agent(
		&foreign_net, ARRAY_AGENT, 0, 0, 49
	);
	assert(foreign.id == scalar.id);
	assert(foreign != scalar);
	assert(!net.nodes.contains_ref(foreign));

	assert(!delta_net_abstract_machine::practical_agent_take_storage(
		&net, scalar, &source, 1, 8
	));
	assert(source == source_lease);
	mitos_storage::StorageMetadata metadata;
	assert(mitos_storage::storage_metadata(
		&net.storage, source, &metadata
	) == STORAGE_OK);
	assert(!delta_net_abstract_machine::practical_agent_take_storage(
		&net, foreign, &source, 1, 8
	));
	assert(source == source_lease);
	assert(mitos_storage::storage_metadata(
		&net.storage, source, &metadata
	) == STORAGE_OK);
}

fn void string_and_array_storage_kinds_reject_cross_attachment_and_validation() @test
{
	Net net;
	net.init();
	defer net.free();

	LayoutHandle string_layout = register_shared_layout(
		&net,
		mitos::TYPE_ID_STRING,
		"NodeTestCanonicalString",
		mitos::TYPE_ID_INVALID,
		1
	);
	mitos::TypeId array_type = (mitos::TypeId)52;
	LayoutHandle array_layout = register_shared_layout(
		&net, array_type, "NodeTestCanonicalI64Array"
	);
	char[4] string_bytes = { 'm', 'i', 't', 'o' };
	char[8] array_bytes;
	foreach (index, &byte : array_bytes) *byte = (char)(index + 37);
	StorageHandle string_source = allocate_shared_storage(
		&net, string_layout, string_bytes[..], 1
	);
	StorageHandle array_source = allocate_shared_storage(
		&net, array_layout, array_bytes[..], 8
	);
	StorageHandle original_string_source = string_source;
	StorageHandle original_array_source = array_source;
	NetRef string_node = delta_net_abstract_machine::new_practical_agent(
		&net, STRING_AGENT, 0, 0, (uint)mitos::TYPE_ID_STRING
	);
	NetRef array_node = delta_net_abstract_machine::new_practical_agent(
		&net, ARRAY_AGENT, 0, 0, (uint)array_type
	);

	assert(!delta_net_abstract_machine::practical_agent_take_storage(
		&net, string_node, &array_source, 1, 8
	));
	assert(array_source == original_array_source);
	mitos_storage::StorageMetadata metadata;
	assert(mitos_storage::storage_metadata(
		&net.storage, array_source, &metadata
	) == STORAGE_OK);
	assert(metadata.owner_count == 1);
	assert(metadata.kind == LAYOUT_SEQUENCE);
	assert(metadata.element_type == mitos::TYPE_ID_I64);
	assert(!delta_net_abstract_machine::practical_agent_take_storage(
		&net, array_node, &string_source, string_bytes.len, 1
	));
	assert(string_source == original_string_source);
	assert(mitos_storage::storage_metadata(
		&net.storage, string_source, &metadata
	) == STORAGE_OK);
	assert(metadata.owner_count == 1);
	assert(metadata.type_id == mitos::TYPE_ID_STRING);
	assert(metadata.kind == LAYOUT_SEQUENCE);
	assert(metadata.element_type == mitos::TYPE_ID_INVALID);

	assert(delta_net_abstract_machine::practical_agent_take_storage(
		&net, string_node, &string_source, string_bytes.len, 1
	));
	assert(delta_net_abstract_machine::practical_agent_take_storage(
		&net, array_node, &array_source, 1, 8
	));
	assert(string_source == mitos_storage::INVALID_STORAGE_HANDLE);
	assert(array_source == mitos_storage::INVALID_STORAGE_HANDLE);
	PracticalAgent* string_value =
		&net.nodes.get_ref(string_node).agent.practical;
	PracticalAgent* array_value =
		&net.nodes.get_ref(array_node).agent.practical;
	delta_net_abstract_machine::connect(
		&net, string_value.principal, add_external_port(&net, CHILD)
	);
	delta_net_abstract_machine::connect(
		&net, array_value.principal, add_external_port(&net, CHILD)
	);
	assert(delta_net_abstract_machine::validate_net(&net));

	net.nodes.get_ref(string_node).type = ARRAY_AGENT;
	assert(!delta_net_abstract_machine::validate_net(&net));
	net.nodes.get_ref(string_node).type = STRING_AGENT;
	assert(delta_net_abstract_machine::validate_net(&net));
	net.nodes.get_ref(array_node).type = STRING_AGENT;
	assert(!delta_net_abstract_machine::validate_net(&net));
	net.nodes.get_ref(array_node).type = ARRAY_AGENT;
	assert(delta_net_abstract_machine::validate_net(&net));
}


fn void inline_and_stored_strings_compare_by_immutable_bytes() @test
{
	Net equal_net;
	equal_net.init();
	defer equal_net.free();
	LayoutHandle equal_layout = register_shared_layout(
		&equal_net,
		mitos::TYPE_ID_STRING,
		"NodeTestMixedEqualString",
		mitos::TYPE_ID_INVALID,
		1
	);
	char[5] equal_bytes = { 'm', 'i', 't', 'o', 's' };
	StorageHandle equal_source = allocate_shared_storage(
		&equal_net, equal_layout, equal_bytes[..], 1
	);
	NetRef inline_equal = delta_net_abstract_machine::new_practical_agent(
		&equal_net, STRING_AGENT, 0, 0, (uint)mitos::TYPE_ID_STRING
	);
	NetRef stored_equal = delta_net_abstract_machine::new_practical_agent(
		&equal_net, STRING_AGENT, 0, 0, (uint)mitos::TYPE_ID_STRING
	);
	PracticalAgent* inline_value =
		&equal_net.nodes.get_ref(inline_equal).agent.practical;
	PracticalAgent* stored_value =
		&equal_net.nodes.get_ref(stored_equal).agent.practical;
	inline_value.text = "mitos".copy(mem);
	inline_value.owns_text = true;
	assert(inline_value.storage_policy == COPY_TRIVIAL);
	assert(delta_net_abstract_machine::practical_agent_take_storage(
		&equal_net, stored_equal, &equal_source, equal_bytes.len, 1
	));
	StorageHandle retired = stored_value.storage;
	equal_net.ports.get_ref(stored_value.principal).polarity = CHILD;
	NetRef equal_wire = delta_net_abstract_machine::connect(
		&equal_net, inline_value.principal, stored_value.principal
	);
	assert(delta_net_abstract_machine::validate_net(&equal_net));
	equal_net.nodes.get_ref(inline_equal).type = ARRAY_AGENT;
	equal_net.nodes.get_ref(stored_equal).type = ARRAY_AGENT;
	assert(!delta_net_abstract_machine::validate_net(&equal_net));
	assert(!delta_net_abstract_machine::interact(&equal_net, equal_wire));
	assert(equal_net.nodes.contains_ref(inline_equal));
	assert(equal_net.nodes.contains_ref(stored_equal));
	assert(equal_net.wires.contains_ref(equal_wire));
	equal_net.nodes.get_ref(inline_equal).type = STRING_AGENT;
	equal_net.nodes.get_ref(stored_equal).type = STRING_AGENT;
	assert(delta_net_abstract_machine::validate_net(&equal_net));
	assert(delta_net_abstract_machine::interact(&equal_net, equal_wire));
	assert(!equal_net.nodes.contains_ref(inline_equal));
	assert(!equal_net.nodes.contains_ref(stored_equal));
	assert(!equal_net.wires.contains_ref(equal_wire));
	assert(mitos_storage::storage_metadata(
		&equal_net.storage, retired, null
	) == STORAGE_INVALID_HANDLE);
	assert(delta_net_abstract_machine::validate_net(&equal_net));

	Net unequal_net;
	unequal_net.init();
	defer unequal_net.free();
	LayoutHandle unequal_layout = register_shared_layout(
		&unequal_net,
		mitos::TYPE_ID_STRING,
		"NodeTestMixedUnequalString",
		mitos::TYPE_ID_INVALID,
		1
	);
	char[5] unequal_bytes = { 'm', 'i', 't', 'o', 's' };
	StorageHandle unequal_source = allocate_shared_storage(
		&unequal_net, unequal_layout, unequal_bytes[..], 1
	);
	NetRef inline_unequal = delta_net_abstract_machine::new_practical_agent(
		&unequal_net, STRING_AGENT, 0, 0, (uint)mitos::TYPE_ID_STRING
	);
	NetRef stored_unequal = delta_net_abstract_machine::new_practical_agent(
		&unequal_net, STRING_AGENT, 0, 0, (uint)mitos::TYPE_ID_STRING
	);
	PracticalAgent* unequal_inline =
		&unequal_net.nodes.get_ref(inline_unequal).agent.practical;
	PracticalAgent* unequal_stored =
		&unequal_net.nodes.get_ref(stored_unequal).agent.practical;
	unequal_inline.text = "sitos".copy(mem);
	unequal_inline.owns_text = true;
	assert(delta_net_abstract_machine::practical_agent_take_storage(
		&unequal_net, stored_unequal, &unequal_source, unequal_bytes.len, 1
	));
	unequal_net.ports.get_ref(unequal_stored.principal).polarity = CHILD;
	NetRef unequal_wire = delta_net_abstract_machine::connect(
		&unequal_net, unequal_inline.principal, unequal_stored.principal
	);
	assert(delta_net_abstract_machine::validate_net(&unequal_net));
	assert(!delta_net_abstract_machine::interact(&unequal_net, unequal_wire));
	assert(unequal_net.nodes.contains_ref(inline_unequal));
	assert(unequal_net.nodes.contains_ref(stored_unequal));
	assert(unequal_net.wires.contains_ref(unequal_wire));
	assert(delta_net_abstract_machine::validate_net(&unequal_net));
}

fn void stale_stored_practical_eraser_preserves_the_complete_redex() @test
{
	Net net;
	net.init();
	defer net.free();

	mitos::TypeId array_type = (mitos::TypeId)53;
	LayoutHandle layout = register_shared_layout(
		&net, array_type, "NodeTestStalePracticalEraser"
	);
	char[8] bytes;
	foreach (index, &byte : bytes) *byte = (char)(index + 41);
	StorageHandle source =
		allocate_shared_storage(&net, layout, bytes[..], 8);
	NetRef practical = delta_net_abstract_machine::new_practical_agent(
		&net, ARRAY_AGENT, 0, 0, (uint)array_type
	);
	PracticalAgent* practical_value =
		&net.nodes.get_ref(practical).agent.practical;
	assert(delta_net_abstract_machine::practical_agent_take_storage(
		&net, practical, &source, 1, 8
	));
	NetRef eraser = delta_net_abstract_machine::new_eraser(&net, CHILD);
	NetRef eraser_principal = principal(&net, eraser);
	NetRef active_wire = delta_net_abstract_machine::connect(
		&net, practical_value.principal, eraser_principal
	);
	assert(delta_net_abstract_machine::validate_net(&net));
	StorageHandle stale = practical_value.storage;
	assert(mitos_storage::release(&net.storage, stale) == STORAGE_OK);

	PracticalAgent practical_before = *practical_value;
	Eraser eraser_before = net.nodes.get_ref(eraser).agent.eraser;
	Port practical_port_before =
		*net.ports.get_ref(practical_before.principal);
	Port eraser_port_before = *net.ports.get_ref(eraser_principal);
	Wire wire_before = *net.wires.get_ref(active_wire);
	usz node_count = net.nodes.len();
	usz port_count = net.ports.len();
	usz wire_count = net.wires.len();
	usz interface_count = net.interfaces.len();
	SlotId node_next = net.nodes.next_id;
	SlotId port_next = net.ports.next_id;
	SlotId wire_next = net.wires.next_id;
	SlotId interface_next = net.interfaces.next_id;

	assert(!delta_net_abstract_machine::interact(&net, active_wire));
	assert(net.nodes.len() == node_count);
	assert(net.ports.len() == port_count);
	assert(net.wires.len() == wire_count);
	assert(net.interfaces.len() == interface_count);
	assert(net.nodes.next_id == node_next);
	assert(net.ports.next_id == port_next);
	assert(net.wires.next_id == wire_next);
	assert(net.interfaces.next_id == interface_next);
	assert_practical_preserved(
		&net, practical, ARRAY_AGENT, practical_before
	);
	assert(net.nodes.contains_ref(eraser));
	assert(net.nodes.get_ref(eraser).type == ERASER);
	assert(net.nodes.get_ref(eraser).agent.eraser.principal
		== eraser_before.principal);
	assert_port_preserved(
		&net, practical_before.principal, practical_port_before
	);
	assert_port_preserved(&net, eraser_principal, eraser_port_before);
	assert_wire_preserved(&net, active_wire, wire_before);
	assert(wire_connects(
		&net, active_wire, practical_before.principal, eraser_principal
	));
	assert(mitos_storage::storage_metadata(
		&net.storage, stale, null
	) == STORAGE_INVALID_HANDLE);
}

fn void stale_owner_with_busy_view_practical_pair_preserves_both_complete_nodes() @test
{
	Net net;
	net.init();
	defer net.free();

	mitos::TypeId array_type = (mitos::TypeId)54;
	LayoutHandle layout = register_shared_layout(
		&net, array_type, "NodeTestStalePracticalPair"
	);
	char[8] bytes;
	foreach (index, &byte : bytes) *byte = (char)(index + 47);
	StorageHandle first_source =
		allocate_shared_storage(&net, layout, bytes[..], 8);
	StorageHandle second_source =
		allocate_shared_storage(&net, layout, bytes[..], 8);
	NetRef first = delta_net_abstract_machine::new_practical_agent(
		&net, ARRAY_AGENT, 0, 0, (uint)array_type
	);
	NetRef second = delta_net_abstract_machine::new_practical_agent(
		&net, ARRAY_AGENT, 0, 0, (uint)array_type
	);
	PracticalAgent* first_value = &net.nodes.get_ref(first).agent.practical;
	PracticalAgent* second_value = &net.nodes.get_ref(second).agent.practical;
	assert(delta_net_abstract_machine::practical_agent_take_storage(
		&net, first, &first_source, 1, 8
	));
	assert(delta_net_abstract_machine::practical_agent_take_storage(
		&net, second, &second_source, 1, 8
	));
	net.ports.get_ref(second_value.principal).polarity = CHILD;
	NetRef active_wire = delta_net_abstract_machine::connect(
		&net, first_value.principal, second_value.principal
	);
	assert(delta_net_abstract_machine::validate_net(&net));
	StorageHandle stale = first_value.storage;
	StorageHandle live = second_value.storage;
	StorageViewResult busy_view = mitos_storage::view(
		&net.storage, stale, 0, 1, 8, 8
	);
	assert(busy_view.error == STORAGE_OK);
	assert(mitos_storage::release(&net.storage, stale) == STORAGE_OK);

	PracticalAgent first_before = *first_value;
	PracticalAgent second_before = *second_value;
	Port first_port_before = *net.ports.get_ref(first_before.principal);
	Port second_port_before = *net.ports.get_ref(second_before.principal);
	Wire wire_before = *net.wires.get_ref(active_wire);
	usz node_count = net.nodes.len();
	usz port_count = net.ports.len();
	usz wire_count = net.wires.len();
	usz interface_count = net.interfaces.len();
	SlotId node_next = net.nodes.next_id;
	SlotId port_next = net.ports.next_id;
	SlotId wire_next = net.wires.next_id;
	SlotId interface_next = net.interfaces.next_id;

	assert(!delta_net_abstract_machine::interact(&net, active_wire));
	assert(net.nodes.len() == node_count);
	assert(net.ports.len() == port_count);
	assert(net.wires.len() == wire_count);
	assert(net.interfaces.len() == interface_count);
	assert(net.nodes.next_id == node_next);
	assert(net.ports.next_id == port_next);
	assert(net.wires.next_id == wire_next);
	assert(net.interfaces.next_id == interface_next);
	assert_practical_preserved(&net, first, ARRAY_AGENT, first_before);
	assert_practical_preserved(&net, second, ARRAY_AGENT, second_before);
	assert_port_preserved(&net, first_before.principal, first_port_before);
	assert_port_preserved(&net, second_before.principal, second_port_before);
	assert_wire_preserved(&net, active_wire, wire_before);
	assert(wire_connects(
		&net, active_wire, first_before.principal, second_before.principal
	));
	assert(mitos_storage::storage_metadata(
		&net.storage, stale, null
	) == STORAGE_INVALID_HANDLE);
	mitos_storage::StorageMetadata metadata;
	assert(mitos_storage::storage_metadata(
		&net.storage, live, &metadata
	) == STORAGE_OK);
	assert(metadata.owner_count == 1);
	char[8] loaded;
	assert(mitos_storage::load(
		&net.storage, &busy_view.view, 0, loaded[..]
	) == STORAGE_OK);
	foreach (index, byte : bytes) assert(loaded[index] == byte);
	assert(mitos_storage::close_view(
		&net.storage, &busy_view.view
	) == STORAGE_OK);
}

fn void stale_stored_string_drop_preserves_the_handle() @test
{
	Net net;
	net.init();
	defer net.free();

	LayoutHandle layout = register_shared_layout(
		&net,
		mitos::TYPE_ID_STRING,
		"NodeTestStaleStringReadback",
		mitos::TYPE_ID_INVALID,
		1
	);
	char[8] bytes = { 's', 't', 'a', 'l', 'e', '!', '!', '!' };
	StorageHandle storage =
		allocate_shared_storage(&net, layout, bytes[..], 1);
	NetRef value = delta_net_abstract_machine::new_practical_agent(
		&net, STRING_AGENT, 0, 0, (uint)mitos::TYPE_ID_STRING
	);
	PracticalAgent* practical = &net.nodes.get_ref(value).agent.practical;
	assert(delta_net_abstract_machine::practical_agent_take_storage(
		&net, value, &storage, bytes.len, 1
	));
	StorageHandle stale = practical.storage;
	assert(mitos_storage::release(&net.storage, stale) == STORAGE_OK);
	assert(!delta_net_abstract_machine::practical_agent_drop(&net, value));
	assert(practical.storage == stale);
}

fn DeltaLeafResult shared_collector_dependencies(Net* net, NetRef incoming, bool commit, void* context)
{
	Node* node = net.nodes.get_ref(net.ports.get_ref(incoming).node_id);
	if (node.type == I64_AGENT) return { .status = DELTA_LEAF_DONE };
	assert(node.type == ARRAY_AGENT && !commit);
	foreach (port : node.agent.practical.auxiliaries)
	{
		Wire* wire = net.wires.get_ref(net.ports.get_ref(port).wire_id);
		NetRef peer = wire.a == port ? wire.b : wire.a;
		Node* value = net.nodes.get_ref(net.ports.get_ref(peer).node_id);
		if (value.type != I64_AGENT)
		{
			return { .status = DELTA_LEAF_BLOCKED,
				.demand_port = port,
				.demand_ports = node.agent.practical.auxiliaries };
		}
	}
	return { .status = DELTA_LEAF_DONE };
}

fn void run_shared_collector_rewrites(bool intersecting, uint batch_size = 0, ulong max_steps = 64,
 bool mixed = false)
{
	Net net;
	net.init();
	defer net.free();
	// Six independent jobs exercise multiple jobs per worker and partial stripes.
	usz count = intersecting ? 2 : 6;
	NetRef[2] variables;
	NetRef[2] arguments;
	NetRef collector = delta_net_abstract_machine::new_practical_agent(&net, ARRAY_AGENT, count);
	NetRef root = delta_net_abstract_machine::new_interface(&net, ROOT, "");
	PracticalAgent* array = &net.nodes.get_ref(collector).agent.practical;
	connect(&net, net.interfaces.get_ref(root).port, array.principal);
	for (usz i = 0; i < count; i++)
	{
		NetRef value = delta_net_abstract_machine::new_practical_agent(
			&net, I64_AGENT, 0, 0, (uint)mitos::TYPE_ID_I64, 20 + (long)i * 2);
		if (mixed && i % 2 == 0)
		{
			long[1] deltas = { 0 };
			NetRef identity = delta_net_abstract_machine::new_replicator(&net, 0, deltas[..], UNPAIRED, PARENT);
			Replicator* rep = &net.nodes.get_ref(identity).agent.replicator;
			connect(&net, rep.principal, array.auxiliaries[i]);
			connect(&net, rep.auxiliaries[0], net.nodes.get_ref(value).agent.practical.principal);
			continue;
		}
		NetRef lambda = delta_net_abstract_machine::new_fan(&net, PARENT);
		NetRef application = delta_net_abstract_machine::new_fan(&net, CHILD);
		Fan a = net.nodes.get_ref(lambda).agent.fan;
		Fan b = net.nodes.get_ref(application).agent.fan;
		if (intersecting)
		{
			// The two redexes have distinct collector ports but share wires
			// through each other's bound-variable/application-argument ports.
			connect(&net, a.left, net.nodes.get_ref(value).agent.practical.principal);
			variables[i] = a.right;
			arguments[i] = b.right;
		}
		else
		{
			connect(&net, a.left, a.right);
			connect(&net, b.right, net.nodes.get_ref(value).agent.practical.principal);
		}
		connect(&net, a.principal, b.principal);
		connect(&net, b.left, array.auxiliaries[i]);
	}
	if (intersecting)
	{
		connect(&net, variables[0], arguments[1]);
		connect(&net, variables[1], arguments[0]);
	}
	DeltaReductionResult reduced = delta_net_abstract_machine::delta_reduce_net_cpu(
		&net, root, { .workers = 4, .cpu_batch_size = batch_size, .max_steps = max_steps,
			.max_nodes = 256, .max_metadata_bytes = 8 * 1024 * 1024,
			.leaf = &shared_collector_dependencies }, mem);
	defer reduced.deinit();
	assert(reduced.steps == (max_steps < count ? max_steps : count));
	if (max_steps < count)
	{
		assert(reduced.status == DELTA_REDUCTION_STEP_LIMIT);
		assert(delta_net_abstract_machine::validate_net(&net));
		DeltaReductionResult resumed = delta_net_abstract_machine::delta_reduce_net_cpu(
			&net, root, { .workers = 4, .cpu_batch_size = batch_size,
				.max_steps = count - max_steps, .max_nodes = 256,
				.max_metadata_bytes = 8 * 1024 * 1024,
				.leaf = &shared_collector_dependencies }, mem);
		defer resumed.deinit();
		assert(resumed.status == DELTA_REDUCTION_DONE);
		assert(resumed.steps == count - max_steps);
	}
	else
	{
		assert(reduced.status == DELTA_REDUCTION_DONE);
	}
	if (!intersecting && max_steps >= count)
	{
		assert(reduced.cpu.rewrites == count, "Every independent collector branch must enter a worker wave");
	}
	foreach (i, port : array.auxiliaries)
	{
		Wire* wire = net.wires.get_ref(net.ports.get_ref(port).wire_id);
		NetRef peer = wire.a == port ? wire.b : wire.a;
		Node* value = net.nodes.get_ref(net.ports.get_ref(peer).node_id);
		assert(value.type == I64_AGENT && value.agent.practical.payload == 20 + (long)i * 2);
	}
	assert(delta_net_abstract_machine::validate_net(&net));
}

fn void independent_beta_rewrites_preserve_shared_collector_ports() @test
{
	run_shared_collector_rewrites(false);
	run_shared_collector_rewrites(false, 2);
}

fn void intersecting_beta_rewrites_preserve_shared_boundary_wires() @test
{
	run_shared_collector_rewrites(true);
}

fn void bounded_cpu_waves_preserve_resumable_collector_wires() @test
{
	run_shared_collector_rewrites(false, 6, 0);
	run_shared_collector_rewrites(false, 6, 5);
	run_shared_collector_rewrites(false, 6, 6);
}

fn void mixed_unary_and_beta_waves_preserve_resumable_collector_wires() @test
{
	run_shared_collector_rewrites(false, 6, 5, true);
	run_shared_collector_rewrites(false, 6, 6, true);
}

fn void effect_wire_list_requires_exact_temporary_admission() @test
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
 DeltaNetStage warm;
 assert(warm.init(&execution.runtime, 1));
 warm.deinit();
 usz available = (usz)execution.metadata_available_bytes.load();
 usz original_limit = execution.config.max_metadata_bytes;
 usz occupied = original_limit - available;
 usz temporary = 9 * (usz)DeltaNetRetirementRecord::size
  + (usz)NetRef::size + (usz)DeltaNetEffectWire::size;
 execution.config.max_metadata_bytes = occupied + temporary - 1;
 DeltaNetEffectPlan plan;
 assert(!plan.init(&execution.runtime, 1));
 assert(execution.retirement_slots_reserved == 0);
 assert(execution.metadata_available_bytes.load()
  + execution.runtime.diagnostic.workspace_bytes == temporary - 1);
 execution.runtime.diagnostic.deinit();
 execution.runtime.failed = false;
 execution.config.max_metadata_bytes++;
 assert(plan.init(&execution.runtime, 1));
 assert(execution.metadata_available_bytes.load() == 0);
 assert(!execution.reserve_reservation_budget(1));
 plan.deinit();
 assert(execution.metadata_available_bytes.load() == temporary);
 assert(execution.retirement_slots_reserved == 0);
 assert(execution.observation_allowed());
 execution.config.max_metadata_bytes = original_limit;
 assert(execution.drive() == DELTA_REDUCTION_DONE);
 assert(execution.formatted == "42");
 assert(execution.deinit());
}

fn void affine_capture_scratch_requires_admission_before_traversal() @test
{
 mitos::MitosParseResult parsed = mitos::parse_program(
  "effect Cells of T:\n create(initial of T) of Cell of T\n read(cell of Cell of T) of T\n"
  "write(cell of Cell of T, value of T) of Unit\n freeze(cell of Cell of T) of T\nend\n"
  "main() of I64 effect Cells of I64:\n cell := Cells.create(42)\n Cells.freeze(cell)\nend\n", mem);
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
 ulong step_limit = execution.config.max_steps;
 NetRef input = delta_net_abstract_machine::INVALID_NET_REF;
 usz authority_index;
 while (input == delta_net_abstract_machine::INVALID_NET_REF && execution.steps < step_limit)
 {
  foreach (entry : execution.runtime.effects.aliases)
  {
   if (!entry.live || execution.runtime.effects.authorities[entry.authority].kind != NET_AUTH_CELL)
   { continue; }
   input = delta_net_abstract_machine::delta_net_peer(&execution.net,
    delta_net_abstract_machine::delta_net_principal(&execution.net, entry.node));
   authority_index = entry.authority;
   if (input != delta_net_abstract_machine::INVALID_NET_REF) { break; }
  }
  if (input != delta_net_abstract_machine::INVALID_NET_REF) { break; }
  execution.config.max_steps = execution.steps + 1;
  assert(execution.drive(false) == DELTA_REDUCTION_STEP_LIMIT);
 }
 execution.config.max_steps = step_limit;
 assert(input != delta_net_abstract_machine::INVALID_NET_REF);
 usz nodes = execution.net.nodes.live_count;
 usz ports = execution.net.ports.live_count;
 assert(nodes < delta_net_abstract_machine::DELTA_NET_EFFECT_ALIAS_LIMIT
  && ports < delta_net_abstract_machine::DELTA_NET_EFFECT_ALIAS_LIMIT);
 usz bytes = (ports + nodes * 2) * (usz)NetRef::size;
 usz original_limit = execution.config.max_metadata_bytes;
 usz occupied = original_limit - (usz)execution.metadata_available_bytes.load();
 execution.config.max_metadata_bytes = occupied + bytes - 1;
 uint[delta_net_abstract_machine::DELTA_NET_EFFECT_LIMIT] owners;
 bool conflict;
 assert(!delta_net_abstract_machine::delta_net_effect_claim_affine_captures(
  &execution.runtime, input, owners[..], 1, &conflict));
 assert(owners[authority_index] == 0);
 assert(execution.metadata_available_bytes.load()
  + execution.runtime.diagnostic.workspace_bytes == bytes - 1);
 execution.runtime.diagnostic.deinit();
 execution.runtime.failed = false;
 execution.config.max_metadata_bytes++;
 assert(delta_net_abstract_machine::delta_net_effect_claim_affine_captures(
  &execution.runtime, input, owners[..], 1, &conflict));
 assert(!conflict && owners[authority_index] == 1);
 assert(execution.metadata_available_bytes.load() == bytes);
 assert(execution.observation_allowed());
 execution.config.max_metadata_bytes = original_limit;
 assert(execution.drive() == DELTA_REDUCTION_DONE);
 assert(execution.formatted == "42");
 assert(execution.deinit());
}

fn void string_readback_buffer_retains_exact_temporary_credit() @test
{
 mitos::MitosParseResult parsed = mitos::parse_program("main():\n \"mitos\"\nend\n", mem);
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
 assert(execution.drive() == DELTA_REDUCTION_DONE);
 NetRef value = delta_net_abstract_machine::delta_net_value_at(&execution.net,
  execution.net.interfaces.get_ref(execution.root).port);
 usz limit = execution.config.max_metadata_bytes;
 usz occupied = limit - (usz)execution.metadata_available_bytes.load();
 execution.config.max_metadata_bytes = occupied + 4;
 char[] bytes;
 assert(!delta_net_abstract_machine::delta_net_string_bytes(&execution.runtime, value, &bytes));
 assert(!bytes.len && execution.metadata_available_bytes.load()
  + execution.runtime.diagnostic.workspace_bytes == 4);
 execution.runtime.diagnostic.deinit();
 execution.runtime.failed = false;
 execution.config.max_metadata_bytes++;
 assert(delta_net_abstract_machine::delta_net_string_bytes(&execution.runtime, value, &bytes));
 assert((String)bytes == "mitos");
 assert(execution.metadata_available_bytes.load() == 0);
 assert(!execution.reserve_reservation_budget(1));
 delta_net_abstract_machine::delta_net_free_string_bytes(&execution.runtime, bytes);
 assert(execution.metadata_available_bytes.load() == 5);
 execution.config.max_metadata_bytes = limit;
 assert(execution.drive() == DELTA_REDUCTION_DONE);
 assert(execution.formatted == "\"mitos\"");
 assert(execution.deinit());
}

fn void native_buffer_materialization_requires_exact_graph_payload_credit() @test
{
 mitos::MitosParseResult parsed = mitos::parse_program("main() of I64:\n 42\nend\n", mem);
 defer parsed.deinit();
 assert(parsed.ok());
 mitos::DeltaProgramBuildResult lowered = mitos::lower_delta_program(&parsed.program, mem);
 defer lowered.deinit();
 assert(lowered.ok());
 mitos::TypeId[1] arguments = { mitos::TYPE_ID_I64 };
 mitos::TypeId array_type;
 assert(mitos::intern_type(&lowered.program.types, mitos::TYPE_ID_ARRAY,
  arguments[..], &array_type));
 DeltaNetCompileResult compiled = delta_net_abstract_machine::compile_delta_nets(
  &lowered.program, &parsed.program, mem);
 defer compiled.deinit();
 assert(compiled.ok());
 DeltaNetExecution execution;
 assert(execution.init(&lowered.program, &compiled.image, mem));
 assert(execution.drive() == DELTA_REDUCTION_DONE);
 NetObservationLease lease;
 execution.net.begin_observation_lease(&lease);
 NetRef root_port = execution.net.interfaces.get_ref(execution.root).port;
 Port original_port = *execution.net.ports.get_ref(root_port);
 Wire original_wire = *execution.net.wires.get_ref(original_port.wire_id);
 NetRef original = delta_net_abstract_machine::delta_net_value_at(&execution.net, root_port);
 PracticalAgent original_value = execution.net.nodes.get_ref(original).agent.practical;
 long[3] scalars = { long::min, 42, long::max };
 usz count = scalars.len;
 DeltaHostValue value = {
  .kind = HOST_BUFFER, .type_id = array_type, .element_type = mitos::TYPE_ID_I64,
  .bytes = ((char*)&scalars)[:scalars.len * long::size],
  .count = count, .stride = 8, .alignment = 8
 };
 // Warm both arena pages and the retained failed-retirement table. No
 // unrelated staged graph credit may hide the native/graph payload mismatch.
 assert(execution.net.nodes.try_reserve(count + 1));
 assert(execution.net.ports.try_reserve(count * 2 + 1));
 assert(execution.net.wires.try_reserve(count));
 assert(execution.reconcile_graph_budget());
 DeltaNetStage warm;
 assert(warm.init(&execution.runtime, count + 1));
 warm.deinit();
 assert(warm.cleanup_ok && execution.staged_graph_bytes == 0);
 usz graph_before;
 assert(delta_net_abstract_machine::replicator_net_owned_bytes(&execution.net, &graph_before));
 usz nodes = execution.net.nodes.live_count;
 usz ports = execution.net.ports.live_count;
 usz wires = execution.net.wires.live_count;
 ulong available = execution.metadata_available_bytes.load();
 ulong dynamic = execution.metadata_dynamic_bytes.load();
 usz committed = execution.reservation_metadata_committed;
 usz temporary = (count + 9) * (usz)DeltaNetRetirementRecord::size
  + (count + 1) * (usz)NetRef::size;
 usz payload = count * (usz)NetRef::size;
 assert(available >= temporary + payload);
 usz competing = (usz)available - temporary - payload + 1;
 assert(execution.try_charge_metadata(competing));
 assert(delta_net_abstract_machine::delta_host_result_node(&execution.host, &value)
  == delta_net_abstract_machine::INVALID_NET_REF);
 assert(!execution.runtime.failed && execution.observation_allowed());
 assert(execution.net.nodes.live_count == nodes
  && execution.net.ports.live_count == ports && execution.net.wires.live_count == wires);
 assert_port_preserved(&execution.net, root_port, original_port);
 assert_wire_preserved(&execution.net, original_port.wire_id, original_wire);
 assert_practical_preserved(&execution.net, original, I64_AGENT, original_value);
 assert(execution.metadata_available_bytes.load() == temporary + payload - 1
  && execution.metadata_dynamic_bytes.load() == dynamic + competing
  && execution.reservation_metadata_committed == committed
  && execution.staged_graph_bytes == 0);
 execution.release_metadata_charge(1);
 competing--;
 NetRef result = delta_net_abstract_machine::delta_host_result_node(&execution.host, &value);
 assert(result != delta_net_abstract_machine::INVALID_NET_REF);
 assert(!execution.runtime.failed && execution.observation_allowed());
 PracticalAgent* array = &execution.net.nodes.get_ref(result).agent.practical;
 assert(execution.net.nodes.get_ref(result).type == ARRAY_AGENT
  && array.type_id == (uint)array_type && array.auxiliaries.len == count);
 NetRef[3] elements;
 foreach (i, port : array.auxiliaries)
 {
  NetRef element = delta_net_abstract_machine::delta_net_value_at(&execution.net, port);
  elements[i] = element;
  Node* node = execution.net.nodes.get_ref(element);
  assert(node.type == I64_AGENT && node.agent.practical.type_id == (uint)mitos::TYPE_ID_I64
   && node.agent.practical.payload == scalars[i]);
 }
 usz graph_after;
 assert(delta_net_abstract_machine::replicator_net_owned_bytes(&execution.net, &graph_after));
 assert(graph_after == graph_before + payload
  && execution.published_graph_bytes == graph_after);
 assert(execution.metadata_available_bytes.load() == temporary
  && execution.metadata_dynamic_bytes.load() == dynamic + competing
  && execution.reservation_metadata_committed == committed
  && execution.staged_graph_bytes == 0);
 assert(execution.try_charge_metadata(temporary));
 assert(!execution.try_charge_metadata(1),
  "The returned graph must retain its auxiliary payload credit after Stage cleanup");
 execution.release_metadata_charge(temporary);
 foreach (element : elements)
 {
  assert(delta_net_abstract_machine::delta_net_destroy_checked(&execution.runtime, null, element));
 }
 assert(delta_net_abstract_machine::delta_net_destroy_checked(&execution.runtime, null, result));
 assert(execution.published_graph_bytes == graph_before
  && execution.metadata_available_bytes.load() == temporary + payload);
 assert(execution.try_charge_metadata(payload));
 execution.release_metadata_charge(payload + competing);
 assert(execution.metadata_available_bytes.load() == available
  && execution.metadata_dynamic_bytes.load() == dynamic
  && execution.reservation_metadata_committed == committed);
 assert_port_preserved(&execution.net, root_port, original_port);
 assert_wire_preserved(&execution.net, original_port.wire_id, original_wire);
 assert_practical_preserved(&execution.net, original, I64_AGENT, original_value);
 assert(delta_net_abstract_machine::validate_net(&execution.net));
 execution.net.end_observation_lease(&lease);
 assert(execution.drive() == DELTA_REDUCTION_DONE && execution.formatted == "42");
 assert(execution.deinit());
}
// GP-F01/F02 witness tests (test-local contract, no production edits). The
// lane test pins N=1 vs N>1 loop equivalence on the shared-collector net with
// truthful lane-accounting difference. The bag tests pin the worker-local bag
// contract over full generation-bearing descriptors (owned copies, never raw
// pointers) under charged bounds: enqueue/dequeue/empty/dispose plus refusal
// without loss at capacity and at credit exhaustion. A test-local bounded bag
// stands in until Main lands the production DeltaCpuWorkBag cutover.
fn void cpu_lane_build_shared_collector(Net* net, NetRef* root_out, NetRef* collector_out) @private
{
	usz count = 6;
	NetRef collector = delta_net_abstract_machine::new_practical_agent(net, ARRAY_AGENT, count);
	NetRef root = delta_net_abstract_machine::new_interface(net, ROOT, "");
	PracticalAgent* array = &net.nodes.get_ref(collector).agent.practical;
	connect(net, net.interfaces.get_ref(root).port, array.principal);
	for (usz i = 0; i < count; i++)
	{
		NetRef value = delta_net_abstract_machine::new_practical_agent(
			net, I64_AGENT, 0, 0, (uint)mitos::TYPE_ID_I64, 20 + (long)i * 2);
		NetRef lambda = delta_net_abstract_machine::new_fan(net, PARENT);
		NetRef application = delta_net_abstract_machine::new_fan(net, CHILD);
		Fan a = net.nodes.get_ref(lambda).agent.fan;
		Fan b = net.nodes.get_ref(application).agent.fan;
		connect(net, a.left, a.right);
		connect(net, b.right, net.nodes.get_ref(value).agent.practical.principal);
		connect(net, a.principal, b.principal);
		connect(net, b.left, array.auxiliaries[i]);
	}
	*root_out = root;
	*collector_out = collector;
}
fn void cpu_lane_assert_collector_values(Net* net, NetRef collector) @private
{
	PracticalAgent* array = &net.nodes.get_ref(collector).agent.practical;
	for (usz i = 0; i < array.auxiliaries.len; i++)
	{
		Wire* wire = net.wires.get_ref(net.ports.get_ref(array.auxiliaries[i]).wire_id);
		NetRef peer = wire.a == array.auxiliaries[i] ? wire.b : wire.a;
		Node* value = net.nodes.get_ref(net.ports.get_ref(peer).node_id);
		assert(value.type == I64_AGENT && value.agent.practical.payload == 20 + (long)i * 2);
	}
}
// GP-F01 lane/service-thread accounting. The public `--threads 1` route must
// stay the pure serial reference (no pool, no helper lane, zero CPU counters),
// while the diagnostic single-helper entry runs the same worker loop at N=1.
// All three routes must reduce the same net to the same result.
fn void cpu_lane_serial_and_parallel_loops_agree() @test
{
	Net serial_net;
	serial_net.init();
	defer serial_net.free();
	NetRef serial_root;
	NetRef serial_collector;
	cpu_lane_build_shared_collector(&serial_net, &serial_root, &serial_collector);
	DeltaReductionResult serial = delta_net_abstract_machine::delta_reduce_net_cpu(
		&serial_net, serial_root, { .workers = 1, .cpu_batch_size = 2, .max_steps = 64,
			.max_nodes = 256, .max_metadata_bytes = 8 * 1024 * 1024,
			.leaf = &shared_collector_dependencies }, mem);
	defer serial.deinit();
	Net diagnostic_net;
	diagnostic_net.init();
	defer diagnostic_net.free();
	NetRef diagnostic_root;
	NetRef diagnostic_collector;
	cpu_lane_build_shared_collector(&diagnostic_net, &diagnostic_root, &diagnostic_collector);
	DeltaReductionResult diagnostic = delta_net_abstract_machine::delta_reduce_net_cpu_diagnostic(
		&diagnostic_net, diagnostic_root, { .workers = 1, .cpu_batch_size = 2, .max_steps = 64,
			.max_nodes = 256, .max_metadata_bytes = 8 * 1024 * 1024,
			.leaf = &shared_collector_dependencies }, mem);
	defer diagnostic.deinit();
	Net parallel_net;
	parallel_net.init();
	defer parallel_net.free();
	NetRef parallel_root;
	NetRef parallel_collector;
	cpu_lane_build_shared_collector(&parallel_net, &parallel_root, &parallel_collector);
	DeltaReductionResult parallel = delta_net_abstract_machine::delta_reduce_net_cpu(
		&parallel_net, parallel_root, { .workers = 4, .cpu_batch_size = 2, .max_steps = 64,
			.max_nodes = 256, .max_metadata_bytes = 8 * 1024 * 1024,
			.leaf = &shared_collector_dependencies }, mem);
	defer parallel.deinit();
	assert(serial.status == DELTA_REDUCTION_DONE);
	assert(diagnostic.status == DELTA_REDUCTION_DONE,
		"The diagnostic single-helper lane must use the same worker loop at N=1");
	assert(parallel.status == DELTA_REDUCTION_DONE);
	assert(serial.steps == 6 && diagnostic.steps == 6 && parallel.steps == 6,
		"Every route must reduce the same six branches");
	cpu_lane_assert_collector_values(&serial_net, serial_collector);
	cpu_lane_assert_collector_values(&diagnostic_net, diagnostic_collector);
	cpu_lane_assert_collector_values(&parallel_net, parallel_collector);
	assert(serial.cpu.workers_started == 0 && serial.cpu.lanes_used == 0,
		"The public serial reference must start no helper lane and report no lanes");
	assert(diagnostic.cpu.workers_started == 1,
		"The diagnostic route must truthfully report its single helper lane");
	assert(diagnostic.cpu.lanes_used == 2,
		"One helper plus the coordinator must both count as used lanes");
	assert(diagnostic.cpu.coordinator_waves > 0,
		"The diagnostic route must coordinate at least one wave");
	assert(diagnostic.cpu.rewrites == 6,
		"The single helper lane must commit every independent collector branch");
	assert(parallel.cpu.workers_started == 4,
		"The worker loop must truthfully report its four started lanes");
	assert(parallel.cpu.rewrites == 6,
		"Every independent collector branch must enter a worker wave");
	assert(delta_net_abstract_machine::validate_net(&serial_net));
	assert(delta_net_abstract_machine::validate_net(&diagnostic_net));
	assert(delta_net_abstract_machine::validate_net(&parallel_net));
}
// GP-F02 production work-bag contract. The production bag (src/delta_cpu.c3)
// is a bounded FIFO of indices into the pool's admitted job array: descriptors
// stay owned by the pool and are admitted and charged exactly once, so a bag
// queues owned descriptors rather than unleased graph pointers and never
// allocates per enqueue. Slot storage is caller-owned here so the test can pin
// full/empty/refusal semantics without a worker pool.
fn void cpu_bag_enqueue_dequeue_dispose_charged_bounds() @test
{
	usz[4] storage;
	DeltaCpuWorkBag bag;
	bag.init(storage[..], 3, delta_net_abstract_machine::DeltaCpuLaneRole.CPU_LANE_WORKER);
	assert(bag.len == 0 && bag.lane == 3);
	usz out = usz::max;
	assert(!bag.dequeue(&out), "An empty bag must refuse dequeue");
	assert(bag.enqueue(11) && bag.enqueue(22));
	assert(bag.len == 2);
	assert(bag.dequeue(&out) && out == 11, "Bag dequeue must be FIFO");
	assert(bag.dequeue(&out) && out == 22);
	assert(!bag.dequeue(&out), "A drained bag must refuse dequeue");
	assert(bag.len == 0);
	// Enqueue never allocates: the slot array is the caller's fixed storage.
	assert(bag.enqueue(33) && bag.enqueue(44) && bag.enqueue(55) && bag.enqueue(66));
	assert(bag.len == 4);
	assert(!bag.enqueue(77), "A full bag must refuse enqueue without loss");
	assert(bag.len == 4);
	usz drained = 0;
	while (bag.dequeue(&out)) { drained++; }
	assert(drained == 4, "A full bag must yield exactly its admitted entries");
	bag.enqueue(88);
	bag.dispose();
	assert(bag.len == 0, "Dispose must empty a bag without freeing pool-owned slots");
	assert(bag.enqueue(99), "A disposed bag must remain usable with its fixed storage");
	bag.dispose();
}
fn void cpu_bag_over_capacity_refuses_without_loss() @test
{
	usz[2] storage;
	DeltaCpuWorkBag bag;
	bag.init(storage[..], 0, delta_net_abstract_machine::DeltaCpuLaneRole.CPU_LANE_WORKER);
	assert(bag.enqueue(7) && bag.enqueue(8));
	usz third = 9;
	assert(!bag.enqueue(third), "Enqueue past capacity must refuse");
	assert(bag.len == 2, "Refused over-capacity enqueue must retain no partial slot");
	usz out = usz::max;
	assert(bag.dequeue(&out) && out == 7);
	assert(bag.dequeue(&out) && out == 8,
		"Refused enqueue must leave the admitted entries untouched and in order");
	// A zero-width bag is the degenerate bound: every enqueue must refuse.
	DeltaCpuWorkBag empty;
	empty.init(storage[:0], 1, delta_net_abstract_machine::DeltaCpuLaneRole.CPU_LANE_COORDINATOR);
	assert(!empty.enqueue(1) && empty.len == 0);
	empty.dispose();
}
