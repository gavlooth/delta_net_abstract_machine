module delta_net_abstract_machine;

import delta_net_abstract_machine::mitos;
import delta_net_abstract_machine::mitos_storage;

import delta_net_abstract_machine::stable_slot_arena;
import std::atomic::types;
fn mitos::TypeDescriptor clone_runtime_type_descriptor(
 mitos::TypeDescriptor* source,
 Allocator allocator
) @private
{
 mitos::TypeDescriptor clone = {
  .key = mitos::clone_symbol_key(&source.key, allocator),
  .layout = mitos::clone_layout_descriptor(&source.layout, allocator),
  .id = source.id,
  .kind = source.kind,
  .name = source.name.copy(allocator),
  .parameters = alloc::new_array(allocator, String, source.parameters.len),
  .nominal_parent = source.nominal_parent,
  .constructor = source.constructor,
  .arguments = alloc::clone_slice(allocator, source.arguments),
  .arity = source.arity,
  .function_parameters = alloc::clone_slice(
   allocator, source.function_parameters
  ),
  .function_result = source.function_result,
  .function_effects = mitos::clone_resolved_effect_row(
   &source.function_effects, allocator
  ),
  .span = source.span,
 };
 foreach (index, name : source.parameters) { clone.parameters[index] = name.copy(allocator); }
 clone.fields = alloc::new_array(
  allocator, mitos::TypeFieldDescriptor, source.fields.len
 );
 foreach (index, &field : source.fields)
 {
  clone.fields[index] = {
   .name = field.name.copy(allocator),
   .type_pattern = field.type_pattern.copy(allocator),
   .declared_type = field.declared_type,
   .pattern = mitos::clone_type_pattern(&field.pattern, allocator),
   .span = field.span,
  };
 }
 return clone;
}

fn void clone_runtime_type_registry(
 mitos::TypeRegistry* destination,
 mitos::TypeRegistry* source,
 Allocator allocator
)
{
 *destination = {
  .allocator = allocator,
  .module_key = mitos::clone_module_key(&source.module_key, allocator),
  .max_types = source.max_types,
  .epoch = source.epoch,
 };
 mitos::TypeDescriptor[] descriptors = alloc::new_array(
  allocator, mitos::TypeDescriptor, source.descriptors.len()
 );
 destination.descriptors.init_wrapping_array(allocator, descriptors);
 foreach (index, &descriptor : source.descriptors)
  destination.descriptors[index] =
   clone_runtime_type_descriptor(descriptor, allocator);
}
// Applications enter actual Fan bodies. These helpers only build a finite local
// boundary; neither a source node nor a host callback is an executable body.
fn NetRef delta_net_stage_call(DeltaNetRuntime* runtime, DeltaNetStage* stage, NetRef function)
{
 Net* net = runtime.net;
 function = delta_net_unwrap(net, function);
 if (!net.nodes.contains_ref(function) || net.nodes.get_ref(function).type != NET_FUNCTION_AGENT)
 { delta_net_fail(runtime, "application requires a Function value"); return INVALID_NET_REF; }
 PracticalAgent* value = &net.nodes.get_ref(function).agent.practical;
 if (value.descriptor >= runtime.image.signatures.len)
 { delta_net_fail(runtime, "invalid executable Function signature"); return INVALID_NET_REF; }
 DeltaNetSignature* signature = &runtime.image.signatures[value.descriptor];
 usz ports = (usz)signature.parameters.len + (signature.internal ? (usz)1 : (usz)3);
 NetRef call = stage.keep(delta_net_new_agent(runtime, NET_OPERATION_AGENT, ports, 0, 0, signature.call_operation, stage));
 if (call != INVALID_NET_REF)
 {
  net_mutation_touch_node(net, call);
  net.nodes.get_ref(call).agent.practical.semantic_id = signature.span;
 }
 return call;
}

fn NetRef delta_net_stage_continuation(DeltaNetRuntime* runtime, DeltaNetStage* stage,
 NetRef operation, usz value_slot, usz handler_slot)
{
 Net* net = runtime.net;
 if (!net.nodes.contains_ref(operation) || net.nodes.get_ref(operation).type != NET_OPERATION_AGENT)
 { delta_net_fail(runtime, "continuation requires an operation subnet"); return INVALID_NET_REF; }
 PracticalAgent* op = &net.nodes.get_ref(operation).agent.practical;
 if (value_slot == handler_slot || value_slot >= op.auxiliaries.len || handler_slot >= op.auxiliaries.len
  || delta_net_peer(net, op.auxiliaries[value_slot]) != INVALID_NET_REF
  || delta_net_peer(net, op.auxiliaries[handler_slot]) != INVALID_NET_REF)
 { delta_net_fail(runtime, "invalid continuation binder ports"); return INVALID_NET_REF; }
 NetRef value_binding = stage.keep(delta_net_new_replicator(runtime, 1, CHILD, 1, false, 0, stage));
 NetRef handler_binding = stage.keep(delta_net_new_replicator(runtime, 1, CHILD, 1, false, 0, stage));
 NetRef first = stage.keep(delta_net_new_fan(runtime, PARENT, stage));
 NetRef second = stage.keep(delta_net_new_fan(runtime, PARENT, stage));
 NetRef box = stage.keep(delta_net_new_agent(runtime, NET_FUNCTION_AGENT, 1,
  (uint)mitos::TYPE_ID_FUNCTION, 0, runtime.image.continuation_signature, stage));
 if (runtime.failed || !delta_net_stage_precharge_growth(stage, 0, 0, 7)
  || !net.wires.try_reserve(7))
 { delta_net_fail(runtime, "could not reserve continuation wiring"); return INVALID_NET_REF; }
 Fan* value = &net.nodes.get_ref(first).agent.fan;
 Fan* handler = &net.nodes.get_ref(second).agent.fan;
 connect(net, net.nodes.get_ref(box).agent.practical.auxiliaries[0], value.principal);
 connect(net, value.left, handler.principal);
 connect(net, handler.left, op.principal);
 Replicator* value_shift = &net.nodes.get_ref(value_binding).agent.replicator;
 Replicator* handler_shift = &net.nodes.get_ref(handler_binding).agent.replicator;
 net_mutation_touch_port(net, value_shift.auxiliaries[0]);
 net_mutation_touch_port(net, handler_shift.auxiliaries[0]);
 net.ports.get_ref(value_shift.auxiliaries[0]).slot.properties.value.delta_level = -1;
 net.ports.get_ref(handler_shift.auxiliaries[0]).slot.properties.value.delta_level = -1;
 connect(net, value.right, value_shift.principal);
 connect(net, value_shift.auxiliaries[0], op.auxiliaries[value_slot]);
 connect(net, handler.right, handler_shift.principal);
 connect(net, handler_shift.auxiliaries[0], op.auxiliaries[handler_slot]);
 return box;
}

fn bool delta_net_tail_assignment_path(Net* net, NetRef from, NetRef to,
 DeltaNetAssignment* expected = null, usz expected_count = 0)
{
 NetRef peer = delta_net_peer(net, from);
 for (usz index = 0; index <= DELTA_NET_MAX_ASSIGNMENTS; index++)
 {
  if (peer == to) { return !expected || index == expected_count; }
  if (peer == INVALID_NET_REF || !net.ports.contains_ref(peer)) { return false; }
  NetRef wrapper_ref = net.ports.get_ref(peer).node_id;
  if (!net.nodes.contains_ref(wrapper_ref)
   || net.nodes.get_ref(wrapper_ref).type != NET_BRANCH_AGENT) { return false; }
  PracticalAgent* wrapper = &net.nodes.get_ref(wrapper_ref).agent.practical;
  if (peer != wrapper.principal || wrapper.auxiliaries.len != 1 || wrapper.payload <= 0)
  { return false; }
  if (expected && (index >= expected_count
   || wrapper.payload != (long)expected[index].origin
   || wrapper.occurrence_order != expected[index].branch)) { return false; }
  peer = delta_net_peer(net, wrapper.auxiliaries[0]);
 }
 return false;
}

// A coordinator-prepared call may receive a generated continuation after
// practical sharing copied its Function box. Each copied body port is then
// carried through an unobservable unary Replicator. The carrier is semantic
// level metadata, not a new continuation, so recognize only that exact
// auxiliary-to-principal chain before checking the generated body shape.
fn NetRef delta_net_tail_first_fan(DeltaNetRuntime* runtime, NetRef function,
 NetRef[] carriers = {}, usz* carrier_count = null)
{
 Net* net = runtime.net;
 if (carrier_count) *carrier_count = 0;
 if (!net.nodes.contains_ref(function) || net.nodes.get_ref(function).type != NET_FUNCTION_AGENT)
 { return INVALID_NET_REF; }
 PracticalAgent* box = &net.nodes.get_ref(function).agent.practical;
 if (box.descriptor != runtime.image.continuation_signature || box.auxiliaries.len != 1)
 { return INVALID_NET_REF; }
 NetRef port = delta_net_peer(net, box.auxiliaries[0]);
 usz count = 0;
 for (usz visited = 0; visited <= DELTA_NET_MAX_ASSIGNMENTS; visited++)
 {
  if (port == INVALID_NET_REF || !net.ports.contains_ref(port)) { return INVALID_NET_REF; }
  NetRef reference = net.ports.get_ref(port).node_id;
  if (!net.nodes.contains_ref(reference)) { return INVALID_NET_REF; }
  Node* node = net.nodes.get_ref(reference);
  if (node.type == FAN)
  {
   if (port != node.agent.fan.principal) { return INVALID_NET_REF; }
   if (carrier_count) *carrier_count = count;
   return reference;
  }
  if (visited == DELTA_NET_MAX_ASSIGNMENTS || node.type != REPLICATOR) { return INVALID_NET_REF; }
  Replicator* carrier = &node.agent.replicator;
  if (carrier.observable || carrier.status != UNPAIRED || carrier.auxiliaries.len != 1
   || port != carrier.auxiliaries[0]
   || net.ports.get_ref(port).slot.type != AUXILIARY
   || net.ports.get_ref(port).slot.properties.value.position != 0)
  { return INVALID_NET_REF; }
  if (carriers.len)
  {
   if (count >= (usz)carriers.len) { return INVALID_NET_REF; }
   carriers[(sz)count] = reference;
  }
  count++;
  port = delta_net_peer(net, carrier.principal);
 }
 return INVALID_NET_REF;
}

// Collapse repeated practical-sharing carriers to one equivalent carrier at
// the call rule's coordinator commit boundary. The inner carrier survives and
// receives the composed auxiliary delta exactly as the core merge rule would;
// no worker mutates or retains this external continuation state.
fn bool delta_net_compact_tail_carriers(DeltaNetRuntime* runtime, NetRef function,
 bool commit, DeltaNetStage* stage = null)
{
 NetRef[DELTA_NET_MAX_ASSIGNMENTS] carriers @noinit;
 usz count = 0;
 if (delta_net_tail_first_fan(runtime, function, carriers[..], &count) == INVALID_NET_REF)
 { return false; }
 if (count < 2) { return true; }
 if (commit && (!stage || stage.runtime != runtime || stage.committed)) return false;
 Net* net = runtime.net;
 int128 delta = 0;
 foreach (reference : carriers[:(sz)count])
 {
  // Compaction mutates every carrier, including the survivor. Refuse the
  // entire chain before transferring a port if any owner is claimed.
  if (net.nodes.state_of(reference) != SLOT_STATE_LIVE) return false;
  Replicator* carrier = &net.nodes.get_ref(reference).agent.replicator;
  if (net.ports.state_of(carrier.principal) != SLOT_STATE_LIVE
   || net.ports.state_of(carrier.auxiliaries[0]) != SLOT_STATE_LIVE
   || net.wires.state_of(net.ports.get_ref(carrier.principal).wire_id) != SLOT_STATE_LIVE
   || net.wires.state_of(net.ports.get_ref(carrier.auxiliaries[0]).wire_id) != SLOT_STATE_LIVE)
  { return false; }
  delta += (int128)runtime.net.ports.get_ref(carrier.auxiliaries[0])
   .slot.properties.value.delta_level;
  if (delta < (int128)long::min || delta > (int128)long::max) { return false; }
 }
 if (!commit) { return true; }
 for (usz index = 0; index + 1 < count; index++)
 {
  NetRef outer_ref = carriers[(sz)index];
  NetRef inner_ref = carriers[(sz)index + 1];
  Replicator* outer = &net.nodes.get_ref(outer_ref).agent.replicator;
  Replicator* inner = &net.nodes.get_ref(inner_ref).agent.replicator;
  NetRef outer_aux = outer.auxiliaries[0];
  NetRef inner_aux = inner.auxiliaries[0];
  NetRef outer_principal = outer.principal;
  assert(delta_net_peer(net, inner_aux) == outer_principal
   && delta_net_peer(net, outer_principal) == inner_aux);
  int128 combined = (int128)net.ports.get_ref(inner_aux).slot.properties.value.delta_level
   + (int128)net.ports.get_ref(outer_aux).slot.properties.value.delta_level;
  net_mutation_touch_node(net, inner_ref);
  net_mutation_touch_node(net, outer_ref);
  net_mutation_touch_port(net, outer_aux);
  net_mutation_touch_port(net, inner_aux);
  Port* transferred = net.ports.get_ref(outer_aux);
  transferred.node_id = inner_ref;
  transferred.slot.properties.value.position = 0;
  transferred.slot.properties.value.delta_level = (long)combined;
  inner.auxiliaries[0] = outer_aux;
  outer.auxiliaries[0] = inner_aux;
  net.ports.get_ref(inner_aux).node_id = outer_ref;
  // The swapped auxiliary and the outer principal are the exact internal
  // bridge. Whole-node retirement disconnects it and frees its sole owner;
  // the transferred external connector and inner principal stay untouched.
  if (!delta_net_destroy_checked(runtime, stage, outer_ref)) return false;
 }
 return true;
}

fn NetRef delta_net_tail_assertion_body(DeltaNetRuntime* runtime, NetRef function)
{
 Net* net = runtime.net;
 NetRef first_ref = delta_net_tail_first_fan(runtime, function);
 if (first_ref == INVALID_NET_REF) { return INVALID_NET_REF; }
 Fan* first = &net.nodes.get_ref(first_ref).agent.fan;
 NetRef second_port = delta_net_peer(net, first.left);
 if (second_port == INVALID_NET_REF || !net.ports.contains_ref(second_port)) { return INVALID_NET_REF; }
 NetRef second_ref = net.ports.get_ref(second_port).node_id;
 if (!net.nodes.contains_ref(second_ref) || net.nodes.get_ref(second_ref).type != FAN) { return INVALID_NET_REF; }
 Fan* second = &net.nodes.get_ref(second_ref).agent.fan;
 if (second_port != second.principal) { return INVALID_NET_REF; }
 NetRef operation_port = delta_net_peer(net, second.left);
 NetRef value_port = delta_net_peer(net, first.right);
 NetRef handler_port = delta_net_peer(net, second.right);
 if (operation_port == INVALID_NET_REF || value_port == INVALID_NET_REF
  || handler_port == INVALID_NET_REF || !net.ports.contains_ref(operation_port)
  || !net.ports.contains_ref(value_port) || !net.ports.contains_ref(handler_port))
 { return INVALID_NET_REF; }
 NetRef operation_ref = net.ports.get_ref(operation_port).node_id;
 NetRef value_ref = net.ports.get_ref(value_port).node_id;
 NetRef handler_ref = net.ports.get_ref(handler_port).node_id;
 if (!net.nodes.contains_ref(operation_ref) || !net.nodes.contains_ref(value_ref)
  || !net.nodes.contains_ref(handler_ref)
  || net.nodes.get_ref(operation_ref).type != NET_OPERATION_AGENT
  || net.nodes.get_ref(value_ref).type != REPLICATOR
  || net.nodes.get_ref(handler_ref).type != REPLICATOR) { return INVALID_NET_REF; }
 PracticalAgent* operation = &net.nodes.get_ref(operation_ref).agent.practical;
 Replicator* value = &net.nodes.get_ref(value_ref).agent.replicator;
 Replicator* handler = &net.nodes.get_ref(handler_ref).agent.replicator;
 return operation_port == operation.principal
  && operation.descriptor == runtime.image.result_assertion
  && operation.auxiliaries.len == 3
  && value_port == value.principal && handler_port == handler.principal
  && !value.observable && !handler.observable
  && value.auxiliaries.len == 1 && handler.auxiliaries.len == 1
  && delta_net_tail_assignment_path(net, operation.auxiliaries[0], value.auxiliaries[0])
  && delta_net_peer(net, handler.auxiliaries[0]) == operation.auxiliaries[2]
  ? operation_ref : INVALID_NET_REF;
}

fn NetRef delta_net_tagged_tail_continuation(DeltaNetRuntime* runtime, NetRef continuation)
{
 Net* net = runtime.net;
 NetRef function = delta_net_unwrap(net, continuation);
 if (function != continuation || !net.nodes.contains_ref(function)
  || net.nodes.get_ref(function).type != NET_FUNCTION_AGENT) { return INVALID_NET_REF; }
 PracticalAgent* box = &net.nodes.get_ref(function).agent.practical;
 return box.descriptor == runtime.image.continuation_signature
  && box.auxiliaries.len == 1 && box.payload > 0
  && delta_net_tail_assertion_body(runtime, function) != INVALID_NET_REF
  ? function : INVALID_NET_REF;
}

fn bool delta_net_tail_assignments_equal(DeltaNetRuntime* runtime, NetRef function,
 DeltaNetAssignment[] assignments)
{
 NetRef operation_ref = delta_net_tail_assertion_body(runtime, function);
 if (operation_ref == INVALID_NET_REF) { return false; }
 Net* net = runtime.net;
 NetRef first_ref = delta_net_tail_first_fan(runtime, function);
 if (first_ref == INVALID_NET_REF) { return false; }
 Fan* first = &net.nodes.get_ref(first_ref).agent.fan;
 Replicator* value = &net.nodes.get_ref(net.ports.get_ref(
  delta_net_peer(net, first.right)).node_id).agent.replicator;
 PracticalAgent* operation = &net.nodes.get_ref(operation_ref).agent.practical;
 return delta_net_tail_assignment_path(net, operation.auxiliaries[0],
  value.auxiliaries[0], assignments.len ? &assignments[0] : null, (usz)assignments.len);
}


