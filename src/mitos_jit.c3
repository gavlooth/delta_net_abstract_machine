module delta_net_abstract_machine::mitos_jit;

import delta_net_abstract_machine;
import delta_net_abstract_machine::mitos;
import delta_net_abstract_machine::mitos_mir;

struct NetNativeRegion @private
{
 DeltaNetOperation operation;
 mitos::DeltaPrimitiveDescriptor primitive;
 NetNativeOpcode opcode;
 bool selected;
}

// Address-stable, single-coordinator ownership, like DeltaNetExecution. The
// execution/runtime and immutable image must outlive this context. No copies,
// concurrent deinit, retained graph pointers, or native host-value runtime exist.
struct NetNativeContext
{
 Allocator allocator;
 NetNativeContext* owner;
 DeltaNetRuntime* runtime;
 DeltaExecutableImage* image;
 mitos::DeltaProgram* metadata;
 Net* net;
 void* code;
 NetNativeRegion[] regions;
 ulong[] dispatch_epochs;
 DeltaNetOperation* operations;
 DeltaNetSignature* signatures;
 DeltaNetTemplate* methods;
 mitos::DeltaPrimitiveDescriptor* primitives;
 usz signature_count;
 usz method_count;
 usz primitive_count;
 usz dispatch_method_count;
 ulong program_identity;
 ulong type_owner;
 ulong type_epoch;
 bool invalidated;
 // Borrowed static diagnostic, set only by init. Empty means valid optional
 // context, including a validated image containing no eligible scalar regions.
 String diagnostic;
 uint opcode_mask;
 ulong compiled_regions;
 ulong compiled_kernels;
 // Calls includes nonmutating probes and native errors. Rewrites/instructions
 // count committed semantic work only, never compilation or duplicate probes.
 ulong native_calls;
 ulong native_rewrites;
 ulong native_instructions;
 ulong native_errors;
 ulong invalidations;
}

fn bool net_native_opcode(mitos::DeltaPrimitiveOp primitive, NetNativeOpcode* opcode) @private
{
 switch (primitive)
 {
 case DELTA_PRIMITIVE_ADD: *opcode = ADD;
 case DELTA_PRIMITIVE_SUBTRACT: *opcode = SUBTRACT;
 case DELTA_PRIMITIVE_MULTIPLY: *opcode = MULTIPLY;
 case DELTA_PRIMITIVE_DIVIDE: *opcode = DIVIDE;
 case DELTA_PRIMITIVE_REMAINDER: *opcode = REMAINDER;
 case DELTA_PRIMITIVE_EQUAL: *opcode = EQUAL;
 case DELTA_PRIMITIVE_LESS: *opcode = LESS;
 case DELTA_PRIMITIVE_LESS_EQUAL: *opcode = LESS_EQUAL;
 case DELTA_PRIMITIVE_GREATER: *opcode = GREATER;
 case DELTA_PRIMITIVE_GREATER_EQUAL: *opcode = GREATER_EQUAL;
 default: return false;
 }
 return true;
}

fn mitos::TypeId net_native_result_type(NetNativeOpcode opcode) @private
{
 return opcode >= EQUAL ? mitos::TYPE_ID_BOOL : mitos::TYPE_ID_I64;
}

// Inspect actual finite templates and entry nodes. A descriptor which is not
// present in a validated executable graph never authorizes generated code.
fn void net_native_scan(NetNativeContext* context, Net* graph) @private
{
 for (SlotId id = 0; id < graph.nodes.next_id; id++)
 {
  if (!graph.nodes.contains_id(id)) { continue; }
  Node* node = graph.nodes.get_ref_id(id);
  if (node.type != NET_OPERATION_AGENT) { continue; }
  PracticalAgent* agent = &node.agent.practical;
  if (agent.descriptor >= context.regions.len || agent.auxiliaries.len != 4) { continue; }
  NetNativeRegion* region = &context.regions[agent.descriptor];
  if (region.selected) { continue; }
  DeltaNetOperation* operation = &context.image.operations[agent.descriptor];
  if (operation.kind != NET_PRIMITIVE || operation.arity != 2 || operation.internal
   || operation.stateful || operation.effect || operation.target >= context.metadata.primitives.len) { continue; }
  mitos::DeltaPrimitiveDescriptor* primitive = &context.metadata.primitives[operation.target];
  NetNativeOpcode opcode;
  if (primitive.arity != 2 || !net_native_opcode(primitive.operation, &opcode)
   || primitive.result != net_native_result_type(opcode)) { continue; }
  *region = { .operation = *operation, .primitive = *primitive, .opcode = opcode, .selected = true };
  context.opcode_mask |= 1u << (uint)opcode;
  context.compiled_regions++;
 }
}

