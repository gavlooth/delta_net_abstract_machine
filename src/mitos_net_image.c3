module delta_net_abstract_machine;

import delta_net_abstract_machine::mitos;
import delta_net_abstract_machine::mitos_storage;
import delta_net_abstract_machine::stable_slot_arena;

// This is a bounded section, not an artifact envelope. The enclosing AOT
// version selects this layout and supplies already validated metadata. All
// integers are little endian; signed payloads/relative levels use 64-bit bits.
// Port identities are implicit: each node's principal, then named/ordered
// auxiliaries, then the sole ROOT boundary. Wires are (low, high) port indices,
// ordered by low. Arena holes, generations and executable source IDs never
// cross the artifact boundary.
const usz AOT_NET_MAX_PORTS = MITOS_AOT_MAX_EDGES;

fn bool aot_net_agent_kind(AgentType kind) @private
{
 switch (kind)
 {
 case FAN:
 case ERASER:
 case REPLICATOR:
 case I64_AGENT:
 case STRING_AGENT:
 case TYPE_VALUE_AGENT:
 case NET_OPERATION_AGENT:
 case NET_DEMAND_AGENT:
 case NET_FUNCTION_AGENT: return true;
 default: return false;
 }
}

fn bool aot_net_practical_is_immutable(AgentType kind, PracticalAgent* p) @private
{
 return aot_net_agent_kind(kind)
  && p.storage == mitos_storage::INVALID_STORAGE_HANDLE
  && p.storage_policy == mitos::CopyPolicy.COPY_TRIVIAL
  && !p.storage_count && !p.storage_stride
  && p.continuation == INVALID_NET_REF && !p.handler_id && !p.effect_id
  && !p.operation_id && !p.effect_epoch && !p.resume_count
  && p.resume_state == CONTINUATION_CAPTURED && p.host_effect == HOST_EFFECT_PURE
  && !p.ordered_effect
  && (kind == STRING_AGENT ? p.owns_text : (!p.owns_text && !p.text.len));
}

// try_reserve on an empty arena allocates exactly these pages and pointers.
// Scratch covers validate_net's two origin arrays and port ownership bitmap.
fn usz aot_net_arena_bytes(usz count, usz page_capacity, usz page_size) @private
{
 usz pages = count / page_capacity + (usz)(count % page_capacity ? 1 : 0);
 return pages * (page_size + (usz)void*::size);
}

fn usz aot_net_graph_bytes(usz nodes, usz ports, usz wires) @private
{
 return aot_net_arena_bytes(nodes, stable_slot_arena::STABLE_SLOT_PAGE_CAPACITY{Node},
   (usz)stable_slot_arena::StableSlotPage{Node}::size)
  + aot_net_arena_bytes(ports, stable_slot_arena::STABLE_SLOT_PAGE_CAPACITY{Port},
   (usz)stable_slot_arena::StableSlotPage{Port}::size)
  + aot_net_arena_bytes(wires, stable_slot_arena::STABLE_SLOT_PAGE_CAPACITY{Wire},
   (usz)stable_slot_arena::StableSlotPage{Wire}::size)
  + aot_net_arena_bytes(1, stable_slot_arena::STABLE_SLOT_PAGE_CAPACITY{InterfacePort},
   (usz)stable_slot_arena::StableSlotPage{InterfacePort}::size)
  + nodes * 2 * (usz)ObservableOriginArity::size + ports;
}

fn void aot_net_write_port(AotWriter* writer, Net* net, NetRef reference,
 uint[] indices, NetRef[] ordered, usz* next) @private
{
 if (writer.failed) return;
 if (!net.ports.contains_ref(reference) || *next >= ordered.len
  || (usz)reference.id >= indices.len || indices[reference.id] != uint::max)
 { writer.failed = true; return; }
 Port* port = net.ports.get_ref(reference);
 indices[reference.id] = (uint)*next;
 ordered[(*next)++] = reference;
 writer.u32((uint)port.slot.type);
 writer.u32((uint)port.polarity);
 writer.u32(port.slot.properties.has_value ? 1 : 0);
 if (port.slot.properties.has_value)
 {
  writer.u64((ulong)port.slot.properties.value.position);
  writer.u64((ulong)port.slot.properties.value.delta_level);
 }
}

