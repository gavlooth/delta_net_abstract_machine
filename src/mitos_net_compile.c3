module delta_net_abstract_machine;

import delta_net_abstract_machine::mitos;
import std::collections::list;

const usz DELTA_NET_COMPILE_MAX_NODES = 131_072;
const usz DELTA_NET_COMPILE_MAX_BYTES = 64 * 1024 * 1024;
const usz DELTA_NET_COMPILE_MAX_DEPTH = 512;

// These temporary records disappear after compilation. A binding is a Fan's
// right port, never a runtime name lookup or a retained source expression.
struct DeltaNetOccurrence @private
{
 NetRef port;
 ulong level;
}
struct DeltaNetBinding @private
{
 DeltaNetBinding* parent;
 String name;
 NetRef producer;
 ulong level;
 bool type_variable;
 mitos::DeltaNodeId source;
 DeltaNetBinding* source_scope;
 List{DeltaNetOccurrence} uses;
}
struct DeltaNetCompileContext @private
{
 Allocator allocator;
 mitos::DeltaProgram* program;
 mitos::Program* source;
 DeltaExecutableImage* image;
 Net* net;
 List{DeltaNetSignature} signatures;
 List{DeltaNetOperation} operations;
 List{mitos::SurfaceExpr*} lambdas;
 mitos::MitosDiagnostic diagnostic;
 char[] independent_generics;
 bool failed;
 usz nodes;
 usz bytes;
 usz depth;
 usz source_work;
 ulong source_order;
}
struct DeltaNetFunctionBuild @private
{
 NetRef node;
 NetRef body;
 DeltaNetBinding[] bindings;
 DeltaNetBinding* scope;
}
struct DeltaNetCaptureSnapshot @private
{
 DeltaNetBinding* binding;
 usz occurrences;
}
struct DeltaNetOperand @private
{
 mitos::DeltaNodeId expression;
 DeltaNetBinding* value;
 bool direct;
}
struct DeltaNetOperandContinuation @private
{
 DeltaNetFunctionBuild function;
 usz operand;
 DeltaNetBinding* handler;
 NetRef destination;
}
struct DeltaNetCaptureScope @private
{
 DeltaNetCaptureScope* parent;
 String[] names;
}

fn void DeltaNetCompileContext.fail(&self, String message, uint span = 0)
{
 if (self.failed) { return; }
 self.failed = true;
 mitos::MitosSpan location;
 if (span && span <= self.program.spans.len) { location = self.program.spans[span - 1]; }
 self.diagnostic.init(self.allocator, message, location);
}

fn bool DeltaNetCompileContext.charge(&self, usz count, usz size)
{
 if (self.failed) { return false; }
 if (count > DELTA_NET_COMPILE_MAX_BYTES / (size ? size : 1)
  || count * size > DELTA_NET_COMPILE_MAX_BYTES - self.bytes)
 {
  self.fail("executable net compilation exceeds the byte limit");
  return false;
 }
 self.bytes += count * size;
 return true;
}

fn bool DeltaNetCompileContext.resources(&self, usz arity, usz count = 1, usz wires = 0)
{
 if (self.failed) { return false; }
 if (count > DELTA_NET_COMPILE_MAX_NODES - self.nodes)
 {
  self.fail("executable net compilation exceeds the node limit");
  return false;
 }
 DeltaDiagnostic diagnostic;
 if (!delta_charge_materialized_agents(self.net, &self.bytes, arity, count, wires,
  &diagnostic, self.allocator))
 {
  self.fail(diagnostic.message);
  diagnostic.deinit();
  return false;
 }
 self.nodes += count;
 return true;
}

fn void DeltaNetCompileContext.link(&self, NetRef producer, NetRef consumer)
{
 if (!self.resources(0, 0, 1)) { return; }
 if (!self.net.ports.contains_ref(producer) || !self.net.ports.contains_ref(consumer))
 {
  self.fail("compiler produced an invalid graph endpoint");
  return;
 }
 Port* a = self.net.ports.get_ref(producer);
 Port* b = self.net.ports.get_ref(consumer);
 if (a.polarity == b.polarity || a.wire_id != INVALID_NET_REF || b.wire_id != INVALID_NET_REF)
 {
  self.fail("compiler produced a non-linear graph connection");
  return;
 }
 connect(self.net, producer, consumer);
}

fn NetRef DeltaNetCompileContext.agent(&self, AgentType kind, usz arity,
 uint span = 0, uint type_id = 0, long payload = 0, usz descriptor = 0)
{
 if (!self.resources(arity)) { return INVALID_NET_REF; }
 return new_practical_agent(self.net, kind, arity, span, type_id, payload, descriptor,
  (usz)self.source_order);
}

fn NetRef DeltaNetCompileContext.principal(&self, NetRef node)
{
 if (self.failed) { return INVALID_NET_REF; }
 return self.net.nodes.get_ref(node).agent.practical.principal;
}

fn NetRef DeltaNetCompileContext.aux(&self, NetRef node, usz index)
{
 if (self.failed) { return INVALID_NET_REF; }
 return self.net.nodes.get_ref(node).agent.practical.auxiliaries[index];
}

fn void DeltaNetBinding.init(&self, DeltaNetBinding* parent, String name,
 NetRef producer, ulong level, bool type_variable = false)
{
 *self = { .parent = parent, .name = name, .producer = producer,
  .level = level, .type_variable = type_variable };
 self.uses.init(mem, 0);
}

fn DeltaNetBinding* delta_net_compile_lookup(DeltaNetBinding* scope, String name) @private
{
 for (DeltaNetBinding* binding = scope; binding; binding = binding.parent)
 {
  if (binding.name == name) { return binding; }
 }
 return null;
}

fn void DeltaNetCompileContext.use(&self, DeltaNetBinding* binding, NetRef port, ulong level)
{
 if (self.failed) { return; }
 if (!binding)
 {
  self.fail("unbound lexical wire in executable net compilation");
  return;
 }
 // Includes the List's initial allocation and growth, not only live entries.
 if (!self.charge(1, (usz)DeltaNetOccurrence::size * 32)) { return; }
 binding.uses.push({ .port = port, .level = level });
}

fn void DeltaNetCompileContext.close_binding(&self, DeltaNetBinding* binding)
{
 defer binding.uses.free();
 if (self.failed) { return; }
 usz count = (usz)binding.uses.len();
 if (!count)
 {
  if (!self.resources(0)) { return; }
  NetRef eraser = new_eraser(self.net);
  self.link(binding.producer, self.net.nodes.get_ref(eraser).agent.eraser.principal);
  return;
 }
 if (count == 1 && binding.uses[0].level == binding.level)
 {
  self.link(binding.producer, binding.uses[0].port);
  return;
 }
 if (!self.charge(count, (usz)long::size) || !self.resources(count)) { return; }
 long[] deltas = alloc::new_array(self.allocator, long, (sz)count);
 defer alloc::free(self.allocator, deltas);
 foreach (index, occurrence : binding.uses)
 {
  deltas[index] = (long)occurrence.level - (long)binding.level;
 }
 NetRef replicator = new_replicator(self.net, binding.level, deltas, UNPAIRED, CHILD);
 Replicator* sharing = &self.net.nodes.get_ref(replicator).agent.replicator;
 self.link(binding.producer, sharing.principal);
 foreach (index, occurrence : binding.uses)
 {
  self.link(sharing.auxiliaries[index], occurrence.port);
 }
}

fn uint DeltaNetCompileContext.operation(&self, DeltaNetOperation metadata)
{
 if (!self.charge(1, (usz)DeltaNetOperation::size * 32))
 {
  metadata.deinit(self.allocator);
  return 0;
 }
 uint index = (uint)self.operations.len();
 self.operations.push(metadata);
 return index;
}

fn NetRef DeltaNetCompileContext.operation_node(&self, uint descriptor, NetRef destination)
{
 if (self.failed) { return INVALID_NET_REF; }
 DeltaNetOperation metadata = self.operations[(sz)descriptor];
 NetRef operation = self.agent(NET_OPERATION_AGENT,
  (usz)metadata.arity + (usz)(metadata.internal ? 1 : 2), metadata.span,
  (uint)metadata.type_id, 0, descriptor);
 NetRef demand = self.agent(NET_DEMAND_AGENT, 1, metadata.span);
 self.link(self.principal(operation), self.principal(demand));
 self.link(self.aux(demand, 0), destination);
 return operation;
}

