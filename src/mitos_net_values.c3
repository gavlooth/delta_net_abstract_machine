module delta_net_abstract_machine;

import delta_net_abstract_machine::mitos;
import delta_net_abstract_machine::mitos_storage;
import delta_net_abstract_machine::stable_slot_arena;
import std::io;
import libc;

const usz DELTA_NET_MAX_ALTERNATIVES = 65_536;
const usz DELTA_NET_MAX_ASSIGNMENTS = 1_024;
const usz DELTA_NET_MAX_FORMAT_BYTES = 1024 * 1024;

enum DeltaNetReadiness
{
	DELTA_NET_READY,
	DELTA_NET_BLOCKED,
	DELTA_NET_INVALID,
	DELTA_NET_RESOURCE_EXHAUSTED,
}

struct DeltaNetTraversalFrame
{
	NetRef value;
	usz child;
}

struct DeltaNetTraversal
{
	Allocator allocator;
	DeltaNetTraversalFrame[] frames;
	usz used;
	usz bytes;
	DeltaWorkspaceReserve reserve;
	DeltaWorkspaceRelease release;
	void* context;
}

fn bool DeltaNetTraversal.init(
	&self, DeltaNetRuntime* runtime, usz capacity
)
{
	*self = {};
	if (!runtime || !runtime.net || !runtime.allocator) return false;
	if (!capacity) capacity = 1;
	if (capacity > (usz)sz::max / (usz)DeltaNetTraversalFrame::size) return false;
	self.allocator = runtime.allocator;
	self.reserve = runtime.execution ? &delta_net_reserve_execution_workspace : null;
	self.release = runtime.execution ? &delta_net_release_execution_workspace : null;
	self.context = runtime.execution;
	self.bytes = capacity * (usz)DeltaNetTraversalFrame::size;
	if (self.reserve && !self.reserve(self.bytes, self.context))
	{
		*self = {};
		return false;
	}
	DeltaNetTraversalFrame[]? frames = alloc::new_array_try(
		self.allocator, DeltaNetTraversalFrame, (sz)capacity);
	if (catch frames)
	{
		if (self.release) self.release(self.bytes, self.context);
		*self = {};
		return false;
	}
	self.frames = frames;
	return true;
}

fn void DeltaNetTraversal.deinit(&self)
{
	if (self.frames.ptr) alloc::free(self.allocator, self.frames);
	if (self.release && self.bytes) self.release(self.bytes, self.context);
	*self = {};
}

fn usz delta_net_value_children(Net* net, NetRef value, NetRef[]* children) @private
{
	Node* node = net.nodes.get_ref(value);
	if (node.type == REPLICATOR)
	{
		*children = node.agent.replicator.auxiliaries;
		return (*children).len;
	}
	switch (node.type)
	{
	case CONSTRUCTOR_AGENT:
	case ARRAY_AGENT:
	case NET_HANDLER_SCOPE_AGENT:
	case NET_RESUMPTION_AGENT:
	case NET_BRANCH_AGENT:
		*children = node.agent.practical.auxiliaries;
	case NET_FUNCTION_AGENT:
		*children = node.agent.practical.auxiliaries[1..];
	default:
		*children = {};
	}
	return (*children).len;
}

fn NetRef delta_net_peer(Net* net, NetRef port)
{
 if (!net) { return INVALID_NET_REF; }
 Port* p = net.ports.find_ref(port);
 if (!p) { return INVALID_NET_REF; }
 Wire* w = net.wires.find_ref(p.wire_id);
 if (!w) { return INVALID_NET_REF; }
 NetRef peer = w.a == port ? w.b : w.b == port ? w.a : INVALID_NET_REF;
 Port* other = net.ports.find_ref(peer);
 if (!other || other.wire_id != p.wire_id) { return INVALID_NET_REF; }
 return peer;
}

fn bool delta_net_is_value(Net* net, NetRef reference)
{
 if (!net) { return false; }
 Node* n = net.nodes.find_ref(reference);
 if (!n) { return false; }
 switch (n.type)
 {
 case I64_AGENT:
 case STRING_AGENT:
 case TYPE_VALUE_AGENT: return !n.agent.practical.auxiliaries.len;
 case CONSTRUCTOR_AGENT:
 case ARRAY_AGENT: return true;
 case NET_FUNCTION_AGENT: return n.agent.practical.auxiliaries.len >= 1;
 case NET_HANDLER_SCOPE_AGENT:
 case NET_RESUMPTION_AGENT: return true;
 case NET_BRANCH_AGENT: return n.agent.practical.auxiliaries.len == 1 && n.agent.practical.payload > 0;
 case NET_CELL_AGENT: return true;
 case NET_ITERATION_CURSOR_AGENT: return true;
 case REPLICATOR: return n.agent.replicator.observable;
 default: return false;
 }
}

fn NetRef delta_net_value_at(Net* net, NetRef input_port)
{
 NetRef peer = delta_net_peer(net, input_port);
 if (peer == INVALID_NET_REF) { return INVALID_NET_REF; }
 Port* p = net.ports.get_ref(peer);
 if (p.slot.type != PRINCIPAL || p.polarity != PARENT || !delta_net_is_value(net, p.node_id)) { return INVALID_NET_REF; }
 return p.node_id;
}

fn void delta_net_fail(DeltaNetRuntime* runtime, String message, uint span = 0)
{
 if (!runtime || runtime.failed) { return; }
 runtime.failed = true;
 mitos::MitosSpan location;
 if (runtime.program && span && span <= runtime.program.spans.len) { location = runtime.program.spans[span - 1]; }
 if (runtime.execution)
 {
  (void)runtime.diagnostic.init_admitted(runtime.allocator, message, location,
   &delta_net_reserve_diagnostic, &delta_net_release_execution_workspace,
   runtime.execution);
 }
 else { runtime.diagnostic.init(runtime.allocator, message, location); }
}

fn bool delta_net_reserve_diagnostic(usz bytes, void* context) @private
{
 // Error reporting is allowed after runtime.failed has closed graph mutation.
 return ((DeltaNetExecution*)context).reserve_reservation_budget(bytes);
}

fn bool delta_net_move_port(Net* net, NetRef from, NetRef to)
{
 if (!net || from == to || !net.ports.contains_ref(from) || !net.ports.contains_ref(to)) return false;
 Port* a = net.ports.get_ref(from);
 Port* b = net.ports.get_ref(to);
 if (a.polarity != b.polarity || net.wires.contains_ref(b.wire_id)
  || delta_net_peer(net, from) == INVALID_NET_REF) return false;
 // Admission precedes mutation: borrow is record-only and never observes
 // partial wire state, so touches below stay ordered identity records.
 if (!net_mutation_reserve_growth(net, 0, 0, 0)) return false;
 NetRef wire_id = a.wire_id;
 net_mutation_touch_wire(net, wire_id);
 net_mutation_touch_port(net, from);
 net_mutation_touch_port(net, to);
 Wire* wire = net.wires.get_ref(a.wire_id);
 if (wire.a == from) { wire.a = to; } else { wire.b = to; }
 b.wire_id = a.wire_id; a.wire_id = INVALID_NET_REF;
 return true;
}

fn NetRef delta_net_new_agent(DeltaNetRuntime* runtime, AgentType type, usz arity,
 uint type_id = 0, long payload = 0, usz descriptor = 0,
 DeltaNetStage* owner = null)
{
 Net* net = runtime.net;
 if (owner && !delta_net_stage_precharge_growth(owner, 1, arity + 1, 0))
 {
  delta_net_fail(runtime, "Could not precharge Delta value agent");
  return INVALID_NET_REF;
 }
 // Journal growth is pre-admitted before arena reservation so a sibling
 // delivery refusal blocks the mutation instead of stranding arena capacity.
 if (!net_mutation_reserve_growth(net, 1, arity + 1, 0))
 { delta_net_fail(runtime, "Could not reserve Delta value agent"); return INVALID_NET_REF; }
 if (!is_practical_agent_type(type) || arity > DELTA_NET_MAX_ALTERNATIVES + 3
  || !net.nodes.try_reserve(1) || !net.ports.try_reserve(arity + 1))
 {
  delta_net_fail(runtime, "Could not reserve Delta value agent");
  return INVALID_NET_REF;
 }
 NetRef[]? allocation = alloc::new_array_try(mem, NetRef, (sz)arity);
 if (catch allocation) { delta_net_fail(runtime, "Could not allocate Delta value ports"); return INVALID_NET_REF; }
 NetRef[] auxiliaries = allocation;
 NetRef result = net.nodes.push({ .type = type, .agent = { .practical = {
  .auxiliaries = auxiliaries, .type_id = type_id, .payload = payload,
  .descriptor = descriptor, .storage = mitos_storage::INVALID_STORAGE_HANDLE,
 } } });
 PracticalAgent* p = &net.nodes.get_ref(result).agent.practical;
 Polarity polarity = type == NET_DEMAND_AGENT ? CHILD : PARENT;
 NetRef principal_birth = net.ports.push({ .node_id = result, .wire_id = INVALID_NET_REF,
  .slot = { .type = PRINCIPAL }, .polarity = polarity });
 // Births touch after the successful push: private until publication, so the
 // journal snapshots before=INVALID and the reducer reads the final after.
 net_mutation_touch_node(net, result);
 net_mutation_touch_port(net, principal_birth);
 p.principal = principal_birth;
 foreach (i, &aux : auxiliaries)
 {
  *aux = net.ports.push({ .node_id = result, .wire_id = INVALID_NET_REF,
   .slot = { .type = AUXILIARY, .properties = { .has_value = true,
    .value = { .position = (usz)i } } }, .polarity = opposite_polarity(polarity) });
  net_mutation_touch_port(net, *aux);
 }
 net_account_node_references_allocate(net, net.nodes.get_ref(result), arity);
 return result;
}

fn NetRef delta_net_new_eraser(DeltaNetRuntime* runtime, Polarity polarity = CHILD,
 DeltaNetStage* owner = null)
{
 if (owner && !delta_net_stage_precharge_growth(owner, 1, 1, 0))
 { delta_net_fail(runtime, "Could not precharge Delta eraser"); return INVALID_NET_REF; }
 // Birth recording lives in Core new_eraser; pre-admit here so refusal
 // precedes arena reservation and preserves existing rollback ownership.
 if (!net_mutation_reserve_growth(runtime.net, 1, 1, 0)
  || !runtime.net.nodes.try_reserve(1) || !runtime.net.ports.try_reserve(1))
 {
  delta_net_fail(runtime, "Could not reserve Delta eraser"); return INVALID_NET_REF;
 }
 return new_eraser(runtime.net, polarity);
}

fn NetRef delta_net_new_fan(DeltaNetRuntime* runtime, Polarity polarity = PARENT,
 DeltaNetStage* owner = null)
{
 if (owner && !delta_net_stage_precharge_growth(owner, 1, 3, 0))
 { delta_net_fail(runtime, "Could not precharge Delta fan"); return INVALID_NET_REF; }
 // Birth recording lives in Core new_fan; pre-admit here so refusal
 // precedes arena reservation and preserves existing rollback ownership.
 if (!net_mutation_reserve_growth(runtime.net, 1, 3, 0))
 { delta_net_fail(runtime, "Could not reserve Delta fan"); return INVALID_NET_REF; }
 if (!runtime.net.nodes.try_reserve(1) || !runtime.net.ports.try_reserve(3))
 {
  delta_net_fail(runtime, "Could not reserve Delta fan"); return INVALID_NET_REF;
 }
 return new_fan(runtime.net, polarity);
}

fn NetRef delta_net_new_replicator(DeltaNetRuntime* runtime, usz arity,
 Polarity polarity = CHILD, ulong level = 0, bool observable = false, ulong origin = 0,
 DeltaNetStage* owner = null)
{
 Net* net = runtime.net;
 if (arity > DELTA_NET_MAX_ALTERNATIVES + (usz)(observable ? 0 : 1)
  || (observable && (!arity || !origin || polarity != PARENT)))
 {
  delta_net_fail(runtime, "Invalid Delta replicator"); return INVALID_NET_REF;
 }
 if (owner && !delta_net_stage_precharge_growth(owner, 1, arity + 1, 0))
 { delta_net_fail(runtime, "Could not precharge Delta replicator"); return INVALID_NET_REF; }
 // Journal growth is pre-admitted before arena reservation; see delta_net_new_agent.
 if (!net_mutation_reserve_growth(net, 1, arity + 1, 0))
 { delta_net_fail(runtime, "Could not reserve Delta replicator"); return INVALID_NET_REF; }
 if (!net.nodes.try_reserve(1) || !net.ports.try_reserve(arity + 1))
 {
  delta_net_fail(runtime, "Could not reserve Delta replicator"); return INVALID_NET_REF;
 }
 NetRef[]? allocation = alloc::new_array_try(mem, NetRef, (sz)arity);
 if (catch allocation) { delta_net_fail(runtime, "Could not allocate Delta replicator ports"); return INVALID_NET_REF; }
 NetRef[] auxiliaries = allocation;
 NetRef result = net.nodes.push({ .type = REPLICATOR, .agent = { .replicator = {
  .auxiliaries = auxiliaries, .delta_level = level, .status = UNPAIRED,
  .observable = observable, .origin = origin,
 } } });
 Replicator* p = &net.nodes.get_ref(result).agent.replicator;
 NetRef principal_birth = net.ports.push({ .node_id = result, .wire_id = INVALID_NET_REF,
  .slot = { .type = PRINCIPAL }, .polarity = polarity });
 // Births touch after the successful push; see delta_net_new_agent.
 net_mutation_touch_node(net, result);
 net_mutation_touch_port(net, principal_birth);
 p.principal = principal_birth;
 foreach (i, &aux : auxiliaries)
 {
  *aux = net.ports.push({ .node_id = result, .wire_id = INVALID_NET_REF,
   .slot = { .type = AUXILIARY, .properties = { .has_value = true,
    .value = { .position = (usz)i } } }, .polarity = opposite_polarity(polarity) });
  net_mutation_touch_port(net, *aux);
 }
 net_account_node_references_allocate(net, net.nodes.get_ref(result), arity);
 return result;
}

fn NetRef delta_net_principal(Net* net, NetRef reference)
{
 Node* n = net.nodes.get_ref(reference);
 switch (n.type)
 {
 case FAN: return n.agent.fan.principal;
 case ERASER: return n.agent.eraser.principal;
 case REPLICATOR: return n.agent.replicator.principal;
 default: return n.agent.practical.principal;
 }
}
// A bounded template owns its typed slot leases until commit or abort. The
// context is explicit: constructors never consult hidden thread-local state.
struct DeltaNetStageReservation
{
	stable_slot_arena::StableSlotReservationBinding{Node} node_binding;
	stable_slot_arena::StableSlotReservationBinding{Port} port_binding;
	stable_slot_arena::StableSlotReservationBinding{Wire} wire_binding;
	stable_slot_arena::StableSlotReservation{Node} nodes;
	stable_slot_arena::StableSlotReservation{Port} ports;
	stable_slot_arena::StableSlotReservation{Wire} wires;
	bool node_active;
	bool port_active;
	bool wire_active;
	bool node_coordinator_owned;
	bool port_coordinator_owned;
	bool wire_coordinator_owned;
	bool interface_coordinator_owned;
	bool observation_blocked;
	usz graph_bytes;
	usz graph_retained_bytes;
	usz graph_temporary_bytes;
	usz graph_growth_remaining;
	bool graph_committed;
}

enum DeltaNetRetirementStatus : char
{
	DELTA_RETIREMENT_STORAGE_PENDING,
	DELTA_RETIREMENT_STALE_GENERATION,
}

struct DeltaNetRetirementRecord
{
	NetRef reference;
	DeltaNetRetirementStatus status;
	bool claimed;
}
// Staging owns only fresh, disconnected nodes until its caller commits. It also
// makes storage-lease and auxiliary-vector allocation failure rollback exact.
struct DeltaNetStage
{
	DeltaNetRuntime* runtime;
	DeltaNetStageReservation* reservation;
	DeltaNetStageReservation owned_reservation;
	NetRef[] nodes;
	DeltaNetRetirementRecord[] retirement_records;
	usz used;
	usz retirement_used;
	usz retirement_bytes;
	usz node_list_bytes;
	usz retirement_slots_reserved;
	DeltaNetRetirementRecord retirement_overflow;
	bool retirement_overflow_active;
	bool committed;
	usz graph_bytes_precharged;
	usz metadata_bytes_precharged;
	bool owns_reservation;
	bool cleanup_ok;
}
// A non-null reservation is transferred to the stage; the stage owns release
// on commit or abort. Borrowed contexts must not be passed to this initializer.
fn bool delta_net_stage_precharge_growth(
	DeltaNetStage* stage, usz nodes, usz ports, usz wires, usz interfaces = 0
)
{
	if (!stage || !stage.runtime || !stage.runtime.execution) return true;
	if (stage.runtime.net)
	{
		// Detached reservation slots already passed coordinator admission:
		// transfer at current next_id with zero additional growth.
		usz rn = stage.reservation ? 0 : nodes;
		usz rp = stage.reservation ? 0 : ports;
		usz rw = stage.reservation ? 0 : wires;
		usz ri = stage.reservation ? 0 : interfaces;
		if (!net_mutation_reserve_growth(stage.runtime.net, rn, rp, rw, ri)) return false;
	}
	usz growth = stage.runtime.net.nodes.additional_retained_bytes(nodes);
	usz port_growth = stage.runtime.net.ports.additional_retained_bytes(ports);
	usz wire_growth = stage.runtime.net.wires.additional_retained_bytes(wires);
	usz interface_growth = stage.runtime.net.interfaces.additional_retained_bytes(interfaces);
	if (growth == usz::max || port_growth == usz::max || wire_growth == usz::max
		|| interface_growth == usz::max || port_growth > usz::max - growth
		|| wire_growth > usz::max - growth - port_growth
		|| interface_growth > usz::max - growth - port_growth - wire_growth)
	{ return false; }
	growth += port_growth + wire_growth + interface_growth;
	if (stage.reservation)
	{
		if (growth > stage.reservation.graph_growth_remaining) return false;
		stage.reservation.graph_growth_remaining -= growth;
		return true;
	}
	if (!growth) return true;
	if (!stage.runtime.execution.reserve_stage_graph_budget(growth)) return false;
	stage.graph_bytes_precharged += growth;
	return true;
}
fn bool DeltaNetStage.precharge_leaf(&self, DeltaLeafResult result){
	if (self.runtime && self.runtime.execution)
	{
		if (result.payload_bytes
			&& !self.runtime.execution.reserve_stage_graph_budget(result.payload_bytes))
		{ return false; }
		self.metadata_bytes_precharged += result.payload_bytes;
	}
	return delta_net_stage_precharge_growth(
		self, 0, result.ports, result.wires
	);
}
// on commit or abort. Borrowed contexts must not be passed to this initializer.
fn bool DeltaNetStage.init(
	&self, DeltaNetRuntime* runtime, usz capacity,
	DeltaNetStageReservation* reservation = null
){
	*self = { .runtime = runtime, .reservation = reservation,
		.owns_reservation = reservation != null, .cleanup_ok = true };
	bool initialized = false;
	defer
	{
		if (!initialized && self.owns_reservation && self.reservation)
		{
			self.cleanup_ok = delta_net_stage_reservation_release(runtime, self.reservation);
			self.owns_reservation = false;
			self.reservation = null;
		}
	}
	if (runtime && runtime.execution
		&& runtime.execution.failed_stage_retirements_len)
	{
		delta_net_fail(runtime, "Previous staged cleanup remains outstanding");
		return false;
	}
	usz retirement_capacity = capacity < usz::max - 8 ? capacity + 8 : capacity;
	if (retirement_capacity > usz::max / (usz)DeltaNetRetirementRecord::size)
	{
		delta_net_fail(runtime, "Retirement capacity overflow");
		return false;
	}
	if (capacity > (usz)sz::max / (usz)NetRef::size)
	{
		delta_net_fail(runtime, "Staged node-list capacity overflow");
		return false;
	}
	usz slot_capacity = retirement_capacity == usz::max
		? usz::max : retirement_capacity + 1;
	if (runtime && runtime.execution)
	{
		usz available = usz::max;
		usz pending = runtime.execution.failed_stage_retirements_len;
		usz reserved = runtime.execution.retirement_slots_reserved;
		if (pending > available) return false;
		available -= pending;
		if (reserved > available) return false;
		available -= reserved;
		if (slot_capacity > available) return false;
		usz required = pending + reserved + slot_capacity;
		if (!runtime.execution.ensure_failed_retirement_capacity(required))
		{
			delta_net_fail(runtime, "Could not reserve staged retirement capacity");
			return false;
		}
	}
	self.retirement_bytes = retirement_capacity * (usz)DeltaNetRetirementRecord::size;
	if (runtime && runtime.execution
		&& !runtime.execution.reserve_precharged_retirement_budget(self.retirement_bytes))
	{
		delta_net_fail(runtime, "Could not reserve staged retirement capacity");
		return false;
	}
	usz node_list_bytes = capacity * (usz)NetRef::size;
	if (runtime && runtime.execution
		&& !runtime.execution.reserve_reservation_budget(node_list_bytes))
	{
		runtime.execution.release_reservation_budget(self.retirement_bytes);
		delta_net_fail(runtime, "Could not reserve staged node-list capacity");
		return false;
	}
	self.node_list_bytes = node_list_bytes;
	NetRef[]? allocation = alloc::new_array_try(runtime.allocator, NetRef, (sz)capacity);
	if (catch allocation)
	{
		if (runtime && runtime.execution)
		{
			runtime.execution.release_reservation_budget(self.node_list_bytes);
			runtime.execution.release_reservation_budget(self.retirement_bytes);
		}
		self.node_list_bytes = 0;
		return false;
	}
	self.nodes = allocation;
	DeltaNetRetirementRecord[]? records =
		alloc::new_array_try(runtime.allocator, DeltaNetRetirementRecord, (sz)retirement_capacity);
	if (catch records)
	{
		alloc::free(runtime.allocator, self.nodes);
		if (runtime && runtime.execution)
		{
			runtime.execution.release_reservation_budget(self.node_list_bytes);
			runtime.execution.release_reservation_budget(self.retirement_bytes);
		}
		self.nodes = {};
		self.node_list_bytes = 0;
		return false;
	}
	self.retirement_records = records;
	self.retirement_slots_reserved = slot_capacity;
	if (runtime && runtime.execution)
	{ runtime.execution.retirement_slots_reserved += slot_capacity; }
	initialized = true;
 return true;
}