fn void aot_net_write_graph(AotWriter* writer, Net* net, NetRef root) @private
{
 if (writer.failed) return;
 if (net.nodes.live_count > DELTA_NET_COMPILE_MAX_NODES
  || net.ports.live_count > AOT_NET_MAX_PORTS || net.wires.live_count > AOT_NET_MAX_PORTS
  || net.ports.next_id > (SlotId)AOT_NET_MAX_PORTS
  || net.interfaces.live_count != 1 || !net.interfaces.contains_ref(root)
  || net.interfaces.get_ref(root).type != ROOT
  || net.effects.continuations.live_count || net.effects.commits.len
  || net.effects.program_epoch || net.effects.execution_epoch
  || !validate_net(net))
 { writer.failed = true; return; }
 usz nodes = net.nodes.live_count;
 usz ports = net.ports.live_count;
 usz wires = net.wires.live_count;
 if (!writer.count(nodes, DELTA_NET_COMPILE_MAX_NODES, 0)
  || !writer.count(ports, AOT_NET_MAX_PORTS, 0)
  || !writer.count(wires, AOT_NET_MAX_PORTS, 0)
  || !writer.claim_decode_bytes(aot_net_graph_bytes(nodes, ports, wires))) return;
 uint[] indices = alloc::new_array(mem, uint, (sz)net.ports.next_id);
 defer alloc::free(mem, indices);
 foreach (&index : indices) *index = uint::max;
 NetRef[] ordered = alloc::new_array(mem, NetRef, (sz)ports);
 defer alloc::free(mem, ordered);
 usz next = 0;
 for (SlotId id = 0; id < net.nodes.next_id; id++)
 {
  if (!net.nodes.contains_id(id)) continue;
  Node* node = net.nodes.get_ref_id(id);
  if (!aot_net_agent_kind(node.type)) { writer.failed = true; return; }
  writer.u32((uint)node.type);
  NetRef principal;
  NetRef[] auxiliaries;
  switch (node.type)
  {
  case FAN:
   writer.u32(node.agent.fan.phase_two_rotated ? 1 : 0);
   aot_net_write_port(writer, net, node.agent.fan.principal, indices, ordered, &next);
   aot_net_write_port(writer, net, node.agent.fan.left, indices, ordered, &next);
   aot_net_write_port(writer, net, node.agent.fan.right, indices, ordered, &next);
   continue;
  case ERASER:
   aot_net_write_port(writer, net, node.agent.eraser.principal, indices, ordered, &next);
   continue;
  case REPLICATOR:
   Replicator* rep = &node.agent.replicator;
   if ((uint)rep.status > (uint)ReplicatorStatus.UNKNOWN || rep.delta_level > (ulong)long::max
    || rep.origin > (ulong)long::max) { writer.failed = true; return; }
   writer.u64(rep.delta_level);
   writer.u32((uint)rep.status);
   writer.u32(rep.observable ? 1 : 0);
   writer.u64(rep.origin);
   principal = rep.principal;
   auxiliaries = rep.auxiliaries;
  default:
   PracticalAgent* p = &node.agent.practical;
   if (!aot_net_practical_is_immutable(node.type, p)) { writer.failed = true; return; }
   // semantic_id is a span index in executable graphs, never a DeltaNode ID.
   writer.u32(p.semantic_id); writer.u32(p.type_id); writer.u64((ulong)p.payload);
   writer.u64((ulong)p.descriptor); writer.u64((ulong)p.source_order);
   writer.u64((ulong)p.occurrence_order);
   if (node.type == STRING_AGENT) writer.string(p.text, mitos::MITOS_MAX_STRING_LITERAL_BYTES);
   principal = p.principal;
   auxiliaries = p.auxiliaries;
  }
  if (!writer.count(auxiliaries.len, AOT_NET_MAX_PORTS, NetRef::size)) return;
  aot_net_write_port(writer, net, principal, indices, ordered, &next);
  foreach (auxiliary : auxiliaries)
   aot_net_write_port(writer, net, auxiliary, indices, ordered, &next);
 }
 aot_net_write_port(writer, net, net.interfaces.get_ref(root).port, indices, ordered, &next);
 if (writer.failed || next != ports) { writer.failed = true; return; }
 usz written = 0;
 foreach (index, reference : ordered)
 {
  Port* port = net.ports.get_ref(reference);
  Wire* wire = net.wires.get_ref(port.wire_id);
  NetRef peer = wire.a == reference ? wire.b : wire.a;
  uint other = indices[peer.id];
  if ((usz)index >= (usz)other) continue;
  writer.u32((uint)index); writer.u32(other); written++;
 }
 if (written != wires) writer.failed = true;
}

fn NetRef aot_net_read_port(AotReader* reader, Net* net, NetRef owner,
 PortType role, usz position, usz maximum, bool boundary = false) @private
{
 if (reader.failed) return INVALID_NET_REF;
 if (net.ports.live_count >= maximum)
 { reader.fail("AOT executable graph has more ports than declared"); return INVALID_NET_REF; }
 Port port = { .node_id = owner, .wire_id = INVALID_NET_REF };
 port.slot.type = (PortType)reader.enum_u32((uint)PortType.AUXILIARY, "AOT executable port role is invalid");
 port.polarity = (Polarity)reader.enum_u32((uint)Polarity.CHILD, "AOT executable port polarity is invalid");
 port.slot.properties.has_value = reader.boolean();
 if (port.slot.properties.has_value)
 {
  port.slot.properties.value.position = reader.usize();
  port.slot.properties.value.delta_level = (long)reader.u64();
 }
 if (port.slot.type != role || port.slot.properties.has_value != (role == AUXILIARY && !boundary)
  || (port.slot.properties.has_value && port.slot.properties.value.position != position)
  || (boundary && port.polarity != CHILD))
 { reader.fail("AOT executable port role or auxiliary position disagrees with its owner"); }
 return reader.failed ? INVALID_NET_REF : net.ports.push(port);
}

// Immutable images have no storage runtime to initialize or lease domain to
// retain. Their arenas and inline literals are sufficient for Net.free and
// template instantiation; execution creates its own storage runtime.
fn void aot_net_init_graph(Net* net) @private
{
 *net = {};
 net.nodes.init(); net.ports.init(); net.wires.init(); net.interfaces.init();
 net.effects.continuations.init();
 net.effects.continuation_shape_version = 1;
 net.node_payload_bytes_accounted = true;
}