fn bool delta_net_drop_tail_assertion(DeltaNetRuntime* runtime, DeltaNetStage* stage, NetRef function)
{
 Net* net = runtime.net;
 NetRef operation_ref = delta_net_tail_assertion_body(runtime, function);
 NetRef[DELTA_NET_MAX_ASSIGNMENTS] carriers @noinit;
 usz carrier_count = 0;
 NetRef first_ref = delta_net_tail_first_fan(runtime, function, carriers[..], &carrier_count);
 if (operation_ref == INVALID_NET_REF || first_ref == INVALID_NET_REF) { return false; }
 PracticalAgent* box = &net.nodes.get_ref(function).agent.practical;
 Fan* first = &net.nodes.get_ref(first_ref).agent.fan;
 NetRef second_ref = net.ports.get_ref(delta_net_peer(net, first.left)).node_id;
 Fan* second = &net.nodes.get_ref(second_ref).agent.fan;
 PracticalAgent* operation = &net.nodes.get_ref(operation_ref).agent.practical;
 NetRef value_ref = net.ports.get_ref(delta_net_peer(net, first.right)).node_id;
 NetRef handler_ref = net.ports.get_ref(delta_net_peer(net, second.right)).node_id;
 Replicator* value = &net.nodes.get_ref(value_ref).agent.replicator;
 NetRef assignment_port = delta_net_peer(net, operation.auxiliaries[0]);
 splice(net, box.principal, operation.auxiliaries[1]);
 bool cleanup_ok = true;
 while (assignment_port != value.auxiliaries[0])
 {
  NetRef wrapper_ref = net.ports.get_ref(assignment_port).node_id;
  NetRef next = delta_net_peer(net,
   net.nodes.get_ref(wrapper_ref).agent.practical.auxiliaries[0]);
  if (!delta_net_destroy_checked(runtime, stage, wrapper_ref)) cleanup_ok = false;
  assignment_port = next;
 }
 if (!delta_net_destroy_checked(runtime, stage, operation_ref)) cleanup_ok = false;
 if (!delta_net_destroy_checked(runtime, stage, value_ref)) cleanup_ok = false;
 if (!delta_net_destroy_checked(runtime, stage, handler_ref)) cleanup_ok = false;
 if (!delta_net_destroy_checked(runtime, stage, second_ref)) cleanup_ok = false;
 if (!delta_net_destroy_checked(runtime, stage, first_ref)) cleanup_ok = false;
 foreach (carrier : carriers[:(sz)carrier_count])
 { if (!delta_net_destroy_checked(runtime, stage, carrier)) cleanup_ok = false; }
 if (!delta_net_destroy_checked(runtime, stage, function)) cleanup_ok = false;
 return cleanup_ok;
}

fn NetRef delta_net_reusable_tail_continuation(DeltaNetRuntime* runtime,
 NetRef continuation, mitos::TypeId expected, DeltaNetAssignment[] assignments)
{
 NetRef function = delta_net_tagged_tail_continuation(runtime, continuation);
 return function != INVALID_NET_REF
  && runtime.net.nodes.get_ref(function).agent.practical.payload == (long)expected
  && delta_net_tail_assignments_equal(runtime, function, assignments)
  && delta_net_compact_tail_carriers(runtime, function, false)
  ? function : INVALID_NET_REF;
}


fn NetRef delta_net_stage_identity(DeltaNetRuntime* runtime, DeltaNetStage* stage, NetRef* value_port = null)
{
 Net* net = runtime.net;
 NetRef first = stage.keep(delta_net_new_fan(runtime, PARENT, stage));
 NetRef second = stage.keep(delta_net_new_fan(runtime, PARENT, stage));
 NetRef eraser = stage.keep(delta_net_new_eraser(runtime, CHILD, stage));
 NetRef binding = stage.keep(delta_net_new_replicator(runtime, 1, CHILD, 1, false, 0, stage));
 NetRef box = stage.keep(delta_net_new_agent(runtime, NET_FUNCTION_AGENT, 1,
  (uint)mitos::TYPE_ID_FUNCTION, 0, runtime.image.continuation_signature, stage));
 if (runtime.failed || !delta_net_stage_precharge_growth(stage, 0, 0, 5)
  || !net.wires.try_reserve(5))
 { delta_net_fail(runtime, "could not reserve identity wiring"); return INVALID_NET_REF; }
 Fan* value = &net.nodes.get_ref(first).agent.fan;
 Fan* handler = &net.nodes.get_ref(second).agent.fan;
 connect(net, net.nodes.get_ref(box).agent.practical.auxiliaries[0], value.principal);
 connect(net, value.left, handler.principal);
 Replicator* shift = &net.nodes.get_ref(binding).agent.replicator;
 net_mutation_touch_port(net, shift.auxiliaries[0]);
 net.ports.get_ref(shift.auxiliaries[0]).slot.properties.value.delta_level = -1;
 connect(net, value.right, shift.principal);
 connect(net, handler.left, shift.auxiliaries[0]);
 connect(net, handler.right, net.nodes.get_ref(eraser).agent.eraser.principal);
 if (value_port) { *value_port = handler.left; }
 return box;
}

// Instantiate only a closed, finite definition template, never a live program or
// a continuation. The caller's stage owns all cloned nodes until publication.
fn bool delta_net_stage_template(DeltaNetRuntime* runtime, DeltaNetStage* stage,
 Net* prototype, NetRef root, NetRef destination)
{
 Net* net = runtime.net;
 if (!prototype.interfaces.contains_ref(root) || prototype.interfaces.live_count != 1
  || !net.ports.contains_ref(destination) || net.ports.get_ref(destination).polarity != CHILD
  || delta_net_peer(net, destination) != INVALID_NET_REF)
 { delta_net_fail(runtime, "template instantiation requires one closed root and an unused CHILD destination"); return false; }
 usz count = (usz)prototype.ports.next_id;
 if (count > 16_000_000 || stage.nodes.len - stage.used < prototype.nodes.live_count)
 { delta_net_fail(runtime, "template instantiation exceeds its bounded staging capacity"); return false; }
 usz payload_bytes = 0;
 for (SlotId id = 0; id < prototype.nodes.next_id; id++)
 {
  if (!prototype.nodes.contains_id(id)) { continue; }
  Node* source = prototype.nodes.get_ref_id(id);
  usz references = 0;
  if (source.type == REPLICATOR) { references = source.agent.replicator.auxiliaries.len; }
  else if (is_practical_agent_type(source.type))
  {
   references = source.agent.practical.auxiliaries.len;
   if (source.agent.practical.text.len > usz::max - payload_bytes)
   { delta_net_fail(runtime, "template payload byte accounting overflow"); return false; }
   payload_bytes += source.agent.practical.text.len;
  }
  if (references > usz::max / (usz)NetRef::size
   || references * (usz)NetRef::size > usz::max - payload_bytes)
  { delta_net_fail(runtime, "template auxiliary byte accounting overflow"); return false; }
  payload_bytes += references * (usz)NetRef::size;
 }
 usz graph_bytes = payload_bytes;
 usz[3] additions = {
  runtime.execution ? runtime.execution.net.nodes.additional_retained_bytes(prototype.nodes.live_count) : 0,
  runtime.execution ? runtime.execution.net.ports.additional_retained_bytes(prototype.ports.live_count) : 0,
  runtime.execution ? runtime.execution.net.wires.additional_retained_bytes(prototype.wires.live_count) : 0
 };
 foreach (addition : additions)
 {
  if (addition == usz::max || addition > usz::max - graph_bytes)
  { delta_net_fail(runtime, "template graph byte accounting overflow"); return false; }
  graph_bytes += addition;
 }
 usz graph_retained_bytes = graph_bytes;
 if (count > usz::max / (usz)NetRef::size
  || count * (usz)NetRef::size > usz::max - graph_bytes)
 { delta_net_fail(runtime, "template port-map byte accounting overflow"); return false; }
 graph_bytes += count * (usz)NetRef::size;
 if (runtime.execution && !stage.reservation)
 {
  if (!runtime.execution.prepare_stage_reservation(
   prototype.nodes.live_count, prototype.ports.live_count,
   prototype.wires.live_count, graph_bytes, &stage.owned_reservation))
  { delta_net_fail(runtime, "template graph reservation rejected"); return false; }
  stage.reservation = &stage.owned_reservation;
  stage.owns_reservation = true;
  stage.owned_reservation.graph_retained_bytes = graph_retained_bytes;
  stage.owned_reservation.graph_temporary_bytes =
   graph_bytes - graph_retained_bytes;
  stage.owned_reservation.graph_bytes += stage.graph_bytes_precharged;
  stage.owned_reservation.graph_temporary_bytes += stage.graph_bytes_precharged;
  stage.graph_bytes_precharged = 0;
 }
 NetRef[]? allocation = alloc::new_array_try(runtime.allocator, NetRef, (sz)count);
 if (catch allocation) { delta_net_fail(runtime, "could not allocate template port mapping"); return false; }
 NetRef[] ports = allocation;
 defer alloc::free(runtime.allocator, ports);
 foreach (&port : ports) { *port = INVALID_NET_REF; }
ports[prototype.interfaces.get_ref(root).port.id] = destination;
 if (!stage.reservation
  && (!delta_net_stage_precharge_growth(stage, prototype.nodes.live_count,
    prototype.ports.live_count, prototype.wires.live_count)
   || !net.nodes.try_reserve(prototype.nodes.live_count)
   || !net.ports.try_reserve(prototype.ports.live_count)
   || !net.wires.try_reserve(prototype.wires.live_count)))
 { delta_net_fail(runtime, "could not reserve finite template records"); return false; }
 for (SlotId id = 0; id < prototype.nodes.next_id; id++)
 {
  if (!prototype.nodes.contains_id(id)) { continue; }
  Node* source = prototype.nodes.get_ref_id(id);
  NetRef original = prototype.nodes.generation_ref(id);
  NetRef copy = INVALID_NET_REF;
  NetRef[] old_aux;
  NetRef[] new_aux;
  switch (source.type)
  {
  case FAN:
   copy = stage.keep(stage.reservation
    ? delta_net_stage_new_fan(runtime,
      prototype.ports.get_ref(source.agent.fan.principal).polarity, stage.reservation)
    : delta_net_new_fan(runtime,
      prototype.ports.get_ref(source.agent.fan.principal).polarity, stage));
   if (copy == INVALID_NET_REF) { return false; }
   ports[source.agent.fan.left.id] = net.nodes.get_ref(copy).agent.fan.left;
   ports[source.agent.fan.right.id] = net.nodes.get_ref(copy).agent.fan.right;
  case ERASER:
   copy = stage.keep(stage.reservation
    ? delta_net_stage_new_eraser(runtime,
      prototype.ports.get_ref(source.agent.eraser.principal).polarity, stage.reservation)
    : delta_net_new_eraser(runtime,
      prototype.ports.get_ref(source.agent.eraser.principal).polarity, stage));
  case REPLICATOR:
   Replicator* rep = &source.agent.replicator;
   copy = stage.keep(stage.reservation
    ? delta_net_stage_new_replicator(runtime, (usz)rep.auxiliaries.len,
      prototype.ports.get_ref(rep.principal).polarity, rep.delta_level,
      rep.observable, rep.origin, stage.reservation)
    : delta_net_new_replicator(runtime, (usz)rep.auxiliaries.len,
      prototype.ports.get_ref(rep.principal).polarity, rep.delta_level,
      rep.observable, rep.origin, stage));
   if (copy == INVALID_NET_REF) { return false; }
   net_mutation_touch_node(net, copy);
   net.nodes.get_ref(copy).agent.replicator.status = rep.status;
   old_aux = rep.auxiliaries;
   new_aux = net.nodes.get_ref(copy).agent.replicator.auxiliaries;
  default:
   if (!is_practical_agent_type(source.type)
    || source.agent.practical.storage != mitos_storage::INVALID_STORAGE_HANDLE)
   { delta_net_fail(runtime, "executable templates cannot contain live storage authority"); return false; }
   PracticalAgent* data = &source.agent.practical;
   copy = stage.keep(stage.reservation
    ? delta_net_stage_new_agent(runtime, source.type, (usz)data.auxiliaries.len,
      data.type_id, data.payload, data.descriptor, stage.reservation)
    : delta_net_new_agent(runtime, source.type, (usz)data.auxiliaries.len,
      data.type_id, data.payload, data.descriptor, stage));
   if (copy == INVALID_NET_REF) { return false; }
   PracticalAgent* target = &net.nodes.get_ref(copy).agent.practical;
   NetRef principal = target.principal;
   new_aux = target.auxiliaries;
   old_aux = data.auxiliaries;
   net_mutation_touch_node(net, copy);
   *target = *data;
   target.principal = principal;
   target.auxiliaries = new_aux;
   target.text = {};
   target.owns_text = data.owns_text;
   if (data.text.len)
   {
    char[]? text_allocation = alloc::alloc_array_try(mem, char, data.text.len);
    if (catch text_allocation) { delta_net_fail(runtime, "could not allocate template literal"); return false; }
    char[] text = text_allocation;
    text[..] = ((char[])data.text)[..];
    target.text = (String)text;
    target.owns_text = true;
    net_account_node_payload_allocate(net, net.nodes.get_ref(copy), (usz)text.len);
   }
  }
  if (copy == INVALID_NET_REF) { return false; }
  ports[delta_net_principal(prototype, original).id] = delta_net_principal(net, copy);
  foreach (index, aux : old_aux)
  {
   ports[aux.id] = new_aux[index];
   // Relative levels and stable auxiliary positions are semantic data.
   net_mutation_touch_port(net, new_aux[index]);
   net.ports.get_ref(new_aux[index]).slot = prototype.ports.get_ref(aux).slot;
  }
 }
 for (SlotId id = 0; id < prototype.wires.next_id; id++)
 {
  if (!prototype.wires.contains_id(id)) { continue; }
  Wire* wire = prototype.wires.get_ref_id(id);
  if ((usz)wire.a.id >= count || (usz)wire.b.id >= count
   || ports[wire.a.id] == INVALID_NET_REF || ports[wire.b.id] == INVALID_NET_REF)
  { delta_net_fail(runtime, "template contains an unmapped boundary"); return false; }
  if ((stage.reservation
   ? delta_net_stage_connect(runtime, net, ports[wire.a.id], ports[wire.b.id], stage.reservation)
   : connect(net, ports[wire.a.id], ports[wire.b.id])) == INVALID_NET_REF)
  { delta_net_fail(runtime, "template wire reservation was exhausted"); return false; }
 }
 return true;
}
fn bool delta_net_instantiate(DeltaNetRuntime* runtime, Net* prototype, NetRef root, NetRef destination)
{
 DeltaNetStage stage;
 if (!stage.init(runtime, prototype.nodes.live_count)) { return false; }
 bool ok = delta_net_stage_template(runtime, &stage, prototype, root, destination);
 if (ok) { stage.committed = true; }
 stage.deinit();
 return ok && stage.cleanup_ok && !runtime.failed;
}


// A tail result may cross several consecutive Demand adapters when strict
// argument work (for example `value + 0`) completed before the next call.
// They carry no value, contract, effect, or authority of their own. Collect
// only the exact principal-to-auxiliary chain so the coordinator commit can
// splice the completed activation frontier without touching pending work.
fn sz delta_net_operation_demands(Net* net, PracticalAgent* operation, NetRef[] demands)
{
 NetRef port = delta_net_peer(net, operation.principal);
 usz count = 0;
 while (port != INVALID_NET_REF && net.ports.contains_ref(port))
 {
  NetRef reference = net.ports.get_ref(port).node_id;
  if (!net.nodes.contains_ref(reference)
   || net.nodes.get_ref(reference).type != NET_DEMAND_AGENT) { return (sz)count; }
  PracticalAgent* demand = &net.nodes.get_ref(reference).agent.practical;
  if (port != demand.principal || demand.auxiliaries.len != 1
   || count >= (usz)demands.len) { return -1; }
  demands[(sz)count++] = reference;
  port = delta_net_peer(net, demand.auxiliaries[0]);
 }
 return (sz)count;
}

fn DeltaLeafResult delta_net_demand_rule(DeltaNetRuntime* runtime, NetRef reference, bool commit)
{
 Net* net = runtime.net;
 PracticalAgent* demand = &net.nodes.get_ref(reference).agent.practical;
 if (demand.auxiliaries.len != 1)
 { return delta_net_rule_error(runtime, "malformed executable demand boundary"); }
 NetRef value = delta_net_value_at(net, demand.principal);
 DeltaNetReadiness readiness = delta_net_ready(runtime, value);
 if (readiness != DELTA_NET_READY)
 { return delta_net_readiness_leaf(runtime, readiness, demand.principal); }
 if (commit)
 {
  splice(net, demand.principal, demand.auxiliaries[0]);
  if (!delta_net_destroy_checked(runtime, null, reference))
  { return delta_net_rule_error(runtime, "Demand cleanup failed"); }
 }
 return { .status = DELTA_LEAF_REWRITE, .demand_port = INVALID_NET_REF, .parallel_prepare = true };
}

fn bool delta_net_bind_function_types(DeltaNetRuntime* runtime, NetRef function,
 mitos::TypeId[] actual, mitos::TypeBinding[] bindings, usz* binding_count,
 mitos::TypeId* result, uint span)
{
 Net* net = runtime.net;
 function = delta_net_unwrap(net, function);
 if (!net.nodes.contains_ref(function) || net.nodes.get_ref(function).type != NET_FUNCTION_AGENT)
 { delta_net_fail(runtime, "application requires a Function value", span); return false; }
 PracticalAgent* box = &net.nodes.get_ref(function).agent.practical;
 if (box.descriptor >= runtime.image.signatures.len)
 { delta_net_fail(runtime, "invalid executable Function signature", span); return false; }
 DeltaNetSignature* signature = &runtime.image.signatures[box.descriptor];
 if (actual.len != signature.parameters.len
  || box.auxiliaries.len != 1 + signature.captured_type_variables.len + (sz)signature.lexical_captures)
 { delta_net_fail(runtime, "Function arity or capture layout mismatch", span); return false; }
 *binding_count = 0;
 foreach (index, name : signature.captured_type_variables)
 {
  NetRef value = delta_net_unwrap(net, delta_net_value_at(net, box.auxiliaries[index + 1]));
  if (!net.nodes.contains_ref(value) || net.nodes.get_ref(value).type != TYPE_VALUE_AGENT
   || *binding_count >= bindings.len)
  { delta_net_fail(runtime, "invalid captured type variable", span); return false; }
  bindings[(*binding_count)++] = { .variable = name,
   .type_id = (mitos::TypeId)net.nodes.get_ref(value).agent.practical.payload };
 }
 foreach (index, &pattern : signature.parameters)
 {
  String conflict;
  mitos::TypeCompatibilityBudget compatibility_budget =
   delta_net_type_budget(runtime);
  mitos::TypeCompatibilityResult matched = mitos::unify_method_pattern(
   &runtime.program.types, pattern, actual[index],
   bindings, binding_count, &conflict, &compatibility_budget);
  if (matched != mitos::TypeCompatibilityResult.TYPE_COMPATIBLE)
  {
   if (matched == mitos::TypeCompatibilityResult.TYPE_RESOURCE_EXHAUSTED)
   { delta_net_fail(runtime, "Function argument type compatibility budget exhausted", span); return false; }
   if (matched == mitos::TypeCompatibilityResult.TYPE_INVALID_METADATA)
   { delta_net_fail(runtime, "Function argument type metadata is invalid", span); return false; }
   if (pattern.kind == mitos::MethodTypePatternKind.METHOD_PATTERN_EXACT)
   { return delta_net_assert_type(runtime, actual[index], pattern.type_id, span); }
   delta_net_fail(runtime, "Function argument does not satisfy its declared type pattern", span);
   return false;
  }
 }
 mitos::MethodDescriptor method = { .result = signature.result };
 if (!mitos::resolve_method_result_type(&runtime.program.types, &method, bindings[:(sz)*binding_count], result))
 { delta_net_fail(runtime, "Function result has an unresolved type variable", span); return false; }
 return true;
}

