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
}


// No maintained arithmetic work can exist in an image without an eligible
// primitive. Avoid allocating/scanning a scheduler for an empty admission set.
fn bool delta_plan_image_has_arithmetic(DeltaNetRuntime* runtime)
{
	foreach (&operation : runtime.image.operations)
	{
		if (operation.kind != NET_PRIMITIVE || operation.internal || operation.arity != 2
			|| operation.stateful || operation.effect != (mitos::EffectId)0
			|| operation.target >= runtime.program.primitives.len) continue;
		switch (runtime.program.primitives[operation.target].operation)
		{
		case mitos::DeltaPrimitiveOp.DELTA_PRIMITIVE_ADD:
		case mitos::DeltaPrimitiveOp.DELTA_PRIMITIVE_SUBTRACT:
		case mitos::DeltaPrimitiveOp.DELTA_PRIMITIVE_MULTIPLY:
		case mitos::DeltaPrimitiveOp.DELTA_PRIMITIVE_DIVIDE:
		case mitos::DeltaPrimitiveOp.DELTA_PRIMITIVE_REMAINDER:
		case mitos::DeltaPrimitiveOp.DELTA_PRIMITIVE_LESS:
		case mitos::DeltaPrimitiveOp.DELTA_PRIMITIVE_LESS_EQUAL:
		case mitos::DeltaPrimitiveOp.DELTA_PRIMITIVE_GREATER:
		case mitos::DeltaPrimitiveOp.DELTA_PRIMITIVE_GREATER_EQUAL:
			return true;
		default:
			break;
		}
	}
	return false;
}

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
fn bool delta_plan_value_ready(DeltaNetRuntime* runtime, NetRef value) @private
{
	DeltaNetReadiness readiness = delta_net_ready(runtime, value);
	if (readiness == DELTA_NET_READY) return true;
	if (readiness == DELTA_NET_RESOURCE_EXHAUSTED)
	{ delta_net_fail(runtime, "Delta value traversal metadata exhausted"); }
	else if (readiness == DELTA_NET_INVALID)
	{ delta_net_fail(runtime, "Invalid Delta value graph"); }
	return false;
}


// GP-E02 prepare: validate family, resolve both I64 operands through value
// wires, check readiness, compute the result (or record the arithmetic
// error) — all without mutating the graph. Populates the footprint inline
// (same fields capture_preparation records) so execute can revalidate.
fn bool delta_practical_plan_prepare(DeltaNetRuntime* runtime, NetRef incoming, DeltaPracticalPlan* out)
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
	// Structural erasure/sharing and branch lifting precede arithmetic in the
	// reference rule. An owned scalar plan must not bypass those interactions.
	NetRef principal_peer = delta_net_peer(net, p.principal);
	if (net.ports.contains_ref(principal_peer))
	{
		Port* peer_port = net.ports.get_ref(principal_peer);
		if (peer_port.slot.type == PRINCIPAL && net.nodes.contains_ref(peer_port.node_id))
		{
			Node* opponent = net.nodes.get_ref(peer_port.node_id);
			if (opponent.type == ERASER
				|| opponent.type == REPLICATOR && !opponent.agent.replicator.observable)
			{ return false; }
		}
	}
	mitos::DeltaPrimitiveOp primitive = runtime.program.primitives[op.target].operation;
	// Resolve both operands through value wires to bare I64 agents.
	NetRef left_input = delta_net_value_at(net, p.auxiliaries[0]);
	NetRef right_input = delta_net_value_at(net, p.auxiliaries[1]);
	if (!delta_plan_value_ready(runtime, left_input)
		|| !delta_plan_value_ready(runtime, right_input)) return false;
	NetRef left_bare = delta_net_unwrap(net, left_input);
	NetRef right_bare = delta_net_unwrap(net, right_input);
	if (left_input != left_bare || right_input != right_bare) return false;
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
		// Equality retains the reference traversal and resource contract.
		return false;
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
	// One scalar result, one continuation call, and one eraser per operand.
	// The continuation needs four ports; the scalar and erasers need one each.
	plan.nodes = 2 + (usz)op.arity;
	plan.ports = 5 + (usz)op.arity;
	plan.wires = 1;
	plan.payload_bytes = (plan.nodes + plan.ports + 2 * (usz)op.arity)
		* (usz)NetRef::size;
	plan.status = PLAN_PREPARED;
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
	DeltaRewriteRecipe recipe;
	return delta_practical_plan_execute_recipe(runtime, plan, &recipe, out_result);
}

