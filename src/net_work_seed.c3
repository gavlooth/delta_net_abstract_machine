module delta_net_abstract_machine;

// GP-D03 owned initial demanded-work seed.
//
// This file owns the complete DeltaWorkSeed lifecycle and its bounded initial
// traversal. It performs no graph mutation, no source evaluation, no spread
// pre-enumeration, and starts no scheduler execution.
//
// Traversal mirrors current delta_cpu_frontier demand semantics without
// commits: the same demanded-root walk, the same incoming-port dedup, the
// same core/principal/practical/Fan/Replicator direction. Differences are
// deliberate and seed-shaped:
// - A delta_cpu_job classification becomes an UNADMITTED WORK_CORE_READY
//   candidate (never claimed, prepared, or reserved); the branch is cut.
// - Serial merge/pair/decay rules are classified through the extracted pure
//   predicates (delta_serial_merge_match, delta_serial_decay_ready,
//   delta_serial_pair_match) into WORK_COORDINATOR_READY obligations that a
//   later phase executes; nothing is rewritten while seeding.
// - Practical probes require the embedding's explicit trusted callback pair. An
//   off-order practical occurrence must pass prepare_leaf; false becomes a
//   WORK_ORDERED deferred obligation and the leaf is never probed
//   speculatively. A REWRITE probe is an unadmitted READY candidate only:
//   the commit call is never issued and no borrowed preparation is retained.
// - BLOCKED demands are copied immediately into owned dependency edges and
//   every edge is validated as an owned CHILD port of the demanded node.
// - The first ERROR (leaf error, invalid dependency, self-pair, or an
//   unexpected invalid reference) stops traversal and is preserved; no later
//   probe runs after a failure.
// - One explicit WORK_ENDGAME obligation always terminates a successful seed
//   so global collect/decay/certify work cannot be lost.
//
// Stamps: descriptors carry generation-bearing outgoing/incoming/node refs,
// node/port versions, and the bound D02 journal epoch. Any later journal
// publication makes inspection reject until a later phase provides an
// incremental update; the stale snapshot is never silently reused.
// Metadata: every owned array is admitted through the config workspace
// callbacks under the explicit max_metadata_bytes peak (graph owned bytes
// plus seed bytes). Growth charges the full new backing while the old one is
// live, then refunds the old. Refusal unwinds everything; deinit refunds once.

enum DeltaWorkDisposition
{
	WORK_CORE_READY,
	WORK_COORDINATOR_READY,
	WORK_BLOCKED,
	WORK_ORDERED,
	WORK_VALUE,
	WORK_ENDGAME,
}

enum DeltaWorkPriority
{
	PRIORITY_CANONICAL_MERGE,
	PRIORITY_CANONICAL_DECAY,
	PRIORITY_CORE_PAIR,
	PRIORITY_CORE_COMMUTATION,
	PRIORITY_PRACTICAL_READY,
	PRIORITY_ORDERED_DEFERRED,
	PRIORITY_BLOCKED,
	PRIORITY_ENDGAME,
}


struct DeltaWorkDescriptor
{
	NetRef outgoing;
	NetRef incoming;
	NetRef node;
	// Execution identity bound at seed time so a detached descriptor still
	// carries its issuing run for future queue transfer and revalidation.
	// lookup's token argument authenticates access; this copy rides along.
	DeltaWorkToken execution_token;
	ulong node_version;
	ulong port_version;
	usz dependencies_start;
	usz dependencies_count;
	ulong order;
	bool speculative;
	DeltaWorkDisposition disposition;
	DeltaWorkPriority priority;
	usz occurrence_order;
	usz source_order;
	usz demand_index;
	bool can_commute;
}

struct DeltaWorkDependency
{
	NetRef port;
	ulong version;
}

// GP-D05 execution-owned notification. A wake is a stable-boundary update
// record, never a graph pointer or a semantic root. `runnable` is deliberately
// false for D04 blocked work: the current descriptor/disposition does not prove
// that a dependency publication made the leaf executable. Such records remain
// coordinator update/delegation obligations for a later phase.
struct DeltaWorkWake
{
	DeltaWorkToken execution_token;
	usz descriptor_index;
	usz dependency_index;
	NetRef node;
	NetRef incoming;
	NetRef dependency;
	ulong node_version;
	ulong port_version;
	ulong dependency_version;
	ulong phase_version;
	ulong metadata_version;
	ulong mutation_version;
	bool runnable;
	bool coordinator_update;
	DeltaWorkPriority priority;
	usz occurrence_order;
	usz source_order;
	usz demand_index;
}

// GP-D04 owned dependency waiter. One record per WORK_BLOCKED
// (descriptor, dependency) edge, registered automatically during init.
// Waiters never hold graph refs/claims, never authorize execution, and never
// wake: they only name the exact stamped dependency a later phase must recheck.
// Phase/metadata association: the seed path has no live phase_two
// source (reduction phase advances only during drive) and no image/type
// version counter, so the authoritative D04 keys are explicit versions bound
// at registration: phase_version 0 names the initial phase (phase_two false),
// and metadata_version carries the bound journal epoch. Sweep requires exact
// equality on both; any phase advance or epoch publication drops the waiter.
struct DeltaWorkWaiter
{
	usz descriptor_index;
	usz dependency_index;
	NetRef node;
	NetRef incoming;
	ulong node_version;
	ulong port_version;
	NetRef dependency;
	ulong dependency_version;
	ulong epoch;
	ulong phase_version;
	ulong metadata_version;
	bool phase_two;
}

// GP-D07 exact affected-preparation footprint. A captured snapshot of the
// complete reuse dependencies of one preparation: owner node, incoming and
// principal ports with their live wire connectivity and journal stamps, up
// to four practical boundary (auxiliary) ports with wires and stamps, plus
// type/handler identity and publisher versions. Validation fails on any
// in-place rewire (wire_id change) or type/handler drift, even when slot
// generations are unchanged.
struct DeltaPreparationFootprint
{
	NetRef node;
	ulong node_version;
	NetRef incoming;
	NetRef incoming_wire;
	ulong incoming_port_version;
	NetRef principal;
	NetRef principal_wire;
	ulong principal_port_version;
	NetRef[4] boundary_ports;
	NetRef[4] boundary_wires;
	ulong[4] boundary_port_versions;
	usz boundary_ports_count;
	uint type_id;
	ulong semantic_id;
	ulong handler_version;
	ulong phase_version;
	ulong metadata_version;
	bool valid;
}

// GP-D08 differential completeness oracle. Compares maintained admissible
// work against isolated fresh reference discovery at a stable boundary.
// Set comparison only: incidental queue order never matters.
enum DeltaWorkOracleMismatch
{
	ORACLE_MATCH,
	ORACLE_MISSED_WORK,
	ORACLE_SPURIOUS_WORK,
	ORACLE_MISMATCHED_KIND,
	ORACLE_CORRUPT_STATE,
}

struct DeltaWorkSeedMetrics
{
	usz scan_count;
	usz update_count;
	usz invalidation_count;
}

struct DeltaWorkOracleResult
{
	DeltaWorkOracleMismatch mismatch;
	NetRef missed_node;
	usz reference_count;
	usz maintained_count;
	bool complete;
}

// One pending demanded source port. The target is always re-derived from the
// live wire at pop time, so a cached endpoint can never name a retired peer.
struct DeltaWorkSeedVisit @private
{
	NetRef outgoing;
}

struct DeltaWorkSeed
{
	DeltaWorkAuthority authority;
	// Token captured at init. Inspection must match this captured identity AND
	// resolve through the live authority, before any graph access: if the public
	// authority is revoked and reopened (even on the same Net/epoch), neither
	// the old token nor the new token may expose these prior records.
	DeltaWorkToken issued;
	DeltaMutationJournal* journal;
	// The interface endpoint is a durable demanded-boundary anchor. Individual
	// descriptor sources may be retired by a successful rewrite; this anchor
	// is re-traversed only when its own published interface/port stamp moves.
	NetRef root_interface;
	NetRef root_outgoing;
	ulong root_interface_version;
	ulong root_port_version;
	ulong epoch;
	usz count;
	usz dependency_count;
	DeltaReductionStatus failure;
	Allocator allocator;
	DeltaWorkDescriptor[] descriptors;
	DeltaWorkDependency[] dependencies;
	DeltaWorkWaiter[] waiters;
	usz waiter_count;
	// Watcher indexes keyed by the three exact waiter refs stale checks cover:
	// node, incoming, and dependency families each own bucket heads plus an
	// intrusive next chain (heads/links hold waiter_index+1, 0 is empty/end).
	// note_mutation consults only the family matching the mutation kind/ref;
	// sweep_waiters rebuilds all families in place, allocation-free.
	usz[] node_buckets;
	usz[] node_next;
	usz[] incoming_buckets;
	usz[] incoming_next;
	usz[] dependency_buckets;
	usz[] dependency_next;
	// D05 queue is execution-owned and bounded by the same workspace credit.
	// It is separate from descriptors: update/delegation records cannot become
	// runnable work merely by being queued.
	DeltaWorkWake[] wakes;
	usz wake_count;
	usz wake_bytes;
	// Captured publisher versions for sweep comparison. Bound at init from
	// the explicit config versions (execution publishes its live phase_version +
	// type-registry epoch into the config before work.init).
	ulong phase_version;
	ulong metadata_version;
	usz metadata_limit;
	DeltaWorkspaceReserve reserve_workspace;
	// Bound execution for future D05 use. Borrowed like journal: never owned/freed
	// here. Sweep receives live publisher state at the stable boundary.
	DeltaNetExecution* execution;
	// scan_count counts complete rooted demanded-frontier traversals, including
	// root-anchor restarts. update_count counts affected-wake enqueues;
	// invalidation_count counts stale waiter/preparation drops.
	usz scan_count;
	usz update_count;
	usz invalidation_count;
	// Retained admission refunded exactly once by deinit.
	usz retained_bytes;
	DeltaWorkspaceRelease release_workspace;
	void* workspace_context;
	// GP-D03 steady-state scratch. `refresh_affected` reuses these admitted
	// arrays instead of allocating a whole-graph workspace on every update:
	// init retains them, deinit frees them once, and a grow replaces the
	// backing only when the live graph outgrows the admitted capacity.
	DeltaWorkSeedVisit[] visit_stack;
	uint[] ports_seen;
	uint[] nodes_seen;
}


// Traversal scratch. Retained arrays (descriptors/dependencies) survive into
// the seed; everything else is freed before init returns successfully.
struct DeltaWorkSeedScratch @private
{
	Allocator allocator;
	DeltaWorkspaceReserve reserve;
	DeltaWorkspaceRelease release;
	void* context;
	usz bytes;
	usz graph_bytes;
	usz metadata_limit;
	DeltaWorkDescriptor[] descriptors;
	usz count;
	usz order;
	DeltaWorkDependency[] dependencies;
	usz dependency_count;
	DeltaWorkWaiter[] waiters;
	usz waiter_count;
	usz[] node_buckets;
	usz[] node_next;
	usz[] incoming_buckets;
	usz[] incoming_next;
	usz[] dependency_buckets;
	usz[] dependency_next;
	DeltaWorkSeedVisit[] stack;
	usz stacked;
	uint[] ports_seen;
	uint[] nodes_seen;
	DeltaReductionStatus failure;
}

fn bool seed_admit_growth(DeltaWorkSeedScratch* s, usz bytes) @private
{
	usz peak;
	if (!replicator_footprint_add(s.bytes, bytes, &peak)
		|| !replicator_footprint_add(peak, s.graph_bytes, &peak)
		|| peak > s.metadata_limit || !s.reserve(bytes, s.context))
	{
		s.failure = DELTA_REDUCTION_METADATA_LIMIT;
		return false;
	}
	return true;
}

// Charge a replacement backing while the old one is still live, then refund
// the old. On any failure only the new admission is refunded and the old
// array is untouched.
fn bool seed_grow_descriptors(DeltaWorkSeedScratch* s, usz capacity) @private
{
	usz have = (usz)s.descriptors.len;
	if (capacity <= have) return true;
	if (capacity > (usz)sz::max / (usz)DeltaWorkDescriptor::size) { s.failure = DELTA_REDUCTION_METADATA_LIMIT; return false; }
	usz add;
	usz old_bytes;
	if (!replicator_footprint_multiply(capacity, (usz)DeltaWorkDescriptor::size, &add)
		|| !replicator_footprint_multiply(have, (usz)DeltaWorkDescriptor::size, &old_bytes))
	{
		s.failure = DELTA_REDUCTION_METADATA_LIMIT;
		return false;
	}
	if (!seed_admit_growth(s, add)) { return false; }
	DeltaWorkDescriptor[]? pending = alloc::new_array_try(s.allocator, DeltaWorkDescriptor, (sz)capacity);
	if (catch pending)
	{
		if (s.release) s.release(add, s.context);
		s.failure = DELTA_REDUCTION_ALLOCATION_FAILED;
		return false;
	}
	DeltaWorkDescriptor[] grown = pending;
	for (usz i = 0; i < have; i++) grown[(sz)i] = s.descriptors[(sz)i];
	if (have) alloc::free(s.allocator, s.descriptors);
	s.descriptors = grown;
	if (s.release && old_bytes) s.release(old_bytes, s.context);
	s.bytes = s.bytes - old_bytes + add;
	return true;
}

fn bool seed_grow_dependencies(DeltaWorkSeedScratch* s, usz capacity) @private
{
	usz have = (usz)s.dependencies.len;
	if (capacity <= have) return true;
	if (capacity > (usz)sz::max / (usz)DeltaWorkDependency::size) { s.failure = DELTA_REDUCTION_METADATA_LIMIT; return false; }
	usz add;
	usz old_bytes;
	if (!replicator_footprint_multiply(capacity, (usz)DeltaWorkDependency::size, &add)
		|| !replicator_footprint_multiply(have, (usz)DeltaWorkDependency::size, &old_bytes))
	{
		s.failure = DELTA_REDUCTION_METADATA_LIMIT;
		return false;
	}
	if (!seed_admit_growth(s, add)) { return false; }
	DeltaWorkDependency[]? pending = alloc::new_array_try(s.allocator, DeltaWorkDependency, (sz)capacity);
	if (catch pending)
	{
		if (s.release) s.release(add, s.context);
		s.failure = DELTA_REDUCTION_ALLOCATION_FAILED;
		return false;
	}
	DeltaWorkDependency[] grown = pending;
	for (usz i = 0; i < have; i++) grown[(sz)i] = s.dependencies[(sz)i];
	if (have) alloc::free(s.allocator, s.dependencies);
	s.dependencies = grown;
	if (s.release && old_bytes) s.release(old_bytes, s.context);
	s.bytes = s.bytes - old_bytes + add;
	return true;
}

fn bool seed_grow_stack(DeltaWorkSeedScratch* s, usz capacity) @private
{
	usz have = (usz)s.stack.len;
	if (capacity <= have) return true;
	if (capacity > (usz)sz::max / (usz)DeltaWorkSeedVisit::size) { s.failure = DELTA_REDUCTION_METADATA_LIMIT; return false; }
	usz add;
	usz old_bytes;
	if (!replicator_footprint_multiply(capacity, (usz)DeltaWorkSeedVisit::size, &add)
		|| !replicator_footprint_multiply(have, (usz)DeltaWorkSeedVisit::size, &old_bytes))
	{
		s.failure = DELTA_REDUCTION_METADATA_LIMIT;
		return false;
	}
	if (!seed_admit_growth(s, add)) { return false; }
	DeltaWorkSeedVisit[]? pending = alloc::new_array_try(s.allocator, DeltaWorkSeedVisit, (sz)capacity);
	if (catch pending)
	{
		if (s.release) s.release(add, s.context);
		s.failure = DELTA_REDUCTION_ALLOCATION_FAILED;
		return false;
	}
	DeltaWorkSeedVisit[] grown = pending;
	for (usz i = 0; i < have; i++) grown[(sz)i] = s.stack[(sz)i];
	if (have) alloc::free(s.allocator, s.stack);
	s.stack = grown;
	if (s.release && old_bytes) s.release(old_bytes, s.context);
	s.bytes = s.bytes - old_bytes + add;
	return true;
}


