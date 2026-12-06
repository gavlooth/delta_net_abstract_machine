module mito;

fn bool same(Port a, Port b) => a.node == b.node && a.slot == b.slot;

fn void beta_reduction_joins_body_to_parent_and_variable_to_argument() @test
{
	// (λx.x) y
	Net net;
	net.init();
	defer net.free();
	uint application = net.add(FAN, 2);
	uint abstraction = net.add(FAN, 2);
	uint y = net.add_variable("y");
	net.link(ROOT_PORT, { application, 1 });
	net.link({ application, 0 }, { abstraction, 0 });
	net.link({ abstraction, 1 }, { abstraction, 2 });
	net.link({ application, 2 }, { y, 0 });

	assert(interact(&net, application, abstraction) == FAN_ANNIHILATION);
	assert(same(net.peer(ROOT_PORT), { y, 0 }));
	assert(net.every_wire_is_mutual());
	assert(net.live_node_count() == 2);
}

fn void replicator_copies_a_fan_and_both_copies_stop_being_unpaired() @test
{
	// a replicator shares λx.x between two places
	Net net;
	net.init();
	defer net.free();
	uint replicator = net.add(REPLICATOR, 2, 1);
	net.node(replicator).flags.unpaired = true;
	uint abstraction = net.add(FAN, 2);
	uint u = net.add_variable("u");
	uint v = net.add_variable("v");
	net.link({ replicator, 0 }, { abstraction, 0 });
	net.link({ abstraction, 1 }, { abstraction, 2 });
	net.link({ replicator, 1 }, { u, 0 });
	net.link({ replicator, 2 }, { v, 0 });

	assert(interact(&net, replicator, abstraction) == FAN_REPLICATION);
	Port first_copy = net.peer({ u, 0 });
	Port second_copy = net.peer({ v, 0 });
	assert(net.node(first_copy.node).kind == FAN && first_copy.slot == 0);
	assert(net.node(second_copy.node).kind == FAN && second_copy.slot == 0);
	assert(first_copy.node != second_copy.node);

	// The body and the variable of λx.x were one wire, so the two replicator
	// copies now face each other and, having the same level, annihilate.
	Port shares_body = net.peer({ first_copy.node, 1 });
	Port shares_variable = net.peer({ first_copy.node, 2 });
	assert(net.node(shares_body.node).kind == REPLICATOR && !net.node(shares_body.node).flags.unpaired);
	assert(!net.node(shares_variable.node).flags.unpaired);
	assert(same(net.peer({ shares_body.node, 0 }), { shares_variable.node, 0 }));
	assert(interact(&net, shares_body.node, shares_variable.node) == REPLICATOR_ANNIHILATION);
	assert(same(net.peer({ first_copy.node, 1 }), { first_copy.node, 2 }));
	assert(same(net.peer({ second_copy.node, 1 }), { second_copy.node, 2 }));
	assert(net.every_wire_is_mutual());
}

fn void lower_replicator_adds_its_deltas_to_the_copies_of_the_higher_one() @test
{
	Net net;
	net.init();
	defer net.free();
	uint low = net.add(REPLICATOR, 2, 1);
	uint high = net.add(REPLICATOR, 1, 2);
	net.node(low).flags.unpaired = true;
	*net.delta({ low, 1 }) = 0;
	*net.delta({ low, 2 }) = 1;
	*net.delta({ high, 1 }) = 5;
	uint p = net.add_variable("p");
	uint q = net.add_variable("q");
	uint r = net.add_variable("r");
	net.link({ low, 0 }, { high, 0 });
	net.link({ low, 1 }, { p, 0 });
	net.link({ low, 2 }, { q, 0 });
	net.link({ high, 1 }, { r, 0 });

	assert(interact(&net, high, low) == REPLICATOR_REPLICATION);
	uint high_at_p = net.peer({ p, 0 }).node;
	uint high_at_q = net.peer({ q, 0 }).node;
	uint low_at_r = net.peer({ r, 0 }).node;
	assert(net.node(high_at_p).level == 2 && net.node(high_at_q).level == 3);
	assert(*net.delta({ high_at_q, 1 }) == 5);
	assert(net.node(low_at_r).level == 1 && net.node(low_at_r).arity == 2);
	assert(*net.delta({ low_at_r, 2 }) == 1);
	assert(net.node(low_at_r).flags.unpaired, "Replicators keep their status when they pass each other");
	assert(same(net.peer({ low_at_r, 1 }), { high_at_p, 1 }));
	assert(same(net.peer({ low_at_r, 2 }), { high_at_q, 1 }));
	assert(net.every_wire_is_mutual());
}