fn uint DeltaNetCompileContext.simple_signature(&self, usz arity, bool internal,
 mitos::TypeId[] types = {}, mitos::TypeId result = mitos::TYPE_ID_ANY)
{
 if (!self.charge(1, (usz)DeltaNetSignature::size * 32)
  || !self.charge(arity, (usz)mitos::MethodTypePattern::size)) { return 0; }
 DeltaNetSignature signature = { .internal = internal };
 signature.parameters = alloc::new_array(self.allocator, mitos::MethodTypePattern, (sz)arity);
 foreach (index, &parameter : signature.parameters)
 {
  mitos::TypeId type_id = index < types.len ? types[index] : mitos::TYPE_ID_ANY;
  *parameter = { .kind = type_id == mitos::TYPE_ID_ANY ? mitos::MethodTypePatternKind.METHOD_PATTERN_ANY
   : mitos::MethodTypePatternKind.METHOD_PATTERN_EXACT, .type_id = type_id };
 }
 signature.result = { .kind = result == mitos::TYPE_ID_ANY ? mitos::MethodTypePatternKind.METHOD_PATTERN_ANY
  : mitos::MethodTypePatternKind.METHOD_PATTERN_EXACT, .type_id = result };
 return self.register_signature(signature, true);
}

fn DeltaNetFunctionBuild DeltaNetCompileContext.begin_function(&self, uint signature_id,
 String[] names, DeltaNetBinding* outer, ulong level)
{
 DeltaNetFunctionBuild function;
 if (self.failed) { return function; }
 DeltaNetSignature signature = self.signatures[(sz)signature_id];
 usz arity = signature.type_variables.len + names.len + (signature.internal ? 0 : 2);
 if (!arity || !self.charge(arity, (usz)DeltaNetBinding::size))
 {
  self.fail("executable function requires an explicit graph argument");
  return function;
 }
 function.node = self.agent(NET_FUNCTION_AGENT, 1 + signature.captured_type_variables.len,
  signature.span, (uint)signature.runtime_type, 0, signature_id);
 function.bindings = alloc::new_array(self.allocator, DeltaNetBinding, (sz)arity);
 NetRef destination = self.aux(function.node, 0);
 function.scope = outer;
 foreach (index, &binding : function.bindings)
 {
  if (!self.resources(2)) { break; }
  NetRef abstraction = new_fan(self.net);
  Fan fan = self.net.nodes.get_ref(abstraction).agent.fan;
  self.link(fan.principal, destination);
  destination = fan.left;
  bool type_variable = index < signature.type_variables.len;
  String name = type_variable ? signature.type_variables[index]
   : index - signature.type_variables.len < names.len
    ? names[index - signature.type_variables.len] : "";
  binding.init(function.scope, name, fan.right, level + 1, type_variable);
  function.scope = binding;
 }
 function.body = destination;
 return function;
}

fn void DeltaNetCompileContext.end_function(&self, DeltaNetFunctionBuild* function)
{
 foreach (&binding : function.bindings) { self.close_binding(binding); }
 alloc::free(self.allocator, function.bindings);
 function.bindings = {};
}

fn void DeltaNetCompileContext.return_value(&self, DeltaNetBinding* value,
 DeltaNetBinding* k, DeltaNetBinding* h, NetRef destination, ulong level, uint span)
{
 uint descriptor = self.operation({ .kind = NET_RETURN, .arity = 1, .span = span });
 NetRef operation = self.operation_node(descriptor, destination);
 self.use(value, self.aux(operation, 0), level);
 self.use(k, self.aux(operation, 1), level);
 self.use(h, self.aux(operation, 2), level);
}

fn NetRef DeltaNetCompileContext.literal(&self, mitos::DeltaNode* node)
{
 AgentType kind = node.kind == mitos::DeltaNodeKind.DELTA_STRING ? STRING_AGENT
  : node.kind == mitos::DeltaNodeKind.DELTA_TYPE_VALUE ? TYPE_VALUE_AGENT : I64_AGENT;
 NetRef literal = self.agent(kind, 0, node.span,
  (uint)(node.runtime_type ? node.runtime_type : node.static_type),
  node.kind == mitos::DeltaNodeKind.DELTA_TYPE_VALUE ? (long)node.descriptor : node.integer);
 if (kind == STRING_AGENT && self.charge(node.string_value.len + 1, 1))
 {
  PracticalAgent* string = &self.net.nodes.get_ref(literal).agent.practical;
  // Net payloads always use mem, independently of metadata's allocator.
  string.text = node.string_value.copy(mem);
  string.owns_text = true;
  net_account_node_payload_allocate(self.net, self.net.nodes.get_ref(literal),
   node.string_value.len);
 }
 return literal;
}

// Layouts prove immutable value sharing, but callable layouts deliberately stay
// affine: their lexical producer and actual captures need a separate proof.
fn bool DeltaNetCompileContext.independent_type(&self, mitos::TypeId id, usz depth = 0)
{
 if (depth >= DELTA_NET_COMPILE_MAX_DEPTH
  || ++self.source_work > mitos::DELTA_MAX_EVALUATION_STEPS) return false;
 mitos::TypeDescriptor* type = mitos::type_descriptor(&self.program.types, id);
 if (!type || type.kind == mitos::TypeDescriptorKind.TYPE_DESCRIPTOR_ABSTRACT
  || (type.layout.copy_policy != mitos::CopyPolicy.COPY_TRIVIAL
   && type.layout.copy_policy != mitos::CopyPolicy.COPY_SHARED_IMMUTABLE)) return false;
 if (type.layout.kind == mitos::LayoutKind.LAYOUT_SEQUENCE && id != mitos::TYPE_ID_STRING)
 {
  // Array/Spread's container policy alone says nothing about its elements.
  if (type.arguments.len != 1 || !self.independent_type(type.arguments[0], depth + 1))
  { return false; }
 }
 return true;
}

fn bool DeltaNetCompileContext.independent_generic(&self, mitos::DeltaNode* node)
{
 if (node.descriptor >= self.independent_generics.len) return false;
 char* cached = &self.independent_generics[node.descriptor];
 if (*cached) return *cached == 1;
 *cached = 2;
 mitos::GenericFunction* generic = &self.program.methods.generics[(sz)node.descriptor];
 if (!generic.methods.len()) return false;
 foreach (index, &method : generic.methods)
 {
  if (++self.source_work > mitos::DELTA_MAX_EVALUATION_STEPS
   || method.function_index >= self.program.method_roots.len
   || method.function_index >= self.program.effects.rows.len) return false;
  mitos::DeltaMethodRoot* root = &self.program.method_roots[method.function_index];
  mitos::DeltaEffectRowDescriptor* row = &self.program.effects.rows[method.function_index];
  // Every possible dispatch target must be an actual closed source definition.
  // Inference already solved recursive SCCs with its bounded worklist; never
  // recurse into method bodies here or trust a default-empty call-site row.
  if (!mitos::delta_node(self.program, root.root)
   || root.generic_index != node.descriptor || root.method_index != (usz)index
   || root.function_index != method.function_index
   || row.function_index != method.function_index
   || mitos::delta_effect_row_has_effects(&row.inferred)
   || mitos::delta_effect_row_has_effects(&root.effect_row)) return false;
 }
 *cached = 1;
 return true;
}

fn bool DeltaNetCompileContext.independent_captures(&self, mitos::DeltaNodeId id,
 DeltaNetBinding* scope, DeltaNetCaptureScope* bound, usz depth)
{
 if (depth >= DELTA_NET_COMPILE_MAX_DEPTH
  || ++self.source_work > mitos::DELTA_MAX_EVALUATION_STEPS) return false;
 mitos::DeltaNode* node = mitos::delta_node(self.program, id);
 if (!node) return false;
 if (node.kind == mitos::DeltaNodeKind.DELTA_LOCAL)
 {
  for (DeltaNetCaptureScope* current = bound; current; current = current.parent)
  {
   foreach (name : current.names) { if (name == node.name) return true; }
  }
  return self.independent_operand(id, scope, depth + 1);
 }
 // Handler scopes and continuation authority require more than value-copy
 // metadata. Keep such closures ordered even when their residual row is empty.
 if (node.kind == mitos::DeltaNodeKind.DELTA_HANDLER
  || node.kind == mitos::DeltaNodeKind.DELTA_RESUME
  || node.kind == mitos::DeltaNodeKind.DELTA_ABORT) return false;
 DeltaNetCaptureScope nested = { .parent = bound, .names = node.names };
 foreach (index, input : node.inputs)
 {
  bool binds = node.kind == mitos::DeltaNodeKind.DELTA_LAMBDA
   || (node.kind == mitos::DeltaNodeKind.DELTA_LET && index == 1)
   || (node.kind == mitos::DeltaNodeKind.DELTA_PARALLEL_JOIN
    && (usz)index == node.names.len);
  if (!self.independent_captures(input, scope, binds ? &nested : bound, depth + 1))
  { return false; }
 }
 foreach (&branch : node.branches)
 {
  DeltaNetCaptureScope arm = { .parent = bound, .names = branch.bindings };
  if (!self.independent_captures(branch.body, scope, &arm, depth + 1)) return false;
 }
 return true;
}

