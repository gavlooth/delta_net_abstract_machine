module delta_net_abstract_machine;
import std::collections::maybe;
import delta_net_abstract_machine::mitos_storage;

fn bool practical_agent_payload_equal(
 Net* net,
 AgentType agent_type,
 PracticalAgent* left,
 PracticalAgent* right
)
{
 bool left_stored = left.storage != mitos_storage::INVALID_STORAGE_HANDLE;
 bool right_stored = right.storage != mitos_storage::INVALID_STORAGE_HANDLE;
 if (agent_type == STRING_AGENT
  && left.type_id == (uint)mitos::TYPE_ID_STRING
  && right.type_id == (uint)mitos::TYPE_ID_STRING)
 {
  return practical_string_payload_equal(
   net, left, right, left_stored, right_stored
  );
 }
 if (left.storage_policy != right.storage_policy
  || left_stored != right_stored) return false;
 if (!left_stored) return left.text == right.text;
 if (left.storage_count != right.storage_count
  || left.storage_stride != right.storage_stride) return false;
 bool equal;
 return mitos_storage::bytes_equal(
  &net.storage, left.storage, right.storage, &equal
 ) == mitos_storage::StorageError.STORAGE_OK && equal;
}
fn bool practical_storage_metadata_matches_agent(
 AgentType agent_type,
 mitos_storage::StorageMetadata* metadata
) @private
{
 if (!metadata || metadata.kind != mitos::LayoutKind.LAYOUT_SEQUENCE)
 {
  return false;
 }
 switch (agent_type)
 {
 case STRING_AGENT:
  return metadata.type_id == mitos::TYPE_ID_STRING
   && metadata.element_type == mitos::TYPE_ID_INVALID
   && metadata.stride == 1
   && metadata.element_size == 1;
 case ARRAY_AGENT:
  return metadata.type_id != mitos::TYPE_ID_STRING
   && metadata.element_type != mitos::TYPE_ID_INVALID;
 default:
  return false;
 }
}

fn bool practical_inline_string_is_valid(PracticalAgent* practical) @private
{
 return practical
  && practical.type_id == (uint)mitos::TYPE_ID_STRING
  && practical.storage == mitos_storage::INVALID_STORAGE_HANDLE
  && practical.storage_policy == mitos::CopyPolicy.COPY_TRIVIAL
  && !practical.storage_count
  && !practical.storage_stride
  && practical.owns_text;
}

fn bool practical_stored_string_is_valid(
 Net* net,
 PracticalAgent* practical,
 mitos_storage::StorageMetadata* metadata
) @private
{
 if (!net || !practical || !metadata
  || practical.type_id != (uint)mitos::TYPE_ID_STRING
  || practical.storage == mitos_storage::INVALID_STORAGE_HANDLE
  || practical.storage_policy != mitos::CopyPolicy.COPY_SHARED_IMMUTABLE
  || practical.storage_stride != 1
  || practical.owns_text
  || practical.text.len
  || mitos_storage::storage_metadata(
   &net.storage, practical.storage, metadata
  ) != mitos_storage::StorageError.STORAGE_OK) return false;
 return practical_storage_metadata_matches_agent(STRING_AGENT, metadata)
  && metadata.type_id == (mitos::TypeId)practical.type_id
  && metadata.copy_policy == practical.storage_policy
  && metadata.owner_count
  && metadata.byte_length == practical.storage_count;
}

fn bool practical_string_payload_equal(
 Net* net,
 PracticalAgent* left,
 PracticalAgent* right,
 bool left_stored,
 bool right_stored
) @private
{
 if (!left_stored && !right_stored)
 {
  return practical_inline_string_is_valid(left)
   && practical_inline_string_is_valid(right)
   && left.text == right.text;
 }
 mitos_storage::StorageMetadata left_metadata;
 mitos_storage::StorageMetadata right_metadata;
 if (left_stored && right_stored)
 {
  if (!practical_stored_string_is_valid(net, left, &left_metadata)
   || !practical_stored_string_is_valid(net, right, &right_metadata))
  {
   return false;
  }
  bool equal;
  return mitos_storage::bytes_equal(
   &net.storage, left.storage, right.storage, &equal
  ) == mitos_storage::StorageError.STORAGE_OK && equal;
 }
 PracticalAgent* stored = left_stored ? left : right;
 PracticalAgent* inline_string = left_stored ? right : left;
 if (!practical_inline_string_is_valid(inline_string)
  || !practical_stored_string_is_valid(net, stored, &left_metadata)
  || left_metadata.byte_length != inline_string.text.len)
 {
  return false;
 }
 char[] bytes = alloc::new_array(
  mem, char, (sz)left_metadata.byte_length
 );
 defer alloc::free(mem, bytes);
 return mitos_storage::copy_all(&net.storage, stored.storage, bytes)
   == mitos_storage::StorageError.STORAGE_OK
  && (String)bytes == inline_string.text;
}

