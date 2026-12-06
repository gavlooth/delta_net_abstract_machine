module mito;
import std::collections::list;
import std::atomic;

// ENDED_AT_A_CALL: the walk from the root reached a call of a function that
// ends the run (see `Definitions.add_function`), with its selecting arguments
// taken; the call's arguments were then reduced to their normal form, and the
// rest of the net is left as it was.
enum Outcome { NORMAL_FORM, ENDED_AT_A_CALL, INTERACTION_LIMIT, SIZE_LIMIT, TIME_LIMIT }

struct Reduction
{
	ulong[Rule::values.len] applied;  // how often each rule ran, indexed by Rule
	Outcome outcome;
	uint ending_call;                 // with ENDED_AT_A_CALL: the node of the call that ended the run
}

// One cell is 8 bytes, so a net stops growing at 1 GiB unless told otherwise.
const uint DEFAULT_MAX_CELLS = 1 << 27;

fn ulong Reduction.total(&self)
{
	ulong total = 0;
	foreach (count : self.applied) total += count;
	return total;
}

fn void Reduction.add(&self, Reduction* other)
{
	foreach (index, count : other.applied) self.applied[index] += count;
}

// What became of an attempt to apply a rule.
enum Attempt
{
	APPLIED,
	NOT_APPLIED,  // no rule applies there
	TRY_AGAIN,    // another agent holds a lock on one of the nodes, or changed them meanwhile
	NO_ROOM,      // the rule would grow the net past its limit
}

// The walk of one agent through the net, and what it counts. With one thread,
// `agent` is null and every lock below is a no-op.
struct Reducer
{
	Net* net;
	Jit* jit;
	List{WalkFrame} path;
	List{uint} visited;   // when not shared: the nodes whose visited flag this reducer set (see `forget_visits`)
	List{Port} outside;   // ports wired to the nodes of the rule being applied, from outside them
	List{uint} erasers;   // erasers to apply after a rule
	List{Port} merges;    // auxiliary ports of replicators that may face a replicator to merge, after a rule
	Reduction result;
	ulong remaining;
	uint max_cells;
	bool out_of_room;
	bool erased_a_node_on_the_path;
	Agent* agent;         // with several agents: the one walking; null with one thread
	Task* task;           // the operand this walk reduces to weak head normal form; null for the walk from the root
	uint checks;          // calls of `can_go_on`, to look at the clock and the task now and then
	bool shared;          // other agents may work in the net: rules lock, frames note generations
	uint walk;            // the number of this reducer's current walk, when it has an agent
	ulong* visits;        // with an agent, per cell: a walk number << 32 | the node's generation when that walk entered it
	uint ending_call;     // the call that ended the run, once the walk from the root reached it; walks then start there
	bool reached_an_ending_call_while_shared;  // the walker did, while other agents worked in the net: it walks again alone
	bool marks_hold_until_a_rule;  // the walk from the root forgets what it saw at each rule (see `forget_visits`)
	uint selected_method;          // cached method index from `can_interact` for the current pair, or uint::max
}

fn void Reducer.init_lists(&self)
{
	self.path.init(mem);
	self.visited.init(mem);
	self.outside.init(mem);
	self.erasers.init(mem);
	self.merges.init(mem);
	self.selected_method = uint::max;
}

fn void Reducer.free_lists(&self)
{
	self.path.free();
	self.visited.free();
	self.outside.free();
	self.erasers.free();
	self.merges.free();
}

// Reduces the net to its canonical normal form in the paper's order:
// first the core interactions and replicator merging, leftmost-outermost, until
// none applies; then the same with aux fan replication; then the final erasure.
// After every rule, the erasers it left next to the rewired wires are applied at
// once, and replicators it left facing each other merge at once (see
// `apply_collected_erasers_and_merges`).
// When the walk from the root reaches a call of a function that ends the run
// with its selecting arguments taken, the reduction ends there instead
// (ENDED_AT_A_CALL): the walks of both phases go on from that call only, so
// that its arguments reach their normal form, and the rest of the net stays as
// it is, without the final erasure.
// Stops early, leaving the net as it is, after `max_interactions` rule
// applications or before a rule would grow the net past `max_cells`. The limit
// is at most half of what the net reserves: the final erasure needs room too.
// With a `jit`, the rules that copy nodes run as compiled code where it exists.
// With `workers` of more than one agent, the first phase runs on all of them
// (see parallel.c3); with one agent or none, on this thread alone.
fn Reduction normalize(Net* net, ulong max_interactions = ulong::max, uint max_cells = DEFAULT_MAX_CELLS, Jit* jit = null,
	Workers* workers = null)
{
	if (workers && workers.agents.len > 1) return normalize_together(net, workers, max_interactions, max_cells, jit);
	return normalize_alone(net, max_interactions, max_cells, jit, 0);
}

// `normalize` on this thread. With an `ending_call`, which the walker of
// several agents reached, the walks start at that call.
fn Reduction normalize_alone(Net* net, ulong max_interactions, uint max_cells, Jit* jit, uint ending_call)
{
	max_cells = min(max_cells, net.capacity / 2);
	Reducer reducer = { .net = net, .jit = jit, .remaining = max_interactions, .max_cells = max_cells, .ending_call = ending_call,
		.marks_hold_until_a_rule = may_end_the_run(net) };
	reducer.init_lists();
	defer
	{
		reducer.clear_visit_flags();
		reducer.free_lists();
	}

	// Rules take small arrays from the temporary allocator in pools of their own.
	// When the caller's pool has little room left, each of those would get new
	// memory from the heap; one pool for the whole reduction makes them cheap.
	@pool()
	{
		while (reducer.walk_once(false)) {}
		while (reducer.walk_once(true)) {}
		if (reducer.out_of_room)
		{
			reducer.result.outcome = SIZE_LIMIT;
		}
		else if (reducer.remaining == 0)
		{
			reducer.result.outcome = INTERACTION_LIMIT;
		}
		else if (reducer.ending_call)
		{
			reducer.result.outcome = ENDED_AT_A_CALL;
			reducer.result.ending_call = reducer.ending_call;
			// Flags of the last walk would hide nodes from a reduction that goes
			// on from here (`resume_at_ending_call`).
			reducer.clear_visit_flags();
		}
		else
		{
			reducer.result.outcome = NORMAL_FORM;
			erase_unreachable(net);
		}
	};
	return reducer.result;
}

