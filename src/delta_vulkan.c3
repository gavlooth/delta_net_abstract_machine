module delta_net_abstract_machine;

import delta_net_abstract_machine::mitos;
import delta_net_abstract_machine::mitos_storage;

// This is a quiescent lease of the actual mutable graph, not result reification.
// Unsupported rules stop at a generation-bearing device boundary. This entry
// never calls the serial reducer or a practical leaf callback as a fallback.
struct DeltaVulkanCounters
{
 ulong kernel_dispatches;
 ulong logical_checkpoints;
 ulong queue_submit_calls;
 ulong fence_wait_calls;
 ulong device_steps;
 ulong practical;
 uint queued;
 uint in_flight;
 uint deferred;
 uint completed;
 uint failed;
 uint host_boundaries;
 uint state;
 uint error;
 NetRef boundary;
 uint boundary_reason;
 uint parallel_steps;
 uint parallel_rounds;
 uint peak_claims;
 uint peak_rewrites;
 uint claim_conflicts;
}

fn void DeltaVulkanCounters.accumulate(&self, DeltaVulkanCounters* batch)
{
 self.kernel_dispatches += batch.kernel_dispatches;
 self.logical_checkpoints += batch.logical_checkpoints;
 self.queue_submit_calls += batch.queue_submit_calls;
 self.fence_wait_calls += batch.fence_wait_calls;
 self.device_steps += batch.device_steps;
 self.practical += batch.practical;
 self.completed += batch.completed;
 self.failed += batch.failed;
 self.parallel_steps += batch.parallel_steps;
 self.parallel_rounds += batch.parallel_rounds;
 self.claim_conflicts += batch.claim_conflicts;
 if (batch.peak_claims > self.peak_claims) { self.peak_claims = batch.peak_claims; }
 if (batch.peak_rewrites > self.peak_rewrites) { self.peak_rewrites = batch.peak_rewrites; }
 self.queued = batch.queued;
 self.in_flight = batch.in_flight;
 self.deferred = batch.deferred;
 self.host_boundaries = batch.host_boundaries;
 self.state = batch.state;
 self.error = batch.error;
 self.boundary = batch.boundary;
 self.boundary_reason = batch.boundary_reason;
}
// Exclusive immutable device/kernel identity. The bridge owns the stable native
// allocation; moving or copying this owner is rejected before graph/effect work.
struct DeltaVulkanSession
{
 void* handle;
 DeltaVulkanSession* owner;
}
fn int DeltaVulkanSession.init(&self, uint[] spirv, uint device_index, char[] diagnostic)
{
 if (self.handle || self.owner) { return 1; }
 int status = mitos_vulkan_session_init(&self.handle, spirv.ptr, (usz)spirv.len * 4,
  device_index, diagnostic.ptr, (usz)diagnostic.len);
 if (!status) { self.owner = self; }
 return status;
}
fn bool DeltaVulkanSession.deinit(&self)
{
 if (self.owner && self.owner != self) { return false; }
 mitos_vulkan_session_deinit(&self.handle);
 self.owner = null;
 return true;
}
struct VulkanNetLimits @private
{
 uint node_capacity;
 uint port_capacity;
 uint wire_capacity;
 uint link_capacity;
 uint root_capacity;
 uint queue_capacity;
 uint host_capacity;
 uint metadata_words;
}
alias VulkanCancellation = fn int(void*);
struct VulkanRunConfig @private
{
 uint steps_per_dispatch;
 uint max_dispatches;
 uint max_steps;
 ulong max_buffer_bytes;
 VulkanCancellation cancel;
 void* cancel_context;
}
struct VulkanRunStats @private
{
 ulong logical_checkpoints;
 ulong queue_submit_calls;
 ulong fence_wait_calls;
}
fn int delta_vk_cancel(void* context) @private
{
 DeltaReductionConfig* config = (DeltaReductionConfig*)context;
 return config.cancelled && config.cancelled(config.cancellation_context) ? 1 : 0;
}
extern fn uint* mitos_vulkan_net_create(VulkanNetLimits* limits, usz* words);
extern fn void mitos_vulkan_net_free(uint* words);
extern fn usz mitos_vulkan_net_scratch_bytes();
extern fn int mitos_vulkan_net_validate(uint* words, usz count, char* diagnostic, usz capacity);
extern fn int mitos_vulkan_session_init(void** session, uint* spirv, usz spirv_bytes,
 uint device_index, char* diagnostic, usz capacity);
extern fn void mitos_vulkan_session_deinit(void** session);
extern fn int mitos_vulkan_net_reduce(void* session, uint* words, usz count,
 VulkanRunConfig* config, VulkanRunStats* stats, char* diagnostic, usz capacity);
extern fn int mitos_vulkan_net_reference(uint* words, usz count, uint steps, char* diagnostic, usz capacity);

fn void delta_vk_put64(uint* words, usz offset, ulong value) @private
{ words[offset] = (uint)value; words[offset + 1] = (uint)(value >> 32); }
fn ulong delta_vk_get64(uint* words, usz offset) @private
{ return (ulong)words[offset] | ((ulong)words[offset + 1] << 32); }
fn uint delta_vk_index(NetRef reference) @private
{ return reference == INVALID_NET_REF ? uint::max : (uint)reference.id; }
fn uint delta_vk_pattern(mitos::MethodTypePattern* pattern) @private
{
 if (pattern.kind == mitos::MethodTypePatternKind.METHOD_PATTERN_ANY) return 1;
 if (pattern.kind == mitos::MethodTypePatternKind.METHOD_PATTERN_EXACT) return (uint)pattern.type_id;
 return 1;
}
fn void delta_vk_error(DeltaReductionResult* result, DeltaReductionStatus status, String text) @private
{
 result.status = status;
 char[] copied = (char[])text.copy(result.allocator);
 alloc::free(result.allocator, result.diagnostic_buffer);
 result.diagnostic_buffer = copied;
 result.diagnostic = (String)result.diagnostic_buffer;
}

