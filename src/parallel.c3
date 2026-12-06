module mito;
import std::atomic;
import std::thread;
import std::os::posix;
import std::time::clock;
import std::collections::list;
import std::core::mem::allocators;
import std::core::test;

// Several agents reduce one net: the walker, which is the thread that calls
// `normalize` and walks from the root leftmost-outermost exactly as one thread
// would, and workers, threads that reduce operands the walker or another
// worker will need, before it needs them.
//
// What a worker reduces. When a walk enters a node that needs several operands
// before it can act (an operation's second operand or an at's array, a call's
// later arguments, an array construction's later elements), each of those
// operands that is not already a value becomes a task: reduce it to weak head
// normal form, through the nodes that weak head normal form needs and nothing
// under an abstraction or in a constructor's field. The walk goes on with the
// first operand itself. Tasks go to the maker's deque; an idle worker takes the
// oldest task of another agent. Before the walk reads a slot that leads to an
// operand with a task, it waits for the task: if no worker took it, it takes it
// back and reduces the operand itself; otherwise it waits until the worker is
// done. A task reduces only what its maker needs next, so waiting for it costs
// the walker nothing it would not have spent itself.
//
// Regions. A task's walk stays below its operand. A replicator that a walk
// enters by an auxiliary port, to reach the value it shares, is held by that
// agent until the walk leaves it again; another walk that reaches it waits.
// So at any time each part of the net is walked by at most one agent, and two
// agents meet only at the node that waits for an operand and at a replicator.
//
// Locks. Every node has a word beside the cell array (see the bits below). A
// rule locks its own nodes and every neighbour whose port it rewires, by
// compare-and-swap on those words; when one is locked by another agent, it
// releases all and tries again later, so no agent ever waits while holding a
// lock. Every write to a node's cells happens under that node's lock, a new
// node is locked by the agent that makes it until its rule ends, and a rule
// checks again under its locks that the nodes still meet as the walk saw. A
// port cell is one atomic word, so a walk that reads a wire while another
// agent relinks it sees one end or the other, and a walk does not step into a
// node another agent has locked.
//
// Cancellation. A removed node's generation grows. A task notes the generation
// of the node that waits for it; when that node is gone, because an erasure
// removed it, the task stops at its next check. The walker never waits for
// work nobody needs: it waits only for tasks and replicators on its own way.

// Bits of a node's word.
const ulong LOCKED = 1;                    // a rule on the node or a neighbour is being applied
const ulong HOLDER_BITS = 0x7FFFul << 1;   // the agent that holds the replicator, plus one; 0 for none
const ulong LOCKER_BITS = 0xFFFFul << 16;  // the agent that locked the node, plus one
const uint GENERATION_SHIFT = 32;          // how often the node's cells were given back

const uint MAX_AGENTS = 256;
const uint TASK_CAPACITY = 4096;   // tasks an agent can have open at once, and the size of its deque
const uint CHUNK_CELLS = 1024;     // cells an agent takes from the end of the cell array at a time
const uint BUDGET_BATCH = 256;     // interactions an agent takes from the shared budget at a time
const uint KEPT_FREE_NODES = 512;  // free nodes of one size an agent keeps before giving some to the others
const uint POOL_BATCH = 256;       // free nodes moved between an agent and the pool at a time
const uint POOLED_SIZES = 64;      // node sizes, in cells, that agents pass to each other
const uint PUBLISH_AFTER_RULES = 64; // rules an agent applies before others may take the tasks it made since

// The agent of the calling thread while a reduction runs on several agents.
tlocal Agent* current_agent;

// Agents allocate from several threads, so they use malloc's allocator, not
// the calling thread's.
macro Allocator agent_allocator() => &allocators::LIBC_ALLOCATOR;

fn uint generation_in(ulong word) @inline => (uint)(word >> GENERATION_SHIFT);

// What the agents of one reduction share.
struct Together
{
	Net* net;
	Workers* workers;
	ulong* words;                         // one per cell of the net, for the node that starts there
	bool stop;                            // every agent ends what it is doing
	uint stop_reason;                     // the Outcome of the limit that stopped the reduction, plus one; 0 for none
	long budget;                          // interactions not handed to an agent yet
	uint max_cells;
	Clock started;
	double max_seconds;
	bool pool_lock;
	uint[POOLED_SIZES] pool_heads;        // free nodes given up by agents, linked as in the net's free lists
	uint[POOLED_SIZES] pool_counts;
}

fn ulong Together.load_word(&self, uint node) @inline => @atomic_load(self.words[node], ACQUIRE);

fn uint Together.generation_of(&self, uint node) @inline => generation_in(self.load_word(node));

fn bool Together.stopped(&self) @inline => @atomic_load(self.stop, ACQUIRE);

// Stops every agent; the first limit that does so is the outcome.
fn void Together.stop_with(&self, Outcome reason)
{
	mem::compare_exchange(&self.stop_reason, 0u, (uint)reason.ordinal + 1);
	@atomic_store(self.stop, true);
}

// Spins on `lock` until this thread has it.
macro void @while_holding(bool* lock; @body)
{
	for (uint attempt = 0; mem::compare_exchange(lock, false, true, ACQUIRE, RELAXED); attempt++)
	{
		if (attempt % 64 == 63) thread::yield();
	}
	@body();
	@atomic_store(*lock, false, RELEASE);
}

enum TaskState : uint
{
	DONE,         // reduced, stopped, or never started
	TAKEN_BACK,   // its maker reduces the operand itself
	RUNNING,
	QUEUED,
	UNPUBLISHED,  // on its maker's stack only; its maker reduces the operand when it gets there
}

// An operand to reduce to weak head normal form for the node that waits for it.
struct Task
{
	uint node;        // the node that waits for the operand
	uint frame;       // the index of that node's frame on its maker's path
	uint generation;  // that node's generation when the task was made, or published by a walker that worked alone
	uint operand;     // which of its operands, see `operand_slot`
	uint serial;      // monotonic tag distinguishing reuses of this slot
	ulong state;      // `(serial << 3) | TaskState.ordinal`, read and written atomically
	uint runner;      // the agent that took it, plus one
	bool stop_asked;  // the node that waited for it is gone
	bool joined;      // its maker no longer waits for it
}

fn ulong task_word(uint serial, TaskState state) @inline => ((ulong)serial << 3) | (ulong)state.ordinal;

fn uint Task.load_state(&self) @inline => (uint)(@atomic_load(self.state, ACQUIRE) & 7);

struct DequeEntry
{
	uint slot;
	uint serial;
}

// The slots of an agent's tasks that others may take, oldest first.
struct TaskDeque
{
	DequeEntry[TASK_CAPACITY] entries;
	uint oldest;
	uint end;
	bool lock;
}

// `oldest` and `end` change under the lock, and are read without it only to
// see whether the deque is empty, so they are read and written atomically.
fn bool TaskDeque.push(&self, uint slot, uint serial)
{
	bool pushed;
	@while_holding(&self.lock)
	{
		pushed = self.end - self.oldest < TASK_CAPACITY;
		if (pushed)
		{
			self.entries[self.end % TASK_CAPACITY] = { slot, serial };
			@atomic_store(self.end, self.end + 1, RELAXED);
		}
	};
	return pushed;
}

fn bool TaskDeque.take_oldest(&self, uint* slot, uint* serial)
{
	if (@atomic_load(self.end, RELAXED) == @atomic_load(self.oldest, RELAXED)) return false;
	bool taken;
	@while_holding(&self.lock)
	{
		taken = self.oldest != self.end;
		if (taken)
		{
			DequeEntry entry = self.entries[self.oldest % TASK_CAPACITY];
			*slot = entry.slot;
			*serial = entry.serial;
			@atomic_store(self.oldest, self.oldest + 1, RELAXED);
		}
	};
	return taken;
}

