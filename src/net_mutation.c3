module delta_net_abstract_machine;

import std::atomic::types;
import delta_net_abstract_machine::stable_slot_arena;

// GP-D02 admitted host-graph mutation journal.
//
// Records exact, pre-admitted graph changes and delivers them at a stable
// boundary. Four owned indexed entry arrays hold one entry per admitted
// physical slot position. A first touch in a batch links the entry into a
// per-kind intrusive dirty list; finish/drain walk only those lists, never a
// full arena scan. Links are stable slot indices, never entry pointers, so
// coordinator-only array growth keeps every reference valid.
//
// Ownership and lifetime:
// - Net borrows `mutations` only while a producer batch is active. begin sets
//   the borrow, finish clears it. Net never owns or frees the sidecar.
// - Touch hooks never allocate or invoke sinks; reserve_growth admits storage
//   before the corresponding graph mutation.
// - Growth charges the FULL new backing while the old backing is still live,
//   allocates, copies, frees the old, then refunds the old. Admitted spare
//   capacity stays charged until deinit, even after a stage abort.
// - finish(false) is not rollback: executed-then-failed mutations publish
//   with successful=false. A private birth+deletion inside one batch (before
//   and after both INVALID) emits nothing.
// - A refused sink retains that record and every remaining record for a later
//   drain; each acknowledged record is removed exactly once. drain is bounded
//   by this batch's admitted dirty records.
// - cancel revokes pending delivery at final teardown and must not race an
//   active batch; deinit frees before refunds and refuses active or
//   un-cancelled pending work. Double deinit is a no-op without double refund.
// - While draining is true the borrowed entry is inside a synchronous sink
//   call: mutation/lifetime methods are rejected; published stamp reads are safe.
//
// Failure reporting: every fallible journal method records a DeltaReductionStatus
// in `failure` (same parent-module enum the reducer already uses):
// - DONE: every successful call, including drain of an empty pending set and
//   idempotent double deinit. drain stopped by sink refusal reports BLOCKED.
// - BLOCKED: begin refused while delivery is still pending; drain stopped by
//   a sink refusal (returns false, pending work retained).
// - METADATA_LIMIT: reserve/size/epoch exhaustion (charge refusal or checked
//   size overflow in init/grow, epoch wrap in begin).
// - ALLOCATION_FAILED: allocator failure after a successful charge in
//   init/grow; only the new admission is refunded.
// - RULE_ERROR: invalid owner/state or reentrant mutation/lifetime operation.
// Published stamp lookup is a read-only query and does not change failure state.
// Touch hooks are void and record-only; missing pre-admission, stale
// generations, and unrecorded published retirement before reuse are internal
// assertion failures, never silent drops.

enum DeltaMutationKind : uint
{
	MUTATION_NODE,
	MUTATION_PORT,
	MUTATION_WIRE,
	MUTATION_INTERFACE
}

struct DeltaMutationChange
{
	DeltaMutationKind kind;
	NetRef before, after;
	ulong before_version, version;
	NetRef before_a, before_b, after_a, after_b;
	bool successful;
}

alias DeltaMutationSink = fn bool(Net*, DeltaMutationChange*, void*);

// One entry per admitted slot position. `published` is the last published
// live ref (INVALID when no live record was published); `before*` is the
// first-before identity/connectivity saved by the batch's first touch;
// `pending` is the publication built at finish. `next` serves the dirty chain
// during a batch and the pending chain after finish; the phases never overlap.
struct DeltaMutationNodeEntry
{
	NetRef published;
	ulong published_version;
	NetRef before;
	NetRef before_a;
	NetRef before_b;
	DeltaMutationChange pending;
	SlotId next;
	bool dirty;
	bool on_pending;
}

struct DeltaMutationPortEntry
{
	NetRef published;
	ulong published_version;
	NetRef before;
	NetRef before_a;
	NetRef before_b;
	PortSlot before_slot;
	Polarity before_polarity;
	DeltaMutationChange pending;
	SlotId next;
	bool dirty;
	bool on_pending;
}

struct DeltaMutationWireEntry
{
	NetRef published;
	ulong published_version;
	NetRef before;
	NetRef before_a;
	NetRef before_b;
	DeltaMutationChange pending;
	SlotId next;
	bool dirty;
	bool on_pending;
}

struct DeltaMutationInterfaceEntry
{
	NetRef published;
	ulong published_version;
	NetRef before;
	NetRef before_a;
	NetRef before_b;
	DeltaMutationChange pending;
	SlotId next;
	bool dirty;
	bool on_pending;
}

struct DeltaMutationJournal
{
	Net* net;
	Allocator allocator;
	DeltaWorkspaceReserve reserve;
	DeltaWorkspaceRelease release;
	void* context;
	DeltaMutationNodeEntry[] node_entries;
	DeltaMutationPortEntry[] port_entries;
	DeltaMutationWireEntry[] wire_entries;
	DeltaMutationInterfaceEntry[] interface_entries;
	// Atomic intrusive dirty-list heads (SlotId, INVALID_SLOT_ID when empty).
	// Distinct CPU workers insert distinct entries; an entry already owned by
	// a mutation claim is never inserted twice (dirty guards it), so there is
	// no ABA within a batch: entries leave the list only at quiescent finish.
	Atomic{ulong} dirty_nodes;
	Atomic{ulong} dirty_ports;
	Atomic{ulong} dirty_wires;
	Atomic{ulong} dirty_interfaces;
	// Coordinator-only pending-delivery heads, valid only when !active.
	SlotId pending_node_head;
	SlotId pending_port_head;
	SlotId pending_wire_head;
	SlotId pending_interface_head;
	usz pending_count;
	usz bytes;
	ulong epoch;
	bool active;
	bool cancelled;
	bool draining;
	DeltaReductionStatus failure;
}

fn void mutation_fail(DeltaMutationJournal* self, DeltaReductionStatus status) @private
{
	if (self) self.failure = status;
}

