module delta_net_abstract_machine;

import delta_net_abstract_machine::mitos;
import delta_net_abstract_machine::stable_slot_arena;

// GP-E02 owned single-lane preparation for PRACTICAL_FIXED_ARITHMETIC.
// Each occurrence gets an owned, bounded plan with explicit disposal:
// prepare computes (no mutation), execute commits once, cancel/dispose
// never touch the graph, host state, or any coexisting plan.

// Execution identity bound at prepare time so a detached plan still
// carries its issuing run for footprint revalidation.
enum DeltaPlanStatus
{
	PLAN_UNINITIALIZED,
	PLAN_PREPARED,
	PLAN_COMMITTED,
	PLAN_CANCELLED,
	PLAN_DISPOSED,
}

struct DeltaPracticalPlan
{
	DeltaWorkToken execution_token;
	NetRef operation_node;
	ulong operation_version;
	NetRef incoming;
	NetRef incoming_wire;
	NetRef left_operand;
	NetRef right_operand;
	int128 left_value;
	int128 right_value;
	uint primitive_kind;
	mitos::TypeId result_type;
	int128 computed_result;
	bool has_error;
	String error_diagnostic;
	DeltaPreparationFootprint footprint;
	usz nodes;
	usz ports;
	usz wires;
	usz payload_bytes;
	DeltaPlanStatus status;
	bool allocated;
}

// Fixed-shape arithmetic bounds mirror the E01 family property table:
// 4 nodes, 7 ports, 1 wire, 15 refs of payload.
const usz DELTA_PLAN_MAX_NODES = 4;
const usz DELTA_PLAN_MAX_PORTS = 7;
const usz DELTA_PLAN_MAX_WIRES = 1;

// Classify a demanded operation into the fixed-arithmetic family without
// borrowing scratch: raw type/kind/flag checks only, no probe, no mutation.
fn bool delta_plan_is_fixed_arithmetic(DeltaNetRuntime* runtime, Net* net, NetRef reference) @private
{
	if (!net.nodes.contains_ref(reference)) return false;
	Node* node = net.nodes.get_ref(reference);
	if (node.type != NET_OPERATION_AGENT) return false;
	PracticalAgent* p = &node.agent.practical;
	if (p.descriptor >= runtime.image.operations.len) return false;
	DeltaNetOperation* op = &runtime.image.operations[p.descriptor];
	bool host_effect = op.stateful || op.effect != (mitos::EffectId)0;
	return delta_practical_classify(node.type, op.kind, host_effect) == PRACTICAL_FIXED_ARITHMETIC;
}