// GP-D06 canonical priority order: merge, decay, pair, commutation,
// practical-ready, ordered-deferred, blocked, endgame. Zero occurrence/source
// orders sort after nonzero (absent certificate never outranks a present one).
fn bool seed_work_priority_less(DeltaWorkDescriptor* a, DeltaWorkDescriptor* b)
{
	if (a.priority != b.priority) return a.priority < b.priority;
	if (a.occurrence_order != b.occurrence_order)
	{
		if (!a.occurrence_order) return false;
		if (!b.occurrence_order) return true;
		return a.occurrence_order < b.occurrence_order;
	}
	if (a.source_order != b.source_order)
	{
		if (!a.source_order) return false;
		if (!b.source_order) return true;
		return a.source_order < b.source_order;
	}
	if (a.demand_index != b.demand_index) return a.demand_index < b.demand_index;
	return a.order < b.order;
}

fn bool seed_push(DeltaWorkSeedScratch* s, NetRef outgoing) @private
{
	if (s.stacked == (usz)s.stack.len)
	{
		usz capacity = (usz)s.stack.len * 2;
		if (capacity <= s.stacked) capacity = s.stacked + 1;
		if (!seed_grow_stack(s, capacity)) return false;
	}
	s.stack[(sz)s.stacked++] = { .outgoing = outgoing };
	return true;
}


fn bool seed_emit(DeltaWorkSeedScratch* s, DeltaWorkDescriptor descriptor) @private
{
	if (s.count == (usz)s.descriptors.len)
	{
		usz capacity = (usz)s.descriptors.len * 2;
		if (!capacity) capacity = 4;
		if (capacity <= s.count) capacity = s.count + 1;
		if (!seed_grow_descriptors(s, capacity)) return false;
	}
	DeltaWorkDescriptor stored = descriptor;
	stored.order = s.order++;
	stored.execution_token = {};
	s.descriptors[(sz)s.count++] = stored;
	return true;
}

// Node-deduped obligations: one core or coordinator rule per node, mirroring
// the frontier cut where a selected redex stops its branch.

// GP-D06 priority helpers. Stamp occurrence/source orders from the practical
// node when present (0 when absent); demand_index names the sibling position
// (0 before 1). can_commute defaults true and is cleared by the commutation
// gate below.
fn void seed_stamp_orders(Net* net, NetRef reference, DeltaWorkDescriptor* descriptor) @private
{
	descriptor.occurrence_order = 0;
	descriptor.source_order = 0;
	if (!net.nodes.contains_ref(reference)) return;
	Node* node = net.nodes.get_ref(reference);
	if (!is_practical_agent_type(node.type)) return;
	descriptor.occurrence_order = node.agent.practical.occurrence_order;
	descriptor.source_order = node.agent.practical.source_order;
}

fn bool seed_pair_is_commutation(Node* node, Node* other) @private
{
	AgentType a = node.type;
	AgentType b = other.type;
	if ((a == FAN && b == REPLICATOR) || (a == REPLICATOR && b == FAN)) return true;
	if (a == REPLICATOR && b == REPLICATOR) return true;
	return false;
}

// Forbidden early commutation: a commutation candidate is not authorized when
// an outer merge or decay is pending on either endpoint, or when eager
// argument dependencies are unresolved. Local readiness alone never suffices.
fn bool seed_commute_authorized(Net* net, NetRef reference, NetRef other_ref)
{
	DeltaSerialMergeMatch merge_guard;
	if (delta_serial_merge_match(net, reference, &merge_guard)) return false;
	if (net.nodes.contains_ref(other_ref))
	{
		if (delta_serial_merge_match(net, other_ref, &merge_guard)) return false;
	}
	usz erased = 0;
	if (delta_serial_decay_ready(net, reference, &erased)) return false;
	if (net.nodes.contains_ref(other_ref))
	{
		if (delta_serial_decay_ready(net, other_ref, &erased)) return false;
	}
	if (!net.nodes.contains_ref(reference) || !net.nodes.contains_ref(other_ref)) return false;
	Node* node = net.nodes.get_ref(reference);
	Node* other = net.nodes.get_ref(other_ref);
	if (is_practical_agent_type(node.type) || is_practical_agent_type(other.type)) return false;
	NetRef principal = delta_serial_principal(node);
	if (!net.ports.contains_ref(principal)) return false;
	NetRef peer = delta_serial_peer(net, principal);
	if (!net.ports.contains_ref(peer)) return false;
	Port* endpoint = net.ports.get_ref(peer);
	if (endpoint.slot.type != PRINCIPAL) return false;
	return true;
}

fn bool seed_emit_node_once(DeltaWorkSeedScratch* s, NetRef outgoing, NetRef incoming,
	NetRef reference, DeltaWorkDisposition disposition, bool speculative) @private
{
	return seed_emit_node_priority(s, null, outgoing, incoming, reference, disposition, speculative, PRIORITY_CORE_PAIR, 0, true);
}

fn bool seed_emit_node_priority(DeltaWorkSeedScratch* s, Net* net, NetRef outgoing, NetRef incoming,
	NetRef reference, DeltaWorkDisposition disposition, bool speculative, DeltaWorkPriority priority, usz demand_index, bool can_commute) @private
{
	usz slot = (usz)reference.id;
	if (slot >= (usz)s.nodes_seen.len) { s.failure = DELTA_REDUCTION_INVALID_NET; return false; }
	if (s.nodes_seen[(sz)slot]) return true;
	s.nodes_seen[(sz)slot] = 1;
	DeltaWorkDescriptor descriptor = {
		.outgoing = outgoing,
		.incoming = incoming,
		.node = reference,
		.node_version = reference.generation,
		.port_version = incoming.generation,
		.dependencies_start = s.dependency_count,
		.dependencies_count = 0,
		.speculative = speculative,
		.disposition = disposition,
		.priority = priority,
		.demand_index = demand_index,
		.can_commute = can_commute,
	};
	if (net) seed_stamp_orders(net, reference, &descriptor);
	return seed_emit(s, descriptor);
}

// Per-occurrence obligations: a practical node may owe distinct demands at
// distinct demanded ports, so these never consult the node emission marks.
fn bool seed_emit_practical(DeltaWorkSeedScratch* s, Net* net, NetRef outgoing, NetRef incoming,
	NetRef reference, usz start, usz taken, DeltaWorkDisposition disposition, bool speculative) @private
{
	return seed_emit_practical_priority(s, net, outgoing, incoming, reference, start, taken, disposition, speculative, PRIORITY_BLOCKED, 0);
}

fn bool seed_emit_practical_priority(DeltaWorkSeedScratch* s, Net* net, NetRef outgoing, NetRef incoming,
	NetRef reference, usz start, usz taken, DeltaWorkDisposition disposition, bool speculative, DeltaWorkPriority priority, usz demand_index) @private
{
	DeltaWorkDescriptor descriptor = {
		.outgoing = outgoing,
		.incoming = incoming,
		.node = reference,
		.node_version = reference.generation,
		.port_version = incoming.generation,
		.dependencies_start = start,
		.dependencies_count = taken,
		.speculative = speculative,
		.disposition = disposition,
		.priority = priority,
		.demand_index = demand_index,
		.can_commute = true,
	};
	seed_stamp_orders(net, reference, &descriptor);
	return seed_emit(s, descriptor);
}

// Every demand edge is validated before admission: an owned CHILD port of the
// demanded practical node, copied immediately from the borrowed leaf result.
fn bool seed_emit_blocked(Net* net, DeltaWorkSeedScratch* s, NetRef outgoing,
	NetRef incoming, NetRef reference, NetRef[] demands, bool speculative) @private
{
	foreach (demand : demands)
	{
		if (!net.ports.contains_ref(demand)
			|| net.ports.get_ref(demand).node_id != reference
			|| net.ports.get_ref(demand).polarity != CHILD)
		{
			s.failure = DELTA_REDUCTION_RULE_ERROR;
			return false;
		}
	}
	usz need;
	if (!replicator_footprint_add(s.dependency_count, (usz)demands.len, &need)) { s.failure = DELTA_REDUCTION_METADATA_LIMIT; return false; }
	if (need > (usz)s.dependencies.len)
	{
		usz capacity = (usz)s.dependencies.len * 2;
		if (!capacity) capacity = 4;
		if (capacity < need) capacity = need;
		if (!seed_grow_dependencies(s, capacity)) return false;
	}
	usz start = s.dependency_count;
	usz demand_count = (usz)demands.len;
	foreach (demand : demands)
	{
		s.dependencies[(sz)s.dependency_count++] = { .port = demand, .version = demand.generation };
	}
	if (!seed_emit_practical_priority(s, net, outgoing, incoming, reference, start, demand_count, WORK_BLOCKED, speculative, PRIORITY_BLOCKED, 0)) return false;
	return true;
}

// Watcher index hash over a generation-bearing ref, so a retired-and-reused
// slot id never hashes like its prior generation. Exactness never depends on
// the hash: chains resolve by full NetRef equality.
fn usz seed_watcher_bucket(NetRef port, usz bucket_count) @private
{
	if (!bucket_count) return 0;
	ulong h = (ulong)port.id + port.generation;
	h ^= h >> 33;
	h *= 16777619;
	h ^= h >> 29;
	h *= 16777619;
	h ^= h >> 32;
	return (usz)(h % (ulong)bucket_count);
}

// Chain one waiter index into one bucket family. Guards short backing and
// zero capacity so rebuild stays total over any retained shape.
fn void seed_watcher_chain(usz[] buckets, usz[] next, NetRef key, usz waiter_index) @private
{
	usz cap = (usz)buckets.len;
	if (!cap || waiter_index >= (usz)next.len) return;
	usz b = seed_watcher_bucket(key, cap);
	next[(sz)waiter_index] = buckets[(sz)b];
	buckets[(sz)b] = waiter_index + 1;
}

// Allocation-free index rebuild over the live waiter prefix, all three key
// families (node, incoming, dependency).
fn void seed_rebuild_watcher_index(DeltaWorkSeed* self) @private
{
	if (!self) return;
	if (self.node_buckets.len) foreach (&head : self.node_buckets) *head = 0;
	if (self.incoming_buckets.len) foreach (&head : self.incoming_buckets) *head = 0;
	if (self.dependency_buckets.len) foreach (&head : self.dependency_buckets) *head = 0;
	for (usz i = 0; i < self.waiter_count; i++)
	{
		DeltaWorkWaiter* waiter = &self.waiters[(sz)i];
		seed_watcher_chain(self.node_buckets, self.node_next, waiter.node, i);
		seed_watcher_chain(self.incoming_buckets, self.incoming_next, waiter.incoming, i);
		seed_watcher_chain(self.dependency_buckets, self.dependency_next, waiter.dependency, i);
	}
}


// Fill the waiter records for one descriptor set into an already admitted
// backing. Dedup identity is (descriptor index, dependency NetRef, dependency
// version); same-descriptor duplicate edges admit once. Pure write over
// admitted memory; a caller capacity-contract violation is reported.
fn bool seed_fill_waiters(DeltaWorkWaiter[] waiters, usz* waiter_count, DeltaWorkDescriptor[] descriptors,
	usz count, DeltaWorkDependency[] dependencies, DeltaMutationJournal* journal,
	DeltaReductionConfig* config) @private
{
	usz filled = 0;
	for (usz i = 0; i < count; i++)
	{
		DeltaWorkDescriptor* descriptor = &descriptors[(sz)i];
		if (descriptor.disposition != WORK_BLOCKED) continue;
		usz run_start = filled;
		for (usz k = 0; k < descriptor.dependencies_count; k++)
		{
			DeltaWorkDependency* edge = &dependencies[(sz)(descriptor.dependencies_start + k)];
			bool duplicate = false;
			for (usz w = run_start; w < filled; w++)
			{
				if (waiters[(sz)w].dependency == edge.port
					&& waiters[(sz)w].dependency_version == edge.version)
				{
					duplicate = true;
					break;
				}
			}
			if (duplicate) continue;
			// Backing is admitted to the exact edge bound, so this can only
			// trip on a caller contract violation; report it instead of
			// silently dropping a dependency obligation.
			if (filled >= (usz)waiters.len) return false;
			waiters[(sz)filled++] = {
				.descriptor_index = i,
				.dependency_index = descriptor.dependencies_start + k,
				.node = descriptor.node,
				.incoming = descriptor.incoming,
				.node_version = descriptor.node_version,
				.port_version = descriptor.port_version,
				.dependency = edge.port,
				.dependency_version = edge.version,
				.epoch = journal.epoch,
				.phase_version = config.phase_version,
				.metadata_version = config.metadata_version,
				.phase_two = false,
			};
		}
	}
	*waiter_count = filled;
	return true;
}