fn NetRef mutation_node_principal(Node* node) @private
{
	switch (node.type)
	{
	case FAN: return node.agent.fan.principal;
	case REPLICATOR: return node.agent.replicator.principal;
	case ERASER: return node.agent.eraser.principal;
	default: return node.agent.practical.principal;
	}
}
// Lock-free dirty push for one claimed entry. The entry is owned by the
// caller's mutation claim, so no other thread writes *next/*queued.
fn void mutation_mark_dirty(Atomic{ulong}* head, SlotId id, SlotId* next, bool* queued) @private
{
	if (*queued) return;
	while (true)
	{
		ulong observed = head.load();
		*next = observed;
		ulong expected = observed;
		if (head.compare_exchange(&expected, id))
		{
			*queued = true;
			return;
		}
	}
}

// Checked `count * size` added into a running byte total.
fn bool mutation_charge_add(usz* total, usz count, usz size) @private
{
	if (!count) return true;
	if (!size || size > usz::max / count) return false;
	usz add = count * size;
	if (add > usz::max - *total) return false;
	*total += add;
	return true;
}

fn bool DeltaMutationJournal.init(
	&self,
	Net* net,
	Allocator allocator,
	DeltaWorkspaceReserve reserve,
	DeltaWorkspaceRelease release,
	void* context
)
{
	if (!self || !net || !allocator || self.allocator) return false;
	if ((!reserve) != (!release))
	{
		mutation_fail(self, DELTA_REDUCTION_RULE_ERROR);
		return false;
	}
	usz need_nodes = (usz)net.nodes.next_id;
	usz need_ports = (usz)net.ports.next_id;
	usz need_wires = (usz)net.wires.next_id;
	usz need_interfaces = (usz)net.interfaces.next_id;
	usz total = 0;
	if (!mutation_charge_add(&total, need_nodes, (usz)DeltaMutationNodeEntry::size)
		|| !mutation_charge_add(&total, need_ports, (usz)DeltaMutationPortEntry::size)
		|| !mutation_charge_add(&total, need_wires, (usz)DeltaMutationWireEntry::size)
		|| !mutation_charge_add(&total, need_interfaces, (usz)DeltaMutationInterfaceEntry::size))
	{
		mutation_fail(self, DELTA_REDUCTION_METADATA_LIMIT);
		return false;
	}
	if (reserve && total && !reserve(total, context))
	{
		mutation_fail(self, DELTA_REDUCTION_METADATA_LIMIT);
		return false;
	}
	DeltaMutationNodeEntry[] node_entries = {};
	DeltaMutationPortEntry[] port_entries = {};
	DeltaMutationWireEntry[] wire_entries = {};
	DeltaMutationInterfaceEntry[] interface_entries = {};
	bool allocated = false;
	defer if (!allocated)
	{
		if (node_entries.len) alloc::free(allocator, node_entries);
		if (port_entries.len) alloc::free(allocator, port_entries);
		if (wire_entries.len) alloc::free(allocator, wire_entries);
		if (interface_entries.len) alloc::free(allocator, interface_entries);
		if (reserve && total) release(total, context);
	}
	if (need_nodes)
	{
		if (need_nodes > (usz)sz::max) { mutation_fail(self, DELTA_REDUCTION_METADATA_LIMIT); return false; }
		DeltaMutationNodeEntry[]? pending = alloc::new_array_try(allocator, DeltaMutationNodeEntry, (sz)need_nodes);
		if (catch pending) { mutation_fail(self, DELTA_REDUCTION_ALLOCATION_FAILED); return false; }
		node_entries = pending;
	}
	if (need_ports)
	{
		if (need_ports > (usz)sz::max) { mutation_fail(self, DELTA_REDUCTION_METADATA_LIMIT); return false; }
		DeltaMutationPortEntry[]? pending = alloc::new_array_try(allocator, DeltaMutationPortEntry, (sz)need_ports);
		if (catch pending) { mutation_fail(self, DELTA_REDUCTION_ALLOCATION_FAILED); return false; }
		port_entries = pending;
	}
	if (need_wires)
	{
		if (need_wires > (usz)sz::max) { mutation_fail(self, DELTA_REDUCTION_METADATA_LIMIT); return false; }
		DeltaMutationWireEntry[]? pending = alloc::new_array_try(allocator, DeltaMutationWireEntry, (sz)need_wires);
		if (catch pending) { mutation_fail(self, DELTA_REDUCTION_ALLOCATION_FAILED); return false; }
		wire_entries = pending;
	}
	if (need_interfaces)
	{
		if (need_interfaces > (usz)sz::max) { mutation_fail(self, DELTA_REDUCTION_METADATA_LIMIT); return false; }
		DeltaMutationInterfaceEntry[]? pending = alloc::new_array_try(allocator, DeltaMutationInterfaceEntry, (sz)need_interfaces);
		if (catch pending) { mutation_fail(self, DELTA_REDUCTION_ALLOCATION_FAILED); return false; }
		interface_entries = pending;
	}
	// Seed current live record identities once at quiescence (published_version
	// 0 = never published; first publication stamps the batch epoch).
	foreach (&entry : node_entries) *entry = { .published = INVALID_NET_REF, .before = INVALID_NET_REF, .before_a = INVALID_NET_REF, .before_b = INVALID_NET_REF, .next = stable_slot_arena::INVALID_SLOT_ID };
	foreach (&entry : port_entries) *entry = { .published = INVALID_NET_REF, .before = INVALID_NET_REF, .before_a = INVALID_NET_REF, .before_b = INVALID_NET_REF, .next = stable_slot_arena::INVALID_SLOT_ID };
	foreach (&entry : wire_entries) *entry = { .published = INVALID_NET_REF, .before = INVALID_NET_REF, .before_a = INVALID_NET_REF, .before_b = INVALID_NET_REF, .next = stable_slot_arena::INVALID_SLOT_ID };
	foreach (&entry : interface_entries) *entry = { .published = INVALID_NET_REF, .before = INVALID_NET_REF, .before_a = INVALID_NET_REF, .before_b = INVALID_NET_REF, .next = stable_slot_arena::INVALID_SLOT_ID };
	for (usz id = 0; id < need_nodes; id++)
	{
		if (net.nodes.contains_id((SlotId)id)) node_entries[(sz)id].published = net.nodes.generation_ref((SlotId)id);
	}
	for (usz id = 0; id < need_ports; id++)
	{
		if (net.ports.contains_id((SlotId)id)) port_entries[(sz)id].published = net.ports.generation_ref((SlotId)id);
	}
	for (usz id = 0; id < need_wires; id++)
	{
		if (net.wires.contains_id((SlotId)id)) wire_entries[(sz)id].published = net.wires.generation_ref((SlotId)id);
	}
	for (usz id = 0; id < need_interfaces; id++)
	{
		if (net.interfaces.contains_id((SlotId)id)) interface_entries[(sz)id].published = net.interfaces.generation_ref((SlotId)id);
	}
	allocated = true;
	*self = {
		.net = net,
		.allocator = allocator,
		.reserve = reserve,
		.release = release,
		.context = context,
		.node_entries = node_entries,
		.port_entries = port_entries,
		.wire_entries = wire_entries,
		.interface_entries = interface_entries,
		.pending_node_head = stable_slot_arena::INVALID_SLOT_ID,
		.pending_port_head = stable_slot_arena::INVALID_SLOT_ID,
		.pending_wire_head = stable_slot_arena::INVALID_SLOT_ID,
		.pending_interface_head = stable_slot_arena::INVALID_SLOT_ID,
		.bytes = total,
		.epoch = 1,
		.failure = DELTA_REDUCTION_DONE,
	};
	self.dirty_nodes.store(stable_slot_arena::INVALID_SLOT_ID);
	self.dirty_ports.store(stable_slot_arena::INVALID_SLOT_ID);
	self.dirty_wires.store(stable_slot_arena::INVALID_SLOT_ID);
	self.dirty_interfaces.store(stable_slot_arena::INVALID_SLOT_ID);
	return true;
}