// GP-E02 cancel: mark only. No graph, host, or sibling-plan effects.
fn void delta_practical_plan_cancel(DeltaPracticalPlan* plan)
{
	if (!plan || plan.status != PLAN_PREPARED) return;
	plan.status = PLAN_CANCELLED;
}

// GP-E02 dispose: reset to DISPOSED. No graph, host, or sibling effects.
fn void delta_practical_plan_dispose(DeltaPracticalPlan* plan)
{
	if (!plan) return;
	*plan = { .status = PLAN_DISPOSED };
}
// GP-E03 callee-template preparation for PRACTICAL_NOMINAL_DISPATCH.
// Each occurrence gets an owned, bounded plan prepared from the immutable
// executable image: validate the call operation, resolve the callee function
// box, read captures/type variables/operands from the live net, bind type
// variables, determine the return contract, and compute exact staging bounds
// for the finite Fan application spine. Prepare computes (no mutation);
//validate revalidates liveness; dispose resets. No AST execution, no
// whole-program copies.
struct DeltaCalleeTemplatePlan
{
	DeltaWorkToken execution_token;
	NetRef call_node;
	ulong call_version;
	NetRef function_node;
	ulong function_version;
	NetRef incoming;
	NetRef incoming_wire;
	usz signature_index;
	usz captures_count;
	usz type_variables_count;
	usz operands_count;
	usz total_applications;
	mitos::TypeId result_type;
	bool has_return_contract;
	mitos::TypeId[mitos::MITOS_MAX_METHOD_VARIABLES] bound_type_ids;
	usz bound_type_count;
	usz staging_nodes;
	usz staging_ports;
	usz staging_wires;
	DeltaPreparationFootprint footprint;
	DeltaPlanStatus status;
}

