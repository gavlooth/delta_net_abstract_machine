module delta_net_abstract_machine;
import delta_net_abstract_machine::mitos;
import delta_net_abstract_machine::mitos_storage;

fn void delta_vk_encode_graph(Net* net, NetRef root, uint* d)
{
 usz link = 0;
 for (SlotId id = 0; id < net.nodes.next_id; id++)
 {
  if (!net.nodes.contains_id(id)) continue;
  Node* node = net.nodes.get_ref_id(id); usz n = d[6] + (usz)id * 32;
  delta_vk_put64(d, n, net.nodes.generation_ref(id).generation);
  d[n + 2] = 1; d[n + 4] = (uint)node.type; d[n + 5] = delta_vk_index(delta_net_principal(net, net.nodes.generation_ref(id)));
  NetRef[2] fan_ports; NetRef[] auxiliaries;
  switch (node.type)
  {
   case FAN: fan_ports = { node.agent.fan.left, node.agent.fan.right }; auxiliaries = fan_ports[..]; d[n + 14] = node.agent.fan.phase_two_rotated ? 1 : 0;
   case ERASER: break;
   case REPLICATOR:
    Replicator* p = &node.agent.replicator; auxiliaries = p.auxiliaries;
    delta_vk_put64(d, n + 8, p.delta_level); d[n + 10] = (uint)p.status;
    d[n + 11] = p.observable ? 1 : 0; delta_vk_put64(d, n + 12, p.origin);
   default:
    PracticalAgent* p = &node.agent.practical; auxiliaries = p.auxiliaries;
    d[n + 16] = p.type_id; d[n + 17] = (uint)p.descriptor;
    delta_vk_put64(d, n + 18, (ulong)p.payload); d[n + 20] = p.semantic_id;
    d[n + 21] = (uint)p.occurrence_order;
    delta_vk_put64(d, n + 22, p.effect_epoch);
    delta_vk_put64(d, n + 26, p.source_order);
  }
  d[n + 6] = (uint)link; d[n + 7] = (uint)auxiliaries.len;
  foreach (aux : auxiliaries) d[d[15] + link++] = delta_vk_index(aux);
 }
 for (SlotId id = 0; id < net.ports.next_id; id++)
 {
  if (!net.ports.contains_id(id)) continue;
  Port* p = net.ports.get_ref_id(id); usz out = d[9] + (usz)id * 16;
  delta_vk_put64(d, out, net.ports.generation_ref(id).generation); d[out + 2] = 1;
  d[out + 4] = delta_vk_index(p.node_id); d[out + 5] = delta_vk_index(p.wire_id);
  d[out + 6] = (uint)p.slot.type; d[out + 7] = (uint)p.polarity;
  d[out + 12] = p.slot.properties.has_value ? 1 : 0;
  if (p.slot.properties.has_value)
  { delta_vk_put64(d, out + 8, p.slot.properties.value.position); delta_vk_put64(d, out + 10, (ulong)p.slot.properties.value.delta_level); }
 }
 for (SlotId id = 0; id < net.wires.next_id; id++)
 {
  if (!net.wires.contains_id(id)) continue;
  Wire* wire = net.wires.get_ref_id(id); usz out = d[12] + (usz)id * 8;
  delta_vk_put64(d, out, net.wires.generation_ref(id).generation); d[out + 2] = 1;
  d[out + 4] = delta_vk_index(wire.a); d[out + 5] = delta_vk_index(wire.b);
 }
 usz root_index = 0;
 for (SlotId id = 0; id < net.interfaces.next_id; id++)
 {
  if (!net.interfaces.contains_id(id)) continue;
  InterfacePort* boundary = net.interfaces.get_ref_id(id);
  if (net.interfaces.generation_ref(id) == root) d[46] = (uint)root_index;
  d[d[17] + root_index * 4] = delta_vk_index(boundary.port);
  d[d[17] + root_index * 4 + 1] = (uint)boundary.type; d[d[17] + root_index * 4 + 2] = 1; root_index++;
 }
}