fn bool delta_net_check_function_types(DeltaNetRuntime* runtime, NetRef function,
 mitos::TypeId[] actual, mitos::TypeId* result, uint span = 0)
{
 mitos::TypeBinding[mitos::MITOS_MAX_METHOD_VARIABLES] bindings;
 usz count;
 return delta_net_bind_function_types(runtime, function, actual, bindings[..], &count, result, span);
}

fn DeltaLeafResult delta_net_call_rule(DeltaNetRuntime* runtime, NetRef reference, bool commit)
{
 Net* net = runtime.net;
 PracticalAgent* operation = &net.nodes.get_ref(reference).agent.practical;
 DeltaNetOperation* metadata = &runtime.image.operations[operation.descriptor];
 uint span = metadata.span ? metadata.span : operation.semantic_id;
 if (!metadata.internal && metadata.kind == NET_CALL)
 {
  DeltaLeafResult lifted = delta_net_lift_rule(runtime, reference, commit);
  if (lifted.status != DELTA_LEAF_BLOCKED || lifted.demand_port != INVALID_NET_REF) { return lifted; }
 }
 usz operands = metadata.internal ? (usz)metadata.arity + 1 : (usz)metadata.arity;
 if (!operands || operation.auxiliaries.len != (sz)operands + (metadata.internal ? (sz)0 : (sz)2))
 { return delta_net_rule_error(runtime, "malformed executable application operands", span); }
 foreach (port : operation.auxiliaries)
 {
  DeltaNetReadiness readiness = delta_net_ready(runtime, delta_net_value_at(net, port));
  if (readiness != DELTA_NET_READY)
  { return delta_net_readiness_leaf(runtime, readiness, port); }
 }
 NetRef wrapped = delta_net_value_at(net, operation.auxiliaries[0]);
 NetRef function = delta_net_unwrap(net, wrapped);
 if (!net.nodes.contains_ref(function) || net.nodes.get_ref(function).type != NET_FUNCTION_AGENT)
 { return delta_net_rule_error(runtime, "application requires a Function value", span); }
 PracticalAgent* box = &net.nodes.get_ref(function).agent.practical;
 if (box.descriptor >= runtime.image.signatures.len)
 { return delta_net_rule_error(runtime, "invalid Function signature", span); }
 DeltaNetSignature* signature = &runtime.image.signatures[box.descriptor];
 if (signature.internal != metadata.internal || signature.parameters.len != (sz)operands - 1
  || box.auxiliaries.len != 1 + signature.captured_type_variables.len + (sz)signature.lexical_captures)
 { return delta_net_rule_error(runtime, "Function arity or capture layout mismatch", span); }
 usz captures = (usz)box.auxiliaries.len - 1;
 usz applications = captures + (usz)signature.type_variables.len + (usz)operation.auxiliaries.len - 1;
 if (!applications || applications > 1024)
 { return delta_net_rule_error(runtime, "Function application exceeds its argument bound", span); }
 // Each @noinit buffer below is read only within its written prefix.
 NetRef[1024] provenance_values @noinit;
 usz provenance_count = 0;
 if (!signature.internal)
 {
  foreach (port : operation.auxiliaries[:(sz)operands])
  { provenance_values[provenance_count++] = delta_net_value_at(net, port); }
  foreach (port : box.auxiliaries[1..])
  { provenance_values[provenance_count++] = delta_net_value_at(net, port); }
 }
 DeltaNetAssignment[DELTA_NET_MAX_ASSIGNMENTS] result_assignments @noinit;
 sz coordinates = delta_net_result_assignments(runtime, provenance_values[:(sz)provenance_count],
  result_assignments[..]);
 usz staging = applications * 2 + (usz)signature.type_variables.len + 6 + (usz)coordinates;
 DeltaLeafResult result = { .status = DELTA_LEAF_REWRITE, .demand_port = INVALID_NET_REF,
  .nodes = staging, .ports = staging * 4, .wires = staging * 4,
  .payload_bytes = staging * (usz)NetRef::size * 8,
  .parallel_prepare = delta_net_prepare_leaf(net, operation.principal, runtime) };
 if (!commit) { return result; }
 mitos::TypeBinding[mitos::MITOS_MAX_METHOD_VARIABLES] bindings;
 usz binding_count = 0;
 mitos::TypeId[1024] actual_types @noinit;
 for (usz index = 1; index < operands; index++)
 {
  actual_types[index - 1] = delta_net_runtime_type(runtime,
   delta_net_value_at(net, operation.auxiliaries[index]), span);
  if (runtime.failed) { return delta_net_rule_error(runtime, runtime.diagnostic.message, span); }
 }
 mitos::TypeId result_type;
 if (!delta_net_bind_function_types(runtime, function, actual_types[:(sz)operands - 1],
  bindings[..], &binding_count, &result_type, span))
 { return delta_net_rule_error(runtime, runtime.diagnostic.message, span); }
 DeltaNetStage stage;
 if (!stage.init(runtime, staging)) { return delta_net_rule_error(runtime, runtime.diagnostic.message, span); }
 defer stage.deinit();
 if (!stage.precharge_leaf(result)) { return delta_net_rule_error(runtime, runtime.diagnostic.message, span); }
 NetRef[1024] calls @noinit;
 NetRef[1024] arguments @noinit;
 for (usz index = 0; index < applications; index++)
 {
  calls[index] = stage.keep(delta_net_new_fan(runtime, CHILD));
  if (calls[index] == INVALID_NET_REF) { return delta_net_rule_error(runtime, runtime.diagnostic.message, span); }
  // Practical operands live at level zero; an application argument lives
  // one level deeper. Preserve that shift as a unary sharing wire rather
  // than attaching a level-zero closure directly to a level-one binder.
  NetRef shift = stage.keep(delta_net_new_replicator(runtime, 1, CHILD, 0));
  if (shift == INVALID_NET_REF) { return delta_net_rule_error(runtime, runtime.diagnostic.message, span); }
  Replicator* boundary = &net.nodes.get_ref(shift).agent.replicator;
  net_mutation_touch_port(net, boundary.auxiliaries[0]);
  net.ports.get_ref(boundary.auxiliaries[0]).slot.properties.value.delta_level = 1;
  arguments[index] = boundary.principal;
  connect(net, boundary.auxiliaries[0], net.nodes.get_ref(calls[index]).agent.fan.right);
 }
 NetRef[mitos::MITOS_MAX_METHOD_VARIABLES] type_values @noinit;
 foreach (index, name : signature.type_variables)
 {
  mitos::TypeId actual;
  foreach (binding : bindings[:(sz)binding_count]) { if (binding.variable == name) { actual = binding.type_id; break; } }
  if (!actual) { return delta_net_rule_error(runtime, "Function type variable was not inferred", span); }
  mitos::TypeId represented_type = delta_net_intern_unary(runtime, mitos::TYPE_ID_TYPE, actual, span);
  if (runtime.failed) { return delta_net_rule_error(runtime, runtime.diagnostic.message, span); }
  type_values[index] = stage.keep(delta_net_new_agent(runtime, TYPE_VALUE_AGENT, 0,
   (uint)represented_type, (long)actual));
  if (runtime.failed) { return delta_net_rule_error(runtime, runtime.diagnostic.message, span); }
 }
 NetRef assertion = INVALID_NET_REF;
 NetRef return_function = INVALID_NET_REF;
 NetRef continuation = !signature.internal
  ? delta_net_value_at(net, operation.auxiliaries[operands]) : INVALID_NET_REF;
 NetRef tagged_tail_continuation = continuation != INVALID_NET_REF
  ? delta_net_tagged_tail_continuation(runtime, continuation) : INVALID_NET_REF;
 NetRef reused_tail_continuation = delta_net_reusable_tail_continuation(runtime,
  continuation, result_type, result_assignments[:coordinates]);
 NetRef[1024] redundant_tail_contracts @noinit;
 usz redundant_tail_contract_count = 0;
 usz visited_tail_contract_count = 0;
 if (tagged_tail_continuation != INVALID_NET_REF
  && reused_tail_continuation == INVALID_NET_REF
  && result_type != mitos::TYPE_ID_ANY)
 {
  NetRef cursor = tagged_tail_continuation;
  while (cursor != INVALID_NET_REF
   && visited_tail_contract_count++ < redundant_tail_contracts.len
   && redundant_tail_contract_count < redundant_tail_contracts.len)
  {
   NetRef pending_assertion = delta_net_tail_assertion_body(runtime, cursor);
   if (pending_assertion == INVALID_NET_REF || !net.nodes.contains_ref(pending_assertion))
   { return delta_net_rule_error(runtime, "Invalid tail assertion contract", span); }
   PracticalAgent* contract = &net.nodes.get_ref(pending_assertion).agent.practical;
   DeltaNetOperation* contract_metadata = &runtime.image.operations[contract.descriptor];
   mitos::TypeId expected = contract.payload > 0
    ? (mitos::TypeId)contract.payload : contract_metadata.type_id;
   NetRef downstream = delta_net_value_at(net,
    net.nodes.get_ref(pending_assertion).agent.practical.auxiliaries[1]);
   // An unresolved contract cannot be proven redundant. Keep it for the
   // ordinary return boundary instead of asking subtyping about a missing id.
   if (!expected)
   {
    cursor = delta_net_tagged_tail_continuation(runtime, downstream);
    continue;
   }
   mitos::TypeCompatibilityBudget budget =
    delta_net_type_budget(runtime);
   mitos::TypeCompatibilityResult compatibility = mitos::type_is_subtype(
    &runtime.program.types, result_type, expected, &budget);
   if (compatibility == mitos::TypeCompatibilityResult.TYPE_RESOURCE_EXHAUSTED)
   { delta_net_fail(runtime, "Type compatibility budget exhausted"); }
   else if (compatibility == mitos::TypeCompatibilityResult.TYPE_INVALID_METADATA)
   { delta_net_fail(runtime, "Invalid type metadata"); }
   if (compatibility == mitos::TypeCompatibilityResult.TYPE_COMPATIBLE
    && delta_net_tail_assignments_equal(runtime, cursor, result_assignments[:coordinates]))
   { redundant_tail_contracts[redundant_tail_contract_count++] = cursor; }
   if (runtime.failed) return delta_net_rule_error(runtime, runtime.diagnostic.message, span);
   cursor = delta_net_tagged_tail_continuation(runtime, downstream);
  }
 }
 if (!signature.internal && reused_tail_continuation == INVALID_NET_REF)
 {
  assertion = stage.keep(delta_net_new_agent(runtime, NET_OPERATION_AGENT, 3, 0,
   (long)result_type, runtime.image.result_assertion));
  if (assertion == INVALID_NET_REF) { return delta_net_rule_error(runtime, runtime.diagnostic.message, span); }
  net_mutation_touch_node(net, assertion);
  net.nodes.get_ref(assertion).agent.practical.semantic_id = span;
  return_function = delta_net_stage_continuation(runtime, &stage, assertion, 0, 2);
  if (return_function == INVALID_NET_REF) { return delta_net_rule_error(runtime, runtime.diagnostic.message, span); }
  PracticalAgent* staged_continuation = &net.nodes.get_ref(return_function).agent.practical;
  net_mutation_touch_node(net, return_function);
  staged_continuation.payload = (long)result_type;
  staged_continuation.semantic_id = span;
  if (!delta_net_stage_result_assignments(runtime, &stage,
   net.nodes.get_ref(assertion).agent.practical.auxiliaries[0], provenance_values[:(sz)provenance_count]))
  { return delta_net_rule_error(runtime, runtime.diagnostic.message, span); }
 }
 NetRef[1024] tail_demands @noinit;
 sz tail_demand_count = tagged_tail_continuation != INVALID_NET_REF
  ? delta_net_operation_demands(net, operation, tail_demands[..]) : 0;
 if (tail_demand_count < 0) { tail_demand_count = 0; }
 if (!delta_net_stage_precharge_growth(&stage, 0, 0,
   applications + (usz)signature.type_variables.len + 1)
  || !net.wires.try_reserve(applications + (usz)signature.type_variables.len + 1))
 { return delta_net_rule_error(runtime, "could not reserve Function application wires", span); }
 if (reused_tail_continuation != INVALID_NET_REF
  && !delta_net_compact_tail_carriers(runtime, reused_tail_continuation, true, &stage))
 { return delta_net_rule_error(runtime, "prepared tail continuation changed before commit", span); }
 for (usz index = 1; index < applications; index++)
 { connect(net, net.nodes.get_ref(calls[index - 1]).agent.fan.left, net.nodes.get_ref(calls[index]).agent.fan.principal); }
 foreach (index, type_value : type_values[:signature.type_variables.len])
 { connect(net, delta_net_principal(net, type_value), arguments[captures + (usz)index]); }
 (void)delta_net_move_port(net, box.auxiliaries[0], net.nodes.get_ref(calls[0]).agent.fan.principal);
 (void)delta_net_move_port(net, operation.principal, net.nodes.get_ref(calls[applications - 1]).agent.fan.left);
 for (usz index = 1; index < (usz)operation.auxiliaries.len; index++)
 {
  NetRef target = arguments[captures + (usz)signature.type_variables.len + index - 1];
  if (return_function != INVALID_NET_REF && index == operands)
  {
   connect(net, delta_net_principal(net, return_function), target);
   (void)delta_net_move_port(net, operation.auxiliaries[index],
    net.nodes.get_ref(assertion).agent.practical.auxiliaries[1]);
  }
  else { (void)delta_net_move_port(net, operation.auxiliaries[index], target); }
 }
 for (usz index = 1; index < (usz)box.auxiliaries.len; index++)
 { (void)delta_net_move_port(net, box.auxiliaries[index], arguments[index - 1]); }
 stage.committed = true;
 if (reused_tail_continuation != INVALID_NET_REF)
 {
  NetRef reused_assertion = delta_net_tail_assertion_body(runtime, reused_tail_continuation);
  if (net.nodes.get_ref(reused_assertion).agent.practical.semantic_id != span)
  {
   net_mutation_touch_node(net, reused_assertion);
   net.nodes.get_ref(reused_assertion).agent.practical.semantic_id = span;
  }
 }
 bool cleanup_ok = true;
 foreach (redundant : redundant_tail_contracts[:redundant_tail_contract_count])
 { if (!delta_net_drop_tail_assertion(runtime, &stage, redundant)) cleanup_ok = false; }
 foreach (tail_demand : tail_demands[:tail_demand_count])
 {
  PracticalAgent* demand = &net.nodes.get_ref(tail_demand).agent.practical;
  splice(net, demand.principal, demand.auxiliaries[0]);
  if (!delta_net_destroy_checked(runtime, &stage, tail_demand)) cleanup_ok = false;
 }
 while (wrapped != function)
 {
  NetRef next = delta_net_value_at(net, net.nodes.get_ref(wrapped).agent.practical.auxiliaries[0]);
  if (!delta_net_destroy_checked(runtime, &stage, wrapped)) cleanup_ok = false;
  wrapped = next;
 }
 if (!delta_net_destroy_checked(runtime, &stage, function)) cleanup_ok = false;
 if (!delta_net_destroy_checked(runtime, &stage, reference)) cleanup_ok = false;
 if (!cleanup_ok) { return delta_net_rule_error(runtime, "Application cleanup failed"); }
 return result;
}

fn DeltaLeafResult delta_net_dispatch_error(
 DeltaNetRuntime* runtime, mitos::GenericFunction* generic, mitos::TypeId[] actual,
 mitos::DispatchSelection* selected, uint span
) @private
{
 if (runtime.failed) { return delta_net_rule_error(runtime, runtime.diagnostic.message, span); }
 mitos::MitosTextWriter measured;
 mitos::append_dispatch_diagnostic(&runtime.program.methods, &runtime.program.types,
  generic.name, actual, selected, &measured);
 if (measured.failed)
 { return delta_net_rule_error(runtime, "Delta dispatch diagnostic exceeds addressable size", span); }
 if (!runtime.execution)
 {
  DString message;
  message.init(runtime.allocator);
  defer message.free();
  mitos::MitosTextWriter output = { .dynamic = &message };
  mitos::append_dispatch_diagnostic(&runtime.program.methods, &runtime.program.types,
   generic.name, actual, selected, &output);
  return delta_net_rule_error(runtime, message.str_view(), span);
 }
 mitos::MitosSpan location;
 if (span && span <= runtime.program.spans.len) { location = runtime.program.spans[span - 1]; }
 runtime.failed = true;
 if (runtime.diagnostic.allocate_admitted(runtime.allocator, measured.length, location,
  &delta_net_reserve_diagnostic, &delta_net_release_execution_workspace, runtime.execution))
 {
  mitos::MitosTextWriter output = { .buffer = (char[])runtime.diagnostic.message };
  mitos::append_dispatch_diagnostic(&runtime.program.methods, &runtime.program.types,
   generic.name, actual, selected, &output);
  // Metadata is coordinator-owned throughout measurement and rendering.
  assert(!output.failed && output.length == measured.length);
 }
 return { .status = DELTA_LEAF_ERROR, .demand_port = INVALID_NET_REF,
  .diagnostic = runtime.diagnostic.message };
}