// GP-E02 prepare: validate family, resolve both I64 operands through value
// wires, check readiness, compute the result (or record the arithmetic
// error) — all without mutating the graph. Populates the footprint inline
// (same fields capture_preparation records) so execute can revalidate.
fn bool delta_practical_plan_prepare(DeltaNetRuntime* runtime, NetRef incoming, DeltaPracticalPlan* out, Allocator allocator = mem)
{
	if (!out || !runtime || !runtime.net || !runtime.image || !runtime.program) return false;
	*out = { .status = PLAN_UNINITIALIZED };
	Net* net = runtime.net;
	if (!net.ports.contains_ref(incoming)) return false;
	NetRef reference = net.ports.get_ref(incoming).node_id;
	if (!net.nodes.contains_ref(reference)) return false;
	Node* node = net.nodes.get_ref(reference);
	if (node.type != NET_OPERATION_AGENT) return false;
	PracticalAgent* p = &node.agent.practical;
	if (p.descriptor >= runtime.image.operations.len) return false;
	DeltaNetOperation* op = &runtime.image.operations[p.descriptor];
	if (op.kind != NET_PRIMITIVE || op.internal || op.arity != 2) return false;
	if (op.stateful || op.effect != (mitos::EffectId)0) return false;
	if (op.target >= runtime.program.primitives.len) return false;
	if (p.auxiliaries.len != (sz)op.arity + 2) return false;
	if (p.principal != incoming && delta_net_peer(net, incoming) == INVALID_NET_REF) return false;
	mitos::DeltaPrimitiveOp primitive = runtime.program.primitives[op.target].operation;
	// Resolve both operands through value wires to bare I64 agents.
	NetRef left_input = delta_net_value_at(net, p.auxiliaries[0]);
	NetRef right_input = delta_net_value_at(net, p.auxiliaries[1]);
	usz remaining = DELTA_NET_MAX_READ_NODES;
	if (!delta_net_ready(net, left_input, &remaining)) return false;
	remaining = DELTA_NET_MAX_READ_NODES;
	if (!delta_net_ready(net, right_input, &remaining)) return false;
	NetRef left_bare = delta_net_unwrap(net, left_input);
	NetRef right_bare = delta_net_unwrap(net, right_input);
	if (!net.nodes.contains_ref(left_bare) || !net.nodes.contains_ref(right_bare)) return false;
	Node* left_node = net.nodes.get_ref(left_bare);
	Node* right_node = net.nodes.get_ref(right_bare);
	if (left_node.type != I64_AGENT || right_node.type != I64_AGENT) return false;
	PracticalAgent* left = &left_node.agent.practical;
	PracticalAgent* right = &right_node.agent.practical;
	if (left.type_id != (uint)mitos::TYPE_ID_I64 || right.type_id != (uint)mitos::TYPE_ID_I64) return false;
	long lhs = left.payload;
	long rhs = right.payload;
	DeltaPracticalPlan plan = {};
	plan.execution_token = runtime.execution ? runtime.execution.work.authority.token : (DeltaWorkToken){};
	plan.operation_node = reference;
	plan.incoming = incoming;
	plan.incoming_wire = net.ports.get_ref(incoming).wire_id;
	plan.left_operand = left_bare;
	plan.right_operand = right_bare;
	plan.left_value = lhs;
	plan.right_value = rhs;
	plan.primitive_kind = (uint)primitive;
	plan.result_type = mitos::TYPE_ID_I64;
	// Compute eagerly (prepare commits nothing). Wrapping add/sub/mul match
	// the data rule; division/remainder record errors instead of trapping.
	switch (primitive)
	{
	case mitos::DeltaPrimitiveOp.DELTA_PRIMITIVE_ADD:
		plan.computed_result = (int128)((ulong)lhs + (ulong)rhs);
	case mitos::DeltaPrimitiveOp.DELTA_PRIMITIVE_SUBTRACT:
		plan.computed_result = (int128)((ulong)lhs - (ulong)rhs);
	case mitos::DeltaPrimitiveOp.DELTA_PRIMITIVE_MULTIPLY:
		plan.computed_result = (int128)((ulong)lhs * (ulong)rhs);
	case mitos::DeltaPrimitiveOp.DELTA_PRIMITIVE_DIVIDE:
	{
		if (!rhs) { plan.has_error = true; plan.error_diagnostic = "division by zero"; }
		else if (lhs == long::min && rhs == -1) { plan.has_error = true; plan.error_diagnostic = "integer overflow in division"; }
		else { plan.computed_result = lhs / rhs; }
	}
	case mitos::DeltaPrimitiveOp.DELTA_PRIMITIVE_REMAINDER:
	{
		if (!rhs) { plan.has_error = true; plan.error_diagnostic = "remainder by zero"; }
		else { plan.computed_result = lhs == long::min && rhs == -1 ? 0 : lhs % rhs; }
	}
	case mitos::DeltaPrimitiveOp.DELTA_PRIMITIVE_EQUAL:
		plan.computed_result = lhs == rhs ? 1 : 0;
		plan.result_type = mitos::TYPE_ID_BOOL;
	case mitos::DeltaPrimitiveOp.DELTA_PRIMITIVE_LESS:
		plan.computed_result = lhs < rhs ? 1 : 0;
		plan.result_type = mitos::TYPE_ID_BOOL;
	case mitos::DeltaPrimitiveOp.DELTA_PRIMITIVE_LESS_EQUAL:
		plan.computed_result = lhs <= rhs ? 1 : 0;
		plan.result_type = mitos::TYPE_ID_BOOL;
	case mitos::DeltaPrimitiveOp.DELTA_PRIMITIVE_GREATER:
		plan.computed_result = lhs > rhs ? 1 : 0;
		plan.result_type = mitos::TYPE_ID_BOOL;
	case mitos::DeltaPrimitiveOp.DELTA_PRIMITIVE_GREATER_EQUAL:
		plan.computed_result = lhs >= rhs ? 1 : 0;
		plan.result_type = mitos::TYPE_ID_BOOL;
	default:
		return false;
	}
	// Footprint: owner node, incoming/principal wires, operand boundary
	// ports (first two auxiliaries carrying the operand wires), type
	// identity. Journal stamps are intentionally omitted: the plan carries
	// no seed token, and execute revalidates liveness, generations,
	// wire connectivity, and operand values directly.
	plan.footprint = {
		.node = reference,
		.incoming = incoming,
		.incoming_wire = plan.incoming_wire,
		.principal = p.principal,
		.principal_wire = net.ports.contains_ref(p.principal) ? net.ports.get_ref(p.principal).wire_id : INVALID_NET_REF,
		.boundary_ports = { p.auxiliaries[0], p.auxiliaries[1], INVALID_NET_REF, INVALID_NET_REF },
		.boundary_wires = {
			net.ports.contains_ref(p.auxiliaries[0]) ? net.ports.get_ref(p.auxiliaries[0]).wire_id : INVALID_NET_REF,
			net.ports.contains_ref(p.auxiliaries[1]) ? net.ports.get_ref(p.auxiliaries[1]).wire_id : INVALID_NET_REF,
			INVALID_NET_REF, INVALID_NET_REF,
		},
		.boundary_ports_count = 2,
		.type_id = p.type_id,
		.semantic_id = p.semantic_id,
		.handler_version = p.effect_epoch,
		.valid = true,
	};
	plan.nodes = DELTA_PLAN_MAX_NODES;
	plan.ports = DELTA_PLAN_MAX_PORTS;
	plan.wires = DELTA_PLAN_MAX_WIRES;
	plan.payload_bytes = 15 * (usz)NetRef::size;
	plan.status = PLAN_PREPARED;
	plan.allocated = true;
	(void)allocator;
	*out = plan;
	return true;
}

