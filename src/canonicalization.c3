module mito;
import std::collections::list;

// The canonicalization rules of the paper's section 4. Unlike the interactions
// in rules.c3, they act on pairs that are not wired principal to principal.

// `second` is a replicator whose principal port is wired to `into`, an auxiliary
// port of the replicator `into.node`. They can merge when the first one is unpaired
// and the second one is unpaired too or provably so: 0 <= level gap <= delta of `into`.
fn bool can_merge(Net* net, Port into, uint second)
{
	Node first = *net.node(into.node);
	Node other = *net.node(second);
	if (first.kind != REPLICATOR || other.kind != REPLICATOR || into.slot == 0 || into.node == second) return false;
	if (!first.flags.unpaired) return false;
	if (other.flags.unpaired) return true;
	long level_gap = (long)other.level - (long)first.level;
	return 0 <= level_gap && level_gap <= *net.delta(into);
}

// The first replicator takes over the second one's auxiliary ports, each delta
// increased by the delta of `into`: the second one's first port goes where
// `into` was and the others follow the first one's last port. The first
// replicator stays where it is when it has room, and moves to a larger node
// otherwise. Returns the merged replicator.
fn uint merge(Net* net, Port into, uint second)
{
	uint first = into.node;
	uint first_arity = net.node(first).arity;
	uint second_arity = net.node(second).arity;
	assert(second_arity > 0, "A replicator has at least one auxiliary port");
	int delta_of_into = *net.delta(into);
	uint merged_arity = first_arity - 1 + second_arity;
	uint merged = first;
	bool in_place = auxiliary_capacity(merged_arity) == auxiliary_capacity(first_arity);
	if (!in_place)
	{
		merged = net.add(REPLICATOR, merged_arity, net.node(first).level);
		net.node(merged).flags.unpaired = true;
		net.link({ merged, 0 }, net.peer({ first, 0 }));
		for (uint slot = 1; slot <= first_arity; slot++)
		{
			if (slot == into.slot) continue;
			*net.delta({ merged, slot }) = *net.delta({ first, slot });
			net.link({ merged, slot }, net.peer({ first, slot }));
		}
		net.remove(first);
	}
	for (uint slot = 1; slot <= second_arity; slot++)
	{
		Port taken_over = { merged, slot == 1 ? into.slot : first_arity + slot - 1 };
		*net.delta(taken_over) = *net.delta({ second, slot }) + delta_of_into;
		net.link(taken_over, net.peer({ second, slot }));
	}
	// Publish the increased arity only after all new ports and deltas are in place.
	if (in_place) net.set_arity(first, merged_arity);
	net.remove(second);
	return merged;
}

// The paper's Figure 6. `replicator`'s principal port is wired to slot 1 of
// `below`, an application, an operation, a match or a call. That node is copied
// once per auxiliary port of the replicator, and for each of its other ports one
// exact copy of the replicator shares what is on that port. No copy changes
// its unpaired status. A call's method body is not in the net yet; each copy of
// the call moves it as that port's copy of the replicator would.
fn void aux_fan_replicate(Net* net, uint replicator, uint below)
{
	Node original = *net.node(replicator);
	Node copied = *net.node(below);
	@pool()
	{
		uint[] copies = mem::temp_array(uint, original.arity);
		for (uint slot = 1; slot <= original.arity; slot++)
		{
			uint copy = net.add(copied.kind, copied.arity, copied.level);
			net.copy_held_values(below, copy);
			if (copied.kind == CALL) move_call_past_replicator(net, copy, original.level, *net.delta({ replicator, slot }));
			net.link({ copy, 1 }, net.peer({ replicator, slot }));
			copies[slot - 1] = copy;
		}
		for (uint port = 0; port <= copied.arity; port++)
		{
			if (port == 1) continue;
			uint shares = copy_of_replicator(net, replicator);
			foreach (uint index, copy : copies) net.link({ copy, port }, { shares, index + 1 });
			net.link({ shares, 0 }, net.peer({ below, port }));
		}
	};
	net.remove(replicator);
	net.remove(below);
}

