module delta_net_abstract_machine;

import delta_net_abstract_machine::mitos;

// A cursor owns one element and its remaining tail. The terminal is Unit, with
// the input assignment wrappers retained. Neither control owns host execution
// state: suspending, resuming, or erasing its continuation acts on these wires.

fn bool delta_net_iteration_callable(DeltaNetRuntime* runtime, NetRef value, usz arity)
{
 NetRef bare = delta_net_unwrap(runtime.net, value);
 if (!runtime.net.nodes.contains_ref(bare)) { return false; }
 Node* node = runtime.net.nodes.get_ref(bare);
 if (node.type != NET_FUNCTION_AGENT || node.agent.practical.descriptor >= runtime.image.signatures.len)
 { return false; }
 DeltaNetSignature* signature = &runtime.image.signatures[node.agent.practical.descriptor];
 return !signature.internal && signature.parameters.len == (sz)arity;
}

fn void delta_net_iteration_metadata(Net* net, NetRef destination, PracticalAgent* source, uint span)
{
 PracticalAgent* target = &net.nodes.get_ref(destination).agent.practical;
 target.semantic_id = span ? span : source.semantic_id;
 target.source_order = source.source_order;
 target.occurrence_order = source.occurrence_order;
}

// Peak reservations include staging vectors and disconnected helper subnets.
// The fixed continuation helper adds 5 nodes / 12 ports / 7 wires; identity adds
// 5 / 11 / 5. A normal call adds one node and source-parameter-count + 4 ports.
fn DeltaLeafResult delta_net_iteration_reservation(usz nodes, usz ports, usz wires, usz scratch = 0)
{
 return { .status = DELTA_LEAF_REWRITE, .demand_port = INVALID_NET_REF,
  .nodes = nodes, .ports = ports, .wires = wires,
  .payload_bytes = (nodes + ports + scratch) * (usz)NetRef::size };
}