fn NetRef DeltaNetStage.keep(&self, NetRef reference){
	if (reference != INVALID_NET_REF) { assert(self.used < self.nodes.len); self.nodes[self.used++] = reference; }
	return reference;
}
fn bool DeltaNetStage.record_failed_retirement(
	&self, NetRef reference, DeltaNetRetirementStatus status, bool claimed = false
){
	if (self.retirement_records && self.retirement_used < self.retirement_records.len)
	{
		self.retirement_records[self.retirement_used++] = {
			.reference = reference, .status = status, .claimed = claimed,
		};
		self.cleanup_ok = false;
		return true;
	}
	if (self.retirement_overflow_active) return false;
	self.retirement_overflow = {
		.reference = reference, .status = status, .claimed = claimed,
	};
	self.retirement_overflow_active = true;
	self.cleanup_ok = false;
	return true;
}
fn void DeltaNetStage.deinit(&self){
	if (!self.committed)
	{
		for (usz i = self.used; i > 0; i--)
		{
			NetRef reference = self.nodes[i - 1];
			if (!self.runtime.net.nodes.contains_ref(reference))
			{
				if (!self.record_failed_retirement(
					reference, DELTA_RETIREMENT_STALE_GENERATION, false))
				{ self.cleanup_ok = false; }
				continue;
			}
			if (!destroy_node(self.runtime.net, reference))
			{
				bool claimed = self.runtime.net.nodes.claim(reference);
				if (!self.record_failed_retirement(
					reference, DELTA_RETIREMENT_STORAGE_PENDING, claimed))
				{ self.cleanup_ok = false; }
			}
		}
	}
	else if (self.reservation && self.owns_reservation)
	{
		for (usz i = 0; i < self.used; i++)
		{
			NetRef reference = self.nodes[i];
			if (!self.runtime.net.nodes.contains_ref(reference)) continue;
			if (self.runtime.net.nodes.get_ref(reference).type == ERASER)
			{ net_publish_eraser(self.runtime.net, reference); }
		}
	}
	usz pending = self.retirement_used
		+ (self.retirement_overflow_active ? (usz)1 : (usz)0);
	bool handed_off = pending == 0;
	DeltaNetExecution* execution = self.runtime.execution;
	if (pending)
	{
		if (!execution
			|| pending > execution.failed_stage_retirements_capacity
				- execution.failed_stage_retirements_len)
		{ self.cleanup_ok = false; }
		else
		{
			for (usz i = 0; i < self.retirement_used; i++)
			{
				execution.failed_stage_retirements[
					execution.failed_stage_retirements_len++] = self.retirement_records[i];
			}
			if (self.retirement_overflow_active)
			{
				execution.failed_stage_retirements[
					execution.failed_stage_retirements_len++] = self.retirement_overflow;
			}
			self.retirement_used = 0;
			self.retirement_overflow_active = false;
			handed_off = true;
		}
	}
	if (handed_off && execution && self.retirement_slots_reserved)
	{
		assert(execution.retirement_slots_reserved >= self.retirement_slots_reserved);
		execution.retirement_slots_reserved -= self.retirement_slots_reserved;
		self.retirement_slots_reserved = 0;
	}
	if (self.retirement_records && !self.retirement_used && !self.retirement_overflow_active)
	{
		alloc::free(self.runtime.allocator, self.retirement_records);
		if (execution) { execution.release_reservation_budget(self.retirement_bytes); }
		self.retirement_records = {};
	}
	// The node list is temporary. Release it before publishing any credit
	// that a native completion can immediately claim.
	alloc::free(self.runtime.allocator, self.nodes);
	self.nodes = {};
	if (execution && self.node_list_bytes)
	{ execution.release_reservation_budget(self.node_list_bytes); }
	self.node_list_bytes = 0;
	assert(self.metadata_bytes_precharged <= usz::max - self.graph_bytes_precharged,
		"staged metadata credit overflow");
	usz credits = self.graph_bytes_precharged + self.metadata_bytes_precharged;
	if (self.reservation && self.owns_reservation)
	{
		assert(credits <= usz::max - self.reservation.graph_bytes,
			"staged reservation credit overflow");
		self.reservation.graph_bytes += credits;
		self.graph_bytes_precharged = 0;
		self.metadata_bytes_precharged = 0;
		self.reservation.graph_committed = self.committed;
		bool reservations_ok = delta_net_stage_reservation_release(
			self.runtime, self.reservation
		);
		self.cleanup_ok = self.cleanup_ok && reservations_ok;
	}
	else if (execution && credits)
	{
		// Payload and arena growth are one ownership transition. Refunding
		// payload first would expose credit for still-live native results.
		bool settled = execution.release_stage_graph_budget_reconciled(credits);
		if (!settled)
		{
			assert(credits <= usz::max - execution.failed_stage_reservation.graph_bytes,
				"failed staged credit overflow");
			execution.failed_stage_reservation.graph_bytes += credits;
			execution.failed_stage_reservation_active = true;
		}
		self.cleanup_ok = self.cleanup_ok && settled;
		self.graph_bytes_precharged = 0;
		self.metadata_bytes_precharged = 0;
	}
	if (!self.cleanup_ok) { delta_net_fail(self.runtime, "Could not clean up staged graph"); }
}
fn void delta_net_stage_erase_partial_port(Net* net, NetRef reference)
{
	if (reference != INVALID_NET_REF && net.ports.contains_ref(reference))
	{ net.ports.erase(reference); }
}
fn void delta_net_stage_discard_partial_node(
	Net* net, Allocator allocator, NetRef node, NetRef[] auxiliaries
)
{
	if (net.nodes.contains_ref(node))
	{
		Node* value = net.nodes.get_ref(node);
		switch (value.type)
		{
		case FAN:
			delta_net_stage_erase_partial_port(net, value.agent.fan.principal);
			delta_net_stage_erase_partial_port(net, value.agent.fan.left);
			delta_net_stage_erase_partial_port(net, value.agent.fan.right);
		case ERASER:
			delta_net_stage_erase_partial_port(net, value.agent.eraser.principal);
		case REPLICATOR:
			delta_net_stage_erase_partial_port(net, value.agent.replicator.principal);
			foreach (reference : value.agent.replicator.auxiliaries)
			{ delta_net_stage_erase_partial_port(net, reference); }
		default:
			delta_net_stage_erase_partial_port(net, value.agent.practical.principal);
			foreach (reference : value.agent.practical.auxiliaries)
			{ delta_net_stage_erase_partial_port(net, reference); }
		}
	}
	if (auxiliaries.len) { alloc::free(allocator, auxiliaries); }
	if (net.nodes.contains_ref(node)) { net.nodes.erase(node); }
}

fn bool delta_net_stage_spend_node(
	DeltaNetRuntime* runtime, DeltaNetStageReservation* reservation,
	Node value, NetRef* out
)
{
	// Already-detached reservation slots use current next_id: charge only the
	// already-spent position with zero additional growth, never the detached
	// future slot twice. No-op without an active journal batch.
	if (runtime && runtime.net && !net_mutation_reserve_growth(runtime.net, 0, 0, 0)) return false;
	if (!reservation || !reservation.node_active || !out
		|| !runtime.execution.node_reservations
		|| !runtime.execution.node_reservations.spend(
			&reservation.node_binding, &reservation.nodes, value, out))
	{ return false; }
	net_mutation_touch_node(runtime.net, *out);
	return true;
}

fn bool delta_net_stage_spend_port(
	DeltaNetRuntime* runtime, DeltaNetStageReservation* reservation,
	Port value, NetRef* out
)
{
	// Same detached-slot transfer rule as nodes; see delta_net_stage_spend_node.
	if (runtime && runtime.net && !net_mutation_reserve_growth(runtime.net, 0, 0, 0)) return false;
	if (!reservation || !reservation.port_active || !out
		|| !runtime.execution.port_reservations
		|| !runtime.execution.port_reservations.spend(
			&reservation.port_binding, &reservation.ports, value, out))
	{ return false; }
	net_mutation_touch_port(runtime.net, *out);
	return true;
}

fn NetRef delta_net_stage_new_agent(
	DeltaNetRuntime* runtime, AgentType type, usz arity,
	uint type_id, long payload, usz descriptor,
	DeltaNetStageReservation* reservation
)
{
	Net* net = runtime.net;
	if (!is_practical_agent_type(type) || arity > DELTA_NET_MAX_ALTERNATIVES + 3)
	{ delta_net_fail(runtime, "Invalid reserved Delta value agent"); return INVALID_NET_REF; }
	NetRef[]? allocation = alloc::new_array_try(mem, NetRef, (sz)arity);
	if (catch allocation) { delta_net_fail(runtime, "Could not allocate Delta value ports"); return INVALID_NET_REF; }
	NetRef[] auxiliaries = allocation;
	foreach (&aux : auxiliaries) { *aux = INVALID_NET_REF; }
	Node value = { .type = type, .agent = { .practical = {
		.principal = INVALID_NET_REF, .auxiliaries = auxiliaries,
		.type_id = type_id, .payload = payload, .descriptor = descriptor,
		.storage = mitos_storage::INVALID_STORAGE_HANDLE,
	} } };
	NetRef result = {};
	if (!delta_net_stage_spend_node(runtime, reservation, value, &result))
	{
		delta_net_stage_discard_partial_node(net, mem, result, auxiliaries);
		delta_net_fail(runtime, "Could not spend reserved Delta value node");
		return INVALID_NET_REF;
	}
	PracticalAgent* p = &net.nodes.get_ref(result).agent.practical;
	Polarity polarity = type == NET_DEMAND_AGENT ? CHILD : PARENT;
	Port principal = { .node_id = result, .wire_id = INVALID_NET_REF,
		.slot = { .type = PRINCIPAL }, .polarity = polarity };
	NetRef principal_ref = {};
	if (!delta_net_stage_spend_port(runtime, reservation, principal, &principal_ref))
	{
		delta_net_stage_discard_partial_node(net, mem, result, auxiliaries);
		delta_net_fail(runtime, "Could not spend reserved Delta principal port");
		return INVALID_NET_REF;
	}
	p.principal = principal_ref;
	foreach (i, &aux : auxiliaries)
	{
		Port value_port = { .node_id = result, .wire_id = INVALID_NET_REF,
			.slot = { .type = AUXILIARY, .properties = { .has_value = true,
				.value = { .position = (usz)i } } },
			.polarity = opposite_polarity(polarity) };
		NetRef port = {};
		if (!delta_net_stage_spend_port(runtime, reservation, value_port, &port))
		{
			delta_net_stage_discard_partial_node(net, mem, result, auxiliaries);
			delta_net_fail(runtime, "Could not spend reserved Delta auxiliary port");
			return INVALID_NET_REF;
		}
		*aux = port;
	}
	net_account_node_references_allocate(net, net.nodes.get_ref(result), arity);
	return result;
}

fn NetRef delta_net_stage_new_eraser(
	DeltaNetRuntime* runtime, Polarity polarity,
	DeltaNetStageReservation* reservation
)
{
	Net* net = runtime.net;
	NetRef[] empty = {};
	Node value = { .type = ERASER, .agent = { .eraser = {
		.principal = INVALID_NET_REF
	} } };
	NetRef result = {};
	if (!delta_net_stage_spend_node(runtime, reservation, value, &result))
	{ delta_net_fail(runtime, "Could not spend reserved Delta eraser node"); return INVALID_NET_REF; }
	Port principal = { .node_id = result, .wire_id = INVALID_NET_REF,
		.slot = { .type = PRINCIPAL }, .polarity = polarity };
	NetRef principal_ref = {};
	if (!delta_net_stage_spend_port(runtime, reservation, principal, &principal_ref))
	{
		delta_net_stage_discard_partial_node(net, mem, result, empty);
		delta_net_fail(runtime, "Could not spend reserved Delta eraser port");
		return INVALID_NET_REF;
	}
	net.nodes.get_ref(result).agent.eraser.principal = principal_ref;
	return result;
}

fn NetRef delta_net_stage_new_fan(
	DeltaNetRuntime* runtime, Polarity polarity,
	DeltaNetStageReservation* reservation
)
{
	Net* net = runtime.net;
	NetRef[] empty = {};
	Node value = { .type = FAN, .agent = { .fan = {
		.principal = INVALID_NET_REF, .left = INVALID_NET_REF, .right = INVALID_NET_REF
	} } };
	NetRef result = {};
	if (!delta_net_stage_spend_node(runtime, reservation, value, &result))
	{ delta_net_fail(runtime, "Could not spend reserved Delta fan node"); return INVALID_NET_REF; }
	Fan* fan = &net.nodes.get_ref(result).agent.fan;
	Port principal = { .node_id = result, .wire_id = INVALID_NET_REF,
		.slot = { .type = PRINCIPAL }, .polarity = polarity };
	NetRef acquired = {};
	if (!delta_net_stage_spend_port(runtime, reservation, principal, &acquired))
	{
		delta_net_stage_discard_partial_node(net, mem, result, empty);
		delta_net_fail(runtime, "Could not spend reserved Delta fan principal");
		return INVALID_NET_REF;
	}
	fan.principal = acquired;
	Port left = { .node_id = result, .wire_id = INVALID_NET_REF,
		.slot = { .type = LEFT }, .polarity = opposite_polarity(polarity) };
	acquired = {};
	if (!delta_net_stage_spend_port(runtime, reservation, left, &acquired))
	{
		delta_net_stage_discard_partial_node(net, mem, result, empty);
		delta_net_fail(runtime, "Could not spend reserved Delta fan left port");
		return INVALID_NET_REF;
	}
	fan.left = acquired;
	Port right = { .node_id = result, .wire_id = INVALID_NET_REF,
		.slot = { .type = RIGHT }, .polarity = polarity };
	acquired = {};
	if (!delta_net_stage_spend_port(runtime, reservation, right, &acquired))
	{
		delta_net_stage_discard_partial_node(net, mem, result, empty);
		delta_net_fail(runtime, "Could not spend reserved Delta fan right port");
		return INVALID_NET_REF;
	}
	fan.right = acquired;
	return result;
}

fn NetRef delta_net_stage_new_replicator(
	DeltaNetRuntime* runtime, usz arity, Polarity polarity, ulong level,
	bool observable, ulong origin, DeltaNetStageReservation* reservation
)
{
	Net* net = runtime.net;
	if (arity > DELTA_NET_MAX_ALTERNATIVES + (usz)(observable ? 0 : 1)
		|| (observable && (!arity || !origin || polarity != PARENT)))
	{ delta_net_fail(runtime, "Invalid reserved Delta replicator"); return INVALID_NET_REF; }
	NetRef[]? allocation = alloc::new_array_try(mem, NetRef, (sz)arity);
	if (catch allocation) { delta_net_fail(runtime, "Could not allocate Delta replicator ports"); return INVALID_NET_REF; }
	NetRef[] auxiliaries = allocation;
	foreach (&aux : auxiliaries) { *aux = INVALID_NET_REF; }
	Node value = { .type = REPLICATOR, .agent = { .replicator = {
		.principal = INVALID_NET_REF, .auxiliaries = auxiliaries,
		.delta_level = level, .status = UNPAIRED,
		.observable = observable, .origin = origin,
	} } };
	NetRef result = {};
	if (!delta_net_stage_spend_node(runtime, reservation, value, &result))
	{
		delta_net_stage_discard_partial_node(net, mem, result, auxiliaries);
		delta_net_fail(runtime, "Could not spend reserved Delta replicator node");
		return INVALID_NET_REF;
	}
	Replicator* rep = &net.nodes.get_ref(result).agent.replicator;
	Port principal = { .node_id = result, .wire_id = INVALID_NET_REF,
		.slot = { .type = PRINCIPAL }, .polarity = polarity };
	NetRef principal_ref = {};
	if (!delta_net_stage_spend_port(runtime, reservation, principal, &principal_ref))
	{
		delta_net_stage_discard_partial_node(net, mem, result, auxiliaries);
		delta_net_fail(runtime, "Could not spend reserved Delta replicator principal");
		return INVALID_NET_REF;
	}
	rep.principal = principal_ref;
	foreach (i, &aux : auxiliaries)
	{
		Port value_port = { .node_id = result, .wire_id = INVALID_NET_REF,
			.slot = { .type = AUXILIARY, .properties = { .has_value = true,
				.value = { .position = (usz)i } } },
			.polarity = opposite_polarity(polarity) };
		NetRef port = {};
		if (!delta_net_stage_spend_port(runtime, reservation, value_port, &port))
		{
			delta_net_stage_discard_partial_node(net, mem, result, auxiliaries);
			delta_net_fail(runtime, "Could not spend reserved Delta replicator auxiliary");
			return INVALID_NET_REF;
		}
		*aux = port;
	}
	net_account_node_references_allocate(net, net.nodes.get_ref(result), arity);
	return result;
}
fn NetRef delta_net_stage_connect(
	DeltaNetRuntime* runtime, Net* net, NetRef port_a, NetRef port_b,
	DeltaNetStageReservation* reservation
)
{
	if (!runtime || !net || !reservation || port_a == port_b) return INVALID_NET_REF;
	Port* a = net.ports.get_ref(port_a);
	Port* b = net.ports.get_ref(port_b);
	if (!a || !b || a.polarity == b.polarity || net.wires.contains_ref(a.wire_id)
		|| net.wires.contains_ref(b.wire_id)) return INVALID_NET_REF;
 Wire value = { .a = port_a, .b = port_b };
 NetRef wire = {};
 // Detached wire slots transfer like nodes/ports; admit at current next_id.
 if (!net_mutation_reserve_growth(net, 0, 0, 0)) return INVALID_NET_REF;
 if (!reservation.wire_active || !runtime.execution
  || !runtime.execution.wire_reservations
  || !runtime.execution.wire_reservations.spend(
   &reservation.wire_binding, &reservation.wires, value, &wire))
 { return INVALID_NET_REF; }
 // Wire birth touches after spend; endpoints touch before their backref write.
 net_mutation_touch_wire(net, wire);
 net_mutation_touch_port(net, port_a);
 net_mutation_touch_port(net, port_b);
 a.wire_id = wire;
 b.wire_id = wire;
 return wire;
}


struct DeltaNetFinish
{
	DeltaNetStage stage;
	NetRef operation;
	NetRef call;
	NetRef[] erasers;
	usz eraser_list_bytes;
}
fn bool delta_net_prepare_finish(DeltaNetRuntime* runtime, NetRef operation, DeltaNetFinish* finish)
{
 *finish = { .operation = operation, .call = INVALID_NET_REF };
 Net* net = runtime.net;
 if (!net.nodes.contains_ref(operation) || net.nodes.get_ref(operation).type != NET_OPERATION_AGENT)
 { delta_net_fail(runtime, "Invalid Delta completion operation"); return false; }
 PracticalAgent* p = &net.nodes.get_ref(operation).agent.practical;
 if (p.descriptor >= runtime.image.operations.len || runtime.image.return_call >= runtime.image.operations.len)
 { delta_net_fail(runtime, "Invalid Delta completion descriptor"); return false; }
 DeltaNetOperation* op = &runtime.image.operations[p.descriptor];
 if (op.internal || p.auxiliaries.len != (sz)op.arity + 2)
 { delta_net_fail(runtime, "Delta completion requires continuation and handler ports", op.span); return false; }
 if (!finish.stage.init(runtime, (usz)op.arity + 1)) { return false; }
 bool prepared = false;
 defer { if (!prepared) delta_net_discard_finish(finish); }
 usz arity = (usz)op.arity;
 if (!finish.stage.precharge_leaf({
   .ports = arity + 4, .wires = 1, .payload_bytes = 3 * NetRef::size })
  || !delta_net_stage_precharge_growth(&finish.stage, arity + 1, 0, 0)
  || !net.nodes.try_reserve(arity + 1)
  || !net.ports.try_reserve(arity + 4) || !net.wires.try_reserve(1))
 { delta_net_fail(runtime, "Could not admit Delta completion storage"); return false; }
 if (arity > usz::max / NetRef::size)
 { delta_net_fail(runtime, "Delta completion eraser list is too large"); return false; }
 usz bytes = arity * NetRef::size;
 if (runtime.execution && !runtime.execution.reserve_reservation_budget(bytes))
 { delta_net_fail(runtime, "Could not admit Delta completion eraser list"); return false; }
 finish.eraser_list_bytes = runtime.execution ? bytes : 0;
 NetRef[]? allocation = alloc::new_array_try(runtime.allocator, NetRef, (sz)op.arity);
 if (catch allocation) { delta_net_fail(runtime, "Could not allocate Delta completion erasers"); return false; }
 finish.erasers = allocation;
 finish.call = finish.stage.keep(delta_net_new_agent(runtime, NET_OPERATION_AGENT, 3, 0, 0, runtime.image.return_call, &finish.stage));
 if (finish.call == INVALID_NET_REF) { return false; }
 // Same-generation field update on a live staged birth: touch before the write.
 net_mutation_touch_node(net, finish.call);
 net.nodes.get_ref(finish.call).agent.practical.semantic_id = op.span ? op.span : p.semantic_id;
 foreach (&eraser : finish.erasers)
 {
  *eraser = finish.stage.keep(delta_net_new_eraser(runtime, CHILD, &finish.stage));
  if (*eraser == INVALID_NET_REF) { return false; }
 }
 prepared = true;
 return true;
}

fn void delta_net_discard_finish(DeltaNetFinish* finish)
{
 alloc::free(finish.stage.runtime.allocator, finish.erasers);
 if (finish.stage.runtime.execution && finish.eraser_list_bytes)
 {
  finish.stage.runtime.execution.release_reservation_budget(finish.eraser_list_bytes);
  finish.eraser_list_bytes = 0;
 }
 finish.stage.deinit();
 *finish = {};
}

fn bool delta_net_commit_finish(DeltaNetFinish* finish, NetRef value)
{
 DeltaNetRuntime* runtime = finish.stage.runtime;
 Net* net = runtime.net;
 PracticalAgent* p = &net.nodes.get_ref(finish.operation).agent.practical;
 NetRef value_input = delta_net_peer(net, delta_net_principal(net, value));
 // Removing empty private erasers may fail. Do it before touching live wires,
 // including the operand whose connection will be consumed as the result.
 foreach (i, &eraser : finish.erasers)
 {
  if (p.auxiliaries[i] != value_input
   && delta_net_peer(net, p.auxiliaries[i]) != INVALID_NET_REF) { continue; }
  NetRef reference = *eraser;
  foreach (index, owned : finish.stage.nodes[:finish.stage.used])
  {
   if (owned != reference) { continue; }
   finish.stage.nodes[index] = finish.stage.nodes[--finish.stage.used];
   break;
  }
  *eraser = INVALID_NET_REF;
  if (!delta_net_destroy_checked(runtime, &finish.stage, reference))
  {
   delta_net_discard_finish(finish);
   return false;
  }
 }
 delta_net_publish_finish(finish, value);
 return delta_net_retire_finish(finish);
}

// Nested rules have already moved live operands. Finish publication must not
// retire even a private eraser until the complete replacement is connected.
fn void delta_net_publish_finish(DeltaNetFinish* finish, NetRef value) @private
{
 Net* net = finish.stage.runtime.net;
 PracticalAgent* p = &net.nodes.get_ref(finish.operation).agent.practical;
 PracticalAgent* call = &net.nodes.get_ref(finish.call).agent.practical;
 usz arity = p.auxiliaries.len - 2;
 NetRef principal = delta_net_principal(net, value);
 NetRef value_input = delta_net_peer(net, principal);
 if (value_input != INVALID_NET_REF)
 {
  (void)delta_net_move_port(net, value_input, call.auxiliaries[1]);
 }
 else { connect(net, principal, call.auxiliaries[1]); }
 (void)delta_net_move_port(net, p.principal, call.principal);
 (void)delta_net_move_port(net, p.auxiliaries[arity], call.auxiliaries[0]);
 (void)delta_net_move_port(net, p.auxiliaries[arity + 1], call.auxiliaries[2]);
 foreach (i, eraser : finish.erasers)
 {
  if (eraser == INVALID_NET_REF) { continue; }
  (void)delta_net_move_port(net, p.auxiliaries[i],
   net.nodes.get_ref(eraser).agent.eraser.principal);
 }
 finish.stage.committed = true;
}