// The maker took back the newest task it pushed: its entry goes too.
fn void TaskDeque.drop_newest_if(&self, uint slot, uint serial)
{
	@while_holding(&self.lock)
	{
		if (self.end != self.oldest)
		{
			DequeEntry newest = self.entries[(self.end - 1) % TASK_CAPACITY];
			if (newest.slot == slot && newest.serial == serial)
			{
				@atomic_store(self.end, self.end - 1, RELAXED);
			}
		}
	};
}

// Drops stale taken-back/finished entries from `deque` so a full deque of stale
// slots does not prevent publishing new tasks.
fn void Agent.compact_deque(&self)
{
	@while_holding(&self.deque.lock)
	{
		uint write = self.deque.oldest;
		for (uint at = self.deque.oldest; at != self.deque.end; at++)
		{
			DequeEntry entry = self.deque.entries[at % TASK_CAPACITY];
			if (@atomic_load(self.tasks[entry.slot].state, RELAXED) == task_word(entry.serial, QUEUED))
			{
				self.deque.entries[write % TASK_CAPACITY] = entry;
				write++;
			}
		}
		@atomic_store(self.deque.end, write, RELAXED);
	};
}

// The slot of `node` that leads to its operand `operand`, while the node still
// waits for it. An operation's or an at's operand 2 is on slot 2, and on slot 0
// once the first operand is taken. A call's argument, an array construction's
// element or an update's operand i (from 1) is on slot i until the node has
// looked at i - 1 of them, then on slot 0, then on slot i + 1 once looked at.
fn bool operand_slot(Net* net, uint node, uint operand, uint* slot)
{
	Node header = *net.node(node);
	uint looked_at;
	switch (header.kind)
	{
		case OPERATION:
		case AT:
			*slot = header.arity == 2 ? 2 : 0;
			return operand == 2;
		case CALL:
			looked_at = net.call_state(node).looked_at;
		case ARRAY_CONSTRUCTION:
			looked_at = net.construction_state(node).looked_at;
		case UPDATE:
			looked_at = header.operands_taken;
		default:
			return false;
	}
	if (operand == 0 || operand > header.arity) return false;
	*slot = operand <= looked_at ? operand + 1 : operand == looked_at + 1 ? 0 : operand;
	return true;
}

// Whether a walk that reduces an operand to weak head normal form goes on into
// `child`: an application-like node entered by its result, which waits for
// what is below it, or a replicator entered by an auxiliary port, behind which
// is the value it shares. Anything else is a value or cannot be reduced there.
fn bool leads_to_weak_head_work(Net* net, Port child) @inline
{
	Kind kind = net.kind_of(child.node);
	if (kind == REPLICATOR) return child.slot != 0;
	return child.slot == 1 && is_application_like(kind);
}

enum Hold
{
	HELD,
	HELD_ALREADY,        // by this agent, for a walk further up its stack
	GONE,                // the replicator was removed meanwhile
	WAITING_IN_A_CYCLE,  // its holder waits, through other agents, for this one
	STOPPED,
}

// One thread taking part in a reduction.
struct Agent
{
	Workers* workers;
	uint index;
	ulong locker;           // this agent's LOCKER_BITS
	ulong holder;           // this agent's HOLDER_BITS
	Together* together;
	Reducer reducer;
	Reducer helper;         // runs another task while the walk of `reducer` waits for one another agent took
	bool helping;           // `helper` runs a task; its walk waits without running another
	Task* awaited;          // while helping: the task the walk of `reducer` waits for
	uint[] free_heads;      // by cell count: this agent's free nodes, linked as in the net's free lists
	uint[] free_counts;     // the nodes in each list
	uint chunk_next;        // the stretch of the cell array this agent adds new nodes in
	uint chunk_end;
	NodeStack locked;       // nodes locked for the rule being applied, new nodes included
	NodeStack given_back;   // nodes that rule removed; they become free when it unlocks
	Task[] tasks;           // a stack: the tasks made for the nodes on this agent's path
	uint task_top;
	uint next_task_serial;  // monotonic serial for TaskDeque ABA safety
	uint unpublished_from;  // the first of the tasks at the top of `tasks` that no other agent sees yet; task_top for none
	uint rules_since_unpublished; // rules this agent applied since the oldest of those was made
	TaskDeque deque;
	ulong* visited;         // per cell, for `reducer`: see `Reducer.visits`
	ulong* visited_by_helper; // the same for `helper`
	uint visited_cells;     // of each of the two
	uint walks;             // walk numbers handed out to this agent's reducers
	uint waiting_on;        // the agent this one waits for, plus one; 0 for none
	uint waiting_below;     // while helping: the agent the walk of `reducer` waits for, plus one
	ulong random;
	uint failed_attempts;
	uint cycles_seen;
	ulong tasks_run;        // in the current reduction
	ulong tasks_run_while_waiting; // in the current reduction, by `helper`
	ulong tasks_made;       // published for others, in the current reduction
	Thread thread;
}

fn ulong Agent.next_random(&self) @inline
{
	self.random ^= self.random << 13;
	self.random ^= self.random >> 7;
	self.random ^= self.random << 17;
	return self.random;
}

fn void spin(uint rounds) @inline
{
	uint sink;
	for (uint round = 0; round < rounds; round++) @atomic_load(sink, RELAXED);
}

// After a failed attempt: a short spin, longer after each failure, then yields.
fn void Agent.pause(&self)
{
	uint failures = self.failed_attempts++;
	if (failures < 8)
	{
		spin(16u << failures);
	}
	else
	{
		thread::yield();
	}
}

fn void Agent.pause_while_waiting(&self, uint attempt)
{
	if (attempt < 64)
	{
		spin(64);
	}
	else
	{
		thread::yield();
	}
}

// When the workers are told to vary their timing: before about one rule in
// `jitter`, a pause of random length, so that repeated runs interleave
// differently.
fn void Agent.maybe_pause_at_random(&self)
{
	uint jitter = self.workers.jitter;
	if (jitter == 0) return;
	ulong random = self.next_random();
	if (random % jitter != 0) return;
	if ((random >> 20) % 4 == 0)
	{
		thread::yield();
		return;
	}
	spin((uint)((random >> 32) % 2000));
}

fn void Agent.set_waiting_on(&self, uint agent_plus_one) @inline
{
	@atomic_store(self.waiting_on, agent_plus_one, RELAXED);
}

// --- Locks ---

// Nodes one rule locked or removed. The stack is kept from rule to rule, so it
// grows only the first times; a push is then a store and an increment.
struct NodeStack
{
	uint[] nodes;
	uint count;
}

fn void NodeStack.push(&self, uint node) @inline
{
	if (self.count == self.nodes.len) self.grow();
	self.nodes[self.count++] = node;
}

fn void NodeStack.grow(&self)
{
	uint[] nodes = alloc::new_array(agent_allocator(), uint, max(self.nodes.len * 2, 64));
	nodes[:self.count] = self.nodes[:self.count];
	alloc::free(agent_allocator(), self.nodes);
	self.nodes = nodes;
}

fn uint[] NodeStack.array_view(&self) @inline => self.nodes[:self.count];

fn void NodeStack.free(&self)
{
	alloc::free(agent_allocator(), self.nodes);
	*self = {};
}

// Locks `node` unless another agent has locked it. A node this agent locked
// already counts as locked.
fn bool Agent.try_lock(&self, uint node)
{
	if (node >= self.together.net.capacity) return false;
	ulong* word = &self.together.words[node];
	ulong seen = @atomic_load(*word, RELAXED);
	if (seen & LOCKED) return (seen & LOCKER_BITS) == self.locker;
	if (mem::compare_exchange(word, seen, seen | LOCKED | self.locker, ACQUIRE, RELAXED) != seen) return false;
	self.locked.push(node);
	return true;
}