fn bool NetNativeContext.init(&self, DeltaNetRuntime* runtime, Allocator allocator = mem)
{
 *self = { .allocator = allocator, .owner = self, .runtime = runtime };
 if (!allocator || !runtime || !runtime.net || !runtime.program || !runtime.image
  || runtime.failed || !runtime.program.runtime_identity
  || !delta_net_abstract_machine::validate_aot_executable_image(runtime.image, runtime.program))
 { self.diagnostic = "native specialization requires a validated executable image and live runtime"; return false; }
 self.image = runtime.image;
 self.metadata = runtime.program;
 self.net = runtime.net;
 self.operations = self.image.operations.ptr;
 self.signatures = self.image.signatures.ptr;
 self.methods = self.image.methods.ptr;
 self.primitives = self.metadata.primitives.ptr;
 self.signature_count = self.image.signatures.len;
 self.method_count = self.image.methods.len;
 self.primitive_count = self.metadata.primitives.len;
 self.dispatch_method_count = self.metadata.methods.method_count;
 self.program_identity = self.metadata.runtime_identity;
 self.type_owner = self.metadata.types.runtime_index_owner;
 self.type_epoch = self.metadata.types.epoch;
 NetNativeRegion[]? allocation = alloc::new_array_try(allocator, NetNativeRegion, (sz)self.image.operations.len);
 if (catch allocation) { self.diagnostic = "could not allocate native region descriptors"; return false; }
 self.regions = allocation;
 foreach (&region : self.regions) { *region = {}; }
 ulong[]? epochs = alloc::new_array_try(allocator, ulong, self.metadata.methods.generics.len());
 if (catch epochs) { self.diagnostic = "could not allocate native dispatch identities"; return false; }
 self.dispatch_epochs = epochs;
 foreach (index, &generic : self.metadata.methods.generics) { self.dispatch_epochs[index] = generic.epoch; }
 net_native_scan(self, &self.image.entry);
 foreach (&method : self.image.methods) { net_native_scan(self, &method.graph); }
 if (!self.opcode_mask) { return true; }
 self.code = mitos_mir::mitos_net_native_create(self.opcode_mask);
 if (!self.code) { self.diagnostic = "MIR could not generate executable net scalar kernels"; return false; }
 for (uint opcode = 0; opcode < 10; opcode++)
 { if (self.opcode_mask & (1u << opcode)) { self.compiled_kernels++; } }
 return true;
}

fn bool NetNativeContext.ready(&self)
{
 return self.owner == self && self.code && !self.invalidated;
}

fn void NetNativeContext.deinit(&self)
{
 if (self.owner != self) { return; }
 mitos_mir::mitos_net_native_destroy(self.code);
 if (self.allocator)
 {
  alloc::free(self.allocator, self.regions);
  alloc::free(self.allocator, self.dispatch_epochs);
 }
 *self = {};
}

fn bool net_native_identity(NetNativeContext* context) @private
{
 if (!context.ready()) { return false; }
 DeltaNetRuntime* runtime = context.runtime;
 bool valid = runtime && runtime.net == context.net && runtime.program == context.metadata
  && runtime.image == context.image && context.image.entry_initialized
  && context.metadata.runtime_identity == context.program_identity
  && context.metadata.types.runtime_index_owner == context.type_owner
  && context.metadata.types.epoch == context.type_epoch
  && context.image.operations.ptr == context.operations && context.image.operations.len == context.regions.len
  && context.image.signatures.ptr == context.signatures && context.image.signatures.len == context.signature_count
  && context.image.methods.ptr == context.methods && context.image.methods.len == context.method_count
  && context.metadata.primitives.ptr == context.primitives && context.metadata.primitives.len == context.primitive_count
  && context.metadata.methods.method_count == context.dispatch_method_count
  && (usz)context.metadata.methods.generics.len() == context.dispatch_epochs.len;
 if (valid)
 {
  foreach (index, &generic : context.metadata.methods.generics)
  { if (generic.epoch != context.dispatch_epochs[index]) { valid = false; break; } }
 }
 if (!valid) { context.invalidated = true; context.invalidations++; }
 return valid;
}