fn bool delta_net_retire_finish(DeltaNetFinish* finish) @private
{
 DeltaNetRuntime* runtime = finish.stage.runtime;
 Net* net = runtime.net;
 bool cleaned = true;
 foreach (&eraser : finish.erasers)
 {
  if (*eraser == INVALID_NET_REF
   || delta_net_peer(net, net.nodes.get_ref(*eraser).agent.eraser.principal) != INVALID_NET_REF)
  { continue; }
  NetRef reference = *eraser;
  foreach (index, owned : finish.stage.nodes[:finish.stage.used])
  {
   if (owned != reference) { continue; }
   finish.stage.nodes[index] = finish.stage.nodes[--finish.stage.used];
   break;
  }
  *eraser = INVALID_NET_REF;
  if (!delta_net_destroy_checked(runtime, &finish.stage, reference)) { cleaned = false; }
 }
 if (!delta_net_destroy_checked(runtime, &finish.stage, finish.operation)) { cleaned = false; }
 delta_net_discard_finish(finish);
 return cleaned && !runtime.failed;
}


fn DeltaLeafResult delta_net_rule_error(DeltaNetRuntime* runtime, String message, uint span = 0)
{
 delta_net_fail(runtime, message, span);
 return { .status = DELTA_LEAF_ERROR, .demand_port = INVALID_NET_REF, .diagnostic = runtime.diagnostic.message };
}

fn DeltaLeafResult delta_net_blocked(NetRef port = INVALID_NET_REF)
{ return { .status = DELTA_LEAF_BLOCKED, .demand_port = port }; }

fn mitos::TypeId delta_net_value_type(Net* net, NetRef value)
{
 value = delta_net_unwrap(net, value);
 if (!delta_net_is_value(net, value)) { return mitos::TYPE_ID_INVALID; }
 Node* node = net.nodes.get_ref(value);
 if (node.type == REPLICATOR) { return mitos::TYPE_ID_INVALID; }
 return (mitos::TypeId)node.agent.practical.type_id;
}

fn NetRef delta_net_unwrap(Net* net, NetRef value)
{
 for (usz depth = 0; depth <= DELTA_NET_MAX_ASSIGNMENTS; depth++)
 {
  if (!net.nodes.contains_ref(value)) { return INVALID_NET_REF; }
  Node* n = net.nodes.get_ref(value);
  if (n.type != NET_BRANCH_AGENT) { return value; }
  if (n.agent.practical.auxiliaries.len != 1 || n.agent.practical.payload <= 0) { return INVALID_NET_REF; }
  value = delta_net_value_at(net, n.agent.practical.auxiliaries[0]);
 }
 return INVALID_NET_REF;
}

fn bool delta_net_assert_type(DeltaNetRuntime* runtime, mitos::TypeId actual, mitos::TypeId expected, uint span = 0)
{
 mitos::TypeCompatibilityBudget budget = delta_net_type_budget(runtime);
 mitos::TypeCompatibilityResult relation = mitos::type_is_subtype(
  &runtime.program.types, actual, expected, &budget);
 if (relation == mitos::TypeCompatibilityResult.TYPE_COMPATIBLE) { return true; }
 // Exhaustion and malformed metadata are runtime failures, never a mismatch.
 if (relation != mitos::TypeCompatibilityResult.TYPE_MISMATCH)
 {
  delta_net_fail(runtime, relation == mitos::TypeCompatibilityResult.TYPE_RESOURCE_EXHAUSTED
   ? "Type compatibility budget exhausted" : "Invalid type metadata", span);
  return false;
 }
 if (runtime.failed) { return false; }
 mitos::MitosSpan location;
 if (span && span <= runtime.program.spans.len) { location = runtime.program.spans[span - 1]; }
 if (!runtime.execution)
 {
  mitos::MitosDiagnostic diagnostic;
  mitos::TypeCompatibilityResult annotation = mitos::validate_runtime_annotation(
   &runtime.program.types, actual, expected, &diagnostic, location, &budget);
  if (annotation == mitos::TypeCompatibilityResult.TYPE_RESOURCE_EXHAUSTED)
  {
   delta_net_fail(runtime, "Type compatibility budget exhausted", span);
   return false;
  }
  // MISMATCH and INVALID_METADATA both keep the specific recorded reason; the
  // explicit text is only a fallback when no diagnostic was initialised.
  delta_net_fail(runtime, diagnostic.message.len ? diagnostic.message : "Invalid type metadata", span);
  diagnostic.deinit();
  return false;
 }
 mitos::MitosTextWriter measured;
 mitos::append_runtime_annotation_diagnostic(&runtime.program.types, &measured, actual, expected);
 if (measured.failed)
 { delta_net_fail(runtime, "Delta type diagnostic exceeds addressable size", span); return false; }
 runtime.failed = true;
 if (runtime.diagnostic.allocate_admitted(runtime.allocator, measured.length, location,
  &delta_net_reserve_diagnostic, &delta_net_release_execution_workspace, runtime.execution))
 {
  mitos::MitosTextWriter output = { .buffer = (char[])runtime.diagnostic.message };
  mitos::append_runtime_annotation_diagnostic(&runtime.program.types, &output, actual, expected);
  assert(!output.failed && output.length == measured.length);
 }
 return false;
}

fn mitos::TypeId delta_net_intern_unary(DeltaNetRuntime* runtime, mitos::TypeId constructor, mitos::TypeId element, uint span)
{
 mitos::TypeId[1] arguments = { element };
 mitos::TypeId result;
 mitos::MitosDiagnostic diagnostic;
 if (!mitos::intern_type(&runtime.program.types, constructor, arguments[..], &result, &diagnostic))
 {
  delta_net_fail(runtime, diagnostic.message, span); diagnostic.deinit(); return mitos::TYPE_ID_INVALID;
 }
 return result;
}

struct DeltaNetAssignment
{
 ulong origin;
 usz branch;
}

// Assignment scratch is bounded metadata, never a host representation of values.
fn int delta_net_collect_assignments(Net* net, NetRef value, DeltaNetAssignment[] assignments, usz* used)
{
 for (usz depth = 0; depth <= DELTA_NET_MAX_ASSIGNMENTS; depth++)
 {
  if (!net.nodes.contains_ref(value)) { return -1; }
  Node* n = net.nodes.get_ref(value);
  if (n.type != NET_BRANCH_AGENT) { return 1; }
  PracticalAgent* p = &n.agent.practical;
  if (p.payload <= 0 || p.auxiliaries.len != 1) { return -1; }
  ulong origin = (ulong)p.payload;
  bool found = false;
  for (usz i = 0; i < *used; i++)
  {
   if (assignments[i].origin != origin) { continue; }
   if (assignments[i].branch != p.occurrence_order) { return 0; }
   found = true;
   break;
  }
  if (!found)
  {
   if (*used >= assignments.len) { return -1; }
   usz position = *used;
   while (position && assignments[position - 1].origin > origin)
   {
    assignments[position] = assignments[position - 1];
    position--;
   }
   assignments[position] = { .origin = origin, .branch = p.occurrence_order };
   (*used)++;
  }
  value = delta_net_value_at(net, p.auxiliaries[0]);
 }
 return -1;
}

fn NetRef delta_net_stage_wrappers(DeltaNetStage* stage, DeltaNetAssignment[] assignments,
 uint type_id, NetRef[] wrappers)
{
 foreach (i, assignment : assignments)
 {
  NetRef wrapper = stage.keep(delta_net_new_agent(stage.runtime, NET_BRANCH_AGENT, 1,
   type_id, (long)assignment.origin, 0, stage));
  if (wrapper == INVALID_NET_REF) { return INVALID_NET_REF; }
  // Same-generation role fill on a staged birth: touch before the write.
  net_mutation_touch_node(stage.runtime.net, wrapper);
  stage.runtime.net.nodes.get_ref(wrapper).agent.practical.occurrence_order = assignment.branch;
  wrappers[i] = wrapper;
 }
 return assignments.len ? wrappers[0] : INVALID_NET_REF;
}

fn NetRef delta_net_connect_wrappers(Net* net, NetRef[] wrappers, NetRef value)
{
 NetRef current = value;
 for (usz i = wrappers.len; i > 0; i--)
 {
  PracticalAgent* wrapper = &net.nodes.get_ref(wrappers[i - 1]).agent.practical;
  NetRef input = delta_net_peer(net, delta_net_principal(net, current));
  if (input == INVALID_NET_REF) { connect(net, wrapper.auxiliaries[0], delta_net_principal(net, current)); }
  else { (void)delta_net_move_port(net, input, wrapper.auxiliaries[0]); }
  current = wrappers[i - 1];
 }
 return current;
}

fn sz delta_net_result_assignments(DeltaNetRuntime* runtime, NetRef[] values,
 DeltaNetAssignment[] assignments) @private
{
 if (runtime.failed) { return -1; }
 if (values.len > DELTA_NET_MAX_ALTERNATIVES + 3)
 { delta_net_fail(runtime, "Result provenance exceeds its operand bound"); return -1; }
 // `used` is the initialized prefix; callers need not clear the capacity.
 usz used = 0;
 foreach (value : values)
 {
  if (!delta_net_is_value(runtime.net, value))
  { delta_net_fail(runtime, "Result provenance requires value nodes"); return -1; }
  int compatible = delta_net_collect_assignments(runtime.net, value, assignments, &used);
  if (compatible <= 0)
  {
   delta_net_fail(runtime, compatible == 0
    ? "Result provenance has incompatible spread assignments"
    : "Result provenance exceeds its assignment graph bound");
   return -1;
  }
 }
 return (sz)used;
}

fn sz delta_net_result_assignment_count(DeltaNetRuntime* runtime, NetRef[] values)
{
 DeltaNetAssignment[DELTA_NET_MAX_ASSIGNMENTS] assignments @noinit;
 return delta_net_result_assignments(runtime, values, assignments[..]);
}

fn void delta_net_connect_result_wrappers(Net* net, NetRef value_port, NetRef[] wrappers) @private
{
 if (!wrappers.len) { return; }
 (void)delta_net_move_port(net, value_port,
  net.nodes.get_ref(wrappers[wrappers.len - 1]).agent.practical.auxiliaries[0]);
 for (usz i = 0; i + 1 < wrappers.len; i++)
 {
  connect(net, net.nodes.get_ref(wrappers[i]).agent.practical.auxiliaries[0],
   delta_net_principal(net, wrappers[i + 1]));
 }
 connect(net, value_port, delta_net_principal(net, wrappers[0]));
}

fn bool delta_net_stage_result_assignments(DeltaNetRuntime* runtime, DeltaNetStage* stage,
 NetRef value_port, NetRef[] values)
{
 DeltaNetAssignment[DELTA_NET_MAX_ASSIGNMENTS] assignments @noinit;
 sz count = delta_net_result_assignments(runtime, values, assignments[..]);
 if (count < 0) { return false; }
 if (!count) { return true; }
 Net* net = runtime.net;
 NetRef peer = delta_net_peer(net, value_port);
 if (stage.runtime != runtime || stage.committed
  || !net.ports.contains_ref(value_port) || peer == INVALID_NET_REF
  || net.ports.get_ref(value_port).polarity != CHILD
  || (usz)count > (usz)stage.nodes.len - stage.used)
 { delta_net_fail(runtime, "Result provenance requires a staged continuation value port and sufficient staging capacity"); return false; }
 NetRef owner = net.ports.get_ref(value_port).node_id;
 NetRef peer_owner = net.ports.get_ref(peer).node_id;
 bool staged_owner = false;
 bool staged_peer = false;
 foreach (node : stage.nodes[:stage.used])
 {
  if (node == owner) { staged_owner = true; }
  if (node == peer_owner) { staged_peer = true; }
 }
 if (!staged_owner || !staged_peer)
 { delta_net_fail(runtime, "Result provenance may only rewire staged continuation ports"); return false; }
 NetRef[DELTA_NET_MAX_ASSIGNMENTS] wrappers;
 if (!delta_net_stage_precharge_growth(stage, 0, 0, (usz)count)
  || !net.wires.try_reserve((usz)count))
 { delta_net_fail(runtime, "Could not reserve result provenance wires"); return false; }
 if (delta_net_stage_wrappers(stage, assignments[:count], (uint)mitos::TYPE_ID_ANY, wrappers[:count]) == INVALID_NET_REF)
 { return false; }
 delta_net_connect_result_wrappers(net, value_port, wrappers[:count]);
 return true;
}

fn bool delta_net_string_bytes(DeltaNetRuntime* runtime, NetRef value, char[]* bytes)
{
 PracticalAgent* p = &runtime.net.nodes.get_ref(value).agent.practical;
 usz length = p.text.len;
 if (p.storage != mitos_storage::INVALID_STORAGE_HANDLE
  && mitos_storage::byte_length(&runtime.net.storage, p.storage, &length) != mitos_storage::StorageError.STORAGE_OK)
 { delta_net_fail(runtime, "String has a stale storage owner"); return false; }
 if (length > DELTA_NET_MAX_FORMAT_BYTES) { delta_net_fail(runtime, "String exceeds the bounded readback size"); return false; }
 if (runtime.execution && !runtime.execution.reserve_reservation_budget(length))
 { delta_net_fail(runtime, "Could not admit String readback"); return false; }
 bool transferred = false;
 defer
 {
  if (!transferred && runtime.execution)
  { runtime.execution.release_reservation_budget(length); }
 }
 char[]? allocation = alloc::new_array_try(runtime.allocator, char, (sz)length);
 if (catch allocation) { delta_net_fail(runtime, "Could not allocate String readback"); return false; }
 *bytes = allocation;
 if (p.storage == mitos_storage::INVALID_STORAGE_HANDLE) { (*bytes)[..] = ((char[])p.text)[..]; }
 else if (mitos_storage::copy_all(&runtime.net.storage, p.storage, *bytes) != mitos_storage::StorageError.STORAGE_OK)
 {
  alloc::free(runtime.allocator, *bytes);
  *bytes = {};
  delta_net_fail(runtime, "String has invalid immutable storage");
  return false;
 }
 transferred = true;
 return true;
}

fn void delta_net_free_string_bytes(DeltaNetRuntime* runtime, char[] bytes)
{
 alloc::free(runtime.allocator, bytes);
 if (runtime.execution && bytes.len) { runtime.execution.release_reservation_budget(bytes.len); }
}


struct DeltaNetEqualityFrame
{
	NetRef left;
	NetRef right;
	usz child;
}

fn bool delta_net_equal(DeltaNetRuntime* runtime, NetRef left, NetRef right)
{
	if (!runtime || !runtime.net) return false;
	Net* net = runtime.net;
	usz capacity = net.nodes.live_count;
	if (!capacity) capacity = 1;
	if (capacity > (usz)sz::max / (usz)DeltaNetEqualityFrame::size)
	{ delta_net_fail(runtime, "Value equality traversal metadata exhausted"); return false; }
	usz bytes = capacity * (usz)DeltaNetEqualityFrame::size;
	bool charged = runtime.execution && runtime.execution.reserve_reservation_budget(bytes);
	if (runtime.execution && !charged)
	{ delta_net_fail(runtime, "Value equality traversal metadata exhausted"); return false; }
	defer if (charged) runtime.execution.release_reservation_budget(bytes);
	DeltaNetEqualityFrame[]? allocation = alloc::new_array_try(
		runtime.allocator, DeltaNetEqualityFrame, (sz)capacity);
	if (catch allocation)
	{ if (charged) runtime.execution.release_reservation_budget(bytes); charged = false; delta_net_fail(runtime, "Value equality traversal metadata exhausted"); return false; }
	DeltaNetEqualityFrame[] stack = allocation;
	defer alloc::free(runtime.allocator, stack);
	usz used = 1;
	stack[0] = { .left = left, .right = right };
	while (used)
	{
		DeltaNetEqualityFrame* frame = &stack[used - 1];
		NetRef l = delta_net_unwrap(net, frame.left);
		NetRef r = delta_net_unwrap(net, frame.right);
		if (l == INVALID_NET_REF || r == INVALID_NET_REF)
		{ delta_net_fail(runtime, "Value equality reached an unreduced value"); return false; }
		if (!net.nodes.contains_ref(l) || !net.nodes.contains_ref(r))
		{ delta_net_fail(runtime, "Value equality reached an invalid value reference"); return false; }
		if (l == r) { used--; continue; }
		Node* a = net.nodes.get_ref(l);
		Node* b = net.nodes.get_ref(r);
		if (a.type != b.type || a.type == REPLICATOR) return false;
		PracticalAgent* x = &a.agent.practical;
		PracticalAgent* y = &b.agent.practical;
		if (x.type_id != y.type_id) return false;
		if (!frame.child)
		{
			switch (a.type)
			{
			case I64_AGENT:
			case TYPE_VALUE_AGENT:
				if (x.payload != y.payload) return false;
				used--;
				continue;
			case NET_FUNCTION_AGENT:
				if (!delta_net_closure_identity_equal(runtime, x, y)) return false;
				used--;
				continue;
			case STRING_AGENT:
				if (x.storage == mitos_storage::INVALID_STORAGE_HANDLE && y.storage == mitos_storage::INVALID_STORAGE_HANDLE)
				{
					if (x.text.len != y.text.len || (x.text.len && libc::memcmp(x.text.ptr, y.text.ptr, x.text.len) != 0)) return false;
				}
				else if (x.storage != mitos_storage::INVALID_STORAGE_HANDLE && y.storage != mitos_storage::INVALID_STORAGE_HANDLE)
				{
					bool equal;
					if (mitos_storage::bytes_equal(&net.storage, x.storage, y.storage, &equal) != mitos_storage::StorageError.STORAGE_OK)
					{ delta_net_fail(runtime, "String equality encountered stale storage"); return false; }
					if (!equal) return false;
				}
				else
				{
					char[] lhs;
					char[] rhs;
					if (!delta_net_string_bytes(runtime, l, &lhs)) return false;
					defer delta_net_free_string_bytes(runtime, lhs);
					if (!delta_net_string_bytes(runtime, r, &rhs)) return false;
					defer delta_net_free_string_bytes(runtime, rhs);
					if (lhs.len != rhs.len || (lhs.len && libc::memcmp(lhs.ptr, rhs.ptr, lhs.len) != 0)) return false;
				}
				used--;
				continue;
			case CONSTRUCTOR_AGENT:
			case ARRAY_AGENT:
				if (a.type == CONSTRUCTOR_AGENT && x.descriptor != y.descriptor) return false;
				if (x.auxiliaries.len != y.auxiliaries.len) return false;
				frame.child = 1;
			default:
				return false;
			}
		}
		NetRef[] left_children;
		NetRef[] right_children;
		usz left_count = delta_net_value_children(net, l, &left_children);
		usz right_count = delta_net_value_children(net, r, &right_children);
		if (left_count != right_count) return false;
		if (frame.child > left_count) { used--; continue; }
		usz index = frame.child - 1;
		frame.child++;
		if (used >= capacity)
		{ delta_net_fail(runtime, "Value equality traversal metadata exhausted"); return false; }
		stack[used++] = { .left = delta_net_value_at(net, left_children[index]),
			.right = delta_net_value_at(net, right_children[index]) };
	}
	return true;
}