// Moves one generation-checked owner lease into a storage-backed practical
// node. The caller's source becomes stale only after every payload invariant
// succeeds.
fn bool practical_agent_take_storage(
 Net* net,
 NetRef practical_ref,
 mitos_storage::StorageHandle* source,
 usz count,
 usz stride
)
{
 if (!net || !source || !net.nodes.contains_ref(practical_ref)) return false;
 Node* node = net.nodes.get_ref(practical_ref);
 if (!agent_type_supports_storage(node.type)) return false;
 PracticalAgent* practical = &node.agent.practical;
 if (practical.storage != mitos_storage::INVALID_STORAGE_HANDLE
  || *source == mitos_storage::INVALID_STORAGE_HANDLE
  || !practical.type_id || !stride
  || practical.owns_text || practical.text.len
  || practical.storage_policy != mitos::CopyPolicy.COPY_TRIVIAL
  || practical.storage_count || practical.storage_stride) return false;
 mitos_storage::StorageMetadata metadata;
 if (mitos_storage::storage_metadata(&net.storage, *source, &metadata)
   != mitos_storage::StorageError.STORAGE_OK
  || !practical_storage_metadata_matches_agent(node.type, &metadata)
  || metadata.type_id != (mitos::TypeId)practical.type_id
  || metadata.copy_policy != mitos::CopyPolicy.COPY_SHARED_IMMUTABLE
  || metadata.stride != stride
  || metadata.element_size != stride
  || !metadata.owner_count
  || count > usz::max / stride
  || metadata.byte_length != count * stride) return false;
 mitos_storage::StorageHandle attached = mitos_storage::INVALID_STORAGE_HANDLE;
 if (mitos_storage::attach_owner(
   &net.storage, source, &attached
  ) != mitos_storage::StorageError.STORAGE_OK) return false;
 net_mutation_touch_node(net, practical_ref);
 practical.storage = attached;
 practical.storage_policy = metadata.copy_policy;
 practical.storage_count = count;
 practical.storage_stride = stride;
 return true;
}

// A successful preflight guarantees that the node's storage owner can be
// retired before any graph record is changed. Reductions are coordinator-
// serialized, so the owner cannot change between this check and retirement.
fn bool practical_agent_can_drop(Net* net, NetRef practical_ref) @private
{
 if (!net || !net.nodes.contains_ref(practical_ref)) return false;
 Node* node = net.nodes.get_ref(practical_ref);
 if (!is_practical_agent_type(node.type)) return false;
 PracticalAgent* practical = &node.agent.practical;
 if (practical.storage == mitos_storage::INVALID_STORAGE_HANDLE) return true;
 return mitos_storage::storage_metadata(
  &net.storage, practical.storage, null
 ) == mitos_storage::StorageError.STORAGE_OK;
}

// Pair retirement is only atomic when each practical node owns a distinct
// lease. Two copied handles name the same single-owner lease: releasing either
// one would make the other stale before the graph rewrite commits.
fn bool practical_agent_pair_can_drop(
 Net* net,
 NetRef first_ref,
 NetRef second_ref
) @private
{
 if (first_ref == second_ref
  || !practical_agent_can_drop(net, first_ref)
  || !practical_agent_can_drop(net, second_ref)) return false;
 PracticalAgent* first = &net.nodes.get_ref(first_ref).agent.practical;
 PracticalAgent* second = &net.nodes.get_ref(second_ref).agent.practical;
 return first.storage == mitos_storage::INVALID_STORAGE_HANDLE
  || second.storage == mitos_storage::INVALID_STORAGE_HANDLE
  || first.storage != second.storage;
}