// GP-D04: admit one waiter per WORK_BLOCKED (descriptor, dependency) edge.
// Reads only the stamped scratch descriptors/dependencies and writes only the
// waiter array, so a waiter failure cannot corrupt descriptor state. Dedup
// identity is (descriptor index, dependency NetRef, dependency version);
// same-descriptor duplicate edges admit once. phase_two is always false: the
// seed path carries no phase source. Waiters never wake (no D05) and never
// revalidate readiness (no D07); sweep_waiters only removes dead entries.
fn bool seed_register_waiters(DeltaWorkSeedScratch* s, DeltaMutationJournal* journal, DeltaReductionConfig* config) @private
{
	usz edges = 0;
	for (usz i = 0; i < s.count; i++)
	{
		DeltaWorkDescriptor* descriptor = &s.descriptors[(sz)i];
		if (descriptor.disposition != WORK_BLOCKED) continue;
		usz next;
		if (!replicator_footprint_add(edges, descriptor.dependencies_count, &next))
		{
			s.failure = DELTA_REDUCTION_METADATA_LIMIT;
			return false;
		}
		edges = next;
	}
	if (!edges) return true;
	if (edges > (usz)sz::max / (usz)DeltaWorkWaiter::size)
	{
		s.failure = DELTA_REDUCTION_METADATA_LIMIT;
		return false;
	}
	usz add;
	if (!replicator_footprint_multiply(edges, (usz)DeltaWorkWaiter::size, &add))
	{
		s.failure = DELTA_REDUCTION_METADATA_LIMIT;
		return false;
	}
	if (!seed_admit_growth(s, add)) return false;
	DeltaWorkWaiter[]? pending = alloc::new_array_try(s.allocator, DeltaWorkWaiter, (sz)edges);
	if (catch pending)
	{
		if (s.release) s.release(add, s.context);
		s.failure = DELTA_REDUCTION_ALLOCATION_FAILED;
		return false;
	}
	s.waiters = pending;
	s.waiter_count = 0;
	s.bytes += add;
	usz filled = 0;
	seed_fill_waiters(pending, &filled, s.descriptors, s.count, s.dependencies, journal, config);
	s.waiter_count = filled;
	// The backing was sized to the exact edge count above, so the fill cannot
	// have truncated; the bool exists for the steady-state refresh contract.
	// Watcher indexes sized from the waiter backing capacity: three bucket
	// families (node, incoming, dependency) plus three intrusive next chains.
	// The combined six-array total is admitted once before any allocation; any
	// failure releases that single admission and leaves s.bytes unchanged.
	if (!s.waiter_count) return true;
	usz cap = (usz)s.waiters.len;
	if (!cap || cap > (usz)sz::max / (usz)usz::size)
	{
		s.failure = DELTA_REDUCTION_METADATA_LIMIT;
		return false;
	}
	usz per_array = 0;
	usz index_bytes = 0;
	usz part = 0;
	if (!replicator_footprint_multiply(cap, (usz)usz::size, &per_array)
		|| !replicator_footprint_multiply(per_array, 6, &index_bytes))
	{
		s.failure = DELTA_REDUCTION_METADATA_LIMIT;
		return false;
	}
	if (!seed_admit_growth(s, index_bytes)) return false;
	usz[]? node_heads = alloc::new_array_try(s.allocator, usz, (sz)cap);
	if (catch node_heads) { if (s.release) s.release(index_bytes, s.context); s.failure = DELTA_REDUCTION_ALLOCATION_FAILED; return false; }
	usz[] node_buckets_new = node_heads;
	usz[]? node_links = alloc::new_array_try(s.allocator, usz, (sz)cap);
	if (catch node_links)
	{
		alloc::free(s.allocator, node_buckets_new);
		if (s.release) s.release(index_bytes, s.context);
		s.failure = DELTA_REDUCTION_ALLOCATION_FAILED;
		return false;
	}
	usz[] node_next_new = node_links;
	usz[]? incoming_heads = alloc::new_array_try(s.allocator, usz, (sz)cap);
	if (catch incoming_heads)
	{
		alloc::free(s.allocator, node_buckets_new);
		alloc::free(s.allocator, node_next_new);
		if (s.release) s.release(index_bytes, s.context);
		s.failure = DELTA_REDUCTION_ALLOCATION_FAILED;
		return false;
	}
	usz[] incoming_buckets_new = incoming_heads;
	usz[]? incoming_links = alloc::new_array_try(s.allocator, usz, (sz)cap);
	if (catch incoming_links)
	{
		alloc::free(s.allocator, node_buckets_new);
		alloc::free(s.allocator, node_next_new);
		alloc::free(s.allocator, incoming_buckets_new);
		if (s.release) s.release(index_bytes, s.context);
		s.failure = DELTA_REDUCTION_ALLOCATION_FAILED;
		return false;
	}
	usz[] incoming_next_new = incoming_links;
	usz[]? dependency_heads = alloc::new_array_try(s.allocator, usz, (sz)cap);
	if (catch dependency_heads)
	{
		alloc::free(s.allocator, node_buckets_new);
		alloc::free(s.allocator, node_next_new);
		alloc::free(s.allocator, incoming_buckets_new);
		alloc::free(s.allocator, incoming_next_new);
		if (s.release) s.release(index_bytes, s.context);
		s.failure = DELTA_REDUCTION_ALLOCATION_FAILED;
		return false;
	}
	usz[] dependency_buckets_new = dependency_heads;
	usz[]? dependency_links = alloc::new_array_try(s.allocator, usz, (sz)cap);
	if (catch dependency_links)
	{
		alloc::free(s.allocator, node_buckets_new);
		alloc::free(s.allocator, node_next_new);
		alloc::free(s.allocator, incoming_buckets_new);
		alloc::free(s.allocator, incoming_next_new);
		alloc::free(s.allocator, dependency_buckets_new);
		if (s.release) s.release(index_bytes, s.context);
		s.failure = DELTA_REDUCTION_ALLOCATION_FAILED;
		return false;
	}
	usz[] dependency_next_new = dependency_links;
	s.node_buckets = node_buckets_new;
	s.node_next = node_next_new;
	s.incoming_buckets = incoming_buckets_new;
	s.incoming_next = incoming_next_new;
	s.dependency_buckets = dependency_buckets_new;
	s.dependency_next = dependency_next_new;
	if (!replicator_footprint_add(s.bytes, index_bytes, &part))
	{
		alloc::free(s.allocator, s.node_buckets);
		alloc::free(s.allocator, s.node_next);
		alloc::free(s.allocator, s.incoming_buckets);
		alloc::free(s.allocator, s.incoming_next);
		alloc::free(s.allocator, s.dependency_buckets);
		alloc::free(s.allocator, s.dependency_next);
		s.node_buckets = {};
		s.node_next = {};
		s.incoming_buckets = {};
		s.incoming_next = {};
		s.dependency_buckets = {};
		s.dependency_next = {};
		if (s.release) s.release(index_bytes, s.context);
		s.failure = DELTA_REDUCTION_METADATA_LIMIT;
		return false;
	}
	s.bytes = part;
	foreach (&head : s.node_buckets) *head = 0;
	foreach (&head : s.incoming_buckets) *head = 0;
	foreach (&head : s.dependency_buckets) *head = 0;
	for (usz i = 0; i < s.waiter_count; i++)
	{
		DeltaWorkWaiter* built = &s.waiters[(sz)i];
		seed_watcher_chain(s.node_buckets, s.node_next, built.node, i);
		seed_watcher_chain(s.incoming_buckets, s.incoming_next, built.incoming, i);
		seed_watcher_chain(s.dependency_buckets, s.dependency_next, built.dependency, i);
	}
	return true;
}
// Queue growth follows the workspace replacement contract: reserve the full
// new backing while the old backing is live, then refund the old only after
// allocation/copy succeeds. The graph is re-measured at this stable callback
// boundary so a stale quota cannot admit uncharged queue bytes.
fn bool seed_grow_wakes(DeltaWorkSeed* self, usz capacity) @private
{
	usz have = (usz)self.wakes.len;
	if (capacity <= have) return true;
	if (capacity > (usz)sz::max / (usz)DeltaWorkWake::size)
	{
		self.failure = DELTA_REDUCTION_METADATA_LIMIT;
		return false;
	}
	usz add = capacity * (usz)DeltaWorkWake::size;
	usz old_bytes = have * (usz)DeltaWorkWake::size;
	usz graph_bytes = 0;
	if (!replicator_net_owned_bytes(self.authority.net, &graph_bytes)
		|| graph_bytes > self.metadata_limit
		|| self.retained_bytes < old_bytes
		|| graph_bytes > self.metadata_limit - self.retained_bytes + old_bytes
		|| add > self.metadata_limit - graph_bytes - self.retained_bytes + old_bytes)
	{
		self.failure = DELTA_REDUCTION_METADATA_LIMIT;
		return false;
	}
	// The reserve callback is the only admission authority. A refused reserve
	// leaves both queue contents and old credit untouched.
	if (self.reserve_workspace && !self.reserve_workspace(add, self.workspace_context))
	{
		self.failure = DELTA_REDUCTION_METADATA_LIMIT;
		return false;
	}
	DeltaWorkWake[]? pending = alloc::new_array_try(self.allocator, DeltaWorkWake, (sz)capacity);
	if (catch pending)
	{
		if (self.release_workspace) self.release_workspace(add, self.workspace_context);
		self.failure = DELTA_REDUCTION_ALLOCATION_FAILED;
		return false;
	}
	DeltaWorkWake[] grown = pending;
	for (usz i = 0; i < self.wake_count; i++) grown[(sz)i] = self.wakes[(sz)i];
	if (have) alloc::free(self.allocator, self.wakes);
	self.wakes = grown;
	if (self.release_workspace && old_bytes) self.release_workspace(old_bytes, self.workspace_context);
	self.retained_bytes = self.retained_bytes - old_bytes + add;
	self.wake_bytes = add;
	return true;
}

fn bool seed_wake_authorized(DeltaWorkSeed* self, DeltaWorkToken token) @private
{
	if (!self || !self.allocator || !self.journal
		|| !token.execution || token.execution != self.issued.execution
		|| !self.authority.resolve(token)
		|| self.journal.active || self.journal.draining || self.journal.pending_count
		|| self.journal.cancelled)
	{ return false; }
	return true;
}

fn bool seed_wake_current(DeltaWorkSeed* self, DeltaWorkWake* wake) @private
{
	if (!wake || !seed_wake_authorized(self, wake.execution_token)
		|| wake.phase_version != self.phase_version
		|| wake.metadata_version != self.metadata_version
		|| wake.descriptor_index >= self.count
		|| wake.dependency_index >= self.dependency_count)
	{ return false; }
	if (self.execution
		&& (self.execution.runtime.phase_version != self.phase_version
			|| self.execution.metadata.types.epoch != self.metadata_version))
	{ return false; }
	DeltaWorkDescriptor* descriptor = &self.descriptors[(sz)wake.descriptor_index];
	DeltaWorkDependency* dependency = &self.dependencies[(sz)wake.dependency_index];
	if (descriptor.execution_token.execution != self.issued.execution
		|| descriptor.disposition != WORK_BLOCKED
		|| descriptor.node != wake.node
		|| descriptor.incoming != wake.incoming
		|| descriptor.node_version != wake.node_version
		|| descriptor.port_version != wake.port_version
		|| dependency.port != wake.dependency
		|| descriptor.priority != wake.priority
		|| descriptor.occurrence_order != wake.occurrence_order
		|| descriptor.source_order != wake.source_order
		|| descriptor.demand_index != wake.demand_index)
	{ return false; }
	if (!self.authority.net.nodes.contains_ref(wake.node)
		|| !self.authority.net.ports.contains_ref(wake.incoming)
		|| !self.authority.net.ports.contains_ref(wake.dependency))
	{ return false; }
	ulong node_version = 0;
	ulong port_version = 0;
	ulong dependency_version = 0;
	if (!self.journal.stamp(MUTATION_NODE, wake.node, &node_version)
		|| !self.journal.stamp(MUTATION_PORT, wake.incoming, &port_version)
		|| !self.journal.stamp(MUTATION_PORT, wake.dependency, &dependency_version)
		|| node_version != wake.node_version
		|| port_version != wake.port_version
		|| dependency_version != wake.dependency_version
		|| wake.mutation_version != dependency_version)
	{ return false; }
	// GP-D07 in-place rewire guard at the consumption boundary: the wake's
	// dependency edge is a boundary port of the prepared plan. Require its
	// live wire connectivity to be intact: the port must still name a live
	// wire whose endpoints still include the port itself. A disconnect or
	// wire retirement since admission leaves wire_id INVALID or dangling,
	// so the wake no longer names the prepared demand edge and is pruned.
	// (A rewire to a different live wire always bumps the port's journal
	// stamp via mutation_should_emit, which the stamp comparison above
	// already rejects; this explicit connectivity check makes the stale
	// verdict exact at the consumption boundary.)
	NetRef live_wire = self.authority.net.ports.get_ref(wake.dependency).wire_id;
	if (live_wire == INVALID_NET_REF
		|| !self.authority.net.wires.contains_ref(live_wire)
		|| (self.authority.net.wires.get_ref(live_wire).a != wake.dependency
			&& self.authority.net.wires.get_ref(live_wire).b != wake.dependency))
	{ return false; }
	return true;
}

// Drop stale notifications before any caller can observe a work record.
fn bool seed_prune_wakes(DeltaWorkSeed* self)
{
	usz kept = 0;
	for (usz i = 0; i < self.wake_count; i++)
	{
		DeltaWorkWake* wake = &self.wakes[(sz)i];
		if (!seed_wake_current(self, wake)) continue;
		if (kept != i) self.wakes[(sz)kept] = *wake;
		kept++;
	}
	self.wake_count = kept;
	return true;
}
// GP-D07 exact affected-preparation capture. Snapshot the complete reuse
// dependencies of one descriptor from the live net: owner node, incoming
// and principal ports with wires and journal stamps, practical boundary
// (auxiliary) ports with wires and stamps, type/handler identity, and the
// publisher versions. Reads only; mutates nothing.
fn bool DeltaWorkSeed.capture_preparation(&self, DeltaWorkToken token, usz descriptor_index, DeltaPreparationFootprint* out)
{
	if (!out || descriptor_index >= self.count) return false;
	if (!self.valid(token)) return false;
	Net* net = self.authority.net;
	DeltaWorkDescriptor* descriptor = &self.descriptors[(sz)descriptor_index];
	NetRef node_ref = descriptor.node;
	NetRef incoming_ref = descriptor.incoming;
	if (!net.nodes.contains_ref(node_ref) || !net.ports.contains_ref(incoming_ref)) return false;
	DeltaPreparationFootprint fp = {};
	fp.node = node_ref;
	fp.incoming = incoming_ref;
	ulong node_version = 0;
	ulong incoming_version = 0;
	// Journal stamp fails for slots admitted after journal init (no entry):
	// fall back to entry-version 0, which validate compares identically.
	// A later touch/retirement publishes a nonzero epoch and mismatches.
	(void)self.journal.stamp(MUTATION_NODE, node_ref, &node_version);
	(void)self.journal.stamp(MUTATION_PORT, incoming_ref, &incoming_version);
	fp.node_version = node_version;
	fp.incoming_port_version = incoming_version;
	fp.incoming_wire = net.ports.get_ref(incoming_ref).wire_id;
	Node* node = net.nodes.get_ref(node_ref);
	NetRef principal_ref = delta_serial_principal(node);
	if (principal_ref != INVALID_NET_REF && net.ports.contains_ref(principal_ref))
	{
		ulong principal_version = 0;
		(void)self.journal.stamp(MUTATION_PORT, principal_ref, &principal_version);
		fp.principal = principal_ref;
		fp.principal_wire = net.ports.get_ref(principal_ref).wire_id;
		fp.principal_port_version = principal_version;
	}
	else
	{
		fp.principal = INVALID_NET_REF;
		fp.principal_wire = INVALID_NET_REF;
		fp.principal_port_version = 0;
	}
	fp.boundary_ports_count = 0;
	if (is_practical_agent_type(node.type))
	{
		PracticalAgent* practical = &node.agent.practical;
		fp.type_id = practical.type_id;
		fp.semantic_id = practical.semantic_id;
		fp.handler_version = practical.effect_epoch;
		usz auxiliaries = (usz)practical.auxiliaries.len;
		for (usz i = 0; i < auxiliaries && i < 4; i++)
		{
			NetRef aux = practical.auxiliaries[(sz)i];
			if (!net.ports.contains_ref(aux)) return false;
			ulong aux_version = 0;
			(void)self.journal.stamp(MUTATION_PORT, aux, &aux_version);
			fp.boundary_ports[i] = aux;
			fp.boundary_wires[i] = net.ports.get_ref(aux).wire_id;
			fp.boundary_port_versions[i] = aux_version;
			fp.boundary_ports_count++;
		}
	}
	fp.phase_version = self.phase_version;
	fp.metadata_version = self.metadata_version;
	fp.valid = true;
	*out = fp;
	return true;
}