// GP-E03 prepare: validate a call operation with a NET_FUNCTION_AGENT callee
// and ready operands, look up `signature` in the immutable image, calculate
// captures/type variables/total applications, bind type variables, determine
// the result type and return contract, compute exact staging bounds, and
// capture the footprint. All reads are bounded; no graph mutation.
fn bool delta_callee_template_prepare(DeltaNetRuntime* runtime, NetRef incoming, DeltaCalleeTemplatePlan* out, Allocator allocator = mem)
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
	if (op.kind != NET_CALL && op.kind != NET_GENERIC_CALL && op.kind != NET_INVOKE) return false;
	// Operand layout mirrors the call rule: internal calls carry exactly
	// arity+1 auxiliaries; external calls carry arity+2 (operands plus the
	// continuation/handler boundary ports).
	usz operands = op.internal ? (usz)op.arity + 1 : (usz)op.arity;
	if (!operands || (usz)p.auxiliaries.len != operands + (op.internal ? (usz)0 : (usz)2)) return false;
	// All operands must be ready before the callee template is bound.
	foreach (port : p.auxiliaries)
	{
		if (!delta_plan_value_ready(runtime, delta_net_value_at(net, port)))
		{ return false; }
	}
	// Resolve the callee to a bare NET_FUNCTION_AGENT value.
	NetRef wrapped = delta_net_value_at(net, p.auxiliaries[0]);
	NetRef function = delta_net_unwrap(net, wrapped);
	if (!net.nodes.contains_ref(function)) return false;
	Node* callee = net.nodes.get_ref(function);
	if (callee.type != NET_FUNCTION_AGENT) return false;
	PracticalAgent* box = &callee.agent.practical;
	if (box.descriptor >= runtime.image.signatures.len) return false;
	DeltaNetSignature* signature = &runtime.image.signatures[box.descriptor];
	if (signature.internal != op.internal) return false;
	// Generic calls resolve through dispatch, not a direct function value;
	// the callee template path only covers direct NET_CALL/NET_INVOKE boxes
	// whose parameter arity matches the operation operands.
	if (op.kind == NET_GENERIC_CALL) return false;
	if (signature.parameters.len != (sz)operands - 1) return false;
	if ((usz)box.auxiliaries.len != 1 + (usz)signature.captured_type_variables.len + (usz)signature.lexical_captures) return false;
	usz captures = (usz)box.auxiliaries.len - 1;
	usz type_variables = (usz)signature.type_variables.len;
	usz total_applications = captures + type_variables + (usz)p.auxiliaries.len - 1;
	if (!total_applications || total_applications > 1024) return false;
	// Bind type variables from the immutable image: captured bindings first,
	// then parameter unification against live operand runtime types.
	mitos::TypeBinding[mitos::MITOS_MAX_METHOD_VARIABLES] bindings @noinit;
	usz binding_count = 0;
	foreach (index, name : signature.captured_type_variables)
	{
		NetRef value = delta_net_unwrap(net, delta_net_value_at(net, box.auxiliaries[index + 1]));
		if (!net.nodes.contains_ref(value) || net.nodes.get_ref(value).type != TYPE_VALUE_AGENT) return false;
		if (binding_count >= bindings.len) return false;
		bindings[binding_count++] = { .variable = name,
			.type_id = (mitos::TypeId)net.nodes.get_ref(value).agent.practical.payload };
	}
	for (usz index = 1; index < operands; index++)
	{
		mitos::TypeId actual = delta_net_runtime_type(runtime, delta_net_value_at(net, p.auxiliaries[index]), op.span);
		if (runtime.failed) return false;
		if (actual == mitos::TYPE_ID_INVALID) return false;
		String conflict;
		mitos::TypeCompatibilityBudget compatibility_budget =
			delta_net_type_budget(runtime);
		mitos::TypeCompatibilityResult matched = mitos::unify_method_pattern(
			&runtime.program.types, &signature.parameters[index - 1],
			actual, bindings[..], &binding_count, &conflict, &compatibility_budget
		);
		if (matched == mitos::TypeCompatibilityResult.TYPE_RESOURCE_EXHAUSTED)
		{
			delta_net_fail(runtime, "Function argument type compatibility budget exhausted", op.span);
			return false;
		}
		if (matched == mitos::TypeCompatibilityResult.TYPE_INVALID_METADATA)
		{
			delta_net_fail(runtime, "Function argument type metadata is invalid", op.span);
			return false;
		}
		if (matched != mitos::TypeCompatibilityResult.TYPE_COMPATIBLE) return false;
	}
	mitos::MethodDescriptor method = { .result = signature.result };
	mitos::TypeId result_type;
	if (!mitos::resolve_method_result_type(&runtime.program.types, &method, bindings[:(sz)binding_count], &result_type)) return false;
	// Exact staging bounds mirror the call rule spine: one Fan pair per
	// application plus type-variable binders plus the fixed return-contract
	// scaffolding.
	usz nodes = total_applications * 2 + type_variables + 6;
	usz ports = nodes * 4;
	usz wires = nodes * 4;
	DeltaCalleeTemplatePlan plan = {};
	plan.execution_token = runtime.execution ? runtime.execution.work.authority.token : (DeltaWorkToken){};
	plan.call_node = reference;
	plan.call_version = net.nodes.generation_ref(reference.id).generation;
	plan.function_node = function;
	plan.function_version = net.nodes.generation_ref(function.id).generation;
	plan.incoming = incoming;
	plan.incoming_wire = net.ports.get_ref(incoming).wire_id;
	plan.signature_index = box.descriptor;
	plan.captures_count = captures;
	plan.type_variables_count = type_variables;
	plan.operands_count = operands;
	plan.total_applications = total_applications;
	plan.result_type = result_type;
	// External calls stage a return contract unless the result is Any.
	plan.has_return_contract = !op.internal && result_type != mitos::TYPE_ID_ANY;
	// Record bound type ids aligned with signature.type_variables order so
	// instantiation can bind without re-running unification.
	plan.bound_type_count = 0;
	foreach (name : signature.type_variables)
	{
		bool found = false;
		foreach (binding : bindings[:(sz)binding_count])
		{
			if (binding.variable == name)
			{
				if (plan.bound_type_count >= plan.bound_type_ids.len) return false;
				plan.bound_type_ids[plan.bound_type_count++] = binding.type_id;
				found = true;
				break;
			}
		}
		if (!found) return false;
	}
	plan.staging_nodes = nodes;
	plan.staging_ports = ports;
	plan.staging_wires = wires;
	// Footprint: owner call node, incoming/principal wires, the callee
	// operand boundary port, type identity. Journal stamps are intentionally
	// omitted: validate revalidates liveness, generations, wire
	// connectivity, and signature identity directly.
	plan.footprint = {
		.node = reference,
		.node_version = plan.call_version,
		.incoming = incoming,
		.incoming_wire = plan.incoming_wire,
		.principal = p.principal,
		.principal_wire = net.ports.contains_ref(p.principal) ? net.ports.get_ref(p.principal).wire_id : INVALID_NET_REF,
		.boundary_ports = { p.auxiliaries[0], INVALID_NET_REF, INVALID_NET_REF, INVALID_NET_REF },
		.boundary_wires = {
			net.ports.contains_ref(p.auxiliaries[0]) ? net.ports.get_ref(p.auxiliaries[0]).wire_id : INVALID_NET_REF,
			INVALID_NET_REF, INVALID_NET_REF, INVALID_NET_REF,
		},
		.boundary_ports_count = 1,
		.type_id = p.type_id,
		.semantic_id = p.semantic_id,
		.handler_version = p.effect_epoch,
		.valid = true,
	};
	plan.status = PLAN_PREPARED;
	(void)allocator;
	*out = plan;
	return true;
}