// Practical sharing distributes one box, never its recursively owned value graph.
// Every noninteracting port acquires a level-preserving Replicator. A demanded
// operand can be the interaction port without changing the agent's port roles.
fn DeltaLeafResult delta_net_share_rule(DeltaNetRuntime* runtime, NetRef value,
 NetRef sharing, usz pivot, bool commit)
{
 Net* net = runtime.net;
 Node* source = net.nodes.get_ref(value);
 Node* duplicator = net.nodes.get_ref(sharing);
 if (!is_practical_agent_type(source.type) || duplicator.type != REPLICATOR
  || duplicator.agent.replicator.observable) { return delta_net_blocked(); }
 PracticalAgent* p = &source.agent.practical;
 Replicator* rep = &duplicator.agent.replicator;
 usz count = rep.auxiliaries.len;
 usz arity = p.auxiliaries.len;
 bool move_text = source.type == STRING_AGENT && count > 0 && !arity
  && p.owns_text && p.storage == mitos_storage::INVALID_STORAGE_HANDLE;
 if (pivot > arity) { return delta_net_rule_error(runtime, "Invalid practical sharing port"); }
 if (!delta_net_effect_share_probe(runtime, value, count))
 { return delta_net_rule_error(runtime, "Cannot share an unauthenticated or exhausted effect authority"); }
 if (source.type == NET_FUNCTION_AGENT && count && !p.effect_epoch && runtime.next_origin == ulong::max)
 { return delta_net_rule_error(runtime, "Delta closure identity space exhausted"); }
 if (p.storage != mitos_storage::INVALID_STORAGE_HANDLE)
 {
  mitos_storage::StorageMetadata metadata;
  if (mitos_storage::storage_metadata(&net.storage, p.storage, &metadata) != mitos_storage::StorageError.STORAGE_OK
   || metadata.copy_policy != mitos::CopyPolicy.COPY_SHARED_IMMUTABLE)
  { return delta_net_rule_error(runtime, "Delta sharing requires a live immutable storage owner"); }
 }
 usz nodes = count + arity;
 DeltaLeafResult result = { .status = DELTA_LEAF_REWRITE, .demand_port = INVALID_NET_REF,
  .nodes = nodes, .ports = count * (arity + 1) + arity * (count + 1),
  .wires = count * arity,
  .payload_bytes = (nodes * 2 + count * arity * 2) * (usz)NetRef::size + count * p.text.len };
 if (!commit) { return result; }
 DeltaNetStage stage;
 if (!stage.init(runtime, nodes)) { return delta_net_rule_error(runtime, runtime.diagnostic.message); }
 defer stage.deinit();
 if (!stage.precharge_leaf(result)) { return delta_net_rule_error(runtime, runtime.diagnostic.message); }
 NetRef[]? copy_allocation = alloc::new_array_try(runtime.allocator, NetRef, (sz)count);
 if (catch copy_allocation) { return delta_net_rule_error(runtime, "Could not allocate Delta sharing plan"); }
 NetRef[] copies = copy_allocation;
 defer alloc::free(runtime.allocator, copies);
 NetRef[]? children_allocation = alloc::new_array_try(runtime.allocator, NetRef, (sz)arity);
 if (catch children_allocation) { return delta_net_rule_error(runtime, "Could not allocate Delta sharing plan"); }
 NetRef[] children = children_allocation;
 defer alloc::free(runtime.allocator, children);
 foreach (&copy_slot : copies)
 {
  NetRef copy = stage.keep(delta_net_new_agent(runtime, source.type, arity,
   p.type_id, p.payload, p.descriptor, &stage));
  *copy_slot = copy;
  if (copy == INVALID_NET_REF) { return delta_net_rule_error(runtime, runtime.diagnostic.message); }
  PracticalAgent* target = &net.nodes.get_ref(copy).agent.practical;
  NetRef principal = target.principal;
  NetRef[] auxiliaries = target.auxiliaries;
  // Staged birth field fill after push: touch before overwriting the birth.
  net_mutation_touch_node(net, copy);
  *target = *p;
  target.principal = principal;
  target.auxiliaries = auxiliaries;
  target.storage = mitos_storage::INVALID_STORAGE_HANDLE;
  target.owns_text = false;
  target.text = "";
  if (p.owns_text && !(move_text && copy_slot == &copies[0]))
  {
   char[]? text_allocation = alloc::alloc_array_try(mem, char, p.text.len);
   if (catch text_allocation) { return delta_net_rule_error(runtime, "Could not copy immutable String"); }
   char[] text = text_allocation;
   text[..] = ((char[])p.text)[..];
   target.text = (String)text;
   target.owns_text = true;
   net_account_node_payload_allocate(net, net.nodes.get_ref(copy), text.len);
  }
  if (p.storage != mitos_storage::INVALID_STORAGE_HANDLE)
  {
   mitos_storage::StorageHandleResult cloned = mitos_storage::replicate(&net.storage, p.storage);
   if (cloned.error != mitos_storage::StorageError.STORAGE_OK) { return delta_net_rule_error(runtime, "Could not replicate immutable storage ownership"); }
   target.storage = cloned.handle;
  }
 }
 foreach (index, &child_slot : children)
 {
  usz port_index = (usz)index < pivot ? (usz)index : (usz)index + 1;
  NetRef port = port_index ? p.auxiliaries[port_index - 1] : p.principal;
  Polarity polarity = net.ports.get_ref(port).polarity;
 NetRef child = stage.keep(count ? delta_net_new_replicator(
  runtime, count, polarity, rep.delta_level, false, 0, &stage)
  : delta_net_new_eraser(runtime, polarity, &stage));
 *child_slot = child;
 if (child == INVALID_NET_REF) { return delta_net_rule_error(runtime, runtime.diagnostic.message); }
 if (count)
 {
  Replicator* child_rep = &net.nodes.get_ref(child).agent.replicator;
  // Same-generation role/status fill on a staged birth: touch first.
  net_mutation_touch_node(net, child);
  child_rep.status = rep.status;
  foreach (i, auxiliary : child_rep.auxiliaries)
  {
   net_mutation_touch_port(net, auxiliary);
   net.ports.get_ref(auxiliary).slot.properties.value.delta_level = net.ports.get_ref(rep.auxiliaries[i]).slot.properties.value.delta_level;
  }
 }
}
 if (!delta_net_stage_precharge_growth(&stage, 0, 0, result.wires)
  || !net.wires.try_reserve(result.wires))
 { return delta_net_rule_error(runtime, "Could not reserve Delta sharing wires"); }
 if (!delta_net_effect_share(runtime, value, copies, true))
 { return delta_net_rule_error(runtime, "Could not register shared effect authority aliases"); }
 if (source.type == NET_FUNCTION_AGENT && count)
 {
  ulong identity = p.effect_epoch;
  if (!identity) { identity = runtime.next_origin++; }
  foreach (copy : copies)
  {
   net_mutation_touch_node(net, copy);
   net.nodes.get_ref(copy).agent.practical.effect_epoch = identity;
  }
 }
 foreach (i, child : children)
 {
  usz port_index = (usz)i < pivot ? (usz)i : (usz)i + 1;
  NetRef port = port_index ? p.auxiliaries[port_index - 1] : p.principal;
  (void)delta_net_move_port(net, port, delta_net_principal(net, child));
  if (count)
  {
   Replicator* child_rep = &net.nodes.get_ref(child).agent.replicator;
   foreach (j, copy : copies)
   {
  PracticalAgent* target = &net.nodes.get_ref(copy).agent.practical;
    connect(net, child_rep.auxiliaries[j], port_index ? target.auxiliaries[port_index - 1] : target.principal);
   }
  }
 }
 foreach (i, copy : copies)
 {
  PracticalAgent* target = &net.nodes.get_ref(copy).agent.practical;
  (void)delta_net_move_port(net, rep.auxiliaries[i], pivot ? target.auxiliaries[pivot - 1] : target.principal);
 }
 delta_net_effect_erase(runtime, value);
 if (move_text)
 {
  // Staging failures leave the source as the sole owner of these bytes.
  Node* target = net.nodes.get_ref(copies[0]);
  usz bytes = p.text.len;
  net_account_node_payload_free(net, source);
  net_account_node_payload_allocate(net, target, bytes);
  // Live owner text transfer before retirement: touch both same-generation nodes.
  net_mutation_touch_node(net, value);
  net_mutation_touch_node(net, copies[0]);
  target.agent.practical.text = p.text;
  target.agent.practical.owns_text = true;
  p.owns_text = false;
  p.text = "";
 }
 stage.committed = true;
 bool cleaned = delta_net_destroy_checked(runtime, &stage, value);
 if (!delta_net_destroy_checked(runtime, &stage, sharing)) { cleaned = false; }
 if (!cleaned) { return delta_net_rule_error(runtime, "Shared value cleanup failed"); }
 return result;
}

fn DeltaLeafResult delta_net_erase_rule(DeltaNetRuntime* runtime, NetRef value, NetRef eraser, bool commit)
{
 Net* net = runtime.net;
 PracticalAgent* p = &net.nodes.get_ref(value).agent.practical;
 if (!delta_net_effect_share_probe(runtime, value, 0))
 { return delta_net_rule_error(runtime, "Cannot erase an unauthenticated effect authority"); }
 if (p.storage != mitos_storage::INVALID_STORAGE_HANDLE
  && mitos_storage::storage_metadata(&net.storage, p.storage, null) != mitos_storage::StorageError.STORAGE_OK)
 { return delta_net_rule_error(runtime, "Cannot erase a stale storage owner"); }
 usz count = p.auxiliaries.len;
 DeltaLeafResult result = { .status = DELTA_LEAF_REWRITE, .demand_port = INVALID_NET_REF,
  .nodes = count, .ports = count, .payload_bytes = count * (usz)NetRef::size };
 if (!commit) { return result; }
 DeltaNetStage stage;
 if (!stage.init(runtime, count)) { return delta_net_rule_error(runtime, runtime.diagnostic.message); }
 defer stage.deinit();
 if (!stage.precharge_leaf(result)) { return delta_net_rule_error(runtime, runtime.diagnostic.message); }
 foreach (aux : p.auxiliaries)
 {
  NetRef fresh = stage.keep(delta_net_new_eraser(runtime,
   net.ports.get_ref(aux).polarity, &stage));
  if (fresh == INVALID_NET_REF) { return delta_net_rule_error(runtime, runtime.diagnostic.message); }
 }
 foreach (i, aux : p.auxiliaries)
 { (void)delta_net_move_port(net, aux,
   net.nodes.get_ref(stage.nodes[i]).agent.eraser.principal); }
 delta_net_effect_erase(runtime, value);
 stage.committed = true;
 bool cleaned = delta_net_destroy_checked(runtime, &stage, value);
 if (!delta_net_destroy_checked(runtime, &stage, eraser)) { cleaned = false; }
 if (!cleaned) { return delta_net_rule_error(runtime, "Erased value cleanup failed"); }
 return result;
}

enum DeltaNetReadbackKind : char
{
	DELTA_READBACK_AGGREGATE,
	DELTA_READBACK_SPREAD,
}

// One explicit frame per pending aggregate or spread expansion. Both modes run
// in a single non-recursive loop, so alternating constructor/spread nesting
// never consumes host stack frames.
struct DeltaNetReadbackFrame
{
	NetRef value;
	usz child;
	char close;
	DeltaNetReadbackKind kind;
	bool collected;
	bool first;
	usz first_frame;
	usz inherited_frame;
	DeltaNetAssignment[] assignments;
	usz assignment_count;
	usz assignment_bytes;
}

struct DeltaNetReadback
{
	DeltaNetRuntime* runtime;
	char[] bytes;
	DeltaNetReadbackFrame[] frames;
	usz frame_used;
	usz frame_capacity;
	usz used;
	usz remaining;
	bool measuring;
}

fn bool DeltaNetReadback.append(&self, String text){
 if (self.runtime.failed) { return false; }
 if (text.len > DELTA_NET_MAX_FORMAT_BYTES - self.used)
 { delta_net_fail(self.runtime, "formatted result exceeds the byte limit"); return false; }
 if (!self.measuring) { self.bytes[self.used:text.len] = ((char[])text)[..]; }
 self.used += text.len;
 return true;
}

fn bool DeltaNetReadback.byte(&self, char value){
 char[1] byte = { value };
 return self.append((String)byte[..]);
}

fn bool DeltaNetReadback.escape(&self, char value){
 String hex = "0123456789abcdef";
 usz byte = (usz)value & 255;
 return self.append("\\x") && self.byte(hex[byte >> 4]) && self.byte(hex[byte & 15]);
}

fn bool DeltaNetReadback.identifier(&self, String name){
 foreach (i, c : name)
 {
  bool plain = c >= 'A' && c <= 'Z' || c >= 'a' && c <= 'z' || c == '_' || i && c >= '0' && c <= '9';
  if (plain) { if (!self.byte(c)) { return false; } }
  else { if (!self.escape(c)) { return false; } }
 }
 return true;
}

fn bool DeltaNetReadback.type_name(&self, mitos::TypeId type_id, usz depth = 0){
 if (depth >= mitos::MITOS_MAX_TYPE_FORMAT_DEPTH)
 { delta_net_fail(self.runtime, "type metadata exceeds its formatting depth"); return false; }
 mitos::TypeDescriptor* type = mitos::type_descriptor(&self.runtime.program.types, type_id);
 if (!type) { delta_net_fail(self.runtime, "type value has invalid runtime metadata"); return false; }
 if (!self.identifier(type.name)) { return false; }
 if (type.kind == mitos::TypeDescriptorKind.TYPE_DESCRIPTOR_FUNCTION_INSTANCE)
 {
  if (!self.append(" of (")) { return false; }
  foreach (i, parameter : type.function_parameters)
  {
   if (i && !self.append(", ")) { return false; }
   if (!self.type_name(parameter, depth + 1)) { return false; }
  }
  return self.append(") -> ") && self.type_name(type.function_result, depth + 1);
 }
 if (type.kind != mitos::TypeDescriptorKind.TYPE_DESCRIPTOR_INSTANCE) { return true; }
 if (!self.append(" of ")) { return false; }
 if (type.arguments.len > 1 && !self.byte('(')) { return false; }
 foreach (i, argument : type.arguments)
 {
  if (i && !self.append(", ")) { return false; }
  if (!self.type_name(argument, depth + 1)) { return false; }
 }
 return type.arguments.len <= 1 || self.byte(')');
}


fn bool DeltaNetReadback.grow_frames(&self)
{
	usz capacity = self.frame_capacity ? self.frame_capacity * 2 : 4;
	if (capacity < self.frame_capacity
		|| capacity > (usz)sz::max / (usz)DeltaNetReadbackFrame::size)
	{ delta_net_fail(self.runtime, "Delta value exceeds its admitted formatting workspace"); return false; }
	usz bytes = capacity * (usz)DeltaNetReadbackFrame::size;
	usz old_bytes = self.frame_capacity * (usz)DeltaNetReadbackFrame::size;
	if (self.runtime.execution && !self.runtime.execution.reserve_reservation_budget(bytes))
	{ delta_net_fail(self.runtime, "Could not admit Delta readback traversal workspace"); return false; }
	DeltaNetReadbackFrame[]? allocation = alloc::new_array_try(
		self.runtime.allocator, DeltaNetReadbackFrame, (sz)capacity);
	if (catch allocation)
	{
		if (self.runtime.execution) self.runtime.execution.release_reservation_budget(bytes);
		delta_net_fail(self.runtime, "Could not allocate Delta readback traversal workspace");
		return false;
	}
	DeltaNetReadbackFrame[] grown = allocation;
	for (usz i = 0; i < self.frame_used; i++) grown[i] = self.frames[i];
	if (self.frames.ptr) alloc::free(self.runtime.allocator, self.frames);
	if (self.runtime.execution && old_bytes) self.runtime.execution.release_reservation_budget(old_bytes);
	self.frames = grown;
	self.frame_capacity = capacity;
	return true;
}

fn bool DeltaNetReadback.push_frame(&self, DeltaNetReadbackFrame frame)
{
	if (self.frame_used == self.frame_capacity && !self.grow_frames()) return false;
	self.frames[self.frame_used++] = frame;
	return true;
}

// Frame teardown releases the frame's admitted assignment scratch. Closing a
// frame never touches frames below it, so ancestor state stays addressable.
fn void DeltaNetReadback.pop_frame(&self)
{
	DeltaNetReadbackFrame* frame = &self.frames[--self.frame_used];
	if (frame.assignment_bytes && self.runtime.execution)
	{ self.runtime.execution.release_reservation_budget(frame.assignment_bytes); }
	if (frame.assignments.ptr) alloc::free(self.runtime.allocator, frame.assignments);
	*frame = {};
}

fn void DeltaNetReadback.discard_to(&self, usz base)
{
	while (self.frame_used > base) self.pop_frame();
}

fn bool DeltaNetReadback.spend(&self)
{
	if (!self.remaining)
	{ delta_net_fail(self.runtime, "Delta value exceeds its admitted formatting workspace"); return false; }
	self.remaining--;
	return true;
}

// Opening a value either renders a leaf directly or records one frame. It never
// recurses, so a leaf-only value allocates no traversal scratch at all.
fn bool DeltaNetReadback.push_value(&self, NetRef value)
{
 if (!self.spend()) return false;
 Net* net = self.runtime.net;
 NetRef wrapped = value;
 value = delta_net_unwrap(net, value);
 if (!delta_net_is_value(net, value))
 { delta_net_fail(self.runtime, "Readback requires a reduced value graph"); return false; }
 Node* node = net.nodes.get_ref(value);
 if (node.type == REPLICATOR)
 {
  if (!self.append("spread(")) return false;
  return self.push_frame({ .value = wrapped, .kind = DELTA_READBACK_SPREAD,
   .first = true, .close = ')', .first_frame = self.frame_used, .inherited_frame = usz::max });
 }
 PracticalAgent* p = &node.agent.practical;
 switch (node.type)
 {
 case I64_AGENT:
  if (p.type_id == (uint)mitos::TYPE_ID_UNIT) return self.append("()");
  if (p.type_id == (uint)mitos::TYPE_ID_BOOL) return self.append(p.payload ? "True" : "False");
  if (p.type_id != (uint)mitos::TYPE_ID_I64)
  { delta_net_fail(self.runtime, "Scalar value has invalid runtime type"); return false; }
  char[32] digits;
  return self.append((String)io::bprintf(&digits, "%d", p.payload)!!);
 case TYPE_VALUE_AGENT: return self.type_name((mitos::TypeId)p.type_id);
 case NET_FUNCTION_AGENT: return self.append("<lambda>");
 case STRING_AGENT:
  char[] owned;
  String text = p.text;
  if (p.storage != mitos_storage::INVALID_STORAGE_HANDLE)
  {
   if (!delta_net_string_bytes(self.runtime, value, &owned)) return false;
   text = (String)owned;
  }
  defer delta_net_free_string_bytes(self.runtime, owned);
  if (!self.byte('\"')) return false;
  foreach (c : text)
  {
   switch (c)
   {
   case '\"': if (!self.append("\\\"")) return false;
   case '\\': if (!self.append("\\\\")) return false;
   case '\n': if (!self.append("\\n")) return false;
   case '\r': if (!self.append("\\r")) return false;
   case '\t': if (!self.append("\\t")) return false;
   default:
    if ((usz)c < 32 || (usz)c == 127) { if (!self.escape(c)) return false; }
    else if (!self.byte(c)) return false;
   }
  }
  return self.byte('\"');
 case CONSTRUCTOR_AGENT:
 case ARRAY_AGENT:
  if (node.type == CONSTRUCTOR_AGENT)
  {
   if (p.descriptor >= self.runtime.program.constructors.len)
   { delta_net_fail(self.runtime, "constructor value has an invalid descriptor"); return false; }
   if (!self.identifier(self.runtime.program.constructors[p.descriptor].name)) return false;
   if (!p.auxiliaries.len) return true;
  }
  char open = node.type == ARRAY_AGENT ? '[' : '(';
  char close = node.type == ARRAY_AGENT ? ']' : ')';
  if (!p.auxiliaries.len) { return self.byte(open) && self.byte(close); }
  if (!self.byte(open)) return false;
  return self.push_frame({ .value = value, .kind = DELTA_READBACK_AGGREGATE,
   .close = close, .first_frame = self.frame_used, .inherited_frame = usz::max });
 default: delta_net_fail(self.runtime, "Internal control value reached Delta readback"); return false;
 }
}

fn bool DeltaNetReadback.drain(&self, usz base)
{
 Net* net = self.runtime.net;
 while (self.frame_used > base)
 {
  DeltaNetReadbackFrame* frame = &self.frames[self.frame_used - 1];
  if (frame.kind == DELTA_READBACK_AGGREGATE)
  {
   NetRef current = delta_net_unwrap(net, frame.value);
   if (current == INVALID_NET_REF || !net.nodes.contains_ref(current))
   { delta_net_fail(self.runtime, "Readback requires a reduced value graph"); return false; }
   PracticalAgent* p = &net.nodes.get_ref(current).agent.practical;
   if (frame.child >= p.auxiliaries.len)
   {
    if (!self.byte(frame.close)) return false;
    self.pop_frame();
    continue;
   }
   usz index = frame.child++;
   if (index && !self.append(", ")) return false;
   if (!self.push_value(delta_net_value_at(net, p.auxiliaries[index]))) return false;
   continue;
  }
  // Spread frame: collect its own branch assignments once, then either expand an
  // observable replicator child or emit one element. Elements are separated by
  // the expansion-root frame's flag so nested spreads flatten into one list.
  if (!frame.collected)
  {
   usz bytes = (usz)DeltaNetAssignment::size * (usz)DELTA_NET_MAX_ASSIGNMENTS;
   if (self.runtime.execution && !self.runtime.execution.reserve_reservation_budget(bytes))
   { delta_net_fail(self.runtime, "Could not admit spread readback workspace"); return false; }
   DeltaNetAssignment[]? allocation = alloc::new_array_try(
    self.runtime.allocator, DeltaNetAssignment, (sz)DELTA_NET_MAX_ASSIGNMENTS);
   if (catch allocation)
   {
    if (self.runtime.execution) self.runtime.execution.release_reservation_budget(bytes);
    delta_net_fail(self.runtime, "Could not allocate spread readback workspace");
    return false;
   }
   frame.assignments = allocation;
   frame.assignment_bytes = bytes;
   usz inherited_count = frame.assignment_count;
   if (frame.inherited_frame != usz::max && inherited_count)
   {
    DeltaNetAssignment[] inherited = self.frames[frame.inherited_frame].assignments;
    if (inherited.len >= inherited_count)
    { frame.assignments[:inherited_count] = inherited[:inherited_count]; }
    else { inherited_count = 0; }
   }
   usz used = inherited_count;
   int compatible = delta_net_collect_assignments(net, frame.value, frame.assignments, &used);
   if (compatible < 0)
   { delta_net_fail(self.runtime, "Spread readback exceeds its assignment bound"); return false; }
   frame.collected = true;
   if (!compatible)
   {
    if (frame.close && !self.byte(frame.close)) return false;
    self.pop_frame();
    continue;
   }
   frame.assignment_count = used;
  }
  NetRef current = delta_net_unwrap(net, frame.value);
  if (current == INVALID_NET_REF || !net.nodes.contains_ref(current))
  { delta_net_fail(self.runtime, "Readback requires a reduced value graph"); return false; }
  Node* node = net.nodes.get_ref(current);
  if (node.type == REPLICATOR && node.agent.replicator.observable)
  {
   if (frame.child >= node.agent.replicator.auxiliaries.len)
   {
    if (frame.close && !self.byte(frame.close)) return false;
    self.pop_frame();
    continue;
   }
   NetRef child = delta_net_value_at(net, node.agent.replicator.auxiliaries[frame.child++]);
   usz parent = self.frame_used - 1;
   if (!self.spend()) return false;
   if (!self.push_frame({ .value = child, .kind = DELTA_READBACK_SPREAD,
    .first_frame = self.frames[parent].first_frame, .inherited_frame = parent,
    .assignment_count = self.frames[parent].assignment_count })) { return false; }
   continue;
  }
  usz root = frame.first_frame;
  bool first = root < self.frame_used ? self.frames[root].first : true;
  if (root < self.frame_used) self.frames[root].first = false;
  self.pop_frame();
  if (!first && !self.append(", ")) return false;
  if (!self.push_value(current)) return false;
 }
 return true;
}

fn bool DeltaNetReadback.value(&self, NetRef value, usz depth = 0){
 (void)depth;
 usz base = self.frame_used;
 bool ok = self.push_value(value) && self.drain(base);
 if (!ok) self.discard_to(base);
 return ok;
}

fn String delta_net_format_value(DeltaNetRuntime* runtime, NetRef value)
{
 DeltaNetReadback output = { .runtime = runtime, .measuring = true,
  .remaining = delta_net_value_budget(runtime.net) };
 defer
 {
  if (output.frames.ptr)
  {
   alloc::free(runtime.allocator, output.frames);
   if (runtime.execution && output.frame_capacity)
   { runtime.execution.release_reservation_budget(
    (usz)output.frame_capacity * (usz)DeltaNetReadbackFrame::size); }
  }
 }
 if (!output.value(value)) { return {}; }
 usz length = output.used;
 if (runtime.execution && !runtime.execution.reserve_reservation_budget(length))
 { delta_net_fail(runtime, "Could not admit formatted Delta result"); return {}; }
 bool transferred = false;
 defer
 {
  if (!transferred)
  {
   if (output.bytes.ptr) { delta_net_free_string_bytes(runtime, output.bytes); }
   else if (runtime.execution) { runtime.execution.release_reservation_budget(length); }
  }
 }
 char[]? allocation = alloc::new_array_try(runtime.allocator, char, (sz)length);
 if (catch allocation) { delta_net_fail(runtime, "Could not allocate formatted Delta result"); return {}; }
 output.bytes = allocation;
 output.used = 0;
 output.remaining = delta_net_value_budget(runtime.net);
 output.measuring = false;
 if (!output.value(value)) { return {}; }
 transferred = true;
 return (String)output.bytes;
}

// Traversal budget derived from the live graph, not a literal quota: every
// arena the walk can reach is charged against the arenas that exist. Checked
// arithmetic keeps the bound exact instead of saturating silently.
fn usz delta_net_value_budget(Net* net)
{
	if (!net) return 1;
	usz budget = net.nodes.live_count;
	if (net.ports.live_count > usz::max - budget) return usz::max;
	budget += net.ports.live_count;
	return budget ? budget : 1;
}