// GP-D07 exact affected-preparation validation. Returns true only when every
// captured dependency still holds: publisher versions, node/incoming liveness
// and stamps, principal and boundary wire connectivity (an in-place rewire
// changing wire_id fails even with generations preserved), and practical
// type/handler identity.
fn bool DeltaWorkSeed.validate_preparation(&self, DeltaWorkToken token, DeltaPreparationFootprint* footprint)
{
	if (!footprint || !footprint.valid) return false;
	Net* net = self.authority.resolve(token);
	if (!net) return false;
	if (self.journal.net != net) return false;
	if (footprint.phase_version != self.phase_version) return false;
	if (footprint.metadata_version != self.metadata_version) return false;
	if (!net.nodes.contains_ref(footprint.node)) return false;
	if (!net.ports.contains_ref(footprint.incoming)) return false;
	if (footprint.node.generation != net.nodes.generation_ref(footprint.node.id).generation) return false;
	if (footprint.incoming.generation != net.ports.generation_ref(footprint.incoming.id).generation) return false;
	ulong node_version = 0;
	ulong incoming_version = 0;
	if (!self.journal.stamp(MUTATION_NODE, footprint.node, &node_version)) return false;
	if (!self.journal.stamp(MUTATION_PORT, footprint.incoming, &incoming_version)) return false;
	if (node_version != footprint.node_version) return false;
	if (incoming_version != footprint.incoming_port_version) return false;
	if (net.ports.get_ref(footprint.incoming).wire_id != footprint.incoming_wire) return false;
	if (footprint.principal != INVALID_NET_REF)
	{
		if (!net.ports.contains_ref(footprint.principal)) return false;
		if (footprint.principal.generation != net.ports.generation_ref(footprint.principal.id).generation) return false;
		ulong principal_version = 0;
		if (!self.journal.stamp(MUTATION_PORT, footprint.principal, &principal_version)) return false;
		if (principal_version != footprint.principal_port_version) return false;
		if (net.ports.get_ref(footprint.principal).wire_id != footprint.principal_wire) return false;
	}
	for (usz i = 0; i < footprint.boundary_ports_count; i++)
	{
		if (i >= 4) return false;
		NetRef boundary = footprint.boundary_ports[i];
		if (!net.ports.contains_ref(boundary)) return false;
		if (boundary.generation != net.ports.generation_ref(boundary.id).generation) return false;
		if (net.ports.get_ref(boundary).wire_id != footprint.boundary_wires[i]) return false;
		ulong boundary_version = 0;
		if (!self.journal.stamp(MUTATION_PORT, boundary, &boundary_version)) return false;
		if (boundary_version != footprint.boundary_port_versions[i]) return false;
	}
	Node* node = net.nodes.get_ref(footprint.node);
	if (is_practical_agent_type(node.type))
	{
		if (node.agent.practical.type_id != footprint.type_id) return false;
		if (node.agent.practical.semantic_id != footprint.semantic_id) return false;
		if (node.agent.practical.effect_epoch != footprint.handler_version) return false;
	}
	return true;
}

// GP-D07 explicit preparation invalidation. Marks a captured footprint so
// future validate_preparation calls refuse it.
fn void DeltaWorkSeed.invalidate_preparation(&self, DeltaPreparationFootprint* footprint)
{
	if (!footprint || !footprint.valid) return;
	footprint.valid = false;
	// GP-D09: an explicit preparation invalidation.
	self.invalidation_count++;
}
// GP-D08 isolated reference discovery. Runs the seed traversal into a
// scratch seed without touching maintained state: same demanded-root walk,
// same classification, no commits, no waiter registration. Caps and
// admission mirror DeltaWorkSeed.init; the caller frees with
// seed_oracle_free, which refunds every reserved workspace byte.
fn bool seed_oracle_discover(Net* net, NetRef root, DeltaReductionConfig* config, Allocator allocator, DeltaWorkSeedScratch* s) @private
{
	usz ports_hw = (usz)net.ports.next_id;
	usz nodes_hw = (usz)net.nodes.next_id;
	if (ports_hw > (usz)sz::max || nodes_hw > (usz)sz::max) return false;
	usz desc_cap;
	usz stack_cap;
	usz seen_ports = ports_hw;
	usz seen_nodes = nodes_hw;
	if (!replicator_footprint_add(ports_hw, 1, &desc_cap)
		|| !replicator_footprint_multiply(ports_hw, 2, &stack_cap)
		|| !replicator_footprint_add(stack_cap, 8, &stack_cap)
		|| desc_cap > (usz)sz::max || stack_cap > (usz)sz::max)
	{
		return false;
	}
	*s = {
		.allocator = allocator,
		.reserve = config.reserve_workspace,
		.release = config.release_workspace,
		.context = config.workspace_context,
		.failure = DELTA_REDUCTION_DONE,
	};
	usz total = 0;
	usz component;
	if (!replicator_footprint_multiply(desc_cap, (usz)DeltaWorkDescriptor::size, &component)
		|| !replicator_footprint_add(total, component, &total)
		|| !replicator_footprint_multiply(ports_hw, (usz)DeltaWorkDependency::size, &component)
		|| !replicator_footprint_add(total, component, &total)
		|| !replicator_footprint_multiply(stack_cap, (usz)DeltaWorkSeedVisit::size, &component)
		|| !replicator_footprint_add(total, component, &total)
		|| !replicator_footprint_multiply(seen_ports, (usz)uint::size, &component)
		|| !replicator_footprint_add(total, component, &total)
		|| !replicator_footprint_multiply(seen_nodes, (usz)uint::size, &component)
		|| !replicator_footprint_add(total, component, &total))
	{
		return false;
	}
	usz owned;
	if (!replicator_net_owned_bytes(net, &owned)
		|| !replicator_footprint_add(owned, total, &owned)
		|| owned > config.max_metadata_bytes)
	{
		return false;
	}
	s.graph_bytes = owned - total;
	s.metadata_limit = config.max_metadata_bytes;
	if (total && !config.reserve_workspace(total, config.workspace_context)) return false;
	s.bytes = total;
	bool admitted = false;
	defer if (!admitted)
	{
		if (s.descriptors.len) alloc::free(allocator, s.descriptors);
		if (s.dependencies.len) alloc::free(allocator, s.dependencies);
		if (s.stack.len) alloc::free(allocator, s.stack);
		if (s.ports_seen.len) alloc::free(allocator, s.ports_seen);
		if (s.nodes_seen.len) alloc::free(allocator, s.nodes_seen);
		if (s.bytes) config.release_workspace(s.bytes, config.workspace_context);
	}
	if (desc_cap)
	{
		DeltaWorkDescriptor[]? pending = alloc::new_array_try(allocator, DeltaWorkDescriptor, (sz)desc_cap);
		if (catch pending) return false;
		s.descriptors = pending;
	}
	if (ports_hw)
	{
		DeltaWorkDependency[]? pending = alloc::new_array_try(allocator, DeltaWorkDependency, (sz)ports_hw);
		if (catch pending) return false;
		s.dependencies = pending;
	}
	DeltaWorkSeedVisit[]? pending_stack = alloc::new_array_try(allocator, DeltaWorkSeedVisit, (sz)stack_cap);
	if (catch pending_stack) return false;
	s.stack = pending_stack;
	if (seen_ports)
	{
		uint[]? pending = alloc::new_array_try(allocator, uint, (sz)seen_ports);
		if (catch pending) return false;
		s.ports_seen = pending;
		foreach (&seen : s.ports_seen) *seen = 0;
	}
	if (seen_nodes)
	{
		uint[]? pending = alloc::new_array_try(allocator, uint, (sz)seen_nodes);
		if (catch pending) return false;
		s.nodes_seen = pending;
		foreach (&seen : s.nodes_seen) *seen = 0;
	}
	if (!delta_work_seed_traverse(net, root, config, s, INVALID_NET_REF)) return false;
	admitted = true;
	return true;
}

// GP-D08 oracle teardown. Frees every scratch array (including any grown by
// traversal) and refunds the full reserved workspace credit.
fn void seed_oracle_free(DeltaWorkSeedScratch* s) @private
{
	if (!s || !s.allocator) return;
	Allocator allocator = s.allocator;
	if (s.descriptors.len) alloc::free(allocator, s.descriptors);
	if (s.dependencies.len) alloc::free(allocator, s.dependencies);
	if (s.waiters.len) alloc::free(allocator, s.waiters);
	if (s.node_buckets.len) alloc::free(allocator, s.node_buckets);
	if (s.node_next.len) alloc::free(allocator, s.node_next);
	if (s.incoming_buckets.len) alloc::free(allocator, s.incoming_buckets);
	if (s.incoming_next.len) alloc::free(allocator, s.incoming_next);
	if (s.dependency_buckets.len) alloc::free(allocator, s.dependency_buckets);
	if (s.dependency_next.len) alloc::free(allocator, s.dependency_next);
	if (s.stack.len) alloc::free(allocator, s.stack);
	if (s.ports_seen.len) alloc::free(allocator, s.ports_seen);
	if (s.nodes_seen.len) alloc::free(allocator, s.nodes_seen);
	if (s.release && s.bytes) s.release(s.bytes, s.context);
	*s = {};
}

// GP-D08 obligation identity: owner node, demanding port, and disposition.
// Generations ride inside the refs; stamps, versions, and queue order are
// incidental and never compared.
fn bool seed_oracle_same_obligation(DeltaWorkDescriptor* a, DeltaWorkDescriptor* b) @private
{
	return a.node == b.node && a.incoming == b.incoming && a.disposition == b.disposition;
}

// GP-D08 differential completeness oracle. Compares the maintained admissible
// obligations (live descriptors) against an isolated fresh reference
// discovery pass at this stable boundary. Set comparison only: incidental
// queue order never matters, so both directions scan by identity, not index.
// Returns false only when the oracle itself cannot run (bad token, unstable
// boundary, untrusted config, failed reference pass); then out reports
// ORACLE_CORRUPT_STATE. Otherwise returns true with the verdict in out:
// ORACLE_MATCH (complete), ORACLE_MISSED_WORK (a live reference obligation
// is absent from maintained state), ORACLE_SPURIOUS_WORK (maintained state
// holds an obligation fresh discovery does not), or ORACLE_MISMATCHED_KIND
// (same node and demanding port, different disposition). Dependency demand
// edges are compared as a port multiset the same way. Scratch memory from
// the isolated pass is fully freed with its workspace refunded before
// returning. Wakes need no separate comparison: each wake names a
// (descriptor, dependency) pair already covered by the descriptor and
// dependency set checks.
fn bool DeltaWorkSeed.verify_completeness(&self, DeltaWorkToken token, Net* net, NetRef root, DeltaReductionConfig* config, DeltaWorkOracleResult* out)
{
	if (out) *out = { .mismatch = ORACLE_CORRUPT_STATE, .missed_node = INVALID_NET_REF };
	if (!out || !net || !config) return false;
	// Identity only, never the epoch gate: the oracle exists to verify a
	// snapshot that later mutations may already have rendered stale, so
	// self.valid (which rejects epoch drift) must not refuse the run.
	Net* owned = self.authority.resolve(token);
	if (!owned || owned != net) return false;
	if (!self.allocator || !self.journal || self.journal.net != net) return false;
	// Stable boundary only: no batch may be active, draining, or pending.
	if (self.journal.active || self.journal.draining || self.journal.pending_count
		|| self.journal.cancelled) return false;
	if (!net.interfaces.contains_ref(root)) return false;
	// The reference pass must classify exactly like init: same nonmutating
	// trusted probe contract, same paired workspace admission.
	if (!config.leaf || config.leaf != config.trusted_leaf
		|| !config.prepare_leaf || config.prepare_leaf != config.trusted_prepare) return false;
	if ((!config.reserve_workspace) != (!config.release_workspace)) return false;
	DeltaWorkSeedScratch s = {};
	if (!seed_oracle_discover(net, root, config, self.allocator, &s)) return false;
	defer seed_oracle_free(&s);
	out.reference_count = s.count;
	out.maintained_count = self.count;
	// Missed work: every fresh reference obligation must exist in maintained
	// state. Multiset counting keeps duplicate per-occurrence obligations
	// exact without allocating a matched set.
	for (usz i = 0; i < s.count; i++)
	{
		usz need = 0;
		for (usz j = 0; j <= i; j++) if (seed_oracle_same_obligation(&s.descriptors[(sz)j], &s.descriptors[(sz)i])) need++;
		usz have = 0;
		for (usz k = 0; k < self.count; k++) if (seed_oracle_same_obligation(&self.descriptors[(sz)k], &s.descriptors[(sz)i])) have++;
		if (have < need)
		{
			out.mismatch = ORACLE_MISSED_WORK;
			out.missed_node = s.descriptors[(sz)i].node;
			out.complete = false;
			return true;
		}
	}
	// Spurious or kind-mismatched work: every maintained obligation must
	// exist in fresh discovery.
	for (usz i = 0; i < self.count; i++)
	{
		usz need = 0;
		for (usz j = 0; j <= i; j++) if (seed_oracle_same_obligation(&self.descriptors[(sz)j], &self.descriptors[(sz)i])) need++;
		usz have = 0;
		for (usz k = 0; k < s.count; k++) if (seed_oracle_same_obligation(&s.descriptors[(sz)k], &self.descriptors[(sz)i])) have++;
		if (have >= need) continue;
		DeltaWorkDescriptor* kept = &self.descriptors[(sz)i];
		out.missed_node = kept.node;
		out.complete = false;
		if (net.nodes.contains_ref(kept.node))
		{
			bool same_edge = false;
			for (usz k = 0; k < s.count; k++)
			{
				if (s.descriptors[(sz)k].node == kept.node && s.descriptors[(sz)k].incoming == kept.incoming) { same_edge = true; break; }
			}
			out.mismatch = same_edge ? ORACLE_MISMATCHED_KIND : ORACLE_SPURIOUS_WORK;
		}
		else
		{
			out.mismatch = ORACLE_SPURIOUS_WORK;
		}
		return true;
	}
	// Demand edges: the blocked-demand port multiset must match the same way.
	for (usz i = 0; i < s.dependency_count; i++)
	{
		usz need = 0;
		for (usz j = 0; j <= i; j++) if (s.dependencies[(sz)j].port == s.dependencies[(sz)i].port) need++;
		usz have = 0;
		for (usz k = 0; k < self.dependency_count; k++) if (self.dependencies[(sz)k].port == s.dependencies[(sz)i].port) have++;
		if (have < need)
		{
			out.mismatch = ORACLE_MISSED_WORK;
			out.missed_node = INVALID_NET_REF;
			for (usz d = 0; d < s.count; d++)
			{
				DeltaWorkDescriptor* owner = &s.descriptors[(sz)d];
				if (i >= owner.dependencies_start && i < owner.dependencies_start + owner.dependencies_count) { out.missed_node = owner.node; break; }
			}
			out.complete = false;
			return true;
		}
	}
	for (usz i = 0; i < self.dependency_count; i++)
	{
		usz need = 0;
		for (usz j = 0; j <= i; j++) if (self.dependencies[(sz)j].port == self.dependencies[(sz)i].port) need++;
		usz have = 0;
		for (usz k = 0; k < s.dependency_count; k++) if (s.dependencies[(sz)k].port == self.dependencies[(sz)i].port) have++;
		if (have < need)
		{
			out.mismatch = ORACLE_SPURIOUS_WORK;
			out.missed_node = INVALID_NET_REF;
			out.complete = false;
			return true;
		}
	}
	out.mismatch = ORACLE_MATCH;
	out.missed_node = INVALID_NET_REF;
	out.complete = true;
	return true;
}


// Shared per-waiter liveness/stamp guards: descriptor still WORK_BLOCKED and
// bound to the recorded node/incoming versions, all three refs live, journal
// stamps equal. False means stale: no wake for this waiter on this change.
fn bool seed_waiter_live(DeltaWorkSeed* self, DeltaWorkWaiter* waiter) @private
{
	if (waiter.phase_version != self.phase_version
		|| waiter.metadata_version != self.metadata_version
		|| waiter.descriptor_index >= self.count
		|| waiter.dependency_index >= self.dependency_count)
	{ return false; }
	DeltaWorkDescriptor* descriptor = &self.descriptors[(sz)waiter.descriptor_index];
	DeltaWorkDependency* edge = &self.dependencies[(sz)waiter.dependency_index];
	ulong incoming_version = 0;
	ulong node_version = 0;
	if (descriptor.disposition != WORK_BLOCKED
		|| descriptor.node != waiter.node
		|| descriptor.incoming != waiter.incoming
		|| descriptor.node_version != waiter.node_version
		|| descriptor.port_version != waiter.port_version
		|| edge.port != waiter.dependency
		|| !self.authority.net.nodes.contains_ref(waiter.node)
		|| !self.authority.net.ports.contains_ref(waiter.incoming)
		|| !self.authority.net.ports.contains_ref(waiter.dependency)
		|| !self.journal.stamp(MUTATION_NODE, waiter.node, &node_version)
		|| !self.journal.stamp(MUTATION_PORT, waiter.incoming, &incoming_version)
		|| node_version != waiter.node_version
		|| incoming_version != waiter.port_version)
	{ return false; }
	return true;
}