fn DeltaLeafResult delta_net_for_each_begin(DeltaNetRuntime* runtime, NetRef operation, bool commit)
{

 Net* net = runtime.net;
 PracticalAgent* p = &net.nodes.get_ref(operation).agent.practical;
 DeltaNetOperation* op = &runtime.image.operations[p.descriptor];
 if (op.arity != 2 || p.auxiliaries.len != 4 || op.internal)
 { return delta_net_rule_error(runtime, "Invalid forEach operand layout", op.span); }
 foreach (aux : p.auxiliaries[:2])
 {
  DeltaNetReadiness readiness = delta_net_ready(runtime, delta_net_value_at(net, aux));
  if (readiness != DELTA_NET_READY) { return delta_net_readiness_leaf(runtime, readiness, aux); }
 }
 NetRef input = delta_net_value_at(net, p.auxiliaries[0]);
 NetRef bare = delta_net_unwrap(net, input);
 if (!net.nodes.contains_ref(bare) || net.nodes.get_ref(bare).type != ARRAY_AGENT)
 { return delta_net_rule_error(runtime, "forEach requires Array; gather Spread explicitly", op.span); }
 NetRef action = delta_net_value_at(net, p.auxiliaries[1]);
 if (!delta_net_iteration_callable(runtime, action, 1))
 { return delta_net_rule_error(runtime, "forEach requires a unary callback", op.span); }
 PracticalAgent* array = &net.nodes.get_ref(bare).agent.practical;
 mitos::TypeDescriptor* array_type = mitos::type_descriptor(&runtime.program.types, (mitos::TypeId)array.type_id);
 if (!array_type || array_type.constructor != mitos::TYPE_ID_ARRAY || array_type.arguments.len != 1)
 { return delta_net_rule_error(runtime, "forEach Array has invalid element type metadata", op.span); }
 mitos::TypeId[1] element_types = { array_type.arguments[0] };
 usz count = array.auxiliaries.len;
 if (count > DELTA_NET_MAX_ALTERNATIVES)
 { return delta_net_rule_error(runtime, "forEach array exceeds the graph cursor bound", op.span); }
 usz remaining = delta_net_value_budget(net);
 DeltaNetCellContainment containment = delta_net_has_live_cell(runtime, input, &remaining);
 if (containment == DELTA_CELL_EXHAUSTED || containment == DELTA_CELL_INVALID)
 { return delta_net_rule_error(runtime, runtime.diagnostic.message, op.span); }
 if (containment == DELTA_CELL_FOUND)
 { return delta_net_rule_error(runtime, "live Cell cannot be embedded in an Array", op.span); }
 if (count > 1)
 {
  remaining = delta_net_value_budget(net);
  containment = delta_net_has_live_cell(runtime, action, &remaining);
  if (containment == DELTA_CELL_EXHAUSTED || containment == DELTA_CELL_INVALID)
  { return delta_net_rule_error(runtime, runtime.diagnostic.message, op.span); }
  if (containment == DELTA_CELL_FOUND)
  { return delta_net_rule_error(runtime, "forEach cannot implicitly replicate a live Cell capture", op.span); }
  if (delta_net_effect_captures_affine(runtime, p.auxiliaries[1]))
  { return delta_net_rule_error(runtime, "forEach cannot implicitly replicate live affine captures", op.span); }
 }
 DeltaNetAssignment[DELTA_NET_MAX_ASSIGNMENTS] assignments;
 usz assignment_count = 0;
 if (delta_net_collect_assignments(net, input, assignments[..], &assignment_count) <= 0
  || delta_net_collect_assignments(net, action, assignments[..], &assignment_count) <= 0)
 { return delta_net_rule_error(runtime, "forEach operands have incompatible spread assignments", op.span); }
 if (runtime.image.for_each_next >= runtime.image.operations.len
  || runtime.image.operations[runtime.image.for_each_next].kind != NET_FOR_EACH_NEXT)
 { return delta_net_rule_error(runtime, "Missing immutable forEach cursor operation", op.span); }
 DeltaLeafResult result = delta_net_iteration_reservation(count + assignment_count + 3,
  count * 3 + assignment_count * 2 + 8, count * 2 + assignment_count + 2, assignment_count);
 if (!commit) { return result; }
 mitos::TypeId callback_result;
 if (!delta_net_check_function_types(runtime, delta_net_unwrap(net, action), element_types[..], &callback_result, op.span))
 { return delta_net_rule_error(runtime, runtime.diagnostic.message); }
 DeltaNetStage stage;
 if (!stage.init(runtime, result.nodes)) { return delta_net_rule_error(runtime, runtime.diagnostic.message); }
 defer stage.deinit();
 if (!stage.precharge_leaf(result) || !net.ports.try_reserve(result.ports)
  || !net.wires.try_reserve(result.wires))
 { return delta_net_rule_error(runtime, "Could not reserve forEach cursor graph", op.span); }
 NetRef unit = stage.keep(delta_net_new_agent(runtime, I64_AGENT, 0, (uint)mitos::TYPE_ID_UNIT, 0, 0, &stage));
 NetRef next = stage.keep(delta_net_new_agent(runtime, NET_OPERATION_AGENT, 5, 0, 0, runtime.image.for_each_next, &stage));
 NetRef ignored = stage.keep(delta_net_new_agent(runtime, I64_AGENT, 0, (uint)mitos::TYPE_ID_UNIT, 0, 0, &stage));
 if (unit == INVALID_NET_REF || next == INVALID_NET_REF || ignored == INVALID_NET_REF)
 { return delta_net_rule_error(runtime, runtime.diagnostic.message); }
 delta_net_iteration_metadata(net, next, p, op.span);
 usz cursor_start = stage.used;
 for (usz i = 0; i < count; i++)
 {
  if (stage.keep(delta_net_new_agent(runtime, NET_ITERATION_CURSOR_AGENT, 2, 0, (long)(count - i), 0, &stage)) == INVALID_NET_REF)
  { return delta_net_rule_error(runtime, runtime.diagnostic.message); }
 }
 NetRef[DELTA_NET_MAX_ASSIGNMENTS] wrappers;
 if (assignment_count && delta_net_stage_wrappers(&stage, assignments[:assignment_count],
  (uint)mitos::TYPE_ID_UNIT, wrappers[:assignment_count]) == INVALID_NET_REF)
 { return delta_net_rule_error(runtime, runtime.diagnostic.message); }
 // Everything fallible is staged. Transfer the array once; later transitions
 // touch only the current cons and never copy its remaining array/tail.
 NetRef tail = delta_net_connect_wrappers(net, wrappers[:assignment_count], unit);
 for (usz i = count; i > 0; i--)
 {
  NetRef cursor = stage.nodes[cursor_start + i - 1];
  PracticalAgent* cell = &net.nodes.get_ref(cursor).agent.practical;
  (void)delta_net_move_port(net, array.auxiliaries[i - 1], cell.auxiliaries[0]);
  connect(net, delta_net_principal(net, tail), cell.auxiliaries[1]);
  tail = cursor;
 }
 PracticalAgent* step = &net.nodes.get_ref(next).agent.practical;
 connect(net, delta_net_principal(net, tail), step.auxiliaries[0]);
 connect(net, delta_net_principal(net, ignored), step.auxiliaries[2]);
 (void)delta_net_move_port(net, p.auxiliaries[1], step.auxiliaries[1]);
 (void)delta_net_move_port(net, p.auxiliaries[2], step.auxiliaries[3]);
 (void)delta_net_move_port(net, p.auxiliaries[3], step.auxiliaries[4]);
 (void)delta_net_move_port(net, p.principal, step.principal);
 stage.committed = true;
 bool cleanup_ok = true;
 while (input != bare)
 {
  NetRef following = delta_net_value_at(net, net.nodes.get_ref(input).agent.practical.auxiliaries[0]);
  if (!delta_net_destroy_checked(runtime, &stage, input)) cleanup_ok = false;
  input = following;
 }
 if (!delta_net_destroy_checked(runtime, &stage, bare)) cleanup_ok = false;
 if (!delta_net_destroy_checked(runtime, &stage, operation)) cleanup_ok = false;
 if (!cleanup_ok) { return delta_net_rule_error(runtime, "Could not clean up forEach operands"); }
 return result;
}

