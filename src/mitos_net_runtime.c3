module delta_net_abstract_machine;

import delta_net_abstract_machine::mitos;
import delta_net_abstract_machine::mitos_storage;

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
 NetRef call = stage.keep(delta_net_new_agent(runtime, NET_OPERATION_AGENT, ports, 0, 0, signature.call_operation));
 if (call != INVALID_NET_REF) { net.nodes.get_ref(call).agent.practical.semantic_id = signature.span; }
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
 NetRef value_binding = stage.keep(delta_net_new_replicator(runtime, 1, CHILD, 1));
 NetRef handler_binding = stage.keep(delta_net_new_replicator(runtime, 1, CHILD, 1));
 NetRef first = stage.keep(delta_net_new_fan(runtime));
 NetRef second = stage.keep(delta_net_new_fan(runtime));
 NetRef box = stage.keep(delta_net_new_agent(runtime, NET_FUNCTION_AGENT, 1,
  (uint)mitos::TYPE_ID_FUNCTION, 0, runtime.image.continuation_signature));
 if (runtime.failed || !net.wires.try_reserve(7))
 { delta_net_fail(runtime, "could not reserve continuation wiring"); return INVALID_NET_REF; }
 Fan* value = &net.nodes.get_ref(first).agent.fan;
 Fan* handler = &net.nodes.get_ref(second).agent.fan;
 connect(net, net.nodes.get_ref(box).agent.practical.auxiliaries[0], value.principal);
 connect(net, value.left, handler.principal);
 connect(net, handler.left, op.principal);
 Replicator* value_shift = &net.nodes.get_ref(value_binding).agent.replicator;
 Replicator* handler_shift = &net.nodes.get_ref(handler_binding).agent.replicator;
 net.ports.get_ref(value_shift.auxiliaries[0]).slot.properties.value.delta_level = -1;
 net.ports.get_ref(handler_shift.auxiliaries[0]).slot.properties.value.delta_level = -1;
 connect(net, value.right, value_shift.principal);
 connect(net, value_shift.auxiliaries[0], op.auxiliaries[value_slot]);
 connect(net, handler.right, handler_shift.principal);
 connect(net, handler_shift.auxiliaries[0], op.auxiliaries[handler_slot]);
 return box;
}