// Dependency-change admission: enqueue one wake per live waiter watching the
// published dependency port. Returns false only when wake-queue growth is
// refused; every guard rejection returns true (skip this waiter).
fn bool seed_note_dependency_waiter(DeltaWorkSeed* self, DeltaWorkWaiter* waiter, DeltaMutationChange* change) @private
{
	if (waiter.dependency != change.after || change.version <= waiter.dependency_version) return true;
	// A same-batch rewire of the descriptor boundary (incoming peer/node
	// version) invalidates this notification: the watched dependency no
	// longer belongs to the recorded demand edge, so no wake is admitted.
	if (!seed_waiter_live(self, waiter)) return true;
	bool duplicate = false;
	for (usz k = 0; k < self.wake_count; k++)
	{
		DeltaWorkWake* prior = &self.wakes[(sz)k];
		if (prior.descriptor_index == waiter.descriptor_index
			&& prior.dependency_index == waiter.dependency_index
			&& prior.incoming == waiter.incoming
			&& prior.port_version == waiter.port_version
			&& prior.dependency == waiter.dependency
			&& prior.mutation_version == change.version)
		{ duplicate = true; break; }
	}
	if (duplicate) return true;
	if (self.wake_count == (usz)self.wakes.len)
	{
		usz capacity = (usz)self.wakes.len * 2;
		if (!capacity) capacity = 4;
		if (capacity <= self.wake_count) capacity = self.wake_count + 1;
		if (!seed_grow_wakes(self, capacity)) return false;
	}
	self.wakes[(sz)self.wake_count++] = {
		.execution_token = self.issued,
		.descriptor_index = waiter.descriptor_index,
		.dependency_index = waiter.dependency_index,
		.node = waiter.node,
		.incoming = waiter.incoming,
		.dependency = waiter.dependency,
		.node_version = waiter.node_version,
		.port_version = waiter.port_version,
		.dependency_version = change.version,
		.phase_version = self.phase_version,
		.metadata_version = self.metadata_version,
		.mutation_version = change.version,
		.runnable = false,
		.coordinator_update = true,
		.priority = self.descriptors[(sz)waiter.descriptor_index].priority,
		.occurrence_order = self.descriptors[(sz)waiter.descriptor_index].occurrence_order,
		.source_order = self.descriptors[(sz)waiter.descriptor_index].source_order,
		.demand_index = self.descriptors[(sz)waiter.descriptor_index].demand_index,
	};
	// GP-D09: an affected update was enqueued (dedup skips above do not count).
	self.update_count++;
	return true;
}

alias DeltaWorkWaiterVisit = fn bool(DeltaWorkSeed*, DeltaWorkWaiter*, DeltaMutationChange*);

// Scan one bucket chain with exact key equality; invoke the per-waiter
// callback for matching entries. False only when the callback refuses.
// key_kind selects the compared waiter field: 0 = node, 1 = incoming,
// 2 = dependency.
fn bool seed_scan_watcher_chain(DeltaWorkSeed* self, usz[] buckets, usz[] next, NetRef key, uint key_kind, DeltaMutationChange* change, DeltaWorkWaiterVisit visit) @private
{
	if (!buckets.len || !next.len) return true;
	usz b = seed_watcher_bucket(key, (usz)buckets.len);
	usz link = buckets[(sz)b];
	while (link)
	{
		usz i = link - 1;
		if (i >= self.waiter_count || i >= (usz)next.len) break;
		link = next[(sz)i];
		DeltaWorkWaiter* waiter = &self.waiters[(sz)i];
		if (key_kind == 0 && waiter.node != key) continue;
		if (key_kind == 1 && waiter.incoming != key) continue;
		if (key_kind != 0 && key_kind != 1 && waiter.dependency != key) continue;
		if (!visit(self, waiter, change)) return false;
	}
	return true;
}

fn bool DeltaWorkSeed.note_mutation(&self, DeltaMutationChange* change)
{
	if (!self || !change || !self.allocator || !self.journal || !change.successful) return true;
	// Live publisher drift invalidates every waiter at this boundary, mirroring
	// seed_wake_current: no wake is admitted while execution has advanced.
	if (self.execution
		&& (self.execution.runtime.phase_version != self.phase_version
			|| self.execution.metadata.types.epoch != self.metadata_version))
	{ return true; }
	// Retirement/invalidation key: a retired or replaced ref publishes
	// INVALID (or a new generation) in after while before names the exact
	// watched ref that died. Invalidation consults before; wake admission
	// consults after. Mutations with both ends INVALID name nothing.
	bool has_before = change.before != INVALID_NET_REF;
	bool has_after = change.after != INVALID_NET_REF;
	if (!has_before && !has_after) return true;
	// Invalidation pass: drop only provably-stale waiters touching the
	// before key in the family matching the mutation kind. Stale means the
	// shared seed_waiter_live guards fail, so a live waiter whose ref was
	// reused by an unrelated publication survives. Compaction is
	// allocation-free with an index rebuild only when something is removed.
	// This runs before any wake admission and never enqueues.
	if (has_before)
	{
		if (change.kind == MUTATION_NODE)
		{
			usz kept = 0;
			bool removed_any = false;
			bool indexed = self.node_buckets.len && self.node_next.len;
			for (usz i = 0; i < self.waiter_count; i++)
			{
				DeltaWorkWaiter* waiter = &self.waiters[(sz)i];
				if (indexed && waiter.node != change.before)
				{
					if (kept != i) self.waiters[(sz)kept] = *waiter;
					kept++;
					continue;
				}
				if (!seed_waiter_live(self, waiter)) { removed_any = true; continue; }
				if (kept != i) self.waiters[(sz)kept] = *waiter;
				kept++;
			}
			// GP-D09: count exactly the stale entries dropped here.
			self.invalidation_count += self.waiter_count - kept;
			self.waiter_count = kept;
			if (removed_any) seed_rebuild_watcher_index(self);
		}
		else if (change.kind == MUTATION_PORT)
		{
			// Split invalidation: a valid same-ref dependency publication
			// must not consume its own waiter. An incoming-keyed waiter is
			// dropped only when the incoming/node edge is stale; a
			// dependency-keyed waiter is dropped only when the dependency
			// itself is retired/replaced (no valid after, or after names a
			// different generation/id), never for a same-ref version bump
			// that the after-key scan below must turn into a wake.
			usz kept = 0;
			bool removed_any = false;
			bool indexed = self.incoming_buckets.len && self.incoming_next.len
				&& self.dependency_buckets.len && self.dependency_next.len;
			bool dependency_replaced = !has_after || change.after != change.before;
			for (usz i = 0; i < self.waiter_count; i++)
			{
				DeltaWorkWaiter* waiter = &self.waiters[(sz)i];
				bool incoming_hit = waiter.incoming == change.before;
				bool dependency_hit = waiter.dependency == change.before;
				if (indexed && !incoming_hit && !dependency_hit)
				{
					if (kept != i) self.waiters[(sz)kept] = *waiter;
					kept++;
					continue;
				}
				if (incoming_hit && !seed_waiter_live(self, waiter)) { removed_any = true; continue; }
				if (dependency_hit && dependency_replaced && !seed_waiter_live(self, waiter)) { removed_any = true; continue; }
				if (kept != i) self.waiters[(sz)kept] = *waiter;
				kept++;
			}
			// GP-D09: count exactly the stale entries dropped here.
			self.invalidation_count += self.waiter_count - kept;
			self.waiter_count = kept;
			if (removed_any) seed_rebuild_watcher_index(self);
		}
	}
	// Refusal/retry transaction: waiter-count shrinking above happens only
	// for provably-stale entries whose journal stamps already moved past the
	// recorded versions, so a refused journal delivery that retries the same
	// change re-derives the same stale verdict and loses nothing the retry
	// still needs. Live waiters are never removed here; only wake-queue
	// growth below can refuse (return false), and it mutates no waiter state
	// before refusing. A retirement-only change (no valid after) stops here.
	if (!has_after) return true;
	if (change.kind == MUTATION_PORT)
	{
		if (!seed_scan_watcher_chain(self, self.dependency_buckets, self.dependency_next, change.after, 2, change, &seed_note_dependency_waiter)) return false;
		return true;
	}
	return true;
}


fn bool DeltaWorkSeed.wakes_registered(&self, DeltaWorkToken token, usz* out)
{
	if (!out || !seed_wake_authorized((DeltaWorkSeed*)self, token)) return false;
	seed_prune_wakes((DeltaWorkSeed*)self);
	*out = self.wake_count;
	return true;
}

fn bool DeltaWorkSeed.wake(&self, DeltaWorkToken token, usz index, DeltaWorkWake* out)
{
	if (!out || !seed_wake_authorized((DeltaWorkSeed*)self, token)) return false;
	seed_prune_wakes((DeltaWorkSeed*)self);
	if (index >= self.wake_count) return false;
	*out = self.wakes[(sz)index];
	return true;
}

// Consume one update only after stale records have been removed. Consuming is
// coordinator-owned and cannot execute or mutate the graph.
fn bool DeltaWorkSeed.consume_wake(&self, DeltaWorkToken token, DeltaWorkWake* out)
{
	if (!out || !seed_wake_authorized((DeltaWorkSeed*)self, token)) return false;
	seed_prune_wakes((DeltaWorkSeed*)self);
	if (!self.wake_count) return false;
	*out = self.wakes[0];
	for (usz i = 1; i < self.wake_count; i++) self.wakes[(sz)(i - 1)] = self.wakes[(sz)i];
	self.wake_count--;
	return true;
}

fn bool DeltaWorkSeed.discard_wakes(&self, DeltaWorkToken token)
{
	if (!seed_wake_authorized((DeltaWorkSeed*)self, token)) return false;
	self.wake_count = 0;
	return true;
}

// Bounded traversal following delta_cpu_frontier demand semantics without
// commits. Returns false with s.failure set on the first error, after which
// the caller must run no further probe.
//
// `start_outgoing` selects the traversal origin. INVALID_NET_REF is the
// whole-graph seed: the root interface's demanded boundary is the origin, the
// root cut is honored, and the explicit endgame obligation is appended. Any
// other value traverses from exactly that demanded boundary (used by
// refresh_affected to re-derive one affected occurrence without rescanning
// the whole graph); the root cut never applies and no second endgame entry is
// appended, because the origin obligation already exists in the snapshot.
fn bool delta_work_seed_traverse(Net* net, NetRef root, DeltaReductionConfig* config, DeltaWorkSeedScratch* s,
	NetRef start_outgoing) @private
{
	NetRef target = INVALID_NET_REF;
	if (start_outgoing != INVALID_NET_REF)
	{
		if (!seed_push(s, start_outgoing)) return false;
	}
	else
	{
		NetRef root_port = net.interfaces.get_ref(root).port;
		if (!net.ports.contains_ref(root_port)) { s.failure = DELTA_REDUCTION_INVALID_NET; return false; }
		target = delta_serial_peer(net, root_port);
		if (!seed_push(s, root_port)) return false;
	}
	bool off_order = false;
	while (s.stacked)
	{
		NetRef outgoing = s.stack[--s.stacked].outgoing;
		// The cached source may have been retired; an absent generation drops
		// only that dependency, never its siblings.
		if (!net.ports.contains_ref(outgoing)) continue;
		NetRef incoming = delta_serial_peer(net, outgoing);
		usz slot = (usz)incoming.id;
		if (slot >= (usz)s.ports_seen.len) { s.failure = DELTA_REDUCTION_INVALID_NET; return false; }
		if (s.ports_seen[(sz)slot]) continue;
		s.ports_seen[(sz)slot] = 1;
		Port* port = net.ports.get_ref(incoming);
		if (port.node_id == INVALID_NET_REF) continue;
		NetRef reference = port.node_id;
		if ((usz)reference.id >= (usz)s.nodes_seen.len || !net.nodes.contains_ref(reference))
		{
			s.failure = DELTA_REDUCTION_INVALID_NET;
			return false;
		}
		Node* node = net.nodes.get_ref(reference);
		// Core wave candidates stop their branch. Only the populated
		// prefixes are read; borrowed pointers never escape this iteration.
		DeltaCpuJob candidate = {};
		if (delta_cpu_job(net, reference, node, config, &candidate))
		{
			// Seeding records candidates; disjoint-set admission belongs to
			// the scheduler. Shared-boundary conflicts must not erase work.
			if (!seed_emit_node_once(s, outgoing, incoming, reference, WORK_CORE_READY, off_order))
			{ return false; }
			off_order = true;
			continue;
		}
		bool practical = is_practical_agent_type(node.type)
			|| node.type == REPLICATOR && node.agent.replicator.observable;
		if (config.normalize_lambda && practical)
		{
			s.failure = DELTA_REDUCTION_RULE_ERROR;
			return false;
		}
		// Coordinator canonicalization. The pure predicates decide; the rule
		// itself never executes while seeding.
		if (!config.normalize_lambda && !practical)
		{
			DeltaSerialMergeMatch merge_guard;
			if (delta_serial_merge_match(net, reference, &merge_guard))
			{
				if (!seed_emit_node_priority(s, net, outgoing, incoming, reference, WORK_COORDINATOR_READY, off_order, PRIORITY_CANONICAL_MERGE, 0, true)) return false;
				off_order = true;
				continue;
			}
			usz erased = 0;
			if (delta_serial_decay_ready(net, reference, &erased))
			{
				if (!seed_emit_node_priority(s, net, outgoing, incoming, reference, WORK_COORDINATOR_READY, off_order, PRIORITY_CANONICAL_DECAY, 0, true)) return false;
				off_order = true;
				continue;
			}
			DeltaSerialPairMatch pair_guard;
			int endpoints = delta_serial_pair_match(net, reference, false, &pair_guard);
			if (endpoints < 0)
			{
				s.failure = DELTA_REDUCTION_INVALID_NET;
				return false;
			}
			if (endpoints > 0)
			{
				Node* other = net.nodes.get_ref(pair_guard.other);
				DeltaWorkPriority pair_priority = seed_pair_is_commutation(node, other)
					? PRIORITY_CORE_COMMUTATION : PRIORITY_CORE_PAIR;
				bool authorized = true;
				if (pair_priority == PRIORITY_CORE_COMMUTATION)
				{
					authorized = seed_commute_authorized(net, reference, pair_guard.other);
				}
				if (!authorized)
				{
					if (!seed_emit_node_priority(s, net, outgoing, incoming, reference, WORK_BLOCKED, off_order, PRIORITY_BLOCKED, 0, false)) return false;
					off_order = true;
					continue;
				}
				if (!seed_emit_node_priority(s, net, outgoing, incoming, reference, WORK_COORDINATOR_READY, off_order, pair_priority, 0, pair_priority != PRIORITY_CORE_COMMUTATION ? true : seed_commute_authorized(net, reference, pair_guard.other))) return false;
				off_order = true;
				continue;
			}
		}
		if (practical)
		{
			if (!config.leaf)
			{
				if (!seed_emit_practical_priority(s, net, outgoing, incoming, reference,
					s.dependency_count, 0, WORK_BLOCKED, off_order, PRIORITY_BLOCKED, 0)) return false;
				continue;
			}
			// Discovery is not the ordered execution point, even when this
			// occurrence is first in the local refreshed cone. Only the trusted
			// classifier may authorize a probe; otherwise retain ordered work
			// without issuing an effect or exposing a language error early.
			if (config.prepare_leaf
				&& !config.prepare_leaf(net, incoming, config.leaf_context))
			{
				if (!seed_emit_practical_priority(s, net, outgoing, incoming, reference,
					s.dependency_count, 0, WORK_ORDERED, off_order,
					PRIORITY_ORDERED_DEFERRED, 0)) return false;
				continue;
			}
			DeltaLeafResult leaf = config.leaf(net, incoming, false, config.leaf_context);
			if (leaf.status == DELTA_LEAF_ERROR)
			{
				s.failure = DELTA_REDUCTION_RULE_ERROR;
				return false;
			}
			if (leaf.status == DELTA_LEAF_REWRITE)
			{
				// Unadmitted READY candidate only: the commit call is never
				// issued and no borrowed preparation is retained.
				if (!seed_emit_practical_priority(s, net, outgoing, incoming, reference,
					s.dependency_count, 0, WORK_COORDINATOR_READY,
					off_order, PRIORITY_PRACTICAL_READY, 0)) return false;
				off_order = true;
				continue;
			}
			if (leaf.status == DELTA_LEAF_DONE)
			{
				if (!seed_emit_practical(s, net, outgoing, incoming, reference,
					s.dependency_count, 0, WORK_VALUE, off_order)) return false;
				continue;
			}
			if (leaf.status != DELTA_LEAF_BLOCKED)
			{
				s.failure = DELTA_REDUCTION_RULE_ERROR;
				return false;
			}
			NetRef[] demands = leaf.demand_ports;
			if (!demands.len && leaf.demand_port != INVALID_NET_REF) demands = (&leaf.demand_port)[:1];
			// A pending host request owns first-error/effect precedence even
			// when it cannot name another graph dependency.
			if (!demands.len)
			{
				if (!seed_emit_practical_priority(s, net, outgoing, incoming, reference,
					s.dependency_count, 0, WORK_BLOCKED, off_order, PRIORITY_BLOCKED, 0)) return false;
				continue;
			}
			if (!seed_emit_blocked(net, s, outgoing, incoming, reference, demands, off_order)) return false;
			for (sz i = demands.len; i > 0; i--)
			{
				if (!seed_push(s, demands[i - 1])) return false;
			}
			continue;
		}
		// Any unhandled core principal interaction is a frontier boundary.
		// A mixed redex is revisited from its practical endpoint.
		NetRef principal = delta_serial_principal(node);
		if (!net.ports.contains_ref(principal)) { s.failure = DELTA_REDUCTION_INVALID_NET; return false; }
		Port* peer = net.ports.get_ref(delta_serial_peer(net, principal));
		if (peer.slot.type == PRINCIPAL && net.nodes.contains_ref(peer.node_id))
		{
			Node* peer_node = net.nodes.get_ref(peer.node_id);
			bool peer_practical = is_practical_agent_type(peer_node.type)
				|| peer_node.type == REPLICATOR && peer_node.agent.replicator.observable;
			if (peer_practical)
			{
				if (!seed_push(s, principal)) return false;
				continue;
			}
			if (!seed_emit_node_once(s, outgoing, incoming, reference,
				WORK_COORDINATOR_READY, off_order)) { return false; }
			off_order = true;
			continue;
		}
		if (node.type == FAN)
		{
			Fan* fan = &node.agent.fan;
			Polarity polarity = net.ports.get_ref(fan.principal).polarity;
			if (incoming == fan.principal && polarity == PARENT)
			{
				if (config.normalize_lambda)
				{
					if (!seed_push(s, fan.left)) return false;
				}
				else if (incoming == target) break;
			}
			else if (incoming == fan.left && polarity == CHILD)
			{
				// The argument is not demanded before the callable exposes
				// its binder.
				if (!seed_push(s, fan.principal)) return false;
			}
		}
		else if (node.type == REPLICATOR)
		{
			Replicator* rep = &node.agent.replicator;
			if (net.ports.get_ref(rep.principal).polarity == CHILD)
			{
				if (!seed_push(s, rep.principal)) return false;
			}
			else
			{
				for (sz i = rep.auxiliaries.len; i > 0; i--)
				{
					if (!seed_push(s, rep.auxiliaries[i - 1])) return false;
				}
			}
		}
	}
	// A boundary traversal refreshes one existing occurrence; the snapshot
	// already carries the explicit endgame obligation and the root cut.
	if (start_outgoing != INVALID_NET_REF) return true;
	// Explicit endgame obligation so global collect/decay/certify work is
	// never lost, even when the demanded frontier itself is empty.
	return seed_emit(s, {
		.outgoing = INVALID_NET_REF,
		.incoming = INVALID_NET_REF,
		.node = INVALID_NET_REF,
		.dependencies_start = s.dependency_count,
		.dependencies_count = 0,
		.disposition = WORK_ENDGAME,
		.priority = PRIORITY_ENDGAME,
		.can_commute = true,
	});
}