fn DeltaLeafResult delta_net_generic_rule(DeltaNetRuntime* runtime, NetRef reference, bool commit)
{
 Net* net = runtime.net;
 PracticalAgent* operation = &net.nodes.get_ref(reference).agent.practical;
 DeltaNetOperation metadata = runtime.image.operations[operation.descriptor];
 uint span = metadata.span ? metadata.span : operation.semantic_id;
 if (metadata.internal || metadata.arity > (usz)mitos::MITOS_MAX_PARAMETERS || operation.auxiliaries.len != (sz)metadata.arity + 2
  || metadata.target >= (usz)runtime.program.methods.generics.len())
 { return delta_net_rule_error(runtime, "invalid executable generic-call layout", span); }
 DeltaLeafResult lifted = delta_net_lift_rule(runtime, reference, commit);
 if (lifted.status != DELTA_LEAF_BLOCKED || lifted.demand_port != INVALID_NET_REF) { return lifted; }
 mitos::TypeId[mitos::MITOS_MAX_PARAMETERS] actual;
 foreach (index, port : operation.auxiliaries[:(sz)metadata.arity])
 {
  NetRef value = delta_net_value_at(net, port);
  DeltaNetReadiness readiness = delta_net_ready(runtime, value);
  if (readiness != DELTA_NET_READY)
  { return delta_net_readiness_leaf(runtime, readiness, port); }
  actual[index] = delta_net_value_type(net, value);
 }
 mitos::GenericFunction* generic = &runtime.program.methods.generics[(sz)metadata.target];
 mitos::DispatchSelection selected = mitos::select_method(&runtime.program.methods,
  &runtime.program.types, actual[:(sz)metadata.arity], &generic.key);
 if (selected.status != mitos::DispatchSelectionStatus.DISPATCH_MATCHED)
 { return delta_net_dispatch_error(runtime, generic, actual[:(sz)metadata.arity], &selected, span); }
 usz function_index = generic.methods[(sz)selected.method_index].function_index;
 DeltaNetTemplate* target;
 foreach (&method : runtime.image.methods)
 { if ((usz)method.source_function == function_index) { target = method; break; } }
 if (!target || !target.initialized || target.signature >= runtime.image.signatures.len)
 { return delta_net_rule_error(runtime, "selected method has no executable net template", span); }
 usz nodes = target.graph.nodes.live_count + 1;
 usz ports = target.graph.ports.live_count + (usz)metadata.arity + 4;
 usz bytes = target.graph.node_payload_bytes + (usz)target.graph.ports.next_id * (usz)NetRef::size
  + (nodes + (usz)metadata.arity + 3) * (usz)NetRef::size;
 DeltaLeafResult result = { .status = DELTA_LEAF_REWRITE, .demand_port = INVALID_NET_REF,
  .nodes = nodes, .ports = ports, .wires = target.graph.wires.live_count, .payload_bytes = bytes };
 if (!commit) { return result; }
 DeltaNetStage stage;
 if (!stage.init(runtime, nodes)) { return delta_net_rule_error(runtime, runtime.diagnostic.message, span); }
 defer stage.deinit();
 if (!stage.precharge_leaf(result)) { return delta_net_rule_error(runtime, runtime.diagnostic.message, span); }
 DeltaNetSignature* signature = &runtime.image.signatures[target.signature];
 NetRef call = stage.keep(delta_net_new_agent(runtime, NET_OPERATION_AGENT,
  (usz)metadata.arity + 3, 0, 0, signature.call_operation));
 if (call == INVALID_NET_REF) { return delta_net_rule_error(runtime, runtime.diagnostic.message, span); }
 PracticalAgent* next = &net.nodes.get_ref(call).agent.practical;
 net_mutation_touch_node(net, call);
 next.semantic_id = span;
 next.source_order = operation.source_order;
 next.occurrence_order = operation.occurrence_order;
 if (!delta_net_stage_template(runtime, &stage, &target.graph, target.root, next.auxiliaries[0]))
 { return delta_net_rule_error(runtime, runtime.diagnostic.message, span); }
 foreach (index, port : operation.auxiliaries)
 { (void)delta_net_move_port(net, port, next.auxiliaries[index + 1]); }
 (void)delta_net_move_port(net, operation.principal, next.principal);
 stage.committed = true;
 if (!delta_net_destroy_checked(runtime, &stage, reference))
 { return delta_net_rule_error(runtime, "Operation cleanup failed"); }
 return result;
}

// Selection is a pure metadata query shared by the rule and off-order
// admission. Only the demanded rule publishes a missing/invalid branch error.
fn sz delta_net_match_branch(DeltaNetRuntime* runtime, DeltaNetOperation* metadata,
 Node* input, String* error) @private
{
 foreach (index, constructor : metadata.constructors)
 {
  if (constructor == uint::max) return index;
  if (constructor >= runtime.program.constructors.len)
  { *error = "invalid match constructor identity"; return -1; }
  mitos::DeltaConstructorDescriptor* descriptor = &runtime.program.constructors[constructor];
  bool matches = input.type == CONSTRUCTOR_AGENT && input.agent.practical.descriptor == constructor;
  if (input.type == I64_AGENT && descriptor.runtime_type == (mitos::TypeId)input.agent.practical.type_id)
  {
   matches = descriptor.runtime_type == mitos::TYPE_ID_UNIT
    || descriptor.runtime_type == mitos::TYPE_ID_BOOL
     && descriptor.name == (input.agent.practical.payload ? "True" : "False");
  }
  if (matches) return index;
 }
 *error = "match has no branch for the runtime constructor";
 return -1;
}

fn DeltaLeafResult delta_net_match_rule(DeltaNetRuntime* runtime, NetRef reference, bool commit)
{
 Net* net = runtime.net;
 PracticalAgent* operation = &net.nodes.get_ref(reference).agent.practical;
 DeltaNetOperation* metadata = &runtime.image.operations[operation.descriptor];
 uint span = metadata.span ? metadata.span : operation.semantic_id;
 if (metadata.internal || metadata.arity != metadata.constructors.len + 1
  || metadata.branch_arities.len != metadata.constructors.len
  || operation.auxiliaries.len != (sz)metadata.arity + 2)
 { return delta_net_rule_error(runtime, "invalid executable match layout", span); }
 DeltaLeafResult lifted = delta_net_lift_rule(runtime, reference, commit);
 if (lifted.status != DELTA_LEAF_BLOCKED || lifted.demand_port != INVALID_NET_REF) { return lifted; }
 foreach (port : operation.auxiliaries)
 {
  DeltaNetReadiness readiness = delta_net_ready(runtime, delta_net_value_at(net, port));
  if (readiness != DELTA_NET_READY)
  { return delta_net_readiness_leaf(runtime, readiness, port); }
 }
 NetRef wrapped = delta_net_value_at(net, operation.auxiliaries[0]);
 NetRef value = delta_net_unwrap(net, wrapped);
 Node* input = net.nodes.get_ref(value);
 String error;
 sz selected = delta_net_match_branch(runtime, metadata, input, &error);
 if (selected < 0) { return delta_net_rule_error(runtime, error, span); }
 usz arity = metadata.branch_arities[selected];
 bool wildcard = metadata.constructors[selected] == uint::max;
 if ((wildcard && arity > 1)
  || (!wildcard && arity != (usz)input.agent.practical.auxiliaries.len))
 { return delta_net_rule_error(runtime, "match branch field arity mismatch", span); }
 NetRef function = delta_net_unwrap(net, delta_net_value_at(net, operation.auxiliaries[selected + 1]));
 if (!net.nodes.contains_ref(function) || net.nodes.get_ref(function).type != NET_FUNCTION_AGENT)
 { return delta_net_rule_error(runtime, "match branch is not an executable function", span); }
 NetRef[1] provenance = { wrapped };
 sz coordinates = delta_net_result_assignment_count(runtime, provenance[..]);
 if (coordinates < 0) { return delta_net_rule_error(runtime, runtime.diagnostic.message, span); }
 usz nodes = (usz)metadata.arity + 1 + (coordinates ? (usz)6 : (usz)0) + (usz)coordinates;
 DeltaLeafResult result = { .status = DELTA_LEAF_REWRITE, .demand_port = INVALID_NET_REF,
  .nodes = nodes, .ports = nodes * 4 + arity + 4, .wires = (usz)coordinates + 8,
  .payload_bytes = (nodes + arity + 3 + (usz)coordinates) * (usz)NetRef::size };
 if (!commit) { return result; }
 DeltaNetStage stage;
 if (!stage.init(runtime, nodes)) { return delta_net_rule_error(runtime, runtime.diagnostic.message, span); }
 defer stage.deinit();
 if (!stage.precharge_leaf(result)) { return delta_net_rule_error(runtime, runtime.diagnostic.message, span); }
 NetRef call = delta_net_stage_call(runtime, &stage, function);
 if (call == INVALID_NET_REF) { return delta_net_rule_error(runtime, runtime.diagnostic.message, span); }
 PracticalAgent* next = &net.nodes.get_ref(call).agent.practical;
 net_mutation_touch_node(net, call);
 next.semantic_id = span;
 if (next.auxiliaries.len != (sz)arity + 3)
 { return delta_net_rule_error(runtime, "match branch signature does not match its field list", span); }
 for (usz index = 0; index < (usz)metadata.arity; index++)
 {
  if (stage.keep(delta_net_new_eraser(runtime)) == INVALID_NET_REF)
  { return delta_net_rule_error(runtime, runtime.diagnostic.message, span); }
 }
 NetRef assertion = INVALID_NET_REF;
 NetRef return_function = INVALID_NET_REF;
 if (coordinates)
 {
  assertion = stage.keep(delta_net_new_agent(runtime, NET_OPERATION_AGENT, 3, 0,
   (long)mitos::TYPE_ID_ANY, runtime.image.result_assertion));
  if (assertion == INVALID_NET_REF) { return delta_net_rule_error(runtime, runtime.diagnostic.message, span); }
  net_mutation_touch_node(net, assertion);
  net.nodes.get_ref(assertion).agent.practical.semantic_id = span;
  return_function = delta_net_stage_continuation(runtime, &stage, assertion, 0, 2);
  if (return_function == INVALID_NET_REF
   || !delta_net_stage_result_assignments(runtime, &stage,
    net.nodes.get_ref(assertion).agent.practical.auxiliaries[0], provenance[..]))
  { return delta_net_rule_error(runtime, runtime.diagnostic.message, span); }
 }
 if (!delta_net_stage_precharge_growth(&stage, 0, 0, 1)
  || !net.wires.try_reserve(1))
 { return delta_net_rule_error(runtime, "could not reserve match return wire", span); }
 (void)delta_net_move_port(net, operation.principal, next.principal);
 (void)delta_net_move_port(net, operation.auxiliaries[selected + 1], next.auxiliaries[0]);
 if (wildcard && arity)
 { (void)delta_net_move_port(net, operation.auxiliaries[0], next.auxiliaries[1]); }
 else if (!wildcard)
 {
  foreach (index, port : input.agent.practical.auxiliaries)
  { (void)delta_net_move_port(net, port, next.auxiliaries[index + 1]); }
 }
 if (return_function != INVALID_NET_REF)
 {
  connect(net, delta_net_principal(net, return_function), next.auxiliaries[arity + 1]);
  (void)delta_net_move_port(net, operation.auxiliaries[metadata.arity],
   net.nodes.get_ref(assertion).agent.practical.auxiliaries[1]);
 }
 else { (void)delta_net_move_port(net, operation.auxiliaries[metadata.arity], next.auxiliaries[arity + 1]); }
 (void)delta_net_move_port(net, operation.auxiliaries[(usz)metadata.arity + 1], next.auxiliaries[arity + 2]);
 for (usz index = 0; index < (usz)metadata.arity; index++)
 {
  NetRef eraser = stage.nodes[index + 1];
  if ((index != 0 || wildcard) && delta_net_peer(net, operation.auxiliaries[index]) != INVALID_NET_REF)
  { (void)delta_net_move_port(net, operation.auxiliaries[index], net.nodes.get_ref(eraser).agent.eraser.principal); }
 }
 // The replacement is fully wired before any retirement can fail. Cleanup
 // owns only consumed inputs and unused helpers, never the published subnet.
 stage.committed = true;
 bool cleanup_ok = true;
 if (!wildcard)
 {
  while (wrapped != value)
  {
   NetRef inner = delta_net_value_at(net, net.nodes.get_ref(wrapped).agent.practical.auxiliaries[0]);
   if (!delta_net_destroy_checked(runtime, &stage, wrapped)) cleanup_ok = false;
   wrapped = inner;
  }
  if (!delta_net_destroy_checked(runtime, &stage, value)) cleanup_ok = false;
 }
 for (usz index = 0; index < (usz)metadata.arity; index++)
 {
  NetRef eraser = stage.nodes[index + 1];
  if (delta_net_peer(net, net.nodes.get_ref(eraser).agent.eraser.principal) == INVALID_NET_REF
   && !delta_net_destroy_checked(runtime, &stage, eraser))
  { cleanup_ok = false; }
 }
 if (!delta_net_destroy_checked(runtime, &stage, reference)) cleanup_ok = false;
 if (!cleanup_ok) { return delta_net_rule_error(runtime, "Match cleanup failed"); }
 return result;
}

fn bool delta_net_readiness_defer(DeltaNetRuntime* runtime, NetRef value) @private
{
	DeltaNetReadiness readiness = delta_net_ready(runtime, value);
	if (readiness == DELTA_NET_READY) return true;
	if (readiness == DELTA_NET_BLOCKED) return false;
	if (readiness == DELTA_NET_RESOURCE_EXHAUSTED)
	{ delta_net_fail(runtime, "Delta value traversal metadata exhausted"); }
	else { delta_net_fail(runtime, "Invalid Delta value graph"); }
	return false;
}

fn bool delta_net_preparable_value(DeltaNetRuntime* runtime, NetRef reference) @private
{
 Net* net = runtime.net;
 if (!net.nodes.contains_ref(reference)) return false;
 AgentType root_type = net.nodes.get_ref(reference).type;
 if (root_type == I64_AGENT || root_type == STRING_AGENT || root_type == TYPE_VALUE_AGENT)
 { return true; }
 DeltaNetTraversal traversal;
 if (!traversal.init(runtime, 1)) { delta_net_fail(runtime, "Preparation metadata exhausted"); return false; }
 defer traversal.deinit();
 traversal.frames[0] = { .value = reference };
 traversal.used = 1;
 while (traversal.used)
 {
  DeltaNetTraversalFrame* frame = &traversal.frames[traversal.used - 1];
  if (!net.nodes.contains_ref(frame.value)) return false;
  Node* node = net.nodes.get_ref(frame.value);
  NetRef[] children;
  switch (node.type)
  {
   case I64_AGENT:
   case STRING_AGENT:
   case TYPE_VALUE_AGENT:
    traversal.used--;
    continue;
   case NET_FUNCTION_AGENT:
    PracticalAgent* function = &node.agent.practical;
    if (function.descriptor >= runtime.image.signatures.len
     || function.text.len || function.storage != mitos_storage::INVALID_STORAGE_HANDLE
     || (!function.effect_epoch && runtime.next_origin == ulong::max)) return false;
    DeltaNetSignature* signature = &runtime.image.signatures[function.descriptor];
    mitos::TypeDescriptor* type = mitos::type_descriptor(&runtime.program.types,
     (mitos::TypeId)function.type_id);
    if (!type || type.kind != mitos::TypeDescriptorKind.TYPE_DESCRIPTOR_FUNCTION_INSTANCE
     || signature.effects.required.len || signature.effects.has_tail
     || signature.type_variables.len || signature.captured_type_variables.len
     || function.auxiliaries.len != 1 + (sz)signature.lexical_captures) return false;
    foreach (&authority : runtime.effects.authorities[:runtime.effects.used])
     if (authority.state == NET_AUTH_LIVE) return false;
    children = function.auxiliaries[1..];
   case ARRAY_AGENT:
   case CONSTRUCTOR_AGENT:
    children = node.agent.practical.auxiliaries;
   default: return false;
  }
  if (frame.child == children.len) { traversal.used--; continue; }
  NetRef child = delta_net_value_at(net, children[frame.child++]);
  foreach (&ancestor : traversal.frames[:traversal.used])
   if (ancestor.value == child) return false;
  if (traversal.used == traversal.frames.len
   && !traversal.grow((usz)traversal.frames.len * 2))
  { delta_net_fail(runtime, "Preparation metadata exhausted"); return false; }
  traversal.frames[traversal.used++] = { .value = child };
 }
 return true;
}

// Off-order discovery must prove that the actual rule either names a demand or
// cannot raise a semantic error. Never invoke an error-publishing probe merely
// to discover whether it was safe. Structural preparation copies immutable
// data and proven closed callables, never live resource authority.