fn bool practical_agent_release_storage(
 Net* net,
 NetRef practical_ref,
 PracticalAgent* practical
) @private
{
 if (practical.storage == mitos_storage::INVALID_STORAGE_HANDLE) return true;
 if (mitos_storage::release(&net.storage, practical.storage)
   != mitos_storage::StorageError.STORAGE_OK) return false;
 net_mutation_touch_node(net, practical_ref);
 practical.storage = mitos_storage::INVALID_STORAGE_HANDLE;
 practical.storage_policy = mitos::CopyPolicy.COPY_TRIVIAL;
 practical.storage_count = 0;
 practical.storage_stride = 0;
 return true;
}
// Retires storage ownership without freeing graph-owned payloads. A reduction
// uses this after preflight and before changing ports, wires, continuations, or
// node records; destroy_node_record later frees the remaining allocations.
fn bool practical_agent_retire_storage(Net* net, NetRef practical_ref) @private
{
 if (!net || !net.nodes.contains_ref(practical_ref)) return false;
 Node* node = net.nodes.get_ref(practical_ref);
 if (!is_practical_agent_type(node.type)) return false;
 if (node.agent.practical.storage == mitos_storage::INVALID_STORAGE_HANDLE) return true;
 return practical_agent_release_storage(net, practical_ref, &node.agent.practical);
}


fn void net_account_node_payload_allocate(
 Net* net,
 Node* node,
 usz bytes
)
{
 if (!net.node_payload_bytes_accounted || !bytes) return;
 assert(bytes <= usz::max - net.node_payload_bytes
  && bytes <= usz::max - node.accounted_payload_bytes,
  "net node payload byte accounting overflow");
 net.node_payload_bytes += bytes;
 node.accounted_payload_bytes += bytes;
}

fn void net_account_node_payload_free(Net* net, Node* node)
{
 usz bytes = node.accounted_payload_bytes;
 if (!net.node_payload_bytes_accounted || !bytes) return;
 assert(bytes <= net.node_payload_bytes,
  "net node payload byte accounting underflow");
 net.node_payload_bytes -= bytes;
 node.accounted_payload_bytes = 0;
}

fn void net_account_node_references_allocate(
 Net* net,
 Node* node,
 usz count
)
{
 assert(count <= usz::max / (usz)NetRef::size,
  "net node reference byte accounting overflow");
 net_account_node_payload_allocate(
  net, node, count * (usz)NetRef::size
 );
}

fn void practical_agent_free_allocations(Net* net, Node* node) @private
{
 PracticalAgent* practical = &node.agent.practical;
 net_account_node_payload_free(net, node);
 mem::free(practical.auxiliaries);
 practical.auxiliaries = { };
 if (practical.owns_text) mem::free(practical.text);
 practical.text = "";
 practical.owns_text = false;
}


// Drops only a practical node owned by this net. A failed storage release
// leaves the node and its sole owner handle intact so it can be diagnosed or
// retried without orphaning the lease.
fn bool practical_agent_drop(Net* net, NetRef practical_ref)
{
 if (!practical_agent_retire_storage(net, practical_ref)) return false;
 Node* node = net.nodes.get_ref(practical_ref);
 if (node.agent.practical.auxiliaries.len || node.agent.practical.owns_text
  || node.agent.practical.text.len) { net_mutation_touch_node(net, practical_ref); }
 practical_agent_free_allocations(net, node);
 return true;
}

fn bool practical_agent_storage_copy(
 Net* net,
 NetRef practical_ref,
 char[]* output,
 Allocator allocator = mem
)
{
 if (!net || !output || !net.nodes.contains_ref(practical_ref)) return false;
 Node* node = net.nodes.get_ref(practical_ref);
 if (!agent_type_supports_storage(node.type)) return false;
 PracticalAgent* practical = &node.agent.practical;
 if (practical.storage == mitos_storage::INVALID_STORAGE_HANDLE) return false;
 usz length;
 if (mitos_storage::byte_length(&net.storage, practical.storage, &length)
   != mitos_storage::StorageError.STORAGE_OK) return false;
 char[] bytes = alloc::new_array(allocator, char, (sz)length);
 if (mitos_storage::copy_all(&net.storage, practical.storage, bytes)
   != mitos_storage::StorageError.STORAGE_OK)
 {
  alloc::free(allocator, bytes);
  return false;
 }
 *output = bytes;
 return true;
}