fn bool DeltaNetTraversal.grow(
	&self, usz capacity
)
{
	usz have = (usz)self.frames.len;
	if (capacity <= have || capacity > (usz)sz::max / (usz)DeltaNetTraversalFrame::size) return capacity <= have;
	usz bytes = capacity * (usz)DeltaNetTraversalFrame::size;
	usz old_bytes = have * (usz)DeltaNetTraversalFrame::size;
	if (self.reserve && !self.reserve(bytes, self.context)) return false;
	DeltaNetTraversalFrame[]? allocation = alloc::new_array_try(
		self.allocator, DeltaNetTraversalFrame, (sz)capacity);
	if (catch allocation)
	{
		if (self.release) self.release(bytes, self.context);
		return false;
	}
	DeltaNetTraversalFrame[] grown = allocation;
	for (usz i = 0; i < have; i++) grown[i] = self.frames[i];
	if (have) alloc::free(self.allocator, self.frames);
	if (self.release && old_bytes) self.release(old_bytes, self.context);
	self.frames = grown;
	self.bytes = bytes;
	return true;
}

fn DeltaNetReadiness delta_net_ready(DeltaNetRuntime* runtime, NetRef value)
{
	if (!runtime || !runtime.net || value == INVALID_NET_REF) return DELTA_NET_BLOCKED;
	Net* net = runtime.net;
	if (!net.nodes.contains_ref(value)) return DELTA_NET_INVALID;
	if (!delta_net_is_value(net, value)) return DELTA_NET_BLOCKED;
	NetRef[] immediate_children;
	if (!delta_net_value_children(net, value, &immediate_children)) return DELTA_NET_READY;
	DeltaNetTraversal traversal;
	if (!traversal.init(runtime, 1))
	{ return DELTA_NET_RESOURCE_EXHAUSTED; }
	defer traversal.deinit();
	traversal.frames[0] = { .value = value, .child = 0 };
	traversal.used = 1;
	while (traversal.used)
	{
		DeltaNetTraversalFrame* frame = &traversal.frames[traversal.used - 1];
		NetRef current = frame.value;
		if (current == INVALID_NET_REF) return DELTA_NET_BLOCKED;
		if (!net.nodes.contains_ref(current)) return DELTA_NET_INVALID;
		if (!delta_net_is_value(net, current)) return DELTA_NET_BLOCKED;
		NetRef[] children;
		usz count = delta_net_value_children(net, current, &children);
		if (frame.child < count)
		{
			NetRef child = delta_net_value_at(net, children[frame.child++]);
			if (child == INVALID_NET_REF) return DELTA_NET_BLOCKED;
			if (!net.nodes.contains_ref(child)) return DELTA_NET_INVALID;
			for (usz i = 0; i < traversal.used; i++)
			{
				if (traversal.frames[i].value == child)
				{ return DELTA_NET_INVALID; }
			}
			if (traversal.used == traversal.frames.len
				&& !traversal.grow(
					(traversal.frames.len ? (usz)traversal.frames.len * 2 : 1)))
			{ return DELTA_NET_RESOURCE_EXHAUSTED; }
			traversal.frames[traversal.used++] = { .value = child, .child = 0 };
			continue;
		}
		if (net.nodes.get_ref(current).type == NET_FUNCTION_AGENT)
		{
			foreach (aux : children)
			{
				NetRef capture = delta_net_unwrap(net, delta_net_value_at(net, aux));
				if (capture == INVALID_NET_REF) return DELTA_NET_BLOCKED;
				if (!net.nodes.contains_ref(capture)) return DELTA_NET_INVALID;
				if (net.nodes.get_ref(capture).type == REPLICATOR) return DELTA_NET_BLOCKED;
			}
		}
		traversal.used--;
	}
	return DELTA_NET_READY;
}


fn DeltaLeafResult delta_net_readiness_leaf(
	DeltaNetRuntime* runtime, DeltaNetReadiness status, NetRef port
) @private
{
	switch (status)
	{
	case DELTA_NET_READY: return { .status = DELTA_LEAF_DONE };
	case DELTA_NET_BLOCKED: return delta_net_blocked(port);
	case DELTA_NET_RESOURCE_EXHAUSTED:
		return delta_net_rule_error(runtime, "Delta value traversal metadata exhausted");
	default: return delta_net_rule_error(runtime, "Invalid Delta value graph");
	}
}

struct DeltaNetLiftIdentity
{
 NetRef function;
 NetRef value_port;
 usz wrappers_start;
}

fn DeltaLeafResult delta_net_lift_rule(DeltaNetRuntime* runtime, NetRef operation, bool commit)
{
 Net* net = runtime.net;
 PracticalAgent* p = &net.nodes.get_ref(operation).agent.practical;
 DeltaNetOperation* op = &runtime.image.operations[p.descriptor];
 usz position = op.arity;
 NetRef spread = INVALID_NET_REF;
 DeltaNetAssignment[DELTA_NET_MAX_ASSIGNMENTS] common @noinit;
 usz common_count = 0;
 foreach (i, aux : p.auxiliaries[:op.arity])
 {
  NetRef value = delta_net_value_at(net, aux);
  DeltaNetReadiness readiness = delta_net_ready(runtime, value);
  if (readiness != DELTA_NET_READY) { return delta_net_readiness_leaf(runtime, readiness, aux); }
  int collected = delta_net_collect_assignments(net, value, common[..], &common_count);
  if (collected < 0) { return delta_net_rule_error(runtime, "Spread assignment graph exceeds its bound", op.span); }
  if (!collected) { return delta_net_rule_error(runtime, "Spread operation has incompatible assignments", op.span); }
  NetRef bare = delta_net_unwrap(net, value);
  if (spread == INVALID_NET_REF && net.nodes.get_ref(bare).type == REPLICATOR)
  { spread = bare; position = (usz)i; }
 }
 if (spread == INVALID_NET_REF) { return delta_net_blocked(); }
 Replicator* rep = &net.nodes.get_ref(spread).agent.replicator;
 usz count = 0;
 usz output_wrappers = 0;
 foreach (aux : rep.auxiliaries)
 {
  DeltaNetAssignment[DELTA_NET_MAX_ASSIGNMENTS] assignments @noinit;
  assignments[:common_count] = common[:common_count];
  usz used = common_count;
  int compatible = delta_net_collect_assignments(net, delta_net_value_at(net, aux), assignments[..], &used);
  if (compatible < 0) { return delta_net_rule_error(runtime, "Spread assignment graph exceeds its bound", op.span); }
  if (compatible) { count++; output_wrappers += used; }
 }
 if (!count) { return delta_net_rule_error(runtime, "spread contains no compatible flattened alternatives", op.span); }
 if (runtime.next_origin == ulong::max) { return delta_net_rule_error(runtime, "Delta observable origin space exhausted", op.span); }
 // Each branch gets only one operation and a graph identity. Other operands
 // and the threaded handler scope are shared through one box per operand.
 usz nodes = 1 + count * (6 + common_count) + output_wrappers + op.arity + rep.auxiliaries.len + op.arity + 1;
 usz ports = nodes * 4 + count * (2 * (usz)op.arity + common_count + 2) + op.arity + 2;
 DeltaLeafResult result = { .status = DELTA_LEAF_REWRITE, .demand_port = INVALID_NET_REF,
  .nodes = nodes, .ports = ports, .wires = ports,
  .payload_bytes = (ports + nodes + count + op.arity + common_count) * (usz)NetRef::size
   + (usz)rep.auxiliaries.len * (usz)DeltaNetLiftIdentity::size };

 if (!commit) { return result; }
 NetRef input = delta_net_value_at(net, p.auxiliaries[position]);
 usz cleanup_count = 0;
 if (delta_net_plan_containers(runtime, net, input, false, {}, &cleanup_count) != DELTA_WALK_COMPLETE)
 { return delta_net_rule_error(runtime, "Lift cleanup exceeds its graph bound"); }
 cleanup_count++;
 DeltaNetStage stage;
 if (!stage.init(runtime, nodes + cleanup_count)) { return delta_net_rule_error(runtime, runtime.diagnostic.message); }
 defer stage.deinit();
 if (!stage.precharge_leaf(result)) { return delta_net_rule_error(runtime, runtime.diagnostic.message); }
 DeltaNetFinish finish;
 if (!delta_net_prepare_finish(runtime, operation, &finish)) { return delta_net_rule_error(runtime, runtime.diagnostic.message); }
 bool finished = false;
 defer { if (!finished) { delta_net_discard_finish(&finish); } }
 NetRef output = stage.keep(delta_net_new_replicator(
  runtime, count, PARENT, 0, true, runtime.next_origin, &stage));
 if (output == INVALID_NET_REF) { return delta_net_rule_error(runtime, runtime.diagnostic.message); }
 NetRef[]? shares_allocation = alloc::new_array_try(runtime.allocator, NetRef, (sz)op.arity + 1);
 if (catch shares_allocation) { return delta_net_rule_error(runtime, "Could not allocate Delta operand sharing plan"); }
 NetRef[] shares = shares_allocation;
 defer alloc::free(runtime.allocator, shares);
 foreach (i, &share : shares)
 {
  if ((usz)i == position) { *share = INVALID_NET_REF; continue; }
  *share = stage.keep(delta_net_new_replicator(runtime,
   count + (usz)(i == op.arity ? 1 : 0), CHILD, 0, false, 0, &stage));
  if (*share == INVALID_NET_REF) { return delta_net_rule_error(runtime, runtime.diagnostic.message); }
 }
 usz[]? coordinate_counts_allocation = alloc::new_array_try(runtime.allocator, usz, rep.auxiliaries.len);
 if (catch coordinate_counts_allocation) { return delta_net_rule_error(runtime, "Could not allocate Delta coordinate plan"); }
 usz[] coordinate_counts = coordinate_counts_allocation;
 defer alloc::free(runtime.allocator, coordinate_counts);
 NetRef[]? branches_allocation = alloc::new_array_try(runtime.allocator, NetRef, rep.auxiliaries.len);
 if (catch branches_allocation) { return delta_net_rule_error(runtime, "Could not allocate Delta alternative plan"); }
 NetRef[] branches = branches_allocation;
 defer alloc::free(runtime.allocator, branches);
 DeltaNetLiftIdentity[]? identities_allocation = alloc::new_array_try(runtime.allocator, DeltaNetLiftIdentity, rep.auxiliaries.len);
 if (catch identities_allocation) { return delta_net_rule_error(runtime, "Could not allocate Delta identity port plan"); }
 DeltaNetLiftIdentity[] identities = identities_allocation;
 defer alloc::free(runtime.allocator, identities);
 foreach (i, aux : rep.auxiliaries)
 {
  DeltaNetAssignment[DELTA_NET_MAX_ASSIGNMENTS] assignments @noinit;
  assignments[:common_count] = common[:common_count];
  usz used = common_count;
  int compatible = delta_net_collect_assignments(net, delta_net_value_at(net, aux), assignments[..], &used);
  coordinate_counts[i] = used;
  if (!compatible)
  {
   branches[i] = stage.keep(delta_net_new_eraser(runtime, CHILD, &stage));
   if (branches[i] == INVALID_NET_REF) { return delta_net_rule_error(runtime, runtime.diagnostic.message); }
   continue;
  }
  branches[i] = stage.keep(delta_net_new_agent(runtime, NET_OPERATION_AGENT,
   (usz)op.arity + 2, p.type_id, p.payload, p.descriptor, &stage));
 if (branches[i] == INVALID_NET_REF) { return delta_net_rule_error(runtime, runtime.diagnostic.message); }
 identities[i].function = delta_net_stage_identity(runtime, &stage, &identities[i].value_port);
 if (identities[i].function == INVALID_NET_REF) { return delta_net_rule_error(runtime, runtime.diagnostic.message); }
 identities[i].wrappers_start = stage.used;
 net_mutation_touch_node(net, branches[i]);
 net.nodes.get_ref(branches[i]).agent.practical.semantic_id = op.span ? op.span : p.semantic_id;
 foreach (assignment : common[:common_count])
 {
  NetRef wrapper = stage.keep(delta_net_new_agent(runtime, NET_BRANCH_AGENT,
   1, 0, (long)assignment.origin, 0, &stage));
  if (wrapper == INVALID_NET_REF) { return delta_net_rule_error(runtime, runtime.diagnostic.message); }
  net_mutation_touch_node(net, wrapper);
  net.nodes.get_ref(wrapper).agent.practical.occurrence_order = assignment.branch;
 }
 foreach (assignment : assignments[:used])
 {
  NetRef wrapper = stage.keep(delta_net_new_agent(runtime, NET_BRANCH_AGENT,
   1, 0, (long)assignment.origin, 0, &stage));
  if (wrapper == INVALID_NET_REF) { return delta_net_rule_error(runtime, runtime.diagnostic.message); }
  net_mutation_touch_node(net, wrapper);
  net.nodes.get_ref(wrapper).agent.practical.occurrence_order = assignment.branch;
 }
 }
 if (!delta_net_stage_precharge_growth(&stage, 0, 0, result.wires)
  || !net.wires.try_reserve(result.wires))
 { return delta_net_rule_error(runtime, "Could not reserve Delta lift wires"); }
 NetRef[] cleanup = stage.nodes[nodes:cleanup_count];
 usz cleanup_used = 0;
 if (delta_net_plan_containers(runtime, net, input, false, cleanup, &cleanup_used) != DELTA_WALK_COMPLETE)
 { return delta_net_rule_error(runtime, "Invalid lift cleanup plan"); }
 cleanup[cleanup_used] = spread;
 foreach (i, share : shares)
 {
  if ((usz)i == position) { continue; }
  usz source = i == op.arity ? (usz)op.arity + 1 : (usz)i;
  (void)delta_net_move_port(net, p.auxiliaries[source], net.nodes.get_ref(share).agent.replicator.principal);
 }
 usz output_index = 0;
 foreach (i, branch : branches)
 {
  Node* branch_node = net.nodes.get_ref(branch);
  if (branch_node.type == ERASER)
  {
   (void)delta_net_move_port(net, rep.auxiliaries[i], branch_node.agent.eraser.principal);
   continue;
  }
  PracticalAgent* body = &branch_node.agent.practical;
  connect(net, body.auxiliaries[op.arity], delta_net_principal(net, identities[i].function));
  foreach (j, share : shares)
  {
   if ((usz)j == position) { continue; }
   usz destination = j == op.arity ? (usz)op.arity + 1 : (usz)j;
   connect(net, body.auxiliaries[destination], net.nodes.get_ref(share).agent.replicator.auxiliaries[output_index]);
  }
  usz wrappers_start = identities[i].wrappers_start;
  NetRef[] wrappers = stage.nodes[wrappers_start:common_count];
  NetRef selected = delta_net_value_at(net, rep.auxiliaries[i]);
  NetRef wrapped = delta_net_connect_wrappers(net, wrappers, selected);
  if (common_count) { connect(net, body.auxiliaries[position], delta_net_principal(net, wrapped)); }
  else { (void)delta_net_move_port(net, rep.auxiliaries[i], body.auxiliaries[position]); }
  NetRef[] result_wrappers = stage.nodes[wrappers_start + common_count:coordinate_counts[i]];
  delta_net_connect_result_wrappers(net, identities[i].value_port, result_wrappers);
  connect(net, body.principal, net.nodes.get_ref(output).agent.replicator.auxiliaries[output_index++]);
 }
 // The original scope was shared with branch operations. Finish still needs
 // its own scope connection; give it one additional sharing occurrence.
 connect(net, p.auxiliaries[op.arity + 1], net.nodes.get_ref(shares[op.arity]).agent.replicator.auxiliaries[count]);
 delta_net_detach_containers(net, cleanup);
 runtime.next_origin++;
 stage.committed = true;
 delta_net_publish_finish(&finish, output);
 finished = true;
 bool cleaned = delta_net_retire_owners(&stage, cleanup);
 if (!delta_net_retire_finish(&finish)) { cleaned = false; }
 return cleaned ? result : delta_net_rule_error(runtime, "Lift cleanup failed");
}

// Flatten needs one assignment list per active level, which the recursive form
// kept in a per-level VLA. Regions now live in this growable arena so depth is
// limited only by admission, never by a fixed ceiling.
struct DeltaNetFlattenFrame
{
	NetRef value;
	usz child;
	usz region;
	usz region_capacity;
	usz assignments;
}

// Scratch admission shared by the shape walks: charge the execution workspace
// when one exists, and record an explicit refusal instead of borrowing memory
// the configured metadata budget has not admitted.
fn bool delta_net_admit_scratch(DeltaNetRuntime* runtime, usz bytes, String refusal) @private
{
	if (!runtime || !runtime.execution) return true;
	if (runtime.execution.reserve_reservation_budget(bytes)) return true;
	delta_net_fail(runtime, refusal);
	return false;
}

fn void delta_net_release_scratch(DeltaNetRuntime* runtime, usz bytes) @private
{
	if (!runtime || !runtime.execution || !bytes) return;
	runtime.execution.release_reservation_budget(bytes);
}

struct DeltaNetFlattenScratch
{
	DeltaNetRuntime* runtime;
	DeltaNetFlattenFrame[] frames;
	usz frame_capacity;
	DeltaNetAssignment[] arena;
	usz arena_capacity;
	usz arena_used;
}

fn bool DeltaNetFlattenScratch.init(&self, DeltaNetRuntime* runtime)
{
	*self = { .runtime = runtime };
	return true;
}

fn bool DeltaNetFlattenScratch.reserve(&self, usz frames)
{
	usz capacity = self.frame_capacity ? self.frame_capacity : 4;
	while (capacity < frames)
	{
		if (capacity > (usz)sz::max / (2 * (usz)DeltaNetFlattenFrame::size)) { capacity = frames; break; }
		capacity *= 2;
	}
	if (capacity <= self.frame_capacity) return true;
	if (capacity > (usz)sz::max / (usz)DeltaNetFlattenFrame::size) return false;
	usz bytes = capacity * (usz)DeltaNetFlattenFrame::size;
	usz old_bytes = self.frame_capacity * (usz)DeltaNetFlattenFrame::size;
	if (!delta_net_admit_scratch(self.runtime, bytes, "Flatten frames exceed the admitted metadata budget")) return false;
	DeltaNetFlattenFrame[]? allocation = alloc::new_array_try(mem, DeltaNetFlattenFrame, (sz)capacity);
	if (catch allocation)
	{
		delta_net_release_scratch(self.runtime, bytes);
		delta_net_fail(self.runtime, "Could not allocate flatten frames");
		return false;
	}
	DeltaNetFlattenFrame[] grown = allocation;
	for (usz i = 0; i < self.frame_capacity; i++) grown[i] = self.frames[i];
	if (self.frames.ptr) alloc::free(mem, self.frames);
	delta_net_release_scratch(self.runtime, old_bytes);
	self.frames = grown;
	self.frame_capacity = capacity;
	return true;
}

fn bool DeltaNetFlattenScratch.tail_region(&self, usz count, usz* offset)
{
	if (count > (usz)sz::max - self.arena_used) return false;
	usz needed = self.arena_used + count;
	if (needed > self.arena_capacity)
	{
		usz capacity = self.arena_capacity ? self.arena_capacity : 16;
		while (capacity < needed)
		{
			if (capacity > (usz)sz::max / 2) { capacity = needed; break; }
			capacity *= 2;
		}
		if (capacity > (usz)sz::max / (usz)DeltaNetAssignment::size) return false;
		usz bytes = capacity * (usz)DeltaNetAssignment::size;
		usz old_bytes = self.arena_capacity * (usz)DeltaNetAssignment::size;
		if (!delta_net_admit_scratch(self.runtime, bytes, "Flatten assignment arena exceeds the admitted metadata budget")) return false;
		DeltaNetAssignment[]? allocation = alloc::new_array_try(mem, DeltaNetAssignment, (sz)capacity);
		if (catch allocation)
		{
			delta_net_release_scratch(self.runtime, bytes);
			delta_net_fail(self.runtime, "Could not allocate flatten assignment arena");
			return false;
		}
		DeltaNetAssignment[] grown = allocation;
		for (usz i = 0; i < self.arena_used; i++) grown[i] = self.arena[i];
		if (self.arena.ptr) alloc::free(mem, self.arena);
		delta_net_release_scratch(self.runtime, old_bytes);
		self.arena = grown;
		self.arena_capacity = capacity;
	}
	*offset = self.arena_used;
	self.arena_used = needed;
	return true;
}

fn void DeltaNetFlattenScratch.deinit(&self)
{
	if (self.frames.ptr)
	{
		alloc::free(mem, self.frames);
		delta_net_release_scratch(self.runtime, self.frame_capacity * (usz)DeltaNetFlattenFrame::size);
	}
	if (self.arena.ptr)
	{
		alloc::free(mem, self.arena);
		delta_net_release_scratch(self.runtime, self.arena_capacity * (usz)DeltaNetAssignment::size);
	}
	*self = {};
}

fn DeltaNetWalkOutcome delta_net_flatten(DeltaNetRuntime* runtime, Net* net, NetRef value,
 DeltaNetAssignment[] assignments, usz assignment_count, NetRef[] leaves, usz* count, usz* visited)
{
 if (assignment_count > (usz)DELTA_NET_MAX_ASSIGNMENTS)
 { delta_net_fail(runtime, "Flatten seed assignments exceed the assignment bound"); return DELTA_WALK_INVALID; }
 DeltaNetFlattenScratch scratch;
 scratch.init(runtime);
 if (!scratch.reserve(1)) { return DELTA_WALK_EXHAUSTED; }
 defer scratch.deinit();
 usz root_offset;
 if (!scratch.tail_region(assignment_count, &root_offset)) { return DELTA_WALK_EXHAUSTED; }
 for (usz i = 0; i < assignment_count; i++) scratch.arena[root_offset + i] = assignments[i];
 // A leaf array is the exact output capacity; a count-only pass is bounded by
 // the live metadata credit.
 usz capacity = leaves.len ? leaves.len : delta_net_walk_capacity(runtime);
 usz used = 0;
 scratch.frames[used++] = { .value = value, .child = 0, .region = root_offset,
  .region_capacity = assignment_count, .assignments = assignment_count };
 while (used)
 {
  DeltaNetFlattenFrame* frame = &scratch.frames[used - 1];
  if (!frame.child)
  {
   if (!*visited)
   { delta_net_fail(runtime, "Flatten exceeds the admitted graph visit budget"); return DELTA_WALK_EXHAUSTED; }
   (*visited)--;
   usz list_used = frame.assignments;
   int compatible = delta_net_collect_assignments(
    net, frame.value, scratch.arena[frame.region:frame.region_capacity], &list_used);
   // A full region is a capacity refusal, not a malformed graph: retry with a
   // larger region before reporting a failure.
   while (compatible < 0 && list_used >= frame.region_capacity)
   {
    usz region_capacity = frame.region_capacity ? frame.region_capacity * 2 : 4;
    usz offset;
    if (!scratch.tail_region(region_capacity, &offset)) { return DELTA_WALK_EXHAUSTED; }
    for (usz i = 0; i < list_used; i++) scratch.arena[offset + i] = scratch.arena[frame.region + i];
    frame.region = offset;
    frame.region_capacity = region_capacity;
    compatible = delta_net_collect_assignments(
     net, frame.value, scratch.arena[frame.region:frame.region_capacity], &list_used);
   }
   if (compatible < 0) { return DELTA_WALK_INVALID; }
   if (!compatible) { used--; continue; }
   frame.assignments = list_used;
   NetRef current = delta_net_unwrap(net, frame.value);
   if (current == INVALID_NET_REF) { return DELTA_WALK_INVALID; }
   if (net.nodes.get_ref(current).type != REPLICATOR)
   {
    if (*count >= capacity)
    { delta_net_fail(runtime, "Flatten output exceeds the admitted alternative capacity"); return DELTA_WALK_EXHAUSTED; }
    if (leaves.len) { leaves[*count] = current; }
    (*count)++;
    used--;
    continue;
   }
  }
  NetRef current = delta_net_unwrap(net, frame.value);
  if (current == INVALID_NET_REF) { return DELTA_WALK_INVALID; }
  NetRef[] children = net.nodes.get_ref(current).agent.replicator.auxiliaries;
  if (frame.child >= children.len) { used--; continue; }
  usz child_index = frame.child++;
  usz parent_region = frame.region;
  usz list_count = frame.assignments;
  if (!scratch.reserve(used + 1)) { return DELTA_WALK_EXHAUSTED; }
  usz offset;
  if (!scratch.tail_region(list_count, &offset)) { return DELTA_WALK_EXHAUSTED; }
  for (usz i = 0; i < list_count; i++) scratch.arena[offset + i] = scratch.arena[parent_region + i];
  scratch.frames[used++] = { .value = delta_net_value_at(net, children[child_index]),
   .child = 0, .region = offset, .region_capacity = list_count, .assignments = list_count };
 }
 return DELTA_WALK_COMPLETE;
}