fn bool DeltaNetCompileContext.independent_callable(&self, mitos::DeltaNodeId id,
 DeltaNetBinding* scope, usz depth)
{
 if (depth >= DELTA_NET_COMPILE_MAX_DEPTH
  || ++self.source_work > mitos::DELTA_MAX_EVALUATION_STEPS) return false;
 mitos::DeltaNode* node = mitos::delta_node(self.program, id);
 if (!node) return false;
 if (node.kind == mitos::DeltaNodeKind.DELTA_LOCAL)
 {
  DeltaNetBinding* binding = delta_net_compile_lookup(scope, node.name);
  return binding && binding.source
   && self.independent_callable(binding.source, binding.source_scope, depth + 1);
 }
 if (node.kind != mitos::DeltaNodeKind.DELTA_LAMBDA || node.inputs.len != 1
  || mitos::delta_effect_row_has_effects(&node.effect_row)) return false;
 DeltaNetCaptureScope bound = { .names = node.names };
 return self.independent_captures(node.inputs[0], scope, &bound, depth + 1);
}

// Positive purity and capture proofs only. Unknown callable parameters and
// opaque producers stay ordered even if their function type has an empty row.
fn bool DeltaNetCompileContext.independent_operand(&self, mitos::DeltaNodeId id,
 DeltaNetBinding* scope, usz depth = 0)
{
 if (depth >= DELTA_NET_COMPILE_MAX_DEPTH
  || ++self.source_work > mitos::DELTA_MAX_EVALUATION_STEPS) return false;
 mitos::DeltaNode* node = mitos::delta_node(self.program, id);
 if (!node || mitos::delta_effect_row_has_effects(&node.effect_row)) return false;
 switch (node.kind)
 {
  case mitos::DeltaNodeKind.DELTA_I64:
  case mitos::DeltaNodeKind.DELTA_STRING:
  case mitos::DeltaNodeKind.DELTA_TYPE_VALUE: return true;
  case mitos::DeltaNodeKind.DELTA_LOCAL:
   if (self.independent_type(node.static_type, depth + 1)
    || self.independent_callable(id, scope, depth + 1)) return true;
   DeltaNetBinding* binding = delta_net_compile_lookup(scope, node.name);
   return binding && binding.source
    && self.independent_operand(binding.source, binding.source_scope, depth + 1);
  case mitos::DeltaNodeKind.DELTA_LAMBDA:
   return self.independent_callable(id, scope, depth + 1);
  case mitos::DeltaNodeKind.DELTA_APPLY:
   if (!node.inputs.len
    || !self.independent_callable(node.inputs[0], scope, depth + 1)) return false;
   foreach (input : node.inputs[1..])
    if (!self.independent_operand(input, scope, depth + 1)) return false;
   return true;
  case mitos::DeltaNodeKind.DELTA_GENERIC_CALL:
   if (!self.independent_generic(node)) return false;
   foreach (input : node.inputs)
    if (!self.independent_operand(input, scope, depth + 1)) return false;
   return true;
  case mitos::DeltaNodeKind.DELTA_PRIMITIVE:
  case mitos::DeltaNodeKind.DELTA_CONSTRUCTOR:
  case mitos::DeltaNodeKind.DELTA_TYPE_ASSERT:
  case mitos::DeltaNodeKind.DELTA_TYPE_OF:
  case mitos::DeltaNodeKind.DELTA_SPREAD:
  case mitos::DeltaNodeKind.DELTA_GATHER:
  case mitos::DeltaNodeKind.DELTA_ARRAY_OF:
  case mitos::DeltaNodeKind.DELTA_ARRAY_LENGTH:
  case mitos::DeltaNodeKind.DELTA_ARRAY_AT:
   foreach (input : node.inputs)
    if (!self.independent_operand(input, scope, depth + 1)) return false;
   return true;
  default: return false;
 }
}

fn bool DeltaNetCompileContext.independent_operands(&self, DeltaNetOperand[] operands,
 uint descriptor, DeltaNetBinding* scope, DeltaNetBinding* resume,
 DeltaNetBinding* k, DeltaNetBinding* h, NetRef destination, ulong level)
{
 usz count = operands.len;
 // The collector needs one parameter per operand; worker width is not a
 // language-level independence limit.
 if (count < 2 || count > (usz)mitos::MITOS_MAX_PARAMETERS) return false;
 bool work = false;
 bool effect_roots = false;
 foreach (operand : operands)
 {
  if (operand.value) return false;
  mitos::DeltaNode* node = mitos::delta_node(self.program, operand.expression);
  if (!node) return false;
  if (node.kind == mitos::DeltaNodeKind.DELTA_EFFECT)
  {
   // This is a copy/independence proof of the argument computations, NOT a
   // purity claim for the operation. Runtime host contracts authorize overlap.
   // A lexical handler instead threads h through the AUTO_JOIN cursor in
   // source order, preserving State updates and ordinary handler semantics.
   foreach (input : node.inputs)
    if (!self.independent_operand(input, scope)) return false;
   effect_roots = true;
  }
  else if (!self.independent_operand(operand.expression, scope)) return false;
  if (node.kind != mitos::DeltaNodeKind.DELTA_I64
   && node.kind != mitos::DeltaNodeKind.DELTA_STRING
   && node.kind != mitos::DeltaNodeKind.DELTA_TYPE_VALUE
   && node.kind != mitos::DeltaNodeKind.DELTA_LOCAL) work = true;
 }
 if (!work) return false;
 DeltaNetOperation source = self.operations[(sz)descriptor];
 uint waiting = self.operation({ .kind = NET_JOIN_WAIT, .span = source.span,
  .arity = (uint)count + 1, .source_order = source.source_order });
 uint joined = self.operation({ .kind = effect_roots ? NET_AUTO_JOIN : NET_JOIN, .span = source.span,
  .arity = (uint)count + 1, .source_order = source.source_order, .target = waiting });
 NetRef operation = self.operation_node(joined, destination);
 if (!self.charge(count, (usz)String::size)) return true;
 String[] names = alloc::new_array(self.allocator, String, (sz)count);
 defer alloc::free(self.allocator, names);
 uint signature = self.simple_signature(count, false);
 DeltaNetFunctionBuild collector = self.begin_function(signature, names, scope, level);
 if (self.failed) { self.end_function(&collector); return true; }
 foreach (index, &operand : operands) operand.value = &collector.bindings[index];
 self.operands(operands, descriptor, scope, resume,
  &collector.bindings[count], &collector.bindings[count + 1], collector.body, level);
 foreach (&operand : operands) operand.value = null;
 self.end_function(&collector);
 foreach (index, operand : operands)
 {
  NetRef thunk = self.body_function(operand.expression, {}, {}, scope, level, false, resume);
  self.link(self.principal(thunk), self.aux(operation, (usz)index));
 }
 self.link(self.principal(collector.node), self.aux(operation, count));
 self.use(k, self.aux(operation, count + 1), level);
 self.use(h, self.aux(operation, count + 2), level);
 return true;
}