// Net construction and mutation are coordinator-serialized in this wave.
// Stable slot addresses therefore may be used across arena pushes here; worker
// rewrites must claim every retained slot before parallel execution is enabled.


fn Net* Net.init(&self)
{
 *self = { };
 self.ports.init();
 self.wires.init();
 self.nodes.init();
 self.interfaces.init();
 self.node_payload_bytes_accounted = true;
 self.storage.init();
 return self;
}

// A whole-Net observer lease owns the four existing arena mutexes in fixed
// node→port→wire→interface order. Lifecycle reads occur under that lease;
// no new per-arena state or cross-arena registry is introduced.
fn bool Net.begin_observation_lease(&self, NetObservationLease* lease)
{
	if (!lease) return false;
	*lease = {};
	if (!self.nodes.begin_observation_lease(&lease.node_owned)) return false;
	if (!self.ports.begin_observation_lease(&lease.port_owned))
	{
		self.end_observation_lease(lease);
		return false;
	}
	if (!self.wires.begin_observation_lease(&lease.wire_owned))
	{
		self.end_observation_lease(lease);
		return false;
	}
	if (!self.interfaces.begin_observation_lease(&lease.interface_owned))
	{
		self.end_observation_lease(lease);
		return false;
	}
	return true;
}

fn void Net.end_observation_lease(&self, NetObservationLease* lease)
{
	if (!lease) return;
	self.interfaces.end_observation_lease(lease.interface_owned);
	self.wires.end_observation_lease(lease.wire_owned);
	self.ports.end_observation_lease(lease.port_owned);
	self.nodes.end_observation_lease(lease.node_owned);
	*lease = {};
}
fn NetLifecycleSnapshot Net.lifecycle_snapshot(&self)
{
	NetObservationLease lease;
	assert(self.begin_observation_lease(&lease),
		"network observation is blocked during staged graph ownership");
	defer self.end_observation_lease(&lease);
	NetLifecycleSnapshot snapshot = {
		.ports = self.ports.lifecycle(),
		.wires = self.wires.lifecycle(),
		.nodes = self.nodes.lifecycle(),
		.interfaces = self.interfaces.lifecycle(),
		.node_payload_bytes = self.node_payload_bytes,
		.node_payload_bytes_accounted = self.node_payload_bytes_accounted,
	};
	usz capacity = 0;
	usz retained = 0;
	usz[] capacities = {
		snapshot.ports.unused_capacity_units,
		snapshot.wires.unused_capacity_units,
		snapshot.nodes.unused_capacity_units,
		snapshot.interfaces.unused_capacity_units,
	};
	usz[] retained_parts = {
		snapshot.ports.retained_bytes,
		snapshot.wires.retained_bytes,
		snapshot.nodes.retained_bytes,
		snapshot.interfaces.retained_bytes,
	};
	foreach (part : capacities)
	{
		assert(capacity <= usz::max - part,
			"net lifecycle unused capacity unit accounting overflow");
		capacity += part;
	}
	foreach (part : retained_parts)
	{
		assert(retained <= usz::max - part,
			"net lifecycle retained byte accounting overflow");
		retained += part;
	}
	snapshot.unused_capacity_units = capacity;
	snapshot.retained_bytes = retained;
	return snapshot;
}

fn void Net.free(&self)
{
 // Net mutation is coordinator-serialized in this wave, so enumerating live
 // generation references is safe while no rewrite can retire a node.
 for (SlotId id = 0; id < self.nodes.next_id; id++)
 {
  if (!self.nodes.contains_id(id)) continue;
  NetRef node_ref = self.nodes.generation_ref(id);
  Node* node = self.nodes.get_ref(node_ref);
  if (node.type == REPLICATOR)
  {
   net_account_node_payload_free(self, node);
   mem::free(node.agent.replicator.auxiliaries);
  }
  else if (is_practical_agent_type(node.type))
  {
   if (!practical_agent_drop(self, node_ref))
   {
    // Bulk storage teardown below remains authoritative for a malformed lease.
    practical_agent_free_allocations(self, node);
   }
  }
 }
 self.ports.free();
 self.wires.free();
 self.nodes.free();
 self.interfaces.free();
 self.storage.free();
 self.node_payload_bytes = 0;
 self.node_payload_bytes_accounted = false;
}