// Explicit frontier for graph shape probes. Host stack use stays constant: the
// pending set lives in this array, so nesting depth is bounded by the caller's
// visit budget instead of a fixed depth ceiling. A null reserve/release pair
// means the frontier is plain core scratch.
struct DeltaNetRefStack
{
	Allocator allocator;
	NetRef[] items;
	usz used;
	usz capacity;
	DeltaWorkspaceReserve reserve;
	DeltaWorkspaceRelease release;
	void* context;
}

fn bool DeltaNetRefStack.init(
	&self, Allocator allocator, DeltaWorkspaceReserve reserve = null,
	DeltaWorkspaceRelease release = null, void* context = null
)
{
	*self = { .allocator = allocator, .reserve = reserve, .release = release, .context = context };
	return true;
}

fn bool DeltaNetRefStack.push(&self, NetRef value)
{
	if (self.used == self.capacity)
	{
		usz capacity = self.capacity ? self.capacity * 2 : 4;
		if (capacity < self.capacity || capacity > (usz)sz::max / (usz)NetRef::size) return false;
		usz bytes = capacity * (usz)NetRef::size;
		usz old_bytes = self.capacity * (usz)NetRef::size;
		if (self.reserve && !self.reserve(bytes, self.context)) return false;
		NetRef[]? allocation = alloc::new_array_try(self.allocator, NetRef, (sz)capacity);
		if (catch allocation)
		{
			if (self.release) self.release(bytes, self.context);
			return false;
		}
		NetRef[] grown = allocation;
		for (usz i = 0; i < self.used; i++) grown[i] = self.items[i];
		if (self.items.ptr) alloc::free(self.allocator, self.items);
		if (self.release && old_bytes) self.release(old_bytes, self.context);
		self.items = grown;
		self.capacity = capacity;
	}
	self.items[self.used++] = value;
	return true;
}

fn void DeltaNetRefStack.deinit(&self)
{
	if (self.items.ptr)
	{
		alloc::free(self.allocator, self.items);
		if (self.release && self.capacity)
		{ self.release(self.capacity * (usz)NetRef::size, self.context); }
	}
	*self = {};
}

// Explicit walk outcome: a saturated count is an admitted-budget failure and
// must never be reported as a malformed graph.
enum DeltaNetWalkOutcome : char
{
	DELTA_WALK_COMPLETE,
	DELTA_WALK_EXHAUSTED,
	DELTA_WALK_INVALID,
}

// Count budget derived from the live metadata credit rather than a literal
// ceiling: how many NetRef-sized owners the remaining credit can still carry.
fn usz delta_net_walk_capacity(DeltaNetRuntime* runtime)
{
	if (!runtime || !runtime.execution) return usz::max;
	ulong available = runtime.execution.metadata_available_bytes.load();
	return (usz)(available / (ulong)NetRef::size);
}

fn DeltaNetWalkOutcome delta_net_container_leaves(DeltaNetRuntime* runtime, Net* net, NetRef value, usz* count)
{
 DeltaNetRefStack stack;
 stack.init(runtime.allocator,
  runtime.execution ? &delta_net_reserve_execution_workspace : null,
  runtime.execution ? &delta_net_release_execution_workspace : null, runtime.execution);
 defer stack.deinit();
 usz capacity = delta_net_walk_capacity(runtime);
 if (!stack.push(value))
 { delta_net_fail(runtime, "Leaf recount could not admit its traversal frontier"); return DELTA_WALK_EXHAUSTED; }
 while (stack.used)
 {
  NetRef current = stack.items[--stack.used];
  if (!net.nodes.contains_ref(current)) return DELTA_WALK_INVALID;
  Node* node = net.nodes.get_ref(current);
  NetRef[] children;
  if (node.type == REPLICATOR) { children = node.agent.replicator.auxiliaries; }
  else if (node.type == NET_BRANCH_AGENT) { children = node.agent.practical.auxiliaries; }
  else
  {
   (*count)++;
   if (*count >= capacity)
   { delta_net_fail(runtime, "Leaf recount exceeds the admitted metadata budget"); return DELTA_WALK_EXHAUSTED; }
   continue;
  }
  foreach (aux : children)
  {
   if (!stack.push(delta_net_value_at(net, aux)))
   { delta_net_fail(runtime, "Leaf recount could not admit its traversal frontier"); return DELTA_WALK_EXHAUSTED; }
  }
 }
 return DELTA_WALK_COMPLETE;
}
// Count first, then fill preadmitted scratch outside stage.used: borrowed
// consumed owners must never enter the stage's abort-owned node list. Owners are
// recorded in pre-order, so children are pushed in reverse before popping.
fn DeltaNetWalkOutcome delta_net_plan_containers(
 DeltaNetRuntime* runtime, Net* net, NetRef value, bool spreads, NetRef[] owners, usz* count
) @private
{
 DeltaNetRefStack stack;
 stack.init(runtime.allocator,
  runtime.execution ? &delta_net_reserve_execution_workspace : null,
  runtime.execution ? &delta_net_release_execution_workspace : null, runtime.execution);
 defer stack.deinit();
 if (!stack.push(value))
 { delta_net_fail(runtime, "Container plan could not admit its traversal frontier"); return DELTA_WALK_EXHAUSTED; }
 // The preadmitted owner array is the exact output capacity; a count-only pass
 // is bounded by the live metadata credit instead of a literal node quota.
 usz capacity = owners.len ? owners.len : delta_net_walk_capacity(runtime);
 while (stack.used)
 {
  NetRef current = stack.items[--stack.used];
  if (!net.nodes.contains_ref(current)) return DELTA_WALK_INVALID;
  Node* node = net.nodes.get_ref(current);
  NetRef[] children;
  if (spreads && node.type == REPLICATOR) { children = node.agent.replicator.auxiliaries; }
  else if (node.type == NET_BRANCH_AGENT) { children = node.agent.practical.auxiliaries; }
  else { continue; }
  if (*count >= capacity)
  { delta_net_fail(runtime, "Container plan exceeds the admitted metadata budget"); return DELTA_WALK_EXHAUSTED; }
  if (owners.len) { owners[*count] = current; }
  (*count)++;
  for (usz i = children.len; i > 0; i--)
  {
   if (!stack.push(delta_net_value_at(net, children[i - 1])))
   { delta_net_fail(runtime, "Container plan could not admit its traversal frontier"); return DELTA_WALK_EXHAUSTED; }
  }
 }
 return DELTA_WALK_COMPLETE;
}

fn void delta_net_detach_containers(Net* net, NetRef[] owners) @private
{
 foreach (owner : owners)
 {
  NetRef principal = delta_net_principal(net, owner);
  NetRef wire = net.ports.get_ref(principal).wire_id;
  if (net.wires.contains_ref(wire)) { disconnect(net, wire); }
 }
}

fn bool delta_net_retire_owners(DeltaNetStage* stage, NetRef[] owners) @private
{
 bool cleaned = true;
 foreach (owner : owners)
 {
  if (!delta_net_destroy_checked(stage.runtime, stage, owner)) { cleaned = false; }
 }
 return cleaned;
}

fn usz delta_net_erase_container_leaves(Net* net, NetRef[] owners, NetRef[] erasers) @private
{
 usz used = 0;
 foreach (owner : owners)
 {
  Node* node = net.nodes.get_ref(owner);
  NetRef[] children = node.type == REPLICATOR
   ? node.agent.replicator.auxiliaries : node.agent.practical.auxiliaries;
  foreach (aux : children)
  {
   NetRef child = delta_net_value_at(net, aux);
   if (child == INVALID_NET_REF) { continue; }
   AgentType type = net.nodes.get_ref(child).type;
   if (type == REPLICATOR || type == NET_BRANCH_AGENT) { continue; }
   assert(used < erasers.len);
   (void)delta_net_move_port(net, aux, net.nodes.get_ref(erasers[used++]).agent.eraser.principal);
  }
 }
 return used;
}

// Post-order frame: a child's inferred type is combined at its parent, so the
// frontier carries per-frame results instead of recursing through C3 frames.
// `container` records that this frame's own node was a replicator, letting the
// parent unwrap an interned Spread type exactly as the recursive form did.
struct DeltaNetTypeFrame
{
	NetRef value;
	usz child;
	mitos::TypeId element;
	mitos::TypeId result;
	bool container;
	bool has_element;
	bool resolved;
}

struct DeltaNetTypeStack
{
	Allocator allocator;
	DeltaNetTypeFrame[] frames;
	usz used;
	usz capacity;
	DeltaWorkspaceReserve reserve;
	DeltaWorkspaceRelease release;
	void* context;
}

fn bool DeltaNetTypeStack.init(&self, DeltaNetRuntime* runtime)
{
	*self = { .allocator = runtime.allocator,
	 .reserve = runtime.execution ? &delta_net_reserve_execution_workspace : null,
	 .release = runtime.execution ? &delta_net_release_execution_workspace : null,
	 .context = runtime.execution };
	return true;
}

fn bool DeltaNetTypeStack.push(&self, DeltaNetTypeFrame frame)
{
	if (self.used == self.capacity)
	{
		usz capacity = self.capacity ? self.capacity * 2 : 4;
		if (capacity < self.capacity || capacity > (usz)sz::max / (usz)DeltaNetTypeFrame::size) return false;
		usz bytes = capacity * (usz)DeltaNetTypeFrame::size;
		usz old_bytes = self.capacity * (usz)DeltaNetTypeFrame::size;
		if (self.reserve && !self.reserve(bytes, self.context)) return false;
		DeltaNetTypeFrame[]? allocation = alloc::new_array_try(self.allocator, DeltaNetTypeFrame, (sz)capacity);
		if (catch allocation)
		{
			if (self.release) self.release(bytes, self.context);
			return false;
		}
		DeltaNetTypeFrame[] grown = allocation;
		for (usz i = 0; i < self.used; i++) grown[i] = self.frames[i];
		if (self.frames.ptr) alloc::free(self.allocator, self.frames);
		if (self.release && old_bytes) self.release(old_bytes, self.context);
		self.frames = grown;
		self.capacity = capacity;
	}
	self.frames[self.used++] = frame;
	return true;
}

fn void DeltaNetTypeStack.deinit(&self)
{
	if (self.frames.ptr)
	{
		alloc::free(self.allocator, self.frames);
		if (self.release && self.capacity)
		{ self.release(self.capacity * (usz)DeltaNetTypeFrame::size, self.context); }
	}
	*self = {};
}

fn mitos::TypeId delta_net_runtime_type(DeltaNetRuntime* runtime, NetRef value, uint span = 0)
{
 DeltaNetTypeStack stack;
 stack.init(runtime);
 defer stack.deinit();
 if (!stack.push({ .value = value }))
 { delta_net_fail(runtime, "Spread type inference could not admit its traversal frontier", span); return mitos::TYPE_ID_INVALID; }
 while (stack.used)
 {
  DeltaNetTypeFrame* frame = &stack.frames[stack.used - 1];
  if (frame.resolved)
  {
   mitos::TypeId result = frame.result;
   bool container = frame.container;
   stack.used--;
   if (!stack.used) { return result; }
   DeltaNetTypeFrame* parent = &stack.frames[stack.used - 1];
   if (!result) { return mitos::TYPE_ID_INVALID; }
   if (container)
   {
    mitos::TypeDescriptor* descriptor = mitos::type_descriptor(&runtime.program.types, result);
    result = descriptor.arguments[0];
   }
   if (!parent.has_element) { parent.element = result; parent.has_element = true; }
   else if (parent.element != result)
   { delta_net_fail(runtime, "spread alternatives must have one concrete element type", span); return mitos::TYPE_ID_INVALID; }
   continue;
  }
  if (!frame.child)
  {
   NetRef current = delta_net_unwrap(runtime.net, frame.value);
   if (current == INVALID_NET_REF)
   { delta_net_fail(runtime, "Type inspection requires a reduced value", span); return mitos::TYPE_ID_INVALID; }
   if (runtime.net.nodes.get_ref(current).type != REPLICATOR)
   {
    frame.result = (mitos::TypeId)runtime.net.nodes.get_ref(current).agent.practical.type_id;
    frame.resolved = true;
    continue;
   }
   frame.container = true;
  }
  NetRef current = delta_net_unwrap(runtime.net, frame.value);
  if (current == INVALID_NET_REF)
  { delta_net_fail(runtime, "Type inspection requires a reduced value", span); return mitos::TYPE_ID_INVALID; }
  NetRef[] children = runtime.net.nodes.get_ref(current).agent.replicator.auxiliaries;
  if (frame.child >= children.len)
  {
   frame.result = delta_net_intern_unary(runtime, mitos::TYPE_ID_SPREAD, frame.element, span);
   frame.resolved = true;
   continue;
  }
  usz index = frame.child++;
  NetRef child = delta_net_value_at(runtime.net, children[index]);
  if (!stack.push({ .value = child }))
  { delta_net_fail(runtime, "Spread type inference could not admit its traversal frontier", span); return mitos::TYPE_ID_INVALID; }
 }
 return mitos::TYPE_ID_INVALID;
}