fn NetRef delta_net_stage_identity(DeltaNetRuntime* runtime, DeltaNetStage* stage, NetRef* value_port = null)
{
 Net* net = runtime.net;
 NetRef first = stage.keep(delta_net_new_fan(runtime));
 NetRef second = stage.keep(delta_net_new_fan(runtime));
 NetRef eraser = stage.keep(delta_net_new_eraser(runtime));
 NetRef binding = stage.keep(delta_net_new_replicator(runtime, 1, CHILD, 1));
 NetRef box = stage.keep(delta_net_new_agent(runtime, NET_FUNCTION_AGENT, 1,
  (uint)mitos::TYPE_ID_FUNCTION, 0, runtime.image.continuation_signature));
 if (runtime.failed || !net.wires.try_reserve(5))
 { delta_net_fail(runtime, "could not reserve identity wiring"); return INVALID_NET_REF; }
 Fan* value = &net.nodes.get_ref(first).agent.fan;
 Fan* handler = &net.nodes.get_ref(second).agent.fan;
 connect(net, net.nodes.get_ref(box).agent.practical.auxiliaries[0], value.principal);
 connect(net, value.left, handler.principal);
 Replicator* shift = &net.nodes.get_ref(binding).agent.replicator;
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
 NetRef[]? allocation = alloc::new_array_try(runtime.allocator, NetRef, (sz)count);
 if (catch allocation) { delta_net_fail(runtime, "could not allocate template port mapping"); return false; }
 NetRef[] ports = allocation;
 defer alloc::free(runtime.allocator, ports);
 foreach (&port : ports) { *port = INVALID_NET_REF; }
 ports[prototype.interfaces.get_ref(root).port.id] = destination;
 if (!net.nodes.try_reserve(prototype.nodes.live_count)
  || !net.ports.try_reserve(prototype.ports.live_count)
  || !net.wires.try_reserve(prototype.wires.live_count))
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
   copy = stage.keep(delta_net_new_fan(runtime,
    prototype.ports.get_ref(source.agent.fan.principal).polarity));
   if (copy == INVALID_NET_REF) { return false; }
   ports[source.agent.fan.left.id] = net.nodes.get_ref(copy).agent.fan.left;
   ports[source.agent.fan.right.id] = net.nodes.get_ref(copy).agent.fan.right;
  case ERASER:
   copy = stage.keep(delta_net_new_eraser(runtime,
    prototype.ports.get_ref(source.agent.eraser.principal).polarity));
  case REPLICATOR:
   Replicator* rep = &source.agent.replicator;
   copy = stage.keep(delta_net_new_replicator(runtime, (usz)rep.auxiliaries.len,
    prototype.ports.get_ref(rep.principal).polarity, rep.delta_level, rep.observable, rep.origin));
   if (copy == INVALID_NET_REF) { return false; }
   net.nodes.get_ref(copy).agent.replicator.status = rep.status;
   old_aux = rep.auxiliaries;
   new_aux = net.nodes.get_ref(copy).agent.replicator.auxiliaries;
  default:
   if (!is_practical_agent_type(source.type)
    || source.agent.practical.storage != mitos_storage::INVALID_STORAGE_HANDLE)
   { delta_net_fail(runtime, "executable templates cannot contain live storage authority"); return false; }
   PracticalAgent* data = &source.agent.practical;
   copy = stage.keep(delta_net_new_agent(runtime, source.type, (usz)data.auxiliaries.len,
    data.type_id, data.payload, data.descriptor));
   if (copy == INVALID_NET_REF) { return false; }
   PracticalAgent* target = &net.nodes.get_ref(copy).agent.practical;
   NetRef principal = target.principal;
   new_aux = target.auxiliaries;
   old_aux = data.auxiliaries;
   *target = *data;
   target.principal = principal;
   target.auxiliaries = new_aux;
   target.text = "";
   target.owns_text = false;
   if (data.text.len)
   {
    char[]? text_allocation = alloc::new_array_try(mem, char, data.text.len);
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
  connect(net, ports[wire.a.id], ports[wire.b.id]);
 }
 return true;
}

fn bool delta_net_instantiate(DeltaNetRuntime* runtime, Net* prototype, NetRef root, NetRef destination)
{
 DeltaNetStage stage;
 if (!stage.init(runtime, prototype.nodes.live_count)) { return false; }
 defer stage.deinit();
 if (!delta_net_stage_template(runtime, &stage, prototype, root, destination)) { return false; }
 stage.committed = true;
 return true;
}