fn ulong delta_vk_template_words(DeltaNetTemplate* template)
{
 if (!template.initialized || template.graph.interfaces.live_count != 1) return 0;
 Net* net = &template.graph;
 if (net.nodes.next_id >= uint::max || net.ports.next_id >= uint::max || net.wires.next_id >= uint::max) return 0;
 ulong links = 0;
 for (SlotId i = 0; i < net.nodes.next_id; i++)
 {
  if (!net.nodes.contains_id(i)) continue;
  Node* node = net.nodes.get_ref_id(i);
  switch (node.type)
  {
   case FAN: links += 2;
   case ERASER: break;
   case REPLICATOR: links += node.agent.replicator.auxiliaries.len;
   case I64_AGENT:
   case CONSTRUCTOR_AGENT:
   case TYPE_VALUE_AGENT:
   case ARRAY_AGENT:
   case NET_OPERATION_AGENT:
   case NET_DEMAND_AGENT:
   case NET_FUNCTION_AGENT:
   case STRING_AGENT:
   case NET_HANDLER_SCOPE_AGENT:
   case NET_BRANCH_AGENT:
   case NET_ITERATION_CURSOR_AGENT:
    PracticalAgent* p = &node.agent.practical;
    if (p.storage != mitos_storage::INVALID_STORAGE_HANDLE || (p.effect_epoch && node.type != NET_FUNCTION_AGENT)) return 0;
    links += p.auxiliaries.len;
   default: return 0;
  }
 }
 ulong words = 84 + net.nodes.next_id * 32 + net.ports.next_id * 16 + net.wires.next_id * 8 + links;
 return words < uint::max ? words : 0;
}

fn void delta_vk_encode_template(DeltaNetTemplate* template, uint* d, ulong words)
{
 Net* net = &template.graph;
 d[2] = (uint)words;
 d[4] = (uint)net.nodes.next_id; d[7] = (uint)net.ports.next_id; d[10] = (uint)net.wires.next_id;
 d[6] = 80; d[9] = d[6] + d[4] * 32; d[12] = d[9] + d[7] * 16;
 d[15] = d[12] + d[10] * 8; d[17] = (uint)words - 4; d[16] = 1;
 d[13] = d[17] - d[15];
 delta_vk_encode_graph(net, template.root, d);
}

fn ulong delta_vk_string_words(Net* net)
{
 ulong words = 0;
 for (SlotId i = 0; i < net.nodes.next_id; i++)
 {
  if (net.nodes.contains_id(i) && net.nodes.get_ref_id(i).type == STRING_AGENT)
  { words += ((ulong)net.nodes.get_ref_id(i).agent.practical.text.len + 3) / 4; }
 }
 return words;
}

fn void delta_vk_encode_strings(Net* net, uint* graph, uint* image, usz* extra)
{
 for (SlotId i = 0; i < net.nodes.next_id; i++)
 {
  if (!net.nodes.contains_id(i) || net.nodes.get_ref_id(i).type != STRING_AGENT) continue;
  String text = net.nodes.get_ref_id(i).agent.practical.text;
  usz node = graph[6] + (usz)i * 32;
  graph[node + 24] = (uint)*extra; graph[node + 25] = (uint)text.len;
  foreach (j, byte : text)
  { image[image[41] + *extra + (usz)j / 4] |= (uint)byte << (8 * ((usz)j % 4)); }
  *extra += ((usz)text.len + 3) / 4;
 }
}

fn ulong delta_vk_effect_words(DeltaNetRuntime* runtime)
{
 ulong words = 0;
 foreach (&op : runtime.image.operations)
 {
  if (op.kind == NET_HANDLE)
  {
   words += (ulong)op.clauses.len * 8;
   foreach (&clause : op.clauses) words += clause.parameters.len;
  }
  if (op.kind == NET_PERFORM)
  {
   words += op.parameters.len;
   mitos::TypeId element;
   mitos::TypeId cell_type;
   if (delta_net_cells_operation(runtime, op, &element, &cell_type) >= 0) words += 3;
  }
 }
 return words;
}