// After a reduction that ended at `call` (ENDED_AT_A_CALL): puts `value`, a
// closed term, where the call gives its result, and erases the call with its
// arguments, as if the call had given `value`. Reducing the net again goes on
// from there. This is how the run command answers an operation it performs
// (outside.c3). Returns the erasure rules applied.
fn Reduction resume_at_ending_call(Net* net, uint call, Term* value, uint max_cells = 0)
{
	uint limit = max_cells > 0 ? min(max_cells, net.capacity / 2) : net.capacity / 2;
	Reducer reducer = { .net = net, .remaining = ulong::max, .max_cells = limit };
	reducer.init_lists();
	defer
	{
		reducer.clear_visit_flags();
		reducer.free_lists();
	}
	uint arity = net.arity_of(call);
	uint level = net.call_state(call).level;
	Port result = net.peer({ call, 1 });
	// Slot 0 faces the last argument the call looked at, the others the rest.
	for (uint slot = 0; slot <= arity; slot++)
	{
		if (slot == 1) continue;
		uint eraser = net.add(ERASER);
		net.link({ eraser, 0 }, net.peer({ call, slot }));
		reducer.erasers.push(eraser);
	}
	net.remove(call);
	encode_at(net, value, result, level);
	@pool()
	{
		reducer.apply_collected_erasers_and_merges();
	};
	return reducer.result;
}

// Whether the walk may go on: no limit reached, and with several agents, no
// agent stopped the reduction and the operand this walk reduces is still wanted.
fn bool Reducer.can_go_on(&self) @inline
{
	if (self.out_of_room) return false;
	if (!self.agent) return self.remaining > 0;
	// The walk from the root looks at the stop flag and the clock once every
	// 1024 checks, and at the shared budget when its own interactions run out;
	// a limit another agent reached stops it that much later. A task's walk
	// looks every time, since its node may be gone.
	if (!self.task)
	{
		bool check_now = (++self.checks & 1023) == 0;
		if (self.remaining > 0 && !check_now) return true;
	}
	return self.agent.can_go_on(self);
}

// The cells the net has handed out; with several agents, they take more at once.
fn uint Reducer.cells_used(&self) @inline => self.agent ? @atomic_load(self.net.used, RELAXED) : self.net.used;

// Whether the net stays within `max_cells` after growing by `new_cells`.
// Every node a rule creates is counted as new cells, reused or not.
fn bool Reducer.has_room_for(&self, ulong new_cells)
{
	uint used = self.cells_used();
	if (used + new_cells <= self.max_cells) return true;
	self.out_of_room = true;
	if (self.agent) self.agent.together.stop_with(SIZE_LIMIT);
	return false;
}

fn bool Reducer.has_room_to_interact(&self, uint a, uint b)
{
	Net* net = self.net;
	Node x = *net.node(a);
	Node y = *net.node(b);
	if (annihilates(x, y)) return true;
	// A comparison makes a Bool, a constructor of two cells.
	if ((x.kind == OPERATION && (y.kind == NUMBER || y.kind == TEXT)) || ((x.kind == NUMBER || x.kind == TEXT) && y.kind == OPERATION))
	{
		return self.has_room_for(2);
	}
	if (x.kind == CALL && is_value(y.kind)) return self.has_room_for(cells_added_by_call(net, a, b, self.selected_method));
	if (y.kind == CALL && is_value(x.kind)) return self.has_room_for(cells_added_by_call(net, b, a, self.selected_method));
	if (x.kind == UPDATE && is_value(y.kind)) return self.has_room_for(cells_added_by_update(net, a, b));
	if (y.kind == UPDATE && is_value(x.kind)) return self.has_room_for(cells_added_by_update(net, b, a));
	// A length or an at of an array node makes at most a number and one eraser
	// per element; of a stored array or a text, only a number or a constructor.
	if ((x.kind == LENGTH || x.kind == AT) && y.kind == ARRAY) return self.has_room_for(3 + 2 * (ulong)y.port_count());
	if ((y.kind == LENGTH || y.kind == AT) && x.kind == ARRAY) return self.has_room_for(3 + 2 * (ulong)x.port_count());
	if (x.kind == ARRAY_CONSTRUCTION && is_value(y.kind))
	{
		ArrayConstructionState state = *net.construction_state(a);
		return self.has_room_for(state.looked_at + 1 < x.arity ? 0 : state.joins_text ? 3 : 2 + (ulong)x.arity);
	}
	if (y.kind == ARRAY_CONSTRUCTION && is_value(x.kind))
	{
		ArrayConstructionState state = *net.construction_state(b);
		return self.has_room_for(state.looked_at + 1 < y.arity ? 0 : state.joins_text ? 3 : 2 + (ulong)y.arity);
	}
	if ((x.kind == LENGTH || x.kind == AT || y.kind == LENGTH || y.kind == AT) && (refers_to_store(x.kind) || refers_to_store(y.kind)))
	{
		return self.has_room_for(3);
	}
	return self.has_room_for((ulong)y.port_count() * x.cell_count_of_node() + (ulong)x.port_count() * y.cell_count_of_node());
}

fn bool Reducer.has_room_to_merge(&self, uint first, uint second)
{
	ulong merged_arity = (ulong)self.net.node(first).arity - 1 + self.net.node(second).arity;
	if (merged_arity <= ushort::max) return self.has_room_for(2 + 2 * (ulong)auxiliary_capacity((uint)merged_arity));
	self.out_of_room = true;
	if (self.agent) self.agent.together.stop_with(SIZE_LIMIT);
	return false;
}

// One copy of the node below per auxiliary port of the replicator, and one copy
// of the replicator per port of that node.
fn bool Reducer.has_room_to_copy_application(&self, uint replicator, uint below)
{
	Node header = *self.net.node(replicator);
	Node copied = *self.net.node(below);
	return self.has_room_for((ulong)header.arity * copied.cell_count_of_node()
		+ ((ulong)copied.arity + 1) * header.cell_count_of_node());
}

// Locks for a rule. With one thread, and for the walker while no other agent
// works in the net (see `Reducer.shared`), they always succeed and do nothing.
// Otherwise a rule locks its nodes and every neighbour whose port it rewires; a
// lock that another agent holds makes the attempt fail, and the caller tries
// again after releasing all of its locks (see parallel.c3).
fn bool Reducer.lock(&self, uint node) @inline => !self.shared || self.agent.try_lock(node);
fn bool Reducer.lock_neighbors(&self, uint node) @inline => !self.shared || self.agent.lock_neighbors(node);
fn bool Reducer.held_by_another(&self, uint node) @inline => self.shared && self.agent.held_by_another(node);