fn void aot_net_read_graph(AotReader* reader, Net* net, NetRef* root) @private
{
 if (reader.failed) return;
 uint nodes = reader.u32();
 uint ports = reader.u32();
 uint wires = reader.u32();
 if (!reader.count(nodes, DELTA_NET_COMPILE_MAX_NODES, 4, 0)
  || !reader.count(ports, AOT_NET_MAX_PORTS, 12, 0)
  || !reader.count(wires, AOT_NET_MAX_PORTS, 8, 0)) return;
 if (!nodes || !ports || (ulong)wires * 2 != (ulong)ports || (ulong)nodes + 1 > ports)
 { reader.fail("AOT executable graph node/port/wire counts are inconsistent"); return; }
 if (!reader.claim_bytes(aot_net_graph_bytes(nodes, ports, wires))) return;
 if (!net.nodes.try_reserve(nodes) || !net.ports.try_reserve(ports)
  || !net.wires.try_reserve(wires) || !net.interfaces.try_reserve(1))
 { reader.fail("AOT executable graph arena reservation failed"); return; }
 for (uint index = 0; index < nodes && !reader.failed; index++)
 {
  AgentType kind = (AgentType)reader.enum_u32((uint)AgentType.NET_ITERATION_CURSOR_AGENT,
   "AOT executable graph agent kind is unknown");
  if (!aot_net_agent_kind(kind))
  { reader.fail("AOT executable graph contains a legacy agent or runtime-only authority"); return; }
  NetRef reference = net.nodes.push({ .type = kind });
  Node* node = net.nodes.get_ref(reference);
  switch (kind)
  {
  case FAN:
   node.agent.fan.phase_two_rotated = reader.boolean();
   node.agent.fan.principal = aot_net_read_port(reader, net, reference, PRINCIPAL, 0, ports);
   node.agent.fan.left = aot_net_read_port(reader, net, reference, LEFT, 0, ports);
   node.agent.fan.right = aot_net_read_port(reader, net, reference, RIGHT, 0, ports);
   continue;
  case ERASER:
   node.agent.eraser.principal = aot_net_read_port(reader, net, reference, PRINCIPAL, 0, ports);
   continue;
  case REPLICATOR:
   node.agent.replicator.delta_level = reader.u64();
   node.agent.replicator.status = (ReplicatorStatus)reader.enum_u32((uint)ReplicatorStatus.UNKNOWN,
    "AOT executable replicator status is invalid");
   node.agent.replicator.observable = reader.boolean();
   node.agent.replicator.origin = reader.u64();
   if (node.agent.replicator.delta_level > (ulong)long::max
    || node.agent.replicator.origin > (ulong)long::max)
   { reader.fail("AOT executable sharing level or observable origin overflows"); }
  default:
   PracticalAgent* p = &node.agent.practical;
   p.storage = mitos_storage::INVALID_STORAGE_HANDLE;
   p.continuation = INVALID_NET_REF;
   p.semantic_id = reader.u32(); p.type_id = reader.u32(); p.payload = (long)reader.u64();
   p.descriptor = reader.usize(); p.source_order = reader.usize(); p.occurrence_order = reader.usize();
   if (kind == STRING_AGENT)
   {
    // Net.free owns practical payloads through mem, not the metadata allocator.
    AotReader text_reader = *reader;
    text_reader.allocator = mem;
    p.text = text_reader.string(mitos::MITOS_MAX_STRING_LITERAL_BYTES);
    reader.cursor = text_reader.cursor;
    if (text_reader.failed) reader.fail(text_reader.diagnostic);
    p.owns_text = true;
    net_account_node_payload_allocate(net, node, p.text.len);
   }
  }
  uint arity = reader.u32();
  if (!reader.count(arity, AOT_NET_MAX_PORTS, 12, NetRef::size)) return;
  if ((usz)arity + 1 > (usz)ports - net.ports.live_count)
  { reader.fail("AOT executable auxiliary count exceeds declared ports"); return; }
  NetRef[] auxiliaries = alloc::new_array(mem, NetRef, arity);
  foreach (&auxiliary : auxiliaries) *auxiliary = INVALID_NET_REF;
  net_account_node_references_allocate(net, node, arity);
  if (kind == REPLICATOR) { node.agent.replicator.auxiliaries = auxiliaries; }
  else { node.agent.practical.auxiliaries = auxiliaries; }
  NetRef principal = aot_net_read_port(reader, net, reference, PRINCIPAL, 0, ports);
  if (kind == REPLICATOR) { node.agent.replicator.principal = principal; }
  else { node.agent.practical.principal = principal; }
  foreach (position, &auxiliary : auxiliaries)
   *auxiliary = aot_net_read_port(reader, net, reference, AUXILIARY, (usz)position, ports);
 }
 if (reader.failed) return;
 NetRef boundary = aot_net_read_port(reader, net, INVALID_NET_REF, AUXILIARY, 0, ports, true);
 if (reader.failed) return;
 *root = net.interfaces.push({ .type = ROOT, .port = boundary });
 if (net.ports.live_count != ports)
 { reader.fail("AOT executable graph has fewer ports than declared"); return; }
 uint previous = 0;
 for (uint index = 0; index < wires && !reader.failed; index++)
 {
  uint a = reader.u32(); uint b = reader.u32();
  if (a >= b || b >= ports || (index && a <= previous))
  { reader.fail("AOT executable wire indices are invalid or noncanonical"); return; }
  previous = a;
  NetRef left = net.ports.generation_ref((SlotId)a);
  NetRef right = net.ports.generation_ref((SlotId)b);
  Port* first = net.ports.get_ref(left);
  Port* second = net.ports.get_ref(right);
  if (first.wire_id != INVALID_NET_REF || second.wire_id != INVALID_NET_REF
   || first.polarity == second.polarity)
  { reader.fail("AOT executable wire reuses a port or connects equal polarities"); return; }
  connect(net, left, right);
 }
 if (!reader.failed && !validate_net(net))
 { reader.fail("AOT executable graph violates topology, sharing, or ownership invariants"); }
}

fn void aot_net_write_uints(AotWriter* writer, uint[] values) @private
{
 if (!writer.count(values.len, DELTA_NET_COMPILE_MAX_NODES, uint::size)) return;
 foreach (value : values) writer.u32(value);
}