fn DeltaLeafResult delta_net_for_each_next(DeltaNetRuntime* runtime, NetRef operation, bool commit)
{
 Net* net = runtime.net;
 PracticalAgent* p = &net.nodes.get_ref(operation).agent.practical;
 DeltaNetOperation* op = &runtime.image.operations[p.descriptor];
 uint span = op.span ? op.span : p.semantic_id;
 if (op.arity != 3 || p.auxiliaries.len != 5 || op.internal)
 { return delta_net_rule_error(runtime, "Invalid forEach cursor operand layout", span); }
 // Force the preceding callback result without lifting it. Its effects have
 // completed and its returned handler scope is already bound to this step h.
  DeltaNetReadiness readiness = delta_net_ready(runtime, delta_net_value_at(net, p.auxiliaries[2]));
  if (readiness != DELTA_NET_READY) { return delta_net_readiness_leaf(runtime, readiness, p.auxiliaries[2]); }
 NetRef cursor = delta_net_value_at(net, p.auxiliaries[0]);
 NetRef bare = delta_net_unwrap(net, cursor);
 if (!net.nodes.contains_ref(bare)) { return delta_net_blocked(p.auxiliaries[0]); }
 Node* cell = net.nodes.get_ref(bare);
 if (cell.type == I64_AGENT && cell.agent.practical.type_id == (uint)mitos::TYPE_ID_UNIT)
 {
  DeltaLeafResult result = delta_net_iteration_reservation(4, 7, 1, 3);
  if (!commit) { return result; }
  DeltaNetFinish finish;
  if (!delta_net_prepare_finish(runtime, operation, &finish))
  { return delta_net_rule_error(runtime, runtime.diagnostic.message); }
  return delta_net_commit_finish(&finish, cursor) ? result : delta_net_rule_error(runtime, runtime.diagnostic.message);
 }
 if (cell.type != NET_ITERATION_CURSOR_AGENT || cell.agent.practical.auxiliaries.len != 2 || cursor != bare
  || cell.agent.practical.payload < 1 || (ulong)cell.agent.practical.payload > DELTA_NET_MAX_ALTERNATIVES)
 { return delta_net_rule_error(runtime, "Invalid forEach graph cursor", span); }
 NetRef action = delta_net_value_at(net, p.auxiliaries[1]);
 readiness = delta_net_ready(runtime, action);
 if (readiness != DELTA_NET_READY) { return delta_net_readiness_leaf(runtime, readiness, p.auxiliaries[1]); }
 if (!delta_net_iteration_callable(runtime, action, 1))
 { return delta_net_rule_error(runtime, "forEach requires a unary callback", span); }
 NetRef callable = delta_net_unwrap(net, action);
 bool last = cell.agent.practical.payload == 1;
 DeltaLeafResult result = delta_net_iteration_reservation(9, 28, 10);
 if (!commit) { return result; }
 DeltaNetStage stage;
 if (!stage.init(runtime, result.nodes)) { return delta_net_rule_error(runtime, runtime.diagnostic.message); }
 defer stage.deinit();
 if (!stage.precharge_leaf(result) || !net.ports.try_reserve(result.ports)
  || !net.wires.try_reserve(result.wires))
 { return delta_net_rule_error(runtime, "Could not reserve forEach transition graph", span); }
 NetRef next = stage.keep(delta_net_new_agent(runtime, NET_OPERATION_AGENT, 5, 0, 0, p.descriptor, &stage));
 NetRef call = delta_net_stage_call(runtime, &stage, callable);
 NetRef share = stage.keep(last
  ? delta_net_new_agent(runtime, I64_AGENT, 0, (uint)mitos::TYPE_ID_UNIT, 0, 0, &stage)
  : delta_net_new_replicator(runtime, 2, CHILD, 0, false, 0, &stage));
 NetRef eraser = stage.keep(delta_net_new_eraser(runtime, CHILD, &stage));
 if (next == INVALID_NET_REF || call == INVALID_NET_REF || share == INVALID_NET_REF || eraser == INVALID_NET_REF)
 { return delta_net_rule_error(runtime, runtime.diagnostic.message); }
 NetRef continuation = delta_net_stage_continuation(runtime, &stage, next, 2, 4);
 if (continuation == INVALID_NET_REF) { return delta_net_rule_error(runtime, runtime.diagnostic.message); }
 delta_net_iteration_metadata(net, next, p, span);
 delta_net_iteration_metadata(net, call, p, span);
 PracticalAgent* step = &net.nodes.get_ref(next).agent.practical;
 PracticalAgent* invocation = &net.nodes.get_ref(call).agent.practical;
 if (last)
 {
  (void)delta_net_move_port(net, p.auxiliaries[1], invocation.auxiliaries[0]);
  connect(net, delta_net_principal(net, share), step.auxiliaries[1]);
 }
 else
 {
  Replicator* copies = &net.nodes.get_ref(share).agent.replicator;
  (void)delta_net_move_port(net, p.auxiliaries[1], copies.principal);
  connect(net, copies.auxiliaries[0], invocation.auxiliaries[0]);
  connect(net, copies.auxiliaries[1], step.auxiliaries[1]);
 }
 (void)delta_net_move_port(net, cell.agent.practical.auxiliaries[0], invocation.auxiliaries[1]);
 (void)delta_net_move_port(net, cell.agent.practical.auxiliaries[1], step.auxiliaries[0]);
 (void)delta_net_move_port(net, p.auxiliaries[2], net.nodes.get_ref(eraser).agent.eraser.principal);
 (void)delta_net_move_port(net, p.auxiliaries[3], step.auxiliaries[3]);
 (void)delta_net_move_port(net, p.auxiliaries[4], invocation.auxiliaries[3]);
 connect(net, delta_net_principal(net, continuation), invocation.auxiliaries[2]);
 (void)delta_net_move_port(net, p.principal, invocation.principal);
 stage.committed = true;
 bool cleanup_ok = delta_net_destroy_checked(runtime, &stage, bare);
 if (!delta_net_destroy_checked(runtime, &stage, operation)) cleanup_ok = false;
 if (!cleanup_ok) { return delta_net_rule_error(runtime, "Could not clean up forEach cursor"); }
 return result;
}