fn Attempt Reducer.unlocked(&self, Attempt attempt) @inline
{
	if (self.shared) self.agent.unlock_all();
	return attempt;
}

fn void Reducer.pause(&self) @inline
{
	if (self.agent) self.agent.pause();
}

// Visits of the current walk. A walk enters a node once and passes it by
// afterwards, as having seen what is below it. Each node on the walk's path
// is marked as such, so that the walk never enters a node it stands below.
//
// Whether a call ends the run depends on the path that reaches it, so in a
// program with a function that ends the run (`may_end_the_run`), what the walk
// from the root saw below a node holds only for paths like the one it came
// by, and only while the net below is as it was. A mark then also says whether
// the walk entered the node only in the body of an abstraction nobody applied,
// where a call that ends the run below it does not end it: from outside every
// body, the walk enters such a node again. And every rule the walk applies,
// or the tasks it joins applied, ends what its marks say, apart from the marks
// of its path: an application reduced after the walk went through the body of
// a function whose copies share that body puts its argument below that body,
// where the walk, coming by the application's own path, has to find it. So
// the walk enters a node again only after a rule, which keeps a term shared
// many times over, as in Church numerals, from being walked once per path.
// Elsewhere, and for a task's walk, which reduces an operand to weak head
// normal form, a mark holds until the walk ends.
//
// With one thread, and for the walker while it works alone, marks are flags
// in the node headers, those of visits listed in `visited` and cleared when
// they end; while agents share the net, each walk has its own even numbers and
// marks nodes in its agent's table with a number and the node's generation:
// the walk's number, plus one for a visit in a body, and a bit for a node on
// the path. Flags set while the net was shared stay listed until the walker
// works alone again, when no other agent can be writing those headers.
fn void Reducer.forget_visits(&self)
{
	if (self.agent) self.take_a_walk_number();
	if (!self.shared) self.clear_visit_flags();
}

// After a rule, or after joining tasks, in a program that may end the run.
fn void Reducer.forget_what_the_walk_saw(&self) @inline
{
	if (!self.marks_hold_until_a_rule || self.task) return;
	self.forget_visits();
}

fn void Reducer.take_a_walk_number(&self) @inline
{
	// Numbers stay below 2^31 and even: the top bit of a mark is ON_THE_PATH.
	self.agent.walks = (self.agent.walks + 2) & 0x7FFF_FFFE;
	if (self.agent.walks == 0)
	{
		for (uint i = 0; i < self.agent.visited_cells; i++)
		{
			self.agent.visited[i] &= ON_THE_PATH;
			self.agent.visited_by_helper[i] &= ON_THE_PATH;
		}
		self.agent.walks = 2;
	}
	self.walk = self.agent.walks;
}

fn void Reducer.clear_visit_flags(&self)
{
	foreach (node : self.visited) self.net.node(node).flags.visited = false;
	self.visited.clear();
}

// Whether the program of `net` has a function that ends the run.
fn bool may_end_the_run(Net* net) => net.definitions && net.definitions.has_a_function_that_ends_the_run();

// In an agent's table of visits: a node on the walk's path, and a visit in a body.
const ulong ON_THE_PATH = 1UL << 63;
const ulong VISIT_IN_A_BODY = 1UL << 32;

fn ulong Reducer.visit_mark(&self, uint node) @inline
{
	return (ulong)self.walk << 32 | self.agent.together.generation_of(node);
}

fn bool Reducer.is_on_the_path(&self, uint node) @inline
{
	if (self.shared) return (self.visits[node] & ON_THE_PATH) != 0 && (uint)self.visits[node] == self.agent.together.generation_of(node);
	return self.net.node(node).flags.on_the_path;
}

// Whether the walk need not enter `node`, which would stand in the body of an
// abstraction nobody applied when `in_a_body`.
fn bool Reducer.has_entered(&self, uint node, bool in_a_body) @inline
{
	if (self.shared)
	{
		ulong mark = self.visits[node];
		if ((mark & ON_THE_PATH) != 0 && (uint)mark == self.agent.together.generation_of(node)) return true;
		ulong seen = self.visit_mark(node);
		if ((mark & ~(ON_THE_PATH | VISIT_IN_A_BODY)) != seen) return false;
		return in_a_body || !self.marks_hold_until_a_rule || (mark & VISIT_IN_A_BODY) == 0;
	}
	NodeFlags flags = self.net.node(node).flags;
	if (flags.on_the_path) return true;
	if (!flags.visited) return false;
	return in_a_body || !self.marks_hold_until_a_rule || !flags.visited_in_a_body;
}

fn void Reducer.mark_visited(&self, uint node, bool in_a_body)
{
	if (self.shared)
	{
		self.visits[node] = self.visit_mark(node) | (in_a_body ? VISIT_IN_A_BODY : 0) | ON_THE_PATH;
		return;
	}
	Node* header = self.net.node(node);
	header.flags.on_the_path = true;
	header.flags.visited_in_a_body = in_a_body;
	if (header.flags.visited) return;  // entered again from outside every body: listed already
	header.flags.visited = true;
	self.visited.push(node);
	if (self.visited.len() > self.net.used) self.drop_visited_entries_not_needed();
}

// The walk leaves `node`, which keeps its visit.
fn void Reducer.leave_the_path_at(&self, uint node) @inline
{
	if (self.shared)
	{
		self.visits[node] &= ~ON_THE_PATH;
		return;
	}
	Node* header = self.net.node(node);
	if (header.kind != FREE) header.flags.on_the_path = false;
}

// The walk will enter `node` again.
fn void Reducer.forget_visit(&self, uint node)
{
	if (self.shared)
	{
		self.visits[node] = 0;
		return;
	}
	Node* header = self.net.node(node);
	if (header.kind == FREE) return;
	header.flags.visited = false;
	header.flags.on_the_path = false;
}

// Whether the node of `frame` is still the one the walk entered.
fn bool Reducer.is_still_there(&self, WalkFrame* frame) @inline
{
	if (self.shared) return self.agent.together.generation_of(frame.node) == frame.generation;
	Node header = *self.net.node(frame.node);
	return header.kind != FREE && header.flags.on_the_path;
}

// Whether `frame` is the frame of the operand a task reduces: the first frame
// of its walk, on the node that waits for the operand.
fn bool Reducer.is_operand_frame(&self, WalkFrame* frame) @inline
{
	return self.task && frame == &self.path[0];
}