// Revalidate a prepared plan against the live net without a seed token:
// node/incoming/operand liveness and generations, incoming and operand
// wire connectivity, operand I64 values, and practical type identity.
// Any drift means the plan is stale.
fn bool delta_plan_footprint_current(DeltaNetRuntime* runtime, DeltaPracticalPlan* plan) @private
{
	Net* net = runtime.net;
	DeltaPreparationFootprint* fp = &plan.footprint;
	if (!fp.valid) return false;
	if (!net.nodes.contains_ref(fp.node) || !net.ports.contains_ref(fp.incoming)) return false;
	if (fp.node.generation != net.nodes.generation_ref(fp.node.id).generation) return false;
	if (fp.incoming.generation != net.ports.generation_ref(fp.incoming.id).generation) return false;
	if (net.ports.get_ref(fp.incoming).wire_id != fp.incoming_wire) return false;
	if (fp.principal != INVALID_NET_REF)
	{
		if (!net.ports.contains_ref(fp.principal)) return false;
		if (net.ports.get_ref(fp.principal).wire_id != fp.principal_wire) return false;
	}
	for (usz i = 0; i < fp.boundary_ports_count; i++)
	{
		if (i >= 4) return false;
		NetRef boundary = fp.boundary_ports[i];
		if (!net.ports.contains_ref(boundary)) return false;
		if (boundary.generation != net.ports.generation_ref(boundary.id).generation) return false;
		if (net.ports.get_ref(boundary).wire_id != fp.boundary_wires[i]) return false;
	}
	Node* node = net.nodes.get_ref(fp.node);
	if (node.type != NET_OPERATION_AGENT) return false;
	if (node.agent.practical.type_id != fp.type_id) return false;
	if (node.agent.practical.semantic_id != fp.semantic_id) return false;
	if (node.agent.practical.effect_epoch != fp.handler_version) return false;
	// Operand values must still read as prepared: re-resolve through value
	// wires and compare payloads.
	NetRef left_input = delta_net_value_at(net, node.agent.practical.auxiliaries[0]);
	NetRef right_input = delta_net_value_at(net, node.agent.practical.auxiliaries[1]);
	NetRef left_bare = delta_net_unwrap(net, left_input);
	NetRef right_bare = delta_net_unwrap(net, right_input);
	if (left_bare != plan.left_operand || right_bare != plan.right_operand) return false;
	if (!net.nodes.contains_ref(left_bare) || !net.nodes.contains_ref(right_bare)) return false;
	if (net.nodes.get_ref(left_bare).agent.practical.payload != (long)plan.left_value) return false;
	if (net.nodes.get_ref(right_bare).agent.practical.payload != (long)plan.right_value) return false;
	return true;
}