fn bool delta_net_prepare_leaf(Net* net, NetRef incoming, void* context)
{
 DeltaNetRuntime* runtime = (DeltaNetRuntime*)context;
 if (!runtime || runtime.net != net || runtime.failed || !runtime.effects) { return false; }
 // Raw callbacks enter without leases. This classifier only reads
 // graph/dispatch metadata; it never invokes foreign code. Acquire once for
 // the whole probe instead of locking every generation-checked arena lookup.
 bool coordinator = !net.nodes.has_coordinator();
 if (coordinator) delta_serial_coordinator_begin(net);
 defer if (coordinator) delta_serial_coordinator_end(net);
 if (!net.ports.contains_ref(incoming)) { return false; }
 Port* port = net.ports.get_ref(incoming);
 if (!net.nodes.contains_ref(port.node_id)) { return false; }
 Node* node = net.nodes.get_ref(port.node_id);
 if (node.type == NET_DEMAND_AGENT) { return node.agent.practical.auxiliaries.len == 1; }
 // This is the first value-rule interaction, before sharing or operation
 // dispatch: remove a zero-level unary wire without copying its endpoint.
 // It neither executes nor authorizes the callable/effect behind that wire.
 if (is_practical_agent_type(node.type)
  || node.type == REPLICATOR && node.agent.replicator.observable)
 {
  NetRef peer = delta_net_peer(net, delta_net_principal(net, port.node_id));
  if (peer != INVALID_NET_REF)
  {
   Port* other = net.ports.get_ref(peer);
   if (other.slot.type == PRINCIPAL && net.nodes.contains_ref(other.node_id))
   {
    Node* sharing = net.nodes.get_ref(other.node_id);
    if (sharing.type == REPLICATOR && !sharing.agent.replicator.observable
     && sharing.agent.replicator.auxiliaries.len == 1
     && net.ports.get_ref(sharing.agent.replicator.auxiliaries[0]).slot.properties.value.delta_level == 0)
    { return true; }
   }
  }
 }
 if (port.slot.type == PRINCIPAL && (node.type == I64_AGENT || node.type == NET_FUNCTION_AGENT))
 {
  PracticalAgent* value = &node.agent.practical;
  if (value.text.len || value.storage != mitos_storage::INVALID_STORAGE_HANDLE) { return false; }
  if (node.type == I64_AGENT)
  {
   if (value.auxiliaries.len || (value.type_id != (uint)mitos::TYPE_ID_I64
    && value.type_id != (uint)mitos::TYPE_ID_BOOL && value.type_id != (uint)mitos::TYPE_ID_UNIT)) { return false; }
  }
  else
  {
   // Sharing a callable does not invoke its body. User and internal closures
   // obey the same copy rule; live authority still forbids speculative copying.
   if (value.auxiliaries.len != 1 || value.descriptor >= runtime.image.signatures.len
    || (!value.effect_epoch && runtime.next_origin == ulong::max)) { return false; }
   foreach (&authority : runtime.effects.authorities[:runtime.effects.used])
   { if (authority.state == NET_AUTH_LIVE) { return false; } }
  }
  NetRef peer = delta_net_peer(net, incoming);
  if (peer == INVALID_NET_REF) { return false; }
  Port* other = net.ports.get_ref(peer);
  if (other.slot.type != PRINCIPAL || !net.nodes.contains_ref(other.node_id)) { return false; }
  Node* sharing = net.nodes.get_ref(other.node_id);
  return sharing.type == REPLICATOR && !sharing.agent.replicator.observable
   && sharing.agent.replicator.auxiliaries.len > 0
   && sharing.agent.replicator.auxiliaries.len <= DELTA_NET_MAX_ALTERNATIVES;
 }
 if (port.slot.type != PRINCIPAL || node.type != NET_OPERATION_AGENT) { return false; }
 PracticalAgent* operation = &node.agent.practical;
 NetRef peer = delta_net_peer(net, operation.principal);
 if (peer == INVALID_NET_REF) { return false; }
 Port* opponent = net.ports.get_ref(peer);
 if (opponent.slot.type == PRINCIPAL && net.nodes.contains_ref(opponent.node_id))
 {
  AgentType kind = net.nodes.get_ref(opponent.node_id).type;
  if (kind == ERASER || kind == REPLICATOR) { return false; }
 }
 if (operation.descriptor >= runtime.image.operations.len) { return false; }
 DeltaNetOperation* metadata = &runtime.image.operations[operation.descriptor];
 if (metadata.kind == NET_PERFORM) { return delta_host_prepare(runtime, port.node_id, true); }
 if (metadata.kind == NET_GENERIC_CALL)
 {
  if (metadata.internal || metadata.arity > (usz)mitos::MITOS_MAX_PARAMETERS
   || operation.auxiliaries.len != (sz)metadata.arity + 2
   || metadata.target >= (usz)runtime.program.methods.generics.len()) return false;
  mitos::TypeId[mitos::MITOS_MAX_PARAMETERS] actual;
  foreach (index, argument : operation.auxiliaries[:(sz)metadata.arity])
  {
   NetRef value = delta_net_value_at(net, argument);
   if (!delta_net_readiness_defer(runtime, value))
   { return runtime.failed ? false : true; }
   if (!delta_net_preparable_value(runtime, value)) return false;
   // Readiness was admitted above; do not rediscover through a depth cap.
   actual[index] = delta_net_value_type(net, value);
   // A ready spread/carrier is not a concrete dispatch key. Let the canonical
   // sharing/lifting path expose a single typed argument before selection.
   if (!actual[index]) return false;
  }
  mitos::GenericFunction* generic =
   &runtime.program.methods.generics[(sz)metadata.target];
  mitos::DispatchSelection selected = mitos::select_method(&runtime.program.methods,
   &runtime.program.types, actual[:(sz)metadata.arity], &generic.key);
  if (selected.status != mitos::DispatchSelectionStatus.DISPATCH_MATCHED)
  {
   if (selected.status == mitos::DispatchSelectionStatus.DISPATCH_RESOURCE_EXHAUSTED)
   { delta_net_fail(runtime, "Dispatch metadata budget exhausted"); }
   else if (selected.status == mitos::DispatchSelectionStatus.DISPATCH_INVALID_METADATA)
   { delta_net_fail(runtime, "Invalid dispatch metadata"); }
   return false;
  }
  usz function = generic.methods[(sz)selected.method_index].function_index;
  foreach (&method : runtime.image.methods)
  {
   if ((usz)method.source_function != function) continue;
   if (!method.initialized || method.signature >= runtime.image.signatures.len) return false;
   DeltaNetSignature* signature = &runtime.image.signatures[method.signature];
   return !signature.effects.required.len && !signature.effects.has_tail;
  }
  return false;
 }
 if (metadata.kind == NET_CONSTRUCT)
 {
  if (metadata.internal || metadata.arity > DELTA_NET_MAX_ALTERNATIVES
   || operation.auxiliaries.len != (sz)metadata.arity + 2) return false;
  // The data rule demands every operand before checking payload ownership or
  // nominal fields. Following an actual blocked operand cannot raise either.
  foreach (argument : operation.auxiliaries[:metadata.arity])
  {
   NetRef value = delta_net_value_at(net, argument);
   if (!delta_net_readiness_defer(runtime, value))
   { return runtime.failed ? false : true; }
  }
  if (metadata.target >= runtime.program.constructors.len) return false;
  mitos::DeltaConstructorDescriptor* constructor = &runtime.program.constructors[metadata.target];
  if (constructor.parameters.len || constructor.fields.len != metadata.arity
   || constructor.field_types.len != metadata.arity) return false;
  foreach (index, argument : operation.auxiliaries[:metadata.arity])
  {
   NetRef value = delta_net_value_at(net, argument);
   if (!delta_net_preparable_value(runtime, value)) return false;
   mitos::TypeId actual = delta_net_value_type(net, value);
   if (!actual || !constructor.field_types[index]) return false;
   mitos::TypeCompatibilityBudget budget =
    delta_net_type_budget(runtime);
   mitos::TypeCompatibilityResult compatibility = mitos::type_is_subtype(
    &runtime.program.types, actual,
    constructor.field_types[index], &budget);
   if (compatibility == mitos::TypeCompatibilityResult.TYPE_COMPATIBLE) continue;
   if (compatibility == mitos::TypeCompatibilityResult.TYPE_RESOURCE_EXHAUSTED)
   { delta_net_fail(runtime, "Type compatibility budget exhausted"); }
   else if (compatibility == mitos::TypeCompatibilityResult.TYPE_INVALID_METADATA)
   { delta_net_fail(runtime, "Invalid type metadata"); }
   return false;
  }
  return true;
 }
 if (metadata.kind == NET_TYPE_VALUE)
 {
  return !metadata.internal && !metadata.arity && operation.auxiliaries.len == 2
   && mitos::type_id_is_valid(&runtime.program.types,
    operation.payload > 0 ? (mitos::TypeId)operation.payload : metadata.type_id);
 }
 if (metadata.kind == NET_MATCH)
 {
  if (metadata.internal || metadata.arity != metadata.constructors.len + 1
   || metadata.branch_arities.len != metadata.constructors.len
   || operation.auxiliaries.len != (sz)metadata.arity + 2) return false;
  // Matching moves existing fields and selects a dormant branch. Exclude
  // provenance lifting and live authority rather than speculating through them.
  foreach (&authority : runtime.effects.authorities[:runtime.effects.used])
   if (authority.state == NET_AUTH_LIVE) return false;
  foreach (argument : operation.auxiliaries)
  {
   NetRef value = delta_net_value_at(net, argument);
   // Earlier operands are bare, so lifting cannot publish an assignment
   // error before this actual demand. Recheck eligibility once it is ready.
   if (!delta_net_readiness_defer(runtime, value))
   { return runtime.failed ? false : true; }
   if (!net.nodes.contains_ref(value) || net.nodes.get_ref(value).type == REPLICATOR
    || net.nodes.get_ref(value).type == NET_BRANCH_AGENT) return false;
  }
  Node* input = net.nodes.get_ref(delta_net_value_at(net, operation.auxiliaries[0]));
  if (input.type != CONSTRUCTOR_AGENT && input.type != I64_AGENT) return false;
  String error;
  sz selected = delta_net_match_branch(runtime, metadata, input, &error);
  if (selected < 0) return false;
  usz arity = metadata.branch_arities[selected];
  bool wildcard = metadata.constructors[selected] == uint::max;
  if (wildcard ? arity > 1 : arity != (usz)input.agent.practical.auxiliaries.len) return false;
  Node* function = net.nodes.get_ref(delta_net_value_at(net, operation.auxiliaries[selected + 1]));
  if (function.type != NET_FUNCTION_AGENT
   || function.agent.practical.descriptor >= runtime.image.signatures.len) return false;
  DeltaNetSignature* signature = &runtime.image.signatures[function.agent.practical.descriptor];
  return !signature.internal && signature.parameters.len == arity;
 }
 if (metadata.kind == NET_RETURN || metadata.kind == NET_ASSERT_TYPE || metadata.kind == NET_PRIMITIVE)
 {
  if (metadata.internal || operation.auxiliaries.len != (sz)metadata.arity + 2
   || metadata.arity != (metadata.kind == NET_PRIMITIVE ? 2 : 1)) { return false; }
  // The data rule checks all operand readiness before lifting, type checking
  // or arithmetic. A blocked probe may expose only that actual dependency;
  // admission is reconsidered after it reduces, before any semantic work.
  foreach (argument : operation.auxiliaries[:metadata.arity])
  {
   if (!delta_net_readiness_defer(runtime,
    delta_net_value_at(net, argument)))
   { return runtime.failed ? false : true; }
  }
  if (metadata.kind != NET_PRIMITIVE)
  {
   NetRef value = delta_net_value_at(net, operation.auxiliaries[0]);
   if (!delta_net_preparable_value(runtime, value)) return false;
   if (metadata.kind == NET_RETURN) return true;
   mitos::TypeId actual = delta_net_value_type(net, value);
   mitos::TypeId expected = operation.payload > 0
    ? (mitos::TypeId)operation.payload : metadata.type_id;
   if (!actual || !expected) return false;
   mitos::TypeCompatibilityBudget budget =
    delta_net_type_budget(runtime);
   mitos::TypeCompatibilityResult compatibility = mitos::type_is_subtype(
    &runtime.program.types, actual, expected, &budget);
   if (compatibility == mitos::TypeCompatibilityResult.TYPE_COMPATIBLE) return true;
   if (compatibility == mitos::TypeCompatibilityResult.TYPE_RESOURCE_EXHAUSTED)
   { delta_net_fail(runtime, "Type compatibility budget exhausted"); }
   else if (compatibility == mitos::TypeCompatibilityResult.TYPE_INVALID_METADATA)
   { delta_net_fail(runtime, "Invalid type metadata"); }
   return false;
  }
  Node* first = net.nodes.get_ref(delta_net_value_at(net, operation.auxiliaries[0]));
  // Bare scalar operands have no spread assignments, callable authority or
  // recursive equality walk. Reuse the primitive rule's concrete error
  // preconditions; the rule itself remains the sole arithmetic evaluator.
  if (metadata.target >= runtime.program.primitives.len || first.type != I64_AGENT
   || first.agent.practical.type_id != (uint)mitos::TYPE_ID_I64) { return false; }
  NetRef right = delta_net_value_at(net, operation.auxiliaries[1]);
  Node* second = net.nodes.get_ref(right);
  if (second.type != I64_AGENT || second.agent.practical.type_id != (uint)mitos::TYPE_ID_I64)
  { return false; }
  switch (runtime.program.primitives[metadata.target].operation)
  {
   case DELTA_PRIMITIVE_ADD:
   case DELTA_PRIMITIVE_SUBTRACT:
   case DELTA_PRIMITIVE_MULTIPLY:
   case DELTA_PRIMITIVE_EQUAL:
   case DELTA_PRIMITIVE_LESS:
   case DELTA_PRIMITIVE_LESS_EQUAL:
   case DELTA_PRIMITIVE_GREATER:
   case DELTA_PRIMITIVE_GREATER_EQUAL: return true;
   case DELTA_PRIMITIVE_DIVIDE:
    return second.agent.practical.payload != 0
     && (first.agent.practical.payload != long::min || second.agent.practical.payload != -1);
   case DELTA_PRIMITIVE_REMAINDER: return second.agent.practical.payload != 0;
   default: return false;
  }
 }
 if (metadata.kind == NET_JOIN_WAIT)
 {
  return !metadata.internal && metadata.arity > 0
   && metadata.arity <= DELTA_NET_MAX_ALTERNATIVES
   && operation.auxiliaries.len == (sz)metadata.arity + 2
   && delta_net_iteration_callable(runtime,
    delta_net_value_at(net, operation.auxiliaries[metadata.arity - 1]), (usz)metadata.arity - 1);
 }
 if (metadata.kind != NET_INVOKE && metadata.kind != NET_CALL) { return false; }
 usz operands = (usz)metadata.arity + (usz)(metadata.internal ? 1 : 0);
 if (!operands || operation.auxiliaries.len != (sz)operands + (sz)(metadata.internal ? 0 : 2)) { return false; }
 NetRef function = delta_net_value_at(net, operation.auxiliaries[0]);
 // The first callable operand is demanded before either lifting or signature
 // validation. Following that blocked dependency does not invoke its result.
 DeltaNetReadiness callable_readiness = delta_net_ready(runtime, function);
 if (callable_readiness != DELTA_NET_READY)
 {
  if (callable_readiness == DELTA_NET_BLOCKED) return true;
  delta_net_fail(runtime, callable_readiness == DELTA_NET_RESOURCE_EXHAUSTED
   ? "Delta value traversal metadata exhausted" : "Invalid Delta value graph");
  return false;
 }
 if (metadata.internal || metadata.kind == NET_INVOKE)
 {
  foreach (argument : operation.auxiliaries[1..])
  {
   DeltaNetReadiness readiness =
    delta_net_ready(runtime, delta_net_value_at(net, argument));
   if (readiness == DELTA_NET_READY) continue;
   if (readiness == DELTA_NET_BLOCKED) return true;
   delta_net_fail(runtime, readiness == DELTA_NET_RESOURCE_EXHAUSTED
    ? "Delta value traversal metadata exhausted" : "Invalid Delta value graph");
   return false;
  }
 }
 if (!net.nodes.contains_ref(function) || net.nodes.get_ref(function).type != NET_FUNCTION_AGENT) { return false; }
 PracticalAgent* box = &net.nodes.get_ref(function).agent.practical;
 if (box.descriptor >= runtime.image.signatures.len) { return false; }
 DeltaNetSignature* signature = &runtime.image.signatures[box.descriptor];
 if (signature.internal != metadata.internal || signature.parameters.len != operands - 1
  || signature.type_variables.len || signature.captured_type_variables.len
  || box.auxiliaries.len != 1 + (sz)signature.lexical_captures
  || signature.lexical_captures + operation.auxiliaries.len - 1 > 1024
  || signature.effects.required.len || signature.effects.has_tail
  || (signature.result.kind != mitos::MethodTypePatternKind.METHOD_PATTERN_ANY
   && (signature.result.kind != mitos::MethodTypePatternKind.METHOD_PATTERN_EXACT
    || !mitos::type_id_is_valid(&runtime.program.types, signature.result.type_id)))) return false;
 foreach (index, &parameter : signature.parameters)
 {
  if (parameter.kind == mitos::MethodTypePatternKind.METHOD_PATTERN_ANY) { continue; }
  if (parameter.kind != mitos::MethodTypePatternKind.METHOD_PATTERN_EXACT) { return false; }
  NetRef value = delta_net_value_at(net, operation.auxiliaries[index + 1]);
  DeltaNetReadiness readiness = delta_net_ready(runtime, value);
  if (readiness != DELTA_NET_READY)
  {
   if (readiness != DELTA_NET_BLOCKED)
   { delta_net_fail(runtime, readiness == DELTA_NET_RESOURCE_EXHAUSTED
    ? "Delta value traversal metadata exhausted" : "Invalid Delta value graph"); }
   return false;
  }
  if (!net.nodes.contains_ref(value)) return false;
  Node* argument = net.nodes.get_ref(value);
  if (!is_practical_agent_type(argument.type)) return false;
  if (!argument.agent.practical.type_id || !parameter.type_id) return false;
  mitos::TypeCompatibilityBudget budget =
   delta_net_type_budget(runtime);
  mitos::TypeCompatibilityResult compatibility = mitos::type_is_subtype(
   &runtime.program.types, (mitos::TypeId)argument.agent.practical.type_id,
   parameter.type_id, &budget);
  if (compatibility == mitos::TypeCompatibilityResult.TYPE_COMPATIBLE) continue;
  if (compatibility == mitos::TypeCompatibilityResult.TYPE_RESOURCE_EXHAUSTED)
  { delta_net_fail(runtime, "Type compatibility budget exhausted"); }
  else if (compatibility == mitos::TypeCompatibilityResult.TYPE_INVALID_METADATA)
  { delta_net_fail(runtime, "Invalid type metadata"); }
  return false;
 }
 foreach (capture : box.auxiliaries[1..])
 {
  if (!delta_net_preparable_value(runtime, delta_net_value_at(net, capture)))
  { return false; }
 }
 foreach (argument : operation.auxiliaries)
 {
  NetRef value = delta_net_value_at(net, argument);
  if (net.nodes.contains_ref(value) && (net.nodes.get_ref(value).type == NET_BRANCH_AGENT
   || net.nodes.get_ref(value).type == REPLICATOR && net.nodes.get_ref(value).agent.replicator.observable)) { return false; }
 }
 return true;
}

fn DeltaLeafResult delta_net_rewrite_direct(Net* net, NetRef incoming, bool commit, void* context) @private
{
 DeltaNetRuntime* runtime = (DeltaNetRuntime*)context;
 if (!runtime || runtime.net != net || !net.ports.contains_ref(incoming))
 { return { .status = DELTA_LEAF_ERROR, .demand_port = INVALID_NET_REF, .diagnostic = "invalid executable runtime context" }; }
 if (runtime.failed) { return delta_net_rule_error(runtime, runtime.diagnostic.message); }
 NetRef reference = net.ports.get_ref(incoming).node_id;
 if (!net.nodes.contains_ref(reference)) { return delta_net_blocked(); }
 Node* node = net.nodes.get_ref(reference);
 if (node.type == NET_DEMAND_AGENT) { return delta_net_demand_rule(runtime, reference, commit); }
 // Sharing and erasure take precedence over executing a discarded operation.
 DeltaLeafResult value = delta_net_value_rule(net, incoming, commit, runtime);
 if (value.status != DELTA_LEAF_BLOCKED || value.demand_port != INVALID_NET_REF) { return value; }
 if (node.type != NET_OPERATION_AGENT) { return value; }
 if (node.agent.practical.descriptor >= runtime.image.operations.len)
 { return delta_net_rule_error(runtime, "invalid executable operation descriptor"); }
 switch (runtime.image.operations[node.agent.practical.descriptor].kind)
 {
 case NET_INVOKE:
 case NET_CALL: return delta_net_call_rule(runtime, reference, commit);
 case NET_GENERIC_CALL: return delta_net_generic_rule(runtime, reference, commit);
 case NET_MATCH: return delta_net_match_rule(runtime, reference, commit);
 case NET_FOR_EACH:
 case NET_FOR_EACH_NEXT:
 case NET_JOIN:
 case NET_AUTO_JOIN:
 case NET_JOIN_WAIT: return delta_net_iteration_rule(net, incoming, commit, runtime);
 case NET_HANDLE:
 case NET_HANDLER_RETURN:
 case NET_PERFORM:
 case NET_RESUME:
 case NET_ABORT: return delta_net_effect_rule(net, incoming, commit, runtime);
 default: return delta_net_rule_error(runtime, "executable operation has no reduction rule");
 }
}

fn DeltaLeafResult delta_net_rewrite(Net* net, NetRef incoming, bool commit, void* context)
{
 DeltaLeafResult result = delta_net_rewrite_direct(net, incoming, commit, context);
 if (!commit && result.status == DELTA_LEAF_REWRITE && !result.parallel_prepare)
 { result.parallel_prepare = delta_net_prepare_leaf(net, incoming, context); }
 if (result.status != DELTA_LEAF_BLOCKED || result.demand_port == INVALID_NET_REF) { return result; }
 NetRef peer = delta_net_peer(net, result.demand_port);
 if (peer == INVALID_NET_REF) { return result; }
 Port* port = net.ports.get_ref(peer);
 if (port.slot.type != PRINCIPAL || !net.nodes.contains_ref(port.node_id)) { return result; }
 Node* sharing = net.nodes.get_ref(port.node_id);
 if (sharing.type != REPLICATOR || sharing.agent.replicator.observable) { return result; }
 NetRef reference = net.ports.get_ref(incoming).node_id;
 Node* source = net.nodes.get_ref(reference);
 if (!is_practical_agent_type(source.type)) { return result; }
 PracticalAgent* operation = &source.agent.practical;
 usz pivot = 0;
 if (result.demand_port != operation.principal)
 {
  for (usz index = 0; index < operation.auxiliaries.len; index++)
  {
   if (operation.auxiliaries[index] == result.demand_port) { pivot = index + 1; break; }
  }
  if (!pivot) { return result; }
 }
 result = delta_net_share_rule((DeltaNetRuntime*)context, reference, port.node_id, pivot, commit);
 if (!commit && result.status == DELTA_LEAF_REWRITE)
 { result.parallel_prepare = delta_net_prepare_leaf(net, incoming, context); }
 return result;
}