// Stage the continuation spine without recursing over source width. Every
// function keeps its bindings alive until the reverse pass consumes its body
// and argument computation. Only expression nesting spends compilation depth.
fn void DeltaNetCompileContext.operands(&self, DeltaNetOperand[] operands,
 uint descriptor, DeltaNetBinding* scope, DeltaNetBinding* resume,
 DeltaNetBinding* k, DeltaNetBinding* h, NetRef destination, ulong level)
{
 if (self.failed) { return; }
 if (self.independent_operands(operands, descriptor, scope, resume,
  k, h, destination, level)) return;
 usz count = 0;
 foreach (&operand : operands)
 {
  if (operand.value) { continue; }
  mitos::DeltaNode* node = mitos::delta_node(self.program, operand.expression);
  if (!node)
  {
   self.fail("invalid expression identity in typed net input");
   return;
  }
  operand.direct = node.kind == mitos::DeltaNodeKind.DELTA_I64
   || node.kind == mitos::DeltaNodeKind.DELTA_STRING
   || node.kind == mitos::DeltaNodeKind.DELTA_TYPE_VALUE
   || node.kind == mitos::DeltaNodeKind.DELTA_LOCAL;
  if (!operand.direct) { count++; }
 }
 if (!self.charge(count, (usz)DeltaNetOperandContinuation::size)) { return; }
 DeltaNetOperandContinuation[] continuations;
 if (count) { continuations = alloc::new_array(self.allocator, DeltaNetOperandContinuation, (sz)count); }
 defer alloc::free(self.allocator, continuations);
 usz built = 0;
 foreach (index, &operand : operands)
 {
  if (operand.value || operand.direct) { continue; }
  DeltaNetOperandContinuation* stage = &continuations[built++];
  stage.operand = (usz)index;
  stage.handler = h;
  stage.destination = destination;
  String[2] names = { "", "" };
  stage.function = self.begin_function(self.image.continuation_signature, names[..], scope, level);
  if (self.failed) { break; }
  operand.value = &stage.function.bindings[0];
  // Each next_h, not the caller's old h, feeds the following computation.
  h = &stage.function.bindings[1];
  destination = stage.function.body;
 }
 if (!self.failed)
 {
  NetRef operation = self.operation_node(descriptor, destination);
  foreach (index, operand : operands)
  {
   NetRef port = self.aux(operation, (usz)index);
   if (operand.value) { self.use(operand.value, port, level); }
   else
   {
    // Literals and lexical wires are already values, so neither a return
    // operation nor a handler-threading continuation is needed for them.
    mitos::DeltaNode* node = mitos::delta_node(self.program, operand.expression);
    if (node.kind == mitos::DeltaNodeKind.DELTA_LOCAL)
    { self.use(delta_net_compile_lookup(scope, node.name), port, level); }
    else
    { self.link(self.principal(self.literal(node)), port); }
   }
  }
  DeltaNetOperation metadata = self.operations[(sz)descriptor];
  if (!metadata.internal)
  {
   self.use(k, self.aux(operation, operands.len), level);
   self.use(h, self.aux(operation, operands.len + 1), level);
  }
 }
 while (built)
 {
  DeltaNetOperandContinuation* stage = &continuations[--built];
  operands[stage.operand].value = null;
  if (!self.failed)
  {
   DeltaNetBinding next;
   next.init(null, "", self.principal(stage.function.node), level);
   self.expression(operands[stage.operand].expression, scope, resume, &next,
    stage.handler, stage.destination, level);
   self.close_binding(&next);
  }
  self.end_function(&stage.function);
 }
}

fn NetRef DeltaNetCompileContext.body_function(&self, mitos::DeltaNodeId body,
 String[] names, mitos::TypeId[] types, DeltaNetBinding* scope,
 ulong level, bool clause = false, DeltaNetBinding* inherited_resume = null)
{
 uint signature = self.simple_signature(names.len, false, types);
 DeltaNetFunctionBuild function = self.begin_function(signature, names, scope, level);
 if (!self.failed)
 {
  usz count = function.bindings.len;
  DeltaNetBinding* resume = clause ? &function.bindings[count - 3] : inherited_resume;
  self.expression(body, function.scope, resume, &function.bindings[count - 2],
   &function.bindings[count - 1], function.body, level);
 }
 self.end_function(&function);
 return function.node;
}

fn void DeltaNetCompileContext.collect_lambdas(&self, mitos::SurfaceExpr* expression, usz depth = 0)
{
 if (!expression || self.failed) { return; }
 if (depth >= DELTA_NET_COMPILE_MAX_DEPTH || ++self.source_work > DELTA_NET_COMPILE_MAX_NODES)
 {
  self.fail("source signature traversal exceeds the compilation limit");
  return;
 }
 switch (expression.kind)
 {
  case mitos::SurfaceExprKind.SURFACE_LAMBDA:
   if (self.charge(1, (usz)void*::size * 32)) { self.lambdas.push(expression); }
   self.collect_lambdas(expression.data.lambda.body, depth + 1);
  case mitos::SurfaceExprKind.SURFACE_APPLICATION:
   self.collect_lambdas(expression.data.application.callee, depth + 1);
   foreach (argument : expression.data.application.arguments)
   { self.collect_lambdas(argument, depth + 1); }
  case mitos::SurfaceExprKind.SURFACE_EFFECT_OPERATION:
   foreach (argument : expression.data.effect_operation.arguments)
   { self.collect_lambdas(argument, depth + 1); }
  case mitos::SurfaceExprKind.SURFACE_BINARY:
   self.collect_lambdas(expression.data.binary.left, depth + 1);
   self.collect_lambdas(expression.data.binary.right, depth + 1);
  case mitos::SurfaceExprKind.SURFACE_DEFINITION:
   self.collect_lambdas(expression.data.definition.value, depth + 1);
   self.collect_lambdas(expression.data.definition.body, depth + 1);
  case mitos::SurfaceExprKind.SURFACE_MATCH:
   self.collect_lambdas(expression.data.match_expr.scrutinee, depth + 1);
   foreach (&arm : expression.data.match_expr.arms)
   { self.collect_lambdas(arm.body, depth + 1); }
  case mitos::SurfaceExprKind.SURFACE_PARALLEL:
   foreach (&binding : expression.data.parallel.bindings)
   { self.collect_lambdas(binding.value, depth + 1); }
   self.collect_lambdas(expression.data.parallel.result, depth + 1);
  case mitos::SurfaceExprKind.SURFACE_HANDLER:
   self.collect_lambdas(expression.data.handler.initial_state, depth + 1);
   self.collect_lambdas(expression.data.handler.handled, depth + 1);
   foreach (&clause : expression.data.handler.clauses)
   { self.collect_lambdas(clause.body, depth + 1); }
   self.collect_lambdas(expression.data.handler.return_clause.body, depth + 1);
  case mitos::SurfaceExprKind.SURFACE_RESUME:
   self.collect_lambdas(expression.data.resume.value, depth + 1);
   self.collect_lambdas(expression.data.resume.next_state, depth + 1);
  default: break;
 }
}

fn mitos::SurfaceExpr* DeltaNetCompileContext.source_lambda(&self, uint span)
{
 if (!span || span > self.program.spans.len) { return null; }
 mitos::MitosSpan location = self.program.spans[span - 1];
 foreach (expression : self.lambdas)
 {
  if (++self.source_work > mitos::DELTA_MAX_EVALUATION_STEPS)
  {
   self.fail("source signature lookup exceeds the compilation work limit");
   return null;
  }
  if (expression.span.source_id == location.source_id
   && expression.span.start.offset == location.start.offset
   && expression.span.end.offset == location.end.offset) { return expression; }
 }
 return null;
}

fn bool delta_net_compile_has_name(List{String}* names, String name) @private
{
 foreach (existing : *names) { if (existing == name) { return true; } }
 return false;
}

fn mitos::MethodTypePattern DeltaNetCompileContext.pattern(&self,
 mitos::TypeExpr* expression, List{String}* variables, usz depth = 0)
{
 mitos::MethodTypePattern result;
 if (self.failed) { return result; }
 if (depth >= DELTA_NET_COMPILE_MAX_DEPTH)
 {
  self.fail("lambda signature exceeds the type nesting limit");
  return result;
 }
 if (!expression) { return { .kind = mitos::MethodTypePatternKind.METHOD_PATTERN_ANY, .type_id = mitos::TYPE_ID_ANY }; }
 result.span = expression.span;
 mitos::TypeId named = mitos::find_type(&self.program.types, expression.name);
 if (!named && expression.kind == mitos::TypeExprKind.TYPE_EXPR_NAMED
  && expression.name.len == 1 && expression.name[0] >= 'A' && expression.name[0] <= 'Z')
 {
  if (!self.charge(expression.name.len + 1, 2)) { return result; }
  result.kind = mitos::MethodTypePatternKind.METHOD_PATTERN_VARIABLE;
  result.name = expression.name.copy(self.allocator);
  if (!delta_net_compile_has_name(variables, expression.name))
  {
   if (self.charge(1, (usz)String::size * 96))
   { variables.push(expression.name.copy(self.allocator)); }
  }
  return result;
 }
 mitos::TypeDescriptor* descriptor = mitos::type_descriptor(&self.program.types, named);
 if (!descriptor || descriptor.arity != expression.arguments.len)
 {
  self.fail("unknown or incorrectly applied type in lambda signature");
  return result;
 }
 result.type_id = named;
 result.kind = expression.kind == mitos::TypeExprKind.TYPE_EXPR_APPLICATION ? mitos::MethodTypePatternKind.METHOD_PATTERN_APPLICATION
  : named == mitos::TYPE_ID_ANY ? mitos::MethodTypePatternKind.METHOD_PATTERN_ANY : mitos::MethodTypePatternKind.METHOD_PATTERN_EXACT;
 if (!self.charge(expression.arguments.len, (usz)mitos::MethodTypePattern::size)) { return result; }
 result.arguments = alloc::new_array(self.allocator, mitos::MethodTypePattern, expression.arguments.len);
 foreach (index, &argument : expression.arguments)
 {
  result.arguments[index] = self.pattern(argument.value, variables, depth + 1);
 }
 return result;
}

