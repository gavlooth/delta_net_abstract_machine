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
}

struct DeltaWorkDependency
{
	NetRef port;
	ulong version;
}

// GP-D04 owned dependency waiter. One record per WORK_BLOCKED
// (descriptor, dependency) edge, registered automatically during init.
// Waiters never hold graph refs/claims, never authorize execution, and never
// wake: they only name the exact stamped dependency a later phase must
// recheck. Phase/metadata association: the seed path has no live phase_two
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

struct DeltaWorkSeed
{
	DeltaWorkAuthority authority;
	// Token captured at init. Inspection must match this captured identity AND
	// resolve through the live authority, before any graph access: if the
	// public authority is revoked and reopened (even on the same Net/epoch),
	// neither the old token nor the new token may expose these prior records.
	// A fresh seed reinit is required.
	DeltaWorkToken issued;
	// Borrowed journal: the seed must deinit before journal teardown, and no
	// inspection is valid afterward.
	DeltaMutationJournal* journal;
	ulong epoch;
	usz count;
	usz dependency_count;
	DeltaReductionStatus failure;
	Allocator allocator;
	DeltaWorkDescriptor[] descriptors;
	DeltaWorkDependency[] dependencies;
	DeltaWorkWaiter[] waiters;
	usz waiter_count;
	// Captured publisher versions for sweep comparison. Bound at init from
	// the explicit config versions (execution publishes its live
	// phase_version + type-registry epoch into the config before work.init).
	ulong phase_version;
	ulong metadata_version;
	// Bound execution for future D05 use. Borrowed like journal: never
	// owned/freed here. Sweep does NOT read live publisher state: waiters
	// survive only while their captured versions still match the seed's own
	// captured versions; any republication path that advances phase/metadata
	// must re-seed (D05 incremental update owns that transition).
	DeltaNetExecution* execution;
	// Retained admission refunded exactly once by deinit.
	usz retained_bytes;
	DeltaWorkspaceRelease release_workspace;
	void* workspace_context;
}