// Grow one entry array to an absolute capacity. The full new backing is
// charged while the old backing is still live; on any failure only the new
// admission is refunded and the old array is untouched.
fn bool mutation_grow_nodes(DeltaMutationJournal* self, usz capacity) @private
{
	usz have = (usz)self.node_entries.len;
	if (capacity <= have) return true;
	if (capacity > (usz)sz::max / (usz)DeltaMutationNodeEntry::size) return false;
	usz add = capacity * (usz)DeltaMutationNodeEntry::size;
	usz old_bytes = have * (usz)DeltaMutationNodeEntry::size;
	if (self.reserve && !self.reserve(add, self.context)) return false;
	DeltaMutationNodeEntry[]? pending = alloc::new_array_try(self.allocator, DeltaMutationNodeEntry, (sz)capacity);
	if (catch pending)
	{
		if (self.release) self.release(add, self.context);
		self.failure = DELTA_REDUCTION_ALLOCATION_FAILED;
		return false;
	}
	DeltaMutationNodeEntry[] grown = pending;
	for (usz id = 0; id < have; id++) grown[(sz)id] = self.node_entries[(sz)id];
	for (usz id = have; id < capacity; id++)
	{
		grown[(sz)id] = { .published = INVALID_NET_REF, .before = INVALID_NET_REF, .before_a = INVALID_NET_REF, .before_b = INVALID_NET_REF, .next = stable_slot_arena::INVALID_SLOT_ID };
	}
	if (have) alloc::free(self.allocator, self.node_entries);
	self.node_entries = grown;
	if (self.release && old_bytes) self.release(old_bytes, self.context);
	assert(self.bytes >= old_bytes, "mutation journal byte accounting underflow");
	self.bytes = self.bytes - old_bytes + add;
	return true;
}

fn bool mutation_grow_ports(DeltaMutationJournal* self, usz capacity) @private
{
	usz have = (usz)self.port_entries.len;
	if (capacity <= have) return true;
	if (capacity > (usz)sz::max / (usz)DeltaMutationPortEntry::size) return false;
	usz add = capacity * (usz)DeltaMutationPortEntry::size;
	usz old_bytes = have * (usz)DeltaMutationPortEntry::size;
	if (self.reserve && !self.reserve(add, self.context)) return false;
	DeltaMutationPortEntry[]? pending = alloc::new_array_try(self.allocator, DeltaMutationPortEntry, (sz)capacity);
	if (catch pending)
	{
		if (self.release) self.release(add, self.context);
		self.failure = DELTA_REDUCTION_ALLOCATION_FAILED;
		return false;
	}
	DeltaMutationPortEntry[] grown = pending;
	for (usz id = 0; id < have; id++) grown[(sz)id] = self.port_entries[(sz)id];
	for (usz id = have; id < capacity; id++)
	{
		grown[(sz)id] = { .published = INVALID_NET_REF, .before = INVALID_NET_REF, .before_a = INVALID_NET_REF, .before_b = INVALID_NET_REF, .next = stable_slot_arena::INVALID_SLOT_ID };
	}
	if (have) alloc::free(self.allocator, self.port_entries);
	self.port_entries = grown;
	if (self.release && old_bytes) self.release(old_bytes, self.context);
	assert(self.bytes >= old_bytes, "mutation journal byte accounting underflow");
	self.bytes = self.bytes - old_bytes + add;
	return true;
}