fn void delta_vk_encode_effect(DeltaNetRuntime* runtime, DeltaNetOperation* op, usz out, uint* d, usz* extra)
{
 if (op.kind == NET_HANDLE)
 {
  d[out + 12] = (uint)*extra; d[out + 13] = (uint)op.clauses.len;
  d[out + 14] = op.stateful ? 1 : 0; d[out + 15] = runtime.image.handler_return;
  usz table = d[41] + *extra; *extra += (usz)op.clauses.len * 8;
  foreach (i, &clause : op.clauses)
  {
   usz row = table + (usz)i * 8;
   d[row] = (uint)clause.effect; d[row + 1] = (uint)clause.operation;
   d[row + 2] = (uint)clause.parameters.len; d[row + 3] = (uint)clause.result;
   d[row + 4] = clause.multi ? 1 : 0; d[row + 5] = clause.span; d[row + 6] = (uint)*extra;
   foreach (parameter : clause.parameters) d[d[41] + (*extra)++] = (uint)parameter;
  }
 }
 if (op.kind == NET_PERFORM)
 {
  d[out + 12] = (uint)*extra; d[out + 13] = (uint)op.parameters.len;
  d[out + 14] = (uint)op.effect;
  if (op.target < runtime.program.effects.operations.len)
  {
   mitos::DeltaOperationDescriptor* operation = &runtime.program.effects.operations[op.target];
   d[out + 15] = (uint)operation.id; d[out + 8] = operation.multi ? 1 : 0;
  }
  foreach (parameter : op.parameters) d[d[41] + (*extra)++] = (uint)parameter;
  mitos::TypeId element;
  mitos::TypeId cell_type;
  int ordinal = delta_net_cells_operation(runtime, op, &element, &cell_type);
  if (ordinal >= 0)
  {
   d[out + 9] = 1; d[out + 10] = (uint)*extra;
   d[d[41] + (*extra)++] = (uint)ordinal; d[d[41] + (*extra)++] = (uint)element;
   d[d[41] + (*extra)++] = (uint)cell_type;
  }
 }
 if (op.kind == NET_RESUME || op.kind == NET_ABORT) d[out + 14] = op.stateful ? 1 : 0;
}

fn uint delta_vk_variable(String name, String[] fresh, String[] captured = {})
{
 foreach (i, variable : fresh) if (name == variable) return (uint)i;
 foreach (i, variable : captured) if (name == variable) return (uint)(fresh.len + i);
 return uint::max;
}

fn ulong delta_vk_method_pattern_words(mitos::TypeRegistry* types, mitos::MethodTypePattern* pattern,
 String[] variables, String[] captured = {}, uint depth = 0)
{
 if (depth >= 256 || pattern.arguments.len > 256) return uint::max;
 uint kind = (uint)pattern.kind;
 if (kind > 3 || (kind != 3 && pattern.arguments.len)) return uint::max;
 if (kind == 2 && delta_vk_variable(pattern.name, variables, captured) == uint::max) return uint::max;
 if (kind == 1 || kind == 3)
 {
  mitos::TypeDescriptor* descriptor = mitos::type_descriptor(types, pattern.type_id);
  if (!descriptor || (kind == 3 && ((uint)descriptor.kind >= 2 || descriptor.arity != pattern.arguments.len)))
  { return uint::max; }
 }
 ulong words = 3 + (ulong)pattern.arguments.len;
 foreach (&argument : pattern.arguments)
 {
  words += delta_vk_method_pattern_words(types, argument, variables, captured, depth + 1);
  if (words >= uint::max) return uint::max;
 }
 return words;
}

fn ulong delta_vk_field_pattern_words(mitos::TypeRegistry* types, mitos::TypePattern* pattern,
 String[] variables, uint depth = 0)
{
 if (depth >= 256 || pattern.arguments.len > 256) return uint::max;
 uint kind = (uint)pattern.kind;
 if (kind > 3 || (kind != 3 && pattern.arguments.len)) return uint::max;
 if (kind == 2 && delta_vk_variable(pattern.variable, variables) == uint::max) return uint::max;
 if (kind == 1 || kind == 3)
 {
  mitos::TypeDescriptor* descriptor = mitos::type_descriptor(types, pattern.constructor);
  if (!descriptor || (kind == 3 && ((uint)descriptor.kind >= 2 || descriptor.arity != pattern.arguments.len)))
  { return uint::max; }
 }
 ulong words = 3 + (ulong)pattern.arguments.len;
 foreach (&argument : pattern.arguments)
 {
  words += delta_vk_field_pattern_words(types, argument, variables, depth + 1);
  if (words >= uint::max) return uint::max;
 }
 return words;
}