fn DeltaLeafResult delta_net_join_begin(DeltaNetRuntime* runtime, NetRef operation, bool commit)
{
 Net* net = runtime.net;
 PracticalAgent* p = &net.nodes.get_ref(operation).agent.practical;
 DeltaNetOperation* op = &runtime.image.operations[p.descriptor];
 if (!op.arity || op.arity > DELTA_NET_MAX_ALTERNATIVES || op.internal
  || p.auxiliaries.len != (sz)op.arity + 2 || op.target >= runtime.image.operations.len)
 { return delta_net_rule_error(runtime, "Invalid join operand layout", op.span); }
 usz count = (usz)op.arity - 1;
 DeltaNetOperation* wait = &runtime.image.operations[op.target];
 if (wait.kind != NET_JOIN_WAIT || wait.arity != op.arity || wait.internal)
 { return delta_net_rule_error(runtime, "Invalid immutable join collector operation", op.span); }
 uint[DELTA_NET_EFFECT_LIMIT] capture_owners;
 foreach (&entry : capture_owners) *entry = 0;
 foreach (i, aux : p.auxiliaries[:op.arity])
 {
  NetRef value = delta_net_value_at(net, aux);
  DeltaNetReadiness readiness = delta_net_ready(runtime, value);
  if (readiness != DELTA_NET_READY) { return delta_net_readiness_leaf(runtime, readiness, aux); }
  if (!delta_net_iteration_callable(runtime, value, (usz)i == count ? count : 0))
  { return delta_net_rule_error(runtime, "join requires root thunks and a matching result function", op.span); }
  if ((usz)i < count)
  {
   bool conflict;
   if (!delta_net_effect_claim_affine_captures(runtime, aux,
    capture_owners[..], (uint)i + 1, &conflict))
   { return delta_net_rule_error(runtime, runtime.diagnostic.message, op.span); }
   if (conflict)
   { return delta_net_rule_error(runtime,
    "parallel roots cannot share live Cells or one-shot continuations", op.span); }
  }
 }
 DeltaLeafResult result = delta_net_iteration_reservation(2 + count * 6,
  count * 18 + 6, count * 8 + 1, count * 2);
 if (!commit) { return result; }
 DeltaNetStage stage;
 if (!stage.init(runtime, result.nodes)) { return delta_net_rule_error(runtime, runtime.diagnostic.message); }
 defer stage.deinit();
 if (!stage.precharge_leaf(result) || !net.ports.try_reserve(result.ports)
  || !net.wires.try_reserve(result.wires))
 { return delta_net_rule_error(runtime, "Could not reserve sibling join graph", op.span); }
 NetRef collector = stage.keep(delta_net_new_agent(runtime, NET_OPERATION_AGENT, count + 3, 0, 0, op.target, &stage));
 NetRef scope_share = stage.keep(delta_net_new_replicator(runtime, count + 1, CHILD, 0, false, 0, &stage));
 if (collector == INVALID_NET_REF || scope_share == INVALID_NET_REF)
 { return delta_net_rule_error(runtime, runtime.diagnostic.message); }
 NetRef[]? allocation = alloc::new_array_try(runtime.allocator, NetRef, (sz)count * 2);
 if (catch allocation) { return delta_net_rule_error(runtime, "Could not allocate join application staging", op.span); }
 NetRef[] calls = allocation;
 defer alloc::free(runtime.allocator, calls);
 for (usz i = 0; i < count; i++)
 {
  NetRef thunk = delta_net_unwrap(net, delta_net_value_at(net, p.auxiliaries[i]));
  calls[i * 2] = delta_net_stage_call(runtime, &stage, thunk);
  calls[i * 2 + 1] = delta_net_stage_identity(runtime, &stage);
  if (calls[i * 2] == INVALID_NET_REF || calls[i * 2 + 1] == INVALID_NET_REF)
  { return delta_net_rule_error(runtime, runtime.diagnostic.message); }
  PracticalAgent* source = &net.nodes.get_ref(thunk).agent.practical;
  delta_net_iteration_metadata(net, calls[i * 2], source, source.semantic_id ? source.semantic_id : op.span);
  net.nodes.get_ref(calls[i * 2]).agent.practical.occurrence_order = i;
 }
 delta_net_iteration_metadata(net, collector, p, op.span);
 PracticalAgent* joined = &net.nodes.get_ref(collector).agent.practical;
 Replicator* scopes = &net.nodes.get_ref(scope_share).agent.replicator;
 (void)delta_net_move_port(net, p.auxiliaries[count + 2], scopes.principal);
 for (usz i = 0; i < count; i++)
 {
  PracticalAgent* call = &net.nodes.get_ref(calls[i * 2]).agent.practical;
  (void)delta_net_move_port(net, p.auxiliaries[i], call.auxiliaries[0]);
  connect(net, delta_net_principal(net, calls[i * 2 + 1]), call.auxiliaries[1]);
  connect(net, scopes.auxiliaries[i], call.auxiliaries[2]);
  connect(net, call.principal, joined.auxiliaries[i]);
 }
 (void)delta_net_move_port(net, p.auxiliaries[count], joined.auxiliaries[count]);
 (void)delta_net_move_port(net, p.auxiliaries[count + 1], joined.auxiliaries[count + 1]);
 connect(net, scopes.auxiliaries[count], joined.auxiliaries[count + 2]);
 (void)delta_net_move_port(net, p.principal, joined.principal);
 stage.committed = true;
 if (!delta_net_destroy_checked(runtime, &stage, operation))
 { return delta_net_rule_error(runtime, "Could not clean up join operation"); }
 return result;
}