// One walk from the root, parent to child, applying every rule it meets on the
// way and continuing from the wire above the rewritten nodes. Returns whether it
// applied any rule; a walk that applies none has seen every reachable node, so
// the net is then normal for this phase.
//
// With several agents, a task's walk starts at the node that waits for the
// operand instead, goes only through the nodes that weak head normal form needs
// (see `leads_to_weak_head_work`), and never applies a rule to that node.
fn bool Reducer.walk_once(&self, bool with_aux_fan_replication)
{
	Net* net = self.net;
	self.forget_visits();
	self.path.clear();
	uint tasks_from = self.agent ? self.agent.task_top : 0;
	if (self.task)
	{
		self.path.push({ .node = self.task.node, .generation = self.task.generation, .tasks_from = tasks_from });
	}
	else if (self.ending_call)
	{
		self.path.push({ .node = self.ending_call, .entered = 1, .tasks_from = tasks_from });
	}
	else
	{
		self.path.push({ .node = ROOT_NODE, .tasks_from = tasks_from });
	}
	bool applied_any = false;

	while (self.path.len() > 0 && self.can_go_on())
	{
		WalkFrame* frame = &self.path[self.path.len() - 1];
		if (self.shared && !self.is_still_there(frame))
		{
			self.leave_removed_nodes_on_the_path();
			continue;
		}
		// The walker's own tasks are active or joined while its stack holds
		// any; it looks at the other agents' tasks only when it holds none.
		if (self.shared && self.is_the_walker() && self.agent.task_top == 0 && self.agent.may_work_alone())
		{
			self.work_alone();
			continue;
		}
		bool operand_frame = self.is_operand_frame(frame);
		uint slot;
		Port child;
		if (operand_frame)
		{
			Attempt read = self.read_operand(frame, &slot, &child);
			if (read == TRY_AGAIN)
			{
				self.pause();
				continue;
			}
			if (read == NOT_APPLIED)
			{
				self.leave_frame();
				continue;
			}
		}
		else
		{
			if (!child_slot(net, frame.node, frame.entered, frame.step, &slot) || (self.task && frame.step > 0))
			{
				self.leave_frame();
				continue;
			}
			if (self.agent && frame.tasks_from < self.agent.task_top && !self.agent.join_task_at(self, frame, slot)) continue;
			if (!self.shared)
			{
				child = net.peer({ frame.node, slot });
			}
			else if (!self.read_child(frame, slot, &child))
			{
				self.pause();
				continue;
			}
		}
		Rule rule;
		Attempt interaction = NOT_APPLIED;
		if (!operand_frame && slot == 0 && child.slot == 0 && self.may_interact(frame.node, child.node))
		{
			// Two principal ports meet. Both nodes go; the walk resumes one step up,
			// on the wire that led to the node it stood on. A node that only took
			// part of what it waits for (an operand, an argument's or an element's
			// type, an index) stays, and the walk goes on from it.
			interaction = self.apply_interaction(frame.node, child.node, &rule);
			if (interaction == TRY_AGAIN)
			{
				self.pause();
				continue;
			}
			if (interaction == NO_ROOM) break;
			if (interaction == APPLIED && !rule_keeps_the_waiting_node(rule))
			{
				self.leave_frame();
				self.path[self.path.len() - 1].step--;
			}
		}
		// The walk stands on a replicator it entered by an auxiliary port, whose
		// principal port faces another replicator's auxiliary port: the one it
		// stands on merges into that one when they can, and the walk leaves it.
		if (interaction != APPLIED && !operand_frame && slot == 0 && child.slot != 0 && net.kind_of(frame.node) == REPLICATOR
			&& net.kind_of(child.node) == REPLICATOR)
		{
			Attempt merged = self.merge_from_above(frame.node, child, &rule);
			if (merged == TRY_AGAIN)
			{
				self.pause();
				continue;
			}
			if (merged == NO_ROOM) break;
			if (merged == APPLIED)
			{
				interaction = APPLIED;
				self.leave_frame();
				self.path[self.path.len() - 1].step--;
			}
		}
		// The walk from the root stands on a call that ends the run, at its last
		// selecting argument, which is a value. A call in the body of an
		// abstraction on the walk's path stands in a function nobody applied,
		// whose body the program never runs: it stays as a call without a
		// method. Otherwise, with other agents in the net, they stop, and this
		// thread walks from the root again alone (see `normalize_together`). A
		// call that a replicator shares is first copied out of it
		// (AUX_FAN_REPLICATION), so that the run ends at the copy on this walk's
		// path, whose arguments read back as this path sees them. Then the walks
		// go on from that call only.
		if (interaction != APPLIED && !self.task && !self.ending_call && slot == 0 && child.slot == 0
			&& net.kind_of(frame.node) == CALL && is_value(net.kind_of(child.node)))
		{
			Attempt reached = self.reaches_a_call_that_ends_the_run(frame, child);
			if (reached == TRY_AGAIN)
			{
				self.pause();
				continue;
			}
			if (reached == APPLIED && frame.in_a_body) reached = NOT_APPLIED;
			if (reached == APPLIED && self.shared)
			{
				self.reached_an_ending_call_while_shared = true;
				@atomic_store(self.agent.together.stop, true);
				applied_any = true;
				break;
			}
			if (reached == APPLIED)
			{
				sz shared_at = self.deepest_sharing_replicator_on_the_path();
				if (shared_at < 0)
				{
					self.ending_call = frame.node;
					if (self.agent) @atomic_store(self.agent.together.stop, true);
					applied_any = true;
					break;
				}
				uint replicator = self.path[shared_at].node;
				uint below = self.path[shared_at + 1].node;
				if (!self.has_room_to_copy_application(replicator, below)) break;
				self.note_outside_ports(replicator, below);
				if (self.jit) { self.jit.aux_fan_replicate(net, replicator, below); } else { aux_fan_replicate(net, replicator, below); }
				rule = AUX_FAN_REPLICATION;
				self.collect_erasers_and_merges_after_rule();
				// The walk reads the wire into the replicator again, and enters the
				// nodes below it again, through the copies.
				for (sz left = shared_at + 2; left < self.path.len(); left++) self.forget_visit(self.path[left].node);
				while (self.path.len() > shared_at) self.leave_frame();
				self.path[shared_at - 1].step--;
				interaction = APPLIED;
			}
		}
		if (interaction != APPLIED)
		{
			Attempt canonicalized = operand_frame ? Attempt.NOT_APPLIED : self.canonicalize_at(child, with_aux_fan_replication, &rule);
			if (canonicalized == TRY_AGAIN)
			{
				self.pause();
				continue;
			}
			if (canonicalized == NO_ROOM) break;
			if (canonicalized != APPLIED)
			{
				self.enter(child);
				continue;
			}
		}
		self.result.applied[rule.ordinal]++;
		self.remaining--;
		applied_any = true;
		self.apply_collected_erasers_and_merges();
		if (self.erased_a_node_on_the_path) self.leave_removed_nodes_on_the_path();
		self.forget_what_the_walk_saw();
		if (self.agent)
		{
			Agent* agent = self.agent;
			agent.failed_attempts = 0;
			// Tasks the walk has not got to after this many rules go to the others.
			if (agent.unpublished_from < agent.task_top && ++agent.rules_since_unpublished >= agent.workers.publish_after_rules)
			{
				agent.publish_tasks(self);
			}
		}
	}
	while (self.path.len() > 0) self.leave_frame();
	return applied_any;
}