fn uint delta_vk_encode_method_pattern(uint* d, usz* extra, mitos::MethodTypePattern* pattern,
 String[] variables, String[] captured = {})
{
 uint offset = (uint)*extra; usz out = d[41] + *extra; *extra += 3 + (usz)pattern.arguments.len;
 d[out] = (uint)pattern.kind;
 d[out + 1] = d[out] == 2 ? delta_vk_variable(pattern.name, variables, captured) : (uint)pattern.type_id;
 d[out + 2] = (uint)pattern.arguments.len;
 foreach (i, &argument : pattern.arguments)
  d[out + 3 + (usz)i] = delta_vk_encode_method_pattern(d, extra, argument, variables, captured);
 return offset;
}

fn uint delta_vk_encode_field_pattern(uint* d, usz* extra, mitos::TypePattern* pattern, String[] variables)
{
 uint offset = (uint)*extra; usz out = d[41] + *extra; *extra += 3 + (usz)pattern.arguments.len;
 d[out] = (uint)pattern.kind;
 d[out + 1] = d[out] == 2 ? delta_vk_variable(pattern.variable, variables) : (uint)pattern.constructor;
 d[out + 2] = (uint)pattern.arguments.len;
 foreach (i, &argument : pattern.arguments)
  d[out + 3 + (usz)i] = delta_vk_encode_field_pattern(d, extra, argument, variables);
 return offset;
}

fn ulong delta_vk_type_patterns_words(DeltaNetRuntime* runtime)
{
 ulong words = (ulong)runtime.image.signatures.len * 4 + (ulong)runtime.image.operations.len * 4;
 foreach (&signature : runtime.image.signatures)
 {
  if (signature.type_variables.len + signature.captured_type_variables.len > 256) return uint::max;
  foreach (i, name : signature.type_variables)
   if (delta_vk_variable(name, signature.type_variables, signature.captured_type_variables) != i) return uint::max;
  foreach (i, name : signature.captured_type_variables)
   if (delta_vk_variable(name, signature.type_variables, signature.captured_type_variables) != signature.type_variables.len + i) return uint::max;
  words += signature.parameters.len + delta_vk_method_pattern_words(&runtime.program.types, &signature.result,
   signature.type_variables, signature.captured_type_variables);
  foreach (&parameter : signature.parameters)
   words += delta_vk_method_pattern_words(&runtime.program.types, parameter, signature.type_variables, signature.captured_type_variables);
  if (words >= uint::max) return uint::max;
 }
 foreach (&op : runtime.image.operations)
 {
  if (op.kind != NET_CONSTRUCT || op.target >= runtime.program.constructors.len) continue;
  mitos::DeltaConstructorDescriptor* constructor = &runtime.program.constructors[op.target];
  if (constructor.parameters.len > 256 || constructor.field_patterns.len != constructor.field_types.len) return uint::max;
  words += constructor.field_patterns.len;
  foreach (&pattern : constructor.field_patterns)
   words += delta_vk_field_pattern_words(&runtime.program.types, pattern, constructor.parameters);
  if (words >= uint::max) return uint::max;
 }
 return words;
}