// Format a device-proven failure using the shared type diagnostic contract.
// Only type metadata is staged; no graph is imported or reduction replayed.
fn String delta_vk_type_failure(DeltaNetRuntime* runtime, uint* d) @private
{
 if (!d[71] || d[71] >= d[54] || !d[72] || d[72] >= d[54]) return {};
 mitos::TypeRegistry staged;
 if (!delta_vk_stage_types(runtime, d, &staged)) return {};
 defer { if (staged.allocator) { staged.deinit(); } }
 mitos::TypeRegistry* types = staged.allocator ? &staged : &runtime.program.types;
 mitos::MitosDiagnostic diagnostic;
 defer diagnostic.deinit();
 mitos::TypeCompatibilityBudget compatibility_budget =
  mitos::type_compatibility_budget(
   types,
   runtime.execution ? &delta_net_reserve_execution_workspace : null,
   runtime.execution ? &delta_net_release_execution_workspace : null,
   runtime.execution
  );
 mitos::TypeCompatibilityResult relation = mitos::validate_runtime_annotation(
  types, (mitos::TypeId)d[71], (mitos::TypeId)d[72], &diagnostic, { },
  &compatibility_budget
 );
 if (relation == mitos::TypeCompatibilityResult.TYPE_COMPATIBLE) return {};
 if (!diagnostic.allocator)
 {
  diagnostic.init(
   runtime.allocator,
   relation == mitos::TypeCompatibilityResult.TYPE_RESOURCE_EXHAUSTED
    ? "Vulkan type compatibility budget exhausted"
    : "Vulkan type metadata is invalid",
   { }
  );
 }
 return diagnostic.message.copy(runtime.allocator);

}
fn uint delta_vk_peer(uint* d, uint port) @private
{
 uint p = d[9] + port * 16;
 if (port >= d[7] || !d[p + 2] || d[p + 5] >= d[10]) return uint::max;
 uint wire = d[12] + d[p + 5] * 8;
 return d[wire + 4] == port ? d[wire + 5]
  : d[wire + 5] == port ? d[wire + 4] : uint::max;
}

fn uint delta_vk_value_type(uint* d, uint port) @private
{
 uint peer = delta_vk_peer(d, port);
 for (uint depth = 0; depth < 512 && peer != uint::max; depth++)
 {
  uint p = d[9] + peer * 16;
  if (peer >= d[7] || !d[p + 2] || d[p + 4] >= d[4]) return 0;
  uint node = d[6] + d[p + 4] * 32;
  if (!d[node + 2] || peer != d[node + 5]) return 0;
  if (d[node + 4] != (uint)AgentType.NET_BRANCH_AGENT) return d[node + 16];
  if (d[node + 7] != 1) return 0;
  port = d[d[15] + d[node + 6]];
  peer = delta_vk_peer(d, port);
 }
 return 0;
}

// Reconstruct only the diagnostic payload proven by the failed indexed generic
// redex. This reads immutable operation/method metadata and ready argument types;
// it neither imports the failed graph nor reruns dispatch on the CPU.
fn String delta_vk_generic_failure(DeltaNetRuntime* runtime, uint* d) @private
{
 if ((d[61] != 5 && d[61] != 6) || d[51] >= d[4]) return {};
 uint node = d[6] + d[51] * 32;
 if (!d[node + 2] || d[node + 4] != (uint)AgentType.NET_OPERATION_AGENT
  || d[node + 17] >= runtime.image.operations.len) return {};
 DeltaNetOperation* operation = &runtime.image.operations[d[node + 17]];
 if (operation.kind != NET_GENERIC_CALL
  || operation.target >= runtime.program.methods.generics.len()
  || operation.arity > 256 || d[node + 7] != operation.arity + 2) return {};
 mitos::TypeId[256] actual @noinit;
 for (uint i = 0; i < operation.arity; i++)
 {
  uint type = delta_vk_value_type(d, d[d[15] + d[node + 6] + i]);
  if (!type || type >= d[54]) return {};
  actual[i] = (mitos::TypeId)type;
 }
 mitos::TypeRegistry staged;
 if (!delta_vk_stage_types(runtime, d, &staged)) return {};
 defer { if (staged.allocator) { staged.deinit(); } }
 mitos::TypeRegistry* types = staged.allocator ? &staged : &runtime.program.types;
 mitos::GenericFunction* generic = &runtime.program.methods.generics[(sz)operation.target];
 DString message;
 message.init(runtime.allocator);
 defer message.free();
 if (d[61] == 6)
 {
  message.append_string("MethodError: '");
  message.append_string(generic.name);
  message.append_string("' has no method for ");
  mitos::append_concrete_tuple(types, &message, actual[:(sz)operation.arity]);
 }
 else
 {
  if (d[73] >= generic.methods.len() || d[75] >= generic.methods.len()) return {};
  message.append_string("AmbiguousMethodError: '");
  message.append_string(generic.name);
  message.append_string("' has incomparable maximal candidates: ");
  mitos::append_method_signature(types, &message, generic.name, &generic.methods[(sz)d[73]]);
  message.append_string("; ");
  mitos::append_method_signature(types, &message, generic.name, &generic.methods[(sz)d[75]]);
 }
 return message.str_view().copy(runtime.allocator);
}