// Whether the call of `frame` ends the run, its principal port meeting the
// value `child`. With several agents, read under the call's lock.
fn Attempt Reducer.reaches_a_call_that_ends_the_run(&self, WalkFrame* frame, Port child)
{
	Net* net = self.net;
	if (!self.lock(frame.node)) return self.unlocked(TRY_AGAIN);
	if (self.shared && self.agent.together.generation_of(frame.node) != frame.generation) return self.unlocked(TRY_AGAIN);
	Port facing = net.peer({ frame.node, 0 });
	bool reached = facing.node == child.node && facing.slot == 0 && call_ends_the_run(net, frame.node);
	return self.unlocked(reached ? Attempt.APPLIED : Attempt.NOT_APPLIED);
}

// The walk from the root stands on a call that ends the run. When a replicator
// on its path, entered by an auxiliary port, shares the call, the call stands
// for each of the replicator's users, and its arguments read back only for
// all of them at once. Returns the frame of the deepest such replicator whose
// principal port meets slot 1 of the next node on the path, an application,
// an operation, a match or a call, which AUX_FAN_REPLICATION copies so that
// the replicator moves one node down the path; or -1 when nothing shares it.
fn sz Reducer.deepest_sharing_replicator_on_the_path(&self)
{
	Net* net = self.net;
	for (sz depth = (sz)self.path.len() - 2; depth > 0; depth--)
	{
		WalkFrame* frame = &self.path[depth];
		if (net.kind_of(frame.node) != REPLICATOR || frame.entered == 0) continue;
		WalkFrame* below = &self.path[depth + 1];
		return below.entered == 1 && is_application_like(net.kind_of(below.node)) ? depth : -1;
	}
	return -1;
}

// Steps from the top frame to `child`, unless the walk has been there already
// or, for a task, weak head normal form does not need it. With several agents,
// a replicator entered by an auxiliary port is held first (see
// `Agent.hold`), and the operands of the entered node that are not reduced yet
// become tasks other agents can take.
fn void Reducer.enter(&self, Port child)
{
	Net* net = self.net;
	WalkFrame* frame = &self.path[self.path.len() - 1];
	if (self.task && !leads_to_weak_head_work(net, child))
	{
		frame.step++;
		return;
	}
	bool in_a_body = frame.in_a_body || (child.slot == 0 && net.kind_of(child.node) == FAN);
	if (self.has_entered(child.node, in_a_body))
	{
		frame.step++;
		return;
	}
	uint generation = 0;
	bool held = false;
	if (self.shared)
	{
		generation = self.agent.together.generation_of(child.node);
		if (net.kind_of(child.node) == REPLICATOR && child.slot != 0)
		{
			switch (self.agent.hold(self, child.node, generation))
			{
				case HELD:
					held = true;
				case HELD_ALREADY:
					break;
				case GONE:
					self.pause();
					return;
				case WAITING_IN_A_CYCLE:
					frame.step++;
					return;
				case STOPPED:
					return;
			}
		}
	}
	frame.step++;
	self.mark_visited(child.node, in_a_body);
	uint tasks_from = self.agent ? self.agent.task_top : 0;
	self.path.push({ child.node, child.slot, 0, generation, tasks_from, held, in_a_body });
	if (self.agent && self.agent.workers.agents.len > 1) self.agent.make_tasks_for(self, child.node, child.slot);
}

// Leaves the top frame; its node keeps its visit. With several agents, the
// walk first waits for the tasks made for its node, asking them to stop when
// the node is gone, and lets
// go of the replicator it held. A task's walk leaves a node that is still there
// only when the node cannot go on with the operand it waits for, or the task
// stops: weak head normal form does not need the node's other operands, so
// their tasks are asked to stop too. Otherwise a task beside an operand that
// stops at a call that ends the run could reduce one that never ends, and the
// walk from the root would wait for it before reaching that call.
fn void Reducer.leave_frame(&self)
{
	WalkFrame frame = self.path[self.path.len() - 1];
	self.path.remove_last();
	if (self.agent && frame.tasks_from < self.agent.task_top)
	{
		bool wanted = !self.task && self.is_still_there(&frame) && self.can_go_on();
		self.agent.finish_tasks_from(self, frame.tasks_from, !wanted);
	}
	self.leave_the_path_at(frame.node);
	if (self.agent && frame.held) self.agent.let_go(frame.node, frame.generation);
}

// The child at `slot` of the top frame, read while other agents may relink
// it: false, to read again later, when the frame's node is gone or another
// agent is in the middle of a rule on the child.
fn bool Reducer.read_child(&self, WalkFrame* frame, uint slot, Port* child)
{
	Net* net = self.net;
	Together* together = self.agent.together;
	if ((ulong)frame.node + 1 + slot >= net.capacity) return false;
	*child = net.peer({ frame.node, slot });
	if (child.node >= net.capacity) return false;
	ulong word = together.load_word(child.node);
	if ((word & LOCKED) && (word & LOCKER_BITS) != self.agent.locker) return false;
	return together.generation_of(frame.node) == frame.generation;
}

// For a task's walk: the slot of the waiting node that leads to the operand,
// and the operand's port, read under the node's lock. NOT_APPLIED when the walk
// has come back past the operand, or the node is gone or has taken the operand.
fn Attempt Reducer.read_operand(&self, WalkFrame* frame, uint* slot, Port* child)
{
	if (frame.step > 0) return NOT_APPLIED;
	Net* net = self.net;
	if (!self.lock(frame.node)) return self.unlocked(TRY_AGAIN);
	bool found = self.agent.together.generation_of(frame.node) == frame.generation
		&& operand_slot(net, frame.node, self.task.operand, slot);
	if (found) *child = net.peer({ frame.node, *slot });
	return self.unlocked(found ? Attempt.APPLIED : Attempt.NOT_APPLIED);
}