fn void delta_vk_encode_type_extension(DeltaNetRuntime* runtime, uint* d, usz* extra,
 uint type_capacity, uint argument_capacity)
{
 d[79] = (uint)*extra; usz extension = d[41] + *extra; *extra += 10;
 d[extension] = d[54]; d[extension + 1] = type_capacity;
 d[extension + 2] = (uint)*extra; *extra += (usz)type_capacity * 8;
 d[extension + 3] = (uint)*extra; d[extension + 5] = argument_capacity; *extra += argument_capacity;
 foreach (&type : runtime.program.types.descriptors)
 {
  usz out = (usz)d[41] + d[extension + 2] + (usz)type.id * 8;
  d[out] = (uint)type.kind; d[out + 1] = (uint)type.nominal_parent;
  d[out + 2] = (uint)type.constructor; d[out + 3] = (uint)type.arity;
  d[out + 4] = d[extension + 3] + d[extension + 4]; d[out + 5] = (uint)type.arguments.len;
  foreach (argument : type.arguments) d[d[41] + d[extension + 3] + d[extension + 4]++] = (uint)argument;
 }
 d[extension + 6] = (uint)*extra; *extra += (usz)runtime.image.signatures.len * 4;
 d[extension + 7] = (uint)*extra; *extra += (usz)runtime.image.operations.len * 4;
 d[extension + 8] = (uint)*extra;
 foreach (i, &signature : runtime.image.signatures)
 {
  usz out = (usz)d[41] + d[extension + 6] + (usz)i * 4;
  d[out] = delta_vk_encode_method_pattern(d, extra, &signature.result, signature.type_variables, signature.captured_type_variables);
  d[out + 1] = (uint)*extra; usz list = d[41] + *extra; *extra += (usz)signature.parameters.len;
  d[out + 2] = (uint)signature.captured_type_variables.len;
  d[out + 3] = (uint)(signature.type_variables.len + signature.captured_type_variables.len);
  foreach (j, &parameter : signature.parameters)
   d[list + (usz)j] = delta_vk_encode_method_pattern(d, extra, parameter, signature.type_variables, signature.captured_type_variables);
 }
 foreach (i, &op : runtime.image.operations)
 {
  if (op.kind != NET_CONSTRUCT || op.target >= runtime.program.constructors.len) continue;
  mitos::DeltaConstructorDescriptor* constructor = &runtime.program.constructors[op.target];
  usz out = (usz)d[41] + d[extension + 7] + (usz)i * 4;
  d[out] = (uint)constructor.parameters.len; d[out + 1] = (uint)constructor.type_constructor;
  d[out + 2] = (uint)*extra; usz list = d[41] + *extra; *extra += (usz)constructor.field_patterns.len;
  foreach (j, &pattern : constructor.field_patterns)
   d[list + (usz)j] = delta_vk_encode_field_pattern(d, extra, pattern, constructor.parameters);
 }
 d[extension + 9] = (uint)*extra;
}