fn uint[] delta_vk_export(DeltaNetRuntime* runtime, NetRef root,
 DeltaReductionConfig config, DeltaReductionResult* result) @private
{
 Net* net = runtime.net;
 DeltaExecutableImage* image = runtime.image;
 if (!net || !image || !runtime.program || !net.interfaces.contains_ref(root)
  || net.interfaces.get_ref(root).type != ROOT || !validate_net(net))
 { delta_vk_error(result, DELTA_REDUCTION_INVALID_NET, "Vulkan requires a validated executable Net and live root"); return {}; }
 if (config.normalize_lambda)
 { delta_vk_error(result, DELTA_REDUCTION_BLOCKED, "Vulkan device lease excludes phase-two lambda normalization"); return {}; }
 if (net.nodes.next_id >= uint::max || net.ports.next_id >= uint::max || net.wires.next_id >= uint::max
  || image.operations.len > uint::max / 16 || image.signatures.len > uint::max / 8)
 { delta_vk_error(result, DELTA_REDUCTION_METADATA_LIMIT, "Net exceeds indexed device address space"); return {}; }
 ulong links = 0;
 for (SlotId id = 0; id < net.nodes.next_id; id++)
 {
  if (!net.nodes.contains_id(id)) continue;
  Node* node = net.nodes.get_ref_id(id);
  switch (node.type)
  {
   case FAN: links += 2;
   case ERASER: break;
   case REPLICATOR: links += node.agent.replicator.auxiliaries.len;
   case I64_AGENT:
   case STRING_AGENT:
   case CONSTRUCTOR_AGENT:
   case TYPE_VALUE_AGENT:
   case ARRAY_AGENT:
   case NET_OPERATION_AGENT:
   case NET_DEMAND_AGENT:
   case NET_FUNCTION_AGENT:
   case NET_HANDLER_SCOPE_AGENT:
   case NET_BRANCH_AGENT:
   case NET_ITERATION_CURSOR_AGENT:
   case NET_CELL_AGENT:
   case NET_RESUMPTION_AGENT:
    PracticalAgent* p = &node.agent.practical;
    if (p.storage != mitos_storage::INVALID_STORAGE_HANDLE || p.text.len > uint::max || p.occurrence_order > uint::max
     || (p.effect_epoch && node.type != NET_FUNCTION_AGENT && node.type != NET_HANDLER_SCOPE_AGENT && node.type != NET_RESUMPTION_AGENT))
    { delta_vk_error(result, DELTA_REDUCTION_BLOCKED, "Vulkan graph contains host storage or effect authority requiring an explicit boundary lease"); return {}; }
    links += p.auxiliaries.len;
   default:
    delta_vk_error(result, DELTA_REDUCTION_BLOCKED, "Vulkan graph contains an unsupported agent/storage representation"); return {};
  }
 }
 ulong metadata = (ulong)image.operations.len * 16 + (ulong)image.signatures.len * 8;
 foreach (&signature : image.signatures) metadata += signature.parameters.len;
 foreach (&operation : image.operations)
 {
  if (operation.kind == NET_CONSTRUCT && operation.target < runtime.program.constructors.len)
  { metadata += runtime.program.constructors[operation.target].field_types.len; }
  if (operation.kind == NET_GENERIC_CALL && operation.target < runtime.program.methods.generics.len())
  { metadata += (ulong)runtime.program.methods.generics[(sz)operation.target].methods.len() * 2; }
  if (operation.kind == NET_MATCH) metadata += (ulong)operation.constructors.len * 4;
 }
 metadata += delta_vk_effect_words(runtime);
 metadata += image.methods.len;
 metadata += delta_vk_string_words(net);
 foreach (&method : image.methods)
 {
  ulong size = delta_vk_template_words(method);
  metadata += size;
  if (size) metadata += delta_vk_string_words(&method.graph);
 }
 ulong types = (ulong)runtime.program.types.descriptors.len() + 1;
 if (types > 65536) { delta_vk_error(result, DELTA_REDUCTION_METADATA_LIMIT, "Vulkan type relation table exceeds its checked bound"); return {}; }
 ulong pattern_words = delta_vk_type_patterns_words(runtime);
 if (pattern_words >= uint::max || !mitos::type_registry_layouts_are_valid(&runtime.program.types))
 { delta_vk_error(result, DELTA_REDUCTION_INVALID_NET, "Vulkan requires bounded valid indexed type patterns and layouts"); return {}; }
 ulong type_capacity = types + config.max_steps * 4 + 64;
 if (type_capacity > runtime.program.types.max_types + 1) type_capacity = runtime.program.types.max_types + 1;
 if (type_capacity < types || type_capacity > 65536)
 { delta_vk_error(result, DELTA_REDUCTION_METADATA_LIMIT, "Vulkan type capacity is inconsistent with the registry"); return {}; }
 ulong argument_capacity = (type_capacity - types) * 4;
 foreach (&type : runtime.program.types.descriptors)
 {
  if (type.arguments.len > 256 || type.arity > 256)
  { delta_vk_error(result, DELTA_REDUCTION_METADATA_LIMIT, "Vulkan indexed type arity exceeds its bounded worklist"); return {}; }
  argument_capacity += type.arguments.len;
 }
 metadata += 10 + type_capacity * 8 + argument_capacity + pattern_words;
 foreach (&type : runtime.program.types.descriptors)
 {
  if (type.arguments.len == 1 && ((uint)type.constructor == 3 || (uint)type.constructor == 8 || (uint)type.constructor == 10)) metadata += 3;
 }
 metadata += type_capacity + types * ((types + 31) / 32);
 ulong base_words = 80 + net.nodes.next_id * 32 + net.ports.next_id * 16
  + net.wires.next_id * 8 + links + net.interfaces.live_count * 4
  + 1024 + DELTA_NET_REQUEST_LIMIT * 4 + metadata
  + ((ulong)mitos_vulkan_net_scratch_bytes() + 258) / 4;
 if (base_words >= uint::max || base_words > config.max_metadata_bytes / 4 || net.nodes.live_count > config.max_nodes)
 { delta_vk_error(result, DELTA_REDUCTION_METADATA_LIMIT, "Vulkan indexed graph exceeds the metadata budget before dispatch"); return {}; }
 ulong growth = (config.max_metadata_bytes / 4 - base_words) / 108;
 if (growth > config.max_nodes - net.nodes.live_count) growth = config.max_nodes - net.nodes.live_count;
 if (growth > (ulong)config.max_steps * 8 + 64) growth = (ulong)config.max_steps * 8 + 64;
 if (growth > 1_000_000) growth = 1_000_000;
 if (net.nodes.next_id + growth >= uint::max || net.ports.next_id + growth * 3 >= uint::max
  || net.wires.next_id + growth * 2 >= uint::max || links + growth * 8 >= uint::max || net.interfaces.live_count + growth >= uint::max)
 { delta_vk_error(result, DELTA_REDUCTION_METADATA_LIMIT, "Vulkan capacity arithmetic overflow"); return {}; }
 VulkanNetLimits limits = {
  .node_capacity = (uint)(net.nodes.next_id + growth),
  .port_capacity = (uint)(net.ports.next_id + growth * 3),
  .wire_capacity = (uint)(net.wires.next_id + growth * 2),
  .link_capacity = (uint)(links + growth * 8),
  .root_capacity = (uint)(net.interfaces.live_count + growth), .queue_capacity = 256,
  .host_capacity = (uint)DELTA_NET_REQUEST_LIMIT, .metadata_words = (uint)metadata,
 };
 usz word_count;
 uint* d = mitos_vulkan_net_create(&limits, &word_count);
 if (!d) { delta_vk_error(result, DELTA_REDUCTION_ALLOCATION_FAILED, "Could not allocate indexed Vulkan graph"); return {}; }
 d[4] = (uint)net.nodes.next_id; d[7] = (uint)net.ports.next_id; d[10] = (uint)net.wires.next_id;
 d[16] = (uint)net.interfaces.live_count;
 d[13] = (uint)links; d[42] = (uint)image.operations.len; d[43] = (uint)image.signatures.len;
 d[44] = image.return_call; d[47] = image.result_assertion; d[48] = image.continuation_signature;
 d[62] = image.for_each_next;
 delta_vk_encode_graph(net, root, d);
 if (!delta_vk_export_authorities(runtime, d))
 {
  mitos_vulkan_net_free(d);
  delta_vk_error(result, DELTA_REDUCTION_BLOCKED, "Vulkan lease requires authenticated graph-backed authority and retained host resource leases"); return {};
 }
 if (!delta_vk_encode_pending_requests(runtime, d))
 {
  mitos_vulkan_net_free(d);
  delta_vk_error(result, DELTA_REDUCTION_INVALID_NET, "Vulkan pending native request manifest contains stale graph authority"); return {};
 }
 usz extra = (usz)image.operations.len * 16 + (usz)image.signatures.len * 8;
 foreach (i, &op : image.operations)
 {
  usz out = d[41] + (usz)i * 16;
  d[out] = (uint)op.kind; d[out + 1] = op.arity; d[out + 2] = op.internal ? 1 : 0;
  d[out + 3] = op.target; d[out + 4] = (uint)op.type_id; d[out + 5] = op.span;
  delta_vk_put64(d, out + 6, op.origin);
  if (op.kind == NET_PRIMITIVE && op.target < runtime.program.primitives.len)
  { d[out + 3] = (uint)runtime.program.primitives[op.target].operation; }
  if (op.kind == NET_CONSTRUCT && op.target < runtime.program.constructors.len)
  {
   mitos::DeltaConstructorDescriptor* c = &runtime.program.constructors[op.target];
   d[out + 4] = (uint)c.runtime_type; d[out + 8] = (uint)extra; d[out + 9] = (uint)c.field_types.len;
   foreach (type : c.field_types) d[d[41] + extra++] = (uint)type;
  }
  if (op.kind == NET_GENERIC_CALL && op.target < runtime.program.methods.generics.len())
  {
   mitos::GenericFunction* generic = &runtime.program.methods.generics[(sz)op.target];
   d[out + 10] = (uint)extra; d[out + 11] = (uint)generic.methods.len();
   foreach (&method : generic.methods)
   {
    uint selected = uint::max;
    uint signature = uint::max;
    foreach (index, &candidate : image.methods)
    {
     if (candidate.source_function == method.function_index)
     { selected = (uint)index; signature = candidate.signature; break; }
    }
    d[d[41] + extra++] = signature; d[d[41] + extra++] = selected;
   }
  }
  if (op.kind == NET_MATCH)
  {
   d[out + 12] = (uint)extra; d[out + 13] = (uint)op.constructors.len;
   foreach (j, constructor : op.constructors)
   {
    d[d[41] + extra++] = constructor;
    d[d[41] + extra++] = op.branch_arities[j];
    uint type = 0;
    uint value = 0;
    if (constructor != uint::max && constructor < runtime.program.constructors.len)
    {
     mitos::DeltaConstructorDescriptor* descriptor = &runtime.program.constructors[constructor];
     type = (uint)descriptor.runtime_type; value = descriptor.name == "True" ? 1 : 0;
    }
    d[d[41] + extra++] = type; d[d[41] + extra++] = value;
   }
  }
  delta_vk_encode_effect(runtime, op, out, d, &extra);
 }
 foreach (i, &signature : image.signatures)
 {
  usz out = d[41] + (usz)image.operations.len * 16 + (usz)i * 8;
  d[out] = signature.internal ? 1 : 0; d[out + 1] = (uint)signature.parameters.len;
  d[out + 2] = signature.lexical_captures; d[out + 3] = (uint)signature.type_variables.len;
  d[out + 4] = delta_vk_pattern(&signature.result); d[out + 5] = (uint)extra;
  d[out + 6] = signature.call_operation;
  d[out + 7] = !signature.effects.required.len && !signature.effects.has_tail ? 1 : 0;
  foreach (&parameter : signature.parameters)
  {
   uint type = delta_vk_pattern(parameter); d[d[41] + extra++] = type;
  }
 }
 d[56] = (uint)image.methods.len; d[57] = (uint)extra; extra += image.methods.len;
 foreach (i, &method : image.methods)
 {
  ulong size = delta_vk_template_words(method);
  d[(usz)d[41] + d[57] + (usz)i] = size ? (uint)extra : uint::max;
  if (!size) continue;
  uint* template_words = d + d[41] + extra;
  delta_vk_encode_template(method, template_words, size);
  extra += (usz)size;
  delta_vk_encode_strings(&method.graph, template_words, d, &extra);
 }
 delta_vk_encode_strings(net, d, d, &extra);
 delta_vk_put64(d, 52, runtime.next_origin);
 d[58] = (uint)extra;
 foreach (&type : runtime.program.types.descriptors)
 {
  if (type.arguments.len != 1 || ((uint)type.constructor != 3 && (uint)type.constructor != 8 && (uint)type.constructor != 10)) continue;
  d[d[41] + extra++] = (uint)type.constructor;
  d[d[41] + extra++] = (uint)type.arguments[0];
  d[d[41] + extra++] = (uint)type.id;
  d[59]++;
 }
 d[60] = (uint)extra;
 foreach (&type : runtime.program.types.descriptors)
 {
  if (type.id != mitos::TYPE_ID_ANY && type.kind != mitos::TypeDescriptorKind.TYPE_DESCRIPTOR_ABSTRACT && !type.arity)
  { d[d[41] + extra + (usz)type.id] = 1; }
 }
 extra += (usz)type_capacity;
 d[54] = (uint)types; d[55] = (uint)extra;
 for (uint actual = 1; actual < types; actual++)
 {
  for (uint expected = 1; expected < types; expected++)
  {
   mitos::TypeCompatibilityBudget compatibility_budget =
    mitos::type_compatibility_budget(
     &runtime.program.types,
     runtime.execution ? &delta_net_reserve_execution_workspace : null,
     runtime.execution ? &delta_net_release_execution_workspace : null,
     runtime.execution
    );
   mitos::TypeCompatibilityResult relation = mitos::type_is_subtype(
    &runtime.program.types, (mitos::TypeId)actual,
    (mitos::TypeId)expected, &compatibility_budget
   );
   if (relation == mitos::TypeCompatibilityResult.TYPE_RESOURCE_EXHAUSTED
    || relation == mitos::TypeCompatibilityResult.TYPE_INVALID_METADATA)
   {
    delta_net_fail(runtime, relation == mitos::TypeCompatibilityResult.TYPE_RESOURCE_EXHAUSTED
     ? "Vulkan type compatibility workspace exhausted" : "Vulkan type metadata is invalid");
    return {};
   }
   if (relation == mitos::TypeCompatibilityResult.TYPE_COMPATIBLE)
   { d[d[41] + extra + (usz)actual * ((types + 31) / 32) + expected / 32] |= (uint)1 << (expected % 32); }
  }
 }
 extra += (usz)(types * ((types + 31) / 32));
 delta_vk_encode_type_extension(runtime, d, &extra, (uint)type_capacity, (uint)argument_capacity);
 return d[:word_count];
}