fn uint[] aot_net_read_uints(AotReader* reader) @private
{
 uint count = reader.u32();
 if (!reader.count(count, DELTA_NET_COMPILE_MAX_NODES, 4, uint::size)) return {};
 uint[] values = alloc::new_array(reader.allocator, uint, count);
 foreach (&value : values) *value = reader.u32();
 return values;
}

fn void aot_net_write_signature(AotWriter* writer, DeltaNetSignature* signature) @private
{
 if (!writer.count(signature.parameters.len, 256,
  mitos::MethodTypePattern::size)) return;
 foreach (&parameter : signature.parameters) aot_write_pattern(writer, parameter);
 aot_write_pattern(writer, &signature.result);
 aot_write_strings(writer, signature.type_variables);
 aot_write_strings(writer, signature.captured_type_variables);
 writer.u32(signature.lexical_captures);
 aot_write_effect_row(writer, &signature.effects);
 writer.u32((uint)signature.runtime_type); writer.u32(signature.span);
 writer.u32(signature.call_operation); writer.u32(signature.internal ? 1 : 0);
}

fn void aot_net_read_signature(AotReader* reader, DeltaNetSignature* signature) @private
{
 uint count = reader.u32();
 if (!reader.count(count, 256, 68, mitos::MethodTypePattern::size)) return;
 signature.parameters = alloc::new_array(reader.allocator, mitos::MethodTypePattern, count);
 foreach (&parameter : signature.parameters) *parameter = {};
 foreach (&parameter : signature.parameters) *parameter = aot_read_pattern(reader);
 signature.result = aot_read_pattern(reader);
 signature.type_variables = aot_read_identifiers(reader);
 signature.captured_type_variables = aot_read_identifiers(reader);
 signature.lexical_captures = reader.u32();
 signature.effects = aot_read_effect_row(reader);
 signature.runtime_type = (mitos::TypeId)reader.u32(); signature.span = reader.u32();
 signature.call_operation = reader.u32(); signature.internal = reader.boolean();
}

fn void aot_net_write_operation(AotWriter* writer, DeltaNetOperation* op) @private
{
 writer.u32((uint)op.kind); writer.u32(op.span); writer.u32(op.target); writer.u32(op.arity);
 writer.u64(op.source_order); writer.u64(op.origin);
 writer.u32((uint)op.type_id); writer.u32((uint)op.effect);
 aot_write_type_ids(writer, op.parameters);
 aot_net_write_uints(writer, op.constructors); aot_net_write_uints(writer, op.branch_arities);
 if (!writer.count(op.clauses.len, mitos::MITOS_MAX_HANDLER_CLAUSES, DeltaNetClause::size)) return;
 foreach (&clause : op.clauses)
 {
  writer.u32((uint)clause.effect); writer.u32((uint)clause.operation);
  aot_write_type_ids(writer, clause.parameters);
  writer.u32((uint)clause.result); writer.u32(clause.span); writer.u32(clause.multi ? 1 : 0);
 }
 writer.u32(op.stateful ? 1 : 0); writer.u32(op.internal ? 1 : 0);
}

fn void aot_net_read_operation(AotReader* reader, DeltaNetOperation* op) @private
{
 op.kind = (DeltaNetOperationKind)reader.enum_u32((uint)DeltaNetOperationKind.NET_INVOKE,
  "AOT executable operation kind is invalid");
 op.span = reader.u32(); op.target = reader.u32(); op.arity = reader.u32();
 op.source_order = reader.u64(); op.origin = reader.u64();
 op.type_id = (mitos::TypeId)reader.u32(); op.effect = (mitos::EffectId)reader.u32();
 op.parameters = aot_read_type_ids(reader);
 op.constructors = aot_net_read_uints(reader); op.branch_arities = aot_net_read_uints(reader);
 uint count = reader.u32();
 if (!reader.count(count, mitos::MITOS_MAX_HANDLER_CLAUSES, 24, DeltaNetClause::size)) return;
 op.clauses = alloc::new_array(reader.allocator, DeltaNetClause, count);
 foreach (&clause : op.clauses) *clause = {};
 foreach (&clause : op.clauses)
 {
  clause.effect = (mitos::EffectId)reader.u32(); clause.operation = (mitos::OperationId)reader.u32();
  clause.parameters = aot_read_type_ids(reader);
  clause.result = (mitos::TypeId)reader.u32(); clause.span = reader.u32(); clause.multi = reader.boolean();
 }
 op.stateful = reader.boolean(); op.internal = reader.boolean();
}

fn bool aot_net_effect_signature(mitos::DeltaProgram* metadata, mitos::EffectId concrete,
 mitos::OperationId operation_id, mitos::TypeId[] parameters, mitos::TypeId result) @private
{
 mitos::DeltaOperationDescriptor* operation = aot_operation_descriptor(metadata, operation_id);
 if (!operation || operation.parameter_types.len != parameters.len) return false;
 mitos::DeltaEffectDescriptor* effect = aot_effect_descriptor(metadata, operation.effect);
 mitos::DeltaEffectInstanceDescriptor* instance = aot_effect_instance(metadata, concrete);
 if (!effect) return false;
 if (effect.parameters.len)
 {
  if (!instance || instance.constructor != effect.id || instance.arguments.len != effect.parameters.len) return false;
 }
 else if (concrete != effect.id || instance) return false;
 foreach (index, &pattern : operation.parameter_types)
  if (!aot_effect_type_matches(metadata, effect, instance, pattern, parameters[index])) return false;
 return aot_effect_type_matches(metadata, effect, instance, &operation.result_type, result);
}