fn bool mutation_grow_wires(DeltaMutationJournal* self, usz capacity) @private
{
	usz have = (usz)self.wire_entries.len;
	if (capacity <= have) return true;
	if (capacity > (usz)sz::max / (usz)DeltaMutationWireEntry::size) return false;
	usz add = capacity * (usz)DeltaMutationWireEntry::size;
	usz old_bytes = have * (usz)DeltaMutationWireEntry::size;
	if (self.reserve && !self.reserve(add, self.context)) return false;
	DeltaMutationWireEntry[]? pending = alloc::new_array_try(self.allocator, DeltaMutationWireEntry, (sz)capacity);
	if (catch pending)
	{
		if (self.release) self.release(add, self.context);
		self.failure = DELTA_REDUCTION_ALLOCATION_FAILED;
		return false;
	}
	DeltaMutationWireEntry[] grown = pending;
	for (usz id = 0; id < have; id++) grown[(sz)id] = self.wire_entries[(sz)id];
	for (usz id = have; id < capacity; id++)
	{
		grown[(sz)id] = { .published = INVALID_NET_REF, .before = INVALID_NET_REF, .before_a = INVALID_NET_REF, .before_b = INVALID_NET_REF, .next = stable_slot_arena::INVALID_SLOT_ID };
	}
	if (have) alloc::free(self.allocator, self.wire_entries);
	self.wire_entries = grown;
	if (self.release && old_bytes) self.release(old_bytes, self.context);
	assert(self.bytes >= old_bytes, "mutation journal byte accounting underflow");
	self.bytes = self.bytes - old_bytes + add;
	return true;
}

fn bool mutation_grow_interfaces(DeltaMutationJournal* self, usz capacity) @private
{
	usz have = (usz)self.interface_entries.len;
	if (capacity <= have) return true;
	if (capacity > (usz)sz::max / (usz)DeltaMutationInterfaceEntry::size) return false;
	usz add = capacity * (usz)DeltaMutationInterfaceEntry::size;
	usz old_bytes = have * (usz)DeltaMutationInterfaceEntry::size;
	if (self.reserve && !self.reserve(add, self.context)) return false;
	DeltaMutationInterfaceEntry[]? pending = alloc::new_array_try(self.allocator, DeltaMutationInterfaceEntry, (sz)capacity);
	if (catch pending)
	{
		if (self.release) self.release(add, self.context);
		self.failure = DELTA_REDUCTION_ALLOCATION_FAILED;
		return false;
	}
	DeltaMutationInterfaceEntry[] grown = pending;
	for (usz id = 0; id < have; id++) grown[(sz)id] = self.interface_entries[(sz)id];
	for (usz id = have; id < capacity; id++)
	{
		grown[(sz)id] = { .published = INVALID_NET_REF, .before = INVALID_NET_REF, .before_a = INVALID_NET_REF, .before_b = INVALID_NET_REF, .next = stable_slot_arena::INVALID_SLOT_ID };
	}
	if (have) alloc::free(self.allocator, self.interface_entries);
	self.interface_entries = grown;
	if (self.release && old_bytes) self.release(old_bytes, self.context);
	assert(self.bytes >= old_bytes, "mutation journal byte accounting underflow");
	self.bytes = self.bytes - old_bytes + add;
	return true;
}

// Grow args are ABSOLUTE required slot capacities, never additions. Kinds
// already at or above the request are left alone; grow never shrinks. Usable
// on a bound journal at quiescence, including inside an active coordinator
// batch before mutation/worker claims, but never while draining.
fn bool DeltaMutationJournal.grow(&self, usz nodes, usz ports, usz wires, usz interfaces)
{
	if (!self)
	{
		return false;
	}
	if (!self.allocator || !self.net)
	{
		mutation_fail(self, DELTA_REDUCTION_RULE_ERROR);
		return false;
	}
	if (self.draining)
	{
		mutation_fail(self, DELTA_REDUCTION_RULE_ERROR);
		return false;
	}
	if (self.active && self.net.mutations != self)
	{
		mutation_fail(self, DELTA_REDUCTION_RULE_ERROR);
		return false;
	}
	if (!mutation_grow_nodes(self, nodes) || !mutation_grow_ports(self, ports)
		|| !mutation_grow_wires(self, wires) || !mutation_grow_interfaces(self, interfaces))
	{
		if (self.failure != DELTA_REDUCTION_ALLOCATION_FAILED) self.failure = DELTA_REDUCTION_METADATA_LIMIT;
		return false;
	}
	self.failure = DELTA_REDUCTION_DONE;
	return true;
}

// Reserve a new epoch and open one coordinator batch. Refuses epoch
// exhaustion without mutating the graph, and refuses a new batch while
// delivery from the previous batch is still pending.
fn bool DeltaMutationJournal.begin(&self)
{
	if (!self)
	{
		return false;
	}
	if (!self.allocator || !self.net)
	{
		mutation_fail(self, DELTA_REDUCTION_RULE_ERROR);
		return false;
	}
	if (self.draining || self.active || self.net.mutations)
	{
		mutation_fail(self, DELTA_REDUCTION_RULE_ERROR);
		return false;
	}
	if (self.pending_count)
	{
		mutation_fail(self, DELTA_REDUCTION_BLOCKED);
		return false;
	}
	if (self.epoch == ulong::max)
	{
		mutation_fail(self, DELTA_REDUCTION_METADATA_LIMIT);
		return false;
	}
	self.epoch++;
	self.active = true;
	self.cancelled = false;
	self.net.mutations = self;
	self.failure = DELTA_REDUCTION_DONE;
	return true;
}

// Decide whether a touched slot publishes. A birth and deletion wholly inside
// the batch emits nothing; any identity/link change or an explicit stamp
// publishes with the batch epoch, including same-generation value changes and
// retired-and-reused slots (old and new generations in one record).
fn bool mutation_should_emit(
	NetRef before, NetRef before_a, NetRef before_b,
	NetRef after, NetRef after_a, NetRef after_b,
	bool value_changed
) @private
{
	if (before == INVALID_NET_REF && after == INVALID_NET_REF) return false;
	if (!value_changed && before == after && before_a == after_a && before_b == after_b) return false;
	return true;
}