// Revalidate a prepared callee-template plan against the live net: call and
// function node liveness and generations, incoming wire connectivity,
// practical type identity, signature image identity, and footprint validity.
// Any drift means the plan is stale.
fn bool delta_callee_template_validate(DeltaNetRuntime* runtime, DeltaCalleeTemplatePlan* plan)
{
	if (!runtime || !runtime.net || !runtime.image || !plan) return false;
	if (plan.status != PLAN_PREPARED) return false;
	Net* net = runtime.net;
	DeltaPreparationFootprint* fp = &plan.footprint;
	if (!fp.valid) return false;
	if (!net.nodes.contains_ref(plan.call_node) || !net.nodes.contains_ref(plan.function_node)) return false;
	if (!net.ports.contains_ref(plan.incoming)) return false;
	if (plan.call_version != net.nodes.generation_ref(plan.call_node.id).generation) return false;
	if (plan.function_version != net.nodes.generation_ref(plan.function_node.id).generation) return false;
	if (fp.node != plan.call_node) return false;
	if (fp.node.generation != net.nodes.generation_ref(fp.node.id).generation) return false;
	if (fp.incoming.generation != net.ports.generation_ref(fp.incoming.id).generation) return false;
	if (net.ports.get_ref(plan.incoming).wire_id != plan.incoming_wire) return false;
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
	Node* call = net.nodes.get_ref(plan.call_node);
	if (call.type != NET_OPERATION_AGENT) return false;
	if (call.agent.practical.type_id != fp.type_id) return false;
	if (call.agent.practical.semantic_id != fp.semantic_id) return false;
	if (call.agent.practical.effect_epoch != fp.handler_version) return false;
	Node* callee = net.nodes.get_ref(plan.function_node);
	if (callee.type != NET_FUNCTION_AGENT) return false;
	if (callee.agent.practical.descriptor != plan.signature_index) return false;
	if (plan.signature_index >= runtime.image.signatures.len) return false;
	return true;
}

// GP-E03 dispose: reset to DISPOSED. No graph, host, or sibling effects.
fn void delta_callee_template_dispose(DeltaCalleeTemplatePlan* plan, Allocator allocator = mem)
{
	if (!plan) return;
	(void)allocator;
	*plan = { .status = PLAN_DISPOSED };
}
// GP-E04 local rewrite and reuse recipes for PRACTICAL_FIXED_ARITHMETIC.
// A recipe separates the five rewrite phases explicitly: immutable
// observations (footprint revalidation), staging (reuse-or-allocate),
// writes (wire splicing), newly enabled work, and explicit destruction.
// Reuse is legal only for the exact existing slot/agent state; structural
// similarity alone never reuses a live Cell, storage lease, or foreign
// authority.
enum DeltaRewritePhase
{
	REWRITE_OBSERVE,
	REWRITE_STAGE,
	REWRITE_WRITE,
	REWRITE_ENABLE,
	REWRITE_DESTROY,
}

enum DeltaReuseLegality
{
	REUSE_LEGAL,
	REUSE_REFUSED_LIVE_CELL,
	REUSE_REFUSED_STORAGE_LEASE,
	REUSE_REFUSED_FOREIGN_AUTHORITY,
	REUSE_REFUSED_CAPACITY_MISMATCH,
	REUSE_REFUSED_LIVE_NODE,
}