fn bool net_native_region_current(NetNativeContext* context, NetNativeRegion* region, usz descriptor) @private
{
 DeltaNetOperation* operation = &context.image.operations[descriptor];
 DeltaNetOperation* snapshot = &region.operation;
 if (operation.kind != snapshot.kind || operation.target != snapshot.target
  || operation.arity != snapshot.arity || operation.internal != snapshot.internal
  || operation.stateful != snapshot.stateful || operation.effect != snapshot.effect
  || operation.type_id != snapshot.type_id || operation.span != snapshot.span
  || operation.source_order != snapshot.source_order || operation.origin != snapshot.origin) { return false; }
 mitos::DeltaPrimitiveDescriptor* primitive = &context.metadata.primitives[operation.target];
 return primitive.id == region.primitive.id && primitive.operation == region.primitive.operation
  && primitive.arity == region.primitive.arity && primitive.result == region.primitive.result;
}

// Structural preparation is exclusively the generic net's safe inspection.
// In particular this never invokes a native kernel while looking ahead past an
// ordered effect/error boundary in the parallel scheduler.
fn bool delta_net_native_prepare(Net* net, NetRef incoming, void* context)
{
 NetNativeContext* native = (NetNativeContext*)context;
 return native && native.owner == native && native.runtime
  && delta_net_abstract_machine::delta_net_prepare_leaf(net, incoming, native.runtime);
}