fn bool DeltaWorkSeed.init(&self, Net* net, NetRef root, DeltaMutationJournal* journal, DeltaReductionConfig* config, Allocator allocator = mem)
{
	if (!self || !net || !journal || !config || !allocator) return false;
	// A successful seed (even a stale one) requires explicit deinit before
	// reseeding; its authority token stays live until then.
	if (self.allocator) return false;
	// The journal must be initialized for this net and quiescent: seeding
	// observes a stable boundary and stages no batch of its own.
	if (!journal.allocator || journal.net != net || journal.active || journal.draining
		|| journal.cancelled || journal.pending_count)
	{
		self.failure = DELTA_REDUCTION_INVALID_NET;
		return false;
	}
	// Low-level embeddings certify the same nonmutating probe contract as
	// delta_reduce_net. DeltaNetExecution.seed_work additionally requires the
	// stock runtime callbacks; arbitrary Mitos source cannot grant this trust.
	if (!config.leaf || config.leaf != config.trusted_leaf
		|| !config.prepare_leaf || config.prepare_leaf != config.trusted_prepare)
	{
		self.failure = DELTA_REDUCTION_RULE_ERROR;
		return false;
	}
	if (!net.interfaces.contains_ref(root))
	{
		self.failure = DELTA_REDUCTION_INVALID_NET;
		return false;
	}
	NetRef root_outgoing = net.interfaces.get_ref(root).port;
	if (!net.ports.contains_ref(root_outgoing))
	{
		self.failure = DELTA_REDUCTION_INVALID_NET;
		return false;
	}
	ulong root_interface_version = 0;
	ulong root_port_version = 0;
	if (!config.reserve_workspace || !config.release_workspace)
	{
		self.failure = DELTA_REDUCTION_RULE_ERROR;
		return false;
	}
	// Publisher-owned D04 keys: no default is fabricated. A zero phase or
	// metadata version is a caller error, not the initial phase.
	if (!config.phase_version || !config.metadata_version)
	{
		self.failure = DELTA_REDUCTION_RULE_ERROR;
		return false;
	}
	usz ports_hw = (usz)net.ports.next_id;
	usz nodes_hw = (usz)net.nodes.next_id;
	if (ports_hw > (usz)sz::max || nodes_hw > (usz)sz::max)
	{
		self.failure = DELTA_REDUCTION_METADATA_LIMIT;
		return false;
	}
	usz desc_cap;
	usz stack_cap;
	usz seen_ports = ports_hw;
	usz seen_nodes = nodes_hw;
	if (!replicator_footprint_add(ports_hw, 1, &desc_cap)
		|| !replicator_footprint_multiply(ports_hw, 2, &stack_cap)
		|| !replicator_footprint_add(stack_cap, 8, &stack_cap)
		|| desc_cap > (usz)sz::max || stack_cap > (usz)sz::max)
	{
		self.failure = DELTA_REDUCTION_METADATA_LIMIT;
		return false;
	}
	DeltaWorkSeedScratch s = {
		.allocator = allocator,
		.reserve = config.reserve_workspace,
		.release = config.release_workspace,
		.context = config.workspace_context,
		.failure = DELTA_REDUCTION_DONE,
	};
	usz total = 0;
	usz component;
	if (!replicator_footprint_multiply(desc_cap, (usz)DeltaWorkDescriptor::size, &component)
		|| !replicator_footprint_add(total, component, &total)
		|| !replicator_footprint_multiply(ports_hw, (usz)DeltaWorkDependency::size, &component)
		|| !replicator_footprint_add(total, component, &total)
		|| !replicator_footprint_multiply(stack_cap, (usz)DeltaWorkSeedVisit::size, &component)
		|| !replicator_footprint_add(total, component, &total)
		|| !replicator_footprint_multiply(seen_ports, (usz)uint::size, &component)
		|| !replicator_footprint_add(total, component, &total)
		|| !replicator_footprint_multiply(seen_nodes, (usz)uint::size, &component)
		|| !replicator_footprint_add(total, component, &total))
	{
		self.failure = DELTA_REDUCTION_METADATA_LIMIT;
		return false;
	}
	usz owned;
	if (!replicator_net_owned_bytes(net, &owned)
		|| !replicator_footprint_add(owned, total, &owned)
		|| owned > config.max_metadata_bytes)
	{
		self.failure = DELTA_REDUCTION_METADATA_LIMIT;
		return false;
	}
	s.graph_bytes = owned - total;
	s.metadata_limit = config.max_metadata_bytes;
	if (total && !config.reserve_workspace(total, config.workspace_context))
	{
		self.failure = DELTA_REDUCTION_METADATA_LIMIT;
		return false;
	}
	s.bytes = total;
	bool admitted = false;
	defer if (!admitted)
	{
		if (s.descriptors.len) alloc::free(allocator, s.descriptors);
		if (s.dependencies.len) alloc::free(allocator, s.dependencies);
		if (s.node_buckets.len) alloc::free(allocator, s.node_buckets);
		if (s.node_next.len) alloc::free(allocator, s.node_next);
		if (s.incoming_buckets.len) alloc::free(allocator, s.incoming_buckets);
		if (s.incoming_next.len) alloc::free(allocator, s.incoming_next);
		if (s.dependency_buckets.len) alloc::free(allocator, s.dependency_buckets);
		if (s.dependency_next.len) alloc::free(allocator, s.dependency_next);
		if (s.stack.len) alloc::free(allocator, s.stack);
		if (s.ports_seen.len) alloc::free(allocator, s.ports_seen);
		if (s.nodes_seen.len) alloc::free(allocator, s.nodes_seen);
		if (s.bytes) config.release_workspace(s.bytes, config.workspace_context);
	}
	if (desc_cap)
	{
		DeltaWorkDescriptor[]? pending = alloc::new_array_try(allocator, DeltaWorkDescriptor, (sz)desc_cap);
		if (catch pending) { self.failure = DELTA_REDUCTION_ALLOCATION_FAILED; return false; }
		s.descriptors = pending;
	}
	if (ports_hw)
	{
		DeltaWorkDependency[]? pending = alloc::new_array_try(allocator, DeltaWorkDependency, (sz)ports_hw);
		if (catch pending) { self.failure = DELTA_REDUCTION_ALLOCATION_FAILED; return false; }
		s.dependencies = pending;
	}
	DeltaWorkSeedVisit[]? pending_stack = alloc::new_array_try(allocator, DeltaWorkSeedVisit, (sz)stack_cap);
	if (catch pending_stack) { self.failure = DELTA_REDUCTION_ALLOCATION_FAILED; return false; }
	s.stack = pending_stack;
	if (seen_ports)
	{
		uint[]? pending = alloc::new_array_try(allocator, uint, (sz)seen_ports);
		if (catch pending) { self.failure = DELTA_REDUCTION_ALLOCATION_FAILED; return false; }
		s.ports_seen = pending;
		foreach (&seen : s.ports_seen) *seen = 0;
	}
	if (seen_nodes)
	{
		uint[]? pending = alloc::new_array_try(allocator, uint, (sz)seen_nodes);
		if (catch pending) { self.failure = DELTA_REDUCTION_ALLOCATION_FAILED; return false; }
		s.nodes_seen = pending;
		foreach (&seen : s.nodes_seen) *seen = 0;
	}
	DeltaReductionResult checked = {};
	if (!delta_serial_checkpoint(net, root, config, &checked, s.bytes))
	{
		self.failure = checked.status;
		return false;
	}
	if (!self.authority.open(net))
	{
		self.failure = DELTA_REDUCTION_METADATA_LIMIT;
		return false;
	}
	defer if (!admitted) self.authority.revoke();
	if (!delta_work_seed_traverse(net, root, config, &s, INVALID_NET_REF))
	{
		self.failure = s.failure;
		return false;
	}
	for (usz i = 0; i < s.count; i++)
	{
		DeltaWorkDescriptor* descriptor = &s.descriptors[(sz)i];
		if (descriptor.disposition == WORK_ENDGAME) { continue; }
		if (!journal.stamp(MUTATION_NODE, descriptor.node, &descriptor.node_version)
			|| !journal.stamp(MUTATION_PORT, descriptor.incoming, &descriptor.port_version))
		{
			self.failure = DELTA_REDUCTION_INVALID_NET;
			return false;
		}
	}
	for (usz i = 0; i < s.dependency_count; i++)
	{
		DeltaWorkDependency* dependency = &s.dependencies[(sz)i];
		if (!journal.stamp(MUTATION_PORT, dependency.port, &dependency.version))
		{
			self.failure = DELTA_REDUCTION_INVALID_NET;
			return false;
		}
	}
	if (!journal.stamp(MUTATION_INTERFACE, root, &root_interface_version)
		|| !journal.stamp(MUTATION_PORT, root_outgoing, &root_port_version))
	{
		self.failure = DELTA_REDUCTION_INVALID_NET;
		return false;
	}
	if (!seed_register_waiters(&s, journal, config))
	{
		self.failure = s.failure;
		return false;
	}
	// Traversal scratch is retained, not returned: refresh_affected reuses
	// this admitted frontier/mark backing instead of rebuilding a whole-graph
	// workspace on every update. Its bytes stay charged in retained_bytes.
	admitted = true;
	DeltaWorkToken issued = self.authority.token;
	self.issued = issued;
	self.journal = journal;
	self.root_interface = root;
	self.root_outgoing = root_outgoing;
	self.root_interface_version = root_interface_version;
	self.root_port_version = root_port_version;
	self.epoch = journal.epoch;
	self.count = s.count;
	self.dependency_count = s.dependency_count;
	self.failure = DELTA_REDUCTION_DONE;
	self.allocator = allocator;
	self.node_buckets = s.node_buckets;
	self.node_next = s.node_next;
	self.incoming_buckets = s.incoming_buckets;
	self.incoming_next = s.incoming_next;
	self.dependency_buckets = s.dependency_buckets;
	self.dependency_next = s.dependency_next;
	self.descriptors = s.descriptors;
	self.dependencies = s.dependencies;
	self.waiters = s.waiters;
	self.waiter_count = s.waiter_count;
	self.visit_stack = s.stack;
	self.ports_seen = s.ports_seen;
	self.nodes_seen = s.nodes_seen;
	self.phase_version = config.phase_version;
	self.metadata_version = config.metadata_version;
	for (usz i = 0; i < self.count; i++) self.descriptors[(sz)i].execution_token = issued;
	// GP-D09: exactly one full traversal produced this snapshot.
	self.scan_count = 1;
	self.update_count = 0;
	self.invalidation_count = 0;
	self.retained_bytes = s.bytes;
	self.metadata_limit = config.max_metadata_bytes;
	self.reserve_workspace = config.reserve_workspace;
	self.release_workspace = config.release_workspace;
	self.workspace_context = config.workspace_context;
	return true;
}

// A rejected token causes no graph access. The presented token must match the
// captured init identity AND resolve through the live authority, so revoking
// and reopening the public authority (even on the same Net/epoch) exposes
// neither the old nor the new token to these prior records; only a fresh
// reinit binds the new identity. A changed journal epoch rejects even the
// live token: the initial snapshot is stale until a later phase provides an
// incremental update.
fn bool DeltaWorkSeed.valid(&self, DeltaWorkToken token)
{
	if (!self || !self.allocator) return false;
	if (!self.journal) return false;
	if (!token.execution || token.execution != self.issued.execution) return false;
	Net* net = self.authority.resolve(token);
	if (!net) return false;
	if (self.journal.net != net || self.journal.active || self.journal.draining
		|| self.journal.cancelled || self.journal.pending_count) return false;
	if (self.journal.epoch != self.epoch) return false;
	return true;
}

