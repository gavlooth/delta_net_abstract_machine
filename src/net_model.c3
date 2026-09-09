module delta_net_abstract_machine;
import std::collections::maybe;
import delta_net_abstract_machine::stable_slot_arena;
import delta_net_abstract_machine::mitos;
import delta_net_abstract_machine::mitos_storage;
alias NetRef = SlotRef;
const NetRef INVALID_NET_REF = { .id = stable_slot_arena::INVALID_SLOT_ID, .generation = 0 };
enum ReplicatorStatus
{
 UNPAIRED,
 UNKNOWN,
}


enum Polarity
{
 PARENT,
 CHILD,
}

fn Polarity opposite_polarity(Polarity polarity) @private
{
 return polarity == PARENT ? CHILD : PARENT;
}



// An InterfacePort is an exposed net boundary, not an active agent.
// ROOT is the result boundary; FREE_VARIABLE preserves a free name.
// RESOURCE_ROOT is a runtime-only owned boundary, never an executable result.
enum InterfacePortType
{
 ROOT,
 FREE_VARIABLE,
 RESOURCE_ROOT,
}

struct InterfacePort
{
 InterfacePortType type;
 Maybe{String} name;
 NetRef port;
}


enum PortType : uint
{
 PRINCIPAL,
 LEFT,
 RIGHT,
 AUXILIARY
}


constdef AgentType : uint
{
 REPLICATOR = 0,
 FAN = 1,
 ERASER = 2,
 I64_AGENT = 7,
 CONSTRUCTOR_AGENT = 8,
 TYPE_VALUE_AGENT = 11,
 STRING_AGENT = 17,
 ARRAY_AGENT = 19,
 NET_OPERATION_AGENT = 40,
 NET_DEMAND_AGENT = 41,
 NET_FUNCTION_AGENT = 42,
 NET_HANDLER_SCOPE_AGENT = 43,
 NET_RESUMPTION_AGENT = 44,
 NET_BRANCH_AGENT = 45,
 NET_CELL_AGENT = 46,
 NET_ITERATION_CURSOR_AGENT = 47,
}

fn bool is_practical_agent_type(AgentType type)
{
 switch (type)
 {
  case I64_AGENT:
  case CONSTRUCTOR_AGENT:
  case TYPE_VALUE_AGENT:
  case STRING_AGENT:
  case ARRAY_AGENT:
  case NET_OPERATION_AGENT:
  case NET_DEMAND_AGENT:
  case NET_FUNCTION_AGENT:
  case NET_HANDLER_SCOPE_AGENT:
  case NET_RESUMPTION_AGENT:
  case NET_BRANCH_AGENT:
  case NET_CELL_AGENT:
  case NET_ITERATION_CURSOR_AGENT:
   return true;
  default:
   return false;
 }
}

fn bool agent_type_supports_storage(AgentType type)
{
 return type == STRING_AGENT || type == ARRAY_AGENT;
}

// Canonical nets produced by the lambda-term translation guarantee that
// equal-level replicators are equal. Enable this for defensive validation of
// arbitrary/proper nets as well.
const bool VALIDATE_REPLICATOR_EQUALITY = false;

struct AuxiliaryPortMetadata
{
 usz position;
 long delta_level;
}

struct PortSlot
{
 PortType type;
 Maybe{AuxiliaryPortMetadata} properties;
}

struct Port
{
 NetRef node_id;
 NetRef wire_id;
 PortSlot slot;
 Polarity polarity;
}

struct Wire
{
 NetRef a;
 NetRef b;
}

// A fan has two *named auxiliary identities*, not two global positions.
//
// `left` is auxiliary 1 (also called `first`) and `right` is auxiliary 2
// (also called `second`). These names stay attached to the agent when a
// diagram mirrors it. Consequently a fan--fan annihilation always pairs
// left with left and right with right. In a facing diagram those same-index
// wires can look crossed; that is a drawing consequence, never a reason to
// exchange the stored fields.
//
// Semantic names are only local views of these identities:
//   parent-principal fan: left = abstraction body, right = bound variable
//   child-principal fan:  left = application result, right = argument
// Do not encode the semantic roles as different fields: the generic graph
// rewrite operates on the stable auxiliary identities below.
struct Fan
{
 NetRef principal;
 NetRef left;
 NetRef right;
 bool phase_two_rotated;
}

struct Eraser
{
 NetRef principal;
}

struct Replicator
{
 NetRef[] auxiliaries;
 NetRef principal;
 ulong delta_level;
 ReplicatorStatus status;
 bool observable;
 ulong origin;
}

// Practical agents carry graph-owned values and operation metadata. semantic_id
// is the source span identity; it never points to an expression evaluator.
struct PracticalAgent
{
 NetRef principal;
 NetRef[] auxiliaries;
 uint semantic_id;
 uint type_id;
 long payload;
 String text;
 bool owns_text;
 mitos_storage::StorageHandle storage;
 mitos::CopyPolicy storage_policy;
 usz storage_count;
 usz storage_stride;
 usz occurrence_order;
 usz descriptor;
 usz source_order;
 ulong effect_epoch;
}

union Agent
{
 Fan fan;
 Eraser eraser;
 Replicator replicator;
 PracticalAgent practical;
}

struct Node
{
 Agent agent;
 AgentType type;
 usz accounted_payload_bytes;
}

// Borrowed reducer scratch. One dense entry per node slot bounds stale work
// even when a slot is retired and reused repeatedly before the next drain.
struct DeltaEraserWork
{
 NetRef[] references;
 usz[] positions;
 usz used;
 bool rebuild;
}

struct Net
{
 StableSlotArena{Port} ports;
 StableSlotArena{Wire} wires;
 StableSlotArena{Node} nodes;
 StableSlotArena{InterfacePort} interfaces;
 // Heap payloads embedded in live nodes; arena pages are accounted separately.
 usz node_payload_bytes;
 bool node_payload_bytes_accounted;
 DeltaEraserWork* eraser_work;
 // GP-D02 borrowed sidecar. Set only while a producer batch is active
 // (journal begin/finish manage the borrow); Net never owns or frees it.
 DeltaMutationJournal* mutations;
 mitos_storage::StorageRuntime storage;
}

// A whole-Net observer lease holds the existing arena mutexes in the same
// fixed order as the coordinator. It adds no per-arena state.
struct NetObservationLease
{
	bool node_owned;
	bool port_owned;
	bool wire_owned;
	bool interface_owned;
}

// Stable-boundary accounting view for GP-C01. Each arena snapshot is taken
// under its own existing mutex; this API is coordinator-facing and must be
// called at a quiescent boundary, so no mutation may occur between component
// observations. `payload_bytes` is the separately tracked live node payload;
// retained page bytes never masquerade as payload or RSS.
struct NetLifecycleSnapshot
{
	StableSlotLifecycle{Port} ports;
	StableSlotLifecycle{Wire} wires;
	StableSlotLifecycle{Node} nodes;
	StableSlotLifecycle{InterfacePort} interfaces;
	usz node_payload_bytes;
	bool node_payload_bytes_accounted;
	usz unused_capacity_units;
	usz retained_bytes;
}