// Locks every node wired to `node`, which this agent has locked.
fn bool Agent.lock_neighbors(&self, uint node)
{
	Net* net = self.together.net;
	uint arity = net.node(node).port_count();
	for (uint slot = 0; slot <= arity; slot++)
	{
		if (!self.try_lock(net.peer({ node, slot }).node)) return false;
	}
	return true;
}

fn bool Agent.held_by_another(&self, uint node) @inline
{
	ulong holder = self.together.load_word(node) & HOLDER_BITS;
	return holder != 0 && holder != self.holder;
}

// Releases every lock of the rule just applied, and frees the nodes it removed.
fn void Agent.unlock_all(&self)
{
	foreach (node : self.locked.array_view())
	{
		ulong* word = &self.together.words[node];
		ulong seen = @atomic_load(*word, RELAXED);
		@atomic_store(*word, seen & ~(LOCKED | LOCKER_BITS), RELEASE);
	}
	self.locked.count = 0;
	Net* net = self.together.net;
	foreach (node : self.given_back.array_view()) self.push_free(node, net.node(node).cell_count);
	self.given_back.count = 0;
}

// --- Holding replicators ---

// Holds the replicator `node`, whose generation was `generation`, for the walk
// of `reducer`, waiting while another agent holds it.
fn Hold Agent.hold(&self, Reducer* reducer, uint node, uint generation)
{
	ulong* word = &self.together.words[node];
	self.cycles_seen = 0;
	for (uint attempt = 0; ; attempt++)
	{
		ulong seen = @atomic_load(*word, ACQUIRE);
		if (generation_in(seen) != generation) return self.stop_waiting(GONE);
		ulong holder = seen & HOLDER_BITS;
		if (holder == self.holder) return self.stop_waiting(HELD_ALREADY);
		if (holder == 0)
		{
			if (!(seen & LOCKED) && mem::compare_exchange(word, seen, seen | self.holder, ACQUIRE, RELAXED) == seen)
			{
				return self.stop_waiting(HELD);
			}
			self.pause();
			continue;
		}
		if (!reducer.can_go_on()) return self.stop_waiting(STOPPED);
		self.set_waiting_on((uint)(holder >> 1));
		if (self.waits_in_a_cycle()) return self.stop_waiting(WAITING_IN_A_CYCLE);
		self.pause_while_waiting(attempt);
	}
}

// While its `helper` runs a task, the agent still waits for what the walk of
// its `reducer` waits for, and says so to the agents that look for cycles.
fn Hold Agent.stop_waiting(&self, Hold hold) @inline
{
	self.set_waiting_on(self.waiting_below);
	return hold;
}

fn void Agent.let_go(&self, uint node, uint generation)
{
	ulong* word = &self.together.words[node];
	for (uint attempt = 0; ; attempt++)
	{
		ulong seen = @atomic_load(*word, RELAXED);
		if (generation_in(seen) != generation || (seen & HOLDER_BITS) != self.holder) return;
		if (!(seen & LOCKED) && mem::compare_exchange(word, seen, seen & ~HOLDER_BITS, RELEASE, RELAXED) == seen) return;
		self.pause();
	}
}

// Whether the agents this one waits for, one after the other, come back to it,
// three checks in a row. Agents in such a cycle would wait forever; a walk that
// reaches a shared value it is already below treats it as visited, as one
// thread would.
fn bool Agent.waits_in_a_cycle(&self)
{
	Agent[] agents = self.workers.agents;
	uint next = @atomic_load(self.waiting_on, RELAXED);
	bool cycle = false;
	for (uint step = 0; step <= agents.len && next != 0; step++)
	{
		if (next - 1 == self.index)
		{
			cycle = true;
			break;
		}
		next = @atomic_load(agents[next - 1].waiting_on, RELAXED);
	}
	self.cycles_seen = cycle ? self.cycles_seen + 1 : 0;
	return self.cycles_seen >= 3;
}

// --- Tasks ---

// Whether the operand at `port` is worth a task: a call, an application, a
// match or an array construction, which can start any amount of work, or an
// operation, a length, an at or an update with such an operand below it.
// Arithmetic on values and shared values behind a replicator are reduced by
// the walk itself; a task for them would cost more than it saves. Only the
// kind and the arity are read, atomically, since other agents may be changing
// the nodes.
fn bool worth_a_task(Net* net, Port port, uint depth = 0)
{
	if (port.slot != 1 || port.node >= net.capacity) return false;
	Node header = net.read_header(port.node);
	switch (header.kind)
	{
		case CALL:
		case FAN:
		case MATCH:
		case ARRAY_CONSTRUCTION:
			return true;
		case OPERATION:
		case AT:
			if (depth >= 4 || (ulong)port.node + 3 >= net.capacity) return false;
			if (header.arity == 2 && worth_a_task(net, net.peer({ port.node, 2 }), depth + 1)) return true;
			return worth_a_task(net, net.peer({ port.node, 0 }), depth + 1);
		case LENGTH:
			return depth < 4 && (ulong)port.node + 1 < net.capacity && worth_a_task(net, net.peer({ port.node, 0 }), depth + 1);
		case UPDATE:
			if (depth >= 4 || (ulong)port.node + 4 >= net.capacity) return false;
			// Its operands taken are values, which are not worth one.
			if (worth_a_task(net, net.peer({ port.node, 2 }), depth + 1) || worth_a_task(net, net.peer({ port.node, 3 }), depth + 1))
			{
				return true;
			}
			return worth_a_task(net, net.peer({ port.node, 0 }), depth + 1);
		default:
			return false;
	}
}

// Makes tasks for the operands of `node`, just entered by `entered` by the walk
// of `reducer`, that are on other slots than the one the walk takes first and
// are worth a task. A task starts unpublished: on this agent's stack only,
// where no other agent sees it and its maker reduces the operand itself when
// it gets there. Only once this agent has applied PUBLISH_AFTER_RULES rules
// without getting there are its unpublished tasks queued for others (see
// `Agent.publish_tasks`), so that an operand the walk reaches soon costs no
// switch to sharing the net, no queueing and no wait for another agent.
fn void Agent.make_tasks_for(&self, Reducer* reducer, uint node, uint entered)
{
	if (entered != 1) return;
	Net* net = self.together.net;
	switch (net.kind_of(node))
	{
		case OPERATION:
		case AT:
		case CALL:
		case ARRAY_CONSTRUCTION:
		case UPDATE:
			break;
		default:
			return;
	}
	// Which operands the node still waits for changes as agents apply rules to
	// it, so on the shared net it is read under the node's lock; a node another
	// agent has locked gets no tasks this time.
	if (reducer.shared)
	{
		if (!self.try_lock(node) || self.together.generation_of(node) != reducer.path[reducer.path.len() - 1].generation)
		{
			self.unlock_all();
			return;
		}
	}
	Node header = *net.node(node);
	uint first = 0;
	switch (header.kind)
	{
		case OPERATION:
		case AT:
			if (header.arity == 2) first = 2;
		case CALL:
			first = net.call_state(node).looked_at + 2;
		case ARRAY_CONSTRUCTION:
			first = net.construction_state(node).looked_at + 2;
		case UPDATE:
			first = header.operands_taken + 2;
		default:
			break;
	}
	if (reducer.shared) self.unlock_all();
	if (first == 0) return;
	for (uint operand = first; operand <= header.arity; operand++)
	{
		if (!worth_a_task(net, net.peer({ node, operand }))) continue;
		if (self.task_top == TASK_CAPACITY) break;
		if (self.unpublished_from == self.task_top) self.rules_since_unpublished = 0;
		Task* task = &self.tasks[self.task_top];
		if (++self.next_task_serial == 0) self.next_task_serial = 1;
		task.node = node;
		task.frame = (uint)reducer.path.len() - 1;
		task.generation = reducer.path[task.frame].generation;
		task.operand = operand;
		task.serial = self.next_task_serial;
		task.runner = 0;
		task.joined = false;
		@atomic_store(task.stop_asked, false, RELAXED);
		@atomic_store(task.state, task_word(task.serial, UNPUBLISHED), RELAXED);
		self.task_top++;
	}
	if (self.workers.publish_after_rules == 0 && self.unpublished_from < self.task_top) self.publish_tasks(reducer);
}