fn bool DeltaWorkSeed.lookup(&self, DeltaWorkToken token, usz index, DeltaWorkDescriptor* out)
{
	if (!out || index >= self.count) return false;
	if (!self.valid(token)) return false;
	*out = self.descriptors[(sz)index];
	return true;
}
// GP-D09 steady-state counters. Identity-only token check: metrics describe
// the snapshot even when the journal epoch has drifted stale. A rejected
// token causes no graph access and no counter read.
fn bool DeltaWorkSeed.metrics(&self, DeltaWorkToken token, DeltaWorkSeedMetrics* out)
{
	if (!out) return false;
	if (!self.authority.resolve(token)) return false;
	out.scan_count = self.scan_count;
	out.update_count = self.update_count;
	out.invalidation_count = self.invalidation_count;
	return true;
}
fn bool DeltaWorkSeed.dependency(&self, DeltaWorkToken token, usz index, DeltaWorkDependency* out)
{
	if (!out || index >= self.dependency_count) return false;
	if (!self.valid(token)) return false;
	*out = self.dependencies[(sz)index];
	return true;
}

fn bool DeltaWorkSeed.waiters_registered(&self, DeltaWorkToken token, usz* out)
{
	if (!out) return false;
	if (!self.valid(token)) return false;
	*out = self.waiter_count;
	return true;
}

fn bool DeltaWorkSeed.waiter(&self, DeltaWorkToken token, usz index, DeltaWorkWaiter* out)
{
	if (!out || index >= self.waiter_count) return false;
	if (!self.valid(token)) return false;
	*out = self.waiters[(sz)index];
	return true;
}

// Sweep dead waiters at a fully quiescent stable publication boundary.
// Coordinator-only, allocation-free: compact live entries in place and shrink
// the logical count (backing stays admitted; deinit refunds once). An entry
// survives only when its node, incoming, and dependency refs are all live
// with exact stamped versions. No wake, no readiness transition: D05 consumes
// survivors later. Runs only post-drain (!active, !draining, no pending), so
// a refused or half-drained delivery never loses waiters its retry still
// needs. Active batches, draining delivery, pending records, cancelled
// journals, and foreign authority copies are still rejected. The caller
// passes the live publisher versions: each waiter survives only while its
// captured versions still equal the live phase/metadata versions, so a
// publisher change visibly drops affected waiters at this boundary even
// though token inspection also rejects on journal epoch drift. Seed-captured
// fields remain for inspection; D04 removes stale entries only and makes no
// wake decision.
fn bool DeltaWorkSeed.sweep_waiters(&self, ulong live_phase, ulong live_metadata, usz* removed)
{
	if (!self || !self.allocator || !self.journal) return false;
	if (!live_phase || !live_metadata) return false;
	if (self.authority.owner && self.authority.owner != &self.authority) return false;
	Net* net = self.authority.net;
	if (!net || self.journal.net != net) return false;
	if (self.journal.active || self.journal.draining || self.journal.pending_count
		|| self.journal.cancelled) return false;
	usz kept = 0;
	for (usz i = 0; i < self.waiter_count; i++)
	{
		DeltaWorkWaiter* waiter = &self.waiters[(sz)i];
		bool live = net.nodes.contains_ref(waiter.node)
			&& net.ports.contains_ref(waiter.incoming)
			&& net.ports.contains_ref(waiter.dependency);
		ulong node_version = 0;
		ulong port_version = 0;
		ulong dependency_version = 0;
		if (live) live = waiter.phase_version == live_phase
			&& waiter.metadata_version == live_metadata
			&& self.journal.stamp(MUTATION_NODE, waiter.node, &node_version)
			&& self.journal.stamp(MUTATION_PORT, waiter.incoming, &port_version)
			&& self.journal.stamp(MUTATION_PORT, waiter.dependency, &dependency_version)
			&& node_version == waiter.node_version
			&& port_version == waiter.port_version
			&& dependency_version == waiter.dependency_version
			&& !waiter.phase_two;
		if (!live) continue;
		if (kept != i) self.waiters[(sz)kept] = *waiter;
		kept++;
	}
	// GP-D09: count exactly the stale entries swept here.
	self.invalidation_count += self.waiter_count - kept;
	if (removed) *removed = self.waiter_count - kept;
	self.waiter_count = kept;
	// Rebuild all three watcher index families over the survivors,
	// allocation-free.
	seed_rebuild_watcher_index(self);
	return true;
}

// Admit a replacement backing for one retained array. The peak check folds
// the live graph measurement in before any allocation, so an incremental
// update can never exceed the configured metadata ceiling. Failure leaves the
// seed's content and admission untouched.
fn bool seed_refresh_admit(DeltaWorkSeed* self, usz bytes, usz graph_bytes, usz limit) @private
{
	usz peak;
	if (!replicator_footprint_add(self.retained_bytes, bytes, &peak)
		|| !replicator_footprint_add(peak, graph_bytes, &peak)
		|| peak > limit || !self.reserve_workspace(bytes, self.workspace_context))
	{
		self.failure = DELTA_REDUCTION_METADATA_LIMIT;
		return false;
	}
	return true;
}

fn bool seed_refresh_grow_descriptors(DeltaWorkSeed* self, usz capacity, usz graph_bytes, usz limit) @private
{
	usz have = (usz)self.descriptors.len;
	if (capacity <= have) return true;
	if (capacity > (usz)sz::max / (usz)DeltaWorkDescriptor::size)
	{ self.failure = DELTA_REDUCTION_METADATA_LIMIT; return false; }
	usz add;
	usz old_bytes;
	if (!replicator_footprint_multiply(capacity, (usz)DeltaWorkDescriptor::size, &add)
		|| !replicator_footprint_multiply(have, (usz)DeltaWorkDescriptor::size, &old_bytes))
	{ self.failure = DELTA_REDUCTION_METADATA_LIMIT; return false; }
	if (!seed_refresh_admit(self, add, graph_bytes, limit)) return false;
	DeltaWorkDescriptor[]? pending = alloc::new_array_try(self.allocator, DeltaWorkDescriptor, (sz)capacity);
	if (catch pending)
	{
		self.release_workspace(add, self.workspace_context);
		self.failure = DELTA_REDUCTION_ALLOCATION_FAILED;
		return false;
	}
	DeltaWorkDescriptor[] grown = pending;
	for (usz i = 0; i < have; i++) grown[(sz)i] = self.descriptors[(sz)i];
	if (have) alloc::free(self.allocator, self.descriptors);
	if (old_bytes) self.release_workspace(old_bytes, self.workspace_context);
	self.retained_bytes = self.retained_bytes - old_bytes + add;
	self.descriptors = grown;
	return true;
}

fn bool seed_refresh_grow_dependencies(DeltaWorkSeed* self, usz capacity, usz graph_bytes, usz limit) @private
{
	usz have = (usz)self.dependencies.len;
	if (capacity <= have) return true;
	if (capacity > (usz)sz::max / (usz)DeltaWorkDependency::size)
	{ self.failure = DELTA_REDUCTION_METADATA_LIMIT; return false; }
	usz add;
	usz old_bytes;
	if (!replicator_footprint_multiply(capacity, (usz)DeltaWorkDependency::size, &add)
		|| !replicator_footprint_multiply(have, (usz)DeltaWorkDependency::size, &old_bytes))
	{ self.failure = DELTA_REDUCTION_METADATA_LIMIT; return false; }
	if (!seed_refresh_admit(self, add, graph_bytes, limit)) return false;
	DeltaWorkDependency[]? pending = alloc::new_array_try(self.allocator, DeltaWorkDependency, (sz)capacity);
	if (catch pending)
	{
		self.release_workspace(add, self.workspace_context);
		self.failure = DELTA_REDUCTION_ALLOCATION_FAILED;
		return false;
	}
	DeltaWorkDependency[] grown = pending;
	for (usz i = 0; i < have; i++) grown[(sz)i] = self.dependencies[(sz)i];
	if (have) alloc::free(self.allocator, self.dependencies);
	if (old_bytes) self.release_workspace(old_bytes, self.workspace_context);
	self.retained_bytes = self.retained_bytes - old_bytes + add;
	self.dependencies = grown;
	return true;
}

fn bool seed_refresh_grow_stack(DeltaWorkSeed* self, usz capacity, usz graph_bytes, usz limit) @private
{
	usz have = (usz)self.visit_stack.len;
	if (capacity <= have) return true;
	if (capacity > (usz)sz::max / (usz)DeltaWorkSeedVisit::size)
	{ self.failure = DELTA_REDUCTION_METADATA_LIMIT; return false; }
	usz add;
	usz old_bytes;
	if (!replicator_footprint_multiply(capacity, (usz)DeltaWorkSeedVisit::size, &add)
		|| !replicator_footprint_multiply(have, (usz)DeltaWorkSeedVisit::size, &old_bytes))
	{ self.failure = DELTA_REDUCTION_METADATA_LIMIT; return false; }
	if (!seed_refresh_admit(self, add, graph_bytes, limit)) return false;
	DeltaWorkSeedVisit[]? pending = alloc::new_array_try(self.allocator, DeltaWorkSeedVisit, (sz)capacity);
	if (catch pending)
	{
		self.release_workspace(add, self.workspace_context);
		self.failure = DELTA_REDUCTION_ALLOCATION_FAILED;
		return false;
	}
	DeltaWorkSeedVisit[] grown = pending;
	for (usz i = 0; i < have; i++) grown[(sz)i] = self.visit_stack[(sz)i];
	if (have) alloc::free(self.allocator, self.visit_stack);
	if (old_bytes) self.release_workspace(old_bytes, self.workspace_context);
	self.retained_bytes = self.retained_bytes - old_bytes + add;
	self.visit_stack = grown;
	return true;
}

// Seen-mark backings are element-size uniform, so one helper serves both the
// port and node mark arrays.
fn bool seed_refresh_grow_uints(DeltaWorkSeed* self, uint[]* target, usz capacity, usz graph_bytes, usz limit) @private
{
	usz have = (usz)(*target).len;
	if (capacity <= have) return true;
	if (capacity > (usz)sz::max / (usz)uint::size)
	{ self.failure = DELTA_REDUCTION_METADATA_LIMIT; return false; }
	usz add;
	usz old_bytes;
	if (!replicator_footprint_multiply(capacity, (usz)uint::size, &add)
		|| !replicator_footprint_multiply(have, (usz)uint::size, &old_bytes))
	{ self.failure = DELTA_REDUCTION_METADATA_LIMIT; return false; }
	if (!seed_refresh_admit(self, add, graph_bytes, limit)) return false;
	uint[]? pending = alloc::new_array_try(self.allocator, uint, (sz)capacity);
	if (catch pending)
	{
		self.release_workspace(add, self.workspace_context);
		self.failure = DELTA_REDUCTION_ALLOCATION_FAILED;
		return false;
	}
	uint[] grown = pending;
	for (usz i = 0; i < have; i++) grown[(sz)i] = (*target)[(sz)i];
	if (have) alloc::free(self.allocator, *target);
	if (old_bytes) self.release_workspace(old_bytes, self.workspace_context);
	self.retained_bytes = self.retained_bytes - old_bytes + add;
	*target = grown;
	return true;
}

fn bool seed_refresh_grow_waiters(DeltaWorkSeed* self, usz capacity, usz graph_bytes, usz limit) @private
{
	usz have = (usz)self.waiters.len;
	if (capacity <= have) return true;
	if (capacity > (usz)sz::max / (usz)DeltaWorkWaiter::size)
	{ self.failure = DELTA_REDUCTION_METADATA_LIMIT; return false; }
	usz add;
	usz old_bytes;
	if (!replicator_footprint_multiply(capacity, (usz)DeltaWorkWaiter::size, &add)
		|| !replicator_footprint_multiply(have, (usz)DeltaWorkWaiter::size, &old_bytes))
	{ self.failure = DELTA_REDUCTION_METADATA_LIMIT; return false; }
	if (!seed_refresh_admit(self, add, graph_bytes, limit)) return false;
	DeltaWorkWaiter[]? pending = alloc::new_array_try(self.allocator, DeltaWorkWaiter, (sz)capacity);
	if (catch pending)
	{
		self.release_workspace(add, self.workspace_context);
		self.failure = DELTA_REDUCTION_ALLOCATION_FAILED;
		return false;
	}
	DeltaWorkWaiter[] grown = pending;
	for (usz i = 0; i < have; i++) grown[(sz)i] = self.waiters[(sz)i];
	if (have) alloc::free(self.allocator, self.waiters);
	if (old_bytes) self.release_workspace(old_bytes, self.workspace_context);
	self.retained_bytes = self.retained_bytes - old_bytes + add;
	self.waiters = grown;
	return true;
}

// All six watcher-index arrays share one capacity and one admission, mirroring
// the initial registration: any allocation failure rolls back the whole set.
fn bool seed_refresh_grow_index(DeltaWorkSeed* self, usz capacity, usz graph_bytes, usz limit) @private
{
	usz have = (usz)self.node_buckets.len;
	if (capacity <= have) return true;
	if (!capacity || capacity > (usz)sz::max / (usz)usz::size)
	{ self.failure = DELTA_REDUCTION_METADATA_LIMIT; return false; }
	usz per_array;
	usz old_per;
	usz add;
	usz old_bytes;
	if (!replicator_footprint_multiply(capacity, (usz)usz::size, &per_array)
		|| !replicator_footprint_multiply(per_array, 6, &add)
		|| !replicator_footprint_multiply(have, (usz)usz::size, &old_per)
		|| !replicator_footprint_multiply(old_per, 6, &old_bytes))
	{ self.failure = DELTA_REDUCTION_METADATA_LIMIT; return false; }
	if (!seed_refresh_admit(self, add, graph_bytes, limit)) return false;
	usz[]? node_heads = alloc::new_array_try(self.allocator, usz, (sz)capacity);
	if (catch node_heads) { self.release_workspace(add, self.workspace_context); self.failure = DELTA_REDUCTION_ALLOCATION_FAILED; return false; }
	usz[] node_buckets = node_heads;
	usz[]? node_links = alloc::new_array_try(self.allocator, usz, (sz)capacity);
	if (catch node_links) { alloc::free(self.allocator, node_buckets); self.release_workspace(add, self.workspace_context); self.failure = DELTA_REDUCTION_ALLOCATION_FAILED; return false; }
	usz[] node_next = node_links;
	usz[]? incoming_heads = alloc::new_array_try(self.allocator, usz, (sz)capacity);
	if (catch incoming_heads)
	{
		alloc::free(self.allocator, node_buckets);
		alloc::free(self.allocator, node_next);
		self.release_workspace(add, self.workspace_context);
		self.failure = DELTA_REDUCTION_ALLOCATION_FAILED;
		return false;
	}
	usz[] incoming_buckets = incoming_heads;
	usz[]? incoming_links = alloc::new_array_try(self.allocator, usz, (sz)capacity);
	if (catch incoming_links)
	{
		alloc::free(self.allocator, node_buckets);
		alloc::free(self.allocator, node_next);
		alloc::free(self.allocator, incoming_buckets);
		self.release_workspace(add, self.workspace_context);
		self.failure = DELTA_REDUCTION_ALLOCATION_FAILED;
		return false;
	}
	usz[] incoming_next = incoming_links;
	usz[]? dependency_heads = alloc::new_array_try(self.allocator, usz, (sz)capacity);
	if (catch dependency_heads)
	{
		alloc::free(self.allocator, node_buckets);
		alloc::free(self.allocator, node_next);
		alloc::free(self.allocator, incoming_buckets);
		alloc::free(self.allocator, incoming_next);
		self.release_workspace(add, self.workspace_context);
		self.failure = DELTA_REDUCTION_ALLOCATION_FAILED;
		return false;
	}
	usz[] dependency_buckets = dependency_heads;
	usz[]? dependency_links = alloc::new_array_try(self.allocator, usz, (sz)capacity);
	if (catch dependency_links)
	{
		alloc::free(self.allocator, node_buckets);
		alloc::free(self.allocator, node_next);
		alloc::free(self.allocator, incoming_buckets);
		alloc::free(self.allocator, incoming_next);
		alloc::free(self.allocator, dependency_buckets);
		self.release_workspace(add, self.workspace_context);
		self.failure = DELTA_REDUCTION_ALLOCATION_FAILED;
		return false;
	}
	usz[] dependency_next = dependency_links;
	if (have)
	{
		alloc::free(self.allocator, self.node_buckets);
		alloc::free(self.allocator, self.node_next);
		alloc::free(self.allocator, self.incoming_buckets);
		alloc::free(self.allocator, self.incoming_next);
		alloc::free(self.allocator, self.dependency_buckets);
		alloc::free(self.allocator, self.dependency_next);
	}
	if (old_bytes) self.release_workspace(old_bytes, self.workspace_context);
	self.retained_bytes = self.retained_bytes - old_bytes + add;
	self.node_buckets = node_buckets;
	self.node_next = node_next;
	self.incoming_buckets = incoming_buckets;
	self.incoming_next = incoming_next;
	self.dependency_buckets = dependency_buckets;
	self.dependency_next = dependency_next;
	return true;
}