// Applies the interaction of `a` and `b`, whose principal ports meet, and
// collects the erasers it leaves next to the rewired wires.
fn Attempt Reducer.apply_interaction(&self, uint a, uint b, Rule* rule)
{
	Net* net = self.net;
	if (self.shared)
	{
		self.agent.maybe_pause_at_random();
		if (!self.lock(a) || !self.lock(b)) return self.unlocked(TRY_AGAIN);
		Attempt meeting = self.still_interact(a, b);
		if (meeting != APPLIED) return self.unlocked(meeting);
		if (!self.lock_neighbors(a) || !self.lock_neighbors(b)) return self.unlocked(TRY_AGAIN);
	}
	if (!self.has_room_to_interact(a, b)) return self.unlocked(NO_ROOM);
	self.note_outside_ports(a, b);
	uint selected = self.selected_method;
	self.selected_method = uint::max;
	*rule = self.jit && !self.shared ? self.jit.interact(net, a, b, selected) : interact(net, a, b, selected);
	self.collect_erasers_and_merges_after_rule();
	return self.unlocked(APPLIED);
}

// Whether the principal ports of `a` and `b`, which meet, may interact. With
// one thread, and for the walker alone, this is the whole answer. On the
// shared net only the kinds are read here, since other agents may be changing
// the nodes; `apply_interaction` asks again under their locks.
fn bool Reducer.may_interact(&self, uint a, uint b) @inline
{
	Net* net = self.net;
	if (!net.is_agent(a) || !net.is_agent(b)) return false;
	if (self.shared)
	{
		self.selected_method = uint::max;
		return true;
	}
	return can_interact(net, a, b, &self.selected_method);
}

// With several agents, `a` and `b` are locked: APPLIED when their principal
// ports still meet, a rule exists for them and no other agent holds either;
// NOT_APPLIED when they meet without a rule, or one of them is no longer a
// node that interacts; TRY_AGAIN when one is gone, they no longer meet, or
// another agent holds one.
fn Attempt Reducer.still_interact(&self, uint a, uint b)
{
	Net* net = self.net;
	if (net.node(a).kind == FREE || net.node(b).kind == FREE) return TRY_AGAIN;
	Port facing = net.peer({ a, 0 });
	if (facing.node != b || facing.slot != 0) return TRY_AGAIN;
	if (!net.is_agent(a) || !net.is_agent(b) || !can_interact(net, a, b, &self.selected_method)) return NOT_APPLIED;
	return self.held_by_another(a) || self.held_by_another(b) ? TRY_AGAIN : APPLIED;
}

// Notes the ports wired to `a` and `b` from outside them, before a rule rewires them.
fn void Reducer.note_outside_ports(&self, uint a, uint b)
{
	Net* net = self.net;
	self.outside.clear();
	uint[2] pair = { a, b };
	foreach (node : pair)
	{
		uint last = net.node(node).port_count();
		for (uint slot = 0; slot <= last; slot++)
		{
			Port peer = net.peer({ node, slot });
			if (peer.node != a && peer.node != b) self.outside.push(peer);
		}
	}
}

fn void Reducer.collect_erasers_and_merges_after_rule(&self) @inline
{
	self.erasers.clear();
	self.merges.clear();
	self.collect_erasers_and_merges_next_to_outside_ports();
}

// Applies, at once, the erasers that the rule just applied left next to the
// ports noted before it, then the erasers those make, until none is left. An
// eraser
//   - at a principal port takes the node through the general commutation
//     (ERASURE), meets another eraser (ERASER_ANNIHILATION), or goes with a
//     free variable (ERASURE);
//   - at slot 1 of an application, operation, match or call removes the node,
//     whose result nothing uses (RESULT_ERASURE, see `erase_unused_result`);
//   - at an auxiliary port of an unpaired replicator makes the replicator drop
//     that port (REPLICATOR_DECAY);
//   - at an auxiliary port of a replicator that may still meet an equal one
//     cannot make it drop the port, since both must keep the same number of
//     ports. When that replicator's principal port meets another principal
//     port, their interaction is applied now; it copies, or annihilates equal
//     replicators, and computes nothing. The copy that leaves by the erased port
//     then meets the eraser. So a value that one of its users dropped is copied
//     for the others only as deep as the dropped copy needs erasing; without
//     this, a loop that shares a value it never needs, such as an arm it never
//     takes, would keep a chain of replicators with one more link per turn.
//     When the principal port meets no principal port, the eraser waits; the
//     replicator's next interaction brings it back here.
// Any other eraser stays: at an abstraction's variable it marks the variable
// unused, and at another auxiliary port it waits for the erasure coming from
// above. Nothing here applies a beta reduction, an arithmetic step, a selection
// or a method call, so a subnet that would loop forever is only removed. A
// shared subnet is reached only through its replicator, so it goes only when
// every user has dropped it. The loop takes at most twice as many turns as the
// net has cells, and stops at the interaction and size limits; the final
// erasure of `normalize` removes whatever is left.
//
// Once no eraser is left, two replicators the rule left facing each other, one's
// principal port at the other's auxiliary port, merge when they can (MERGE, see
// `can_merge`). Without this, a replicator that a loop puts on a value each turn
// in a part of the net the walk does not go through, such as the tail of a list
// a match took apart, would make a chain with one more link per turn.
//
// With several agents, each step locks the eraser, the node it meets and that
// node's neighbours; a step on a replicator that another agent holds is left
// for later, and the eraser waits. A merge with a replicator another agent
// holds is left to the walk.
fn void Reducer.apply_collected_erasers_and_merges(&self)
{
	ulong max_turns = 2 * (ulong)self.cells_used() + (ulong)self.erasers.len() + (ulong)self.merges.len();
	for (ulong turn = 0; turn < max_turns && (self.erasers.len() > 0 || self.merges.len() > 0) && self.can_go_on(); turn++)
	{
		Rule rule;
		if (self.erasers.len() == 0)
		{
			Port into = self.merges.pop()!!;
			Attempt merged = self.apply_merge(into, &rule);
			if (merged == NO_ROOM) break;
			if (merged == TRY_AGAIN)
			{
				self.merges.push(into);
				self.pause();
				continue;
			}
			if (merged == NOT_APPLIED) continue;
			self.result.applied[rule.ordinal]++;
			self.remaining--;
			continue;
		}
		uint eraser = self.erasers.pop()!!;
		Attempt attempt = self.apply_eraser(eraser, &rule);
		if (attempt == NO_ROOM) break;
		if (attempt == TRY_AGAIN)
		{
			self.erasers.push(eraser);
			self.pause();
			continue;
		}
		if (attempt == NOT_APPLIED) continue;
		self.result.applied[rule.ordinal]++;
		self.remaining--;
	}
}