// Address-stable execution ownership. The immutable image is borrowed; only the
// runtime type registry is forked. Source bodies are absent from this executor.
struct DeltaNetExecution
{
	Allocator allocator;
	Net net;
	NetRef root;
	mitos::DeltaProgram metadata;
	DeltaNetRuntime runtime;
	DeltaHostService host;
	DeltaReductionConfig config;
	DeltaReductionResult reduction;
	DeltaMutationJournal mutations;
	DeltaMutationSink mutation_sink;
	void* mutation_context;
	bool mutations_initialized;
	DeltaWorkSeed work;
	bool work_requested;
	usz published_graph_bytes;
	usz effect_control_bytes;
stable_slot_arena::StableSlotReservationService{Port}* port_reservations;
	stable_slot_arena::StableSlotReservationService{InterfacePort}* interface_reservations;
	stable_slot_arena::StableSlotReservationService{Wire}* wire_reservations;
	stable_slot_arena::StableSlotReservationService{Node}* node_reservations;
	usz reservation_metadata_committed;
	usz staged_graph_bytes;
	// Published quota view. Native workers use only this atomic authority;
	// they never inspect graph arenas while holding host state.
	Atomic{ulong} metadata_available_bytes;
	Atomic{ulong} metadata_published_limit;
	Atomic{uint} metadata_budget_initialized;
	// Diagnostic/conservation ledger for all dynamic charges.
	Atomic{ulong} metadata_dynamic_bytes;
	// Failed cleanup retains the exact reservation handles and graph credit
	// until an owner retry confirms release/unbind. It is never treated as free.
	DeltaNetStageReservation failed_stage_reservation;
	bool failed_stage_reservation_active;
	DeltaNetRetirementRecord[] failed_stage_retirements;
	usz failed_stage_retirements_len;
	usz failed_stage_retirements_capacity;
	usz failed_stage_retirements_bytes;
	usz retirement_slots_reserved;
	DeltaNetRetirementRecord failed_retirement_overflow;
	bool failed_retirement_overflow_active;
	// Failed stage records remain execution-owned until storage/native cleanup
	// succeeds; their generation refs are never guessed or silently discarded.
	bool staging_active;
	// Owns immutable linked kernels/device across host boundaries; no graph lease
	// survives a reduction. Host workers must stop before this session is freed.
	DeltaVulkanSession vulkan_session;
	DeltaVulkanCounters vulkan;
	ulong steps;
	ulong owned_plan_commits;
	String formatted;
	bool initialized;
	bool started;
}

fn bool DeltaNetExecution.init(&self, mitos::DeltaProgram* program,
 DeltaExecutableImage* image, Allocator allocator = mem, uint host_workers = 4)
{
 if (self.initialized) { return false; }
 *self = { .allocator = allocator, .root = INVALID_NET_REF };
 if (!program || !image || !image.entry_initialized || !allocator) { return false; }
 self.metadata = *program;
 self.metadata.types = {};
 clone_runtime_type_registry(&self.metadata.types, &program.types, allocator);
 self.net.init();
 self.initialized = true;
 self.runtime = { .allocator = allocator, .program = &self.metadata, .image = image,
  .net = &self.net, .execution = self, .next_origin = (ulong)1 << 63, .phase_version = 1 };
 self.config = { .max_steps = 10_000_000, .max_nodes = 2_000_000,
  .max_metadata_bytes = 256 * 1024 * 1024, .leaf = &delta_net_rewrite, .leaf_context = &self.runtime,
  .prepare_leaf = &delta_net_prepare_leaf, .trusted_leaf = &delta_net_rewrite,
  .trusted_prepare = &delta_net_prepare_leaf,
  .reserve_arenas = &delta_net_reserve_execution_arenas,
  .arena_reservation_context = self,
  .reserve_core_payload = &delta_net_reserve_execution_core_payload,
  .settle_core_payload = &delta_net_settle_execution_core_payload,
  .core_payload_context = self,
  .reserve_workspace = &delta_net_reserve_execution_workspace,
  .release_workspace = &delta_net_release_execution_workspace,
  .workspace_context = self };
	// Failed-retirement capacity is grown only by Stage.init before mutation.
	if (!self.net.interfaces.try_reserve(1) || !self.net.ports.try_reserve(1))
	{ delta_net_fail(&self.runtime, "could not reserve executable result interface"); return false; }
	self.root = new_interface(&self.net, ROOT, "");
	if (!delta_net_effects_init(&self.runtime)) { return false; }
	if (!self.host.init(&self.runtime, host_workers)) { return false; }
	if (!self.initialize_metadata_budget()) { return false; }
	return delta_net_instantiate(&self.runtime, &image.entry, image.root,
		self.net.interfaces.get_ref(self.root).port);
}

fn usz delta_net_arena_growth_bytes(Net* net, usz nodes, usz ports, usz wires) @private
{
 usz node_bytes = net.nodes.additional_retained_bytes(nodes);
 usz port_bytes = net.ports.additional_retained_bytes(ports);
 usz wire_bytes = net.wires.additional_retained_bytes(wires);
 if (node_bytes == usz::max || port_bytes == usz::max || wire_bytes == usz::max
  || port_bytes > usz::max - node_bytes
  || wire_bytes > usz::max - node_bytes - port_bytes) return usz::max;
 return node_bytes + port_bytes + wire_bytes;
}

fn DeltaReductionStatus delta_net_reserve_execution_arenas(
 Net* net, usz nodes, usz ports, usz wires, void* context
) @private
{
 DeltaNetExecution* execution = (DeltaNetExecution*)context;
 if (!execution || !execution.initialized || net != &execution.net
  || execution.runtime.failed)
 { return DELTA_REDUCTION_RULE_ERROR; }
 usz growth = delta_net_arena_growth_bytes(net, nodes, ports, wires);
 if (growth == usz::max || !execution.try_charge_metadata(growth))
 { return DELTA_REDUCTION_METADATA_LIMIT; }
 bool reserved = net.nodes.try_reserve(nodes) && net.ports.try_reserve(ports)
  && net.wires.try_reserve(wires);
 // Capacity can grow partially even when an allocator refuses a later page.
 // Keep that actual retained growth charged; return only unused admission.
 usz remaining = delta_net_arena_growth_bytes(net, nodes, ports, wires);
 assert(remaining <= growth, "arena reservation cannot increase outstanding growth");
 usz retained = growth - remaining;
 if (remaining) execution.release_metadata_charge(remaining);
 if (retained)
 {
  execution.metadata_dynamic_bytes.sub((ulong)retained);
  assert(retained <= usz::max - execution.published_graph_bytes);
  execution.published_graph_bytes += retained;
 }
 return reserved ? DELTA_REDUCTION_DONE : DELTA_REDUCTION_ALLOCATION_FAILED;
}

fn DeltaReductionStatus delta_net_reserve_execution_core_payload(
 Net* net, usz bytes, void* context
) @private
{
 DeltaNetExecution* execution = (DeltaNetExecution*)context;
 if (!execution || !execution.initialized || net != &execution.net
  || execution.runtime.failed || execution.failed_stage_reservation_active)
 { return DELTA_REDUCTION_RULE_ERROR; }
 // The atomic execution ledger is authoritative even while native workers
 // publish charges. Arena pages and practical Stage payloads have other owners.
 return execution.reserve_stage_graph_budget(bytes)
  ? DELTA_REDUCTION_DONE : DELTA_REDUCTION_METADATA_LIMIT;
}

fn DeltaReductionStatus delta_net_settle_execution_core_payload(
 Net* net, usz bytes, void* context
) @private
{
 DeltaNetExecution* execution = (DeltaNetExecution*)context;
 if (!execution || !execution.initialized || net != &execution.net)
 { return DELTA_REDUCTION_RULE_ERROR; }
 if (execution.release_stage_graph_budget_reconciled(bytes))
 { return DELTA_REDUCTION_DONE; }
 // Ordinary allocation/rule failure settles here after local cleanup. Only a
 // genuine settlement failure transfers its still-charged credit to the
 // existing execution failure owner, preserving any pending reservation handles.
 assert(bytes <= usz::max - execution.failed_stage_reservation.graph_bytes);
 execution.failed_stage_reservation.graph_bytes += bytes;
 execution.failed_stage_reservation_active = true;
 // Preserve any earlier runtime diagnostic and make every subsequent arena
 // admission fail, including allocation-free CPU waves and serial fallback.
 delta_net_fail(&execution.runtime, "Could not settle Delta core rewrite payload");
 return DELTA_REDUCTION_METADATA_LIMIT;
}

fn bool delta_net_reserve_execution_workspace(usz bytes, void* context) @private
{
 DeltaNetExecution* execution = (DeltaNetExecution*)context;
 if (!execution || !execution.initialized || execution.runtime.failed
  || execution.failed_stage_reservation_active) return false;
 return execution.reserve_reservation_budget(bytes);
}

fn void delta_net_release_execution_workspace(usz bytes, void* context) @private
{
 DeltaNetExecution* execution = (DeltaNetExecution*)context;
 execution.release_reservation_budget(bytes);
}

fn mitos::TypeCompatibilityBudget delta_net_type_budget(DeltaNetRuntime* runtime)
{
 return mitos::type_compatibility_budget(&runtime.program.types,
  runtime.execution ? &delta_net_reserve_execution_workspace : null,
  runtime.execution ? &delta_net_release_execution_workspace : null,
  runtime.execution);
}

fn bool DeltaNetExecution.initialize_metadata_budget(&self)
{
	usz host_static = self.host.retained_static_bytes_unlocked();
	usz control_bytes = delta_net_effect_control_bytes(&self.runtime);
	usz graph_bytes;
	if (!replicator_net_owned_bytes(&self.net, &graph_bytes)
		|| host_static > self.config.max_metadata_bytes
		|| control_bytes > self.config.max_metadata_bytes - host_static
		|| graph_bytes > self.config.max_metadata_bytes - host_static - control_bytes) return false;
	self.published_graph_bytes = graph_bytes;
	self.effect_control_bytes = control_bytes;
	self.metadata_available_bytes.store((ulong)(
		self.config.max_metadata_bytes - host_static - control_bytes - graph_bytes));
	self.metadata_published_limit.store((ulong)self.config.max_metadata_bytes);
	self.metadata_budget_initialized.store(1);
	return true;
}

// Configuration changes are coordinator-owned. Workers only see the published
// atomic available quota and therefore never read graph or host registries.
fn bool DeltaNetExecution.sync_metadata_limit(&self)
{
	if (!self.metadata_budget_initialized.load()) return false;
	ulong published = self.metadata_published_limit.load();
	ulong desired = (ulong)self.config.max_metadata_bytes;
	if (published == desired) return true;
	if (desired > published)
	{
		self.metadata_available_bytes.add(desired - published);
	}
	else
	{
		ulong reduction = published - desired;
		ulong current = self.metadata_available_bytes.load();
		for (;;)
		{
			if (current < reduction) return false;
			ulong expected = current;
			if (self.metadata_available_bytes.compare_exchange(
				&expected, current - reduction)) break;
			current = expected;
		}
	}
	self.metadata_published_limit.store(desired);
	return true;

}
fn bool DeltaNetExecution.try_charge_metadata(&self, usz bytes)
{
	if (!self.metadata_budget_initialized.load()
		&& !self.initialize_metadata_budget()) return false;
	if (!bytes || !self.sync_metadata_limit()) return !bytes;
	ulong current = self.metadata_available_bytes.load();
	for (;;)
	{
		if ((ulong)bytes > current) return false;
		ulong expected = current;
		if (self.metadata_available_bytes.compare_exchange(
			&expected, current - (ulong)bytes))
		{
			self.metadata_dynamic_bytes.add((ulong)bytes);
			return true;
		}
		current = expected;
	}
}

// Native workers must use this path exclusively: no graph/storage scan and no
// host/arena lock acquisition. The published quota was prepared by the
// coordinator before the execution became runnable.
fn bool DeltaNetExecution.try_charge_native_metadata(&self, usz bytes)
{
	if (!bytes || !self.metadata_budget_initialized.load()) return !bytes;
	ulong current = self.metadata_available_bytes.load();
	for (;;)
	{
		if ((ulong)bytes > current) return false;
		ulong expected = current;
		if (self.metadata_available_bytes.compare_exchange(
			&expected, current - (ulong)bytes))
		{
			self.metadata_dynamic_bytes.add((ulong)bytes);
			return true;
		}
		current = expected;
	}
}

fn void DeltaNetExecution.release_metadata_charge(&self, usz bytes)
{
	if (!bytes) return;
	self.metadata_dynamic_bytes.sub((ulong)bytes);
	self.metadata_available_bytes.add((ulong)bytes);
}

// Coordinator-owned accounting: callers must hold DeltaNetExecution ownership
// and quiesce graph workers before invoking reservation helpers. Native workers
// remain independent: their byte charges use the same atomic ledger without
// acquiring a host or arena mutex.
fn bool DeltaNetExecution.reserve_reservation_budget(&self, usz bytes)
{
	if (!self.try_charge_metadata(bytes)) return false;
	self.reservation_metadata_committed += bytes;
	return true;
}

fn bool DeltaNetExecution.reserve_precharged_retirement_budget(&self, usz bytes)
{
	if (!self.try_charge_metadata(bytes)) return false;
	self.reservation_metadata_committed += bytes;
	return true;
}

fn bool DeltaNetExecution.reconcile_graph_budget(&self)
{
	usz current;
	if (!replicator_net_owned_bytes(&self.net, &current)) return false;
	if (current > self.published_graph_bytes)
	{
		usz growth = current - self.published_graph_bytes;
		ulong available = self.metadata_available_bytes.load();
		for (;;)
		{
			if ((ulong)growth > available) return false;
			ulong expected = available;
			if (self.metadata_available_bytes.compare_exchange(
				&expected, available - (ulong)growth)) break;
			available = expected;
		}
	}
	else if (self.published_graph_bytes > current)
	{ self.metadata_available_bytes.add(
		(ulong)(self.published_graph_bytes - current)); }
	self.published_graph_bytes = current;
	return true;
}

fn bool DeltaNetExecution.release_stage_graph_budget_reconciled(&self, usz bytes)
{
	usz current;
	if (!replicator_net_owned_bytes(&self.net, &current)) return false;
	// Nested stages and core payloads admit against one ledger but retain
	// separate local credits. Growth can belong to another active owner.
	if (current > self.published_graph_bytes
		&& current - self.published_graph_bytes > self.staged_graph_bytes) return false;
	assert(self.staged_graph_bytes >= bytes, "staged graph budget accounting underflow");
	self.staged_graph_bytes -= bytes;
	self.metadata_dynamic_bytes.sub((ulong)bytes);
	if (current >= self.published_graph_bytes)
	{
		usz growth = current - self.published_graph_bytes;
		usz retained = growth < bytes ? growth : bytes;
		self.published_graph_bytes += retained;
		self.metadata_available_bytes.add((ulong)(bytes - retained));
	}
	else
	{
		self.metadata_available_bytes.add(
			(ulong)bytes + (ulong)(self.published_graph_bytes - current));
		self.published_graph_bytes = current;
	}
	return true;
}

fn void DeltaNetExecution.release_reservation_budget(&self, usz bytes)
{
	assert(self.reservation_metadata_committed >= bytes,
		"reservation budget accounting underflow");
	self.reservation_metadata_committed -= bytes;
	self.release_metadata_charge(bytes);
}

fn bool DeltaNetExecution.reserve_stage_graph_budget(&self, usz bytes)
{
	if (!self.try_charge_metadata(bytes)) return false;
	self.staged_graph_bytes += bytes;
	return true;
}

fn bool DeltaNetExecution.observation_allowed(&self)
{
	return self.initialized && !self.staging_active
		&& !self.failed_stage_reservation_active
		&& !self.failed_retirement_overflow_active
		&& self.failed_stage_retirements_len == 0;
}

fn void DeltaNetExecution.release_stage_graph_budget(
	&self, usz bytes, bool graph_committed = false
)
{
	assert(self.staged_graph_bytes >= bytes, "staged graph budget accounting underflow");
	self.staged_graph_bytes -= bytes;
	if (graph_committed)
	{ self.metadata_dynamic_bytes.sub((ulong)bytes); }
	else
	{ self.release_metadata_charge(bytes); }
}

fn bool DeltaNetExecution.ensure_port_reservations(&self)
{
	if (self.port_reservations) return true;
	usz table_bytes = (usz)stable_slot_arena::StableSlotReservationService{Port}::size
		+ 4 * (usz)stable_slot_arena::StableSlotReservationRecord{Port}::size;
	if (!self.reserve_reservation_budget(table_bytes)) return false;
	stable_slot_arena::StableSlotReservationService{Port}[]? allocation =
		alloc::new_array_try(self.allocator,
			stable_slot_arena::StableSlotReservationService{Port}, 1);
	if (catch allocation)
	{
		self.release_reservation_budget(table_bytes);
		return false;
	}
	stable_slot_arena::StableSlotReservationService{Port}[] storage = allocation;
	stable_slot_arena::StableSlotReservationService{Port}* service = &storage[0];
	if (!service.init(self.allocator, 4, self.config.max_metadata_bytes))
	{
		alloc::free(self.allocator, storage);
		self.release_reservation_budget(table_bytes);
		return false;
	}
	service.metadata_budget_bytes = self.config.max_metadata_bytes;
	self.port_reservations = service;
	return true;
}

fn bool DeltaNetExecution.ensure_wire_reservations(&self)
{
	if (self.wire_reservations) return true;
	usz table_bytes = (usz)stable_slot_arena::StableSlotReservationService{Wire}::size
		+ 4 * (usz)stable_slot_arena::StableSlotReservationRecord{Wire}::size;
	if (!self.reserve_reservation_budget(table_bytes)) return false;
	stable_slot_arena::StableSlotReservationService{Wire}[]? allocation =
		alloc::new_array_try(self.allocator,
			stable_slot_arena::StableSlotReservationService{Wire}, 1);
	if (catch allocation)
	{
		self.release_reservation_budget(table_bytes);
		return false;
	}
	stable_slot_arena::StableSlotReservationService{Wire}[] storage = allocation;
	stable_slot_arena::StableSlotReservationService{Wire}* service = &storage[0];
	if (!service.init(self.allocator, 4, self.config.max_metadata_bytes))
	{
		alloc::free(self.allocator, storage);
		self.release_reservation_budget(table_bytes);
		return false;
	}
	service.metadata_budget_bytes = self.config.max_metadata_bytes;
	self.wire_reservations = service;
	return true;
}

