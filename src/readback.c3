module mito;
import std::collections::list;
import std::collections::set;

// Reads the term a canonical net stands for. Returns null when the net is not
// canonical, which after `normalize` means the reduction went wrong.
fn Term* readback(Allocator allocator, Net* net)
{
	List{uint} binders;  // abstraction nodes that enclose the port being read, outermost first
	binders.init(mem);
	defer binders.free();
	return read(allocator, net, net.peer(ROOT_PORT), &binders);
}

// Reads the call that ended a run (`Reduction.ending_call`), whose arguments
// are normal while the rest of the net is left as the reduction left it. The
// search from the root goes through the net as the walk does (`child_slot`),
// replicators met by their principal port included, which a reduction that
// ended early may leave above the call; it keeps the abstractions it is under,
// so that a variable bound outside the call reads as it does in the whole
// term, and it enters each node once. The nodes it entered are kept in a set,
// not in a flag per cell: the run command reads the call of every operation
// it performs, and the search usually enters a few nodes of a net that may
// hold millions of cells. Returns null when the call cannot be reached or read.
fn Term* readback_ending_call(Allocator allocator, Net* net, uint call)
{
	List{uint} binders;
	binders.init(mem);
	defer binders.free();
	List{WalkFrame} path;
	path.init(mem);
	defer path.free();
	HashSet{ulong} entered;
	entered.init(mem);
	defer entered.free();
	path.push({ .node = ROOT_NODE });
	// Each step goes to a child or leaves a node, and each node is entered at most
	// once by its principal port and once by an auxiliary port.
	ulong max_steps = 8 * (ulong)net.used + 8;
	for (ulong step = 0; step < max_steps && path.len() > 0; step++)
	{
		WalkFrame* frame = &path[path.len() - 1];
		uint slot;
		if (!child_slot(net, frame.node, frame.entered, frame.step, &slot))
		{
			if (net.kind_of(frame.node) == FAN && frame.entered == 0) binders.remove_last();
			path.remove_last();
			continue;
		}
		frame.step++;
		Port child = net.peer({ frame.node, slot });
		if (child.node == call && child.slot == 1) return read(allocator, net, child, &binders);
		Kind kind = net.kind_of(child.node);
		// A variable has nothing below it.
		ulong visit_key = ((ulong)child.node << 1) | (child.slot == 0 ? 1ul : 0ul);
		if ((kind == FAN && child.slot == 2) || !entered.add(visit_key)) continue;
		if (kind == FAN && child.slot == 0) binders.push(child.node);
		path.push({ .node = child.node, .entered = child.slot });
	}
	return null;
}

// The term a reduction that reached its end gives: the normal form, or the
// call that ended the run (ENDED_AT_A_CALL); null after a limit.
fn Term* readback_result(Allocator allocator, Net* net, Reduction* reduction)
{
	switch (reduction.outcome)
	{
		case NORMAL_FORM: return readback(allocator, net);
		case ENDED_AT_A_CALL: return readback_ending_call(allocator, net, reduction.ending_call);
		default: return null;
	}
}

struct ReadFrame @private
{
	uint node;
	uint slot;
	uint next_child;
	uint child_count;
	Term*[] parts;
	Term* first;
	Term* second;
	bool is_binder;
}

// The port of child `child_index` (0-based) of `frame`'s node.
fn Port read_child_port(Net* net, ReadFrame* frame, uint child_index) @private
{
	Node header = *net.node(frame.node);
	switch (header.kind)
	{
		case OPERATION:
			if (header.arity == 1) return net.peer({ frame.node, 0 });
			return net.peer({ frame.node, child_index == 0 ? 0 : 2 });
		case CONSTRUCTOR:
		case ARRAY:
			return net.peer({ frame.node, child_index + 1 });
		case MATCH:
			return net.peer({ frame.node, child_index == 0 ? 0 : child_index + 1 });
		case CALL:
			return looked_at_port(net, frame.node, net.call_state(frame.node).looked_at, child_index);
		case ARRAY_CONSTRUCTION:
			return looked_at_port(net, frame.node, net.construction_state(frame.node).looked_at, child_index);
		case UPDATE:
			return looked_at_port(net, frame.node, header.operands_taken, child_index);
		case LENGTH:
			return net.peer({ frame.node, 0 });
		case AT:
			if (header.arity == 1) return net.peer({ frame.node, 0 });
			return net.peer({ frame.node, child_index == 0 ? 0 : 2 });
		case FAN:
			if (frame.slot == 0) return net.peer({ frame.node, 1 });
			return net.peer({ frame.node, child_index == 0 ? 0 : 2 });
		default:
			unreachable("read_child_port called on leaf node");
	}
}