fn mitos::MethodTypePattern DeltaNetCompileContext.copy_pattern(&self,
 mitos::MethodTypePattern* pattern, usz depth = 0)
{
 mitos::MethodTypePattern result;
 if (self.failed) { return result; }
 if (depth >= DELTA_NET_COMPILE_MAX_DEPTH)
 {
  self.fail("method signature exceeds the type nesting limit");
  return result;
 }
 if (!self.charge(pattern.name.len + 1, 1)
  || !self.charge(pattern.arguments.len, (usz)mitos::MethodTypePattern::size)) { return result; }
 result = *pattern;
 result.name = pattern.name.copy(self.allocator);
 result.arguments = alloc::new_array(self.allocator, mitos::MethodTypePattern, pattern.arguments.len);
 foreach (index, &argument : pattern.arguments)
 { result.arguments[index] = self.copy_pattern(argument, depth + 1); }
 return result;
}

fn uint DeltaNetCompileContext.lambda_signature(&self, mitos::DeltaNode* node, DeltaNetBinding* scope)
{
 mitos::SurfaceExpr* expression = self.source_lambda(node.span);
 if (!expression)
 {
  self.fail("source lambda signature is unavailable during net compilation", node.span);
  return 0;
 }
 if (!self.charge(1, (usz)DeltaNetSignature::size * 32)
  || !self.charge(node.names.len, (usz)mitos::MethodTypePattern::size)) { return 0; }
 DeltaNetSignature signature = { .span = node.span, .runtime_type = node.runtime_type };
 signature.parameters = alloc::new_array(self.allocator, mitos::MethodTypePattern, node.names.len);
 List{String} variables;
 List{String} fresh;
 List{String} captured;
 variables.init(self.allocator, 0); fresh.init(self.allocator, 0); captured.init(self.allocator, 0);
 defer variables.free();
 defer fresh.free();
 defer captured.free();
 mitos::LambdaExpr* lambda = &expression.data.lambda;
 foreach (index, &parameter : signature.parameters)
 {
  mitos::TypeExpr* annotation = index < lambda.parameter_annotations.len
   ? lambda.parameter_annotations[index].value : null;
  *parameter = self.pattern(annotation, &variables);
 }
 signature.result = self.pattern(lambda.result.value, &variables);
 foreach (variable : variables)
 {
  DeltaNetBinding* outer = delta_net_compile_lookup(scope, variable);
  if (outer && outer.type_variable) { captured.push(variable); }
  else { fresh.push(variable); }
 }
 // A type variable used only in the lambda body must remain a lexical wire;
 // metadata needs it as well when a nested declared signature refers to it.
 signature.type_variables = fresh.to_array(self.allocator);
 signature.captured_type_variables = captured.to_array(self.allocator);
 signature.effects = self.copy_effects(&node.effect_row);
 return self.register_signature(signature);
}

fn uint DeltaNetCompileContext.method_signature(&self, mitos::DeltaMethodRoot* method)
{
 if (method.generic_index >= (usz)self.program.methods.generics.len())
 {
  self.fail("method template references an invalid generic descriptor");
  return 0;
 }
 mitos::GenericFunction* generic = &self.program.methods.generics[(sz)method.generic_index];
 if (method.method_index >= (usz)generic.methods.len())
 {
  self.fail("method template references an invalid method descriptor");
  return 0;
 }
 mitos::MethodDescriptor* descriptor = &generic.methods[(sz)method.method_index];
 if (!self.charge(1, (usz)DeltaNetSignature::size * 32)
  || !self.charge(descriptor.parameters.len, (usz)mitos::MethodTypePattern::size)
  || !self.charge(descriptor.type_variables.len, (usz)String::size)) { return 0; }
 DeltaNetSignature signature;
 signature.parameters = alloc::new_array(self.allocator, mitos::MethodTypePattern, descriptor.parameters.len);
 foreach (index, &parameter : descriptor.parameters)
 { signature.parameters[index] = self.copy_pattern(parameter); }
 signature.result = self.copy_pattern(&descriptor.result);
 signature.type_variables = alloc::new_array(self.allocator, String, descriptor.type_variables.len);
 foreach (index, variable : descriptor.type_variables)
 {
  if (self.charge(variable.len + 1, 1))
  { signature.type_variables[index] = variable.copy(self.allocator); }
 }
 signature.effects = self.copy_effects(&method.effect_row);
 return self.register_signature(signature);
}

fn void DeltaNetCompileContext.let_expression(&self, mitos::DeltaNode* node,
 DeltaNetBinding* scope, DeltaNetBinding* resume, DeltaNetBinding* k,
 DeltaNetBinding* h, NetRef destination, ulong level)
{
 if (node.inputs.len != 2 || node.names.len != 1)
 {
  self.fail("invalid lexical binding in typed net input", node.span);
  return;
 }
 String[2] names = { node.names[0], "" };
 DeltaNetFunctionBuild continuation = self.begin_function(self.image.continuation_signature,
  names[..], scope, level);
 if (!self.failed)
 {
  // The initializer is evaluated before this continuation. Retain only its
  // compile-time lexical provenance, never a runtime source lookup.
  continuation.bindings[0].source = node.inputs[0];
  continuation.bindings[0].source_scope = scope;
  self.expression(node.inputs[1], continuation.scope, resume, k,
   &continuation.bindings[1], continuation.body, level);
  DeltaNetBinding next;
  next.init(null, "", self.principal(continuation.node), level);
  self.expression(node.inputs[0], scope, resume, &next, h, destination, level);
  self.close_binding(&next);
 }
 self.end_function(&continuation);
}

fn void DeltaNetCompileContext.parallel_expression(&self, mitos::DeltaNode* node,
 DeltaNetBinding* scope, DeltaNetBinding* resume, DeltaNetBinding* k, DeltaNetBinding* h,
 NetRef destination, ulong level)
{
 if (node.inputs.len != node.names.len + 1)
 {
  self.fail("invalid parallel join in typed net input", node.span);
  return;
 }
 uint waiting = self.operation({ .kind = NET_JOIN_WAIT, .span = node.span,
  .arity = (uint)node.names.len + 1, .source_order = node.descriptor });
 uint descriptor = self.operation({ .kind = NET_JOIN, .span = node.span,
  .arity = (uint)node.names.len + 1, .source_order = node.descriptor, .target = waiting });
 NetRef operation = self.operation_node(descriptor, destination);
 // Every root sees exactly the outer lexical scope. Join binders are created
 // only for the result function, so siblings cannot depend on one another.
 foreach (index, name : node.names)
 {
  NetRef thunk = self.body_function(node.inputs[index], {}, {}, scope, level, false, resume);
  self.link(self.principal(thunk), self.aux(operation, (usz)index));
 }
 NetRef join = self.body_function(node.inputs[node.names.len], node.names, node.types,
  scope, level, false, resume);
 self.link(self.principal(join), self.aux(operation, node.names.len));
 self.use(k, self.aux(operation, node.names.len + 1), level);
 self.use(h, self.aux(operation, node.names.len + 2), level);
}

fn void DeltaNetCompileContext.match_expression(&self, mitos::DeltaNode* node,
 DeltaNetBinding* scope, DeltaNetBinding* resume, DeltaNetBinding* k,
 DeltaNetBinding* h, NetRef destination, ulong level)
{
 if (node.inputs.len != 1 || !node.branches.len)
 {
  self.fail("invalid match in typed net input", node.span);
  return;
 }
 usz count = node.branches.len + 1;
 if (!self.charge(count, (usz)DeltaNetOperand::size + (usz)DeltaNetBinding::size)
  || !self.charge(node.branches.len, (usz)uint::size * 2)) { return; }
 DeltaNetOperation metadata = { .kind = NET_MATCH, .span = node.span, .arity = (uint)count };
 metadata.constructors = alloc::new_array(self.allocator, uint, node.branches.len);
 metadata.branch_arities = alloc::new_array(self.allocator, uint, node.branches.len);
 DeltaNetOperand[] operands = alloc::new_array(self.allocator, DeltaNetOperand, (sz)count);
 DeltaNetBinding[] branches = alloc::new_array(self.allocator, DeltaNetBinding, node.branches.len);
 defer alloc::free(self.allocator, operands);
 defer alloc::free(self.allocator, branches);
 operands[0].expression = node.inputs[0];
 foreach (index, &branch : node.branches)
 {
  metadata.constructors[index] = branch.wildcard ? uint::max : branch.constructor;
  metadata.branch_arities[index] = (uint)branch.bindings.len;
  NetRef function = self.body_function(branch.body, branch.bindings, {}, scope, level, false, resume);
  branches[index].init(null, "", self.principal(function), level);
  operands[index + 1].value = &branches[index];
 }
 uint descriptor = self.operation(metadata);
 self.operands(operands, descriptor, scope, resume, k, h, destination, level);
 foreach (&branch : branches) { self.close_binding(branch); }
}