struct DeltaRewriteRecipe
{
	NetRef consumed_operation;
	NetRef[4] consumed_operands;
	usz consumed_operands_count;
	NetRef[4] staged_nodes;
	usz staged_nodes_count;
	NetRef splice_incoming;
	NetRef splice_target;
	NetRef[4] newly_enabled_nodes;
	usz newly_enabled_count;
	DeltaReuseLegality reuse_legality;
	NetRef reused_slot;
}

// GP-E04 reuse legality: exact slot/agent state decides, never structural
// similarity. A live Cell agent or a live Cell lease refuses as a cell; an
// unreleased storage lease refuses as storage; an active foreign authority
// (effect epoch) refuses as foreign; a currently live node refuses as live;
// insufficient auxiliary capacity refuses as capacity.
fn DeltaReuseLegality delta_rewrite_check_reuse_legality(Net* net, NetRef candidate_slot, usz needed_ports)
{
	if (!net) return REUSE_REFUSED_LIVE_NODE;
	if (!net.nodes.contains_ref(candidate_slot)) return REUSE_REFUSED_LIVE_NODE;
	Node* node = net.nodes.get_ref(candidate_slot);
	// Live Cell agents are never reusable: structural match says nothing
	// about affine ownership. A slot holding a Cell on any auxiliary wire
	// carries the same lease and refuses the same way.
	if (node.type == NET_CELL_AGENT) return REUSE_REFUSED_LIVE_CELL;
	if (is_practical_agent_type(node.type))
	{
		foreach (aux : node.agent.practical.auxiliaries)
		{
			NetRef peer = delta_net_peer(net, aux);
			if (peer != INVALID_NET_REF && net.ports.contains_ref(peer)
				&& net.nodes.contains_ref(net.ports.get_ref(peer).node_id)
				&& net.nodes.get_ref(net.ports.get_ref(peer).node_id).type == NET_CELL_AGENT)
			{
				return REUSE_REFUSED_LIVE_CELL;
			}
		}
		// Unreleased storage leases carry host ownership; never reuse.
		if (node.agent.practical.storage != mitos_storage::INVALID_STORAGE_HANDLE) return REUSE_REFUSED_STORAGE_LEASE;
		// Active effect epochs name a foreign authority; never reuse.
		if (node.agent.practical.effect_epoch != 0) return REUSE_REFUSED_FOREIGN_AUTHORITY;
	}
	// A currently live and active node is still owned work; never reuse.
	if (net.nodes.state_of(candidate_slot) == SLOT_STATE_LIVE) return REUSE_REFUSED_LIVE_NODE;
	if (is_practical_agent_type(node.type) && (usz)node.agent.practical.auxiliaries.len < needed_ports) return REUSE_REFUSED_CAPACITY_MISMATCH;
	return REUSE_LEGAL;
}