// Queues this agent's unpublished tasks for other agents, oldest first. A
// walker that works alone first gives the net back to the agents (see
// `Reducer.share_the_net`), so that the net is in its shared form before a
// worker can see a task; the generations of the nodes on its path are noted
// afresh then, and its tasks take them. A task counts as active in
// `Workers.tasks_active` from before it is queued until its runner has
// finished with the net, or its maker took it back.
fn void Agent.publish_tasks(&self, Reducer* reducer)
{
	bool any_open = false;
	for (uint index = self.unpublished_from; index < self.task_top && !any_open; index++) any_open = !self.tasks[index].joined;
	if (!any_open)
	{
		// Every one was taken back: nothing to share the net for.
		self.unpublished_from = self.task_top;
		return;
	}
	bool was_alone = !reducer.shared;
	if (was_alone) reducer.share_the_net();
	Workers* workers = self.workers;
	for (uint index = self.unpublished_from; index < self.task_top; index++)
	{
		Task* task = &self.tasks[index];
		if (task.joined) continue;
		if (was_alone) task.generation = reducer.path[task.frame].generation;
		atomic::fetch_add(&workers.tasks_active, 1u);
		@atomic_store(task.state, task_word(task.serial, QUEUED), RELEASE);
		bool pushed = self.deque.push(index, task.serial);
		if (!pushed)
		{
			self.compact_deque();
			pushed = self.deque.push(index, task.serial);
		}
		if (!pushed)
		{
			// The deque is full of live queued tasks: the maker reduces the operand itself.
			// No deque entry carries `task.serial`, so no other agent can steal it.
			@atomic_store(task.state, task_word(task.serial, DONE), RELAXED);
			atomic::fetch_sub(&workers.tasks_active, 1u, RELEASE);
			continue;
		}
		self.tasks_made++;
	}
	self.unpublished_from = self.task_top;
}

// Before the walk of `reducer` reads `slot` of `frame`'s node: waits for the
// task, if any, of the operand on that slot. Returns false when the walk reads
// the slot later: the reduction stops, or another agent has the node locked.
fn bool Agent.join_task_at(&self, Reducer* reducer, WalkFrame* frame, uint slot)
{
	Net* net = self.together.net;
	bool any_waits = false;
	for (uint index = frame.tasks_from; index < self.task_top && !any_waits; index++) any_waits = !self.tasks[index].joined;
	if (!any_waits) return true;
	// The slot an operand is on changes as the node takes operands, so on the
	// shared net it is read under the node's lock. A node that is gone has no
	// task to wait for here; the walk finds it gone when it reads the slot. A
	// walker that works alone has only unpublished tasks and needs no lock.
	bool shared = reducer.shared;
	if (shared && !self.try_lock(frame.node))
	{
		self.unlock_all();
		reducer.pause();
		return false;
	}
	uint waited = self.task_top;
	if (!shared || self.together.generation_of(frame.node) == frame.generation)
	{
		for (uint index = frame.tasks_from; index < self.task_top; index++)
		{
			Task* task = &self.tasks[index];
			if (task.joined) continue;
			uint operand_at;
			if (!operand_slot(net, frame.node, task.operand, &operand_at) || operand_at != slot) continue;
			waited = index;
			break;
		}
	}
	if (shared) self.unlock_all();
	if (waited == self.task_top) return true;
	self.wait_for(reducer, waited);
	// The tasks applied rules below the walk, which change what it saw.
	reducer.forget_what_the_walk_saw();
	return reducer.can_go_on();
}

// Takes the task at `index` back when it is unpublished or nobody took it, or
// waits until its runner is done with it. Meanwhile, unless it already does
// so, the agent runs other tasks with its `helper`.
fn void Agent.wait_for(&self, Reducer* reducer, uint index)
{
	Task* task = &self.tasks[index];
	if (task.load_state() == (uint)TaskState.UNPUBLISHED.ordinal)
	{
		@atomic_store(task.state, task_word(task.serial, TAKEN_BACK), RELAXED);
		task.joined = true;
		return;
	}
	ulong queued = task_word(task.serial, QUEUED);
	if (mem::compare_exchange(&task.state, queued, task_word(task.serial, TAKEN_BACK), ACQUIRE, ACQUIRE) == queued)
	{
		task.joined = true;
		self.deque.drop_newest_if(index, task.serial);
		atomic::fetch_sub(&self.workers.tasks_active, 1u, RELEASE);
		return;
	}
	for (uint attempt = 0; task.load_state() != (uint)TaskState.DONE.ordinal; attempt++)
	{
		uint runner = @atomic_load(task.runner, ACQUIRE);
		self.set_waiting_on(runner);
		// Looks at the limits now and then; when one is reached, the runner stops soon.
		if (runner != 0 && reducer.can_go_on() && !self.helping && self.run_another_task(runner, task))
		{
			attempt = 0;
			continue;
		}
		self.pause_while_waiting(attempt);
	}
	self.set_waiting_on(self.waiting_below);
	task.joined = true;
}

// While the walk of `reducer` waits for `awaited`, a task that agent `runner`
// (plus one) took: runs one of this agent's own queued tasks with `helper`,
// the oldest first, or else the oldest of another agent's. Returns whether it
// ran one. The helper's walk waits for its own tasks without running others,
// so an agent runs at most two tasks at a time, one on top of the other; and
// it stops once `awaited` is done, leaving the rules it applied in the net for
// the task's maker to go on from, so that the walk of `reducer` is not kept
// waiting by a task its own order would reach later or never, such as one
// written after a call that ends the run.
fn bool Agent.run_another_task(&self, uint runner, Task* awaited)
{
	Task* task = self.take_oldest_task_of(self);
	if (!task) task = self.take_a_task();
	if (!task) return false;
	self.helping = true;
	self.awaited = awaited;
	self.waiting_below = runner;
	self.set_waiting_on(runner);
	self.run(&self.helper, task);
	self.awaited = null;
	self.waiting_below = 0;
	self.helping = false;
	self.tasks_run_while_waiting++;
	return true;
}

// Ends the tasks from `from` up, as the walk of `reducer` leaves the frame they
// were made for: waits for each, after asking it to stop when nobody needs it
// any more.
fn void Agent.finish_tasks_from(&self, Reducer* reducer, uint from, bool ask_stop)
{
	for (uint index = self.task_top; index > from; index--)
	{
		Task* task = &self.tasks[index - 1];
		if (task.joined) continue;
		if (ask_stop) @atomic_store(task.stop_asked, true, RELAXED);
		self.wait_for(reducer, index - 1);
	}
	self.task_top = from;
	self.unpublished_from = min(self.unpublished_from, from);
}