fn void aot_net_sort_clause_pairs(ulong[] values, ulong[] scratch, usz begin, usz end) @private
{
	if (end - begin < 2) return;
	usz middle = begin + (end - begin) / 2;
	aot_net_sort_clause_pairs(values, scratch, begin, middle);
	aot_net_sort_clause_pairs(values, scratch, middle, end);
	usz left = begin;
	usz right = middle;
	usz output = begin;
	while (left < middle || right < end)
	{
		if (right >= end || (left < middle && values[left] <= values[right]))
		{
			scratch[output++] = values[left++];
		}
		else
		{
			scratch[output++] = values[right++];
		}
	}
	for (usz index = begin; index < end; index++) values[index] = scratch[index];
}


fn bool aot_net_operation_valid(DeltaExecutableImage* image, mitos::DeltaProgram* metadata,
 DeltaNetOperation* op) @private
{
 if (op.span > metadata.spans.len || op.arity > DELTA_NET_COMPILE_MAX_NODES
  || op.origin > (ulong)long::max || op.source_order > (ulong)usz::max
  || (op.type_id && !aot_valid_type(metadata, op.type_id))
  || (op.internal && op.kind != NET_CALL && op.kind != NET_INVOKE)
  || (op.stateful && op.kind != NET_HANDLE && op.kind != NET_RESUME)
  || (op.effect && op.kind != NET_PERFORM)
  || (op.origin && op.kind != NET_SPREAD)
  || (op.parameters.len && op.kind != NET_PERFORM && op.kind != NET_RESUME)
  || (op.clauses.len && op.kind != NET_HANDLE)
  || ((op.constructors.len || op.branch_arities.len) && op.kind != NET_MATCH)) return false;
 foreach (type_id : op.parameters) if (!aot_valid_type(metadata, type_id)) return false;
 switch (op.kind)
 {
 case NET_INVOKE:
 case NET_CALL: return op.arity >= (op.internal ? 0 : 1) && op.arity <= 257;
 case NET_GENERIC_CALL:
  return op.target < (usz)metadata.methods.generics.len()
   && op.arity == metadata.methods.generics[(sz)op.target].arity && op.arity <= 256;
 case NET_CONSTRUCT:
  return op.target < metadata.constructors.len && op.arity == metadata.constructors[op.target].fields.len;
 case NET_PRIMITIVE:
  return op.target < metadata.primitives.len && op.arity == 2
   && metadata.primitives[op.target].arity == 2 && op.type_id == metadata.primitives[op.target].result;
 case NET_MATCH:
  if (!op.constructors.len || op.arity != op.constructors.len + 1
   || op.branch_arities.len != op.constructors.len
   || op.constructors.len > metadata.constructors.len + 1) return false;
  uint[(MITOS_AOT_MAX_CONSTRUCTORS + 31) / 32] seen = {};
  mitos::TypeId matched_type = mitos::TYPE_ID_INVALID;
  bool wildcard = false;
  usz explicit_count = 0;
  foreach (index, constructor : op.constructors)
  {
   if (constructor == uint::max)
   {
    if (op.branch_arities[index] > 1 || index + 1 != op.constructors.len) return false;
    wildcard = true;
    continue;
   }
   if (constructor >= metadata.constructors.len || constructor >= MITOS_AOT_MAX_CONSTRUCTORS
    || op.branch_arities[index] != metadata.constructors[constructor].fields.len) return false;
   uint mask = (uint)1 << (constructor % 32);
   if (seen[constructor / 32] & mask) return false;
   seen[constructor / 32] |= mask;
   mitos::TypeId owner = metadata.constructors[constructor].type_constructor;
   if (matched_type && matched_type != owner) return false;
   matched_type = owner;
   explicit_count++;
  }
  if (wildcard) return true;
  usz total = 0;
  foreach (&constructor : metadata.constructors)
   if (constructor.type_constructor == matched_type) total++;
  return explicit_count && explicit_count == total;
 case NET_TYPE_VALUE: return !op.arity && aot_valid_type(metadata, op.type_id);
 case NET_TYPE_OF:
 case NET_GATHER:
 case NET_ARRAY_LENGTH:
 case NET_RETURN: return op.arity == 1;
 case NET_ASSERT_TYPE: return op.arity == 1 && aot_valid_type(metadata, op.type_id);
 case NET_SPREAD: return op.arity > 0 && op.arity <= DELTA_NET_MAX_ALTERNATIVES && op.origin > 0;
 case NET_ARRAY_OF: return op.arity > 0 && op.arity <= DELTA_NET_MAX_ALTERNATIVES;
 case NET_ARRAY_AT:
 case NET_FOR_EACH:
 case NET_HANDLER_RETURN:
 case NET_ABORT: return op.arity == 2;
 case NET_FOR_EACH_NEXT: return op.arity == 3;
 case NET_RESUME: return op.arity == (op.stateful ? 3 : 2) && aot_valid_type(metadata, op.type_id);
 case NET_PERFORM:
  return op.target < metadata.effects.operations.len && op.parameters.len == op.arity
   && aot_net_effect_signature(metadata, op.effect, metadata.effects.operations[op.target].id,
    op.parameters, op.type_id);
 case NET_HANDLE:
  if (op.arity != op.clauses.len + 3 || !aot_valid_type(metadata, op.type_id)
   || op.clauses.len > mitos::MITOS_MAX_HANDLER_CLAUSES
   || (!op.stateful && op.type_id != mitos::TYPE_ID_UNIT)) return false;
  ulong[mitos::MITOS_MAX_HANDLER_CLAUSES] pairs;
  ulong[mitos::MITOS_MAX_HANDLER_CLAUSES] scratch;
  foreach (index, &clause : op.clauses)
  {
   if (clause.span > metadata.spans.len
    || !aot_net_effect_signature(metadata, clause.effect, clause.operation, clause.parameters, clause.result)) return false;
   mitos::DeltaOperationDescriptor* operation = aot_operation_descriptor(metadata, clause.operation);
   if (clause.multi != operation.multi) return false;
   pairs[index] = ((ulong)(uint)clause.effect << 32) | (ulong)(uint)clause.operation;
  }
  aot_net_sort_clause_pairs(pairs[..], scratch[..], 0, op.clauses.len);
  for (usz index = 1; index < op.clauses.len; index++)
   if (pairs[index] == pairs[index - 1]) return false;
  return true;
 case NET_JOIN:
  return op.arity > 0 && op.target < image.operations.len
   && image.operations[op.target].kind == NET_JOIN_WAIT
   && image.operations[op.target].arity == op.arity
   && image.operations[op.target].source_order == op.source_order;
 case NET_JOIN_WAIT: return op.arity > 0;
 }
}