fn NetRef clone_port_value(Net* net, Port source, NetRef node_id) @private
{
 source.node_id = node_id;
 source.wire_id = INVALID_NET_REF;
 NetRef birth = net.ports.push(source);
 net_mutation_touch_port(net, birth);
 return birth;
}

fn NetRef clone_port(Net* net, NetRef source_port_id, NetRef node_id)
{
 return clone_port_value(net, net.ports.get(source_port_id), node_id);
}

// The returned slice is owned by the caller until it is transferred to a node.
fn NetRef[] clone_ports(Net* net, NetRef[] source_port_ids,
 NetRef node_id)
{
 NetRef[] clones = mem::alloc_array(NetRef, source_port_ids.len);
 Node* owner = net.nodes.get_ref(node_id);
 net_account_node_references_allocate(
  net, owner, (usz)source_port_ids.len
 );
 foreach (idx, source_port_id : source_port_ids)
 {
  clones[idx] = clone_port(net, source_port_id, node_id);
 }
 return clones;
}


fn NetRef new_fan(Net* net, Polarity principal_polarity = PARENT)
{
 // Auxiliary identity follows the agent-local counterclockwise order:
 // LEFT is auxiliary 1 and RIGHT is auxiliary 2. Like a handshake, matching
 // two facing fans connects LEFT to LEFT and RIGHT to RIGHT; page positions
 // may appear crossed but never change the port identities.
 //
 //   principal PARENT (abstraction): left/aux1 CHILD,  right/aux2 PARENT
 //   principal CHILD  (application): left/aux1 PARENT, right/aux2 CHILD
 //
 // Do not swap fields when rendering or matching a rotated fan.
 NetRef principal = net.ports.push({
  .node_id = INVALID_NET_REF,
  .wire_id = INVALID_NET_REF,
  .slot = { .type = PRINCIPAL },
  .polarity = principal_polarity
 });
 NetRef left = net.ports.push({
  .node_id = INVALID_NET_REF,
  .wire_id = INVALID_NET_REF,
  .slot = { .type = LEFT },
  // LEFT is auxiliary 1: abstraction body or application result.
  .polarity = opposite_polarity(principal_polarity)
 });
 NetRef right = net.ports.push({
  .node_id = INVALID_NET_REF,
  .wire_id = INVALID_NET_REF,
  .slot = { .type = RIGHT },
  // RIGHT is auxiliary 2: abstraction variable or application argument.
  .polarity = principal_polarity
 });
 NetRef node_id = net.nodes.push({
  .agent = { .fan = {
   .principal = principal,
   .left = left,
   .right = right
  }},
  .type = FAN
 });
 net_mutation_touch_node(net, node_id);
 net_mutation_touch_port(net, principal);
 net_mutation_touch_port(net, left);
 net_mutation_touch_port(net, right);
 net.ports.get_ref(principal).node_id = node_id;
 net.ports.get_ref(left).node_id = node_id;
 net.ports.get_ref(right).node_id = node_id;
 return node_id;
}

fn void net_publish_eraser(Net* net, NetRef reference) @private
{
 DeltaEraserWork* work = net.eraser_work;
 if (!work) return;
 if (reference.id >= (SlotId)work.positions.len)
 {
  // The next quiescent traversal grows its charged scratch and reseeds.
  // Publication itself cannot allocate or fail after a rewrite commits.
  work.rebuild = true;
  return;
 }
 usz position = work.positions[(usz)reference.id];
 if (position)
 {
  work.references[position - 1] = reference;
  return;
 }
 work.references[work.used] = reference;
 work.positions[(usz)reference.id] = ++work.used;
}

fn NetRef new_eraser(Net* net, Polarity principal_polarity = CHILD)
{
 NetRef principal = net.ports.push({
  .node_id = INVALID_NET_REF,
  .wire_id = INVALID_NET_REF,
  .slot = { .type = PRINCIPAL },
  .polarity = principal_polarity
 });
 NetRef node_id = net.nodes.push({
  .agent = { .eraser = { .principal = principal }},
  .type = ERASER
 });
 net_mutation_touch_node(net, node_id);
 net_mutation_touch_port(net, principal);
 net.ports.get_ref(principal).node_id = node_id;
 net_publish_eraser(net, node_id);
 return node_id;
}