// Whether the walk of `reducer` may go on. Takes interactions from the shared
// budget as needed; the walker also looks at the clock now and then, and a task
// at whether the node that waits for it is still there, and, run by a helper,
// whether the task the walk below it waits for is done.
fn bool Agent.can_go_on(&self, Reducer* reducer)
{
	Together* together = self.together;
	if (together.stopped()) return false;
	Task* task = reducer.task;
	if (task)
	{
		if (@atomic_load(task.stop_asked, RELAXED)) return false;
		if ((++reducer.checks & 63) == 0 && (together.generation_of(task.node) != task.generation
			|| (reducer == &self.helper && self.awaited && self.awaited.load_state() == (uint)TaskState.DONE.ordinal)))
		{
			@atomic_store(task.stop_asked, true, RELAXED);
			return false;
		}
	}
	else if (together.max_seconds > 0 && (reducer.checks & 1023) == 0 && together.started.to_now().to_sec() > together.max_seconds)
	{
		together.stop_with(TIME_LIMIT);
		return false;
	}
	if (reducer.remaining > 0) return true;
	long before = atomic::fetch_sub(&together.budget, (long)BUDGET_BATCH);
	if (before <= 0)
	{
		together.stop_with(INTERACTION_LIMIT);
		return false;
	}
	reducer.remaining = (ulong)min(before, (long)BUDGET_BATCH);
	return true;
}

// Takes an idle worker's next task: the oldest of another agent's tasks.
fn Task* Agent.take_a_task(&self)
{
	Agent[] agents = self.workers.agents;
	uint count = (uint)agents.len;
	uint start = (uint)(self.next_random() % count);
	for (uint offset = 0; offset < count; offset++)
	{
		Agent* other = &agents[(start + offset) % count];
		if (other == self) continue;
		Task* task = self.take_oldest_task_of(other);
		if (task) return task;
	}
	return null;
}

// Takes the oldest of `owner`'s queued tasks for this agent to run.
fn Task* Agent.take_oldest_task_of(&self, Agent* owner)
{
	uint slot;
	uint serial;
	for (uint taken = 0; taken < TASK_CAPACITY && owner.deque.take_oldest(&slot, &serial); taken++)
	{
		Task* task = &owner.tasks[slot];
		ulong queued = task_word(serial, QUEUED);
		if (mem::compare_exchange(&task.state, queued, task_word(serial, RUNNING), ACQUIRE, RELAXED) != queued) continue;
		@atomic_store(task.runner, self.index + 1, RELEASE);
		return task;
	}
	return null;
}

// Reduces the task's operand to weak head normal form with `reducer`, or until
// it is not wanted any more. Every lock of the task's rules is released and
// every frame left, holds included, before the task is done and stops being
// active.
fn void Agent.run(&self, Reducer* reducer, Task* task)
{
	reducer.task = task;
	reducer.checks = 0;
	while (reducer.walk_once(false)) {}
	reducer.task = null;
	@atomic_store(task.state, task_word(task.serial, DONE), RELEASE);
	atomic::fetch_sub(&self.workers.tasks_active, 1u, RELEASE);
}

// A worker's part in one reduction: tasks of others until the reduction stops.
// A worker that finds none spins, then yields, then sleeps for longer and
// longer, up to 1.28 ms, so that idle workers take little time from the agents
// that work. A sleeping worker counts itself in `Workers.workers_asleep` until
// it finds a task.
fn void Agent.take_part(&self)
{
	Together* together = self.together;
	Workers* workers = self.workers;
	bool asleep = false;
	for (uint idle = 0; !together.stopped(); )
	{
		Task* task = self.take_a_task();
		if (task)
		{
			if (asleep) atomic::fetch_sub(&workers.workers_asleep, 1u, RELEASE);
			asleep = false;
			self.run(&self.reducer, task);
			self.tasks_run++;
			idle = 0;
			continue;
		}
		idle++;
		if (idle < 64)
		{
			spin(256);
		}
		else if (idle < 128)
		{
			thread::yield();
		}
		else
		{
			// A worker that goes to sleep holds no free nodes: what it freed
			// goes to the pool, for the agents that keep working.
			if (!asleep)
			{
				self.give_free_nodes_to_pool();
				atomic::fetch_add(&workers.workers_asleep, 1u, RELEASE);
			}
			asleep = true;
			(void)thread::sleep_ns((NanoDuration)(10_000 << min(idle - 128, 7u)));
		}
	}
	if (asleep) atomic::fetch_sub(&workers.workers_asleep, 1u, RELEASE);
}

// --- The walker alone ---

fn bool Reducer.is_the_walker(&self) @inline => self.agent.index == 0 && self == &self.agent.reducer;

// Whether the walker may work alone: no task of any agent is queued, taken,
// or still finishing, so no worker reads or writes the net; and, so that the
// walker does not switch back and forth, every worker sleeps (unless the
// workers are told to switch eagerly, as a test does).
fn bool Agent.may_work_alone(&self)
{
	Workers* workers = self.workers;
	if (workers.always_shared) return false;
	if (@atomic_load(workers.tasks_active, ACQUIRE) != 0) return false;
	return workers.switch_eagerly || @atomic_load(workers.workers_asleep, ACQUIRE) == workers.agents.len - 1;
}

// The walker takes the net over: it lets go of the replicators it holds, puts
// its free nodes and the rest of its stretch on the net's single free lists,
// and marks the nodes on its path with the visited flags that the one-thread
// walk reads. From here its rules take no locks, nodes are added and removed by
// the one-thread code, compiled rules may run, and removing a node does not
// change its generation.
fn void Reducer.work_alone(&self)
{
	// An ancestor frame on `self.path` may have been removed while the net was shared;
	// unwind removed frames before touching headers or switching to unsynchronized flags.
	foreach (&frame : self.path)
	{
		if (!self.is_still_there(frame))
		{
			self.leave_removed_nodes_on_the_path();
			return;
		}
	}
	Agent* walker = self.agent;
	Net* net = self.net;
	foreach (&frame : self.path)
	{
		if (frame.held) walker.let_go(frame.node, frame.generation);
		frame.held = false;
	}
	walker.give_free_nodes_to(net);
	self.clear_visit_flags();
	foreach (frame : self.path)
	{
		Node* header = net.node(frame.node);
		header.flags.visited = true;
		header.flags.visited_in_a_body = frame.in_a_body;
		header.flags.on_the_path = true;
		self.visited.push(frame.node);
		self.visits[frame.node] = 0;
	}
	net.together = null;
	net.arrays.shared = false;
	self.shared = false;
}

// The walker gives the net back to the agents before its first task becomes
// visible: it takes the net's free lists as its own, notes the current
// generation of every node on its path, which removals while it worked alone
// did not change, starts a new walk number so that no visit noted before counts,
// moves the marks of its path from the node headers to its table of visits,
// and holds again the replicators on its path. No worker holds a lock, a
// replicator or a task at this point, since none was active.
fn void Reducer.share_the_net(&self)
{
	Agent* walker = self.agent;
	Net* net = self.net;
	Together* together = walker.together;
	walker.take_free_nodes_of(net);
	self.take_a_walk_number();
	self.shared = true;
	foreach (&frame : self.path)
	{
		frame.generation = together.generation_of(frame.node);
		self.visits[frame.node] = self.visit_mark(frame.node) | (frame.in_a_body ? VISIT_IN_A_BODY : 0) | ON_THE_PATH;
		net.node(frame.node).flags.on_the_path = false;
		if (frame.entered != 0 && net.node(frame.node).kind == REPLICATOR)
		{
			frame.held = walker.hold(self, frame.node, frame.generation) == HELD;
		}
	}
	net.together = together;
	net.arrays.shared = true;
	walker.workers.switches++;
}