fn bool DeltaMutationJournal.finish(&self, bool successful)
{
	if (!self || !self.allocator || !self.net) return false;
	if (!self.active || self.draining || self.net.mutations != self)
	{
		mutation_fail(self, DELTA_REDUCTION_RULE_ERROR);
		return false;
	}
	Net* net = self.net;
	ulong epoch = self.epoch;
	// Nodes.
	SlotId id = self.dirty_nodes.load();
	self.dirty_nodes.store(stable_slot_arena::INVALID_SLOT_ID);
	while (id != stable_slot_arena::INVALID_SLOT_ID)
	{
		DeltaMutationNodeEntry* entry = &self.node_entries[(sz)(usz)id];
		assert(entry.dirty, "mutation journal dirty list reached a clean node entry");
		SlotId next = entry.next;
		NetRef after = INVALID_NET_REF;
		NetRef after_principal = INVALID_NET_REF;
		if (net.nodes.contains_id(id))
		{
			after = net.nodes.generation_ref(id);
			after_principal = mutation_node_principal(net.nodes.get_ref(after));
		}
		if (mutation_should_emit(entry.before, entry.before_a, entry.before_b, after, after_principal, INVALID_NET_REF, true))
		{
			entry.pending = {
				.kind = MUTATION_NODE,
				.before = entry.before,
				.after = after,
				.before_version = entry.published_version,
				.version = epoch,
				.before_a = entry.before_a,
				.before_b = entry.before_b,
				.after_a = after_principal,
				.after_b = INVALID_NET_REF,
				.successful = successful,
			};
			entry.next = self.pending_node_head;
			self.pending_node_head = id;
			entry.on_pending = true;
			self.pending_count++;
			entry.published = after;
			entry.published_version = epoch;
		}
		entry.before = INVALID_NET_REF;
		entry.before_a = INVALID_NET_REF;
		entry.before_b = INVALID_NET_REF;
		entry.dirty = false;
		if (!entry.on_pending) entry.next = stable_slot_arena::INVALID_SLOT_ID;
		id = next;
	}
	// Ports.
	id = self.dirty_ports.load();
	self.dirty_ports.store(stable_slot_arena::INVALID_SLOT_ID);
	while (id != stable_slot_arena::INVALID_SLOT_ID)
	{
		DeltaMutationPortEntry* entry = &self.port_entries[(sz)(usz)id];
		assert(entry.dirty, "mutation journal dirty list reached a clean port entry");
		SlotId next = entry.next;
		NetRef after = INVALID_NET_REF;
		NetRef after_node = INVALID_NET_REF;
		NetRef after_wire = INVALID_NET_REF;
		bool role_changed = false;
		if (net.ports.contains_id(id))
		{
			after = net.ports.generation_ref(id);
			Port* value = net.ports.get_ref(after);
			after_node = value.node_id;
			after_wire = value.wire_id;
			if (entry.before == after)
			{
				role_changed = entry.before_polarity != value.polarity
					|| entry.before_slot.type != value.slot.type
					|| entry.before_slot.properties.has_value != value.slot.properties.has_value
					|| (value.slot.properties.has_value && entry.before_slot.properties.has_value
						&& (entry.before_slot.properties.value.position != value.slot.properties.value.position
							|| entry.before_slot.properties.value.delta_level != value.slot.properties.value.delta_level));
			}
		}
		if (mutation_should_emit(entry.before, entry.before_a, entry.before_b, after, after_node, after_wire, role_changed))
		{
			entry.pending = {
				.kind = MUTATION_PORT,
				.before = entry.before,
				.after = after,
				.before_version = entry.published_version,
				.version = epoch,
				.before_a = entry.before_a,
				.before_b = entry.before_b,
				.after_a = after_node,
				.after_b = after_wire,
				.successful = successful,
			};
			entry.next = self.pending_port_head;
			self.pending_port_head = id;
			entry.on_pending = true;
			self.pending_count++;
			entry.published = after;
			entry.published_version = epoch;
		}
		entry.before = INVALID_NET_REF;
		entry.before_a = INVALID_NET_REF;
		entry.before_b = INVALID_NET_REF;
		entry.dirty = false;
		if (!entry.on_pending) entry.next = stable_slot_arena::INVALID_SLOT_ID;
		id = next;
	}
	// Wires.
	id = self.dirty_wires.load();
	self.dirty_wires.store(stable_slot_arena::INVALID_SLOT_ID);
	while (id != stable_slot_arena::INVALID_SLOT_ID)
	{
		DeltaMutationWireEntry* entry = &self.wire_entries[(sz)(usz)id];
		assert(entry.dirty, "mutation journal dirty list reached a clean wire entry");
		SlotId next = entry.next;
		NetRef after = INVALID_NET_REF;
		NetRef after_a = INVALID_NET_REF;
		NetRef after_b = INVALID_NET_REF;
		if (net.wires.contains_id(id))
		{
			after = net.wires.generation_ref(id);
			Wire* value = net.wires.get_ref(after);
			after_a = value.a;
			after_b = value.b;
		}
		if (mutation_should_emit(entry.before, entry.before_a, entry.before_b, after, after_a, after_b, false))
		{
			entry.pending = {
				.kind = MUTATION_WIRE,
				.before = entry.before,
				.after = after,
				.before_version = entry.published_version,
				.version = epoch,
				.before_a = entry.before_a,
				.before_b = entry.before_b,
				.after_a = after_a,
				.after_b = after_b,
				.successful = successful,
			};
			entry.next = self.pending_wire_head;
			self.pending_wire_head = id;
			entry.on_pending = true;
			self.pending_count++;
			entry.published = after;
			entry.published_version = epoch;
		}
		entry.before = INVALID_NET_REF;
		entry.before_a = INVALID_NET_REF;
		entry.before_b = INVALID_NET_REF;
		entry.dirty = false;
		if (!entry.on_pending) entry.next = stable_slot_arena::INVALID_SLOT_ID;
		id = next;
	}
	// Interfaces.
	id = self.dirty_interfaces.load();
	self.dirty_interfaces.store(stable_slot_arena::INVALID_SLOT_ID);
	while (id != stable_slot_arena::INVALID_SLOT_ID)
	{
		DeltaMutationInterfaceEntry* entry = &self.interface_entries[(sz)(usz)id];
		assert(entry.dirty, "mutation journal dirty list reached a clean interface entry");
		SlotId next = entry.next;
		NetRef after = INVALID_NET_REF;
		NetRef after_port = INVALID_NET_REF;
		if (net.interfaces.contains_id(id))
		{
			after = net.interfaces.generation_ref(id);
			after_port = net.interfaces.get_ref(after).port;
		}
		if (mutation_should_emit(entry.before, entry.before_a, entry.before_b, after, after_port, INVALID_NET_REF, true))
		{
			entry.pending = {
				.kind = MUTATION_INTERFACE,
				.before = entry.before,
				.after = after,
				.before_version = entry.published_version,
				.version = epoch,
				.before_a = entry.before_a,
				.before_b = entry.before_b,
				.after_a = after_port,
				.after_b = INVALID_NET_REF,
				.successful = successful,
			};
			entry.next = self.pending_interface_head;
			self.pending_interface_head = id;
			entry.on_pending = true;
			self.pending_count++;
			entry.published = after;
			entry.published_version = epoch;
		}
		entry.before = INVALID_NET_REF;
		entry.before_a = INVALID_NET_REF;
		entry.before_b = INVALID_NET_REF;
		entry.dirty = false;
		if (!entry.on_pending) entry.next = stable_slot_arena::INVALID_SLOT_ID;
		id = next;
	}
	self.active = false;
	net.mutations = null;
	self.failure = DELTA_REDUCTION_DONE;
	return true;
}