// Every fallible allocation precedes publication. Existing slot identities and
// generations survive; appended device indices map to freshly allocated host
// SlotRefs. The old graph is never cloned or interpreted during import.
fn bool delta_vk_import(DeltaNetRuntime* runtime, uint* d, NetRef* boundary) @private
{
 Net* net = runtime.net;
 mitos::TypeRegistry staged_types;
 if (!delta_vk_stage_types(runtime, d, &staged_types)) return false;
 mitos::TypeRegistry original_types;
 bool types_committed = false;
 if (staged_types.allocator) { original_types = runtime.program.types; runtime.program.types = staged_types; }
 defer
 {
  if (staged_types.allocator)
  {
   if (types_committed) { original_types.deinit(); }
   else { runtime.program.types.deinit(); runtime.program.types = original_types; }
  }
 }
 uint[]? pending_owners = alloc::new_array_try(mem, uint, d[4]);
 if (catch pending_owners) return false;
 uint[] owners = pending_owners; defer mem::free(owners);
 usz authority_count;
 if (!delta_vk_prepare_authorities(runtime, d, owners, &authority_count)) return false;
 NetRef[]? pending_nodes = alloc::new_array_try(mem, NetRef, d[4]);
 if (catch pending_nodes) return false;
 NetRef[] nodes = pending_nodes; defer mem::free(nodes);
 NetRef[]? pending_ports = alloc::new_array_try(mem, NetRef, d[7]);
 if (catch pending_ports) return false;
 NetRef[] ports = pending_ports; defer mem::free(ports);
 NetRef[]? pending_wires = alloc::new_array_try(mem, NetRef, d[10]);
 if (catch pending_wires) return false;
 NetRef[] wires = pending_wires; defer mem::free(wires);
 NetRef[]? pending_roots = alloc::new_array_try(mem, NetRef, d[16]);
 if (catch pending_roots) return false;
 NetRef[] roots = pending_roots; defer mem::free(roots);
 usz original_roots = net.interfaces.live_count;
 usz root_index = 0;
 for (SlotId i = 0; i < net.interfaces.next_id; i++)
 {
  if (net.interfaces.contains_id(i)) roots[root_index++] = net.interfaces.generation_ref(i);
 }
 usz new_roots = 0;
 for (usz i = original_roots; i < d[16]; i++) if (d[d[17] + i * 4 + 2]) new_roots++;
 NetRef[][]? pending_aux = alloc::new_array_try(mem, NetRef[], d[4]);
 if (catch pending_aux) return false;
 NetRef[][] auxiliaries = pending_aux; bool committed = false;
 defer { if (!committed) foreach (aux : auxiliaries) mem::free(aux); mem::free(auxiliaries); }
 String[]? pending_texts = alloc::new_array_try(mem, String, d[4]);
 if (catch pending_texts) return false;
 String[] texts = pending_texts; defer mem::free(texts);
 char[]? pending_text_flags = alloc::new_array_try(mem, char, d[4]);
 if (catch pending_text_flags) return false;
 char[] text_flags = pending_text_flags; defer mem::free(text_flags);
 defer { if (!committed) foreach (i, text : texts) if (text_flags[i] == 2) mem::free((char[])text); }
 usz new_nodes = 0;
 usz new_ports = 0;
 usz new_wires = 0;
 SlotId node_end = net.nodes.next_id;
 SlotId port_end = net.ports.next_id;
 SlotId wire_end = net.wires.next_id;
 for (usz i = 0; i < d[4]; i++)
 {
  usz n = d[6] + i * 32; if (!d[n + 2]) continue;
  if (i < node_end) { nodes[i] = net.nodes.generation_ref((SlotId)i); } else { new_nodes++; }
  if (d[n + 4] == 0 || d[n + 4] > 2)
  {
   NetRef[]? allocation = alloc::new_array_try(mem, NetRef, d[n + 7]);
   if (catch allocation) return false;
   auxiliaries[i] = allocation;
  }
  if (d[n + 4] == (uint)AgentType.STRING_AGENT)
  {
   if (i < node_end && net.nodes.get_ref(nodes[i]).type == STRING_AGENT)
   {
    PracticalAgent* old = &net.nodes.get_ref(nodes[i]).agent.practical;
    texts[i] = old.text; text_flags[i] = old.owns_text ? 1 : 0;
   }
   else
   {
    char[]? pending_text = alloc::new_array_try(mem, char, d[n + 25]);
    if (catch pending_text) return false;
    char[] text = pending_text; texts[i] = (String)text; text_flags[i] = 2;
    foreach (j, &byte : text) *byte = (char)(d[(usz)d[41] + d[n + 24] + (usz)j / 4] >> (8 * ((usz)j % 4)));
   }
  }
 }
 for (usz i = 0; i < d[7]; i++) if (d[d[9] + i * 16 + 2])
 { if (i < port_end) { ports[i] = net.ports.generation_ref((SlotId)i); } else { new_ports++; } }
 for (usz i = 0; i < d[10]; i++) if (d[d[12] + i * 8 + 2])
 { if (i < wire_end) { wires[i] = net.wires.generation_ref((SlotId)i); } else { new_wires++; } }
 if (!net.nodes.try_reserve(new_nodes) || !net.ports.try_reserve(new_ports) || !net.wires.try_reserve(new_wires)
  || !net.interfaces.try_reserve(new_roots)) return false;
 for (usz i = original_roots; i < d[16]; i++)
 {
  if (d[d[17] + i * 4 + 2]) roots[i] = net.interfaces.push({ .type = RESOURCE_ROOT, .port = INVALID_NET_REF });
 }
 for (usz i = (usz)node_end; i < d[4]; i++) if (d[d[6] + i * 32 + 2]) nodes[i] = net.nodes.push({ .type = ERASER });
 for (usz i = (usz)port_end; i < d[7]; i++) if (d[d[9] + i * 16 + 2]) ports[i] = net.ports.push({});
 for (usz i = (usz)wire_end; i < d[10]; i++) if (d[d[12] + i * 8 + 2]) wires[i] = net.wires.push({});
 for (SlotId i = 0; i < node_end; i++)
 {
  if (!net.nodes.contains_id(i) || !delta_vk_get64(d, d[6] + (usz)i * 32)) continue;
  if (!d[d[6] + (usz)i * 32 + 2]) { (void)destroy_node_record(net, net.nodes.generation_ref(i)); continue; }
  Node* old = net.nodes.get_ref_id(i);
  net_account_node_payload_free(net, old);
  if (old.type == REPLICATOR) { mem::free(old.agent.replicator.auxiliaries); }
  else if (is_practical_agent_type(old.type)) { mem::free(old.agent.practical.auxiliaries); }
 }
 for (usz i = 0; i < d[4]; i++)
 {
  usz n = d[6] + i * 32; if (!d[n + 2]) continue;
  NetRef principal = ports[d[n + 5]]; Node value = { .type = (AgentType)d[n + 4] };
  foreach (j, &aux : auxiliaries[i]) *aux = ports[d[(usz)d[15] + d[n + 6] + (usz)j]];
  switch (value.type)
  {
   case FAN: value.agent.fan = { .principal = principal,
    .left = ports[d[d[15] + d[n + 6]]], .right = ports[d[d[15] + d[n + 6] + 1]], .phase_two_rotated = d[n + 14] != 0 };
   case ERASER: value.agent.eraser.principal = principal;
   case REPLICATOR: value.agent.replicator = { .principal = principal, .auxiliaries = auxiliaries[i],
    .delta_level = delta_vk_get64(d, n + 8), .status = (ReplicatorStatus)d[n + 10],
    .observable = d[n + 11] != 0, .origin = delta_vk_get64(d, n + 12) };
   default: value.agent.practical = { .principal = principal, .auxiliaries = auxiliaries[i],
    .type_id = d[n + 16], .descriptor = d[n + 17], .payload = (long)delta_vk_get64(d, n + 18),
    .semantic_id = d[n + 20], .occurrence_order = d[n + 21], .source_order = delta_vk_get64(d, n + 26),
    .effect_epoch = value.type == NET_FUNCTION_AGENT || value.type == NET_HANDLER_SCOPE_AGENT ? delta_vk_get64(d, n + 22) : 0,
    .text = texts[i], .owns_text = text_flags[i] != 0,
    .storage = mitos_storage::INVALID_STORAGE_HANDLE };
  }
  *net.nodes.get_ref(nodes[i]) = value;
  if (value.type == REPLICATOR || is_practical_agent_type(value.type))
  { net_account_node_references_allocate(net, net.nodes.get_ref(nodes[i]), (usz)auxiliaries[i].len); }
  if (value.type == STRING_AGENT) net_account_node_payload_allocate(net, net.nodes.get_ref(nodes[i]), texts[i].len);
 }
 for (usz i = 0; i < d[7]; i++)
 {
  usz p = d[9] + i * 16; if (!d[p + 2]) continue;
  *net.ports.get_ref(ports[i]) = { .node_id = d[p + 4] == uint::max ? INVALID_NET_REF : nodes[d[p + 4]],
   .wire_id = wires[d[p + 5]], .slot = { .type = (PortType)d[p + 6],
    .properties = { .has_value = d[p + 12] != 0, .value = { .position = (usz)delta_vk_get64(d, p + 8), .delta_level = (long)delta_vk_get64(d, p + 10) } } },
   .polarity = (Polarity)d[p + 7] };
 }
 for (usz i = 0; i < d[10]; i++)
 {
  usz w = d[12] + i * 8; if (!d[w + 2]) continue;
  *net.wires.get_ref(wires[i]) = { .a = ports[d[w + 4]], .b = ports[d[w + 5]] };
 }
 // Erase by original generation: a newly allocated mapping may have reused an
 // originally free ID, so contains_id alone cannot identify retired originals.
 for (SlotId i = 0; i < port_end; i++)
 {
  if (!d[d[9] + (usz)i * 16 + 2] && delta_vk_get64(d, d[9] + (usz)i * 16))
  { net.ports.erase({ .id = i, .generation = delta_vk_get64(d, d[9] + (usz)i * 16) }); }
 }
 for (SlotId i = 0; i < wire_end; i++)
 {
  if (!d[d[12] + (usz)i * 8 + 2] && delta_vk_get64(d, d[12] + (usz)i * 8))
  { net.wires.erase({ .id = i, .generation = delta_vk_get64(d, d[12] + (usz)i * 8) }); }
 }
 for (usz i = 0; i < d[16]; i++)
 {
  if (d[d[17] + i * 4 + 2]) { net.interfaces.get_ref(roots[i]).port = ports[d[d[17] + i * 4]]; }
  else if (i < original_roots) { net.interfaces.erase(roots[i]); }
 }
 delta_vk_commit_authorities(runtime, d, nodes, roots, owners, authority_count);
 types_committed = true;
 committed = true;
 *boundary = d[25] ? nodes[d[d[26]]] : INVALID_NET_REF;
 return true;
}