// Moves this agent's free nodes and the pool's to the net's free lists, which
// are empty while agents share the net, with their counts, and the rest of its
// stretch to the net's spare stretch, which the one-thread code takes cells
// from. Sealed as a free node instead, a stretch's rest would wait for a node
// of exactly its size; left in the pool, freed nodes would wait while the
// walker alone takes new cells.
fn void Agent.give_free_nodes_to(&self, Net* net)
{
	net.set_spare(self.chunk_next, self.chunk_end);
	self.chunk_next = self.chunk_end;
	foreach (uint count, &head : self.free_heads)
	{
		if (!*head) continue;
		net.have_free_lists_for(count);
		assert(net.first_free_node_by_cell_count[count] == 0, "The net's free lists are empty while agents share it");
		net.first_free_node_by_cell_count[count] = *head;
		net.free_node_counts[count] = self.free_counts[count];
		*head = 0;
		self.free_counts[count] = 0;
	}
	Together* together = self.together;
	@while_holding(&together.pool_lock)
	{
		foreach (uint count, &pooled : together.pool_heads)
		{
			if (!*pooled) continue;
			net.have_free_lists_for(count);
			uint pooled_count = together.pool_counts[count];
			net.first_free_node_by_cell_count[count] = join_free_lists(net, *pooled, pooled_count,
				net.first_free_node_by_cell_count[count], net.free_node_counts[count]);
			net.free_node_counts[count] += pooled_count;
			*pooled = 0;
			@atomic_store(together.pool_counts[count], (uint)0, RELAXED);
		}
	};
}

// Takes the net's free lists and the net's spare stretch as this agent's, whose
// lists and stretch are empty then. While the walker worked alone, the nodes it
// freed went to those lists; a list of more than KEPT_FREE_NODES nodes of one
// size goes to the pool instead, so that the workers that need nodes of that
// size find them there.
fn void Agent.take_free_nodes_of(&self, Net* net)
{
	assert(self.chunk_next == self.chunk_end, "An agent's stretch is empty while the walker works alone");
	self.chunk_next = net.spare_next;
	self.chunk_end = net.spare_end;
	net.spare_next = net.spare_end = 0;
	Together* together = self.together;
	foreach (uint count, &head : net.first_free_node_by_cell_count)
	{
		if (!*head) continue;
		uint free_count = net.free_node_counts[count];
		if (count < POOLED_SIZES && free_count > KEPT_FREE_NODES)
		{
			@while_holding(&together.pool_lock)
			{
				together.pool_heads[count] = join_free_lists(net, *head, free_count, together.pool_heads[count], together.pool_counts[count]);
				@atomic_store(together.pool_counts[count], together.pool_counts[count] + free_count, RELAXED);
			};
		}
		else
		{
			if (count >= self.free_heads.len) self.grow_free_lists(count);
			assert(self.free_heads[count] == 0, "An agent's free lists are empty while the walker works alone");
			self.free_heads[count] = *head;
			self.free_counts[count] = free_count;
		}
		*head = 0;
		net.free_node_counts[count] = 0;
	}
}

// One free list of the nodes of two lists of one size, `first` and `second`
// with `first_count` and `second_count` nodes: the shorter one is walked to its
// end and goes in front of the other.
fn uint join_free_lists(Net* net, uint first, uint first_count, uint second, uint second_count)
{
	if (!first) return second;
	if (!second) return first;
	if (first_count > second_count)
	{
		@swap(first, second);
		@swap(first_count, second_count);
	}
	uint last = first;
	for (uint step = 1; step < first_count; step++) last = net.cells[last + 1].peer.node;
	net.write_free_link(last, second);
	return first;
}

// --- Memory ---

// Cells for a new node of `count` cells: a free node of that size of this
// agent's, or of the pool, or new cells from this agent's stretch at the end
// of the cell array. The node comes back locked by this agent.
fn uint Agent.take_cells(&self, uint count)
{
	uint node;
	if (count < self.free_heads.len && self.free_heads[count])
	{
		node = self.pop_free(count);
	}
	else if (self.take_from_pool(count))
	{
		node = self.pop_free(count);
	}
	else
	{
		if (self.chunk_end - self.chunk_next < count) self.take_chunk(count);
		node = self.chunk_next;
		self.chunk_next += count;
	}
	ulong* word = &self.together.words[node];
	for (uint attempt = 0; ; attempt++)
	{
		ulong seen = @atomic_load(*word, RELAXED);
		// A walk with an old reference may hold the lock for a moment, then sees a free node.
		if (!(seen & LOCKED) && mem::compare_exchange(word, seen, (seen & ~HOLDER_BITS) | LOCKED | self.locker, ACQUIRE, RELAXED) == seen) break;
		if (attempt % 64 == 63) { thread::yield(); } else { spin(16); }
	}
	self.locked.push(node);
	return node;
}

fn uint Agent.pop_free(&self, uint count) @inline
{
	uint node = self.free_heads[count];
	self.free_heads[count] = self.together.net.cells[node + 1].peer.node;
	self.free_counts[count]--;
	return node;
}

fn void Agent.grow_free_lists(&self, uint count)
{
	uint[] heads = alloc::new_array(agent_allocator(), uint, (sz)count + 1);
	uint[] counts = alloc::new_array(agent_allocator(), uint, (sz)count + 1);
	heads[:self.free_heads.len] = self.free_heads[..];
	counts[:self.free_counts.len] = self.free_counts[..];
	alloc::free(agent_allocator(), self.free_heads);
	alloc::free(agent_allocator(), self.free_counts);
	self.free_heads = heads;
	self.free_counts = counts;
}

fn void Agent.push_free(&self, uint node, uint count)
{
	if (count > MAX_INDEXED_FREE_LIST) return;
	if (count >= self.free_heads.len) self.grow_free_lists(count);
	self.together.net.write_free_link(node, self.free_heads[count]);
	self.free_heads[count] = node;
	if (++self.free_counts[count] > KEPT_FREE_NODES && count < POOLED_SIZES) self.give_to_pool(count);
}

// Memory one agent frees goes to its own free lists first; past
// KEPT_FREE_NODES of one size, a batch goes to the pool, which an agent with
// none of that size takes from.
fn void Agent.give_to_pool(&self, uint count)
{
	Together* together = self.together;
	Net* net = together.net;
	@while_holding(&together.pool_lock)
	{
		for (uint moved = 0; moved < POOL_BATCH; moved++)
		{
			uint node = self.pop_free(count);
			net.write_free_link(node, together.pool_heads[count]);
			together.pool_heads[count] = node;
		}
		@atomic_store(together.pool_counts[count], together.pool_counts[count] + POOL_BATCH, RELAXED);
	};
}

// Moves every free node of a size the pool takes to the pool.
fn void Agent.give_free_nodes_to_pool(&self)
{
	Together* together = self.together;
	Net* net = together.net;
	foreach (uint count, &head : self.free_heads)
	{
		if (count >= POOLED_SIZES || !*head) continue;
		uint last = *head;
		for (uint moved = 1; moved < self.free_counts[count]; moved++) last = net.cells[last + 1].peer.node;
		@while_holding(&together.pool_lock)
		{
			net.write_free_link(last, together.pool_heads[count]);
			together.pool_heads[count] = *head;
			@atomic_store(together.pool_counts[count], together.pool_counts[count] + self.free_counts[count], RELAXED);
		};
		*head = 0;
		self.free_counts[count] = 0;
	}
}

fn bool Agent.take_from_pool(&self, uint count)
{
	Together* together = self.together;
	if (count >= POOLED_SIZES || @atomic_load(together.pool_counts[count], RELAXED) == 0) return false;
	Net* net = together.net;
	uint moved = 0;
	@while_holding(&together.pool_lock)
	{
		for (; moved < POOL_BATCH && together.pool_heads[count]; moved++)
		{
			uint node = together.pool_heads[count];
			together.pool_heads[count] = net.cells[node + 1].peer.node;
			net.write_free_link(node, self.free_heads[count]);
			self.free_heads[count] = node;
		}
		self.free_counts[count] += moved;
		@atomic_store(together.pool_counts[count], together.pool_counts[count] - moved, RELAXED);
	};
	return moved > 0;
}