// Automatic source operand groups preserve ordinary CPS handler threading.
// Only an empty Unit scope permits sibling execution; a lexical handler receives
// each root in source order and its returned scope is wired into the next root.
fn DeltaLeafResult delta_net_auto_join(DeltaNetRuntime* runtime, NetRef operation, bool commit)
{
 Net* net = runtime.net;
 PracticalAgent* p = &net.nodes.get_ref(operation).agent.practical;
 DeltaNetOperation* op = &runtime.image.operations[p.descriptor];
 if (!op.arity || op.arity > DELTA_NET_MAX_ALTERNATIVES || op.internal
  || p.auxiliaries.len != (sz)op.arity + 2 || p.payload < 0
  || (ulong)p.payload > (ulong)op.arity - 1 || op.target >= runtime.image.operations.len
  || runtime.image.operations[op.target].kind != NET_JOIN_WAIT
  || runtime.image.operations[op.target].arity != op.arity)
 { return delta_net_rule_error(runtime, "Invalid automatic join cursor", op.span); }
 usz count = (usz)op.arity - 1;
 usz cursor = (usz)p.payload;
 NetRef scope = delta_net_value_at(net, p.auxiliaries[count + 2]);
 DeltaNetReadiness readiness = delta_net_ready(runtime, scope);
 if (readiness != DELTA_NET_READY) { return delta_net_readiness_leaf(runtime, readiness, p.auxiliaries[count + 2]); }
 if (!cursor && net.nodes.contains_ref(scope) && net.nodes.get_ref(scope).type == I64_AGENT
  && net.nodes.get_ref(scope).agent.practical.type_id == (uint)mitos::TYPE_ID_UNIT)
 { return delta_net_join_begin(runtime, operation, commit); }
 if (cursor == count) { return delta_net_join_wait(runtime, operation, commit); }
 if (cursor)
 {
  readiness = delta_net_ready(runtime, delta_net_value_at(net, p.auxiliaries[cursor - 1]));
  if (readiness != DELTA_NET_READY) { return delta_net_readiness_leaf(runtime, readiness, p.auxiliaries[cursor - 1]); }
 }
 NetRef thunk = delta_net_value_at(net, p.auxiliaries[cursor]);
 readiness = delta_net_ready(runtime, thunk);
 if (readiness != DELTA_NET_READY) { return delta_net_readiness_leaf(runtime, readiness, p.auxiliaries[cursor]); }
 if (!delta_net_iteration_callable(runtime, thunk, 0))
 { return delta_net_rule_error(runtime, "Automatic join requires a zero-argument root thunk", op.span); }
 DeltaLeafResult result = delta_net_iteration_reservation(7, count + 22, count + 12);
 if (!commit) { return result; }
 DeltaNetStage stage;
 if (!stage.init(runtime, result.nodes)) { return delta_net_rule_error(runtime, runtime.diagnostic.message); }
 defer stage.deinit();
 if (!stage.precharge_leaf(result) || !net.ports.try_reserve(result.ports)
  || !net.wires.try_reserve(result.wires))
 { return delta_net_rule_error(runtime, "Could not reserve automatic join graph", op.span); }
 NetRef next = stage.keep(delta_net_new_agent(runtime, NET_OPERATION_AGENT, count + 3, 0, (long)cursor + 1, p.descriptor, &stage));
 NetRef call = delta_net_stage_call(runtime, &stage, delta_net_unwrap(net, thunk));
 if (next == INVALID_NET_REF || call == INVALID_NET_REF) { return delta_net_rule_error(runtime, runtime.diagnostic.message); }
 NetRef continuation = delta_net_stage_continuation(runtime, &stage, next, cursor, count + 2);
 if (continuation == INVALID_NET_REF)
 { return delta_net_rule_error(runtime, "Could not reserve automatic join continuation", op.span); }
 delta_net_iteration_metadata(net, next, p, op.span);
 delta_net_iteration_metadata(net, call, p, op.span);
 PracticalAgent* step = &net.nodes.get_ref(next).agent.practical;
 PracticalAgent* invoke = &net.nodes.get_ref(call).agent.practical;
 for (usz index = 0; index < count + 2; index++)
 {
  if (index == cursor) { continue; }
  (void)delta_net_move_port(net, p.auxiliaries[index], step.auxiliaries[index]);
 }
 (void)delta_net_move_port(net, p.auxiliaries[cursor], invoke.auxiliaries[0]);
 connect(net, delta_net_principal(net, continuation), invoke.auxiliaries[1]);
 (void)delta_net_move_port(net, p.auxiliaries[count + 2], invoke.auxiliaries[2]);
 (void)delta_net_move_port(net, p.principal, invoke.principal);
 stage.committed = true;
 if (!delta_net_destroy_checked(runtime, &stage, operation))
 { return delta_net_rule_error(runtime, "Could not clean up automatic join operation"); }
 return result;
}