fn NetRef new_replicator(Net* net, ulong level, long[] ordered_deltas,
 ReplicatorStatus status, Polarity principal_polarity,
 bool observable = false, ulong origin = 0)
{
 NetRef principal = net.ports.push({
  .node_id = INVALID_NET_REF,
  .wire_id = INVALID_NET_REF,
  .slot = { .type = PRINCIPAL },
  .polarity = principal_polarity
 });
 NetRef[] auxiliaries = mem::alloc_array(NetRef, ordered_deltas.len);
 NetRef node_id = net.nodes.push({
  .agent = { .replicator = {
   .auxiliaries = auxiliaries,
   .principal = principal,
   .delta_level = level,
   .status = status,
   .observable = observable,
   .origin = origin
  }},
  .type = REPLICATOR
 });
 net_account_node_references_allocate(
  net, net.nodes.get_ref(node_id), (usz)ordered_deltas.len
 );
 net_mutation_touch_node(net, node_id);
 net_mutation_touch_port(net, principal);
 net.ports.get_ref(principal).node_id = node_id;
 foreach (idx, delta : ordered_deltas)
 {
  auxiliaries[idx] = net.ports.push({
   .node_id = node_id,
   .wire_id = INVALID_NET_REF,
   .slot = {
    .type = AUXILIARY,
    .properties = {
     .value = {
      .position = (usz)idx,
      .delta_level = delta
     },
     .has_value = true
    }
   },
   .polarity = opposite_polarity(principal_polarity)
  });
  net_mutation_touch_port(net, auxiliaries[idx]);
 }
 return node_id;
}

fn NetRef new_practical_agent(
 Net* net,
 AgentType type,
 usz arity,
 uint semantic_id = 0,
 uint type_id = 0,
 long payload = 0,
 usz descriptor = 0,
 usz source_order = 0
)
{
 assert(is_practical_agent_type(type), "Core interaction agents are not practical agents");
 Polarity principal_polarity = type == NET_DEMAND_AGENT ? CHILD : PARENT;
 NetRef principal = net.ports.push({
  .node_id = INVALID_NET_REF,
  .wire_id = INVALID_NET_REF,
  .slot = { .type = PRINCIPAL },
  .polarity = principal_polarity
 });
 NetRef[] auxiliaries = mem::alloc_array(NetRef, (sz)arity);
 NetRef node_id = net.nodes.push({
  .agent = { .practical = {
   .principal = principal,
   .auxiliaries = auxiliaries,
   .semantic_id = semantic_id,
   .type_id = type_id,
   .payload = payload,
   .descriptor = descriptor,
   .source_order = source_order,
   .text = "",
   .owns_text = false,
   .storage = mitos_storage::INVALID_STORAGE_HANDLE,
   .storage_policy = mitos::CopyPolicy.COPY_TRIVIAL,
   .occurrence_order = 0,
  }},
  .type = type
 });
 net_account_node_references_allocate(
  net, net.nodes.get_ref(node_id), arity
 );
 net_mutation_touch_node(net, node_id);
 net_mutation_touch_port(net, principal);
 net.ports.get_ref(principal).node_id = node_id;
 foreach (index, &auxiliary : auxiliaries)
 {
  *auxiliary = net.ports.push({
   .node_id = node_id,
   .wire_id = INVALID_NET_REF,
   .slot = {
    .type = AUXILIARY,
    .properties = {
     .value = { .position = (usz)index },
     .has_value = true
    }
   },
   .polarity = opposite_polarity(principal_polarity)
  });
  net_mutation_touch_port(net, *auxiliary);
 }
 return node_id;
}


fn NetRef new_interface(Net* net, InterfacePortType type, String name)
{
 assert(type == ROOT || type == FREE_VARIABLE || type == RESOURCE_ROOT,
  "Unknown net interface type");
 assert(type == FREE_VARIABLE ? name.len > 0 : !name.len,
  "Only free-variable interfaces have names");
 NetRef port = net.ports.push({
  .node_id = INVALID_NET_REF,
  .wire_id = INVALID_NET_REF,
  .slot = { .type = AUXILIARY },
  .polarity = type == FREE_VARIABLE ? PARENT : CHILD
 });
 Maybe{String} optional_name;
 if (type == FREE_VARIABLE) optional_name.set(name);
 net_mutation_touch_port(net, port);
 NetRef interface_id = net.interfaces.push({
  .type = type,
  .name = optional_name,
  .port = port
 });
 net_mutation_touch_interface(net, interface_id);
 return interface_id;
}