// A new stretch of at least `count` cells at the end of the cell array. What
// is left of the old one becomes a free node of this agent.
fn void Agent.take_chunk(&self, uint count)
{
	Net* net = self.together.net;
	self.seal_chunk();
	uint size = max(CHUNK_CELLS, count);
	uint start = atomic::fetch_add(&net.used, size);
	if ((ulong)start + size > net.capacity) abort("The net is full: %d cells are reserved", net.capacity);
	self.chunk_next = start;
	self.chunk_end = start + size;
}

// Writes the rest of this agent's stretch as one free node, so that a walk
// over every node of the array steps over it.
fn void Agent.seal_chunk(&self)
{
	if (self.chunk_next == self.chunk_end) return;
	Net* net = self.together.net;
	uint node = self.chunk_next;
	uint count = self.chunk_end - self.chunk_next;
	self.chunk_next = self.chunk_end;
	net.write_header(node, { .kind = FREE, .cell_count = count });
	// One cell has no room for the link of a free list; it stays out of them.
	if (count > 1) self.push_free(node, count);
}

// `node`, locked by this agent, was removed by the rule being applied: its
// generation grows now, and it becomes free when the rule unlocks.
fn void Agent.give_back(&self, uint node)
{
	ulong* word = &self.together.words[node];
	ulong seen = @atomic_load(*word, RELAXED);
	assert((seen & (LOCKED | LOCKER_BITS)) == (LOCKED | self.locker), "A node was removed without its lock");
	ulong next = (ulong)(generation_in(seen) + 1) << GENERATION_SHIFT | LOCKED | self.locker;
	@atomic_store(*word, next, RELAXED);
	self.given_back.push(node);
}

// --- Workers and one reduction on all of them ---

// The agents that reduce nets together: the calling thread and `agents.len - 1`
// worker threads, made once and reused for every reduction.
struct Workers
{
	Agent[] agents;
	Mutex idle_lock;                  // guards run_number, run_open and shutting_down
	ConditionVariable run_started;    // workers sleep on it between reductions
	uint run_number;                  // a worker takes part when this changes and `run_open` is set
	bool run_open;
	bool shutting_down;
	uint jitter;                      // 0, or about one rule in `jitter` is preceded by a pause of random length
	ulong jitter_seed;
	double max_seconds;               // 0, or the longest a reduction may take before it stops with TIME_LIMIT
	bool always_shared;               // the walker never works alone: for tests of the locked path
	bool switch_eagerly;              // the walker works alone whenever no task is active: for tests of the switch
	uint publish_after_rules;         // PUBLISH_AFTER_RULES, or 0 to publish every task as it is made: for tests
	// Written by every agent during a reduction, so on a cache line of their
	// own, apart from the fields above that every agent reads all the time.
	uint tasks_active @align(64);     // tasks made and not yet finished or taken back; atomic
	uint workers_asleep;              // workers of this reduction in their sleeping back-off; atomic
	uint workers_in_run;              // read and written atomically
	ulong tasks_run @align(64);       // by workers, over every reduction so far
	ulong tasks_run_while_waiting;    // by agents whose walk waited for another task, over every reduction so far
	ulong tasks_made;                 // published by all agents for others, over every reduction so far
	ulong switches;                   // times the walker gave the net back to the agents, over every reduction so far
	ulong rules_by_workers;
	Workers* next_started;            // in a test build: the Workers made before these and not freed yet
}

fn void Workers.init(&self, uint count)
{
	assert(count >= 1 && count <= MAX_AGENTS, "From 1 to %d agents", MAX_AGENTS);
	*self = { .publish_after_rules = PUBLISH_AFTER_RULES };
	if (catch self.idle_lock.init()) abort("Could not make a mutex");
	if (catch self.run_started.init()) abort("Could not make a condition variable");
	Allocator heap = agent_allocator();
	self.agents = alloc::new_array(heap, Agent, count);
	foreach (uint index, &agent : self.agents)
	{
		agent.workers = self;
		agent.index = index;
		agent.locker = (ulong)(index + 1) << 16;
		agent.holder = (ulong)(index + 1) << 1;
		agent.tasks = alloc::new_array(heap, Task, TASK_CAPACITY);
		agent.free_heads = alloc::new_array(heap, uint, FREE_LISTS_FROM_THE_START);
		agent.free_counts = alloc::new_array(heap, uint, FREE_LISTS_FROM_THE_START);
		foreach (reducer : (Reducer*[2]){ &agent.reducer, &agent.helper })
		{
			reducer.path.init(heap);
			reducer.visited.init(heap);
			reducer.outside.init(heap);
			reducer.erasers.init(heap);
			reducer.merges.init(heap);
			reducer.agent = agent;
		}
	}
	for (uint index = 1; index < count; index++)
	{
		if (catch self.agents[index].thread.create(&run_worker, &self.agents[index])) abort("Could not start a worker thread");
	}
	$if env::TESTING:
		self.next_started = started_workers;
		started_workers = self;
		test::@setup(&nothing_to_set_up, &free_the_workers_of_a_failed_test);
	$endif
}

// In a test build: the Workers made and not freed yet, the newest first,
// linked by `Workers.next_started`. A test that fails an assert leaves its
// function by a long jump that skips its `defer`s, so the Workers it made
// would keep their threads, and these would take part in a later test's
// reduction as agents of a reduction that is gone. Before that jump, while
// the test's frames are still there, the test runner calls the teardown that
// `Workers.init` gives the test, which frees every Workers listed here.
Workers* started_workers @if(env::TESTING);

fn void nothing_to_set_up() @if(env::TESTING) {}

// The teardown of a test that made Workers. After a test that passed, its
// `defer`s have freed them and none is listed. After a failed assert on the
// test's thread, each one listed is freed, its threads joined; when the
// assert stopped its walker in the middle of a reduction, the other agents
// are stopped first, the walker's locks released and the task its helper
// ran marked done, so that no agent waits for the walker, which will not go
// on. An assert on a worker thread is left alone: that thread cannot join
// itself.
fn void free_the_workers_of_a_failed_test() @if(env::TESTING)
{
	if (current_agent && current_agent.index > 0) return;
	current_agent = null;
	while (started_workers)
	{
		Workers* workers = started_workers;
		Agent* walker = &workers.agents[0];
		Together* together = walker.together;
		if (together)
		{
			@atomic_store(together.stop, true);
			walker.unlock_all();
			if (walker.helper.task) @atomic_store(walker.helper.task.state, task_word(walker.helper.task.serial, DONE), RELEASE);
		}
		workers.free();
	}
}

fn void Workers.free(&self)
{
	$if env::TESTING:
		Workers** link = &started_workers;
		while (*link && *link != self) link = &(*link).next_started;
		if (*link) *link = self.next_started;
	$endif
	self.idle_lock.@in_lock()
	{
		self.shutting_down = true;
		self.run_started.broadcast();
	};
	for (uint index = 1; index < self.agents.len; index++) (void)self.agents[index].thread.join();
	Allocator heap = agent_allocator();
	foreach (&agent : self.agents)
	{
		alloc::free(heap, agent.tasks);
		alloc::free(heap, agent.free_heads);
		alloc::free(heap, agent.free_counts);
		agent.locked.free();
		agent.given_back.free();
		agent.reducer.free_lists();
		agent.helper.free_lists();
		if (agent.visited) posix::munmap(agent.visited, (usz)agent.visited_cells * ulong::size);
		if (agent.visited_by_helper) posix::munmap(agent.visited_by_helper, (usz)agent.visited_cells * ulong::size);
	}
	alloc::free(heap, self.agents);
	self.run_started.destroy();
	self.idle_lock.destroy();
	*self = {};
}