fn DeltaLeafResult delta_net_demand_rule(DeltaNetRuntime* runtime, NetRef reference, bool commit)
{
 Net* net = runtime.net;
 PracticalAgent* demand = &net.nodes.get_ref(reference).agent.practical;
 if (demand.auxiliaries.len != 1)
 { return delta_net_rule_error(runtime, "malformed executable demand boundary"); }
 NetRef value = delta_net_value_at(net, demand.principal);
 usz remaining = DELTA_NET_MAX_READ_NODES;
 if (!delta_net_ready(net, value, &remaining)) { return delta_net_blocked(demand.principal); }
 if (commit)
 {
  splice(net, demand.principal, demand.auxiliaries[0]);
  destroy_node(net, reference);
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
  if (!mitos::unify_method_pattern(&runtime.program.types, pattern, actual[index],
   bindings, binding_count, &conflict))
  {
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
  usz remaining = DELTA_NET_MAX_READ_NODES;
  if (!delta_net_ready(net, delta_net_value_at(net, port), &remaining)) { return delta_net_blocked(port); }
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
 NetRef[1024] provenance_values;
 usz provenance_count = 0;
 if (!signature.internal)
 {
  foreach (port : operation.auxiliaries[:(sz)operands])
  { provenance_values[provenance_count++] = delta_net_value_at(net, port); }
  foreach (port : box.auxiliaries[1..])
  { provenance_values[provenance_count++] = delta_net_value_at(net, port); }
 }
 sz coordinates = delta_net_result_assignment_count(runtime, provenance_values[:(sz)provenance_count]);
 if (coordinates < 0) { return delta_net_rule_error(runtime, runtime.diagnostic.message, span); }
 usz staging = applications * 2 + (usz)signature.type_variables.len + 6 + (usz)coordinates;
 DeltaLeafResult result = { .status = DELTA_LEAF_REWRITE, .demand_port = INVALID_NET_REF,
  .nodes = staging, .ports = staging * 4, .wires = staging * 4,
  .payload_bytes = staging * (usz)NetRef::size * 8,
  .parallel_prepare = delta_net_prepare_leaf(net, operation.principal, runtime) };
 if (!commit) { return result; }
 mitos::TypeBinding[mitos::MITOS_MAX_METHOD_VARIABLES] bindings;
 usz binding_count = 0;
 mitos::TypeId[1024] actual_types;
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
 NetRef[1024] calls;
 NetRef[1024] arguments;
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
  net.ports.get_ref(boundary.auxiliaries[0]).slot.properties.value.delta_level = 1;
  arguments[index] = boundary.principal;
  connect(net, boundary.auxiliaries[0], net.nodes.get_ref(calls[index]).agent.fan.right);
 }
 NetRef[mitos::MITOS_MAX_METHOD_VARIABLES] type_values;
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
 if (!signature.internal && (result_type != mitos::TYPE_ID_ANY || coordinates))
 {
  assertion = stage.keep(delta_net_new_agent(runtime, NET_OPERATION_AGENT, 3, 0,
   (long)result_type, runtime.image.result_assertion));
  if (assertion == INVALID_NET_REF) { return delta_net_rule_error(runtime, runtime.diagnostic.message, span); }
  net.nodes.get_ref(assertion).agent.practical.semantic_id = span;
  return_function = delta_net_stage_continuation(runtime, &stage, assertion, 0, 2);
  if (return_function == INVALID_NET_REF) { return delta_net_rule_error(runtime, runtime.diagnostic.message, span); }
  if (!delta_net_stage_result_assignments(runtime, &stage,
   net.nodes.get_ref(assertion).agent.practical.auxiliaries[0], provenance_values[:(sz)provenance_count]))
  { return delta_net_rule_error(runtime, runtime.diagnostic.message, span); }
 }
 if (!net.wires.try_reserve(applications + (usz)signature.type_variables.len + 1))
 { return delta_net_rule_error(runtime, "could not reserve Function application wires", span); }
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
   (void)delta_net_move_port(net, operation.auxiliaries[index], net.nodes.get_ref(assertion).agent.practical.auxiliaries[1]);
  }
  else { (void)delta_net_move_port(net, operation.auxiliaries[index], target); }
 }
 for (usz index = 1; index < (usz)box.auxiliaries.len; index++)
 { (void)delta_net_move_port(net, box.auxiliaries[index], arguments[index - 1]); }
 while (wrapped != function)
 {
  NetRef next = delta_net_value_at(net, net.nodes.get_ref(wrapped).agent.practical.auxiliaries[0]);
  destroy_node(net, wrapped);
  wrapped = next;
 }
 destroy_node(net, function);
 destroy_node(net, reference);
 stage.committed = true;
 return result;
}