// GP-E04 recipe execute: exactly-once commit of a prepared fixed-arithmetic
// plan, recorded as an explicit five-phase recipe. Revalidates the footprint
// (observe); reuses the retired left-operand slot only when
// delta_rewrite_check_reuse_legality allows, else allocates a fresh I64 agent
// (stage); moves the demander's wire to the result principal (write);
// records the result peer as newly enabled when it names a live node
// (enable); retires consumed operands and the operation node via
// delta_net_destroy_checked (destroy). On a recorded arithmetic error, fails
// the runtime with the recorded diagnostic and consumes the plan without
// staging or writing.
fn bool delta_practical_plan_execute_recipe(DeltaNetRuntime* runtime, DeltaPracticalPlan* plan, DeltaRewriteRecipe* recipe_out, NetRef* out_result)
{
	if (!runtime || !runtime.net || !plan || !recipe_out || !out_result) return false;
	if (plan.status != PLAN_PREPARED) return false;
	DeltaRewriteRecipe recipe = { .reuse_legality = REUSE_REFUSED_LIVE_NODE, .reused_slot = INVALID_NET_REF,
		.splice_incoming = INVALID_NET_REF, .splice_target = INVALID_NET_REF };
	// Phase 1 (Observe): immutable footprint revalidation only.
	DeltaRewritePhase phase = REWRITE_OBSERVE;
	if (!delta_plan_footprint_current(runtime, plan)) { *recipe_out = recipe; *out_result = INVALID_NET_REF; return false; }
	recipe.consumed_operation = plan.operation_node;
	recipe.consumed_operands[0] = plan.left_operand;
	recipe.consumed_operands[1] = plan.right_operand;
	recipe.consumed_operands_count = 2;
	Net* net = runtime.net;
	if (plan.has_error)
	{
		String diagnostic = plan.error_diagnostic.len ? plan.error_diagnostic : "arithmetic error";
		delta_net_fail(runtime, diagnostic);
		plan.status = PLAN_COMMITTED;
		*recipe_out = recipe;
		return false;
	}
	// Phase 2 (Stage): all fallible allocation remains abort-owned until
	// publication, using the same admission and cleanup boundary as data rules.
	phase = REWRITE_STAGE;
	DeltaNetStage stage;
	if (!stage.init(runtime, plan.nodes)) return false;
	defer stage.deinit();
	if (!stage.precharge_leaf({ .status = DELTA_LEAF_REWRITE,
		.nodes = plan.nodes, .ports = plan.ports, .wires = plan.wires,
		.payload_bytes = plan.payload_bytes })) return false;
	recipe.reuse_legality = delta_rewrite_check_reuse_legality(net, plan.left_operand, 0);
	NetRef value = stage.keep(delta_net_new_agent(runtime, I64_AGENT, 0,
		(uint)plan.result_type, (long)plan.computed_result, 0, &stage));
	if (value == INVALID_NET_REF) return false;
	recipe.staged_nodes[0] = value;
	recipe.staged_nodes_count = 1;
	// Phase 3 (Write): publish through the continuation finish boundary,
	// exactly like the reference data-operation commit. The direct demand-wire
	// splice left the operation's continuation/handler boundary ports owned
	// by ports whose node no longer exists, which fails validation. Publish
	// first (moves demand, continuation, handler, and operand-erasure wires
	// to the finish call + erasers), then retire the finish scaffolding, so
	// every boundary port stays owned exactly once.
	phase = REWRITE_WRITE;
	DeltaNetFinish finish;
	if (!delta_net_prepare_finish(runtime, plan.operation_node, &finish)) return false;
	recipe.splice_incoming = plan.incoming;
	recipe.splice_target = finish.call;
	stage.committed = true;
	delta_net_publish_finish(&finish, value);
	plan.status = PLAN_COMMITTED;
	// Phase 4 (Enable): the staged value's live peer may now name newly
	// enabled work. Resolve the principal from the live net: the finish
	// commit owns the replacement wiring.
	phase = REWRITE_ENABLE;
	if (net.nodes.contains_ref(value))
	{
		NetRef staged_principal = net.nodes.get_ref(value).agent.practical.principal;
		NetRef peer = delta_net_peer(net, staged_principal);
		if (peer != INVALID_NET_REF && net.ports.contains_ref(peer))
		{
			NetRef peer_node = net.ports.get_ref(peer).node_id;
			if (peer_node != INVALID_NET_REF && net.nodes.contains_ref(peer_node))
			{
				recipe.newly_enabled_nodes[0] = peer_node;
				recipe.newly_enabled_count = 1;
			}
		}
	}
	// Phase 5 (Destroy): the finish commit already retired the operation and
	// wired operand erasers to the consumed operand ports; the operands stay
	// live until those erasers reduce, exactly like the reference
	// data-operation commit. Nothing further is retired here.
	phase = REWRITE_DESTROY;
	plan.status = PLAN_COMMITTED;
	*recipe_out = recipe;
	*out_result = value;
	(void)phase;
	return delta_net_retire_finish(&finish);
}
struct DeltaOwnedLaneState @private
{
	DeltaReductionConfig* outer_config;
	DeltaPracticalPlan plan;
	bool plan_prepared;
	DeltaWorkSeed* work;
	bool fallback_active;
	NetRef fallback_incoming;
	usz owned_plan_probes;
	usz owned_plan_commits;
}

fn DeltaOwnedLaneState* delta_owned_lane_state(DeltaNetRuntime* runtime) @private
{
	if (!runtime) return null;
	return (DeltaOwnedLaneState*)runtime.owned_lane_context;
}