fn DeltaLeafResult delta_net_data_operation(DeltaNetRuntime* runtime, NetRef operation, bool commit)
{
 Net* net = runtime.net;
 PracticalAgent* p = &net.nodes.get_ref(operation).agent.practical;
 if (p.descriptor >= runtime.image.operations.len) { return delta_net_rule_error(runtime, "Invalid Delta operation descriptor"); }
 DeltaNetOperation* op = &runtime.image.operations[p.descriptor];
 uint span = op.span ? op.span : p.semantic_id;
 switch (op.kind)
 {
 case NET_PRIMITIVE:
 case NET_CONSTRUCT:
 case NET_TYPE_VALUE:
 case NET_TYPE_OF:
 case NET_ASSERT_TYPE:
 case NET_SPREAD:
 case NET_GATHER:
 case NET_ARRAY_OF:
 case NET_ARRAY_LENGTH:
 case NET_ARRAY_AT:
 case NET_RETURN: break;
 default: return delta_net_blocked();
 }
 if (op.internal || p.auxiliaries.len != (sz)op.arity + 2 || op.arity > DELTA_NET_MAX_ALTERNATIVES)
 { return delta_net_rule_error(runtime, "Invalid Delta data operand layout", op.span); }
 foreach (aux : p.auxiliaries[:op.arity])
 {
  DeltaNetReadiness readiness = delta_net_ready(runtime, delta_net_value_at(net, aux));
  if (readiness != DELTA_NET_READY) { return delta_net_readiness_leaf(runtime, readiness, aux); }
 }
 if (op.kind == NET_CONSTRUCT || op.kind == NET_ARRAY_OF || op.kind == NET_GATHER || op.kind == NET_SPREAD)
 {
  foreach (aux : p.auxiliaries[:op.arity])
  {
   usz remaining = delta_net_value_budget(net);
   DeltaNetCellContainment containment = delta_net_has_live_cell(
    runtime, delta_net_value_at(net, aux), &remaining);
   if (containment != DELTA_CELL_ABSENT)
   {
    // Exhaustion and malformed metadata keep their own recorded diagnostic.
    if (containment == DELTA_CELL_EXHAUSTED || containment == DELTA_CELL_INVALID)
    { return delta_net_rule_error(runtime, runtime.diagnostic.message, op.span); }
    String message = op.kind == NET_CONSTRUCT ? "live Cell cannot be embedded in a constructor value"
     : op.kind == NET_ARRAY_OF ? "live Cell cannot be embedded in an Array"
     : op.kind == NET_GATHER ? "gather cannot replicate a live Cell" : "spread cannot replicate a live Cell";
    return delta_net_rule_error(runtime, message, op.span);
   }
  }
 }
 if (op.kind == NET_PRIMITIVE || op.kind == NET_CONSTRUCT)
 {
  DeltaLeafResult lifted = delta_net_lift_rule(runtime, operation, commit);
  if (lifted.status != DELTA_LEAF_BLOCKED) { return lifted; }
 }
 DeltaNetAssignment[DELTA_NET_MAX_ASSIGNMENTS] assignments @noinit;
 usz assignment_count = 0;
 if (op.kind == NET_PRIMITIVE || op.kind == NET_CONSTRUCT || op.kind == NET_ARRAY_OF
  || op.kind == NET_ARRAY_LENGTH || op.kind == NET_ARRAY_AT)
 {
  foreach (aux : p.auxiliaries[:op.arity])
  {
   int compatible = delta_net_collect_assignments(net, delta_net_value_at(net, aux), assignments[..], &assignment_count);
   if (compatible <= 0) { return delta_net_rule_error(runtime, "Data operation has inconsistent spread assignments", op.span); }
  }
 }
 AgentType result_kind = I64_AGENT;
 mitos::TypeId result_type = mitos::TYPE_ID_I64;
 long payload = 0;
 usz result_arity = 0;
 usz first_field = 0;
 NetRef selected = INVALID_NET_REF;
 NetRef input = op.arity ? delta_net_value_at(net, p.auxiliaries[0]) : INVALID_NET_REF;
 NetRef bare = input == INVALID_NET_REF ? INVALID_NET_REF : delta_net_unwrap(net, input);
 PracticalAgent* first = bare != INVALID_NET_REF && net.nodes.get_ref(bare).type != REPLICATOR ? &net.nodes.get_ref(bare).agent.practical : null;
 mitos::TypeId element_type = mitos::TYPE_ID_INVALID;
 mitos::DeltaConstructorDescriptor* constructor = null;
 usz flat_count = 0;
 switch (op.kind)
 {
 case NET_RETURN:
  if (op.arity != 1) { return delta_net_rule_error(runtime, "Delta return requires one value", op.span); }
  selected = input;
 case NET_PRIMITIVE:
  if (op.arity != 2 || op.target >= runtime.program.primitives.len)
  { return delta_net_rule_error(runtime, "invalid primitive descriptor in DeltaProgram", op.span); }
  NetRef right = delta_net_unwrap(net, delta_net_value_at(net, p.auxiliaries[1]));
  PracticalAgent* second = &net.nodes.get_ref(right).agent.practical;
  mitos::DeltaPrimitiveOp primitive = runtime.program.primitives[op.target].operation;
  if (primitive == mitos::DeltaPrimitiveOp.DELTA_PRIMITIVE_EQUAL)
  {
   payload = delta_net_equal(runtime, bare, right) ? 1 : 0;
   result_type = mitos::TYPE_ID_BOOL;
   if (runtime.failed) { return delta_net_rule_error(runtime, runtime.diagnostic.message); }
  }
  else
  {
   if (!first || net.nodes.get_ref(bare).type != I64_AGENT || net.nodes.get_ref(right).type != I64_AGENT
    || first.type_id != (uint)mitos::TYPE_ID_I64 || second.type_id != (uint)mitos::TYPE_ID_I64)
   { return delta_net_rule_error(runtime, "integer primitive received a non-I64 value", op.span); }
   long lhs = first.payload;
   long rhs = second.payload;
   switch (primitive)
   {
   case DELTA_PRIMITIVE_ADD: payload = (long)((ulong)lhs + (ulong)rhs);
   case DELTA_PRIMITIVE_SUBTRACT: payload = (long)((ulong)lhs - (ulong)rhs);
   case DELTA_PRIMITIVE_MULTIPLY: payload = (long)((ulong)lhs * (ulong)rhs);
   case DELTA_PRIMITIVE_DIVIDE:
    if (!rhs) { return delta_net_rule_error(runtime, "division by zero", op.span); }
    if (lhs == long::min && rhs == -1) { return delta_net_rule_error(runtime, "integer overflow in division", op.span); }
    payload = lhs / rhs;
   case DELTA_PRIMITIVE_REMAINDER:
    if (!rhs) { return delta_net_rule_error(runtime, "remainder by zero", op.span); }
    payload = lhs == long::min && rhs == -1 ? 0 : lhs % rhs;
   case DELTA_PRIMITIVE_LESS: payload = lhs < rhs ? 1 : 0; result_type = mitos::TYPE_ID_BOOL;
   case DELTA_PRIMITIVE_LESS_EQUAL: payload = lhs <= rhs ? 1 : 0; result_type = mitos::TYPE_ID_BOOL;
   case DELTA_PRIMITIVE_GREATER: payload = lhs > rhs ? 1 : 0; result_type = mitos::TYPE_ID_BOOL;
   case DELTA_PRIMITIVE_GREATER_EQUAL: payload = lhs >= rhs ? 1 : 0; result_type = mitos::TYPE_ID_BOOL;
   default: return delta_net_rule_error(runtime, "unknown primitive operation in DeltaProgram", op.span);
   }
  }
 case NET_CONSTRUCT:
  if (op.target >= runtime.program.constructors.len) { return delta_net_rule_error(runtime, "invalid constructor descriptor in DeltaProgram", op.span); }
  constructor = &runtime.program.constructors[op.target];
  if (constructor.fields.len != op.arity) { return delta_net_rule_error(runtime, "constructor node disagrees with its field layout", op.span); }
  result_type = constructor.runtime_type;
  result_kind = result_type == mitos::TYPE_ID_UNIT && !op.arity ? I64_AGENT : CONSTRUCTOR_AGENT;
  result_arity = op.arity;
  foreach (i, aux : p.auxiliaries[:op.arity])
  {
   NetRef field = delta_net_unwrap(net, delta_net_value_at(net, aux));
   if (!constructor.parameters.len && !delta_net_assert_type(runtime, delta_net_value_type(net, field), constructor.field_types[i], op.span))
   { return delta_net_rule_error(runtime, runtime.diagnostic.message); }
  }
 case NET_TYPE_VALUE:
  if (op.arity) { return delta_net_rule_error(runtime, "Type value operation has unexpected operands", op.span); }
  result_kind = TYPE_VALUE_AGENT;
  payload = p.payload > 0 ? p.payload : (long)op.type_id;
  if (!mitos::type_id_is_valid(&runtime.program.types, (mitos::TypeId)payload))
  { return delta_net_rule_error(runtime, "Type value represents an invalid TypeId", op.span); }
 case NET_TYPE_OF:
  if (op.arity != 1) { return delta_net_rule_error(runtime, "typeOf requires one input", op.span); }
  result_kind = TYPE_VALUE_AGENT;
 case NET_ASSERT_TYPE:
  if (op.arity != 1) { return delta_net_rule_error(runtime, "Type assertion requires one input", span); }
  selected = input;
  if (net.nodes.get_ref(bare).type != REPLICATOR
   && !delta_net_assert_type(runtime, delta_net_value_type(net, bare), p.payload > 0 ? (mitos::TypeId)p.payload : op.type_id, span))
  { return delta_net_rule_error(runtime, runtime.diagnostic.message); }
 case NET_ARRAY_OF:
  if (!op.arity || !first || net.nodes.get_ref(bare).type != TYPE_VALUE_AGENT)
  { return delta_net_rule_error(runtime, "arrayOf requires a concrete element Type", op.span); }
  element_type = (mitos::TypeId)first.payload;
  mitos::TypeDescriptor* element = mitos::type_descriptor(&runtime.program.types, element_type);
  if (!element || element_type == mitos::TYPE_ID_ANY || element.kind == mitos::TypeDescriptorKind.TYPE_DESCRIPTOR_ABSTRACT || element.arity)
  { return delta_net_rule_error(runtime, "arrayOf requires a concrete element Type", op.span); }
  foreach (aux : p.auxiliaries[1:(usz)op.arity - 1])
  {
   if (delta_net_value_type(net, delta_net_value_at(net, aux)) != element_type)
   { return delta_net_rule_error(runtime, "arrayOf elements must match the concrete element Type; gather Spread explicitly", op.span); }
  }
  result_kind = ARRAY_AGENT;
  result_arity = (usz)op.arity - 1;
  first_field = 1;
 case NET_ARRAY_LENGTH:
 case NET_ARRAY_AT:
  if (op.arity != (op.kind == NET_ARRAY_LENGTH ? 1 : 2))
  { return delta_net_rule_error(runtime, "Array operation arity mismatch", op.span); }
  if (!first || net.nodes.get_ref(bare).type != ARRAY_AGENT)
  { return delta_net_rule_error(runtime, "Array operation requires Array; gather Spread explicitly", op.span); }
  if (op.kind == NET_ARRAY_LENGTH) { payload = (long)first.auxiliaries.len; }
  else
  {
   NetRef index = delta_net_unwrap(net, delta_net_value_at(net, p.auxiliaries[1]));
   if (net.nodes.get_ref(index).type != I64_AGENT || delta_net_value_type(net, index) != mitos::TYPE_ID_I64)
   { return delta_net_rule_error(runtime, "at requires an I64 index", op.span); }
   long offset = net.nodes.get_ref(index).agent.practical.payload;
   if (offset < 0 || (ulong)offset >= first.auxiliaries.len) { return delta_net_rule_error(runtime, "Array index out of bounds", op.span); }
   selected = delta_net_value_at(net, first.auxiliaries[(usz)offset]);
  }
 case NET_SPREAD:
  if (!op.arity || !op.origin || op.origin > (ulong)long::max)
  { return delta_net_rule_error(runtime, "spread requires a stable origin and at least one alternative", op.span); }
  foreach (aux : p.auxiliaries[:op.arity])
  {
   mitos::TypeId current = delta_net_spread_element_type(runtime, delta_net_value_at(net, aux));
   if (!current) { return delta_net_rule_error(runtime, runtime.diagnostic.message, op.span); }
   if (!element_type) { element_type = current; }
   else if (element_type != current) { return delta_net_rule_error(runtime, "spread alternatives must have one concrete element type", op.span); }
  }
  result_kind = REPLICATOR;
  result_arity = op.arity;
 case NET_GATHER:
  if (op.arity != 1 || net.nodes.get_ref(bare).type != REPLICATOR)
  { return delta_net_rule_error(runtime, "gather strictly requires a spread", op.span); }
  usz remaining = delta_net_value_budget(net);
  DeltaNetAssignment[DELTA_NET_MAX_ASSIGNMENTS] coordinates @noinit;
  if (delta_net_flatten(runtime, net, input, coordinates[..], 0, {}, &flat_count, &remaining) != DELTA_WALK_COMPLETE
   || !flat_count)
  { return delta_net_rule_error(runtime, "Gather exceeds its bounded compatible alternative count", op.span); }
  result_kind = ARRAY_AGENT;
  result_arity = flat_count;
 default: return delta_net_blocked();
 }
 if (selected != INVALID_NET_REF) { result_type = delta_net_value_type(net, selected); }
 usz extra = result_kind == REPLICATOR ? op.arity : assignment_count;
 usz discard_count = op.kind == NET_ARRAY_AT ? first.auxiliaries.len : 0;
 if (op.kind == NET_GATHER && delta_net_container_leaves(runtime, net, input, &discard_count) != DELTA_WALK_COMPLETE)
 { return delta_net_rule_error(runtime, "Gather exceeds its bounded source alternative count", op.span); }
 usz nodes = 2 + (usz)op.arity + extra + discard_count;
 usz ports = 5 + (usz)op.arity + result_arity + 2 * extra + discard_count;
 DeltaLeafResult result = { .status = DELTA_LEAF_REWRITE, .demand_port = INVALID_NET_REF,
  .nodes = nodes, .ports = ports, .wires = 1 + result_arity + extra,
  .payload_bytes = (nodes + ports + flat_count + extra + (usz)op.arity * 2) * (usz)NetRef::size };
 if (!commit) { return result; }
 usz cleanup_count = 0;
 bool cleanup_input = op.kind == NET_GATHER || op.kind == NET_ARRAY_AT;
 bool cleanup_fields = !cleanup_input && result_kind != REPLICATOR
  && selected == INVALID_NET_REF && result_arity != 0;
 if (cleanup_input)
 {
  if (delta_net_plan_containers(runtime, net, input, op.kind == NET_GATHER, {}, &cleanup_count) != DELTA_WALK_COMPLETE)
  { return delta_net_rule_error(runtime, "Data cleanup exceeds its graph bound"); }
  if (op.kind == NET_ARRAY_AT) { cleanup_count++; }
 }
 else if (cleanup_fields)
 {
  foreach (aux : p.auxiliaries[first_field:result_arity])
  {
   if (delta_net_plan_containers(runtime, net, delta_net_value_at(net, aux), false, {}, &cleanup_count) != DELTA_WALK_COMPLETE)
   { return delta_net_rule_error(runtime, "Field cleanup exceeds its graph bound"); }
  }
 }
 DeltaNetStage stage;
 if (!stage.init(runtime, nodes + cleanup_count)) { return delta_net_rule_error(runtime, runtime.diagnostic.message); }
 defer stage.deinit();
 NetRef[] cleanup = stage.nodes[nodes:cleanup_count];
 usz cleanup_used = 0;
 if (cleanup_input)
 {
  if (delta_net_plan_containers(runtime, net, input, op.kind == NET_GATHER, cleanup, &cleanup_used) != DELTA_WALK_COMPLETE)
  { return delta_net_rule_error(runtime, "Invalid data cleanup plan"); }
  if (op.kind == NET_ARRAY_AT) { cleanup[cleanup_used++] = bare; }
 }
 else if (cleanup_fields)
 {
  foreach (aux : p.auxiliaries[first_field:result_arity])
  {
   if (delta_net_plan_containers(runtime, net, delta_net_value_at(net, aux), false, cleanup, &cleanup_used) != DELTA_WALK_COMPLETE)
   { return delta_net_rule_error(runtime, "Invalid field cleanup plan"); }
  }
 }
 if (!stage.precharge_leaf(result)) { return delta_net_rule_error(runtime, runtime.diagnostic.message); }
 DeltaNetFinish finish;
 if (!delta_net_prepare_finish(runtime, operation, &finish)) { return delta_net_rule_error(runtime, runtime.diagnostic.message); }
 bool finished = false;
 defer { if (!finished) { delta_net_discard_finish(&finish); } }
 NetRef[]? leaves_allocation = alloc::new_array_try(runtime.allocator, NetRef, (sz)flat_count);
 if (catch leaves_allocation) { return delta_net_rule_error(runtime, "Could not allocate bounded gather endpoints", op.span); }
 NetRef[] leaves = leaves_allocation;
 defer alloc::free(runtime.allocator, leaves);
 if (op.kind == NET_GATHER)
 {
  usz used = 0;
  usz remaining = delta_net_value_budget(net);
  DeltaNetAssignment[DELTA_NET_MAX_ASSIGNMENTS] coordinates @noinit;
  if (delta_net_flatten(runtime, net, input, coordinates[..], 0, leaves, &used, &remaining) != DELTA_WALK_COMPLETE)
  { return delta_net_rule_error(runtime, "Invalid gather graph", op.span); }
  element_type = delta_net_value_type(net, leaves[0]);
  foreach (leaf : leaves)
  {
   if (delta_net_value_type(net, leaf) != element_type)
   { return delta_net_rule_error(runtime, "spread alternatives must have one concrete element type", op.span); }
  }
 }
 if (constructor && constructor.parameters.len)
 {
  mitos::TypeId[]? types_allocation = alloc::new_array_try(runtime.allocator, mitos::TypeId, (sz)op.arity);
  if (catch types_allocation) { return delta_net_rule_error(runtime, "Could not allocate constructor type inference", op.span); }
  mitos::TypeId[] types = types_allocation;
  defer alloc::free(runtime.allocator, types);
  foreach (i, aux : p.auxiliaries[:op.arity]) { types[i] = delta_net_value_type(net, delta_net_value_at(net, aux)); }
  mitos::MitosDiagnostic diagnostic;
  mitos::TypeCompatibilityBudget budget = delta_net_type_budget(runtime);
  // Same span-to-location conversion the annotation path uses; an absent span
  // stays the default location.
  mitos::MitosSpan location;
  if (op.span && op.span <= runtime.program.spans.len) { location = runtime.program.spans[op.span - 1]; }
  mitos::TypeCompatibilityResult inferred = mitos::infer_constructor_instance(
   &runtime.program.types, constructor.type_constructor, constructor.parameters,
   constructor.field_patterns, types, &result_type, &diagnostic, location, &budget);
  if (inferred != mitos::TypeCompatibilityResult.TYPE_COMPATIBLE)
  {
   // Exhaustion is admitted failure with no diagnostic; every other failure
   // keeps the specific reason the policy recorded.
   if (inferred == mitos::TypeCompatibilityResult.TYPE_RESOURCE_EXHAUSTED)
   {
    delta_net_fail(runtime, "Type compatibility budget exhausted", op.span);
    return delta_net_rule_error(runtime, runtime.diagnostic.message, op.span);
   }
   delta_net_fail(runtime, diagnostic.message.len ? diagnostic.message : "Invalid type metadata", op.span);
   diagnostic.deinit();
   return delta_net_rule_error(runtime, runtime.diagnostic.message, op.span);
  }
 }
 if (op.kind == NET_TYPE_OF)
 {
  payload = (long)delta_net_runtime_type(runtime, input, op.span);
  if (!payload) { return delta_net_rule_error(runtime, runtime.diagnostic.message); }
 }
 if (result_kind == TYPE_VALUE_AGENT) { result_type = delta_net_intern_unary(runtime, mitos::TYPE_ID_TYPE, (mitos::TypeId)payload, op.span); }
 if (result_kind == ARRAY_AGENT) { result_type = delta_net_intern_unary(runtime, mitos::TYPE_ID_ARRAY, element_type, op.span); }
 if (op.kind == NET_ASSERT_TYPE && net.nodes.get_ref(bare).type == REPLICATOR)
 {
  mitos::TypeId actual = delta_net_runtime_type(runtime, input, span);
  if (!actual || !delta_net_assert_type(runtime, actual, p.payload > 0 ? (mitos::TypeId)p.payload : op.type_id, span))
  { return delta_net_rule_error(runtime, runtime.diagnostic.message); }
 }
 if (runtime.failed) { return delta_net_rule_error(runtime, runtime.diagnostic.message); }
 NetRef value = selected;
 if (value == INVALID_NET_REF)
 {
  value = stage.keep(result_kind == REPLICATOR
   ? delta_net_new_replicator(runtime, result_arity, PARENT, 0, true, op.origin, &stage)
   : delta_net_new_agent(runtime, result_kind, result_arity, (uint)result_type, payload, op.target, &stage));
  if (value == INVALID_NET_REF) { return delta_net_rule_error(runtime, runtime.diagnostic.message); }
 }
 usz wrappers_start = stage.used;
for (usz i = 0; i < extra; i++)
{
 ulong origin = result_kind == REPLICATOR ? op.origin : assignments[i].origin;
 NetRef wrapper = stage.keep(delta_net_new_agent(runtime, NET_BRANCH_AGENT, 1, (uint)result_type, (long)origin, 0, &stage));
 if (wrapper == INVALID_NET_REF) { return delta_net_rule_error(runtime, runtime.diagnostic.message); }
 net_mutation_touch_node(net, wrapper);
 net.nodes.get_ref(wrapper).agent.practical.occurrence_order = result_kind == REPLICATOR ? i : assignments[i].branch;
}
usz erasers_start = stage.used;
for (usz i = 0; i < discard_count; i++)
{
 if (stage.keep(delta_net_new_eraser(runtime, CHILD, &stage)) == INVALID_NET_REF) { return delta_net_rule_error(runtime, runtime.diagnostic.message); }
}
 if (!delta_net_stage_precharge_growth(&stage, 0, 0, result.wires)
  || !net.wires.try_reserve(result.wires))
 { return delta_net_rule_error(runtime, "Could not reserve Delta result wires", op.span); }
 NetRef[] wrappers = stage.nodes[wrappers_start:extra];
 usz erasers_used = 0;
if (result_kind == REPLICATOR)
{
 Replicator* spread = &net.nodes.get_ref(value).agent.replicator;
 foreach (i, wrapper : wrappers)
 {
  PracticalAgent* branch = &net.nodes.get_ref(wrapper).agent.practical;
  NetRef branch_value = delta_net_value_at(net, p.auxiliaries[i]);
  // Same-generation type fill on a staged birth: touch before the write.
  net_mutation_touch_node(net, wrapper);
  branch.type_id = (uint)delta_net_value_type(net, branch_value);
  (void)delta_net_move_port(net, p.auxiliaries[i], branch.auxiliaries[0]);
  connect(net, branch.principal, spread.auxiliaries[i]);
 }
}
 else if (op.kind == NET_GATHER)
 {
  PracticalAgent* array = &net.nodes.get_ref(value).agent.practical;
  foreach (i, leaf : leaves)
  { (void)delta_net_move_port(net, delta_net_peer(net, delta_net_principal(net, leaf)), array.auxiliaries[i]); }
  erasers_used = delta_net_erase_container_leaves(net, cleanup, stage.nodes[erasers_start:discard_count]);
 }
 else if (op.kind == NET_ARRAY_AT)
 {
  (void)delta_net_move_port(net, delta_net_peer(net, delta_net_principal(net, selected)),
   net.nodes.get_ref(finish.call).agent.practical.auxiliaries[1]);
  foreach (aux : first.auxiliaries)
  {
   if (delta_net_peer(net, aux) != INVALID_NET_REF)
   { (void)delta_net_move_port(net, aux, net.nodes.get_ref(stage.nodes[erasers_start + erasers_used++]).agent.eraser.principal); }
  }
 }
 else if (selected == INVALID_NET_REF && result_arity)
 {
  PracticalAgent* aggregate = &net.nodes.get_ref(value).agent.practical;
  foreach (i, aux : aggregate.auxiliaries)
  {
   NetRef root = delta_net_value_at(net, p.auxiliaries[first_field + (usz)i]);
   NetRef field = delta_net_unwrap(net, root);
   (void)delta_net_move_port(net, delta_net_peer(net, delta_net_principal(net, field)), aux);
  }
 }
 if (result_kind != REPLICATOR && extra) { value = delta_net_connect_wrappers(net, wrappers, value); }
 delta_net_detach_containers(net, cleanup);
 // Unused erasers leave abort ownership before retirement, never as stale
 // generations in the stage node list.
 NetRef[] empty_erasers = stage.nodes[erasers_start + erasers_used:discard_count - erasers_used];
 stage.used = erasers_start + erasers_used;
 stage.committed = true;
 delta_net_publish_finish(&finish, value);
 finished = true;
 bool cleaned = delta_net_retire_owners(&stage, cleanup);
 if (!delta_net_retire_owners(&stage, empty_erasers)) { cleaned = false; }
 if (!delta_net_retire_finish(&finish)) { cleaned = false; }
 return cleaned ? result : delta_net_rule_error(runtime, "Data cleanup failed");
}

fn DeltaLeafResult delta_net_value_rule(Net* net, NetRef incoming, bool commit, DeltaNetRuntime* runtime)
{
 if (!runtime || runtime.failed) { return { .status = DELTA_LEAF_ERROR, .demand_port = INVALID_NET_REF,
  .diagnostic = runtime ? runtime.diagnostic.message : "Missing Delta value runtime" }; }
 if (!net || net != runtime.net || !net.ports.contains_ref(incoming)) { return delta_net_rule_error(runtime, "Invalid Delta value demand"); }
 NetRef reference = net.ports.get_ref(incoming).node_id;
 if (!net.nodes.contains_ref(reference)) { return delta_net_blocked(); }
 Node* node = net.nodes.get_ref(reference);
 NetRef principal = delta_net_principal(net, reference);
 NetRef peer = delta_net_peer(net, principal);
 if ((is_practical_agent_type(node.type) || node.type == REPLICATOR && node.agent.replicator.observable) && peer != INVALID_NET_REF)
 {
  Port* other = net.ports.get_ref(peer);
  if (other.slot.type == PRINCIPAL && net.nodes.contains_ref(other.node_id))
  {
   Node* opponent = net.nodes.get_ref(other.node_id);
   if (opponent.type == REPLICATOR && !opponent.agent.replicator.observable
    && opponent.agent.replicator.auxiliaries.len == 1
    && net.ports.get_ref(opponent.agent.replicator.auxiliaries[0]).slot.properties.value.delta_level == 0)
   {
    if (commit)
    {
     NetRef sharing = other.node_id;
     DeltaNetStage stage;
     if (!stage.init(runtime, 0)) { return delta_net_rule_error(runtime, runtime.diagnostic.message); }
     defer stage.deinit();
     splice(net, opponent.agent.replicator.principal, opponent.agent.replicator.auxiliaries[0]);
     stage.committed = true;
     if (!delta_net_destroy_checked(runtime, &stage, sharing))
     { return delta_net_rule_error(runtime, "Sharing cleanup failed"); }
     if (runtime.execution && !runtime.execution.reconcile_graph_budget())
     { return delta_net_rule_error(runtime, "Sharing graph settlement failed"); }
    }
    return { .status = DELTA_LEAF_REWRITE, .demand_port = INVALID_NET_REF };
   }
   if (node.type == REPLICATOR
    && (opponent.type == ERASER || opponent.type == REPLICATOR && !opponent.agent.replicator.observable))
   { return delta_net_observable_share(runtime, reference, other.node_id, commit); }
   if (opponent.type == ERASER) { return delta_net_erase_rule(runtime, reference, other.node_id, commit); }
   if (opponent.type == REPLICATOR && !opponent.agent.replicator.observable)
   { return delta_net_share_rule(runtime, reference, other.node_id, 0, commit); }
  }
 }
 if (node.type == NET_OPERATION_AGENT) { return delta_net_data_operation(runtime, reference, commit); }
 if (!delta_net_is_value(net, reference)) { return delta_net_blocked(); }
 NetRef[] children;
 if (node.type == REPLICATOR) { children = node.agent.replicator.auxiliaries; }
 else
 {
  switch (node.type)
  {
  case CONSTRUCTOR_AGENT:
  case ARRAY_AGENT:
  case NET_HANDLER_SCOPE_AGENT:
  case NET_RESUMPTION_AGENT:
  case NET_BRANCH_AGENT: children = node.agent.practical.auxiliaries;
  case NET_FUNCTION_AGENT: children = node.agent.practical.auxiliaries[1..];
  default: return { .status = DELTA_LEAF_DONE, .demand_port = INVALID_NET_REF };
  }
 }
 foreach (aux : children)
 {
  DeltaNetReadiness readiness = delta_net_ready(runtime, delta_net_value_at(net, aux));
  if (readiness != DELTA_NET_READY) { return delta_net_readiness_leaf(runtime, readiness, aux); }
 }
 if (node.type == NET_FUNCTION_AGENT)
 {
  DeltaLeafResult lifted = delta_net_function_lift(runtime, reference, commit);
  if (lifted.status != DELTA_LEAF_BLOCKED) { return lifted; }
 }
 if (node.type == REPLICATOR && !delta_net_spread_element_type(runtime, reference))
 { return delta_net_rule_error(runtime, runtime.diagnostic.message); }
 if (node.type == NET_BRANCH_AGENT)
 {
  NetRef child = delta_net_value_at(net, children[0]);
  mitos::TypeId actual = delta_net_value_type(net, child);
  if (actual && node.agent.practical.type_id != (uint)actual)
  {
   // Same-generation type certification on a live node: touch before the write.
   if (commit) { net_mutation_touch_node(net, reference); node.agent.practical.type_id = (uint)actual; }
   return { .status = DELTA_LEAF_REWRITE, .demand_port = INVALID_NET_REF };
  }
 }
 return { .status = DELTA_LEAF_DONE, .demand_port = INVALID_NET_REF };
}