fn NetRef connect(Net* net, NetRef port_a, NetRef port_b)
{
 assert(port_a != port_b, "A wire must have two distinct endpoints");
 Port* a = net.ports.get_ref(port_a);
 Port* b = net.ports.get_ref(port_b);
 assert(a.polarity != b.polarity,
  "A wire must connect one parent port and one child port");
 assert(!net.wires.contains_ref(a.wire_id), "First port is already connected");
 assert(!net.wires.contains_ref(b.wire_id), "Second port is already connected");
 net_mutation_touch_port(net, port_a);
 net_mutation_touch_port(net, port_b);
 NetRef wire_id = net.wires.push({ .a = port_a, .b = port_b });
 net_mutation_touch_wire(net, wire_id);
 net.ports.get_ref(port_a).wire_id = wire_id;
 net.ports.get_ref(port_b).wire_id = wire_id;
 return wire_id;
}

fn void disconnect(Net* net, NetRef wire_id)
{
 Wire wire = net.wires.get(wire_id);
 net_mutation_touch_wire(net, wire_id);
 net_mutation_touch_port(net, wire.a);
 net_mutation_touch_port(net, wire.b);
 Port* a = net.ports.get_ref(wire.a);
 Port* b = net.ports.get_ref(wire.b);
 assert(a.wire_id == wire_id && b.wire_id == wire_id,
  "Wire endpoint back-references do not agree");
 a.wire_id = INVALID_NET_REF;
 b.wire_id = INVALID_NET_REF;
 net.wires.erase(wire_id);
}

fn NetRef other_endpoint(Net* net, NetRef wire_id, NetRef endpoint_id)
{
 Wire* wire = net.wires.get_ref(wire_id);
 assert(wire.a == endpoint_id || wire.b == endpoint_id,
  "Port is not an endpoint of its wire");
 return wire.a == endpoint_id ? wire.b : wire.a;
}

fn NetRef splice(Net* net, NetRef port_a, NetRef port_b)
{
 Port* a = net.ports.get_ref(port_a);
 Port* b = net.ports.get_ref(port_b);
 NetRef wire_a_id = a.wire_id;
 NetRef wire_b_id = b.wire_id;
 assert(net.wires.contains_ref(wire_a_id), "First splice port is not connected");
 assert(net.wires.contains_ref(wire_b_id), "Second splice port is not connected");

 if (wire_a_id == wire_b_id)
 {
  disconnect(net, wire_a_id);
  return INVALID_NET_REF;
 }

 NetRef external_a = other_endpoint(net, wire_a_id, port_a);
 NetRef external_b = other_endpoint(net, wire_b_id, port_b);
 net_mutation_touch_wire(net, wire_a_id);
 net_mutation_touch_wire(net, wire_b_id);
 net_mutation_touch_port(net, port_a);
 net_mutation_touch_port(net, port_b);
 net_mutation_touch_port(net, external_a);
 net_mutation_touch_port(net, external_b);
 Wire* wire_a = net.wires.get_ref(wire_a_id);
 if (wire_a.a == port_a)
 {
  wire_a.a = external_b;
 }
 else
 {
  wire_a.b = external_b;
 }
 net.ports.get_ref(external_b).wire_id = wire_a_id;
 net.ports.get_ref(port_a).wire_id = INVALID_NET_REF;
 net.ports.get_ref(port_b).wire_id = INVALID_NET_REF;
 net.ports.get_ref(external_a).wire_id = wire_a_id;
 net.wires.erase(wire_b_id);
 return wire_a_id;
}