fn bool DeltaNetExecution.ensure_node_reservations(&self)
{
	if (self.node_reservations) return true;
	usz table_bytes = (usz)stable_slot_arena::StableSlotReservationService{Node}::size
		+ 4 * (usz)stable_slot_arena::StableSlotReservationRecord{Node}::size;
	if (!self.reserve_reservation_budget(table_bytes)) return false;
	stable_slot_arena::StableSlotReservationService{Node}[]? allocation =
		alloc::new_array_try(self.allocator,
			stable_slot_arena::StableSlotReservationService{Node}, 1);
	if (catch allocation)
	{
		self.release_reservation_budget(table_bytes);
		return false;
	}
	stable_slot_arena::StableSlotReservationService{Node}[] storage = allocation;
	stable_slot_arena::StableSlotReservationService{Node}* service = &storage[0];
	if (!service.init(self.allocator, 4, self.config.max_metadata_bytes))
	{
		alloc::free(self.allocator, storage);
		self.release_reservation_budget(table_bytes);
		return false;
	}
	service.metadata_budget_bytes = self.config.max_metadata_bytes;
	self.node_reservations = service;
	return true;
}

fn bool DeltaNetExecution.ensure_interface_reservations(&self)
{
	if (self.interface_reservations) return true;
	usz table_bytes = (usz)stable_slot_arena::StableSlotReservationService{InterfacePort}::size
		+ 4 * (usz)stable_slot_arena::StableSlotReservationRecord{InterfacePort}::size;
	if (!self.reserve_reservation_budget(table_bytes)) return false;
	stable_slot_arena::StableSlotReservationService{InterfacePort}[]? allocation =
		alloc::new_array_try(self.allocator,
			stable_slot_arena::StableSlotReservationService{InterfacePort}, 1);
	if (catch allocation)
	{
		self.release_reservation_budget(table_bytes);
		return false;
	}
	stable_slot_arena::StableSlotReservationService{InterfacePort}[] storage = allocation;
	stable_slot_arena::StableSlotReservationService{InterfacePort}* service = &storage[0];
	if (!service.init(self.allocator, 4, self.config.max_metadata_bytes))
	{
		alloc::free(self.allocator, storage);
		self.release_reservation_budget(table_bytes);
		return false;
	}
	service.metadata_budget_bytes = self.config.max_metadata_bytes;
	self.interface_reservations = service;
	return true;
}


fn bool DeltaNetExecution.bind_port_reservation(
	&self, stable_slot_arena::StableSlotArena{Port}* arena,
	usz capacity, stable_slot_arena::StableSlotReservationBinding{Port}* binding
)
{
	if (!arena || !binding || !self.ensure_port_reservations()) return false;
	if (capacity > (usz)sz::max
		/ (usz)stable_slot_arena::StableSlotReservationEntry{Port}::size) return false;
	usz bytes = capacity * (usz)stable_slot_arena::StableSlotReservationEntry{Port}::size;
	if (!self.reserve_reservation_budget(bytes)) return false;
	if (!self.port_reservations.bind_arena(
		arena, capacity, bytes, binding))
	{
		self.release_reservation_budget(bytes);
		return false;
	}
	return true;
}

fn bool DeltaNetExecution.bind_wire_reservation(
	&self, stable_slot_arena::StableSlotArena{Wire}* arena,
	usz capacity, stable_slot_arena::StableSlotReservationBinding{Wire}* binding
)
{
	if (!arena || !binding || !self.ensure_wire_reservations()) return false;
	if (capacity > (usz)sz::max
		/ (usz)stable_slot_arena::StableSlotReservationEntry{Wire}::size) return false;
	usz bytes = capacity * (usz)stable_slot_arena::StableSlotReservationEntry{Wire}::size;
	if (!self.reserve_reservation_budget(bytes)) return false;
	if (!self.wire_reservations.bind_arena(arena, capacity, bytes, binding))
	{
		self.release_reservation_budget(bytes);
		return false;
	}
	return true;
}

fn bool DeltaNetExecution.bind_node_reservation(
	&self, stable_slot_arena::StableSlotArena{Node}* arena,
	usz capacity, stable_slot_arena::StableSlotReservationBinding{Node}* binding
)
{
	if (!arena || !binding || !self.ensure_node_reservations()) return false;
	if (capacity > (usz)sz::max
		/ (usz)stable_slot_arena::StableSlotReservationEntry{Node}::size) return false;
	usz bytes = capacity * (usz)stable_slot_arena::StableSlotReservationEntry{Node}::size;
	if (!self.reserve_reservation_budget(bytes)) return false;
	if (!self.node_reservations.bind_arena(arena, capacity, bytes, binding))
	{
		self.release_reservation_budget(bytes);
		return false;
	}
	return true;
}

fn bool DeltaNetExecution.bind_interface_reservation(
	&self, stable_slot_arena::StableSlotArena{InterfacePort}* arena,
	usz capacity, stable_slot_arena::StableSlotReservationBinding{InterfacePort}* binding
)
{
	if (!arena || !binding || !self.ensure_interface_reservations()) return false;
	if (capacity > (usz)sz::max
		/ (usz)stable_slot_arena::StableSlotReservationEntry{InterfacePort}::size) return false;
	usz bytes = capacity * (usz)stable_slot_arena::StableSlotReservationEntry{InterfacePort}::size;
	if (!self.reserve_reservation_budget(bytes)) return false;
	if (!self.interface_reservations.bind_arena(arena, capacity, bytes, binding))
	{
		self.release_reservation_budget(bytes);
		return false;
	}
	return true;
}
fn bool DeltaNetExecution.unbind_port_reservation(
	&self, stable_slot_arena::StableSlotReservationBinding{Port}* binding
)
{
	if (!self.port_reservations || !binding) return false;
	usz before = self.port_reservations.metadata_bytes;
	if (!self.port_reservations.unbind_arena(binding)) return false;
	self.release_reservation_budget(before - self.port_reservations.metadata_bytes);
	return true;
}

fn bool DeltaNetExecution.unbind_wire_reservation(
	&self, stable_slot_arena::StableSlotReservationBinding{Wire}* binding
)
{
	if (!self.wire_reservations || !binding) return false;
	usz before = self.wire_reservations.metadata_bytes;
	if (!self.wire_reservations.unbind_arena(binding)) return false;
	self.release_reservation_budget(before - self.wire_reservations.metadata_bytes);
	return true;
}

fn bool DeltaNetExecution.unbind_node_reservation(
	&self, stable_slot_arena::StableSlotReservationBinding{Node}* binding
)
{
	if (!self.node_reservations || !binding) return false;
	usz before = self.node_reservations.metadata_bytes;
	if (!self.node_reservations.unbind_arena(binding)) return false;
	self.release_reservation_budget(before - self.node_reservations.metadata_bytes);
	return true;
}

fn bool DeltaNetExecution.unbind_interface_reservation(
	&self, stable_slot_arena::StableSlotReservationBinding{InterfacePort}* binding
)
{
	if (!self.interface_reservations || !binding) return false;
	usz before = self.interface_reservations.metadata_bytes;
	if (!self.interface_reservations.unbind_arena(binding)) return false;
	self.release_reservation_budget(before - self.interface_reservations.metadata_bytes);
	return true;
}


fn void DeltaNetExecution.begin_stage_observation(
	&self, DeltaNetStageReservation* reservation
)
{
	if (!self.net.nodes.has_coordinator())
	{
		self.net.nodes.begin_coordinator();
		reservation.node_coordinator_owned = true;
	}
	self.net.nodes.begin_observation_block();
	if (!self.net.ports.has_coordinator())
	{
		self.net.ports.begin_coordinator();
		reservation.port_coordinator_owned = true;
	}
	self.net.ports.begin_observation_block();
	if (!self.net.wires.has_coordinator())
	{
		self.net.wires.begin_coordinator();
		reservation.wire_coordinator_owned = true;
	}
	self.net.wires.begin_observation_block();
	if (!self.net.interfaces.has_coordinator())
	{
		self.net.interfaces.begin_coordinator();
		reservation.interface_coordinator_owned = true;
	}
	self.net.interfaces.begin_observation_block();
	reservation.observation_blocked = true;
}

fn void DeltaNetExecution.end_stage_observation(
	&self, DeltaNetStageReservation* reservation
)
{
	self.net.interfaces.end_observation_block();
	if (reservation.interface_coordinator_owned)
	{
		self.net.interfaces.end_coordinator();
		reservation.interface_coordinator_owned = false;
	}
	self.net.wires.end_observation_block();
	if (reservation.wire_coordinator_owned)
	{
		self.net.wires.end_coordinator();
		reservation.wire_coordinator_owned = false;
	}
	self.net.ports.end_observation_block();
	if (reservation.port_coordinator_owned)
	{
		self.net.ports.end_coordinator();
		reservation.port_coordinator_owned = false;
	}
	self.net.nodes.end_observation_block();
	if (reservation.node_coordinator_owned)
	{
		self.net.nodes.end_coordinator();
		reservation.node_coordinator_owned = false;
	}
	reservation.observation_blocked = false;
}

fn bool DeltaNetExecution.prepare_stage_reservation(
	&self, usz nodes, usz ports, usz wires, usz graph_bytes,
	DeltaNetStageReservation* out
)
{
	if (self.staging_active || self.failed_stage_reservation_active
		|| !out || out.node_active || out.port_active || out.wire_active
		|| out.node_binding.service || out.port_binding.service || out.wire_binding.service)
	{ return false; }
	if (!self.reserve_stage_graph_budget(graph_bytes)) return false;
	self.staging_active = true;
	self.begin_stage_observation(out);
	out.graph_bytes = graph_bytes;
	out.graph_retained_bytes = graph_bytes;
	out.graph_temporary_bytes = 0;
	out.graph_growth_remaining = 0;
	bool ok = true;
	if (nodes)
	{
		ok = self.bind_node_reservation(&self.net.nodes, 1, &out.node_binding)
			&& self.node_reservations.reserve(&out.node_binding, nodes, &out.nodes);
		out.node_active = ok;
	}
	if (ok && ports)
	{
		ok = self.bind_port_reservation(&self.net.ports, 1, &out.port_binding)
			&& self.port_reservations.reserve(&out.port_binding, ports, &out.ports);
		out.port_active = ok;
	}
	if (ok && wires)
	{
		ok = self.bind_wire_reservation(&self.net.wires, 1, &out.wire_binding)
			&& self.wire_reservations.reserve(&out.wire_binding, wires, &out.wires);
		out.wire_active = ok;
	}
	if (!ok)
	{
		(void)delta_net_stage_reservation_release(&self.runtime, out);
		return false;
	}
	return true;
}

fn bool delta_net_stage_reservation_release(
	DeltaNetRuntime* runtime, DeltaNetStageReservation* reservation
)
{
	if (!runtime || !runtime.execution || !reservation) return false;
	DeltaNetExecution* execution = runtime.execution;
	bool ok = true;
	if (reservation.node_active)
	{
		bool released = execution.node_reservations
			&& execution.node_reservations.release(
				&reservation.node_binding, &reservation.nodes);
		if (released) { reservation.node_active = false; }
		else { ok = false; }
	}
	if (reservation.port_active)
	{
		bool released = execution.port_reservations
			&& execution.port_reservations.release(
				&reservation.port_binding, &reservation.ports);
		if (released) { reservation.port_active = false; }
		else { ok = false; }
	}
	if (reservation.wire_active)
	{
		bool released = execution.wire_reservations
			&& execution.wire_reservations.release(
				&reservation.wire_binding, &reservation.wires);
		if (released) { reservation.wire_active = false; }
		else { ok = false; }
	}
	if (reservation.node_binding.service)
	{
		if (execution.unbind_node_reservation(&reservation.node_binding))
		{ reservation.node_binding = {}; }
		else { ok = false; }
	}
	if (reservation.port_binding.service)
	{
		if (execution.unbind_port_reservation(&reservation.port_binding))
		{ reservation.port_binding = {}; }
		else { ok = false; }
	}
	if (reservation.wire_binding.service)
	{
		if (execution.unbind_wire_reservation(&reservation.wire_binding))
		{ reservation.wire_binding = {}; }
		else { ok = false; }
	}
	if (ok && (reservation.graph_bytes
		|| reservation == &execution.failed_stage_reservation))
	{
		if (execution.release_stage_graph_budget_reconciled(reservation.graph_bytes))
		{ reservation.graph_bytes = 0; }
		else { ok = false; }
	}
	if (!ok)
	{
		if (reservation != &execution.failed_stage_reservation)
		{ execution.failed_stage_reservation = *reservation; }
		execution.failed_stage_reservation_active = true;
		// Retain all remaining credits and the observer lease. The original
		// runtime diagnostic remains authoritative; cleanup reports only state.
		return false;
	}
	if (reservation.observation_blocked)
	{ execution.end_stage_observation(reservation); }
	execution.staging_active = false;
	if (reservation == &execution.failed_stage_reservation)
	{
		execution.failed_stage_reservation = {};
		execution.failed_stage_reservation_active = false;
	}
	return true;
}

fn bool DeltaNetExecution.retry_failed_stage_cleanup(&self)
{
	if (self.failed_stage_reservation_active
		&& !delta_net_stage_reservation_release(
			&self.runtime, &self.failed_stage_reservation))
	{ return false; }
	return self.retry_failed_stage_retirements();
}
fn bool DeltaNetExecution.ensure_failed_retirement_capacity(&self, usz required)
{
	if (required <= self.failed_stage_retirements_capacity) { return true; }
	if (required > (usz)sz::max / (usz)DeltaNetRetirementRecord::size) { return false; }
	usz bytes = required * (usz)DeltaNetRetirementRecord::size;
	if (bytes < self.failed_stage_retirements_bytes) { return false; }
	// Replacement briefly owns both arrays; the old backing remains charged
	// until its records have transferred and its allocation has been freed.
	if (!self.reserve_precharged_retirement_budget(bytes)) { return false; }
	DeltaNetRetirementRecord[]? records =
		alloc::new_array_try(self.allocator, DeltaNetRetirementRecord, (sz)required);
	if (catch records)
	{
		self.release_reservation_budget(bytes);
		return false;
	}
	if (self.failed_stage_retirements)
	{
		records[..self.failed_stage_retirements_len] =
			self.failed_stage_retirements[..self.failed_stage_retirements_len];
		alloc::free(self.allocator, self.failed_stage_retirements);
		self.release_reservation_budget(self.failed_stage_retirements_bytes);
	}
	self.failed_stage_retirements = records;
	self.failed_stage_retirements_capacity = required;
	self.failed_stage_retirements_bytes = bytes;
	return true;
}

fn bool DeltaNetExecution.retain_failed_retirement(
	&self, NetRef reference, DeltaNetRetirementStatus status
)
{
	DeltaNetRetirementRecord record = {
		.reference = reference, .status = status, .claimed = false,
	};
	if (self.failed_stage_retirements
		&& self.failed_stage_retirements_len < self.failed_stage_retirements_capacity)
	{
		self.failed_stage_retirements[self.failed_stage_retirements_len++] = record;
		return true;
	}
	if (self.failed_retirement_overflow_active) return false;
	self.failed_retirement_overflow = record;
	self.failed_retirement_overflow_active = true;
	return true;
}

fn bool delta_net_destroy_checked(
	DeltaNetRuntime* runtime, DeltaNetStage* stage, NetRef reference
)
{
	if (destroy_node(runtime.net, reference))
	{
		return stage || !runtime.execution || runtime.execution.reconcile_graph_budget();
	}
	bool retained = stage
		? stage.record_failed_retirement(reference, DELTA_RETIREMENT_STORAGE_PENDING)
		: runtime.execution
			&& runtime.execution.retain_failed_retirement(
				reference, DELTA_RETIREMENT_STORAGE_PENDING);
	if (!retained) { delta_net_fail(runtime, "Could not retain failed node cleanup"); }
	return false;
}

fn bool DeltaNetExecution.retry_failed_stage_retirements(&self)
{
	if (self.failed_retirement_overflow_active)
	{
		DeltaNetRetirementRecord* record = &self.failed_retirement_overflow;
		if (record.status == DELTA_RETIREMENT_STALE_GENERATION
			|| !self.net.nodes.contains_ref(record.reference))
		{
			record.status = DELTA_RETIREMENT_STALE_GENERATION;
			return false;
		}
		if (record.claimed
			&& self.net.nodes.state_of(record.reference)
				== SLOT_STATE_LIVE)
		{ record.claimed = false; }
		if (!destroy_node_with_claim(&self.net, record.reference, record.claimed))
		{ return false; }
		self.failed_retirement_overflow_active = false;
	}
	while (self.failed_stage_retirements_len)
	{
		usz index = self.failed_stage_retirements_len - 1;
		DeltaNetRetirementRecord* record = &self.failed_stage_retirements[index];
		if (record.status == DELTA_RETIREMENT_STALE_GENERATION)
		{ return false; }
		if (!self.net.nodes.contains_ref(record.reference))
		{
			record.status = DELTA_RETIREMENT_STALE_GENERATION;
			return false;
		}
		if (record.claimed
			&& self.net.nodes.state_of(record.reference)
				== SLOT_STATE_LIVE)
		{ record.claimed = false; }
		if (!destroy_node_with_claim(&self.net, record.reference, record.claimed))
		{ return false; }
		self.failed_stage_retirements_len = index;
	}
	return self.reconcile_graph_budget();
}

// Select Vulkan once, before any drive can publish work. Shader storage is
fn bool DeltaNetExecution.init_vulkan(&self, uint[] spirv, uint device_index = uint::max)
{
 if (!self.initialized || self.started || self.vulkan_session.owner
  || self.runtime.net != &self.net || self.runtime.program != &self.metadata)
 { return false; }

 char[512] message;
 int status = self.vulkan_session.init(spirv, device_index, message[..]);
 if (!status) { return true; }
 usz length = 0; while (length < message.len && message[length]) length++;
 delta_net_fail(&self.runtime, (String)message[:length]);
 return false;
}


// A device checkpoint may expose a native request, never a CPU language rule.
fn bool delta_net_publish_device_boundary(DeltaNetExecution* self) @private
{
 if (self.reduction.status != DELTA_REDUCTION_BLOCKED
  || !self.net.nodes.contains_ref(self.vulkan.boundary)) { return false; }
 Node* node = self.net.nodes.get_ref(self.vulkan.boundary);
 if (node.type != NET_OPERATION_AGENT
  || node.agent.practical.descriptor >= self.runtime.image.operations.len) { return false; }
 PracticalAgent* operation = &node.agent.practical;
 DeltaNetOperation* metadata = &self.runtime.image.operations[operation.descriptor];
 if (metadata.kind != NET_PERFORM || metadata.internal
  || operation.auxiliaries.len != (sz)metadata.arity + 2) { return false; }
 foreach (argument : operation.auxiliaries[:metadata.arity])
 {
  DeltaNetReadiness readiness = delta_net_ready(&self.runtime,
   delta_net_value_at(&self.net, argument));
  if (readiness != DELTA_NET_READY) return false;
 }
 if (delta_net_request_count(&self.runtime)
  && !delta_host_prepare(&self.runtime, self.vulkan.boundary, true)) { return false; }
 DeltaLeafResult probe = delta_net_perform_rule(&self.runtime, self.vulkan.boundary, false, true);
 if (probe.status == DELTA_LEAF_REWRITE)
 {
  if (self.steps >= self.config.max_steps)
  {
   delta_vk_error(&self.reduction, DELTA_REDUCTION_STEP_LIMIT, "Delta rewrite step budget exhausted");
   return false;
  }
  probe = delta_net_perform_rule(&self.runtime, self.vulkan.boundary, true, true);
  if (probe.status == DELTA_LEAF_REWRITE)
  {
   self.steps++;
   self.reduction.steps++;
   return true;
  }
 }
 if (probe.status == DELTA_LEAF_ERROR)
 { delta_vk_error(&self.reduction, DELTA_REDUCTION_RULE_ERROR, probe.diagnostic); }
 return false;
}