// GP-E02 execute: exactly-once commit of a prepared plan. Revalidates the
// footprint; on staleness returns false without touching the graph. On a
// recorded arithmetic error, fails the runtime with the recorded
// diagnostic and marks COMMITTED (the plan is consumed either way).
// Otherwise materializes one I64 result agent, moves the demander's wire
// to the result, retires the operation node, and marks COMMITTED.
fn bool delta_practical_plan_execute(DeltaNetRuntime* runtime, DeltaPracticalPlan* plan, NetRef* out_result)
{
	if (!runtime || !runtime.net || !plan || !out_result) return false;
	if (plan.status != PLAN_PREPARED || !plan.allocated) return false;
	if (!delta_plan_footprint_current(runtime, plan)) return false;
	Net* net = runtime.net;
	if (plan.has_error)
	{
		String diagnostic = plan.error_diagnostic.len ? plan.error_diagnostic : "arithmetic error";
		delta_net_fail(runtime, diagnostic);
		plan.status = PLAN_COMMITTED;
		return false;
	}
	NetRef value = delta_net_new_agent(runtime, I64_AGENT, 0, (uint)plan.result_type, (long)plan.computed_result, 0, null);
	if (value == INVALID_NET_REF) return false;
	// Steal the demander's wire onto the result principal: the consumer
	// observing the operation principal now observes the result.
	PracticalAgent* result = &net.nodes.get_ref(value).agent.practical;
	NetRef demand_wire = net.ports.get_ref(plan.incoming).wire_id;
	if (demand_wire == INVALID_NET_REF || !net.wires.contains_ref(demand_wire)) { return false; }
	NetRef peer = delta_net_peer(net, plan.incoming);
	net_mutation_touch_port(net, plan.incoming);
	net_mutation_touch_port(net, result.principal);
	net_mutation_touch_wire(net, demand_wire);
	// Detach the old operation principal from the wire, attach the result.
	Wire* wire = net.wires.get_ref(demand_wire);
	if (wire.a == plan.incoming) { wire.a = result.principal; }
	else if (wire.b == plan.incoming) { wire.b = result.principal; }
	else { return false; }
	net.ports.get_ref(plan.incoming).wire_id = INVALID_NET_REF;
	net.ports.get_ref(result.principal).wire_id = demand_wire;
	if (!delta_net_destroy_checked(runtime, null, plan.operation_node)) return false;
	plan.status = PLAN_COMMITTED;
	*out_result = value;
	(void)peer;
	return true;
}

// GP-E02 cancel: mark only. No graph, host, or sibling-plan effects.
fn void delta_practical_plan_cancel(DeltaPracticalPlan* plan)
{
	if (!plan || plan.status != PLAN_PREPARED) return;
	plan.status = PLAN_CANCELLED;
}

// GP-E02 dispose: reset to DISPOSED. No graph, host, or sibling effects.
fn void delta_practical_plan_dispose(DeltaPracticalPlan* plan, Allocator allocator = mem)
{
	if (!plan) return;
	(void)allocator;
	*plan = { .status = PLAN_DISPOSED };
}