// One pending demanded source port. The target is always re-derived from the
// live wire at pop time, so a cached endpoint can never name a retired peer.
struct DeltaWorkSeedVisit @private
{
	NetRef outgoing;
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
fn bool seed_emit_node_once(DeltaWorkSeedScratch* s, NetRef outgoing, NetRef incoming,
	NetRef reference, DeltaWorkDisposition disposition, bool speculative) @private
{
	usz slot = (usz)reference.id;
	if (slot >= (usz)s.nodes_seen.len) { s.failure = DELTA_REDUCTION_INVALID_NET; return false; }
	if (s.nodes_seen[(sz)slot]) return true;
	s.nodes_seen[(sz)slot] = 1;
	return seed_emit(s, {
		.outgoing = outgoing,
		.incoming = incoming,
		.node = reference,
		.node_version = reference.generation,
		.port_version = incoming.generation,
		.dependencies_start = s.dependency_count,
		.dependencies_count = 0,
		.speculative = speculative,
		.disposition = disposition,
	});
}

// Per-occurrence obligations: a practical node may owe distinct demands at
// distinct demanded ports, so these never consult the node emission marks.
fn bool seed_emit_practical(DeltaWorkSeedScratch* s, NetRef outgoing, NetRef incoming,
	NetRef reference, usz start, usz taken, DeltaWorkDisposition disposition, bool speculative) @private
{
	return seed_emit(s, {
		.outgoing = outgoing,
		.incoming = incoming,
		.node = reference,
		.node_version = reference.generation,
		.port_version = incoming.generation,
		.dependencies_start = start,
		.dependencies_count = taken,
		.speculative = speculative,
		.disposition = disposition,
	});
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
	foreach (demand : demands)
	{
		s.dependencies[(sz)s.dependency_count++] = { .port = demand, .version = demand.generation };
	}
	return seed_emit_practical(s, outgoing, incoming, reference, start, (usz)demands.len, WORK_BLOCKED, speculative);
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
	for (usz i = 0; i < s.count; i++)
	{
		DeltaWorkDescriptor* descriptor = &s.descriptors[(sz)i];
		if (descriptor.disposition != WORK_BLOCKED) continue;
		usz run_start = s.waiter_count;
		for (usz k = 0; k < descriptor.dependencies_count; k++)
		{
			DeltaWorkDependency* edge = &s.dependencies[(sz)(descriptor.dependencies_start + k)];
			bool duplicate = false;
			for (usz w = run_start; w < s.waiter_count; w++)
			{
				if (s.waiters[(sz)w].dependency == edge.port
					&& s.waiters[(sz)w].dependency_version == edge.version)
				{
					duplicate = true;
					break;
				}
			}
			if (duplicate) continue;
			s.waiters[(sz)s.waiter_count++] = {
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
	return true;
}

// Bounded initial traversal following delta_cpu_frontier demand semantics
// without commits. Returns false with s.failure set on the first error,
// after which the caller must run no further probe.
fn bool delta_work_seed_traverse(Net* net, NetRef root, DeltaReductionConfig* config, DeltaWorkSeedScratch* s) @private
{
	NetRef root_port = net.interfaces.get_ref(root).port;
	if (!net.ports.contains_ref(root_port)) { s.failure = DELTA_REDUCTION_INVALID_NET; return false; }
	NetRef target = delta_serial_peer(net, root_port);
	if (!seed_push(s, root_port)) return false;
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
				if (!seed_emit_node_once(s, outgoing, incoming, reference, WORK_COORDINATOR_READY, off_order)) return false;
				off_order = true;
				continue;
			}
			usz erased = 0;
			if (delta_serial_decay_ready(net, reference, &erased))
			{
				if (!seed_emit_node_once(s, outgoing, incoming, reference, WORK_COORDINATOR_READY, off_order)) return false;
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
				if (!seed_emit_node_once(s, outgoing, incoming, reference, WORK_COORDINATOR_READY, off_order)) return false;
				off_order = true;
				continue;
			}
		}
		if (practical)
		{
			if (!config.leaf)
			{
				if (!seed_emit_practical(s, outgoing, incoming, reference,
					s.dependency_count, 0, WORK_BLOCKED, off_order)) return false;
				continue;
			}
			if (off_order)
			{
				// Off-order occurrences must pass the trusted classifier;
				// false defers to ordered execution without any probe.
				if (!config.prepare_leaf(net, incoming, config.leaf_context))
				{
					if (!seed_emit_practical(s, outgoing, incoming, reference,
						s.dependency_count, 0, WORK_ORDERED, true)) return false;
					continue;
				}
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
				if (!seed_emit_practical(s, outgoing, incoming, reference,
					s.dependency_count, 0, WORK_COORDINATOR_READY,
					off_order)) return false;
				off_order = true;
				continue;
			}
			if (leaf.status == DELTA_LEAF_DONE)
			{
				if (!seed_emit_practical(s, outgoing, incoming, reference,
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
				if (!seed_emit_practical(s, outgoing, incoming, reference,
					s.dependency_count, 0, WORK_BLOCKED, off_order)) return false;
				off_order = true;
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
	// Explicit endgame obligation so global collect/decay/certify work is
	// never lost, even when the demanded frontier itself is empty.
	return seed_emit(s, {
		.outgoing = INVALID_NET_REF,
		.incoming = INVALID_NET_REF,
		.node = INVALID_NET_REF,
		.dependencies_start = s.dependency_count,
		.dependencies_count = 0,
		.disposition = WORK_ENDGAME,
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
		self.failure = DELTA_REDUCTION_RULE_ERROR;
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
		if (s.waiters.len) alloc::free(allocator, s.waiters);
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
	if (!delta_work_seed_traverse(net, root, config, &s))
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
	if (!seed_register_waiters(&s, journal, config))
	{
		self.failure = s.failure;
		return false;
	}
	// Traversal scratch is freed and its credit released; only the exact
	// retained obligations stay charged.
	usz scratch = 0;
	usz part;
	if (!replicator_footprint_multiply((usz)s.stack.len, (usz)DeltaWorkSeedVisit::size, &part)
		|| !replicator_footprint_add(scratch, part, &scratch)
		|| !replicator_footprint_multiply((usz)s.ports_seen.len, (usz)uint::size, &part)
		|| !replicator_footprint_add(scratch, part, &scratch)
		|| !replicator_footprint_multiply((usz)s.nodes_seen.len, (usz)uint::size, &part)
		|| !replicator_footprint_add(scratch, part, &scratch)
		|| scratch > s.bytes)
	{
		self.failure = DELTA_REDUCTION_METADATA_LIMIT;
		return false;
	}
	if (s.stack.len) alloc::free(allocator, s.stack);
	if (s.ports_seen.len) alloc::free(allocator, s.ports_seen);
	if (s.nodes_seen.len) alloc::free(allocator, s.nodes_seen);
	s.stack = {};
	s.ports_seen = {};
	s.nodes_seen = {};
	if (scratch) config.release_workspace(scratch, config.workspace_context);
	s.bytes -= scratch;
	admitted = true;
	DeltaWorkToken issued = self.authority.token;
	self.issued = issued;
	self.journal = journal;
	self.epoch = journal.epoch;
	self.count = s.count;
	self.dependency_count = s.dependency_count;
	self.failure = DELTA_REDUCTION_DONE;
	self.allocator = allocator;
	self.descriptors = s.descriptors;
	self.dependencies = s.dependencies;
	self.waiters = s.waiters;
	self.waiter_count = s.waiter_count;
	self.phase_version = config.phase_version;
	self.metadata_version = config.metadata_version;
	for (usz i = 0; i < self.count; i++) self.descriptors[(sz)i].execution_token = issued;
	self.retained_bytes = s.bytes;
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
	if (removed) *removed = self.waiter_count - kept;
	self.waiter_count = kept;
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
	if (self.waiters.len) alloc::free(allocator, self.waiters);
	if (self.release_workspace && self.retained_bytes) self.release_workspace(self.retained_bytes, self.workspace_context);
	*self = {};
	return true;
}