fn bool delta_net_deliver_mutation(Net* net, DeltaMutationChange* change, void* context) @private
{
	DeltaNetExecution* execution = (DeltaNetExecution*)context;
	assert(net == &execution.net);
	// Nested cleanup may close the runtime after a nominal leaf result was built.
	if (execution.runtime.failed) { change.successful = false; }
	// D05 records exact affected waiter updates only for successful
	// publications, before forwarding the borrowed journal entry. A refused
	// queue admission refuses the journal record too, so retry redelivers and
	// note_mutation dedups the exact identity: no loss, no duplicate.
	if (change.successful && execution.work.allocator && !execution.work.note_mutation(change)) return false;
	return !execution.mutation_sink
	 || execution.mutation_sink(net, change, execution.mutation_context);
}

fn bool DeltaNetExecution.drain_mutations(&self)
{
 if (!self.mutations_initialized) { return true; }
 if (!self.initialized || self.runtime.net != &self.net
  || self.mutations.active || self.mutations.draining
  || self.config.mutation_sink != self.mutation_sink
  || self.config.mutation_context != self.mutation_context) { return false; }
 // D04: sweep dead seed waiters once, only after the journal fully drains.
 // Refused or half-drained delivery retains pending records for retry, so
 // sweeping earlier would drop waiters the redelivered change still needs.
 // A failed sweep fails the drain; the journal stays quiescent and the sweep
 // can be retried at the next drain.
 if (!self.mutations.drain(&delta_net_deliver_mutation, self)) return false;
 if (self.mutations.active || self.mutations.draining || self.mutations.pending_count) return false;
 if (self.work.allocator)
 {
  usz removed = 0;
  if (!self.work.sweep_waiters(self.runtime.phase_version, self.metadata.types.epoch, &removed)) return false;
 }
 return true;
}

fn bool DeltaNetExecution.initialize_mutations(&self)
{
 if ((!self.config.mutation_sink && !self.work_requested) || self.mutations_initialized) { return true; }
 if (!self.mutations.init(&self.net, self.allocator, &delta_net_reserve_execution_workspace,
  &delta_net_release_execution_workspace, self)) { return false; }
 self.mutation_sink = self.config.mutation_sink;
 self.mutation_context = self.config.mutation_context;
 self.mutations_initialized = true;
 return true;
}

// Build the initial demanded-work snapshot without running a graph rewrite.
// D04 will maintain subscriptions; until then any graph publication makes this
// snapshot explicitly stale rather than silently reusing its initial frontier.
fn bool DeltaNetExecution.seed_work(&self)
{
 if (!self.initialized || self.runtime.failed || self.host.started
  || self.staging_active || self.failed_stage_reservation_active
  || self.failed_stage_retirements_len || self.failed_retirement_overflow_active
  || self.runtime.net != &self.net || self.runtime.program != &self.metadata
  || self.vulkan_session.owner || self.config.leaf != &delta_net_rewrite
  || self.config.trusted_leaf != &delta_net_rewrite
  || self.config.leaf_context != &self.runtime
  || self.config.prepare_leaf != &delta_net_prepare_leaf
  || self.config.trusted_prepare != &delta_net_prepare_leaf
  || self.config.mutation_journal && self.config.mutation_journal != &self.mutations)
 { return false; }
	if (self.work.allocator) { return self.work.valid(self.work.authority.token); }
	// A refused seed must not latch work_requested or leave an internally
	// created journal behind: later ordinary drive must behave as if this
	// call never happened. An externally initialized journal or a user
	// mutation sink is never torn down here.
	bool internal_journal = !self.mutations_initialized && !self.config.mutation_sink;
	self.work_requested = true;
	self.config.phase_version = self.runtime.phase_version;
	self.config.metadata_version = self.metadata.types.epoch;
	if (!self.config.phase_version || !self.config.metadata_version) return false;
	self.work.execution = self;
	if (!self.initialize_mutations() || !self.drain_mutations()
		|| !self.work.init(&self.net, self.root, &self.mutations, &self.config, self.allocator))
	{
		if (!self.work.allocator) self.work = {};
		if (internal_journal && self.mutations_initialized)
		{
			self.mutations.cancel();
			self.mutations.deinit();
			self.mutations_initialized = false;
			self.mutation_sink = null;
			self.mutation_context = null;
		}
		self.work_requested = false;
		return false;
	}
	return true;
}
// Refresh affected demanded boundaries only after a successful publication.
// Descriptors choose owned preparation; the reference traversal still decides
// when that incoming port may execute and applies its ordinary admission rules.
fn DeltaReductionStatus delta_net_prepare_owned_turn(Net* net, void* context) @private
{
	DeltaNetExecution* execution = (DeltaNetExecution*)context;
	if (!execution || net != &execution.net) return DELTA_REDUCTION_INVALID_NET;
	DeltaOwnedLaneState* state = delta_owned_lane_state(&execution.runtime);
	if (!state || !execution.work.allocator) return DELTA_REDUCTION_RULE_ERROR;
	// This route admits only the stock metadata-only callbacks, just like the
	// CPU preparation frontier. Hold one lease for the drained graph snapshot
	// instead of locking each arena lookup independently.
	delta_serial_coordinator_begin(net);
	defer delta_serial_coordinator_end(net);
	DeltaReductionConfig config = *state.outer_config;
	config.phase_version = execution.runtime.phase_version;
	config.metadata_version = execution.metadata.types.epoch;
	config.coordinator_prepare = null;
	config.coordinator_context = null;
	if (!execution.work.refresh_affected(execution.root, &config))
	{ return execution.work.failure; }
	DeltaWorkToken token = execution.work.issued;
	if (!execution.work.valid(token)) return DELTA_REDUCTION_INVALID_NET;
	execution.config.phase_version = config.phase_version;
	execution.config.metadata_version = config.metadata_version;
	return DELTA_REDUCTION_DONE;
}


// Native callbacks publish service state only. A coordinator pump owns any
// disconnected result construction, rooted resume and deferred stage disposal.
fn DeltaReductionStatus DeltaNetExecution.pump_mutations(&self, bool* progress)
{
 if (!self.mutations_initialized
  || (!delta_net_request_count(&self.runtime) && !self.host.has_work()))
 {
  *progress = self.host.pump() || *progress;
  return self.runtime.failed ? DELTA_REDUCTION_RULE_ERROR : DELTA_REDUCTION_DONE;
 }
 if (!self.drain_mutations())
 { return self.runtime.failed ? DELTA_REDUCTION_RULE_ERROR : DELTA_REDUCTION_BLOCKED; }
 if (!self.mutations.begin()) { return self.mutations.failure; }
 *progress = self.host.pump() || *progress;
 bool successful = !self.runtime.failed;
 if (successful && self.mutations.has_changes())
 {
  successful = delta_serial_checkpoint(&self.net, self.root, &self.config, &self.reduction, 0);
  if (!successful) { delta_net_fail(&self.runtime, self.reduction.diagnostic); }
 }
 bool finished = self.mutations.finish(successful);
 assert(finished, "Coordinator pump must finish its admitted mutation batch");
 bool delivered = self.drain_mutations();
 if (!successful) { return DELTA_REDUCTION_RULE_ERROR; }
 return delivered ? DELTA_REDUCTION_DONE : DELTA_REDUCTION_BLOCKED;
}

// wait_native waits for bounded synchronous workers, but never waits forever on
// an externally retained completion. false never waits for native workers.
fn DeltaReductionStatus DeltaNetExecution.drive(&self, bool wait_native = true)
{
 if (!self.initialized || self.runtime.failed || self.staging_active
  || self.failed_stage_reservation_active || self.failed_stage_retirements_len
  || self.runtime.net != &self.net
  || self.runtime.program != &self.metadata
  || self.host.runtime != &self.runtime
  || self.config.reserve_workspace && !self.config.release_workspace
  || !self.config.reserve_workspace && self.config.release_workspace)
 { return DELTA_REDUCTION_RULE_ERROR; }
 if (self.mutations_initialized && (self.mutations.active || self.mutations.draining
  || self.config.mutation_sink != self.mutation_sink
  || self.config.mutation_context != self.mutation_context))
 { return DELTA_REDUCTION_RULE_ERROR; }
 if (self.config.mutation_journal
  && (!self.config.mutation_sink || self.config.mutation_journal != &self.mutations))
 { return DELTA_REDUCTION_RULE_ERROR; }
if (self.work.allocator
  && (self.config.phase_version != self.runtime.phase_version
   || self.config.metadata_version != self.metadata.types.epoch)) { return DELTA_REDUCTION_RULE_ERROR; }
 if ((self.config.mutation_sink || self.work_requested) && (self.vulkan_session.owner
  || self.config.leaf != &delta_net_rewrite || self.config.trusted_leaf != &delta_net_rewrite
  || self.config.leaf_context != &self.runtime
  || self.config.prepare_leaf != &delta_net_prepare_leaf))
 {
  self.reduction.status = DELTA_REDUCTION_RULE_ERROR;
  self.reduction.diagnostic = "Mutation observation requires the owned host graph reducer; indexed observation is not implemented";
  return DELTA_REDUCTION_RULE_ERROR;
 }
 delta_net_free_string_bytes(&self.runtime, (char[])self.formatted);
 self.formatted = {};
 self.reduction.deinit();
 if (!self.initialize_mutations()) { return self.mutations.failure; }
 if (!self.drain_mutations()) { return DELTA_REDUCTION_BLOCKED; }
	// The serial reference and configured JIT/Vulkan/custom callbacks keep
	// their own reducer contracts. Only the integrated CPU route adopts work.
	bool owned_host = !self.vulkan_session.owner && self.config.workers != 1
		&& self.config.leaf == &delta_net_rewrite
		&& self.config.prepare_leaf == &delta_net_prepare_leaf
		&& self.config.trusted_leaf == self.config.leaf
		&& self.config.trusted_prepare == self.config.prepare_leaf
		&& !self.config.coordinator_prepare && delta_plan_image_has_arithmetic(&self.runtime);
	if (owned_host && !self.work.allocator && !self.seed_work())
	{
		return self.work.failure == DELTA_REDUCTION_DONE
			? DELTA_REDUCTION_RULE_ERROR : self.work.failure;
	}
 usz host_bytes = self.host.retained_bytes();
 if (host_bytes >= self.config.max_metadata_bytes
  || self.effect_control_bytes > self.config.max_metadata_bytes - host_bytes
  || self.reservation_metadata_committed >=
   self.config.max_metadata_bytes - host_bytes - self.effect_control_bytes)
 { return DELTA_REDUCTION_METADATA_LIMIT; }
 if (!self.host.start())
 { delta_net_fail(&self.runtime, "Could not start bounded native host workers"); return DELTA_REDUCTION_RULE_ERROR; }
 for (;;)
 {
  bool progress = false;
  DeltaReductionStatus pumped = self.pump_mutations(&progress);
  if (pumped != DELTA_REDUCTION_DONE) { return pumped; }
  self.reduction.deinit();
  DeltaReductionConfig config = self.config;
  if (self.mutations_initialized)
  {
   config.mutation_journal = &self.mutations;
   config.mutation_sink = &delta_net_deliver_mutation;
   config.trusted_mutation_sink = self.mutation_sink ? null : &delta_net_deliver_mutation;
   config.mutation_context = self;
  }
  config.max_steps = self.steps < config.max_steps ? config.max_steps - self.steps : 0;
  host_bytes = self.host.retained_bytes();
  if (host_bytes >= config.max_metadata_bytes
   || self.effect_control_bytes > config.max_metadata_bytes - host_bytes
   || self.reservation_metadata_committed >=
    config.max_metadata_bytes - host_bytes - self.effect_control_bytes)
  { return DELTA_REDUCTION_METADATA_LIMIT; }
  config.max_metadata_bytes -= host_bytes + self.effect_control_bytes
   + self.reservation_metadata_committed;
  if (self.vulkan_session.owner)
  {
   DeltaVulkanCounters batch;
   self.reduction = delta_reduce_net_vulkan(&self.vulkan_session, &self.runtime,
    self.root, config, &batch, self.allocator);
   self.vulkan.accumulate(&batch);
  }
	else if (owned_host)
	{
		DeltaOwnedLaneState state = { .work = &self.work };
		config.coordinator_prepare = &delta_net_prepare_owned_turn;
		config.coordinator_context = self;
		self.reduction = delta_owned_lane_reduce(&self.runtime, self.root,
			&config, &state, self.allocator);
		self.owned_plan_commits += state.owned_plan_commits;
	}
  else
  {
   self.reduction = config.workers == 1
    ? delta_reduce_net(&self.net, self.root, config, self.allocator)
    : delta_reduce_net_cpu(&self.net, self.root, config, self.allocator);
  }
  self.steps += self.reduction.steps;
  if (self.vulkan_session.owner) { progress = delta_net_publish_device_boundary(self) || progress; }
  pumped = self.pump_mutations(&progress);
  if (self.runtime.failed) { return DELTA_REDUCTION_RULE_ERROR; }
  if (pumped != DELTA_REDUCTION_DONE)
  {
   if (self.reduction.status != DELTA_REDUCTION_DONE
    && self.reduction.status != DELTA_REDUCTION_BLOCKED) { return self.reduction.status; }
   return pumped;
  }
  bool deferred_device_error = self.vulkan_session.owner != null
   && self.vulkan.state == 4 && self.reduction.status == DELTA_REDUCTION_RULE_ERROR
   && (delta_net_request_count(&self.runtime) || self.host.has_work());
  if (self.reduction.status != DELTA_REDUCTION_DONE
   && self.reduction.status != DELTA_REDUCTION_BLOCKED && !deferred_device_error)
  { return self.reduction.status; }
  if (!self.drain_mutations()) { return DELTA_REDUCTION_BLOCKED; }
  if (self.reduction.status == DELTA_REDUCTION_DONE
   && !delta_net_request_count(&self.runtime) && !self.host.has_work())
  {
   NetRef value = delta_net_value_at(&self.net, self.net.interfaces.get_ref(self.root).port);
   self.formatted = delta_net_format_value(&self.runtime, value);
   return self.runtime.failed ? DELTA_REDUCTION_RULE_ERROR : DELTA_REDUCTION_DONE;
  }
  if (progress) { continue; }
  if (!wait_native) { return DELTA_REDUCTION_BLOCKED; }
  self.host.mutex.lock();
  bool running = self.host.counters.inflight != 0;
  bool ready;
  DeltaHostJob* oldest;
  foreach (&job : self.host.jobs)
  {
   if (job.state == HOST_JOB_QUEUED && delta_host_next_job(&self.host, job.binding.contract.worker,
    job.binding.contract.affinity == HOST_COORDINATOR)) { running = true; }
   if (job.state != HOST_JOB_FREE && (!oldest || job.request.token.sequence < oldest.request.token.sequence)) { oldest = job; }
  }
  if (oldest && oldest.state == HOST_JOB_COMPLETE)
  {
   ready = true;
   foreach (&request : self.runtime.effects.requests)
   { if (request.active && request.token.sequence < oldest.request.token.sequence) { ready = false; break; } }
  }
  if (running && !ready) { self.host.completed.wait(&self.host.mutex); }
  self.host.mutex.unlock();
  if (!running && !ready) { return DELTA_REDUCTION_BLOCKED; }
 }
}

fn bool DeltaNetExecution.deinit(&self)
{
 if (!self.allocator) { return true; }
 if (self.runtime.owned_lane_context) { return false; }
 if (self.mutations_initialized && (self.mutations.active || self.mutations.draining))
 { return false; }
 if (self.failed_stage_reservation_active
  || self.failed_stage_retirements_len
  || self.failed_retirement_overflow_active) { return false; }
 if (self.initialized && self.staging_active) { return false; }
 if (self.initialized && (self.runtime.net != &self.net || self.runtime.program != &self.metadata))
 { return false; }
 if (self.vulkan_session.owner && self.vulkan_session.owner != &self.vulkan_session)
 { return false; }
 if (!self.host.shutdown()) { return false; }
 if (!self.vulkan_session.deinit()) { return false; }
 if (!self.work.deinit()) { return false; }
 if (self.mutations_initialized)
 {
  if (!self.mutations.cancel() || !self.mutations.deinit()) { return false; }
  self.mutations_initialized = false;
 }
 if (self.initialized)
 {
  delta_net_effects_deinit(&self.runtime);
  if (self.interface_reservations)
  {
   usz table_bytes = (usz)stable_slot_arena::StableSlotReservationService{InterfacePort}::size
    + 4 * (usz)stable_slot_arena::StableSlotReservationRecord{InterfacePort}::size;
   self.interface_reservations.free();
   alloc::free(self.allocator, self.interface_reservations);
   self.release_reservation_budget(table_bytes);
  }
  if (self.node_reservations)
  {
   usz table_bytes = (usz)stable_slot_arena::StableSlotReservationService{Node}::size
    + 4 * (usz)stable_slot_arena::StableSlotReservationRecord{Node}::size;
   self.node_reservations.free();
   alloc::free(self.allocator, self.node_reservations);
   self.release_reservation_budget(table_bytes);
  }
  if (self.wire_reservations)
  {
   usz table_bytes = (usz)stable_slot_arena::StableSlotReservationService{Wire}::size
    + 4 * (usz)stable_slot_arena::StableSlotReservationRecord{Wire}::size;
   self.wire_reservations.free();
   alloc::free(self.allocator, self.wire_reservations);
   self.release_reservation_budget(table_bytes);
  }
  if (self.port_reservations)
  {
   usz table_bytes = (usz)stable_slot_arena::StableSlotReservationService{Port}::size
    + 4 * (usz)stable_slot_arena::StableSlotReservationRecord{Port}::size;
   self.port_reservations.free();
   alloc::free(self.allocator, self.port_reservations);
   self.release_reservation_budget(table_bytes);
  }
  if (self.failed_stage_retirements)
  {
   alloc::free(self.allocator, self.failed_stage_retirements);
   self.release_reservation_budget(self.failed_stage_retirements_bytes);
   self.failed_stage_retirements = {};
   self.failed_stage_retirements_bytes = 0;
  }
  if (self.net.nodes.allocator) { self.net.free(); }
  self.metadata.types.deinit();
  self.runtime.diagnostic.deinit();
 }
 self.reduction.deinit();
 if (self.formatted.ptr) { delta_net_free_string_bytes(&self.runtime, (char[])self.formatted); }
 *self = {};
 return true;
}