fn Port looked_at_port(Net* net, uint node, uint looked_at, uint index) @inline @private
{
	uint position = index + 1;
	uint slot = position <= looked_at ? position + 1 : position == looked_at + 1 ? 0 : position;
	return net.peer({ node, slot });
}

fn Term* finish_read_frame(Allocator allocator, Net* net, ReadFrame* frame, List{uint}* binders) @private
{
	Node header = *net.node(frame.node);
	switch (header.kind)
	{
		case OPERATION:
			bool keeps_first = header.arity == 1;
			Term* left = keeps_first
				? (header.flags.text ? text_term(allocator, net.arrays.text((uint)*net.value(frame.node)))
					: number_or_f64_term(allocator, header, *net.value(frame.node)))
				: frame.first;
			Term* right = keeps_first ? frame.first : frame.second;
			return operation_term(allocator, header.operation, left, right);
		case CONSTRUCTOR:
			return constructor_term(allocator, header.type, header.tag, frame.parts);
		case MATCH:
			return match_term(allocator, frame.first, frame.parts);
		case CALL:
			return call_term(allocator, header.function, frame.parts);
		case ARRAY_CONSTRUCTION:
			ArrayConstructionState state = *net.construction_state(frame.node);
			if (state.joins_text) return text_join_term(allocator, frame.parts);
			TypeIndex element_type = state.element_type_given ? header.type : ANY_TYPE;
			return array_term(allocator, element_type, state.element_type_given, false, frame.parts);
		case ARRAY:
			return array_term(allocator, header.type, true, true, frame.parts);
		case LENGTH:
			return length_term(allocator, frame.first);
		case AT:
			bool keeps_index = header.arity == 1;
			Term* position = keeps_index ? number_term(allocator, *net.value(frame.node)) : frame.first;
			Term* array = keeps_index ? frame.first : frame.second;
			return at_term(allocator, array, position);
		case UPDATE:
			return update_term(allocator, frame.parts[2], frame.parts[0], frame.parts[1]);
		case FAN:
			if (frame.is_binder)
			{
				binders.remove_last();
				return abstraction(allocator, frame.first);
			}
			return application(allocator, frame.first, frame.second);
		default:
			return null;
	}
}