fn bool aot_net_pattern_valid(mitos::DeltaProgram* metadata,
 mitos::MethodTypePattern* pattern, uint depth = 0) @private
{
 if (depth >= mitos::MITOS_MAX_TYPE_FORMAT_DEPTH
  || !aot_valid_span(pattern.span, metadata.source_names.len)) return false;
 // Internal handler/body signatures carry already concrete instance TypeIds,
 // unlike source method EXACT patterns, which name only nominal heads.
 if (pattern.kind == mitos::MethodTypePatternKind.METHOD_PATTERN_EXACT)
 { return !pattern.name.len && !pattern.arguments.len && aot_valid_type(metadata, pattern.type_id); }
 if (pattern.kind == mitos::MethodTypePatternKind.METHOD_PATTERN_APPLICATION)
 {
  mitos::TypeDescriptor* descriptor = mitos::type_descriptor(&metadata.types, pattern.type_id);
  if (!descriptor || pattern.name.len || !pattern.arguments.len
   || descriptor.arity != pattern.arguments.len) return false;
  foreach (&argument : pattern.arguments)
   if (!aot_net_pattern_valid(metadata, argument, depth + 1)) return false;
  return true;
 }
 return aot_valid_method_pattern(metadata, pattern, depth);
}

fn bool aot_net_pattern_bound(mitos::MethodTypePattern* pattern, DeltaNetSignature* signature) @private
{
 if (pattern.kind == mitos::MethodTypePatternKind.METHOD_PATTERN_VARIABLE)
 {
  foreach (name : signature.type_variables) if (name == pattern.name) return true;
  foreach (name : signature.captured_type_variables) if (name == pattern.name) return true;
  return false;
 }
 foreach (&argument : pattern.arguments) if (!aot_net_pattern_bound(argument, signature)) return false;
 return true;
}

fn bool aot_net_signature_valid(DeltaExecutableImage* image, mitos::DeltaProgram* metadata,
 DeltaNetSignature* signature) @private
{
 if (signature.span > metadata.spans.len || signature.call_operation >= image.operations.len
  || signature.parameters.len > 256 || signature.lexical_captures > DELTA_NET_COMPILE_MAX_NODES
  || signature.type_variables.len + signature.captured_type_variables.len > mitos::MITOS_MAX_METHOD_VARIABLES
  || (signature.runtime_type && !aot_valid_type(metadata, signature.runtime_type))
  || !aot_valid_effect_row(metadata, &signature.effects)
  || !aot_net_pattern_valid(metadata, &signature.result)
  || !aot_net_pattern_bound(&signature.result, signature)) return false;
 DeltaNetOperation* call = &image.operations[signature.call_operation];
 if ((call.kind != NET_CALL && call.kind != NET_INVOKE) || call.internal != signature.internal
  || call.arity != signature.parameters.len + (signature.internal ? 0 : 1)) return false;
 foreach (&parameter : signature.parameters)
  if (!aot_net_pattern_valid(metadata, parameter) || !aot_net_pattern_bound(parameter, signature)) return false;
 foreach (index, name : signature.type_variables)
 {
  if (name.len != 1 || name[0] < 'A' || name[0] > 'Z') return false;
  foreach (earlier : signature.type_variables[:index]) if (earlier == name) return false;
  foreach (captured : signature.captured_type_variables) if (captured == name) return false;
 }
 foreach (index, name : signature.captured_type_variables)
 {
  if (name.len != 1 || name[0] < 'A' || name[0] > 'Z') return false;
  foreach (earlier : signature.captured_type_variables[:index]) if (earlier == name) return false;
 }
 return true;
}