fn DeltaLeafResult delta_net_native_rewrite(Net* net, NetRef incoming, bool commit, void* context)
{
 NetNativeContext* native = (NetNativeContext*)context;
 if (!native || native.owner != native || !native.runtime)
 { return { .status = DELTA_LEAF_ERROR, .demand_port = delta_net_abstract_machine::INVALID_NET_REF, .diagnostic = "invalid native net context" }; }
 DeltaNetRuntime* runtime = native.runtime;
 if (net != runtime.net || runtime.failed || !net.ports.contains_ref(incoming)
  || !net_native_identity(native))
 { return delta_net_abstract_machine::delta_net_rewrite(net, incoming, commit, runtime); }
 NetRef reference = net.ports.get_ref(incoming).node_id;
 if (!net.nodes.contains_ref(reference) || net.nodes.get_ref(reference).type != NET_OPERATION_AGENT)
 { return delta_net_abstract_machine::delta_net_rewrite(net, incoming, commit, runtime); }
 PracticalAgent* operation = &net.nodes.get_ref(reference).agent.practical;
 if (incoming != operation.principal || operation.descriptor >= native.regions.len
  || !native.regions[operation.descriptor].selected || operation.auxiliaries.len != 4)
 { return delta_net_abstract_machine::delta_net_rewrite(net, incoming, commit, runtime); }
 NetNativeRegion* region = &native.regions[operation.descriptor];
 if (!net_native_region_current(native, region, operation.descriptor))
 {
  native.invalidated = true; native.invalidations++;
  return delta_net_abstract_machine::delta_net_rewrite(net, incoming, commit, runtime);
 }
 // Principal sharing/erasure must run first. Native regions never cross fans,
 // replicators, assignment wrappers, or unevaluated inputs. All five boundary
 // wires remain graph-owned and are checked afresh on both probe and commit.
 NetRef principal_peer = delta_net_abstract_machine::delta_net_peer(net, operation.principal);
 if (principal_peer == delta_net_abstract_machine::INVALID_NET_REF) { return delta_net_abstract_machine::delta_net_rewrite(net, incoming, commit, runtime); }
 Port* peer = net.ports.get_ref(principal_peer);
 if (peer.slot.type == PRINCIPAL && net.nodes.contains_ref(peer.node_id))
 {
  AgentType opponent = net.nodes.get_ref(peer.node_id).type;
  if (opponent == ERASER || opponent == REPLICATOR)
  { return delta_net_abstract_machine::delta_net_rewrite(net, incoming, commit, runtime); }
 }
 foreach (port : operation.auxiliaries)
 { if (delta_net_abstract_machine::delta_net_peer(net, port) == delta_net_abstract_machine::INVALID_NET_REF) { return delta_net_abstract_machine::delta_net_rewrite(net, incoming, commit, runtime); } }
 NetRef lhs = delta_net_abstract_machine::delta_net_value_at(net, operation.auxiliaries[0]);
 NetRef rhs = delta_net_abstract_machine::delta_net_value_at(net, operation.auxiliaries[1]);
 if (lhs == delta_net_abstract_machine::INVALID_NET_REF || rhs == delta_net_abstract_machine::INVALID_NET_REF
  || net.nodes.get_ref(lhs).type != I64_AGENT || net.nodes.get_ref(rhs).type != I64_AGENT
  || net.nodes.get_ref(lhs).agent.practical.type_id != (uint)mitos::TYPE_ID_I64
  || net.nodes.get_ref(rhs).agent.practical.type_id != (uint)mitos::TYPE_ID_I64)
 { return delta_net_abstract_machine::delta_net_rewrite(net, incoming, commit, runtime); }
 long payload;
 native.native_calls++;
 NetNativeStatus status = mitos_mir::mitos_net_native_apply(native.code, region.opcode,
  net.nodes.get_ref(lhs).agent.practical.payload, net.nodes.get_ref(rhs).agent.practical.payload, &payload);
 uint span = region.operation.span;
 switch (status)
 {
 case OK: break;
 case UNAVAILABLE: return delta_net_abstract_machine::delta_net_rewrite(net, incoming, commit, runtime);
 case DIVISION_ZERO:
  native.native_errors++; return delta_net_abstract_machine::delta_net_rule_error(runtime, "division by zero", span);
 case DIVISION_OVERFLOW:
  native.native_errors++; return delta_net_abstract_machine::delta_net_rule_error(runtime, "integer overflow in division", span);
 case REMAINDER_ZERO:
  native.native_errors++; return delta_net_abstract_machine::delta_net_rule_error(runtime, "remainder by zero", span);
 }
 DeltaLeafResult result = { .status = DELTA_LEAF_REWRITE, .demand_port = delta_net_abstract_machine::INVALID_NET_REF,
  .nodes = 4, .ports = 7, .wires = 1, .payload_bytes = 15 * (usz)NetRef::size };
 if (!commit) { return result; }
 // Staging is the generic transaction: fresh result/continuation/erasers are
 // acquired before connectivity changes. Inputs are erased through their own
 // wires, never by chasing shared owners or cloning a whole computation.
 DeltaNetStage stage;
 if (!stage.init(runtime, 1)) { return delta_net_abstract_machine::delta_net_rule_error(runtime, runtime.diagnostic.message); }
 defer stage.deinit();
 NetRef value = stage.keep(delta_net_abstract_machine::delta_net_new_agent(runtime, I64_AGENT, 0,
  (uint)net_native_result_type(region.opcode), payload, region.operation.target));
 if (value == delta_net_abstract_machine::INVALID_NET_REF) { return delta_net_abstract_machine::delta_net_rule_error(runtime, runtime.diagnostic.message); }
 DeltaNetFinish finish;
 if (!delta_net_abstract_machine::delta_net_prepare_finish(runtime, reference, &finish))
 { return delta_net_abstract_machine::delta_net_rule_error(runtime, runtime.diagnostic.message); }
 bool committed = delta_net_abstract_machine::delta_net_commit_finish(&finish, value);
 stage.committed = true;
 native.native_rewrites++;
 native.native_instructions++;
 return committed ? result
  : delta_net_abstract_machine::delta_net_rule_error(runtime, runtime.diagnostic.message);
}