fn void DeltaNetCompileContext.handler_expression(&self, mitos::DeltaNode* node,
 DeltaNetBinding* scope, DeltaNetBinding* resume, DeltaNetBinding* k,
 DeltaNetBinding* h, NetRef destination, ulong level)
{
 if (node.descriptor >= self.program.effects.handlers.len)
 {
  self.fail("invalid handler descriptor in typed net input", node.span);
  return;
 }
 mitos::DeltaHandlerDescriptor* handler = &self.program.effects.handlers[node.descriptor];
 bool stateful = node.name.len > 0;
 usz count = handler.clauses.len + 3;
 if (node.inputs.len != handler.clauses.len + (stateful ? 3 : 2)
  || (stateful && node.types.len != 1))
 {
  self.fail("invalid handler operands in typed net input", node.span);
  return;
 }
 if (!self.charge(count, (usz)DeltaNetOperand::size + (usz)DeltaNetBinding::size)
  || !self.charge(handler.clauses.len, (usz)DeltaNetClause::size)) { return; }
 DeltaNetOperation metadata = { .kind = NET_HANDLE, .span = node.span,
  .arity = (uint)count, .stateful = stateful, .source_order = handler.source_order,
  .type_id = stateful ? node.types[0] : mitos::TYPE_ID_UNIT };
 metadata.clauses = alloc::new_array(self.allocator, DeltaNetClause, handler.clauses.len);
 DeltaNetOperand[] operands = alloc::new_array(self.allocator, DeltaNetOperand, (sz)count);
 DeltaNetBinding[] values = alloc::new_array(self.allocator, DeltaNetBinding, (sz)count);
 defer alloc::free(self.allocator, operands);
 defer alloc::free(self.allocator, values);
 NetRef handled = self.body_function(handler.handled, {}, {}, scope, level, false, resume);
 values[0].init(null, "", self.principal(handled), level);
 operands[0].value = &values[0];
 String[2] return_names = { handler.return_parameter, node.name };
 if (handler.return_parameter == node.name) { return_names[1] = ""; }
 mitos::TypeId[2] return_types = { handler.return_type, stateful ? node.types[0] : mitos::TYPE_ID_ANY };
 NetRef returned = self.body_function(handler.return_body,
  return_names[:(stateful ? 2 : 1)], return_types[:(stateful ? 2 : 1)], scope, level, false, resume);
 values[1].init(null, "", self.principal(returned), level);
 operands[1].value = &values[1];
 foreach (index, &clause : handler.clauses)
 {
  usz arity = clause.parameters.len + (stateful ? 2 : 1);
  if (!self.charge(arity, (usz)String::size + (usz)mitos::TypeId::size)
   || !self.charge(clause.parameter_types.len, (usz)mitos::TypeId::size)) { break; }
  metadata.clauses[index] = { .effect = clause.effect, .operation = clause.operation,
   .parameters = alloc::clone_slice(self.allocator, clause.parameter_types),
   .result = clause.result_type, .span = clause.span, .multi = clause.multi };
  String[] names = alloc::new_array(self.allocator, String, (sz)arity);
  mitos::TypeId[] types = alloc::new_array(self.allocator, mitos::TypeId, (sz)arity);
  foreach (parameter_index, name : clause.parameters)
  {
   names[parameter_index] = name;
   types[parameter_index] = clause.parameter_types[parameter_index];
  }
  if (stateful)
  {
   names[clause.parameters.len] = node.name;
   types[clause.parameters.len] = node.types[0];
   // Source clause parameters shadow the surrounding State binder.
   foreach (parameter : clause.parameters)
   {
    if (parameter == node.name) { names[clause.parameters.len] = ""; }
   }
  }
  names[arity - 1] = "";
  types[arity - 1] = mitos::TYPE_ID_ANY;
  NetRef function = self.body_function(clause.body, names, types, scope, level, true);
  alloc::free(self.allocator, names);
  alloc::free(self.allocator, types);
  values[index + 2].init(null, "", self.principal(function), level);
  operands[index + 2].value = &values[index + 2];
 }
 if (stateful) { operands[count - 1].expression = node.inputs[node.inputs.len - 1]; }
 else
 {
  NetRef unit = self.agent(I64_AGENT, 0, node.span, (uint)mitos::TYPE_ID_UNIT);
  values[count - 1].init(null, "", self.principal(unit), level);
  operands[count - 1].value = &values[count - 1];
 }
 uint descriptor = self.operation(metadata);
 self.operands(operands, descriptor, scope, resume, k, h, destination, level);
 foreach (index, &value : values)
 {
  if ((usz)index != count - 1 || !stateful) { self.close_binding(value); }
 }
}

// Declared function results are enforced by the runtime application boundary.
// Lowering marks and wraps only explicitly annotated method roots. Validate both
// typed-IR provenance and the matching parsed declaration before removing that
// duplicate; a user-authored typed binding at an unannotated root stays visible.
fn mitos::DeltaNodeId DeltaNetCompileContext.declared_result_body(
 &self, mitos::DeltaMethodRoot* method)
{
 if (method.function_index >= (usz)self.source.functions.len)
 {
  self.fail("method result provenance has no matching source declaration");
  return mitos::DELTA_NODE_INVALID;
 }
 bool declared = self.source.functions[(sz)method.function_index].result.value != null;
 if (method.has_declared_result != declared)
 {
  self.fail("method result provenance disagrees with its source declaration");
  return mitos::DELTA_NODE_INVALID;
 }
 if (!declared) { return method.root; }
 mitos::DeltaNode* node = mitos::delta_node(self.program, method.root);
 if (!node || node.kind != mitos::DeltaNodeKind.DELTA_TYPE_ASSERT
  || node.static_type != method.result_type
  || node.descriptor != (usz)method.result_type || node.inputs.len != 1)
 {
  self.fail("declared method result is missing its typed-IR boundary");
  return mitos::DELTA_NODE_INVALID;
 }
 return node.inputs[0];
}