fn bool aot_net_graph_metadata_valid(DeltaExecutableImage* image, mitos::DeltaProgram* metadata,
 Net* net) @private
{
 for (SlotId id = 0; id < net.nodes.next_id; id++)
 {
  if (!net.nodes.contains_id(id)) continue;
  Node* node = net.nodes.get_ref_id(id);
  if (!aot_net_agent_kind(node.type)) return false;
  if (!is_practical_agent_type(node.type)) continue;
  PracticalAgent* p = &node.agent.practical;
  if (!aot_net_practical_is_immutable(node.type, p) || p.semantic_id > metadata.spans.len
   || (p.type_id && !aot_valid_type(metadata, (mitos::TypeId)p.type_id))) return false;
  if (net.ports.get_ref(p.principal).polarity != (node.type == NET_DEMAND_AGENT ? CHILD : PARENT)) return false;
  switch (node.type)
  {
  case NET_FUNCTION_AGENT:
   if (p.descriptor >= image.signatures.len || p.payload) return false;
   DeltaNetSignature* signature = &image.signatures[p.descriptor];
   if (p.auxiliaries.len != 1 + signature.captured_type_variables.len + (sz)signature.lexical_captures
    || p.type_id != (uint)signature.runtime_type) return false;
   usz binders = signature.captured_type_variables.len + (usz)signature.lexical_captures
    + signature.type_variables.len + signature.parameters.len + (usz)(signature.internal ? 0 : 2);
   if (!binders || binders > net.nodes.live_count) return false;
   NetRef body = p.auxiliaries[0];
   for (usz binder = 0; binder < binders; binder++)
   {
    NetRef peer = delta_net_peer(net, body);
    if (!net.ports.contains_ref(peer)) return false;
    Port* port = net.ports.get_ref(peer);
    if (port.slot.type != PRINCIPAL || port.polarity != PARENT
     || !net.nodes.contains_ref(port.node_id)) return false;
    Node* abstraction = net.nodes.get_ref(port.node_id);
    if (abstraction.type != FAN) return false;
    body = abstraction.agent.fan.left;
   }
  case NET_OPERATION_AGENT:
   if (p.descriptor >= image.operations.len) return false;
   DeltaNetOperation* operation = &image.operations[p.descriptor];
   if (p.auxiliaries.len != (sz)operation.arity + (operation.internal ? 1 : 2)
    || p.type_id != (uint)operation.type_id || p.payload) return false;
  case NET_DEMAND_AGENT:
   if (p.auxiliaries.len != 1 || p.type_id || p.payload || p.descriptor) return false;
  case STRING_AGENT:
   if (p.auxiliaries.len || p.type_id != (uint)mitos::TYPE_ID_STRING || p.payload || p.descriptor) return false;
  case TYPE_VALUE_AGENT:
   if (p.auxiliaries.len || p.payload <= 0 || (ulong)p.payload > (ulong)uint::max
    || !aot_valid_type(metadata, (mitos::TypeId)p.payload) || p.descriptor) return false;
  case I64_AGENT:
   if (p.auxiliaries.len || p.descriptor
    || (p.type_id != (uint)mitos::TYPE_ID_I64 && p.type_id != (uint)mitos::TYPE_ID_UNIT
     && p.type_id != (uint)mitos::TYPE_ID_BOOL)
    || (p.type_id == (uint)mitos::TYPE_ID_UNIT && p.payload)
    || (p.type_id == (uint)mitos::TYPE_ID_BOOL && p.payload != 0 && p.payload != 1)) return false;
  default: return false;
  }
 }
 return true;
}

fn bool aot_net_image_metadata_valid(DeltaExecutableImage* image, mitos::DeltaProgram* metadata) @private
{
 if (!metadata || !image.entry_initialized || image.return_call >= image.operations.len
  || image.result_assertion >= image.operations.len || image.handler_return >= image.operations.len
  || image.for_each_next >= image.operations.len || image.continuation_signature >= image.signatures.len) return false;
 DeltaNetOperation* returned = &image.operations[image.return_call];
 DeltaNetOperation* assertion = &image.operations[image.result_assertion];
 DeltaNetSignature* continuation = &image.signatures[image.continuation_signature];
 if (returned.kind != NET_CALL || !returned.internal || returned.arity != 2
  || assertion.kind != NET_ASSERT_TYPE || assertion.type_id != mitos::TYPE_ID_ANY
  || image.operations[image.handler_return].kind != NET_HANDLER_RETURN
  || image.operations[image.for_each_next].kind != NET_FOR_EACH_NEXT
  || !continuation.internal || continuation.parameters.len != 2
  || continuation.type_variables.len || continuation.captured_type_variables.len || continuation.lexical_captures
  || continuation.call_operation != image.return_call || continuation.runtime_type || continuation.span
  || continuation.effects.required.len || continuation.effects.has_tail
  || continuation.result.kind != mitos::MethodTypePatternKind.METHOD_PATTERN_ANY) return false;
 foreach (&parameter : continuation.parameters)
  if (parameter.kind != mitos::MethodTypePatternKind.METHOD_PATTERN_ANY) return false;
 // Templates use the dense dispatch function index, never executable body IDs.
 // Generic grouping need not preserve declaration order.
 usz count = 0;
 foreach (&generic : metadata.methods.generics)
 {
  foreach (&method : generic.methods)
  {
   if (method.function_index >= image.methods.len) return false;
   DeltaNetTemplate* executable = &image.methods[method.function_index];
   count++;
   if (!executable.initialized || executable.signature >= image.signatures.len
    || executable.source_function != method.function_index) return false;
   DeltaNetSignature* signature = &image.signatures[executable.signature];
   if (signature.internal || signature.captured_type_variables.len || signature.lexical_captures
    || signature.parameters.len != method.parameters.len
    || signature.type_variables.len != method.type_variables.len
    || !aot_method_pattern_equal(&signature.result, &method.result)) return false;
   foreach (index, &parameter : signature.parameters)
    if (!aot_method_pattern_equal(parameter, &method.parameters[index])) return false;
   foreach (index, variable : signature.type_variables)
    if (variable != method.type_variables[index]) return false;
   if (method.function_index >= metadata.effects.rows.len) return false;
   mitos::DeltaEffectRowDescriptor* effects = &metadata.effects.rows[method.function_index];
   if (effects.function_index != method.function_index
    || !mitos::resolved_effect_row_equal(&signature.effects,
     effects.has_assertion ? &effects.asserted : &effects.inferred)) return false;
   NetRef value = delta_net_value_at(&executable.graph, executable.graph.interfaces.get_ref(executable.root).port);
   if (!executable.graph.nodes.contains_ref(value)
    || executable.graph.nodes.get_ref(value).type != NET_FUNCTION_AGENT
    || executable.graph.nodes.get_ref(value).agent.practical.descriptor != executable.signature) return false;
  }
 }
 return count == image.methods.len;
}