fn DeltaLeafResult delta_net_generic_rule(DeltaNetRuntime* runtime, NetRef reference, bool commit)
{
 Net* net = runtime.net;
 PracticalAgent* operation = &net.nodes.get_ref(reference).agent.practical;
 DeltaNetOperation* metadata = &runtime.image.operations[operation.descriptor];
 uint span = metadata.span ? metadata.span : operation.semantic_id;
 if (metadata.internal || metadata.arity > 256 || operation.auxiliaries.len != (sz)metadata.arity + 2
  || metadata.target >= (usz)runtime.program.methods.generics.len())
 { return delta_net_rule_error(runtime, "invalid executable generic-call layout", span); }
 DeltaLeafResult lifted = delta_net_lift_rule(runtime, reference, commit);
 if (lifted.status != DELTA_LEAF_BLOCKED || lifted.demand_port != INVALID_NET_REF) { return lifted; }
 mitos::TypeId[256] actual;
 foreach (index, port : operation.auxiliaries[:(sz)metadata.arity])
 {
  usz remaining = DELTA_NET_MAX_READ_NODES;
  NetRef value = delta_net_value_at(net, port);
  if (!delta_net_ready(net, value, &remaining)) { return delta_net_blocked(port); }
  actual[index] = delta_net_value_type(net, value);
 }
 mitos::GenericFunction* generic = &runtime.program.methods.generics[(sz)metadata.target];
 mitos::MitosSpan location;
 if (span && span <= runtime.program.spans.len) { location = runtime.program.spans[span - 1]; }
 mitos::DispatchResult selected = mitos::dispatch_method(&runtime.program.methods,
  &runtime.program.types, generic.name, actual[:(sz)metadata.arity], runtime.allocator, location, &generic.key);
 defer selected.deinit();
 if (!selected.matched) { return delta_net_rule_error(runtime, selected.diagnostic.message, span); }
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
 DeltaNetSignature* signature = &runtime.image.signatures[target.signature];
 NetRef call = stage.keep(delta_net_new_agent(runtime, NET_OPERATION_AGENT,
  (usz)metadata.arity + 3, 0, 0, signature.call_operation));
 if (call == INVALID_NET_REF) { return delta_net_rule_error(runtime, runtime.diagnostic.message, span); }
 PracticalAgent* next = &net.nodes.get_ref(call).agent.practical;
 next.semantic_id = span;
 next.source_order = operation.source_order;
 next.occurrence_order = operation.occurrence_order;
 if (!delta_net_stage_template(runtime, &stage, &target.graph, target.root, next.auxiliaries[0]))
 { return delta_net_rule_error(runtime, runtime.diagnostic.message, span); }
 foreach (index, port : operation.auxiliaries)
 { (void)delta_net_move_port(net, port, next.auxiliaries[index + 1]); }
 (void)delta_net_move_port(net, operation.principal, next.principal);
 destroy_node(net, reference);
 stage.committed = true;
 return result;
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
  usz remaining = DELTA_NET_MAX_READ_NODES;
  if (!delta_net_ready(net, delta_net_value_at(net, port), &remaining)) { return delta_net_blocked(port); }
 }
 NetRef wrapped = delta_net_value_at(net, operation.auxiliaries[0]);
 NetRef value = delta_net_unwrap(net, wrapped);
 Node* input = net.nodes.get_ref(value);
 sz selected = -1;
 foreach (index, constructor : metadata.constructors)
 {
  if (constructor == uint::max) { selected = index; break; }
  if (constructor >= runtime.program.constructors.len)
  { return delta_net_rule_error(runtime, "invalid match constructor identity", span); }
  mitos::DeltaConstructorDescriptor* descriptor = &runtime.program.constructors[constructor];
  bool matches = input.type == CONSTRUCTOR_AGENT && input.agent.practical.descriptor == constructor;
  if (input.type == I64_AGENT && descriptor.runtime_type == (mitos::TypeId)input.agent.practical.type_id)
  {
   matches = descriptor.runtime_type == mitos::TYPE_ID_UNIT
    || descriptor.runtime_type == mitos::TYPE_ID_BOOL
      && descriptor.name == (input.agent.practical.payload ? "True" : "False");
  }
  if (matches) { selected = index; break; }
 }
 if (selected < 0) { return delta_net_rule_error(runtime, "match has no branch for the runtime constructor", span); }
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
 NetRef call = delta_net_stage_call(runtime, &stage, function);
 if (call == INVALID_NET_REF) { return delta_net_rule_error(runtime, runtime.diagnostic.message, span); }
 PracticalAgent* next = &net.nodes.get_ref(call).agent.practical;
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
  net.nodes.get_ref(assertion).agent.practical.semantic_id = span;
  return_function = delta_net_stage_continuation(runtime, &stage, assertion, 0, 2);
  if (return_function == INVALID_NET_REF
   || !delta_net_stage_result_assignments(runtime, &stage,
    net.nodes.get_ref(assertion).agent.practical.auxiliaries[0], provenance[..]))
  { return delta_net_rule_error(runtime, runtime.diagnostic.message, span); }
 }
 if (!net.wires.try_reserve(1)) { return delta_net_rule_error(runtime, "could not reserve match return wire", span); }
 (void)delta_net_move_port(net, operation.principal, next.principal);
 (void)delta_net_move_port(net, operation.auxiliaries[selected + 1], next.auxiliaries[0]);
 if (wildcard && arity)
 { (void)delta_net_move_port(net, operation.auxiliaries[0], next.auxiliaries[1]); }
 else if (!wildcard)
 {
  foreach (index, port : input.agent.practical.auxiliaries)
  { (void)delta_net_move_port(net, port, next.auxiliaries[index + 1]); }
  while (wrapped != value)
  {
   NetRef inner = delta_net_value_at(net, net.nodes.get_ref(wrapped).agent.practical.auxiliaries[0]);
   destroy_node(net, wrapped);
   wrapped = inner;
  }
  destroy_node(net, value);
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
  if (delta_net_peer(net, operation.auxiliaries[index]) == INVALID_NET_REF) { destroy_node(net, eraser); }
  else { (void)delta_net_move_port(net, operation.auxiliaries[index], net.nodes.get_ref(eraser).agent.eraser.principal); }
 }
 destroy_node(net, reference);
 stage.committed = true;
 return result;
}