// Deliver pending publications to a synchronous sink at a stable boundary:
// no worker claims and no arena coordinator leases may be held. The sink
// borrows each change only for the call and must not mutate or reenter the
// journal. true acknowledges (removed exactly once); false retains that
// record and every remaining record for a later drain. Reentrant drain is
// rejected: the borrowed entry is live inside the callback.
fn bool DeltaMutationJournal.drain(&self, DeltaMutationSink sink, void* context)
{
	if (!self || !self.allocator || !self.net) return false;
	if (!sink || self.active || self.draining || self.net.mutations)
	{
		mutation_fail(self, DELTA_REDUCTION_RULE_ERROR);
		return false;
	}
	if (!self.pending_count)
	{
		self.failure = DELTA_REDUCTION_DONE;
		return true;
	}
	self.draining = true;
	SlotId* link = &self.pending_node_head;
	while (*link != stable_slot_arena::INVALID_SLOT_ID)
	{
		DeltaMutationNodeEntry* entry = &self.node_entries[(sz)(usz)*link];
		assert(entry.on_pending, "mutation journal pending list reached a non-pending node entry");
		if (!sink(self.net, &entry.pending, context))
		{
			self.draining = false;
			self.failure = DELTA_REDUCTION_BLOCKED;
			return false;
		}
		*link = entry.next;
		entry.next = stable_slot_arena::INVALID_SLOT_ID;
		entry.on_pending = false;
		assert(self.pending_count > 0, "mutation journal pending count underflow");
		self.pending_count--;
	}
	link = &self.pending_port_head;
	while (*link != stable_slot_arena::INVALID_SLOT_ID)
	{
		DeltaMutationPortEntry* entry = &self.port_entries[(sz)(usz)*link];
		assert(entry.on_pending, "mutation journal pending list reached a non-pending port entry");
		if (!sink(self.net, &entry.pending, context))
		{
			self.draining = false;
			self.failure = DELTA_REDUCTION_BLOCKED;
			return false;
		}
		*link = entry.next;
		entry.next = stable_slot_arena::INVALID_SLOT_ID;
		entry.on_pending = false;
		assert(self.pending_count > 0, "mutation journal pending count underflow");
		self.pending_count--;
	}
	link = &self.pending_wire_head;
	while (*link != stable_slot_arena::INVALID_SLOT_ID)
	{
		DeltaMutationWireEntry* entry = &self.wire_entries[(sz)(usz)*link];
		assert(entry.on_pending, "mutation journal pending list reached a non-pending wire entry");
		if (!sink(self.net, &entry.pending, context))
		{
			self.draining = false;
			self.failure = DELTA_REDUCTION_BLOCKED;
			return false;
		}
		*link = entry.next;
		entry.next = stable_slot_arena::INVALID_SLOT_ID;
		entry.on_pending = false;
		assert(self.pending_count > 0, "mutation journal pending count underflow");
		self.pending_count--;
	}
	link = &self.pending_interface_head;
	while (*link != stable_slot_arena::INVALID_SLOT_ID)
	{
		DeltaMutationInterfaceEntry* entry = &self.interface_entries[(sz)(usz)*link];
		assert(entry.on_pending, "mutation journal pending list reached a non-pending interface entry");
		if (!sink(self.net, &entry.pending, context))
		{
			self.draining = false;
			self.failure = DELTA_REDUCTION_BLOCKED;
			return false;
		}
		*link = entry.next;
		entry.next = stable_slot_arena::INVALID_SLOT_ID;
		entry.on_pending = false;
		assert(self.pending_count > 0, "mutation journal pending count underflow");
		self.pending_count--;
	}
	self.draining = false;
	self.failure = DELTA_REDUCTION_DONE;
	return true;
}