fn void DeltaNetCompileContext.expression(&self, mitos::DeltaNodeId id,
 DeltaNetBinding* scope, DeltaNetBinding* resume, DeltaNetBinding* k,
 DeltaNetBinding* h, NetRef destination, ulong level)
{
 if (self.failed) { return; }
 if (++self.depth > DELTA_NET_COMPILE_MAX_DEPTH)
 {
  self.fail("executable net compilation exceeds the expression depth limit");
  self.depth--;
  return;
 }
 defer self.depth--;
 mitos::DeltaNode* node = mitos::delta_node(self.program, id);
 if (!node)
 {
  self.fail("invalid expression identity in typed net input");
  return;
 }
 switch (node.kind)
 {
  case mitos::DeltaNodeKind.DELTA_LOCAL:
   self.return_value(delta_net_compile_lookup(scope, node.name), k, h, destination, level, node.span);
   return;
  case mitos::DeltaNodeKind.DELTA_I64:
  case mitos::DeltaNodeKind.DELTA_STRING:
  case mitos::DeltaNodeKind.DELTA_TYPE_VALUE:
   NetRef literal = self.literal(node);
   DeltaNetBinding value;
   value.init(null, "", self.principal(literal), level);
   self.return_value(&value, k, h, destination, level, node.span);
   self.close_binding(&value);
   return;
  case mitos::DeltaNodeKind.DELTA_LAMBDA:
   if (node.inputs.len != 1)
   {
    self.fail("invalid lambda body in typed net input", node.span);
    return;
   }
   uint signature = self.lambda_signature(node, scope);
   DeltaNetCaptureSnapshot[] captures = self.capture_snapshot(scope);
   defer alloc::free(self.allocator, captures);
   DeltaNetFunctionBuild function = self.begin_function(signature, node.names, scope, level);
   if (!self.failed)
   {
    usz count = function.bindings.len;
    mitos::DeltaNodeId body = node.inputs[0];
    self.expression(body, function.scope, null, &function.bindings[count - 2],
     &function.bindings[count - 1], function.body, level);
    self.expose_captures(function.node, signature, captures, level);
    DeltaNetBinding closure;
    closure.init(null, "", self.principal(function.node), level);
    self.return_value(&closure, k, h, destination, level, node.span);
    self.close_binding(&closure);
   }
   self.end_function(&function);
   return;
  case mitos::DeltaNodeKind.DELTA_LET:
   self.let_expression(node, scope, resume, k, h, destination, level);
   return;
  case mitos::DeltaNodeKind.DELTA_PARALLEL_ROOT:
   if (node.inputs.len != 1)
   {
    self.fail("invalid parallel root in typed net input", node.span);
    return;
   }
   ulong previous_order = self.source_order;
   self.source_order = node.descriptor;
   self.expression(node.inputs[0], scope, resume, k, h, destination, level);
   self.source_order = previous_order;
   return;
  case mitos::DeltaNodeKind.DELTA_PARALLEL_JOIN:
   self.parallel_expression(node, scope, resume, k, h, destination, level);
   return;
  case mitos::DeltaNodeKind.DELTA_MATCH:
   self.match_expression(node, scope, resume, k, h, destination, level);
   return;
  case mitos::DeltaNodeKind.DELTA_HANDLER:
   self.handler_expression(node, scope, resume, k, h, destination, level);
   return;
  default: break;
 }
 DeltaNetOperation metadata = { .span = node.span, .target = (uint)node.descriptor,
  .source_order = self.source_order, .arity = (uint)node.inputs.len,
  .type_id = node.runtime_type ? node.runtime_type : node.static_type };
 switch (node.kind)
 {
  case mitos::DeltaNodeKind.DELTA_APPLY:
   metadata.kind = NET_CALL;
   if (!node.inputs.len) { self.fail("application is missing its callable", node.span); }
  case mitos::DeltaNodeKind.DELTA_GENERIC_CALL:
   metadata.kind = NET_GENERIC_CALL;
   if (node.descriptor >= (usz)self.program.methods.generics.len())
   { self.fail("invalid generic call descriptor", node.span); }
  case mitos::DeltaNodeKind.DELTA_CONSTRUCTOR:
   metadata.kind = NET_CONSTRUCT;
   if (node.descriptor >= self.program.constructors.len)
   { self.fail("invalid constructor descriptor", node.span); }
  case mitos::DeltaNodeKind.DELTA_PRIMITIVE:
   metadata.kind = NET_PRIMITIVE;
   if (node.descriptor >= self.program.primitives.len)
   { self.fail("invalid primitive descriptor", node.span); }
  case mitos::DeltaNodeKind.DELTA_TYPE_ASSERT:
   metadata.kind = NET_ASSERT_TYPE;
   metadata.type_id = (mitos::TypeId)node.descriptor;
  case mitos::DeltaNodeKind.DELTA_TYPE_OF: metadata.kind = NET_TYPE_OF;
  case mitos::DeltaNodeKind.DELTA_SPREAD:
   metadata.kind = NET_SPREAD;
   metadata.origin = node.descriptor;
   if (!metadata.origin || metadata.origin > self.program.image.nodes.len || !node.inputs.len)
   { self.fail("invalid source alternative origin", node.span); }
  case mitos::DeltaNodeKind.DELTA_GATHER: metadata.kind = NET_GATHER;
  case mitos::DeltaNodeKind.DELTA_ARRAY_OF: metadata.kind = NET_ARRAY_OF;
  case mitos::DeltaNodeKind.DELTA_ARRAY_LENGTH: metadata.kind = NET_ARRAY_LENGTH;
  case mitos::DeltaNodeKind.DELTA_ARRAY_AT: metadata.kind = NET_ARRAY_AT;
  case mitos::DeltaNodeKind.DELTA_FOR_EACH: metadata.kind = NET_FOR_EACH;
  case mitos::DeltaNodeKind.DELTA_EFFECT:
   metadata.kind = NET_PERFORM;
   metadata.effect = (mitos::EffectId)node.integer;
   metadata.type_id = node.result_type;
   if (node.descriptor >= self.program.effects.operations.len
    || node.types.len != node.inputs.len + 1)
   { self.fail("invalid concrete effect operation signature", node.span); }
   else if (self.charge(node.inputs.len, (usz)mitos::TypeId::size))
   { metadata.parameters = alloc::clone_slice(self.allocator, node.types[:node.inputs.len]); }
  case mitos::DeltaNodeKind.DELTA_RESUME:
   metadata.kind = NET_RESUME;
   metadata.stateful = node.inputs.len == 2;
   metadata.type_id = node.result_type;
   metadata.arity++;
   if (!resume || (node.inputs.len != 1 && node.inputs.len != 2))
   { self.fail("resumption has no lexical continuation wire", node.span); }
   else if (self.charge(node.types.len, (usz)mitos::TypeId::size))
   { metadata.parameters = alloc::clone_slice(self.allocator, node.types); }
  case mitos::DeltaNodeKind.DELTA_ABORT:
   metadata.kind = NET_ABORT;
   metadata.arity++;
   if (!resume) { self.fail("abort has no lexical continuation wire", node.span); }
   if (node.inputs.len != 1) { self.fail("invalid abort result operand", node.span); }
  default:
   self.fail("unsupported typed node kind in executable net compiler", node.span);
 }
 uint descriptor = self.operation(metadata);
 if (self.failed || !self.charge(metadata.arity, (usz)DeltaNetOperand::size)) { return; }
 DeltaNetOperand[] operands = alloc::new_array(self.allocator, DeltaNetOperand, (sz)metadata.arity);
 defer alloc::free(self.allocator, operands);
 usz prefix = node.kind == mitos::DeltaNodeKind.DELTA_RESUME
  || node.kind == mitos::DeltaNodeKind.DELTA_ABORT ? 1 : 0;
 if (prefix) { operands[0].value = resume; }
 foreach (index, input : node.inputs) { operands[(usz)index + prefix].expression = input; }
 self.operands(operands, descriptor, scope, resume, k, h, destination, level);
}

fn NetRef DeltaNetCompileContext.root(&self)
{
 // Each independent prototype starts fresh arena pages, accounted separately.
 if (!self.charge(1, (usz)stable_slot_arena::StableSlotPage{InterfacePort}::size
   + (usz)stable_slot_arena::StableSlotPage{Port}::size + 512)
  || !self.resources(0, 0)) { return INVALID_NET_REF; }
 return new_interface(self.net, ROOT, "");
}

fn DeltaNetCompileResult compile_delta_nets(mitos::DeltaProgram* program,
 mitos::Program* source, Allocator allocator = mem)
{
 DeltaNetCompileResult result = { .allocator = allocator, .image = { .allocator = allocator } };
 if (!program || !source)
 {
  result.diagnostics = alloc::new_array(allocator, mitos::MitosDiagnostic, 1);
  result.diagnostics[0].init(allocator, "net compilation requires typed staging and source signatures", {});
  return result;
 }
 DeltaNetCompileContext compiler = { .allocator = allocator, .program = program,
  .source = source, .image = &result.image };
 compiler.signatures.init(allocator, 0);
 compiler.operations.init(allocator, 0);
 compiler.lambdas.init(allocator, 0);
 defer compiler.signatures.free();
 defer compiler.operations.free();
 defer compiler.lambdas.free();
 if (compiler.charge((usz)program.methods.generics.len(), 1))
 { compiler.independent_generics = alloc::new_array(allocator, char, program.methods.generics.len()); }
 defer alloc::free(allocator, compiler.independent_generics);
 result.image.return_call = compiler.operation({ .kind = NET_CALL, .arity = 2, .internal = true });
 result.image.result_assertion = compiler.operation({ .kind = NET_ASSERT_TYPE,
  .arity = 1, .type_id = mitos::TYPE_ID_ANY });
 result.image.handler_return = compiler.operation({ .kind = NET_HANDLER_RETURN,
  .arity = 2, .internal = false, .span = 0 });
 result.image.for_each_next = compiler.operation({ .kind = NET_FOR_EACH_NEXT,
  .arity = 3, .internal = false, .span = 0 });
 result.image.continuation_signature = compiler.simple_signature(2, true);
 foreach (&function : source.functions) { compiler.collect_lambdas(function.body); }
 if (compiler.charge(program.method_roots.len, (usz)DeltaNetTemplate::size))
 { result.image.methods = alloc::new_array(allocator, DeltaNetTemplate, program.method_roots.len); }
 foreach (index, &method : result.image.methods)
 {
  if (compiler.failed) { break; }
  mitos::DeltaMethodRoot* input = &program.method_roots[index];
  method.graph.init();
  method.initialized = true;
  compiler.net = &method.graph;
  compiler.source_order = input.source_order;
  method.root = compiler.root();
  method.source_function = (uint)input.function_index;
  method.signature = compiler.method_signature(input);
  DeltaNetFunctionBuild function = compiler.begin_function(method.signature, input.parameters, null, 0);
  if (!compiler.failed)
  {
   usz count = function.bindings.len;
   mitos::DeltaNodeId body = compiler.declared_result_body(input);
   compiler.expression(body, function.scope, null, &function.bindings[count - 2],
    &function.bindings[count - 1], function.body, 0);
   compiler.link(compiler.principal(function.node), method.graph.interfaces.get_ref(method.root).port);
  }
  compiler.end_function(&function);
  if (!compiler.failed && !validate_net(&method.graph))
  { compiler.fail("compiled method template violates net topology invariants"); }
 }
 if (!compiler.failed)
 {
  result.image.entry.init();
  result.image.entry_initialized = true;
  compiler.net = &result.image.entry;
  compiler.source_order = 0;
  result.image.root = compiler.root();
  String[2] names = { "", "" };
  DeltaNetFunctionBuild halt = compiler.begin_function(result.image.continuation_signature, names[..], null, 0);
  if (!compiler.failed)
  {
   compiler.use(&halt.bindings[0], halt.body, 0);
   NetRef unit = compiler.agent(I64_AGENT, 0, 0, (uint)mitos::TYPE_ID_UNIT);
   DeltaNetBinding k;
   DeltaNetBinding h;
   k.init(null, "", compiler.principal(halt.node), 0);
   h.init(null, "", compiler.principal(unit), 0);
   compiler.expression(program.entry, null, null, &k, &h,
    result.image.entry.interfaces.get_ref(result.image.root).port, 0);
   compiler.close_binding(&k);
   compiler.close_binding(&h);
  }
  compiler.end_function(&halt);
  if (!compiler.failed && !validate_net(&result.image.entry))
  { compiler.fail("compiled entry violates net topology invariants"); }
 }
 result.image.signatures = compiler.signatures.to_array(allocator);
 result.image.operations = compiler.operations.to_array(allocator);
 if (compiler.failed)
 {
  result.image.deinit();
  result.diagnostics = alloc::new_array(allocator, mitos::MitosDiagnostic, 1);
  result.diagnostics[0] = compiler.diagnostic;
 }
 return result;
}