fn DeltaLeafResult delta_net_join_wait(DeltaNetRuntime* runtime, NetRef operation, bool commit)
{
 Net* net = runtime.net;
 PracticalAgent* p = &net.nodes.get_ref(operation).agent.practical;
 DeltaNetOperation* op = &runtime.image.operations[p.descriptor];
 if (!op.arity || op.arity > DELTA_NET_MAX_ALTERNATIVES || op.internal || p.auxiliaries.len != (sz)op.arity + 2)
 { return delta_net_rule_error(runtime, "Invalid join collector layout", op.span); }
 usz count = (usz)op.arity - 1;
 // Serial demand order is source order. A CPU scheduler may enumerate all
 // unresolved sibling ports below, but must commit their effects/errors in
 // this order. A completed sibling never changes another sibling's scope.
 foreach (aux : p.auxiliaries[:op.arity])
 {
  DeltaNetReadiness readiness = delta_net_ready(runtime, delta_net_value_at(net, aux));
  if (readiness != DELTA_NET_READY)
  {
   DeltaLeafResult blocked = delta_net_readiness_leaf(runtime, readiness, aux);
   blocked.demand_ports = p.auxiliaries[:count];
   return blocked;
  }
 }
 NetRef function = delta_net_value_at(net, p.auxiliaries[count]);
 if (!delta_net_iteration_callable(runtime, function, count))
 { return delta_net_rule_error(runtime, "join result function has invalid arity", op.span); }
 DeltaLeafResult result = delta_net_iteration_reservation(1, count + 4, 0);
 if (!commit) { return result; }
 DeltaNetStage stage;
 if (!stage.init(runtime, 1)) { return delta_net_rule_error(runtime, runtime.diagnostic.message); }
 defer stage.deinit();
 if (!stage.precharge_leaf(result) || !net.ports.try_reserve(result.ports))
 { return delta_net_rule_error(runtime, "Could not reserve join result graph", op.span); }
 NetRef call = delta_net_stage_call(runtime, &stage, delta_net_unwrap(net, function));
 if (call == INVALID_NET_REF) { return delta_net_rule_error(runtime, runtime.diagnostic.message); }
 delta_net_iteration_metadata(net, call, p, op.span);
 PracticalAgent* invocation = &net.nodes.get_ref(call).agent.practical;
 (void)delta_net_move_port(net, p.auxiliaries[count], invocation.auxiliaries[0]);
 for (usz i = 0; i < count; i++)
 { (void)delta_net_move_port(net, p.auxiliaries[i], invocation.auxiliaries[i + 1]); }
 (void)delta_net_move_port(net, p.auxiliaries[count + 1], invocation.auxiliaries[count + 1]);
 (void)delta_net_move_port(net, p.auxiliaries[count + 2], invocation.auxiliaries[count + 2]);
 (void)delta_net_move_port(net, p.principal, invocation.principal);
 stage.committed = true;
 if (!delta_net_destroy_checked(runtime, &stage, operation))
 { return delta_net_rule_error(runtime, "Could not clean up join result operation"); }
 return result;
}