// Read a published version without following payload pointers. Reads are valid
// during stable delivery, but never certify a partially mutated active batch.
fn bool DeltaMutationJournal.stamp(&self, DeltaMutationKind kind, NetRef reference, ulong* version)
{
	if (!self || !self.allocator || !self.net || !version || self.active
		|| self.cancelled || reference == INVALID_NET_REF) return false;
	usz index = (usz)reference.id;
	switch (kind)
	{
	case MUTATION_NODE:
		if (index >= self.node_entries.len || self.node_entries[index].published != reference
			|| !self.net.nodes.contains_ref(reference)) return false;
		*version = self.node_entries[index].published_version;
		return true;
	case MUTATION_PORT:
		if (index >= self.port_entries.len || self.port_entries[index].published != reference
			|| !self.net.ports.contains_ref(reference)) return false;
		*version = self.port_entries[index].published_version;
		return true;
	case MUTATION_WIRE:
		if (index >= self.wire_entries.len || self.wire_entries[index].published != reference
			|| !self.net.wires.contains_ref(reference)) return false;
		*version = self.wire_entries[index].published_version;
		return true;
	case MUTATION_INTERFACE:
		if (index >= self.interface_entries.len || self.interface_entries[index].published != reference
			|| !self.net.interfaces.contains_ref(reference)) return false;
		*version = self.interface_entries[index].published_version;
		return true;
	default: return false;
	}
}

fn bool DeltaMutationJournal.has_changes(&self)
{
	return self.active && (self.dirty_nodes.load() != stable_slot_arena::INVALID_SLOT_ID
		|| self.dirty_ports.load() != stable_slot_arena::INVALID_SLOT_ID
		|| self.dirty_wires.load() != stable_slot_arena::INVALID_SLOT_ID
		|| self.dirty_interfaces.load() != stable_slot_arena::INVALID_SLOT_ID);
}

// Explicit final-teardown cancellation. Cannot race an active batch or a
// drain; revokes pending delivery while keeping admitted capacity charged.
fn bool DeltaMutationJournal.cancel(&self)
{
	if (!self || !self.allocator || !self.net) return false;
	if (self.active || self.draining || self.net.mutations)
	{
		mutation_fail(self, DELTA_REDUCTION_RULE_ERROR);
		return false;
	}
	SlotId id = self.pending_node_head;
	while (id != stable_slot_arena::INVALID_SLOT_ID)
	{
		DeltaMutationNodeEntry* entry = &self.node_entries[(sz)(usz)id];
		id = entry.next;
		entry.next = stable_slot_arena::INVALID_SLOT_ID;
		entry.on_pending = false;
	}
	id = self.pending_port_head;
	while (id != stable_slot_arena::INVALID_SLOT_ID)
	{
		DeltaMutationPortEntry* entry = &self.port_entries[(sz)(usz)id];
		id = entry.next;
		entry.next = stable_slot_arena::INVALID_SLOT_ID;
		entry.on_pending = false;
	}
	id = self.pending_wire_head;
	while (id != stable_slot_arena::INVALID_SLOT_ID)
	{
		DeltaMutationWireEntry* entry = &self.wire_entries[(sz)(usz)id];
		id = entry.next;
		entry.next = stable_slot_arena::INVALID_SLOT_ID;
		entry.on_pending = false;
	}
	id = self.pending_interface_head;
	while (id != stable_slot_arena::INVALID_SLOT_ID)
	{
		DeltaMutationInterfaceEntry* entry = &self.interface_entries[(sz)(usz)id];
		id = entry.next;
		entry.next = stable_slot_arena::INVALID_SLOT_ID;
		entry.on_pending = false;
	}
	self.pending_node_head = stable_slot_arena::INVALID_SLOT_ID;
	self.pending_port_head = stable_slot_arena::INVALID_SLOT_ID;
	self.pending_wire_head = stable_slot_arena::INVALID_SLOT_ID;
	self.pending_interface_head = stable_slot_arena::INVALID_SLOT_ID;
	self.pending_count = 0;
	self.cancelled = true;
	self.failure = DELTA_REDUCTION_DONE;
	return true;
}

// Free owned arrays before refunding their charge. Refuses an active batch,
// a drain, or un-cancelled pending work. Double deinit is a no-op that
// refunds nothing twice; the zeroed journal reads back failure DONE.
fn bool DeltaMutationJournal.deinit(&self)
{
	if (!self) return false;
	if (!self.allocator) return true;
	if (!self.net) return false;
	if (self.active || self.draining || self.net.mutations || (self.pending_count && !self.cancelled))
	{
		mutation_fail(self, DELTA_REDUCTION_RULE_ERROR);
		return false;
	}
	Allocator allocator = self.allocator;
	usz bytes = self.bytes;
	if (self.node_entries.len) alloc::free(allocator, self.node_entries);
	if (self.port_entries.len) alloc::free(allocator, self.port_entries);
	if (self.wire_entries.len) alloc::free(allocator, self.wire_entries);
	if (self.interface_entries.len) alloc::free(allocator, self.interface_entries);
	if (self.release && bytes) self.release(bytes, self.context);
	*self = { };
	return true;
}

// Record-only touch helpers. No active borrowed journal means no-op. Existing
// records must be touched BEFORE the real mutation or free; births must be
// touched after the successful push/spend. Never touch a stale generation
// (notably on a failed erase): stale and unadmitted touches are internal
// assertion failures. A second touch of the same entry in one batch keeps the
// first-before snapshot.
fn void net_mutation_touch_node(Net* net, NetRef reference)
{
	if (!net) return;
	DeltaMutationJournal* journal = net.mutations;
	if (!journal || !journal.active || journal.draining) return;
	assert(journal.net == net, "mutation journal owner mismatch on node touch");
	usz index = (usz)reference.id;
	assert(index < (usz)journal.node_entries.len, "mutation touch without pre-admitted node capacity");
	assert(net.nodes.contains_ref(reference), "mutation touch of a stale node generation");
	DeltaMutationNodeEntry* entry = &journal.node_entries[(sz)index];
	if (entry.dirty) return;
	if (entry.published == INVALID_NET_REF)
	{
		entry.before = INVALID_NET_REF;
		entry.before_a = INVALID_NET_REF;
		entry.before_b = INVALID_NET_REF;
	}
	else
	{
		assert(entry.published == reference, "unrecorded published node retirement before reuse");
		entry.before = reference;
		entry.before_a = mutation_node_principal(net.nodes.get_ref(reference));
		entry.before_b = INVALID_NET_REF;
	}
	mutation_mark_dirty(&journal.dirty_nodes, reference.id, &entry.next, &entry.dirty);
}