// A worker thread: between reductions it sleeps; in one, it takes part until
// the reduction stops.
fn int run_worker(void* argument)
{
	Agent* agent = argument;
	Workers* workers = agent.workers;
	current_agent = agent;
	@pool_init(agent_allocator(), 1 << 16)
	{
		uint seen = 0;
		while (true)
		{
			bool shutting_down;
			workers.idle_lock.@in_lock()
			{
				while (!workers.shutting_down && (workers.run_number == seen || !workers.run_open))
				{
					workers.run_started.wait(&workers.idle_lock);
				}
				shutting_down = workers.shutting_down;
				seen = workers.run_number;
				if (!shutting_down) atomic::fetch_add(&workers.workers_in_run, 1u);
			};
			if (shutting_down) break;
			@pool() { agent.take_part(); };
			atomic::fetch_sub(&workers.workers_in_run, 1u, RELEASE);
		}
	};
	return 0;
}

// Prepares `self` for a reduction of `together.net`.
fn void Agent.begin(&self, Together* together)
{
	Net* net = together.net;
	self.together = together;
	self.chunk_next = 0;
	self.chunk_end = 0;
	self.free_heads[..] = 0;
	self.free_counts[..] = 0;
	self.task_top = 0;
	self.unpublished_from = 0;
	self.rules_since_unpublished = 0;
	self.deque.oldest = 0;
	self.deque.end = 0;
	self.waiting_on = 0;
	self.failed_attempts = 0;
	self.random = (self.workers.jitter_seed + 1) * 0x9E3779B97F4A7C15 + self.index + 1;
	if (self.visited_cells < net.capacity)
	{
		if (self.visited) posix::munmap(self.visited, (usz)self.visited_cells * ulong::size);
		if (self.visited_by_helper) posix::munmap(self.visited_by_helper, (usz)self.visited_cells * ulong::size);
		self.visited = reserve_address_space((usz)net.capacity * ulong::size, "the cells an agent visited");
		self.visited_by_helper = reserve_address_space((usz)net.capacity * ulong::size, "the cells an agent's helper visited");
		self.visited_cells = net.capacity;
		self.walks = 0;
	}
	self.tasks_made = 0;
	self.tasks_run_while_waiting = 0;
	self.helping = false;
	self.awaited = null;
	self.waiting_below = 0;
	self.reducer.visits = self.visited;
	self.helper.visits = self.visited_by_helper;
	foreach (reducer : (Reducer*[2]){ &self.reducer, &self.helper })
	{
		reducer.net = net;
		reducer.jit = null;
		reducer.task = null;
		reducer.remaining = 0;
		reducer.max_cells = together.max_cells;
		reducer.out_of_room = false;
		reducer.erased_a_node_on_the_path = false;
		reducer.checks = 0;
		reducer.result = {};
		reducer.ending_call = 0;
		reducer.reached_an_ending_call_while_shared = false;
		reducer.marks_hold_until_a_rule = may_end_the_run(net);
		reducer.shared = true;
		reducer.visited.clear();
	}
}

// After a reduction: gives this agent's free nodes and the rest of its stretch
// back to the net, adds its counts to `total` and its unused budget to `unused`.
fn void Agent.end(&self, Net* net, Reduction* total, ulong* unused)
{
	self.seal_chunk();
	foreach (uint count, &head : self.free_heads)
	{
		for (uint node = *head; node != 0; node = *head)
		{
			*head = net.cells[node + 1].peer.node;
			net.push_free_node(node, count);
		}
	}
	self.free_counts[..] = 0;
	total.add(&self.reducer.result);
	total.add(&self.helper.result);
	*unused += self.reducer.remaining + self.helper.remaining;
	self.together = null;
}

// The first phase of `normalize` on every agent of `workers`: the walker walks
// from the root as one thread would, workers reduce the operands it and they
// will need. When a walk of the walker applies no rule, the workers stop and
// this thread finishes alone with `normalize`, so that the second phase and the
// final erasure run as they do on one thread.
fn Reduction normalize_together(Net* net, Workers* workers, ulong max_interactions, uint max_cells, Jit* jit)
{
	max_cells = min(max_cells, net.capacity / 2);
	Together together = {
		.net = net,
		.workers = workers,
		.budget = max_interactions > (ulong)long::max ? long::max : (long)max_interactions,
		.max_cells = max_cells,
		.started = clock::now(),
		.max_seconds = workers.max_seconds,
	};
	together.words = reserve_address_space((usz)net.capacity * ulong::size, "the words beside the cells");
	defer posix::munmap(together.words, (usz)net.capacity * ulong::size);
	workers.tasks_active = 0;
	workers.workers_asleep = 0;
	foreach (&agent : workers.agents) agent.begin(&together);
	Agent* walker = &workers.agents[0];
	current_agent = walker;
	// The walker starts alone, with the net as one thread has it, unless a test
	// keeps it on the locked path; then it starts with the net's free nodes.
	walker.reducer.jit = jit;
	walker.reducer.shared = workers.always_shared;
	if (workers.always_shared)
	{
		walker.take_free_nodes_of(net);
		net.together = &together;
		net.arrays.shared = true;
	}
	workers.idle_lock.@in_lock()
	{
		workers.run_number++;
		workers.run_open = true;
		workers.run_started.broadcast();
	};

	@pool()
	{
		while (walker.reducer.walk_once(false) && !walker.reducer.ending_call && !walker.reducer.reached_an_ending_call_while_shared) {}
	};

	@atomic_store(together.stop, true);
	workers.idle_lock.@in_lock() { workers.run_open = false; };
	for (uint attempt = 0; @atomic_load(workers.workers_in_run, ACQUIRE) != 0; attempt++) walker.pause_while_waiting(attempt);

	// Visited flags the walker set while it worked alone would hide nodes from
	// the one-thread walks that follow.
	walker.reducer.clear_visit_flags();
	net.together = null;
	net.arrays.shared = false;
	current_agent = null;
	Reduction reduction;
	ulong unused = together.budget > 0 ? (ulong)together.budget : 0;
	foreach (&agent : workers.agents)
	{
		if (agent.index > 0) workers.rules_by_workers += agent.reducer.result.total() + agent.helper.result.total();
		workers.tasks_run += agent.tasks_run;
		workers.tasks_run_while_waiting += agent.tasks_run_while_waiting;
		workers.tasks_made += agent.tasks_made;
		agent.tasks_run = 0;
		agent.end(net, &reduction, &unused);
	}
	// The rest of the walker's stretch, if it ended alone, goes on the free
	// lists, so that the net has no spare stretch between reductions.
	net.free_the_spare();
	foreach (uint count, &head : together.pool_heads)
	{
		for (uint node = *head; node != 0; node = *head)
		{
			*head = net.cells[node + 1].peer.node;
			net.push_free_node(node, count);
		}
	}
	if (together.stop_reason != 0)
	{
		reduction.outcome = Outcome::from_ordinal(together.stop_reason - 1);
		return reduction;
	}
	// When the walker reached a call that ends the run while it worked alone,
	// this thread goes on from that call alone. When it reached one while the
	// net was shared, the agents have stopped, and this thread walks from the
	// root again: the part of the net before that call in the walk's order is
	// normal, so the walk gets there at once, and copies the call out of a
	// replicator that shares it, which only one thread does.
	Reduction rest = normalize_alone(net, unused, max_cells, jit, walker.reducer.ending_call);
	reduction.add(&rest);
	reduction.outcome = rest.outcome;
	reduction.ending_call = rest.ending_call;
	return reduction;
}