// Reconstruct persistent keys/layouts using the registry interner, never an
// evaluator. Layout derivation may intern additional field instances; remap
// those descriptors after the device IDs so every device TypeId remains stable.
fn bool delta_vk_stage_types(DeltaNetRuntime* runtime, uint* d, mitos::TypeRegistry* staged)
{
 usz extension = (usz)d[41] + d[79]; uint original = d[extension];
 mitos::TypeRegistry* source = &runtime.program.types;
 if (original != source.descriptors.len() + 1 || d[54] < original || d[54] > source.max_types + 1) return false;
 foreach (&type : source.descriptors)
 {
  usz row = (usz)d[41] + d[extension + 2] + (usz)type.id * 8;
  if (d[row] != (uint)type.kind || d[row + 1] != (uint)type.nominal_parent || d[row + 2] != (uint)type.constructor
   || d[row + 3] != type.arity || d[row + 5] != type.arguments.len) return false;
  foreach (i, argument : type.arguments) if (d[(usz)d[41] + d[row + 4] + (usz)i] != (uint)argument) return false;
 }
 if (d[54] == original) return true;
 mitos::TypeRegistry materialized;
 clone_runtime_type_registry(&materialized, source, source.allocator);
 defer materialized.deinit();
 uint[]? pending_forward = alloc::new_array_try(mem, uint, (sz)source.max_types + 1);
 if (catch pending_forward) return false;
 uint[] forward = pending_forward; defer mem::free(forward);
 uint[]? pending_reverse = alloc::new_array_try(mem, uint, (sz)source.max_types + 1);
 if (catch pending_reverse) return false;
 uint[] reverse = pending_reverse; defer mem::free(reverse);
 for (uint i = 1; i < original; i++) { forward[i] = i; reverse[i] = i; }
 for (uint i = original; i < d[54]; i++)
 {
  usz row = (usz)d[41] + d[extension + 2] + (usz)i * 8;
  if (d[row] != 2 || !d[row + 2] || d[row + 2] >= original || d[row + 5] > 256) return false;
  mitos::TypeId[256] arguments;
  for (uint j = 0; j < d[row + 5]; j++)
  {
   uint argument = d[d[41] + d[row + 4] + j];
   if (!argument || argument >= i || !forward[argument]) return false;
   arguments[j] = (mitos::TypeId)forward[argument];
  }
  mitos::TypeId type;
  if (!mitos::intern_type(&materialized, (mitos::TypeId)d[row + 2], arguments[:d[row + 5]], &type)
   || reverse[(usz)type]) return false;
  forward[i] = (uint)type; reverse[(usz)type] = i;
 }
 uint next = d[54];
 for (uint i = original; i <= materialized.descriptors.len(); i++) if (!reverse[i]) reverse[i] = next++;
 clone_runtime_type_registry(staged, &materialized, source.allocator);
 mitos::TypeDescriptor[]? pending_ordered = alloc::new_array_try(source.allocator, mitos::TypeDescriptor, staged.descriptors.len());
 if (catch pending_ordered) { staged.deinit(); return false; }
 mitos::TypeDescriptor[] ordered = pending_ordered;
 foreach (&descriptor : staged.descriptors)
 {
  descriptor.id = (mitos::TypeId)reverse[(usz)descriptor.id];
  if (descriptor.nominal_parent) descriptor.nominal_parent = (mitos::TypeId)reverse[(usz)descriptor.nominal_parent];
  if (descriptor.constructor) descriptor.constructor = (mitos::TypeId)reverse[(usz)descriptor.constructor];
  if (descriptor.layout.element_type) descriptor.layout.element_type = (mitos::TypeId)reverse[(usz)descriptor.layout.element_type];
  foreach (&argument : descriptor.arguments) *argument = (mitos::TypeId)reverse[(usz)*argument];
  foreach (&parameter : descriptor.function_parameters) *parameter = (mitos::TypeId)reverse[(usz)*parameter];
  if (descriptor.function_result) descriptor.function_result = (mitos::TypeId)reverse[(usz)descriptor.function_result];
  foreach (&field : descriptor.fields)
  { if (field.declared_type) field.declared_type = (mitos::TypeId)reverse[(usz)field.declared_type]; }
  ordered[(usz)descriptor.id - 1] = *descriptor;
 }
 staged.descriptors.free(); staged.descriptors.init_wrapping_array(source.allocator, ordered);
 if (!mitos::type_registry_layouts_are_valid(staged)) { staged.deinit(); return false; }
 return true;
}

fn bool delta_vk_encode_pending_requests(DeltaNetRuntime* runtime, uint* d)
{
 if (!runtime.effects || runtime.effects.request_count > DELTA_NET_REQUEST_LIMIT) return false;
 foreach (&request : runtime.effects.requests)
 {
  if (!request.active || request.cancelled) continue;
  if (d[25] >= d[27] || !runtime.net.nodes.contains_ref(request.operation_node)
   || request.effect_epoch != runtime.program.effects.epoch) return false;
  Node* node = runtime.net.nodes.get_ref(request.operation_node);
  if (node.type != NET_OPERATION_AGENT || node.agent.practical.descriptor >= runtime.image.operations.len) return false;
  DeltaNetOperation* op = &runtime.image.operations[node.agent.practical.descriptor];
  if (op.kind != NET_PERFORM || op.internal || op.target >= runtime.program.effects.operations.len
   || op.effect != request.effect || op.type_id != request.result_type || op.arity != request.arity
   || node.agent.practical.auxiliaries.len != (sz)op.arity + 2) return false;
  mitos::DeltaOperationDescriptor* declared = &runtime.program.effects.operations[op.target];
  if (declared.id != request.operation || declared.host_kind != mitos::DeltaEffectHostKind.DELTA_EFFECT_EXTERNAL) return false;
  for (uint i = 0; i < d[25]; i++) if (d[d[26] + i * 4] == request.operation_node.id) return false;
  DeltaHostBinding* binding = delta_host_binding(runtime.host, op.target);
  usz out = d[26] + (usz)d[25]++ * 4;
  d[out] = (uint)request.operation_node.id;
  delta_vk_put64(d, out + 1, request.operation_node.generation);
  d[out + 3] = binding && binding.contract.observation == DeltaHostObservation.HOST_PURE ? 5 : 6;
 }
 return true;
}