// Both publication and loading enforce the same executable contract. The
// metadata validator runs first; no source-node IDs or bodies participate.
fn bool validate_aot_executable_image(DeltaExecutableImage* image, mitos::DeltaProgram* metadata)
{
 if (!image || !metadata || !image.entry_initialized
  || image.methods.len != metadata.methods.method_count
  || image.entry.interfaces.live_count != 1
  || !image.entry.interfaces.contains_ref(image.root)
  || image.entry.interfaces.get_ref(image.root).type != ROOT
  || !validate_net(&image.entry)) return false;
 foreach (&operation : image.operations)
  if (!aot_net_operation_valid(image, metadata, operation)) return false;
 foreach (&signature : image.signatures)
  if (!aot_net_signature_valid(image, metadata, signature)) return false;
 if (!aot_net_graph_metadata_valid(image, metadata, &image.entry)) return false;
 foreach (&method : image.methods)
 {
  if (!method.initialized || method.graph.interfaces.live_count != 1
   || !method.graph.interfaces.contains_ref(method.root)
   || method.graph.interfaces.get_ref(method.root).type != ROOT
   || !validate_net(&method.graph)
   || !aot_net_graph_metadata_valid(image, metadata, &method.graph)) return false;
 }
 return aot_net_image_metadata_valid(image, metadata);
}

fn void aot_write_executable_net_image(AotWriter* writer, DeltaExecutableImage* image)
{
 if (writer.failed) return;
 if (!image || !image.entry_initialized) { writer.failed = true; return; }
 writer.u32(image.return_call); writer.u32(image.result_assertion);
 writer.u32(image.continuation_signature); writer.u32(image.handler_return); writer.u32(image.for_each_next);
 if (!writer.count(image.signatures.len, DELTA_NET_COMPILE_MAX_NODES, DeltaNetSignature::size)) return;
 foreach (&signature : image.signatures) aot_net_write_signature(writer, signature);
 if (!writer.count(image.operations.len, DELTA_NET_COMPILE_MAX_NODES, DeltaNetOperation::size)) return;
 foreach (&operation : image.operations) aot_net_write_operation(writer, operation);
 if (!writer.count(image.methods.len, mitos::MITOS_MAX_METHODS, DeltaNetTemplate::size)) return;
 foreach (&method : image.methods)
 {
  if (!method.initialized) { writer.failed = true; return; }
  writer.u32(method.signature); writer.u32(method.source_function);
  aot_net_write_graph(writer, &method.graph, method.root);
 }
 aot_net_write_graph(writer, &image.entry, image.root);
}

fn DeltaExecutableImage aot_read_executable_net_image(AotReader* reader, mitos::DeltaProgram* metadata)
{
 DeltaExecutableImage image = { .allocator = reader.allocator, .root = INVALID_NET_REF };
 if (!reader.allocator || !reader.decode_budget || !metadata)
 { reader.fail("AOT executable image requires an allocator, cumulative budget, and validated metadata"); return image; }
 image.return_call = reader.u32(); image.result_assertion = reader.u32();
 image.continuation_signature = reader.u32(); image.handler_return = reader.u32(); image.for_each_next = reader.u32();
 uint signatures = reader.u32();
 if (reader.count(signatures, DELTA_NET_COMPILE_MAX_NODES, 4, DeltaNetSignature::size))
 {
  image.signatures = alloc::new_array(reader.allocator, DeltaNetSignature, signatures);
  foreach (&signature : image.signatures) *signature = {};
  foreach (&signature : image.signatures) { if (reader.failed) break; aot_net_read_signature(reader, signature); }
 }
 uint operations = reader.failed ? 0 : reader.u32();
 if (reader.count(operations, DELTA_NET_COMPILE_MAX_NODES, 4, DeltaNetOperation::size))
 {
  image.operations = alloc::new_array(reader.allocator, DeltaNetOperation, operations);
  foreach (&operation : image.operations) *operation = {};
  foreach (&operation : image.operations) { if (reader.failed) break; aot_net_read_operation(reader, operation); }
 }
 uint methods = reader.failed ? 0 : reader.u32();
 if (reader.count(methods, mitos::MITOS_MAX_METHODS, 8, DeltaNetTemplate::size))
 {
  image.methods = alloc::new_array(reader.allocator, DeltaNetTemplate, methods);
  foreach (&method : image.methods) *method = {};
  foreach (&method : image.methods)
  {
   if (reader.failed) break;
   method.signature = reader.u32(); method.source_function = reader.u32();
   aot_net_init_graph(&method.graph); method.initialized = true; method.root = INVALID_NET_REF;
   aot_net_read_graph(reader, &method.graph, &method.root);
  }
 }
 if (!reader.failed)
 {
  aot_net_init_graph(&image.entry); image.entry_initialized = true;
  aot_net_read_graph(reader, &image.entry, &image.root);
 }
 if (!reader.failed && reader.cursor != reader.bytes.len)
 { reader.fail("AOT executable image contains trailing section bytes"); }
 if (!reader.failed && !validate_aot_executable_image(&image, metadata))
 { reader.fail("AOT executable topology, binder, operation, signature, or dispatch metadata mismatch"); }
 if (reader.failed) image.deinit();
 return image;
}