fn uint copy_of_replicator(Net* net, uint replicator) @private
{
	Node original = *net.node(replicator);
	uint copy = net.add(REPLICATOR, original.arity, original.level);
	net.node(copy).flags.unpaired = original.flags.unpaired;
	for (uint slot = 1; slot <= original.arity; slot++)
	{
		*net.delta({ copy, slot }) = *net.delta({ replicator, slot });
	}
	return copy;
}

// The auxiliary slots a walk continues through after entering `node` by `entered`,
// parent to child: an abstraction's body; the function then the argument of an
// application, and likewise every port but the result of every other
// application-like node; a constructor's fields and an array's elements; a
// replicator's principal port when entered by
// an auxiliary port, and all of its auxiliary ports when entered by the
// principal port. Returns false when `step` is past the last child. Reads only
// the node's kind and arity, which other agents write atomically.
fn bool child_slot(Net* net, uint node, uint entered, uint step, uint* slot) @inline
{
	Node header = net.read_header(node);
	Kind kind = header.kind;
	uint arity = header.arity;
	switch (kind)
	{
		case ROOT:
			*slot = 0;
			return step == 0;
		case FAN:
			if (entered == 0) { *slot = 1; return step == 0; }
			if (entered == 1) { *slot = step == 0 ? 0 : 2; return step < 2; }
			return false;
		case OPERATION:
		case MATCH:
		case CALL:
		case ARRAY_CONSTRUCTION:
		case LENGTH:
		case AT:
		case UPDATE:
			if (entered != 1) return false;
			*slot = step == 0 ? 0 : step + 1;
			return step < arity;
		case CONSTRUCTOR:
			if (entered != 0) return false;
			*slot = step + 1;
			return step < arity;
		case ARRAY:
			if (entered != 0) return false;
			*slot = step + 1;
			// An array's tag holds the upper bits of its element count; read from the atomic header snapshot.
			return step < header.element_count();
		case REPLICATOR:
			if (entered != 0) { *slot = 0; return step == 0; }
			*slot = step + 1;
			return step < arity;
		default:
			return false;
	}
}

// A step of a walk: the node, the slot the walk entered it by, and how many of
// its children the walk has gone to. With several agents, also the node's
// generation when the walk entered it, where the tasks made for its operands
// start on the agent's task stack, and whether the agent holds it. For the
// reducer's walks, whether the node stands in the body of an abstraction on
// the path, a fan entered by its principal port, which nobody applied.
struct WalkFrame
{
	uint node;
	uint entered;
	uint step;
	uint generation;
	uint tasks_from;
	bool held;
	bool in_a_body;
}

// The final step of a reduction: every node that cannot be reached from the root
// is removed and each wire into a removed node ends in an eraser instead. Then
// replicators lose the auxiliary ports that end in erasers, and a replicator
// left with one auxiliary port of delta zero becomes a plain wire.
fn void erase_unreachable(Net* net)
{
	for (uint node = 0; node < net.used; node = net.node_after(node)) net.node(node).flags.visited = false;

	List{WalkFrame} path;
	path.init(mem);
	defer path.free();
	net.node(ROOT_NODE).flags.visited = true;
	path.push({ .node = ROOT_NODE });
	ulong max_steps = 4 * (ulong)net.used + 4;
	for (ulong step = 0; step < max_steps && path.len() > 0; step++)
	{
		WalkFrame* frame = &path[path.len() - 1];
		uint slot;
		if (!child_slot(net, frame.node, frame.entered, frame.step++, &slot))
		{
			path.remove_last();
			continue;
		}
		Port child = net.peer({ frame.node, slot });
		if (net.node(child.node).flags.visited) continue;
		net.node(child.node).flags.visited = true;
		path.push({ .node = child.node, .entered = child.slot });
	}
	// An unused variable's eraser hangs off its abstraction and stays.
	for (uint node = 0; node < net.used; node = net.node_after(node))
	{
		Node header = *net.node(node);
		if (header.kind != ERASER) continue;
		Port owner = net.peer({ node, 0 });
		if (net.node(owner.node).flags.visited) net.node(node).flags.visited = true;
	}

	// Removal waits until every eraser is attached: a removed node's cells may be
	// reused by a new eraser, and a wire from a node still to be removed would
	// then mistake that eraser for the kept node it used to reach.
	for (uint node = 0; node < net.used; node = net.node_after(node))
	{
		Node header = *net.node(node);
		if (header.kind == FREE || header.flags.visited) continue;
		for (uint slot = 0; slot <= header.port_count(); slot++)
		{
			Port kept = net.peer({ node, slot });
			if (!net.node(kept.node).flags.visited) continue;
			uint eraser = net.add(ERASER);
			net.node(eraser).flags.visited = true;
			net.link({ eraser, 0 }, kept);
		}
	}
	for (uint node = 0; node < net.used; node = net.node_after(node))
	{
		Node header = *net.node(node);
		if (header.kind != FREE && !header.flags.visited) net.remove(node);
	}

	List{uint} worklist;
	worklist.init(mem);
	defer worklist.free();
	for (uint node = 0; node < net.used; node = net.node_after(node))
	{
		if (net.node(node).kind == REPLICATOR) worklist.push(node);
	}
	ulong max_decay_steps = (ulong)net.used * 4 + 1;
	for (ulong step = 0; step < max_decay_steps && worklist.len() > 0; step++)
	{
		uint node = worklist.pop()!!;
		if (net.node(node).kind != REPLICATOR) continue;
		Port below = net.peer({ node, 0 });
		if (decay(net, node) && below.node < net.used && net.node(below.node).kind == REPLICATOR)
		{
			worklist.push(below.node);
		}
	}
	for (uint node = 0; node < net.used; node = net.node_after(node)) net.node(node).flags.visited = false;
}