fn DeltaLeafResult delta_net_iteration_rule(Net* net, NetRef incoming_port, bool commit, DeltaNetRuntime* runtime)
{
 if (!runtime || runtime.net != net || !net.ports.contains_ref(incoming_port)) { return delta_net_blocked(); }
 Port* incoming = net.ports.get_ref(incoming_port);
 if (incoming.slot.type != PRINCIPAL || !net.nodes.contains_ref(incoming.node_id)) { return delta_net_blocked(); }
 Node* node = net.nodes.get_ref(incoming.node_id);
 if (node.type != NET_OPERATION_AGENT || node.agent.practical.descriptor >= runtime.image.operations.len)
 { return delta_net_blocked(); }
 switch (runtime.image.operations[node.agent.practical.descriptor].kind)
 {
 case NET_FOR_EACH: return delta_net_for_each_begin(runtime, incoming.node_id, commit);
 case NET_FOR_EACH_NEXT: return delta_net_for_each_next(runtime, incoming.node_id, commit);
 case NET_JOIN: return delta_net_join_begin(runtime, incoming.node_id, commit);
 case NET_AUTO_JOIN: return delta_net_auto_join(runtime, incoming.node_id, commit);
 case NET_JOIN_WAIT: return delta_net_join_wait(runtime, incoming.node_id, commit);
 default: return delta_net_blocked();
 }
}