fn DeltaLeafResult delta_owned_lane_leaf(Net* net, NetRef incoming, bool commit, void* context) @private
{
	DeltaNetRuntime* runtime = (DeltaNetRuntime*)context;
	DeltaOwnedLaneState* state = delta_owned_lane_state(runtime);
	if (!net || !runtime || !net.ports.contains_ref(incoming)) return delta_net_blocked();
	NetRef reference = net.ports.get_ref(incoming).node_id;
	if (!net.nodes.contains_ref(reference)) return delta_net_blocked();
	Node* node = net.nodes.get_ref(reference);
	bool owned_candidate = state && node.type == NET_OPERATION_AGENT
		&& delta_plan_is_fixed_arithmetic(runtime, net, reference);
	bool admitted = state && !state.work;
	if (owned_candidate && state.work)
	{
		for (usz index = 0; index < state.work.count; index++)
		{
			DeltaWorkDescriptor* descriptor = &state.work.descriptors[index];
			if (descriptor.incoming == incoming && descriptor.node == reference
				&& descriptor.disposition == WORK_COORDINATOR_READY
				&& descriptor.priority == PRIORITY_PRACTICAL_READY)
			{ admitted = true; break; }
		}
	}
	if (!owned_candidate || !admitted)
	{
		if (!state || !state.outer_config || !state.outer_config.leaf)
		{ return delta_net_blocked(); }
		return state.outer_config.leaf(net, incoming, commit, state.outer_config.leaf_context);
	}
	if (commit)
	{
		if (state && state.fallback_active && state.fallback_incoming == incoming)
		{
			DeltaLeafResult fallback = state.outer_config.leaf(
				net, incoming, true, state.outer_config.leaf_context);
			if (fallback.status == DELTA_LEAF_REWRITE)
			{
				state.fallback_active = false;
				state.fallback_incoming = INVALID_NET_REF;
			}
			return fallback;
		}
		if (!state.plan_prepared || !delta_plan_footprint_current(runtime, &state.plan))
		{
			delta_practical_plan_dispose(&state.plan);
			state.plan_prepared = false;
			return delta_net_rule_error(runtime, "Owned arithmetic plan invalidated before commit");
		}
		DeltaRewriteRecipe recipe;
		NetRef result = INVALID_NET_REF;
		bool executed = delta_practical_plan_execute_recipe(
			runtime, &state.plan, &recipe, &result);
		if (!executed)
		{
			bool failed = runtime.failed;
			delta_practical_plan_dispose(&state.plan);
			state.plan_prepared = false;
			if (failed)
			{
				return { .status = DELTA_LEAF_ERROR, .diagnostic = runtime.diagnostic.message };
			}
			return delta_net_rule_error(runtime, "Owned arithmetic plan commit failed before publication");
		}
		state.owned_plan_commits++;
		delta_practical_plan_dispose(&state.plan);
		state.plan_prepared = false;
		return { .status = DELTA_LEAF_REWRITE };
	}
	if (state && state.plan_prepared)
	{
		if (state.plan.incoming == incoming
			&& delta_plan_footprint_current(runtime, &state.plan))
		{
			return {
				.status = DELTA_LEAF_REWRITE,
				.nodes = state.plan.nodes,
				.ports = state.plan.ports,
				.wires = state.plan.wires,
				.payload_bytes = state.plan.payload_bytes,
				.parallel_prepare = true,
			};
		}
		delta_practical_plan_dispose(&state.plan);
		state.plan_prepared = false;
	}
	if (!state) return delta_net_blocked();
	state.owned_plan_probes++;
	DeltaPracticalPlan prepared = {};
	if (!delta_practical_plan_prepare(runtime, incoming, &prepared))
	{
		if (state.outer_config && state.outer_config.leaf)
		{
			// Preserve the fallback's complete resource declaration and
			// readiness outcome. The owned family must not disguise a
			// coordinator-only rewrite as fixed-shape arithmetic.
			DeltaLeafResult fallback = state.outer_config.leaf(
				net, incoming, false, state.outer_config.leaf_context);
			state.fallback_active = fallback.status == DELTA_LEAF_REWRITE;
			state.fallback_incoming = state.fallback_active
				? incoming : INVALID_NET_REF;
			return fallback;
		}
		return delta_net_blocked();
	}
	if (prepared.has_error)
	{
		uint span = 0;
		if (prepared.operation_node != INVALID_NET_REF
			&& net.nodes.contains_ref(prepared.operation_node))
		{
			PracticalAgent* owner = &net.nodes.get_ref(
				prepared.operation_node).agent.practical;
			if (owner.descriptor < runtime.image.operations.len)
			{ span = runtime.image.operations[owner.descriptor].span; }
		}
		String diagnostic = prepared.error_diagnostic;
		delta_practical_plan_dispose(&prepared);
		return delta_net_rule_error(runtime, diagnostic, span);
	}
	state.plan = prepared;
	state.plan_prepared = true;
	return {
		.status = DELTA_LEAF_REWRITE,
		.nodes = state.plan.nodes,
		.ports = state.plan.ports,
		.wires = state.plan.wires,
		.payload_bytes = state.plan.payload_bytes,
		.parallel_prepare = true,
	};
}