fn void eraser_erases_whatever_it_meets() @test
{
	Net net;
	net.init();
	defer net.free();
	uint eraser = net.add(ERASER);
	uint fan = net.add(FAN, 2);
	uint u = net.add_variable("u");
	uint v = net.add_variable("v");
	net.link({ eraser, 0 }, { fan, 0 });
	net.link({ fan, 1 }, { u, 0 });
	net.link({ fan, 2 }, { v, 0 });
	assert(interact(&net, eraser, fan) == ERASURE);
	assert(net.node(net.peer({ u, 0 }).node).kind == ERASER);
	assert(net.node(net.peer({ v, 0 }).node).kind == ERASER);

	uint replicator = net.add(REPLICATOR, 2, 4);
	uint second_eraser = net.add(ERASER);
	uint w = net.add_variable("w");
	uint third_eraser = net.add(ERASER);
	net.link({ replicator, 0 }, { second_eraser, 0 });
	net.link({ replicator, 1 }, { w, 0 });
	net.link({ replicator, 2 }, { third_eraser, 0 });
	assert(interact(&net, second_eraser, replicator) == ERASURE);
	assert(net.node(net.peer({ w, 0 }).node).kind == ERASER);

	// The eraser that was on the replicator's second port now faces a new eraser.
	uint before = net.live_node_count();
	Port facing = net.peer({ third_eraser, 0 });
	assert(net.node(facing.node).kind == ERASER && facing.slot == 0);
	assert(interact(&net, third_eraser, facing.node) == ERASER_ANNIHILATION);
	assert(net.live_node_count() == before - 2);
	assert(net.every_wire_is_mutual());
}

fn void unpaired_replicators_merge_and_deltas_add_up() @test
{
	Net net;
	net.init();
	defer net.free();
	uint first = net.add(REPLICATOR, 2, 1);
	uint second = net.add(REPLICATOR, 2, 3);
	net.node(first).flags.unpaired = true;
	*net.delta({ first, 1 }) = 0;
	*net.delta({ first, 2 }) = 2;
	*net.delta({ second, 1 }) = 1;
	*net.delta({ second, 2 }) = 4;
	uint binder = net.add_variable("binder");
	uint p = net.add_variable("p");
	uint q = net.add_variable("q");
	uint r = net.add_variable("r");
	net.link({ first, 0 }, { binder, 0 });
	net.link({ first, 1 }, { p, 0 });
	net.link({ first, 2 }, { second, 0 });
	net.link({ second, 1 }, { q, 0 });
	net.link({ second, 2 }, { r, 0 });

	// The second replicator's status is unknown; level gap 2 is within the delta 2.
	assert(can_merge(&net, { first, 2 }, second));
	uint merged = merge(&net, { first, 2 }, second);
	assert(net.node(merged).arity == 3 && net.node(merged).level == 1 && net.node(merged).flags.unpaired);
	assert(same(net.peer({ merged, 1 }), { p, 0 }) && *net.delta({ merged, 1 }) == 0);
	assert(same(net.peer({ merged, 2 }), { q, 0 }) && *net.delta({ merged, 2 }) == 3);
	assert(same(net.peer({ merged, 3 }), { r, 0 }) && *net.delta({ merged, 3 }) == 6);
	assert(net.every_wire_is_mutual());
}