fn bool destroy_node_record(Net* net, NetRef node_id)
{
 Node* node = net.nodes.get_ref(node_id);
 if (node.type == REPLICATOR)
 {
  net_mutation_touch_node(net, node_id);
  net_account_node_payload_free(net, node);
  mem::free(node.agent.replicator.auxiliaries);
 }
 else if (is_practical_agent_type(node.type)
  && !practical_agent_drop(net, node_id))
 {
  return false;
 }
 net_mutation_touch_node(net, node_id);
 net.nodes.erase(node_id);
 return true;
}
fn void destroy_port(Net* net, NetRef port_id) @private
{
 Port* port = net.ports.get_ref(port_id);
 if (net.wires.contains_ref(port.wire_id))
 {
  Wire* wire = net.wires.get_ref(port.wire_id);
  assert(wire.a == port_id || wire.b == port_id,
   "Port wire back-reference does not agree");
  disconnect(net, port.wire_id);
 }
 net_mutation_touch_port(net, port_id);
 net.ports.erase(port_id);
}

fn bool destroy_node_with_claim(
	Net* net, NetRef node_id, bool claimed
)
{
	if (!net) return false;
	stable_slot_arena::SlotState{Node} state = net.nodes.state_of(node_id);
	if (state == SLOT_STATE_CLAIMED && !claimed) return false;
	if (state != SLOT_STATE_LIVE && !(claimed && state == SLOT_STATE_CLAIMED)) return false;
 Node* stored = net.nodes.get_ref(node_id);
 if (is_practical_agent_type(stored.type)
  && stored.agent.practical.storage != mitos_storage::INVALID_STORAGE_HANDLE)
 {
  if (!practical_agent_release_storage(net, node_id, &stored.agent.practical)) return false;
 }
	Node node = *stored;
	switch (node.type)
	{
	case FAN:
		destroy_port(net, node.agent.fan.principal);
		destroy_port(net, node.agent.fan.left);
		destroy_port(net, node.agent.fan.right);
	case ERASER:
		destroy_port(net, node.agent.eraser.principal);
	case REPLICATOR:
		destroy_port(net, node.agent.replicator.principal);
		foreach (auxiliary : node.agent.replicator.auxiliaries)
		{ destroy_port(net, auxiliary); }
		net_account_node_payload_free(net, &node);
		mem::free(node.agent.replicator.auxiliaries);
	default:
		if (!is_practical_agent_type(node.type)) return false;
		destroy_port(net, node.agent.practical.principal);
		foreach (auxiliary : node.agent.practical.auxiliaries)
		{ destroy_port(net, auxiliary); }
		if (!practical_agent_drop(net, node_id)) return false;
	}
 net_mutation_touch_node(net, node_id);
 if (claimed && !net.nodes.retire_claimed(node_id)) return false;
 return net.nodes.erase(node_id);
}

fn bool destroy_node(Net* net, NetRef node_id)
{
	return destroy_node_with_claim(net, node_id, false);
}


fn bool node_references_port(Node* node, NetRef port_ref) @private
{
 switch (node.type)
 {
 case ERASER:
  return node.agent.eraser.principal == port_ref;
 case FAN:
  return node.agent.fan.principal == port_ref
   || node.agent.fan.left == port_ref
   || node.agent.fan.right == port_ref;
 case REPLICATOR:
  if (node.agent.replicator.principal == port_ref) return true;
  foreach (auxiliary : node.agent.replicator.auxiliaries)
  {
   if (auxiliary == port_ref) return true;
  }
  return false;
 default:
  if (!is_practical_agent_type(node.type)) return false;
  if (node.agent.practical.principal == port_ref) return true;
  foreach (auxiliary : node.agent.practical.auxiliaries)
  {
   if (auxiliary == port_ref) return true;
  }
  return false;
 }
}

fn bool is_active(Net* net, NetRef wire_id)
{
 if (!net.wires.contains_ref(wire_id)) return false;
 Wire* wire = net.wires.get_ref(wire_id);
 if (wire.a == wire.b
  || !net.ports.contains_ref(wire.a)
  || !net.ports.contains_ref(wire.b)) return false;
 Port* a = net.ports.get_ref(wire.a);
 Port* b = net.ports.get_ref(wire.b);
 if (a.wire_id != wire_id || b.wire_id != wire_id
  || a.slot.type != PRINCIPAL || b.slot.type != PRINCIPAL
  || !net.nodes.contains_ref(a.node_id)
  || !net.nodes.contains_ref(b.node_id)) return false;
 return node_references_port(net.nodes.get_ref(a.node_id), wire.a)
  && node_references_port(net.nodes.get_ref(b.node_id), wire.b);
}