// GP-D07 steady-state affected-only refresh. Called at a quiescent boundary
// after the journal has drained, so newly published dependencies are visible
// and no batch is in flight. The snapshot's epoch is rebased only on success,
// which is what re-admits inspection of the retained records; ordinary
// inspection keeps rejecting on epoch drift.
//
// Unaffected descriptors keep their exact stamps, order, and dependency
// slices. A descriptor whose node or demanded port generation moved is
// retargeted through the live wire: its demanded boundary is re-traversed
// with the same predicates the initial seed uses, so newly exposed
// descendants are appended and a moved peer cannot leave a stale record. No
// whole-graph rescan, no deinit/init, and no capacity-driven silent drop:
// growth failure reports METADATA_LIMIT/ALLOCATION_FAILED and leaves the
// previous snapshot's content intact.
fn bool DeltaWorkSeed.refresh_affected(&self, NetRef root, DeltaReductionConfig* config)
{
	// Every refusal is a typed failure: the runtime callback returns
	// `failure` directly, so a false result must never leave DELTA_REDUCTION_DONE.
	if (!self) return false;
	if (!self.allocator || !self.journal || !config)
	{ self.failure = DELTA_REDUCTION_RULE_ERROR; return false; }
	if (self.authority.owner && self.authority.owner != &self.authority)
	{ self.failure = DELTA_REDUCTION_INVALID_NET; return false; }
	Net* net = self.authority.net;
	if (!net || self.journal.net != net || !self.journal.allocator)
	{ self.failure = DELTA_REDUCTION_INVALID_NET; return false; }
	// A wiped or rewound journal epoch cannot be rebased onto: the retained
	// stamps would name a boundary the live journal never issued.
	if (self.journal.epoch < self.epoch)
	{ self.failure = DELTA_REDUCTION_INVALID_NET; return false; }
	// Quiescence: refresh observes one drained boundary and stages no batch.
	if (self.journal.active || self.journal.draining || self.journal.pending_count
		|| self.journal.cancelled)
	{ self.failure = DELTA_REDUCTION_INVALID_NET; return false; }
	if (!net.interfaces.contains_ref(root) || root != self.root_interface)
	{ self.failure = DELTA_REDUCTION_INVALID_NET; return false; }
	NetRef root_outgoing = net.interfaces.get_ref(root).port;
	if (!net.ports.contains_ref(root_outgoing))
	{ self.failure = DELTA_REDUCTION_INVALID_NET; return false; }
	ulong root_interface_version = 0;
	ulong root_port_version = 0;
	if (!self.journal.stamp(MUTATION_INTERFACE, root, &root_interface_version)
		|| !self.journal.stamp(MUTATION_PORT, root_outgoing, &root_port_version))
	{ self.failure = DELTA_REDUCTION_INVALID_NET; return false; }
	bool root_anchor_changed = root_outgoing != self.root_outgoing
		|| root_interface_version != self.root_interface_version
		|| root_port_version != self.root_port_version;
	// The probe contract is identical to init: refresh re-runs the leaf
	// classifier/predicates, so the stock trusted callbacks are required and
	// workspace admission must be available.
	if (!config.leaf || !config.prepare_leaf || !config.reserve_workspace || !config.release_workspace
		|| config.leaf != config.trusted_leaf || config.prepare_leaf != config.trusted_prepare
		|| !config.phase_version || !config.metadata_version)
	{ self.failure = DELTA_REDUCTION_RULE_ERROR; return false; }
	if (!self.reserve_workspace || !self.release_workspace)
	{ self.failure = DELTA_REDUCTION_RULE_ERROR; return false; }
	usz ports_hw = (usz)net.ports.next_id;
	usz nodes_hw = (usz)net.nodes.next_id;
	if (ports_hw > (usz)sz::max || nodes_hw > (usz)sz::max)
	{ self.failure = DELTA_REDUCTION_METADATA_LIMIT; return false; }
	usz desc_cap;
	usz stack_cap;
	if (!replicator_footprint_add(ports_hw, 1, &desc_cap)
		|| !replicator_footprint_multiply(ports_hw, 2, &stack_cap)
		|| !replicator_footprint_add(stack_cap, 8, &stack_cap))
	{ self.failure = DELTA_REDUCTION_METADATA_LIMIT; return false; }
	usz owned = 0;
	if (!replicator_net_owned_bytes(net, &owned))
	{ self.failure = DELTA_REDUCTION_METADATA_LIMIT; return false; }
	usz limit = config.max_metadata_bytes;
	// All growth precedes any content mutation, so a refused admission leaves
	// the previous snapshot byte-for-byte intact.
	if (!seed_refresh_grow_descriptors(self, desc_cap, owned, limit)
		|| !seed_refresh_grow_dependencies(self, ports_hw, owned, limit)
		|| !seed_refresh_grow_stack(self, stack_cap, owned, limit)
		|| !seed_refresh_grow_uints(self, &self.ports_seen, ports_hw, owned, limit)
		|| !seed_refresh_grow_uints(self, &self.nodes_seen, nodes_hw, owned, limit))
	{ return false; }
	// Marks are rebuilt from scratch: they dedupe this pass only.
	foreach (&seen : self.ports_seen) *seen = 0;
	foreach (&seen : self.nodes_seen) *seen = 0;
	DeltaWorkSeedScratch s = {
		.allocator = self.allocator,
		.reserve = self.reserve_workspace,
		.release = self.release_workspace,
		.context = self.workspace_context,
		.bytes = self.retained_bytes,
		.graph_bytes = owned,
		.metadata_limit = limit,
		.descriptors = self.descriptors,
		.count = 0,
		.order = 1,
		.dependencies = self.dependencies,
		.dependency_count = 0,
		.stack = self.visit_stack,
		.stacked = 0,
		.ports_seen = self.ports_seen,
		.nodes_seen = self.nodes_seen,
		.failure = DELTA_REDUCTION_DONE,
	};
	// Growth installs each replacement backing into self (and charges its
	// admission there), so the scratch slice headers agree unless a later
	// step reallocated one; keep them synchronized on every exit path.
	defer
	{
		self.descriptors = s.descriptors;
		self.dependencies = s.dependencies;
		self.visit_stack = s.stack;
		self.ports_seen = s.ports_seen;
		self.nodes_seen = s.nodes_seen;
	}
	// Compaction and retarget share one pass over the previous snapshot. The
	// dependency slices compact forward (start order is monotonic), so an
	// in-place rebuild cannot clobber a record it still has to read.
	// Live publisher versions are independent invalidation triggers: a phase
	// advance or a metadata-epoch publication can change leaf classification
	// even when no retained journal stamp moved, so every descriptor is
	// re-derived from its boundary rather than trusted.
	bool versions_changed = config.phase_version != self.phase_version
		|| config.metadata_version != self.metadata_version;
	// A retired descriptor source cannot name its replacement peer. Escalate
	// only that case (or an actual root-anchor publication) to the durable
	// interface boundary; ordinary node/incoming drift remains local.
	bool root_refresh = root_anchor_changed;
	if (!root_refresh)
	{
		for (usz i = 0; i < self.count; i++)
		{
			DeltaWorkDescriptor descriptor = self.descriptors[(sz)i];
			if (descriptor.disposition == WORK_ENDGAME) continue;
			if (!net.ports.contains_ref(descriptor.outgoing)
				|| !net.ports.contains_ref(delta_serial_peer(net, descriptor.outgoing)))
			{
				root_refresh = true;
				break;
			}
		}
	}
	usz kept = 0;
	usz kept_dependencies = 0;
	usz affected = 0;
	usz dropped = 0;
	for (usz i = 0; i < self.count; i++)
	{
		DeltaWorkDescriptor descriptor = self.descriptors[(sz)i];
		if (descriptor.order >= (ulong)s.order) s.order = (usz)(descriptor.order + 1);
		if (descriptor.disposition == WORK_ENDGAME)
		{
			s.descriptors[(sz)kept++] = descriptor;
			continue;
		}
		if (root_refresh)
		{
			// Rebuild the rooted demanded cone from its live anchor. Retained
			// descendants could otherwise be live but unreachable after an
			// ancestor source retired, so they must not seed this pass's marks.
			affected++;
			if (!net.ports.contains_ref(descriptor.outgoing)
				|| !net.ports.contains_ref(delta_serial_peer(net, descriptor.outgoing))) dropped++;
			continue;
		}
		bool live = net.nodes.contains_ref(descriptor.node)
			&& net.ports.contains_ref(descriptor.incoming)
			&& net.ports.contains_ref(descriptor.outgoing);
		ulong node_version = 0;
		ulong port_version = 0;
		if (live)
		{
			live = self.journal.stamp(MUTATION_NODE, descriptor.node, &node_version)
				&& self.journal.stamp(MUTATION_PORT, descriptor.incoming, &port_version);
		}
		if (!versions_changed && live && node_version == descriptor.node_version
			&& port_version == descriptor.port_version)
		{
			// Unaffected: the obligation and its stamped demand edge still
			// describe the live graph. Its marks make the re-traversal below
			// skip both the node and this demanded occurrence.
			usz start = descriptor.dependencies_start;
			usz take = descriptor.dependencies_count;
			for (usz k = 0; k < take; k++)
			{
				s.dependencies[(sz)(kept_dependencies + k)] = self.dependencies[(sz)(start + k)];
			}
			descriptor.dependencies_start = kept_dependencies;
			s.descriptors[(sz)kept] = descriptor;
			if ((usz)descriptor.node.id < (usz)s.nodes_seen.len) s.nodes_seen[(sz)descriptor.node.id] = 1;
			if ((usz)descriptor.incoming.id < (usz)s.ports_seen.len) s.ports_seen[(sz)descriptor.incoming.id] = 1;
			kept++;
			kept_dependencies += take;
			continue;
		}
		// Affected: the stamped obligation no longer describes the live
		// graph. Re-derive it (and anything newly exposed behind it) from its
		// demanded boundary; a boundary that itself died drops explicitly.
		affected++;
		if (!net.ports.contains_ref(descriptor.outgoing))
		{
			dropped++;
			continue;
		}
		NetRef incoming = delta_serial_peer(net, descriptor.outgoing);
		if (!net.ports.contains_ref(incoming))
		{
			dropped++;
			continue;
		}
		if (!seed_push(&s, descriptor.outgoing)) { self.failure = s.failure; return false; }
	}
	s.count = kept;
	s.dependency_count = kept_dependencies;
	// A published anchor change or a retired source rebuilds only this root's
	// demanded cone. Otherwise, pending local boundaries share one traversal;
	// retained marks preserve the untouched descriptors' stamps and order.
	if (root_refresh)
	{
		self.scan_count++;
		if (!delta_work_seed_traverse(net, root, config, &s, root_outgoing))
		{ self.failure = s.failure; return false; }
	}
	else if (s.stacked)
	{
		NetRef boundary = s.stack[(sz)(s.stacked - 1)].outgoing;
		if (!delta_work_seed_traverse(net, root, config, &s, boundary))
		{ self.failure = s.failure; return false; }
	}
	// The descriptor set is coherent at this point, so publish its counts
	// before the waiter backing grows: a later refusal then leaves a
	// structurally consistent snapshot rather than a stale count over
	// compacted content.
	self.count = s.count;
	self.dependency_count = s.dependency_count;
	// Waiter capacity tracks the refreshed blocked-edge bound, not the port
	// high-water mark, so the retained backing stays proportional to real
	// obligations. Growth precedes the waiters' content mutation.
	if (!seed_refresh_grow_waiters(self, s.dependency_count, owned, limit)
		|| !seed_refresh_grow_index(self, (usz)self.waiters.len, owned, limit))
	{ return false; }
	if (!seed_fill_waiters(self.waiters, &self.waiter_count, self.descriptors, self.count,
		self.dependencies, self.journal, config))
	{ self.failure = DELTA_REDUCTION_METADATA_LIMIT; return false; }
	seed_rebuild_watcher_index(self);
	// The origin obligation is preserved, not re-emitted: only a whole-graph
	// traversal appends the endgame entry.
	self.root_outgoing = root_outgoing;
	self.root_interface_version = root_interface_version;
	self.root_port_version = root_port_version;
	self.epoch = self.journal.epoch;
	self.phase_version = config.phase_version;
	self.metadata_version = config.metadata_version;
	self.update_count += affected;
	self.invalidation_count += dropped;
	self.failure = DELTA_REDUCTION_DONE;
	for (usz i = 0; i < self.count; i++) self.descriptors[(sz)i].execution_token = self.issued;
	return true;
}

// Idempotent on zero state and safe when never initialized. A copied live
// state is rejected before freeing anything. The original deinits even when
// its epoch is stale; revocation keeps its tokens dead afterwards.
fn bool DeltaWorkSeed.deinit(&self)
{
	if (!self) return false;
	if (self.authority.owner && self.authority.owner != &self.authority) return false;
	if (!self.allocator) return true;
	self.authority.revoke();
	Allocator allocator = self.allocator;
	if (self.descriptors.len) alloc::free(allocator, self.descriptors);
	if (self.dependencies.len) alloc::free(allocator, self.dependencies);
	if (self.node_buckets.len) alloc::free(allocator, self.node_buckets);
	if (self.node_next.len) alloc::free(allocator, self.node_next);
	if (self.incoming_buckets.len) alloc::free(allocator, self.incoming_buckets);
	if (self.incoming_next.len) alloc::free(allocator, self.incoming_next);
	if (self.dependency_buckets.len) alloc::free(allocator, self.dependency_buckets);
	if (self.dependency_next.len) alloc::free(allocator, self.dependency_next);
	if (self.waiters.len) alloc::free(allocator, self.waiters);
	if (self.wakes.len) alloc::free(allocator, self.wakes);
	if (self.visit_stack.len) alloc::free(allocator, self.visit_stack);
	if (self.ports_seen.len) alloc::free(allocator, self.ports_seen);
	if (self.nodes_seen.len) alloc::free(allocator, self.nodes_seen);
	if (self.release_workspace && self.retained_bytes) self.release_workspace(self.retained_bytes, self.workspace_context);
	*self = {};
	return true;
}