fn void replicator_with_spare_room_takes_over_ports_where_it_is() @test
{
	Net net;
	net.init();
	defer net.free();
	uint first = net.add(REPLICATOR, 3, 1);
	uint second = net.add(REPLICATOR, 2, 1);
	net.node(first).flags.unpaired = true;
	*net.delta({ first, 1 }) = 0;
	*net.delta({ first, 2 }) = 5;
	*net.delta({ first, 3 }) = 7;
	*net.delta({ second, 1 }) = 1;
	*net.delta({ second, 2 }) = 2;
	uint binder = net.add_variable("binder");
	uint p = net.add_variable("p");
	uint q = net.add_variable("q");
	uint r = net.add_variable("r");
	uint s = net.add_variable("s");
	net.link({ first, 0 }, { binder, 0 });
	net.link({ first, 1 }, { p, 0 });
	net.link({ first, 2 }, { second, 0 });
	net.link({ first, 3 }, { q, 0 });
	net.link({ second, 1 }, { r, 0 });
	net.link({ second, 2 }, { s, 0 });

	assert(merge(&net, { first, 2 }, second) == first, "Four ports fit the room three ports had");
	assert(net.node(first).arity == 4);
	assert(same(net.peer({ first, 1 }), { p, 0 }) && *net.delta({ first, 1 }) == 0);
	assert(same(net.peer({ first, 2 }), { r, 0 }) && *net.delta({ first, 2 }) == 6);
	assert(same(net.peer({ first, 3 }), { q, 0 }) && *net.delta({ first, 3 }) == 7);
	assert(same(net.peer({ first, 4 }), { s, 0 }) && *net.delta({ first, 4 }) == 7);
	assert(net.every_wire_is_mutual());
}

fn void replicators_do_not_merge_when_the_second_may_still_be_paired() @test
{
	Net net;
	net.init();
	defer net.free();
	uint first = net.add(REPLICATOR, 1, 2);
	uint second = net.add(REPLICATOR, 1, 4);
	*net.delta({ first, 1 }) = 1;
	net.link({ first, 1 }, { second, 0 });
	assert(!can_merge(&net, { first, 1 }, second), "The first replicator is not known to be unpaired");
	net.node(first).flags.unpaired = true;
	assert(!can_merge(&net, { first, 1 }, second), "Level gap 2 exceeds the delta 1");
	net.node(second).level = 1;
	assert(!can_merge(&net, { first, 1 }, second), "The second replicator is below the first");
	net.node(second).flags.unpaired = true;
	assert(can_merge(&net, { first, 1 }, second));
}

fn void replicator_above_an_application_copies_it_and_shares_both_children() @test
{
	// two places share the application `f a`
	Net net;
	net.init();
	defer net.free();
	uint replicator = net.add(REPLICATOR, 2, 1);
	net.node(replicator).flags.unpaired = true;
	*net.delta({ replicator, 2 }) = 3;
	uint application = net.add(FAN, 2);
	uint f = net.add_variable("f");
	uint a = net.add_variable("a");
	uint u = net.add_variable("u");
	uint v = net.add_variable("v");
	net.link({ replicator, 0 }, { application, 1 });
	net.link({ application, 0 }, { f, 0 });
	net.link({ application, 2 }, { a, 0 });
	net.link({ replicator, 1 }, { u, 0 });
	net.link({ replicator, 2 }, { v, 0 });

	aux_fan_replicate(&net, replicator, application);
	Port first_copy = net.peer({ u, 0 });
	Port second_copy = net.peer({ v, 0 });
	assert(net.node(first_copy.node).kind == FAN && first_copy.slot == 1);
	assert(net.node(second_copy.node).kind == FAN && second_copy.slot == 1);
	Port shares_function = net.peer({ f, 0 });
	Port shares_argument = net.peer({ a, 0 });
	assert(shares_function.slot == 0 && shares_argument.slot == 0);
	assert(same(net.peer({ first_copy.node, 0 }), { shares_function.node, 1 }));
	assert(same(net.peer({ second_copy.node, 0 }), { shares_function.node, 2 }));
	assert(same(net.peer({ first_copy.node, 2 }), { shares_argument.node, 1 }));
	assert(same(net.peer({ second_copy.node, 2 }), { shares_argument.node, 2 }));
	assert(net.node(shares_function.node).flags.unpaired && net.node(shares_argument.node).flags.unpaired);
	assert(net.node(shares_argument.node).level == 1 && *net.delta({ shares_argument.node, 2 }) == 3);
	assert(net.every_wire_is_mutual());
}

// Regression test for Phase 2 term parser hardening (UX-01):
// - out-of-range integer literals return null from parse_term instead of panicking
// - valid terms like `(= 1 2)` parse cleanly
fn void term_parser_handles_operators_and_overflow() @test
{
	@pool()
	{
		assert(parse_term(tmem, "99999999999999999999999999999") == null, "overflowing integer must return null");
		Term* eq = parse_term(tmem, "(= 1 2)");
		assert(eq != null && eq.kind == OPERATION, "(= 1 2) must parse as an operation");
	};
}