// Off-order discovery may inspect only structural control boundaries. Semantic
// probes can publish diagnostics, so reject them before invoking any leaf rule.
fn bool delta_net_prepare_leaf(Net* net, NetRef incoming, void* context)
{
 DeltaNetRuntime* runtime = (DeltaNetRuntime*)context;
 if (!runtime || runtime.net != net || runtime.failed || !net.ports.contains_ref(incoming)
  || !runtime.effects) { return false; }
 Port* port = net.ports.get_ref(incoming);
 if (port.slot.type != PRINCIPAL || !net.nodes.contains_ref(port.node_id)) { return false; }
 Node* node = net.nodes.get_ref(port.node_id);
 if (node.type == NET_DEMAND_AGENT) { return node.agent.practical.auxiliaries.len == 1; }
 if (node.type != NET_OPERATION_AGENT) { return false; }
 PracticalAgent* operation = &node.agent.practical;
 if (operation.descriptor >= runtime.image.operations.len) { return false; }
 DeltaNetOperation* metadata = &runtime.image.operations[operation.descriptor];
 if (metadata.kind == NET_PERFORM) { return delta_host_prepare(runtime, port.node_id); }
 if (metadata.kind == NET_JOIN_WAIT)
 {
  return !metadata.internal && metadata.arity > 0
   && metadata.arity <= DELTA_NET_MAX_ALTERNATIVES
   && operation.auxiliaries.len == (sz)metadata.arity + 2
   && delta_net_iteration_callable(runtime,
    delta_net_value_at(net, operation.auxiliaries[metadata.arity - 1]), (usz)metadata.arity - 1);
 }
 if (metadata.kind != NET_INVOKE && !(metadata.kind == NET_CALL && metadata.internal)) { return false; }
 usz operands = (usz)metadata.arity + (usz)(metadata.internal ? 1 : 0);
 if (!operands || operation.auxiliaries.len != (sz)operands + (sz)(metadata.internal ? 0 : 2)) { return false; }
 NetRef function = delta_net_value_at(net, operation.auxiliaries[0]);
 // Observable wrappers need provenance checks; they are not structural prep.
 if (!net.nodes.contains_ref(function) || net.nodes.get_ref(function).type != NET_FUNCTION_AGENT) { return false; }
 PracticalAgent* box = &net.nodes.get_ref(function).agent.practical;
 if (box.descriptor >= runtime.image.signatures.len) { return false; }
 DeltaNetSignature* signature = &runtime.image.signatures[box.descriptor];
 if (signature.internal != metadata.internal || signature.parameters.len != operands - 1
  || signature.type_variables.len || signature.captured_type_variables.len
  || box.auxiliaries.len != 1 + (sz)signature.lexical_captures
  || signature.lexical_captures + operation.auxiliaries.len - 1 > 1024
  || signature.effects.required.len || signature.effects.has_tail
  || signature.result.kind != mitos::MethodTypePatternKind.METHOD_PATTERN_ANY) { return false; }
 foreach (&parameter : signature.parameters)
 {
  if (parameter.kind != mitos::MethodTypePatternKind.METHOD_PATTERN_ANY) { return false; }
 }
 foreach (capture : box.auxiliaries[1..])
 {
  NetRef value = delta_net_value_at(net, capture);
  if (!net.nodes.contains_ref(value)) { return false; }
  AgentType kind = net.nodes.get_ref(value).type;
  if (kind != I64_AGENT && kind != STRING_AGENT && kind != TYPE_VALUE_AGENT) { return false; }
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
 return delta_net_share_rule((DeltaNetRuntime*)context, reference, port.node_id, pivot, commit);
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
 ulong steps;
 String formatted;
 bool initialized;
}

fn bool DeltaNetExecution.init(&self, mitos::DeltaProgram* program,
 DeltaExecutableImage* image, Allocator allocator = mem, uint host_workers = 4)
{
 *self = { .allocator = allocator, .root = INVALID_NET_REF };
 if (!program || !image || !image.entry_initialized || !allocator) { return false; }
 self.metadata = *program;
 self.metadata.types = {};
 clone_runtime_type_registry(&self.metadata.types, &program.types, allocator);
 self.net.init();
 self.initialized = true;
 self.runtime = { .allocator = allocator, .program = &self.metadata, .image = image,
  .net = &self.net, .next_origin = (ulong)1 << 63 };
 self.config = { .max_steps = 10_000_000, .max_nodes = 2_000_000,
  .max_metadata_bytes = 256 * 1024 * 1024, .leaf = &delta_net_rewrite, .leaf_context = &self.runtime,
  .prepare_leaf = &delta_net_prepare_leaf };
 if (!self.net.interfaces.try_reserve(1) || !self.net.ports.try_reserve(1))
 { delta_net_fail(&self.runtime, "could not reserve executable result interface"); return false; }
 self.root = new_interface(&self.net, ROOT, "");
 if (!delta_net_effects_init(&self.runtime)) { return false; }
 if (!self.host.init(&self.runtime, host_workers)) { return false; }
 return delta_net_instantiate(&self.runtime, &image.entry, image.root,
  self.net.interfaces.get_ref(self.root).port);
}

// wait_native waits for bounded synchronous workers, but never waits forever on
// an externally retained completion. false performs one nonblocking graph turn.
fn DeltaReductionStatus DeltaNetExecution.drive(&self, bool wait_native = true)
{
 if (!self.initialized || self.runtime.failed) { return DELTA_REDUCTION_RULE_ERROR; }
 if (!self.host.start())
 { delta_net_fail(&self.runtime, "Could not start bounded native host workers"); return DELTA_REDUCTION_RULE_ERROR; }
 alloc::free(self.allocator, self.formatted);
 self.formatted = {};
 for (;;)
 {
  bool progress = self.host.pump();
  if (self.runtime.failed) { return DELTA_REDUCTION_RULE_ERROR; }
  if (self.reduction.allocator) { self.reduction.deinit(); }
  DeltaReductionConfig config = self.config;
  config.max_steps = self.steps < config.max_steps ? config.max_steps - self.steps : 0;
  self.reduction = config.workers == 1
   ? delta_reduce_net(&self.net, self.root, config, self.allocator)
   : delta_reduce_net_cpu(&self.net, self.root, config, self.allocator);
  self.steps += self.reduction.steps;
  progress = self.host.pump() || progress;
  if (self.runtime.failed) { return DELTA_REDUCTION_RULE_ERROR; }
  if (self.reduction.status != DELTA_REDUCTION_DONE && self.reduction.status != DELTA_REDUCTION_BLOCKED)
  { return self.reduction.status; }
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
  foreach (&job : self.host.jobs)
  {
   if (job.state == HOST_JOB_QUEUED && delta_host_next_job(&self.host, job.binding.contract.worker,
    job.binding.contract.affinity == HOST_COORDINATOR)) { running = true; }
   if (job.state == HOST_JOB_COMPLETE) { ready = true; }
  }
  if (running && !ready) { self.host.completed.wait(&self.host.mutex); }
  self.host.mutex.unlock();
  if (!running && !ready) { return DELTA_REDUCTION_BLOCKED; }
 }
}

fn bool DeltaNetExecution.deinit(&self)
{
 if (!self.allocator) { return true; }
 if (!self.host.shutdown()) { return false; }
 if (self.initialized)
 {
  delta_net_effects_deinit(&self.runtime);
  if (self.net.nodes.allocator) { self.net.free(); }
  self.metadata.types.deinit();
  self.runtime.diagnostic.deinit();
 }
 if (self.reduction.allocator) { self.reduction.deinit(); }
 alloc::free(self.allocator, self.formatted);
 *self = {};
 return true;
}