fn bool delta_owned_lane_prepare(Net* net, NetRef incoming, void* context) @private
{
	DeltaOwnedLaneState* state = delta_owned_lane_state((DeltaNetRuntime*)context);
	return state && state.outer_config.prepare_leaf
		&& state.outer_config.prepare_leaf(net, incoming, state.outer_config.leaf_context);
}

// Adapt only the practical callback. The standard reducer still owns admission,
// cancellation, canonical traversal, CPU workers and journal publication.
fn DeltaReductionResult delta_owned_lane_reduce(DeltaNetRuntime* runtime,
	NetRef root, DeltaReductionConfig* config, DeltaOwnedLaneState* state,
	Allocator allocator) @private
{
	if (runtime.owned_lane_context)
	{
		return { .status = DELTA_REDUCTION_RULE_ERROR,
			.diagnostic = "Owned execution is already active", .allocator = allocator };
	}
	state.outer_config = config;
	runtime.owned_lane_context = state;
	defer
	{
		if (state.plan_prepared) delta_practical_plan_dispose(&state.plan);
		state.plan_prepared = false;
		runtime.owned_lane_context = null;
	}
	DeltaReductionConfig lane_config = *config;
	lane_config.leaf = &delta_owned_lane_leaf;
	lane_config.trusted_leaf = config.trusted_leaf && config.trusted_leaf == config.leaf
		? &delta_owned_lane_leaf : null;
	lane_config.leaf_context = runtime;
	lane_config.prepare_leaf = config.prepare_leaf ? &delta_owned_lane_prepare : null;
	lane_config.trusted_prepare = config.trusted_prepare
		&& config.trusted_prepare == config.prepare_leaf
		? &delta_owned_lane_prepare : null;
	return config.workers == 1
		? delta_reduce_net(runtime.net, root, lane_config, allocator)
		: delta_reduce_net_cpu(runtime.net, root, lane_config, allocator);
}

struct DeltaOwnedLaneResult
{
	DeltaReductionStatus status;
	String diagnostic;
	uint span;
	usz owned_plan_probes;
	usz owned_plan_commits;
	usz total_steps;
	NetRef result_node;
}

fn DeltaOwnedLaneResult delta_net_execute_owned_lane(DeltaNetRuntime* runtime, NetRef root_interface, DeltaReductionConfig* config, Allocator allocator = mem)
{
	DeltaOwnedLaneResult out = { .status = DELTA_REDUCTION_BLOCKED, .result_node = INVALID_NET_REF };
	if (!runtime || !runtime.net || !runtime.image || !runtime.program || !config) return out;
	Net* net = runtime.net;
	if (!net.interfaces.contains_ref(root_interface)) return out;
	DeltaOwnedLaneState state = {};
	DeltaReductionConfig lane_config = *config;
	lane_config.workers = 1;
	DeltaReductionResult reduction = delta_owned_lane_reduce(
		runtime, root_interface, &lane_config, &state, allocator);
	defer reduction.deinit();
	out.status = reduction.status;
	out.total_steps = (usz)reduction.steps;
	out.owned_plan_probes = state.owned_plan_probes;
	out.owned_plan_commits = state.owned_plan_commits;
	if (runtime.failed || reduction.diagnostic.len)
	{
		// The returned view belongs to the runtime, not the reducer buffer
		// released below. Delegated failures retain their original source span.
		if (!runtime.failed) delta_net_fail(runtime, reduction.diagnostic);
		out.diagnostic = runtime.diagnostic.message;
		foreach (i, span : runtime.program.spans)
		{
			if (span.start.offset == runtime.diagnostic.span.start.offset
				&& span.end.offset == runtime.diagnostic.span.end.offset)
			{ out.span = (uint)i + 1; break; }
		}
	}
	if (reduction.status == DELTA_REDUCTION_DONE)
	{
		NetRef root_port = net.interfaces.get_ref(root_interface).port;
		NetRef root_value = delta_net_unwrap(net, delta_net_value_at(net, root_port));
		if (root_value != INVALID_NET_REF && net.nodes.contains_ref(root_value))
		{ out.result_node = root_value; }
	}
	return out;
}