// The walk stands on the replicator `above`, entered by an auxiliary port, and
// its principal port is wired to `below`, an auxiliary port of another
// replicator: `above` merges into that one when they can merge.
fn Attempt Reducer.merge_from_above(&self, uint above, Port below, Rule* rule)
{
	Net* net = self.net;
	if (!self.lock(above) || !self.lock(below.node)) return self.unlocked(TRY_AGAIN);
	if (net.node(above).kind != REPLICATOR || net.node(below.node).kind != REPLICATOR) return self.unlocked(TRY_AGAIN);
	Port facing = net.peer({ above, 0 });
	if (facing.node != below.node || facing.slot != below.slot) return self.unlocked(TRY_AGAIN);
	if (!can_merge(net, below, above) || self.held_by_another(below.node)) return self.unlocked(NOT_APPLIED);
	if (!self.lock_neighbors(above) || !self.lock_neighbors(below.node)) return self.unlocked(TRY_AGAIN);
	if (!self.has_room_to_merge(below.node, above)) return self.unlocked(NO_ROOM);
	if (self.is_on_the_path(below.node)) self.erased_a_node_on_the_path = true;
	self.note_outside_ports(below.node, above);
	merge(net, below, above);
	*rule = MERGE;
	self.collect_erasers_and_merges_after_rule();
	return self.unlocked(APPLIED);
}

// Merges the replicator whose principal port is wired to `into`, an auxiliary
// port of another replicator, into that one, when they can merge.
fn Attempt Reducer.apply_merge(&self, Port into, Rule* rule)
{
	Net* net = self.net;
	if (!self.lock(into.node)) return self.unlocked(TRY_AGAIN);
	if (net.node(into.node).kind != REPLICATOR || into.slot > net.node(into.node).arity) return self.unlocked(NOT_APPLIED);
	Port second = net.peer(into);
	if (second.slot != 0 || second.node == into.node) return self.unlocked(NOT_APPLIED);
	if (!self.lock(second.node)) return self.unlocked(TRY_AGAIN);
	if (!can_merge(net, into, second.node)) return self.unlocked(NOT_APPLIED);
	if (self.held_by_another(into.node) || self.held_by_another(second.node)) return self.unlocked(NOT_APPLIED);
	if (!self.lock_neighbors(into.node) || !self.lock_neighbors(second.node)) return self.unlocked(TRY_AGAIN);
	if (!self.has_room_to_merge(into.node, second.node)) return self.unlocked(NO_ROOM);
	if (self.is_on_the_path(into.node) || self.is_on_the_path(second.node)) self.erased_a_node_on_the_path = true;
	self.note_outside_ports(into.node, second.node);
	merge(net, into, second.node);
	*rule = MERGE;
	self.collect_erasers_and_merges_next_to_outside_ports();
	return self.unlocked(APPLIED);
}

fn Attempt Reducer.apply_eraser(&self, uint eraser, Rule* rule)
{
	Net* net = self.net;
	if (self.shared) self.agent.maybe_pause_at_random();
	if (!self.lock(eraser)) return self.unlocked(TRY_AGAIN);
	// Its cells may have gone to an eraser added after it; that one is checked the same way.
	if (net.node(eraser).kind != ERASER) return self.unlocked(NOT_APPLIED);
	Port met = net.peer({ eraser, 0 });
	if (!self.lock(met.node)) return self.unlocked(TRY_AGAIN);
	Node header = *net.node(met.node);
	bool met_a_node_on_the_path = self.is_on_the_path(met.node);
	if (met.slot == 0 && header.kind == ERASER)
	{
		annihilate(net, eraser, met.node);
		*rule = ERASER_ANNIHILATION;
	}
	else if (met.slot == 0 && header.kind == VARIABLE)
	{
		net.remove(eraser);
		net.remove(met.node);
		*rule = ERASURE;
	}
	else if (met.slot == 0 && net.is_agent(met.node))
	{
		if (self.held_by_another(met.node)) return self.unlocked(NOT_APPLIED);
		if (!self.lock_neighbors(met.node)) return self.unlocked(TRY_AGAIN);
		if (!self.has_room_for(2 * (ulong)header.port_count())) return self.unlocked(NO_ROOM);
		commute(net, eraser, met.node, &self.erasers);
		*rule = refers_to_store(header.kind) ? Rule.STORED_ARRAY_ERASURE : Rule.ERASURE;
	}
	else if (met.slot == 1 && is_application_like(header.kind))
	{
		if (!self.lock_neighbors(met.node)) return self.unlocked(TRY_AGAIN);
		if (!self.has_room_for(2 * (ulong)header.arity)) return self.unlocked(NO_ROOM);
		erase_unused_result(net, eraser, met.node, &self.erasers);
		*rule = RESULT_ERASURE;
	}
	else if (met.slot > 0 && header.kind == REPLICATOR && header.flags.unpaired)
	{
		if (self.held_by_another(met.node)) return self.unlocked(NOT_APPLIED);
		if (!self.lock_neighbors(met.node)) return self.unlocked(TRY_AGAIN);
		if (!self.has_room_for(header.cell_count_of_node())) return self.unlocked(NO_ROOM);
		self.note_outside_ports(eraser, met.node);
		decay(net, met.node, &self.erasers);
		*rule = REPLICATOR_DECAY;
		self.collect_erasers_and_merges_next_to_outside_ports();
	}
	else if (met.slot > 0 && header.kind == REPLICATOR)
	{
		if (self.held_by_another(met.node)) return self.unlocked(NOT_APPLIED);
		Port shared = net.peer({ met.node, 0 });
		if (!self.lock(shared.node)) return self.unlocked(TRY_AGAIN);
		if (self.held_by_another(shared.node)) return self.unlocked(NOT_APPLIED);
		if (shared.slot != 0 || !net.is_agent(shared.node) || !can_interact(net, met.node, shared.node, &self.selected_method))
		{
			return self.unlocked(NOT_APPLIED);
		}
		if (!self.lock_neighbors(met.node) || !self.lock_neighbors(shared.node)) return self.unlocked(TRY_AGAIN);
		if (!self.has_room_to_interact(met.node, shared.node)) return self.unlocked(NO_ROOM);
		if (self.is_on_the_path(shared.node)) self.erased_a_node_on_the_path = true;
		self.note_outside_ports(met.node, shared.node);
		*rule = interact(net, met.node, shared.node);
		self.collect_erasers_and_merges_next_to_outside_ports();
	}
	else
	{
		return self.unlocked(NOT_APPLIED);
	}
	if (met_a_node_on_the_path) self.erased_a_node_on_the_path = true;
	return self.unlocked(APPLIED);
}