fn DeltaReductionResult delta_reduce_net_vulkan(DeltaVulkanSession* session,
 DeltaNetRuntime* runtime, NetRef root, DeltaReductionConfig config, DeltaVulkanCounters* counters,
 Allocator allocator = mem)
{
 DeltaReductionResult result = { .allocator = allocator, .status = DELTA_REDUCTION_BLOCKED };
 if (counters) *counters = { .boundary = INVALID_NET_REF };
 if (!runtime || !config.max_steps || config.max_steps > uint::max || !config.max_nodes || !config.max_metadata_bytes)
 { delta_vk_error(&result, DELTA_REDUCTION_METADATA_LIMIT, "Vulkan requires nonzero bounded steps, nodes and metadata limits"); return result; }
 if (!session || session.owner != session || !session.handle)
 { delta_vk_error(&result, DELTA_REDUCTION_RULE_ERROR, "Vulkan requires an initialized address-stable session"); return result; }
 if (config.cancelled && config.cancelled(config.cancellation_context))
 { delta_vk_error(&result, DELTA_REDUCTION_CANCELLED, "Vulkan execution cancelled before graph export"); return result; }
 if (!runtime.effects && !delta_net_effects_init(runtime))
 { delta_vk_error(&result, DELTA_REDUCTION_ALLOCATION_FAILED, "Could not initialize device authority lease"); return result; }
 uint[] words = delta_vk_export(runtime, root, config, &result);
 if (!words.len) return result;
 defer mitos_vulkan_net_free(words.ptr);
 char[512] message;
 if (mitos_vulkan_net_validate(words.ptr, (usz)words.len, &message[0], message.len))
 {
  usz length = 0; while (length < message.len && message[length]) length++;
  delta_vk_error(&result, DELTA_REDUCTION_INVALID_NET, (String)message[:length]); return result;
 }
 VulkanRunConfig run = { .steps_per_dispatch = 64,
  .max_dispatches = (uint)((config.max_steps + 63) / 64), .max_steps = (uint)config.max_steps,
  .max_buffer_bytes = config.max_metadata_bytes,
  .cancel = &delta_vk_cancel, .cancel_context = &config };
 VulkanRunStats run_stats;
 int status = mitos_vulkan_net_reduce(session.handle, words.ptr, (usz)words.len,
  &run, &run_stats, &message[0], message.len);
 if (counters)
 {
  counters.logical_checkpoints = run_stats.logical_checkpoints;
  counters.queue_submit_calls = run_stats.queue_submit_calls;
  counters.fence_wait_calls = run_stats.fence_wait_calls;
 }
 if (status)
 {
  usz length = 0; while (length < message.len && message[length]) length++;
  delta_vk_error(&result, status == 6 ? DELTA_REDUCTION_ALLOCATION_FAILED : DELTA_REDUCTION_RULE_ERROR, (String)message[:length]);
  return result;
 }
 uint* d = words.ptr;
 if (counters) *counters = { .kernel_dispatches = delta_vk_get64(d, 74),
  .logical_checkpoints = run_stats.logical_checkpoints, .queue_submit_calls = run_stats.queue_submit_calls,
  .fence_wait_calls = run_stats.fence_wait_calls, .device_steps = d[28], .practical = d[45],
  .queued = d[20], .in_flight = d[21], .deferred = d[22], .completed = d[23], .failed = d[24],
  .host_boundaries = d[25], .state = d[3], .error = d[39], .boundary = INVALID_NET_REF,
  .boundary_reason = d[25] ? d[d[26] + 3] : 0, .parallel_steps = d[64], .parallel_rounds = d[65],
  .peak_claims = d[66], .peak_rewrites = d[68], .claim_conflicts = d[69] };
 NetRef boundary = INVALID_NET_REF;
 if (d[3] != 4 && d[3] != 5)
 {
  if (!delta_vk_import(runtime, d, &boundary))
  { delta_vk_error(&result, DELTA_REDUCTION_ALLOCATION_FAILED, "Could not import validated device checkpoint; host graph remains unchanged"); return result; }
  if (counters) counters.boundary = boundary;
  runtime.next_origin = delta_vk_get64(d, 52);
 }
 result.steps = d[28];
 result.counters = { .beta = d[29], .fan_replication = d[30], .replicator_annihilation = d[31],
  .replicator_commutation = d[32], .eraser_eraser = d[33], .fan_erasure = d[34], .replicator_erasure = d[35],
  .practical = d[45], .unpaired_merge = d[49], .unpaired_decay = d[50] };
 switch (d[3])
 {
  case 1: result.status = DELTA_REDUCTION_DONE;
  case 2: delta_vk_error(&result, DELTA_REDUCTION_STEP_LIMIT, "Vulkan bounded dispatch step limit reached");
  case 4:
  String detailed = d[61] == 9 ? delta_vk_type_failure(runtime, d)
   : d[61] == 5 || d[61] == 6 ? delta_vk_generic_failure(runtime, d) : (String){};
   defer alloc::free(runtime.allocator, detailed);
   String reason = d[39] == 1 ? "Vulkan graph allocation/queue capacity exhausted before rewrite publication"
    : "Vulkan graph rule contract failed before publication";
   switch (d[61])
   {
    case 1: reason = "division by zero";
    case 2: reason = "remainder by zero";
    case 3: reason = "integer overflow in division";
    case 4: reason = "Array index out of bounds";
   case 5: reason = detailed.len ? detailed : "generic method dispatch is ambiguous";
   case 6: reason = detailed.len ? detailed : "generic method dispatch has no matching method";
    case 7: reason = "match has no branch for the runtime constructor";
    case 8: reason = "Vulkan indexed type metadata capacity exhausted before publication";
    case 9: if (detailed.len) { reason = detailed; }
    default: break;
   }
   delta_vk_error(&result, d[61] == 8 ? DELTA_REDUCTION_METADATA_LIMIT
    : d[39] == 1 ? DELTA_REDUCTION_NODE_LIMIT : DELTA_REDUCTION_RULE_ERROR, reason);
   if (d[39] != 1 && d[51] < d[4])
   {
    usz failed = d[6] + (usz)d[51] * 32;
    uint span = d[failed + 20];
    if (d[failed + 4] == (uint)AgentType.NET_OPERATION_AGENT && d[failed + 17] < d[42])
    {
     uint operation_span = d[d[41] + d[failed + 17] * 16 + 5];
     if (operation_span) span = operation_span;
    }
    MitosSpan location = span && span <= runtime.program.spans.len
     ? runtime.program.spans[span - 1] : (MitosSpan){};
    runtime.diagnostic.deinit();
    runtime.diagnostic.init(runtime.allocator, reason, location);
   }
  case 5: delta_vk_error(&result, DELTA_REDUCTION_CANCELLED, "Vulkan execution cancelled at dispatch quiescence");
  default: delta_vk_error(&result, DELTA_REDUCTION_BLOCKED, "Vulkan stopped at an unsupported generation-bearing graph boundary; no CPU fallback was executed");
 }
 return result;
}