fn mitos::ResolvedEffectRow DeltaNetCompileContext.copy_effects(&self, mitos::ResolvedEffectRow* row)
{
 if (!self.charge(row.required.len, (usz)mitos::EffectId::size)) { return {}; }
 if (row.has_tail
  && (!self.charge(row.tail.owner.canonical.len + 1, 1)
   || !self.charge(row.tail.name.len + 1, 1)
   || !self.charge(row.tail.canonical_signature.len + 1, 1))) { return {}; }
 return mitos::clone_resolved_effect_row(row, self.allocator);
}

fn DeltaNetCaptureSnapshot[] DeltaNetCompileContext.capture_snapshot(&self, DeltaNetBinding* scope)
{
 usz count = 0;
 for (DeltaNetBinding* binding = scope; binding; binding = binding.parent)
 {
  if (binding.name.len) { count++; }
 }
 if (!self.charge(count, (usz)DeltaNetCaptureSnapshot::size)) { return {}; }
 DeltaNetCaptureSnapshot[] captures = alloc::new_array(self.allocator, DeltaNetCaptureSnapshot, (sz)count);
 usz index = 0;
 for (DeltaNetBinding* binding = scope; binding; binding = binding.parent)
 {
  if (binding.name.len)
  {
   captures[index++] = { .binding = binding, .occurrences = (usz)binding.uses.len() };
  }
 }
 return captures;
}

// Selecting a capture alternative substitutes every body occurrence; the
// function body no longer remains attached to the original outer Spread.
fn void DeltaNetCompileContext.expose_captures(&self, NetRef function,
 uint signature, DeltaNetCaptureSnapshot[] captures, ulong level)
{
 if (self.failed) { return; }
 if (!self.charge(captures.len, (usz)DeltaNetCaptureSnapshot::size * 32)) { return; }
 List{DeltaNetCaptureSnapshot} ordered;
 ordered.init(self.allocator, 0);
 defer ordered.free();
 DeltaNetSignature* metadata = &self.signatures[(sz)signature];
 foreach (name : metadata.captured_type_variables)
 {
  bool found = false;
  foreach (capture : captures)
  {
   if (capture.binding.name != name) { continue; }
   if (capture.binding.type_variable) { ordered.push(capture); found = true; }
   break;
  }
  if (!found)
  {
   self.fail("captured signature type has no lexical binding", metadata.span);
   return;
  }
 }
 // Body-only type variables also need explicit capture arguments.
 foreach (capture : captures)
 {
  if (!capture.binding.type_variable
   || (usz)capture.binding.uses.len() == capture.occurrences) { continue; }
  bool present = false;
  foreach (existing : ordered)
  {
   if (existing.binding == capture.binding) { present = true; break; }
  }
  if (present) { continue; }
  usz count = metadata.captured_type_variables.len;
  if (!self.charge(count + 1, (usz)String::size)
   || !self.charge(capture.binding.name.len + 1, 1)) { return; }
  String[] names = alloc::new_array(self.allocator, String, (sz)count + 1);
  foreach (index, name : metadata.captured_type_variables) { names[index] = name; }
  names[count] = capture.binding.name.copy(self.allocator);
  alloc::free(self.allocator, metadata.captured_type_variables);
  metadata.captured_type_variables = names;
  ordered.push(capture);
 }
 usz type_count = (usz)ordered.len();
 foreach (capture : captures)
 {
  if (!capture.binding.type_variable
   && (usz)capture.binding.uses.len() != capture.occurrences) { ordered.push(capture); }
 }
 usz count = (usz)ordered.len();
 if (!count) { return; }
 PracticalAgent* closure = &self.net.nodes.get_ref(function).agent.practical;
 usz original = closure.auxiliaries.len;
 usz additional = count + 1 - original;
 if (!self.charge(count + 1, (usz)NetRef::size)) { return; }
 DeltaDiagnostic diagnostic;
 if (!delta_charge_materialization_arena(&self.bytes,
  self.net.ports.next_id, self.net.ports.free_head, self.net.ports.pages.size,
  self.net.ports.pages.capacity, stable_slot_arena::STABLE_SLOT_PAGE_CAPACITY{Port},
  (usz)stable_slot_arena::StableSlotPage{Port}::size, additional, &diagnostic, self.allocator))
 {
  self.fail(diagnostic.message);
  diagnostic.deinit();
  return;
 }
 NetRef[] auxiliaries = mem::alloc_array(NetRef, (sz)count + 1);
 foreach (index, port : closure.auxiliaries) { auxiliaries[index] = port; }
 for (usz index = original; index <= count; index++)
 {
  auxiliaries[index] = self.net.ports.push({
   .node_id = function, .wire_id = INVALID_NET_REF,
   .slot = { .type = AUXILIARY, .properties = {
    .has_value = true, .value = { .position = index } } },
   .polarity = CHILD,
  });
 }
 mem::free(closure.auxiliaries);
 closure.auxiliaries = auxiliaries;
 net_account_node_references_allocate(self.net, self.net.nodes.get_ref(function), additional);
 metadata.lexical_captures = (uint)(count - type_count);
 // Reverse construction yields exactly auxiliary order at application time.
 for (usz remaining = count; remaining > 0; remaining--)
 {
  usz index = remaining - 1;
  DeltaNetCaptureSnapshot capture = ordered[(sz)index];
  if (!self.resources(2)) { return; }
  NetRef abstraction = new_fan(self.net);
  Fan fan = self.net.nodes.get_ref(abstraction).agent.fan;
  if (!delta_net_move_port(self.net, auxiliaries[0], fan.left))
  {
   self.fail("could not attach lexical capture abstraction", metadata.span);
   return;
  }
  self.link(fan.principal, auxiliaries[0]);
  DeltaNetBinding binding;
  binding.init(null, capture.binding.name, fan.right, level + 1, capture.binding.type_variable);
  usz end = (usz)capture.binding.uses.len();
  for (usz occurrence = capture.occurrences; occurrence < end; occurrence++)
  {
   DeltaNetOccurrence use = capture.binding.uses[(sz)occurrence];
   self.use(&binding, use.port, use.level);
  }
  while ((usz)capture.binding.uses.len() > capture.occurrences)
  {
   (void)capture.binding.uses.remove_last()!!;
  }
  self.close_binding(&binding);
  self.use(capture.binding, auxiliaries[index + 1], level);
  if (self.failed) { return; }
 }
}

fn uint DeltaNetCompileContext.register_signature(&self, DeltaNetSignature signature, bool control = false)
{
 if (!self.failed)
 {
  signature.call_operation = signature.internal && signature.parameters.len == 2
   ? self.image.return_call
   : self.operation({ .kind = control ? NET_INVOKE : NET_CALL, .span = signature.span,
    .arity = (uint)signature.parameters.len + (uint)(signature.internal ? 0 : 1),
    .internal = signature.internal });
 }
 if (self.failed)
 {
  signature.deinit(self.allocator);
  return 0;
 }
 uint index = (uint)self.signatures.len();
 self.signatures.push(signature);
 return index;
}
