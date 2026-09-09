module delta_net_abstract_machine;

import delta_net_abstract_machine::mitos;
import delta_net_abstract_machine::mitos_storage;
import delta_net_abstract_machine::stable_slot_arena;
import std::io;
import libc;

const usz DELTA_NET_MAX_ALTERNATIVES = 65_536;
const usz DELTA_NET_MAX_ASSIGNMENTS = 1_024;
const usz DELTA_NET_MAX_READ_DEPTH = 512;
const usz DELTA_NET_MAX_READ_NODES = 1_000_000;
const usz DELTA_NET_MAX_FORMAT_BYTES = 1024 * 1024;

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
fn bool DeltaNetStage.precharge_leaf(&self, DeltaLeafResult result)
{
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
)
{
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

fn NetRef DeltaNetStage.keep(&self, NetRef reference)
{
	if (reference != INVALID_NET_REF) { assert(self.used < self.nodes.len); self.nodes[self.used++] = reference; }
	return reference;
}
fn bool DeltaNetStage.record_failed_retirement(
	&self, NetRef reference, DeltaNetRetirementStatus status, bool claimed = false
)
{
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
fn void DeltaNetStage.deinit(&self)
{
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
 if (mitos::type_is_subtype(&runtime.program.types, actual, expected)) { return true; }
 if (runtime.failed) { return false; }
 mitos::MitosSpan location;
 if (span && span <= runtime.program.spans.len) { location = runtime.program.spans[span - 1]; }
 if (!runtime.execution)
 {
  mitos::MitosDiagnostic diagnostic;
  (void)mitos::validate_runtime_annotation(&runtime.program.types, actual, expected, &diagnostic, location);
  delta_net_fail(runtime, diagnostic.message, span);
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

fn bool delta_net_equal(DeltaNetRuntime* runtime, NetRef left, NetRef right, usz* remaining, usz depth = 0)
{
 Net* net = runtime.net;
 if (!*remaining || depth >= DELTA_NET_MAX_READ_DEPTH) { delta_net_fail(runtime, "Value equality exceeds its graph traversal bound"); return false; }
 (*remaining)--;
 left = delta_net_unwrap(net, left);
 right = delta_net_unwrap(net, right);
 if (left == INVALID_NET_REF || right == INVALID_NET_REF) { delta_net_fail(runtime, "Value equality reached an unreduced value"); return false; }
 if (left == right) { return true; }
 Node* a = net.nodes.get_ref(left);
 Node* b = net.nodes.get_ref(right);
 if (a.type != b.type || a.type == REPLICATOR) { return false; }
 PracticalAgent* x = &a.agent.practical;
 PracticalAgent* y = &b.agent.practical;
 if (x.type_id != y.type_id) { return false; }
 switch (a.type)
 {
 case I64_AGENT:
 case TYPE_VALUE_AGENT: return x.payload == y.payload;
 case NET_FUNCTION_AGENT: return delta_net_closure_identity_equal(runtime, x, y);
 case STRING_AGENT:
  if (x.storage == mitos_storage::INVALID_STORAGE_HANDLE && y.storage == mitos_storage::INVALID_STORAGE_HANDLE)
  {
   if (x.text.len != y.text.len) { return false; }
   // Use bounded bulk comparison, preserving embedded NULs and empty slices.
   return !x.text.len || libc::memcmp(x.text.ptr, y.text.ptr, x.text.len) == 0;
  }
  if (x.storage != mitos_storage::INVALID_STORAGE_HANDLE && y.storage != mitos_storage::INVALID_STORAGE_HANDLE)
  {
   bool equal;
   if (mitos_storage::bytes_equal(&net.storage, x.storage, y.storage, &equal) != mitos_storage::StorageError.STORAGE_OK)
   { delta_net_fail(runtime, "String equality encountered stale storage"); return false; }
   return equal;
  }
  char[] lhs;
  char[] rhs;
  if (!delta_net_string_bytes(runtime, left, &lhs)) { return false; }
  defer delta_net_free_string_bytes(runtime, lhs);
  if (!delta_net_string_bytes(runtime, right, &rhs)) { return false; }
  defer delta_net_free_string_bytes(runtime, rhs);
  return lhs.len == rhs.len && (!lhs.len || libc::memcmp(lhs.ptr, rhs.ptr, lhs.len) == 0);
 case CONSTRUCTOR_AGENT:
 case ARRAY_AGENT:
  if (a.type == CONSTRUCTOR_AGENT && x.descriptor != y.descriptor) { return false; }
  if (x.auxiliaries.len != y.auxiliaries.len) { return false; }
  foreach (i, child : x.auxiliaries)
  {
   if (!delta_net_equal(runtime, delta_net_value_at(net, child), delta_net_value_at(net, y.auxiliaries[i]), remaining, depth + 1)) { return false; }
  }
  return true;
 default: return false;
 }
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

struct DeltaNetReadback
{
	DeltaNetRuntime* runtime;
	char[] bytes;
	usz used;
	usz remaining;
	bool measuring;
}

fn bool DeltaNetReadback.append(&self, String text)
{
 if (self.runtime.failed) { return false; }
 if (text.len > DELTA_NET_MAX_FORMAT_BYTES - self.used)
 { delta_net_fail(self.runtime, "formatted result exceeds the byte limit"); return false; }
 if (!self.measuring) { self.bytes[self.used:text.len] = ((char[])text)[..]; }
 self.used += text.len;
 return true;
}

fn bool DeltaNetReadback.byte(&self, char value)
{
 char[1] byte = { value };
 return self.append((String)byte[..]);
}

fn bool DeltaNetReadback.escape(&self, char value)
{
 String hex = "0123456789abcdef";
 usz byte = (usz)value & 255;
 return self.append("\\x") && self.byte(hex[byte >> 4]) && self.byte(hex[byte & 15]);
}

fn bool DeltaNetReadback.identifier(&self, String name)
{
 foreach (i, c : name)
 {
  bool plain = c >= 'A' && c <= 'Z' || c >= 'a' && c <= 'z' || c == '_' || i && c >= '0' && c <= '9';
  if (plain) { if (!self.byte(c)) { return false; } }
  else { if (!self.escape(c)) { return false; } }
 }
 return true;
}

fn bool DeltaNetReadback.type_name(&self, mitos::TypeId type_id, usz depth = 0)
{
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

fn bool DeltaNetReadback.spread_elements(&self, NetRef value, usz depth, bool* first,
 DeltaNetAssignment[] inherited, usz inherited_count)
{
 if (!self.remaining || depth >= DELTA_NET_MAX_READ_DEPTH)
 { delta_net_fail(self.runtime, "Delta value exceeds formatting limits"); return false; }
 self.remaining--;
 Net* net = self.runtime.net;
 DeltaNetAssignment[DELTA_NET_MAX_ASSIGNMENTS] assignments;
 assignments[:inherited_count] = inherited[:inherited_count];
 usz used = inherited_count;
 int compatible = delta_net_collect_assignments(net, value, assignments[..], &used);
 if (compatible < 0) { delta_net_fail(self.runtime, "Spread readback exceeds its assignment bound"); return false; }
 if (!compatible) { return true; }
 value = delta_net_unwrap(net, value);
 if (value == INVALID_NET_REF) { delta_net_fail(self.runtime, "Readback requires a reduced value graph"); return false; }
 Node* node = net.nodes.get_ref(value);
 if (node.type == REPLICATOR && node.agent.replicator.observable)
 {
  foreach (aux : node.agent.replicator.auxiliaries)
  {
   if (!self.spread_elements(delta_net_value_at(net, aux), depth + 1, first, assignments[..], used)) { return false; }
  }
  return true;
 }
 if (!*first && !self.append(", ")) { return false; }
 *first = false;
 return self.value(value, depth + 1);
}

fn bool DeltaNetReadback.value(&self, NetRef value, usz depth = 0)
{
 if (!self.remaining || depth >= DELTA_NET_MAX_READ_DEPTH)
 { delta_net_fail(self.runtime, "Delta value exceeds formatting limits"); return false; }
 self.remaining--;
 Net* net = self.runtime.net;
 NetRef wrapped = value;
 value = delta_net_unwrap(net, value);
 if (!delta_net_is_value(net, value))
 { delta_net_fail(self.runtime, "Readback requires a reduced value graph"); return false; }
 Node* node = net.nodes.get_ref(value);
 if (node.type == REPLICATOR)
 {
  bool first = true;
  return self.append("spread(") && self.spread_elements(wrapped, depth + 1, &first, {}, 0) && self.byte(')');
 }
 PracticalAgent* p = &node.agent.practical;
 switch (node.type)
 {
 case I64_AGENT:
  if (p.type_id == (uint)mitos::TYPE_ID_UNIT) { return self.append("()"); }
  if (p.type_id == (uint)mitos::TYPE_ID_BOOL) { return self.append(p.payload ? "True" : "False"); }
  if (p.type_id != (uint)mitos::TYPE_ID_I64) { delta_net_fail(self.runtime, "Scalar value has invalid runtime type"); return false; }
  char[32] digits;
  return self.append((String)io::bprintf(&digits, "%d", p.payload)!!);
 case TYPE_VALUE_AGENT: return self.type_name((mitos::TypeId)p.type_id);
 case NET_FUNCTION_AGENT: return self.append("<lambda>");
 case STRING_AGENT:
  char[] owned;
  String text = p.text;
  if (p.storage != mitos_storage::INVALID_STORAGE_HANDLE)
  {
   if (!delta_net_string_bytes(self.runtime, value, &owned)) { return false; }
   text = (String)owned;
  }
  defer delta_net_free_string_bytes(self.runtime, owned);
  if (!self.byte('"')) { return false; }
  foreach (c : text)
  {
   switch (c)
   {
   case '"': if (!self.append("\\\"")) { return false; }
   case '\\': if (!self.append("\\\\")) { return false; }
   case '\n': if (!self.append("\\n")) { return false; }
   case '\r': if (!self.append("\\r")) { return false; }
   case '\t': if (!self.append("\\t")) { return false; }
   default:
    if ((usz)c < 32 || (usz)c == 127) { if (!self.escape(c)) { return false; } }
    else { if (!self.byte(c)) { return false; } }
   }
  }
  return self.byte('"');
 case CONSTRUCTOR_AGENT:
 case ARRAY_AGENT:
  if (node.type == CONSTRUCTOR_AGENT)
  {
   if (p.descriptor >= self.runtime.program.constructors.len)
   { delta_net_fail(self.runtime, "constructor value has an invalid descriptor"); return false; }
   if (!self.identifier(self.runtime.program.constructors[p.descriptor].name)) { return false; }
   if (!p.auxiliaries.len) { return true; }
  }
  if (!self.byte(node.type == ARRAY_AGENT ? '[' : '(')) { return false; }
  foreach (i, aux : p.auxiliaries)
  {
   if (i && !self.append(", ")) { return false; }
   if (!self.value(delta_net_value_at(net, aux), depth + 1)) { return false; }
  }
  return self.byte(node.type == ARRAY_AGENT ? ']' : ')');
 default: delta_net_fail(self.runtime, "Internal control value reached Delta readback"); return false;
 }
}

fn String delta_net_format_value(DeltaNetRuntime* runtime, NetRef value)
{
 DeltaNetReadback output = { .runtime = runtime, .remaining = DELTA_NET_MAX_READ_NODES, .measuring = true };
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
 output.remaining = DELTA_NET_MAX_READ_NODES;
 output.measuring = false;
 if (!output.value(value)) { return {}; }
 transferred = true;
 return (String)output.bytes;
}

fn bool delta_net_ready(Net* net, NetRef value, usz* remaining, usz depth = 0)
{
 if (!*remaining || depth >= DELTA_NET_MAX_READ_DEPTH || !delta_net_is_value(net, value)) { return false; }
 (*remaining)--;
 Node* n = net.nodes.get_ref(value);
 NetRef[] children;
 if (n.type == REPLICATOR) { children = n.agent.replicator.auxiliaries; }
 else
 {
  switch (n.type)
  {
  case CONSTRUCTOR_AGENT:
  case ARRAY_AGENT:
  case NET_HANDLER_SCOPE_AGENT:
  case NET_RESUMPTION_AGENT:
  case NET_BRANCH_AGENT: children = n.agent.practical.auxiliaries;
  case NET_FUNCTION_AGENT: children = n.agent.practical.auxiliaries[1..];
  default: return true;
  }
 }
 foreach (aux : children)
 {
  if (!delta_net_ready(net, delta_net_value_at(net, aux), remaining, depth + 1)) { return false; }
 }
 if (n.type == NET_FUNCTION_AGENT)
 {
  foreach (aux : children)
  {
   NetRef capture = delta_net_unwrap(net, delta_net_value_at(net, aux));
   if (capture != INVALID_NET_REF && net.nodes.get_ref(capture).type == REPLICATOR) { return false; }
  }
 }
 return true;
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
  usz remaining = DELTA_NET_MAX_READ_NODES;
  if (!delta_net_ready(net, value, &remaining)) { return delta_net_blocked(aux); }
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
 if (!delta_net_plan_containers(net, input, false, {}, &cleanup_count))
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
 if (!delta_net_plan_containers(net, input, false, cleanup, &cleanup_used))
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

fn bool delta_net_flatten(Net* net, NetRef value, DeltaNetAssignment[] assignments,
 usz assignment_count, NetRef[] leaves, usz* count, usz* visited, usz depth = 0)
{
 if (!*visited || depth >= DELTA_NET_MAX_READ_DEPTH) { return false; }
 (*visited)--;
 usz used = assignment_count;
 int compatible = delta_net_collect_assignments(net, value, assignments, &used);
 if (compatible < 0) { return false; }
 if (!compatible) { return true; }
 value = delta_net_unwrap(net, value);
 if (value == INVALID_NET_REF) { return false; }
 Node* node = net.nodes.get_ref(value);
 if (node.type == REPLICATOR)
 {
  foreach (aux : node.agent.replicator.auxiliaries)
  {
   // Child additions are insertion-sorted, so restore the parent's prefix.
   DeltaNetAssignment[DELTA_NET_MAX_ASSIGNMENTS] child @noinit;
   child[:used] = assignments[:used];
   if (!delta_net_flatten(net, delta_net_value_at(net, aux), child[..], used, leaves, count, visited, depth + 1)) { return false; }
  }
  return true;
 }
 if (*count >= DELTA_NET_MAX_ALTERNATIVES) { return false; }
 if (leaves.len) { leaves[*count] = value; }
 (*count)++;
 return true;
}

fn bool delta_net_container_leaves(Net* net, NetRef value, usz* count, usz depth = 0)
{
 if (depth >= DELTA_NET_MAX_READ_DEPTH || !net.nodes.contains_ref(value)) { return false; }
 Node* node = net.nodes.get_ref(value);
 NetRef[] children;
 if (node.type == REPLICATOR) { children = node.agent.replicator.auxiliaries; }
 else if (node.type == NET_BRANCH_AGENT) { children = node.agent.practical.auxiliaries; }
 else { (*count)++; return *count <= DELTA_NET_MAX_ALTERNATIVES; }
 foreach (aux : children)
 {
  if (!delta_net_container_leaves(net, delta_net_value_at(net, aux), count, depth + 1)) { return false; }
 }
 return true;
}
// Count first, then fill preadmitted scratch outside stage.used: borrowed
// consumed owners must never enter the stage's abort-owned node list.
fn bool delta_net_plan_containers(
 Net* net, NetRef value, bool spreads, NetRef[] owners, usz* count, usz depth = 0
) @private
{
 if (depth >= DELTA_NET_MAX_READ_DEPTH || !net.nodes.contains_ref(value)) { return false; }
 Node* node = net.nodes.get_ref(value);
 NetRef[] children;
 if (spreads && node.type == REPLICATOR) { children = node.agent.replicator.auxiliaries; }
 else if (node.type == NET_BRANCH_AGENT) { children = node.agent.practical.auxiliaries; }
 else { return true; }
 if (*count >= DELTA_NET_MAX_READ_NODES || (owners.len && *count >= owners.len)) { return false; }
 if (owners.len) { owners[*count] = value; }
 (*count)++;
 foreach (aux : children)
 {
  if (!delta_net_plan_containers(net, delta_net_value_at(net, aux), spreads, owners, count, depth + 1))
  { return false; }
 }
 return true;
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

fn mitos::TypeId delta_net_runtime_type(DeltaNetRuntime* runtime, NetRef value, uint span = 0, usz depth = 0)
{
 if (depth >= DELTA_NET_MAX_READ_DEPTH) { delta_net_fail(runtime, "Spread type exceeds its graph depth bound", span); return mitos::TYPE_ID_INVALID; }
 value = delta_net_unwrap(runtime.net, value);
 if (value == INVALID_NET_REF) { delta_net_fail(runtime, "Type inspection requires a reduced value", span); return mitos::TYPE_ID_INVALID; }
 Node* n = runtime.net.nodes.get_ref(value);
 if (n.type != REPLICATOR) { return (mitos::TypeId)n.agent.practical.type_id; }
 mitos::TypeId element = mitos::TYPE_ID_INVALID;
 foreach (aux : n.agent.replicator.auxiliaries)
 {
  NetRef child = delta_net_unwrap(runtime.net, delta_net_value_at(runtime.net, aux));
  mitos::TypeId current = delta_net_runtime_type(runtime, child, span, depth + 1);
  if (!current) { return mitos::TYPE_ID_INVALID; }
  if (runtime.net.nodes.get_ref(child).type == REPLICATOR)
  {
   mitos::TypeDescriptor* descriptor = mitos::type_descriptor(&runtime.program.types, current);
   current = descriptor.arguments[0];
  }
  if (!element) { element = current; }
  else if (element != current) { delta_net_fail(runtime, "spread alternatives must have one concrete element type", span); return mitos::TYPE_ID_INVALID; }
 }
 return delta_net_intern_unary(runtime, mitos::TYPE_ID_SPREAD, element, span);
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
  usz remaining = DELTA_NET_MAX_READ_NODES;
  if (!delta_net_ready(net, delta_net_value_at(net, aux), &remaining)) { return delta_net_blocked(aux); }
 }
 if (op.kind == NET_CONSTRUCT || op.kind == NET_ARRAY_OF || op.kind == NET_GATHER || op.kind == NET_SPREAD)
 {
  foreach (aux : p.auxiliaries[:op.arity])
  {
   usz remaining = DELTA_NET_MAX_READ_NODES;
   if (delta_net_has_live_cell(runtime, delta_net_value_at(net, aux), &remaining))
   {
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
   usz remaining = DELTA_NET_MAX_READ_NODES;
   payload = delta_net_equal(runtime, bare, right, &remaining) ? 1 : 0;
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
  usz remaining = DELTA_NET_MAX_READ_NODES;
  DeltaNetAssignment[DELTA_NET_MAX_ASSIGNMENTS] coordinates @noinit;
  if (!delta_net_flatten(net, input, coordinates[..], 0, {}, &flat_count, &remaining) || !flat_count)
  { return delta_net_rule_error(runtime, "Gather exceeds its bounded compatible alternative count", op.span); }
  result_kind = ARRAY_AGENT;
  result_arity = flat_count;
 default: return delta_net_blocked();
 }
 if (selected != INVALID_NET_REF) { result_type = delta_net_value_type(net, selected); }
 usz extra = result_kind == REPLICATOR ? op.arity : assignment_count;
 usz discard_count = op.kind == NET_ARRAY_AT ? first.auxiliaries.len : 0;
 if (op.kind == NET_GATHER && !delta_net_container_leaves(net, input, &discard_count))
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
  if (!delta_net_plan_containers(net, input, op.kind == NET_GATHER, {}, &cleanup_count))
  { return delta_net_rule_error(runtime, "Data cleanup exceeds its graph bound"); }
  if (op.kind == NET_ARRAY_AT) { cleanup_count++; }
 }
 else if (cleanup_fields)
 {
  foreach (aux : p.auxiliaries[first_field:result_arity])
  {
   if (!delta_net_plan_containers(net, delta_net_value_at(net, aux), false, {}, &cleanup_count))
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
  if (!delta_net_plan_containers(net, input, op.kind == NET_GATHER, cleanup, &cleanup_used))
  { return delta_net_rule_error(runtime, "Invalid data cleanup plan"); }
  if (op.kind == NET_ARRAY_AT) { cleanup[cleanup_used++] = bare; }
 }
 else if (cleanup_fields)
 {
  foreach (aux : p.auxiliaries[first_field:result_arity])
  {
   if (!delta_net_plan_containers(net, delta_net_value_at(net, aux), false, cleanup, &cleanup_used))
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
  usz remaining = DELTA_NET_MAX_READ_NODES;
  DeltaNetAssignment[DELTA_NET_MAX_ASSIGNMENTS] coordinates @noinit;
  if (!delta_net_flatten(net, input, coordinates[..], 0, leaves, &used, &remaining))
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
  if (!mitos::infer_constructor_instance(&runtime.program.types, constructor.type_constructor, constructor.parameters,
   constructor.field_patterns, types, &result_type, &diagnostic))
  {
   delta_net_fail(runtime, diagnostic.message, op.span); diagnostic.deinit();
   return delta_net_rule_error(runtime, runtime.diagnostic.message);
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
  usz remaining = DELTA_NET_MAX_READ_NODES;
  if (!delta_net_ready(net, delta_net_value_at(net, aux), &remaining)) { return delta_net_blocked(aux); }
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

fn mitos::TypeId delta_net_spread_element_type(DeltaNetRuntime* runtime, NetRef value, usz depth = 0)
{
 if (depth >= DELTA_NET_MAX_READ_DEPTH)
 { delta_net_fail(runtime, "Spread type exceeds its graph depth bound"); return mitos::TYPE_ID_INVALID; }
 value = delta_net_unwrap(runtime.net, value);
 if (value == INVALID_NET_REF) { delta_net_fail(runtime, "Spread contains an unreduced value"); return mitos::TYPE_ID_INVALID; }
 Node* node = runtime.net.nodes.get_ref(value);
 if (node.type != REPLICATOR)
 {
  usz remaining = DELTA_NET_MAX_READ_NODES;
  if (delta_net_has_live_cell(runtime, value, &remaining))
  { delta_net_fail(runtime, "spread cannot replicate a live Cell"); return mitos::TYPE_ID_INVALID; }
  return (mitos::TypeId)node.agent.practical.type_id;
 }
 mitos::TypeId element;
 foreach (aux : node.agent.replicator.auxiliaries)
 {
  mitos::TypeId current = delta_net_spread_element_type(runtime, delta_net_value_at(runtime.net, aux), depth + 1);
  if (!current) { return mitos::TYPE_ID_INVALID; }
  if (!element) { element = current; }
  else if (element != current)
  { delta_net_fail(runtime, "spread alternatives must have one concrete element type"); return mitos::TYPE_ID_INVALID; }
 }
 return element;
}

fn bool delta_net_has_live_cell(DeltaNetRuntime* runtime, NetRef value, usz* remaining, usz depth = 0)
{
 if (!*remaining || depth >= DELTA_NET_MAX_READ_DEPTH)
 { delta_net_fail(runtime, "Cell containment check exceeds its graph traversal bound"); return true; }
 (*remaining)--;
 if (!delta_net_is_value(runtime.net, value))
 { delta_net_fail(runtime, "Cell containment check requires reduced capture values"); return true; }
 Node* node = runtime.net.nodes.get_ref(value);
 if (node.type == NET_CELL_AGENT || node.type == NET_RESUMPTION_AGENT)
 {
  DeltaNetAuthority* authority = delta_net_authority(runtime, value);
  if (!authority || authority.state == NET_AUTH_RELEASED)
  { delta_net_fail(runtime, "Affine containment encountered an unauthenticated effect authority"); return true; }
  if (authority.state != NET_AUTH_LIVE) { return false; }
  if (node.type == NET_CELL_AGENT) { return true; }
  if (!authority.multi)
  { delta_net_fail(runtime, "one-shot resumption cannot cross an implicit affine boundary"); return true; }
  return false;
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
   if (delta_net_effect_captures_affine(runtime, node.agent.practical.auxiliaries[0])) { return true; }
   children = node.agent.practical.auxiliaries[1..];
  default: return false;
  }
 }
 foreach (aux : children)
 {
  if (delta_net_has_live_cell(runtime, delta_net_value_at(runtime.net, aux), remaining, depth + 1)) { return true; }
 }
 return false;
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
  usz remaining = DELTA_NET_MAX_READ_NODES;
  if (!delta_net_ready(net, value, &remaining)) { return delta_net_blocked(aux); }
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
  usz remaining = DELTA_NET_MAX_READ_NODES;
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
 if (!delta_net_plan_containers(net, input, false, {}, &cleanup_count))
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
 if (!delta_net_plan_containers(net, input, false, cleanup, &cleanup_used))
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