fn DeltaLeafResult delta_net_observable_share(DeltaNetRuntime* runtime, NetRef value, NetRef sharing, bool commit)
{
 Net* net = runtime.net;
 Replicator* source = &net.nodes.get_ref(value).agent.replicator;
 Node* other = net.nodes.get_ref(sharing);
 bool erasing = other.type == ERASER;
 Replicator* rep = erasing ? null : &other.agent.replicator;
 usz count = erasing ? 0 : rep.auxiliaries.len;
 usz arity = source.auxiliaries.len;
 usz nodes = count + arity;
 DeltaLeafResult result = { .status = DELTA_LEAF_REWRITE, .demand_port = INVALID_NET_REF,
  .nodes = nodes, .ports = count * (arity + 1) + arity * (count + 1),
  .wires = count * arity, .payload_bytes = (nodes + count * arity * 2) * (usz)NetRef::size };
 if (!commit) { return result; }
 DeltaNetStage stage;
 if (!stage.init(runtime, nodes)) { return delta_net_rule_error(runtime, runtime.diagnostic.message); }
 defer stage.deinit();
 if (!stage.precharge_leaf(result)) { return delta_net_rule_error(runtime, runtime.diagnostic.message); }
 for (usz i = 0; i < count; i++)
 {
  if (stage.keep(delta_net_new_replicator(runtime, arity, PARENT, source.delta_level, true, source.origin, &stage)) == INVALID_NET_REF)
  { return delta_net_rule_error(runtime, runtime.diagnostic.message); }
 }
for (usz i = 0; i < arity; i++)
{
 NetRef child = stage.keep(count ? delta_net_new_replicator(runtime, count, CHILD, rep.delta_level, false, 0, &stage) : delta_net_new_eraser(runtime, CHILD, &stage));
 if (child == INVALID_NET_REF) { return delta_net_rule_error(runtime, runtime.diagnostic.message); }
 if (count)
 {
  Replicator* fresh = &net.nodes.get_ref(child).agent.replicator;
  net_mutation_touch_node(net, child);
  fresh.status = rep.status;
  foreach (j, aux : fresh.auxiliaries)
  {
   net_mutation_touch_port(net, aux);
   net.ports.get_ref(aux).slot.properties.value.delta_level = net.ports.get_ref(rep.auxiliaries[j]).slot.properties.value.delta_level;
  }
 }
}
foreach (i, aux : source.auxiliaries)
{
 NetRef child = stage.nodes[count + (usz)i];
 (void)delta_net_move_port(net, aux, delta_net_principal(net, child));
 if (count)
 {
  foreach (j, output : net.nodes.get_ref(child).agent.replicator.auxiliaries)
  { connect(net, output, net.nodes.get_ref(stage.nodes[j]).agent.replicator.auxiliaries[i]); }
 }
}
 for (usz i = 0; i < count; i++)
 { (void)delta_net_move_port(net, rep.auxiliaries[i], net.nodes.get_ref(stage.nodes[i]).agent.replicator.principal); }
 stage.committed = true;
 bool cleaned = delta_net_destroy_checked(runtime, &stage, value);
 if (!delta_net_destroy_checked(runtime, &stage, sharing)) { cleaned = false; }
 if (!cleaned) { return delta_net_rule_error(runtime, "Observable value cleanup failed"); }
 return result;
}

fn mitos::TypeId delta_net_spread_element_type(DeltaNetRuntime* runtime, NetRef value)
{
 DeltaNetTypeStack stack;
 stack.init(runtime);
 defer stack.deinit();
 if (!stack.push({ .value = value }))
 { delta_net_fail(runtime, "Spread type inference could not admit its traversal frontier"); return mitos::TYPE_ID_INVALID; }
 while (stack.used)
 {
  DeltaNetTypeFrame* frame = &stack.frames[stack.used - 1];
  if (frame.resolved)
  {
   mitos::TypeId result = frame.result;
   stack.used--;
   if (!stack.used) { return result; }
   DeltaNetTypeFrame* parent = &stack.frames[stack.used - 1];
   if (!result) { return mitos::TYPE_ID_INVALID; }
   if (!parent.has_element) { parent.element = result; parent.has_element = true; }
   else if (parent.element != result)
   { delta_net_fail(runtime, "spread alternatives must have one concrete element type"); return mitos::TYPE_ID_INVALID; }
   continue;
  }
  if (!frame.child)
  {
   NetRef current = delta_net_unwrap(runtime.net, frame.value);
   if (current == INVALID_NET_REF)
   { delta_net_fail(runtime, "Spread contains an unreduced value"); return mitos::TYPE_ID_INVALID; }
   Node* node = runtime.net.nodes.get_ref(current);
   if (node.type != REPLICATOR)
   {
    usz remaining = delta_net_value_budget(runtime.net);
    DeltaNetCellContainment containment = delta_net_has_live_cell(runtime, current, &remaining);
    // Exhaustion/invalid metadata already recorded their own diagnostic.
    if (containment == DELTA_CELL_EXHAUSTED || containment == DELTA_CELL_INVALID)
    { return mitos::TYPE_ID_INVALID; }
    if (containment == DELTA_CELL_FOUND)
    { delta_net_fail(runtime, "spread cannot replicate a live Cell"); return mitos::TYPE_ID_INVALID; }
    frame.result = (mitos::TypeId)node.agent.practical.type_id;
    frame.resolved = true;
    continue;
   }
  }
  NetRef current = delta_net_unwrap(runtime.net, frame.value);
  if (current == INVALID_NET_REF)
  { delta_net_fail(runtime, "Spread contains an unreduced value"); return mitos::TYPE_ID_INVALID; }
  NetRef[] children = runtime.net.nodes.get_ref(current).agent.replicator.auxiliaries;
  if (frame.child >= children.len)
  {
   frame.result = frame.element;
   frame.resolved = true;
   continue;
  }
  usz index = frame.child++;
  if (!stack.push({ .value = delta_net_value_at(runtime.net, children[index]) }))
  { delta_net_fail(runtime, "Spread type inference could not admit its traversal frontier"); return mitos::TYPE_ID_INVALID; }
 }
 return mitos::TYPE_ID_INVALID;
}

// Explicit containment outcome: a saturated frontier or malformed metadata must
// never be reported as "contains a live Cell".
enum DeltaNetCellContainment : char
{
	DELTA_CELL_ABSENT,
	DELTA_CELL_FOUND,
	DELTA_CELL_EXHAUSTED,
	DELTA_CELL_INVALID,
}

// Generation-aware visited marks, admitted once per traversal. SlotRef carries
// the arena slot generation, so a stamp cannot match a different incarnation of
// a reused slot and the walk becomes O(nodes + edges) instead of revisiting
// shared subgraphs until the visit budget is gone.
struct DeltaNetCellVisits
{
	Allocator allocator;
	ulong[] generations;
	usz capacity;
	DeltaWorkspaceReserve reserve;
	DeltaWorkspaceRelease release;
	void* context;
}

fn bool DeltaNetCellVisits.init(&self, DeltaNetRuntime* runtime, usz slots)
{
	*self = { .allocator = runtime.allocator,
	 .reserve = runtime.execution ? &delta_net_reserve_execution_workspace : null,
	 .release = runtime.execution ? &delta_net_release_execution_workspace : null,
	 .context = runtime.execution };
	if (!slots) return true;
	if (slots > (usz)sz::max / (usz)ulong::size) return false;
	usz bytes = slots * (usz)ulong::size;
	if (self.reserve && !self.reserve(bytes, self.context)) { *self = {}; return false; }
	ulong[]? allocation = alloc::new_array_try(self.allocator, ulong, (sz)slots);
	if (catch allocation)
	{
		if (self.release) self.release(bytes, self.context);
		*self = {};
		return false;
	}
	self.generations = allocation;
	self.capacity = slots;
	for (usz i = 0; i < slots; i++) self.generations[i] = 0;
	return true;
}

fn bool DeltaNetCellVisits.mark(&self, NetRef reference)
{
	if (reference.id >= self.capacity) return false;
	ulong stamp = reference.generation + 1;
	if (self.generations[reference.id] == stamp) return true;
	self.generations[reference.id] = stamp;
	return false;
}

fn void DeltaNetCellVisits.deinit(&self)
{
	if (self.generations.ptr)
	{
		alloc::free(self.allocator, self.generations);
		if (self.release && self.capacity)
		{ self.release(self.capacity * (usz)ulong::size, self.context); }
	}
	*self = {};
}

fn DeltaNetCellContainment delta_net_has_live_cell(DeltaNetRuntime* runtime, NetRef value, usz* remaining)
{
 DeltaNetCellVisits visits;
 if (!visits.init(runtime, (usz)runtime.net.nodes.next_id))
 { delta_net_fail(runtime, "Cell containment check could not admit its visited marks"); return DELTA_CELL_EXHAUSTED; }
 defer visits.deinit();
 DeltaNetRefStack stack;
 stack.init(runtime.allocator,
  runtime.execution ? &delta_net_reserve_execution_workspace : null,
  runtime.execution ? &delta_net_release_execution_workspace : null, runtime.execution);
 defer stack.deinit();
 if (!stack.push(value))
 { delta_net_fail(runtime, "Cell containment check could not admit its traversal frontier"); return DELTA_CELL_EXHAUSTED; }
 while (stack.used)
 {
  NetRef current = stack.items[--stack.used];
  if (visits.mark(current)) { continue; }
  if (!*remaining)
  { delta_net_fail(runtime, "Cell containment check exceeds its graph traversal bound"); return DELTA_CELL_EXHAUSTED; }
  (*remaining)--;
  if (!delta_net_is_value(runtime.net, current))
  { delta_net_fail(runtime, "Cell containment check requires reduced capture values"); return DELTA_CELL_INVALID; }
  Node* node = runtime.net.nodes.get_ref(current);
  if (node.type == NET_CELL_AGENT || node.type == NET_RESUMPTION_AGENT)
  {
   DeltaNetAuthority* authority = delta_net_authority(runtime, current);
   if (!authority || authority.state == NET_AUTH_RELEASED)
   { delta_net_fail(runtime, "Affine containment encountered an unauthenticated effect authority"); return DELTA_CELL_INVALID; }
   if (authority.state != NET_AUTH_LIVE) { continue; }
   if (node.type == NET_CELL_AGENT) { return DELTA_CELL_FOUND; }
   if (!authority.multi)
   { delta_net_fail(runtime, "one-shot resumption cannot cross an implicit affine boundary"); return DELTA_CELL_INVALID; }
   continue;
  }
  NetRef[] children;
  if (node.type == REPLICATOR) { children = node.agent.replicator.auxiliaries; }
  else
  {
   switch (node.type)
   {
   case CONSTRUCTOR_AGENT:
   case ARRAY_AGENT:
   case NET_ITERATION_CURSOR_AGENT:
   case NET_BRANCH_AGENT: children = node.agent.practical.auxiliaries;
   case NET_FUNCTION_AGENT:
    // Control closures retain lexical wires in their executable Fan body;
    // only source lambdas expose every capture as a leading argument.
    if (delta_net_effect_captures_affine(runtime, node.agent.practical.auxiliaries[0])) { return DELTA_CELL_FOUND; }
    children = node.agent.practical.auxiliaries[1..];
   default: continue;
   }
  }
  foreach (aux : children)
  {
   if (!stack.push(delta_net_value_at(runtime.net, aux)))
   { delta_net_fail(runtime, "Cell containment check could not admit its traversal frontier"); return DELTA_CELL_EXHAUSTED; }
  }
 }
 return DELTA_CELL_ABSENT;
}

struct DeltaNetFunctionLiftBranch
{
 NetRef function;
 usz wrappers_start;
 usz assignment_count;
}

// All captures are leading arguments of a closed Fan body. Sharing this box
// therefore never needs to inspect or clone a user-body interior.
fn DeltaLeafResult delta_net_function_lift(DeltaNetRuntime* runtime, NetRef function, bool commit)
{
 Net* net = runtime.net;
 if (!net.nodes.contains_ref(function) || net.nodes.get_ref(function).type != NET_FUNCTION_AGENT)
 { return delta_net_rule_error(runtime, "Function capture lifting requires a function value"); }
 PracticalAgent* p = &net.nodes.get_ref(function).agent.practical;
 if (p.descriptor >= runtime.image.signatures.len)
 { return delta_net_rule_error(runtime, "Function capture lifting has an invalid signature"); }
 DeltaNetSignature* signature = &runtime.image.signatures[p.descriptor];
 usz arity = (usz)p.auxiliaries.len;
 if (arity != 1 + (usz)signature.captured_type_variables.len + signature.lexical_captures
  || arity > DELTA_NET_MAX_ALTERNATIVES + 1)
 { return delta_net_rule_error(runtime, "Function capture ports disagree with the closed body signature", signature.span); }
 DeltaNetAssignment[DELTA_NET_MAX_ASSIGNMENTS] common;
 usz common_count = 0;
 usz position = arity;
 NetRef spread = INVALID_NET_REF;
 foreach (i, aux : p.auxiliaries[1..])
 {
  NetRef value = delta_net_value_at(net, aux);
  DeltaNetReadiness readiness = delta_net_ready(runtime, value);
  if (readiness != DELTA_NET_READY) { return delta_net_readiness_leaf(runtime, readiness, aux); }
  int compatible = delta_net_collect_assignments(net, value, common[..], &common_count);
  if (compatible <= 0)
  { return delta_net_rule_error(runtime, compatible == 0 ? "Function captures have incompatible spread assignments"
    : "Function captures exceed their assignment bound", signature.span); }
  NetRef bare = delta_net_unwrap(net, value);
  if (spread == INVALID_NET_REF && net.nodes.get_ref(bare).type == REPLICATOR)
  { spread = bare; position = (usz)i + 1; }
 }
 if (spread == INVALID_NET_REF) { return delta_net_blocked(); }
 Replicator* alternatives = &net.nodes.get_ref(spread).agent.replicator;
 usz source_count = (usz)alternatives.auxiliaries.len;
 usz count = 0;
 usz output_wrappers = 0;
 foreach (aux : alternatives.auxiliaries)
 {
  DeltaNetAssignment[DELTA_NET_MAX_ASSIGNMENTS] assignments;
  assignments[:common_count] = common[:common_count];
  usz used = common_count;
  int compatible = delta_net_collect_assignments(net, delta_net_value_at(net, aux), assignments[..], &used);
  if (compatible < 0) { return delta_net_rule_error(runtime, "Function alternatives exceed their assignment bound", signature.span); }
  if (compatible) { count++; output_wrappers += used; }
 }
 if (!count) { return delta_net_rule_error(runtime, "Function captures contain no compatible alternatives", signature.span); }
 if (count > 1)
 {
  usz remaining = delta_net_value_budget(net);
  if (delta_net_has_live_cell(runtime, function, &remaining))
  { return delta_net_rule_error(runtime, "live Cell cannot be duplicated by function capture lifting", signature.span); }
 }
 usz identities = p.effect_epoch ? 1 : 2;
 if (runtime.next_origin > ulong::max - identities)
 { return delta_net_rule_error(runtime, "Function capture lifting exhausted its identity space", signature.span); }
 usz wrappers = count * common_count + output_wrappers;
 usz rejected = source_count - count;
 usz nodes = 1 + count + arity - 1 + rejected + wrappers;
 usz ports = count + 1 + count * (arity + 1) + (arity - 1) * (count + 1) + rejected + 2 * wrappers;
 usz wires = count * arity + wrappers;
 DeltaLeafResult result = { .status = DELTA_LEAF_REWRITE, .demand_port = INVALID_NET_REF,
  .nodes = nodes, .ports = ports, .wires = wires,
  .payload_bytes = (nodes + arity + 2 * count * arity + wrappers) * (usz)NetRef::size
   + source_count * (usz)DeltaNetFunctionLiftBranch::size };
 if (!commit) { return result; }
 NetRef input = delta_net_value_at(net, p.auxiliaries[position]);
 usz cleanup_count = 0;
 if (delta_net_plan_containers(runtime, net, input, false, {}, &cleanup_count) != DELTA_WALK_COMPLETE)
 { return delta_net_rule_error(runtime, "Function cleanup exceeds its graph bound"); }
 cleanup_count++;
 DeltaNetStage stage;
 if (!stage.init(runtime, nodes + cleanup_count)) { return delta_net_rule_error(runtime, runtime.diagnostic.message); }
 defer stage.deinit();
 if (!stage.precharge_leaf(result)) { return delta_net_rule_error(runtime, runtime.diagnostic.message); }
 NetRef[]? shares_allocation = alloc::new_array_try(runtime.allocator, NetRef, (sz)arity);
 if (catch shares_allocation) { return delta_net_rule_error(runtime, "Could not allocate function capture sharing plan", signature.span); }
 NetRef[] shares = shares_allocation;
 defer alloc::free(runtime.allocator, shares);
 DeltaNetFunctionLiftBranch[]? branches_allocation = alloc::new_array_try(runtime.allocator, DeltaNetFunctionLiftBranch, (sz)source_count);
 if (catch branches_allocation) { return delta_net_rule_error(runtime, "Could not allocate function capture alternatives", signature.span); }
 DeltaNetFunctionLiftBranch[] branches = branches_allocation;
 defer alloc::free(runtime.allocator, branches);
 NetRef output = stage.keep(delta_net_new_replicator(runtime, count, PARENT, 0, true, runtime.next_origin, &stage));
 if (output == INVALID_NET_REF) { return delta_net_rule_error(runtime, runtime.diagnostic.message); }
 foreach (i, &share : shares)
 {
  if ((usz)i == position) { *share = INVALID_NET_REF; continue; }
  *share = stage.keep(delta_net_new_replicator(runtime, count, CHILD, 0, false, 0, &stage));
  if (*share == INVALID_NET_REF) { return delta_net_rule_error(runtime, runtime.diagnostic.message); }
 }
 foreach (i, aux : alternatives.auxiliaries)
 {
  DeltaNetAssignment[DELTA_NET_MAX_ASSIGNMENTS] assignments;
  assignments[:common_count] = common[:common_count];
  usz used = common_count;
  int compatible = delta_net_collect_assignments(net, delta_net_value_at(net, aux), assignments[..], &used);
  if (!compatible)
  {
   branches[i].function = stage.keep(delta_net_new_eraser(runtime, CHILD, &stage));
   if (branches[i].function == INVALID_NET_REF) { return delta_net_rule_error(runtime, runtime.diagnostic.message); }
   continue;
  }
  NetRef copy = stage.keep(delta_net_new_agent(runtime, NET_FUNCTION_AGENT, arity, p.type_id, p.payload, p.descriptor, &stage));
  if (copy == INVALID_NET_REF) { return delta_net_rule_error(runtime, runtime.diagnostic.message); }
  PracticalAgent* target = &net.nodes.get_ref(copy).agent.practical;
  NetRef principal = target.principal;
  NetRef[] captures = target.auxiliaries;
  // Staged birth field fill after push: touch before overwriting the birth.
  net_mutation_touch_node(net, copy);
  *target = *p;
  target.principal = principal;
  target.auxiliaries = captures;
  target.effect_epoch = p.effect_epoch ? p.effect_epoch : runtime.next_origin + 1;
  branches[i] = { .function = copy, .wrappers_start = stage.used, .assignment_count = used };
 foreach (assignment : common[:common_count])
 {
  NetRef wrapper = stage.keep(delta_net_new_agent(runtime, NET_BRANCH_AGENT, 1, (uint)mitos::TYPE_ID_ANY, (long)assignment.origin, 0, &stage));
  if (wrapper == INVALID_NET_REF) { return delta_net_rule_error(runtime, runtime.diagnostic.message); }
  net_mutation_touch_node(net, wrapper);
  net.nodes.get_ref(wrapper).agent.practical.occurrence_order = assignment.branch;
 }
 foreach (assignment : assignments[:used])
 {
  NetRef wrapper = stage.keep(delta_net_new_agent(runtime, NET_BRANCH_AGENT, 1, p.type_id, (long)assignment.origin, 0, &stage));
  if (wrapper == INVALID_NET_REF) { return delta_net_rule_error(runtime, runtime.diagnostic.message); }
  net_mutation_touch_node(net, wrapper);
  net.nodes.get_ref(wrapper).agent.practical.occurrence_order = assignment.branch;
 }
 }
 if (!delta_net_stage_precharge_growth(&stage, 0, 0, wires)
  || !net.wires.try_reserve(wires))
 { return delta_net_rule_error(runtime, "Could not reserve function capture lift wires", signature.span); }
 NetRef[] cleanup = stage.nodes[nodes:cleanup_count];
 usz cleanup_used = 0;
 if (delta_net_plan_containers(runtime, net, input, false, cleanup, &cleanup_used) != DELTA_WALK_COMPLETE)
 { return delta_net_rule_error(runtime, "Invalid function cleanup plan"); }
 cleanup[cleanup_used] = spread;
 foreach (i, share : shares)
 {
  if ((usz)i != position) { (void)delta_net_move_port(net, p.auxiliaries[i], delta_net_principal(net, share)); }
 }
 usz output_index = 0;
 foreach (i, branch : branches)
 {
  Node* node = net.nodes.get_ref(branch.function);
  if (node.type == ERASER)
  {
   (void)delta_net_move_port(net, alternatives.auxiliaries[i], node.agent.eraser.principal);
   continue;
  }
  PracticalAgent* copy = &node.agent.practical;
  foreach (j, share : shares)
  {
   if ((usz)j != position)
   { connect(net, copy.auxiliaries[j], net.nodes.get_ref(share).agent.replicator.auxiliaries[output_index]); }
  }
  NetRef[] input_wrappers = stage.nodes[branch.wrappers_start:common_count];
  NetRef selected = delta_net_value_at(net, alternatives.auxiliaries[i]);
  NetRef wrapped = delta_net_connect_wrappers(net, input_wrappers, selected);
  if (common_count) { connect(net, copy.auxiliaries[position], delta_net_principal(net, wrapped)); }
  else { (void)delta_net_move_port(net, alternatives.auxiliaries[i], copy.auxiliaries[position]); }
  NetRef[] result_wrappers = stage.nodes[branch.wrappers_start + common_count:branch.assignment_count];
  NetRef result_value = delta_net_connect_wrappers(net, result_wrappers, branch.function);
  connect(net, delta_net_principal(net, result_value), net.nodes.get_ref(output).agent.replicator.auxiliaries[output_index++]);
 }
 delta_net_detach_containers(net, cleanup);
 (void)delta_net_move_port(net, p.principal, net.nodes.get_ref(output).agent.replicator.principal);
 runtime.next_origin += identities;
 stage.committed = true;
 bool cleaned = delta_net_retire_owners(&stage, cleanup);
 if (!delta_net_destroy_checked(runtime, &stage, function)) { cleaned = false; }
 if (!cleaned) { return delta_net_rule_error(runtime, "Function cleanup failed"); }
 return result;
}

fn bool delta_net_closure_identity_equal(DeltaNetRuntime* runtime, PracticalAgent* left, PracticalAgent* right) @private
{
 if (!left.effect_epoch || left.effect_epoch != right.effect_epoch) { return false; }
 DeltaNetAssignment[DELTA_NET_MAX_ASSIGNMENTS] lhs;
 DeltaNetAssignment[DELTA_NET_MAX_ASSIGNMENTS] rhs;
 usz lhs_count = 0;
 usz rhs_count = 0;
 foreach (aux : left.auxiliaries[1..])
 {
  if (delta_net_collect_assignments(runtime.net, delta_net_value_at(runtime.net, aux), lhs[..], &lhs_count) <= 0)
  { delta_net_fail(runtime, "Closure equality has invalid capture assignments"); return false; }
 }
 foreach (aux : right.auxiliaries[1..])
 {
  if (delta_net_collect_assignments(runtime.net, delta_net_value_at(runtime.net, aux), rhs[..], &rhs_count) <= 0)
  { delta_net_fail(runtime, "Closure equality has invalid capture assignments"); return false; }
 }
 if (lhs_count != rhs_count) { return false; }
 for (usz i = 0; i < lhs_count; i++)
 {
  if (lhs[i].origin != rhs[i].origin || lhs[i].branch != rhs[i].branch) { return false; }
 }
 return true;
}