// Pushes to the erasers to apply: an eraser at one of the noted outside ports,
// an eraser now wired to one, and the erasers waiting on the auxiliary ports of
// a replicator whose principal port is one, since that port may now meet a
// principal port. Pushes to the merges to try: a noted port of a replicator now
// wired to the other kind of port of a replicator.
fn void Reducer.collect_erasers_and_merges_next_to_outside_ports(&self)
{
	Net* net = self.net;
	foreach (port : self.outside)
	{
		Node header = *net.node(port.node);
		if (header.kind == FREE) continue;
		if (header.kind == REPLICATOR)
		{
			Port peer = net.peer(port);
			if (net.kind_of(peer.node) == REPLICATOR && (port.slot == 0) != (peer.slot == 0)) self.merges.push(port.slot == 0 ? peer : port);
		}
		if (port.slot == 0 && header.kind == ERASER)
		{
			self.erasers.push(port.node);
			continue;
		}
		Port peer = net.peer(port);
		if (peer.slot == 0 && net.kind_of(peer.node) == ERASER) self.erasers.push(peer.node);
		if (port.slot != 0 || header.kind != REPLICATOR) continue;
		for (uint slot = 1; slot <= header.arity; slot++)
		{
			Port end = net.peer({ port.node, slot });
			if (end.slot == 0 && net.kind_of(end.node) == ERASER) self.erasers.push(end.node);
		}
	}
}

// An erasure removed or replaced a node the walk had entered, which may be on
// the path. The walk goes back to the frame above the first node of the path
// that is gone and reads that wire again; the nodes of the frames it leaves
// count as not entered, so that it enters them again. With several agents,
// other agents may have removed the node, and a task whose waiting node is
// gone ends.
fn void Reducer.leave_removed_nodes_on_the_path(&self)
{
	self.erased_a_node_on_the_path = false;
	if (self.task && !self.is_still_there(&self.path[0]))
	{
		while (self.path.len() > 0) self.leave_frame();
		return;
	}
	for (sz depth = 1; depth < self.path.len(); depth++)
	{
		if (self.is_still_there(&self.path[depth])) continue;
		for (sz left = depth + 1; left < self.path.len(); left++) self.forget_visit(self.path[left].node);
		while (self.path.len() > depth) self.leave_frame();
		self.path[depth - 1].step--;
		return;
	}
}

// One walk can enter nodes made in cells that removed nodes left, so a long
// loop would grow the list of visited nodes with every turn. This keeps one
// entry per live visited node: a removed node needs none, and a node added in
// its cells starts unvisited. Live nodes take at most half the cells, so the
// list has to grow by half of `net.used` again before the next call.
fn void Reducer.drop_visited_entries_not_needed(&self)
{
	Net* net = self.net;
	sz kept = 0;
	foreach (node : self.visited)
	{
		Node* header = net.node(node);
		if (header.kind == FREE || !header.flags.visited) continue;
		header.flags.visited = false;  // so that a later entry for the same node is dropped
		self.visited[kept++] = node;
	}
	while (self.visited.len() > kept) self.visited.remove_last();
	foreach (node : self.visited) net.node(node).flags.visited = true;
}

// Applies the canonicalization rule, if any, for a replicator that the walk
// reaches by an auxiliary port: merging into the unpaired replicator below it,
// or copying the application below it. The walk then reads the same wire again.
// With several agents, only merging happens, and not when another agent holds
// either replicator.
fn Attempt Reducer.canonicalize_at(&self, Port arrived, bool with_aux_fan_replication, Rule* rule)
{
	Net* net = self.net;
	if (arrived.slot == 0 || net.kind_of(arrived.node) != REPLICATOR) return NOT_APPLIED;
	Port below;
	if (self.shared)
	{
		// The node below may be another agent's, so its header is read only
		// once both replicators are locked.
		if (!self.lock(arrived.node)) return self.unlocked(TRY_AGAIN);
		if (net.node(arrived.node).kind != REPLICATOR) return self.unlocked(TRY_AGAIN);
		below = net.peer({ arrived.node, 0 });
		if (!self.lock(below.node)) return self.unlocked(TRY_AGAIN);
		if (!can_merge(net, below, arrived.node)) return self.unlocked(NOT_APPLIED);
		if (self.held_by_another(arrived.node) || self.held_by_another(below.node)) return self.unlocked(NOT_APPLIED);
		if (!self.lock_neighbors(arrived.node) || !self.lock_neighbors(below.node)) return self.unlocked(TRY_AGAIN);
	}
	else
	{
		below = net.peer({ arrived.node, 0 });
	}
	if (self.shared || can_merge(net, below, arrived.node))
	{
		if (!self.has_room_to_merge(below.node, arrived.node)) return self.unlocked(NO_ROOM);
		if (self.is_on_the_path(below.node) || self.is_on_the_path(arrived.node)) self.erased_a_node_on_the_path = true;
		self.note_outside_ports(below.node, arrived.node);
		merge(net, below, arrived.node);
		*rule = MERGE;
		self.collect_erasers_and_merges_after_rule();
		return self.unlocked(APPLIED);
	}
	if (with_aux_fan_replication && below.slot == 1 && is_application_like(net.node(below.node).kind))
	{
		assert(!self.shared, "Applications are copied by one thread only");
		if (!self.has_room_to_copy_application(arrived.node, below.node)) return NO_ROOM;
		if (self.is_on_the_path(below.node) || self.is_on_the_path(arrived.node)) self.erased_a_node_on_the_path = true;
		self.note_outside_ports(arrived.node, below.node);
		if (self.jit) { self.jit.aux_fan_replicate(net, arrived.node, below.node); } else { aux_fan_replicate(net, arrived.node, below.node); }
		*rule = AUX_FAN_REPLICATION;
		self.collect_erasers_and_merges_after_rule();
		return APPLIED;
	}
	return NOT_APPLIED;
}