fn void net_mutation_touch_port(Net* net, NetRef reference)
{
	if (!net) return;
	DeltaMutationJournal* journal = net.mutations;
	if (!journal || !journal.active || journal.draining) return;
	assert(journal.net == net, "mutation journal owner mismatch on port touch");
	usz index = (usz)reference.id;
	assert(index < (usz)journal.port_entries.len, "mutation touch without pre-admitted port capacity");
	assert(net.ports.contains_ref(reference), "mutation touch of a stale port generation");
	DeltaMutationPortEntry* entry = &journal.port_entries[(sz)index];
	if (entry.dirty) return;
	if (entry.published == INVALID_NET_REF)
	{
		entry.before = INVALID_NET_REF;
		entry.before_a = INVALID_NET_REF;
		entry.before_b = INVALID_NET_REF;
	}
	else
	{
		assert(entry.published == reference, "unrecorded published port retirement before reuse");
		Port* value = net.ports.get_ref(reference);
		entry.before = reference;
		entry.before_a = value.node_id;
		entry.before_b = value.wire_id;
		entry.before_slot = value.slot;
		entry.before_polarity = value.polarity;
	}
	mutation_mark_dirty(&journal.dirty_ports, reference.id, &entry.next, &entry.dirty);
}

fn void net_mutation_touch_wire(Net* net, NetRef reference)
{
	if (!net) return;
	DeltaMutationJournal* journal = net.mutations;
	if (!journal || !journal.active || journal.draining) return;
	assert(journal.net == net, "mutation journal owner mismatch on wire touch");
	usz index = (usz)reference.id;
	assert(index < (usz)journal.wire_entries.len, "mutation touch without pre-admitted wire capacity");
	assert(net.wires.contains_ref(reference), "mutation touch of a stale wire generation");
	DeltaMutationWireEntry* entry = &journal.wire_entries[(sz)index];
	if (entry.dirty) return;
	if (entry.published == INVALID_NET_REF)
	{
		entry.before = INVALID_NET_REF;
		entry.before_a = INVALID_NET_REF;
		entry.before_b = INVALID_NET_REF;
	}
	else
	{
		assert(entry.published == reference, "unrecorded published wire retirement before reuse");
		Wire* value = net.wires.get_ref(reference);
		entry.before = reference;
		entry.before_a = value.a;
		entry.before_b = value.b;
	}
	mutation_mark_dirty(&journal.dirty_wires, reference.id, &entry.next, &entry.dirty);
}

fn void net_mutation_touch_interface(Net* net, NetRef reference)
{
	if (!net) return;
	DeltaMutationJournal* journal = net.mutations;
	if (!journal || !journal.active || journal.draining) return;
	assert(journal.net == net, "mutation journal owner mismatch on interface touch");
	usz index = (usz)reference.id;
	assert(index < (usz)journal.interface_entries.len, "mutation touch without pre-admitted interface capacity");
	assert(net.interfaces.contains_ref(reference), "mutation touch of a stale interface generation");
	DeltaMutationInterfaceEntry* entry = &journal.interface_entries[(sz)index];
	if (entry.dirty) return;
	if (entry.published == INVALID_NET_REF)
	{
		entry.before = INVALID_NET_REF;
		entry.before_a = INVALID_NET_REF;
		entry.before_b = INVALID_NET_REF;
	}
	else
	{
		assert(entry.published == reference, "unrecorded published interface retirement before reuse");
		entry.before = reference;
		entry.before_a = net.interfaces.get_ref(reference).port;
		entry.before_b = INVALID_NET_REF;
	}
	mutation_mark_dirty(&journal.dirty_interfaces, reference.id, &entry.next, &entry.dirty);
}

// Pre-admit notification capacity before the corresponding graph mutation.
// With no borrowed active journal this is a no-op true. Otherwise predicts
// each final high-water mark as next_id + max(pushes - free_count, 0) with
// checked arithmetic and grows to those absolute capacities. Detached
// reservation slots already removed from future charging are covered by
// calling with all zero counts, which grows to the current next_id marks.
fn bool net_mutation_reserve_growth(Net* net, usz nodes, usz ports, usz wires, usz interfaces = 0)
{
	if (!net) return true;
	DeltaMutationJournal* journal = net.mutations;
	if (!journal || !journal.active || journal.draining) return true;
	assert(journal.net == net, "mutation journal owner mismatch on reserve growth");
	usz extra_nodes = nodes > net.nodes.free_count ? nodes - net.nodes.free_count : 0;
	usz extra_ports = ports > net.ports.free_count ? ports - net.ports.free_count : 0;
	usz extra_wires = wires > net.wires.free_count ? wires - net.wires.free_count : 0;
	usz extra_interfaces = interfaces > net.interfaces.free_count ? interfaces - net.interfaces.free_count : 0;
	if (extra_nodes > ulong::max - (ulong)net.nodes.next_id
		|| extra_ports > ulong::max - (ulong)net.ports.next_id
		|| extra_wires > ulong::max - (ulong)net.wires.next_id
		|| extra_interfaces > ulong::max - (ulong)net.interfaces.next_id)
	{
		mutation_fail(journal, DELTA_REDUCTION_METADATA_LIMIT);
		return false;
	}
	return journal.grow(
		(usz)((ulong)net.nodes.next_id + extra_nodes),
		(usz)((ulong)net.ports.next_id + extra_ports),
		(usz)((ulong)net.wires.next_id + extra_wires),
		(usz)((ulong)net.interfaces.next_id + extra_interfaces)
	);
}