// Iterative readback from `start`: avoids C stack overflow on deep normal forms
// (e.g., Church numerals or long Lists in unoptimized builds) and returns null
// on cycles or non-canonical/malformed nets.
fn Term* read(Allocator allocator, Net* net, Port start, List{uint}* binders) @private
{
	List{ReadFrame} stack;
	stack.init(mem);
	defer stack.free();

	Port current = start;
	bool descending = true;
	Term* produced = null;

	// Any acyclic path visits each node at most once, so stack depth stays <= net.used.
	// Total iterations are bounded by the size of the unfolded term; cycles hit the depth cap.
	while (true)
	{
		if (descending)
		{
			// Follow transparent replicators iteratively with cycle protection.
			uint rep_hops = 0;
			while (true)
			{
				if (current.node >= net.used) return null;
				Node header = *net.node(current.node);
				if (header.kind != REPLICATOR) break;
				if (current.slot == 0 || ++rep_hops > net.used) return null;
				current = net.peer({ current.node, 0 });
			}
			Node header = *net.node(current.node);
			Term* leaf = null;
			ReadFrame frame = { .node = current.node, .slot = current.slot };
			switch (header.kind)
			{
				case VARIABLE:
					if (current.slot != 0 || header.name >= net.names.len()) return null;
					leaf = free_variable(allocator, net.names[header.name]);
				case NUMBER:
					if (current.slot != 0) return null;
					leaf = number_or_f64_term(allocator, header, *net.value(current.node));
				case STORED_ARRAY:
					if (current.slot != 0 || header.stored_array >= net.arrays.array_count) return null;
					StoredArray stored = net.arrays.arrays[header.stored_array];
					Term*[] elements = alloc::new_array(allocator, Term*, stored.length);
					foreach (uint index, &element : elements)
					{
						*element = plain_term(allocator, stored.element_kind, *net.arrays.word(header.stored_array, index));
					}
					leaf = array_term(allocator, stored.element_type, true, true, elements);
				case TEXT:
					if (current.slot != 0 || header.stored_array >= net.arrays.array_count) return null;
					leaf = text_term(allocator, net.arrays.text(header.stored_array));
				case OPERATION:
					if (current.slot != 1) return null;
					if (header.arity == 1)
					{
						if (header.flags.text && (uint)*net.value(current.node) >= net.arrays.array_count) return null;
						frame.child_count = 1;
					}
					else if (header.arity == 2)
					{
						frame.child_count = 2;
					}
					else
					{
						return null;
					}
				case CONSTRUCTOR:
					if (current.slot != 0) return null;
					if (header.arity == 0)
					{
						leaf = constructor_term(allocator, header.type, header.tag, {});
					}
					else
					{
						frame.child_count = header.arity;
						frame.parts = alloc::new_array(allocator, Term*, header.arity);
					}
				case MATCH:
					if (current.slot != 1 || header.arity < 1) return null;
					frame.child_count = header.arity;
					frame.parts = alloc::new_array(allocator, Term*, (sz)header.arity - 1);
				case CALL:
					if (current.slot != 1) return null;
					frame.child_count = header.arity;
					frame.parts = alloc::new_array(allocator, Term*, header.arity);
				case ARRAY_CONSTRUCTION:
					if (current.slot != 1) return null;
					frame.child_count = header.arity;
					frame.parts = alloc::new_array(allocator, Term*, header.arity);
				case ARRAY:
					if (current.slot != 0) return null;
					uint count = header.element_count();
					if (count == 0)
					{
						leaf = array_term(allocator, header.type, true, true, {});
					}
					else
					{
						frame.child_count = count;
						frame.parts = alloc::new_array(allocator, Term*, count);
					}
				case LENGTH:
					if (current.slot != 1) return null;
					frame.child_count = 1;
				case AT:
					if (current.slot != 1) return null;
					if (header.arity == 1)
					{
						frame.child_count = 1;
					}
					else if (header.arity == 2)
					{
						frame.child_count = 2;
					}
					else
					{
						return null;
					}
				case UPDATE:
					if (current.slot != 1) return null;
					frame.child_count = 3;
					frame.parts = alloc::new_array(allocator, Term*, 3);
				case FAN:
					switch (current.slot)
					{
						case 0:
							binders.push(current.node);
							frame.is_binder = true;
							frame.child_count = 1;
						case 1:
							frame.child_count = 2;
						default:
							for (sz depth_at = binders.len(); depth_at > 0; depth_at--)
							{
								if ((*binders)[depth_at - 1] == current.node)
								{
									leaf = bound_variable(allocator, (uint)(binders.len() - depth_at));
									break;
								}
							}
							if (!leaf) return null;
					}
				default:
					return null;
			}
			if (leaf)
			{
				produced = leaf;
				descending = false;
			}
			else
			{
				if (stack.len() >= net.used)
				{
					if (frame.is_binder) binders.remove_last();
					return null;
				}
				stack.push(frame);
				ReadFrame* top_frame = &stack[stack.len() - 1];
				current = read_child_port(net, top_frame, 0);
				top_frame.next_child = 1;
			}
		}
		else
		{
			if (stack.len() == 0) return produced;
			ReadFrame* top_frame = &stack[stack.len() - 1];
			uint completed = top_frame.next_child - 1;
			Node header = *net.node(top_frame.node);
			switch (header.kind)
			{
				case OPERATION:
				case AT:
				case FAN:
					if (completed == 0) { top_frame.first = produced; } else { top_frame.second = produced; }
				case MATCH:
					if (completed == 0) { top_frame.first = produced; } else { top_frame.parts[completed - 1] = produced; }
				case LENGTH:
					top_frame.first = produced;
				default:
					top_frame.parts[completed] = produced;
			}
			if (top_frame.next_child < top_frame.child_count)
			{
				current = read_child_port(net, top_frame, top_frame.next_child);
				top_frame.next_child++;
				descending = true;
			}
			else
			{
				produced = finish_read_frame(allocator, net, top_frame, binders);
				stack.remove_last();
				if (!produced) return null;
			}
		}
	}
}

// The number a node with `header` holds in `value`, or keeps as its first
// operand: an F64 when its header says so, an I64 otherwise.
fn Term* number_or_f64_term(Allocator allocator, Node header, long value) @private
{
	return header.flags.f64 ? f64_term(allocator, bitcast(value, double)) : number_term(allocator, value);
}