// Drops the auxiliary ports of `replicator` that end in erasers, together with
// those erasers; a replicator left with no port becomes an eraser on what it
// shared, pushed to `erasers_made` when given, and one left with a single port
// of delta zero becomes a plain wire. Returns true when the replicator was replaced.
fn bool decay(Net* net, uint replicator, List{uint}* erasers_made = null)
{
	Node original = *net.node(replicator);
	uint kept = 0;
	for (uint slot = 1; slot <= original.arity; slot++)
	{
		if (!ends_in_eraser(net, { replicator, slot })) kept++;
	}
	if (kept == original.arity && !(kept == 1 && *net.delta({ replicator, 1 }) == 0)) return false;

	Port below = net.peer({ replicator, 0 });
	if (kept == 0)
	{
		uint eraser = net.add(ERASER);
		net.link(below, { eraser, 0 });
		if (erasers_made) erasers_made.push(eraser);
	}
	else if (kept == 1)
	{
		for (uint slot = 1; slot <= original.arity; slot++)
		{
			if (ends_in_eraser(net, { replicator, slot })) continue;
			int d = *net.delta({ replicator, slot });
			if (d == 0)
			{
				net.link(below, net.peer({ replicator, slot }));
			}
			else
			{
				uint smaller = net.add(REPLICATOR, 1, original.level);
				net.node(smaller).flags.unpaired = original.flags.unpaired;
				net.link({ smaller, 0 }, below);
				*net.delta({ smaller, 1 }) = d;
				net.link({ smaller, 1 }, net.peer({ replicator, slot }));
			}
			break;
		}
	}
	else
	{
		uint smaller = net.add(REPLICATOR, kept, original.level);
		net.node(smaller).flags.unpaired = original.flags.unpaired;
		net.link({ smaller, 0 }, below);
		uint next = 0;
		for (uint slot = 1; slot <= original.arity; slot++)
		{
			if (ends_in_eraser(net, { replicator, slot })) continue;
			next++;
			*net.delta({ smaller, next }) = *net.delta({ replicator, slot });
			net.link({ smaller, next }, net.peer({ replicator, slot }));
		}
	}
	for (uint slot = 1; slot <= original.arity; slot++)
	{
		Port end = net.peer({ replicator, slot });
		if (end.slot == 0 && net.node(end.node).kind == ERASER && net.peer(end).node == replicator) net.remove(end.node);
	}
	net.remove(replicator);
	return true;
}

fn bool ends_in_eraser(Net* net, Port port) @private
{
	Port end = net.peer(port);
	return end.slot == 0 && net.node(end.node).kind == ERASER;
}
