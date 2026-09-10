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
// GP-E01 practical rule family classification. Every practical agent type
// and operation kind maps to exactly one family; each family is eligible
// for the owned plan, explicitly ordered under the coordinator, or awaiting
// a named prerequisite (GP-G05 cells, GP-G06 FFI, GP-I Vulkan). No
// arithmetic slice is presented as full practical coverage: fixed-shape
// arithmetic is one family among seven.
enum DeltaPracticalFamily
{
	PRACTICAL_FIXED_ARITHMETIC,
	PRACTICAL_NOMINAL_DISPATCH,
	PRACTICAL_GENERIC_SELECTION,
	PRACTICAL_SPREAD_LIFT_GATHER,
	PRACTICAL_HANDLER_STATE,
	PRACTICAL_AFFINE_CELL,
	PRACTICAL_OPAQUE_NATIVE,
}

enum DeltaPracticalEligibility
{
	ELIGIBLE_OWNED_PLAN,
	ELIGIBLE_ORDERED_COORDINATOR,
	ELIGIBLE_AWAITS_PREREQUISITE,
}

struct DeltaPracticalFamilyProperties
{
	DeltaPracticalFamily family;
	DeltaPracticalEligibility eligibility;
	bool pure;
	bool needs_callee_template;
	bool needs_heap_payload;
	bool needs_host_coordination;
	usz max_nodes;
	usz max_ports;
	usz max_wires;
	usz max_payload_bytes;
}

// GP-E01 classifier. type is the node AgentType; operation_kind is the
// operation's DeltaNetOperationKind (same module, no import cycle) and is
// ignored unless type == NET_OPERATION_AGENT. has_host_effect marks a
// stateful or host-effectful operation (op.stateful or op.effect != 0) and
// forces PRACTICAL_OPAQUE_NATIVE. Non-practical core types (FAN,
// REPLICATOR, ERASER) are not practical rules and classify as
// PRACTICAL_OPAQUE_NATIVE (unknown/opaque); callers must only feed
// is_practical_agent_type types for coverage.
fn DeltaPracticalFamily delta_practical_classify(AgentType type, DeltaNetOperationKind operation_kind, bool has_host_effect)
{
	if (has_host_effect) return PRACTICAL_OPAQUE_NATIVE;
	if (type == NET_OPERATION_AGENT)
	{
		switch (operation_kind)
		{
		case NET_CALL: return PRACTICAL_NOMINAL_DISPATCH;
		case NET_GENERIC_CALL: return PRACTICAL_NOMINAL_DISPATCH;
		case NET_INVOKE: return PRACTICAL_NOMINAL_DISPATCH;
		case NET_PRIMITIVE: return PRACTICAL_FIXED_ARITHMETIC;
		case NET_CONSTRUCT: return PRACTICAL_GENERIC_SELECTION;
		case NET_MATCH: return PRACTICAL_GENERIC_SELECTION;
		case NET_TYPE_VALUE: return PRACTICAL_GENERIC_SELECTION;
		case NET_TYPE_OF: return PRACTICAL_GENERIC_SELECTION;
		case NET_ASSERT_TYPE: return PRACTICAL_GENERIC_SELECTION;
		case NET_ARRAY_LENGTH: return PRACTICAL_GENERIC_SELECTION;
		case NET_ARRAY_AT: return PRACTICAL_GENERIC_SELECTION;
		case NET_RETURN: return PRACTICAL_GENERIC_SELECTION;
		case NET_SPREAD: return PRACTICAL_SPREAD_LIFT_GATHER;
		case NET_GATHER: return PRACTICAL_SPREAD_LIFT_GATHER;
		case NET_ARRAY_OF: return PRACTICAL_SPREAD_LIFT_GATHER;
		case NET_FOR_EACH: return PRACTICAL_SPREAD_LIFT_GATHER;
		case NET_FOR_EACH_NEXT: return PRACTICAL_SPREAD_LIFT_GATHER;
		case NET_JOIN: return PRACTICAL_SPREAD_LIFT_GATHER;
		case NET_JOIN_WAIT: return PRACTICAL_SPREAD_LIFT_GATHER;
		case NET_AUTO_JOIN: return PRACTICAL_SPREAD_LIFT_GATHER;
		case NET_HANDLE: return PRACTICAL_HANDLER_STATE;
		case NET_HANDLER_RETURN: return PRACTICAL_HANDLER_STATE;
		case NET_PERFORM: return PRACTICAL_HANDLER_STATE;
		case NET_RESUME: return PRACTICAL_HANDLER_STATE;
		case NET_ABORT: return PRACTICAL_HANDLER_STATE;
		default: return PRACTICAL_OPAQUE_NATIVE;
		}
	}
	switch (type)
	{
	case I64_AGENT: return PRACTICAL_FIXED_ARITHMETIC;
	case CONSTRUCTOR_AGENT: return PRACTICAL_GENERIC_SELECTION;
	case TYPE_VALUE_AGENT: return PRACTICAL_GENERIC_SELECTION;
	case STRING_AGENT: return PRACTICAL_GENERIC_SELECTION;
	case ARRAY_AGENT: return PRACTICAL_SPREAD_LIFT_GATHER;
	case NET_FUNCTION_AGENT: return PRACTICAL_NOMINAL_DISPATCH;
	case NET_HANDLER_SCOPE_AGENT: return PRACTICAL_HANDLER_STATE;
	case NET_RESUMPTION_AGENT: return PRACTICAL_HANDLER_STATE;
	case NET_BRANCH_AGENT: return PRACTICAL_GENERIC_SELECTION;
	case NET_CELL_AGENT: return PRACTICAL_AFFINE_CELL;
	case NET_ITERATION_CURSOR_AGENT: return PRACTICAL_SPREAD_LIFT_GATHER;
	case NET_DEMAND_AGENT: return PRACTICAL_GENERIC_SELECTION;
	default: return PRACTICAL_OPAQUE_NATIVE;
	}
}

// GP-E01 family property table. Bounds mirror the leaf staging budgets:
// fixed-shape arithmetic stages nothing; dispatch stages callee template
// instantiations; spread/gather scale with DELTA_NET_MAX_ALTERNATIVES-class
// fan-out and stay bounded by explicit maxima.
fn DeltaPracticalFamilyProperties delta_practical_family_properties(DeltaPracticalFamily family)
{
	switch (family)
	{
	case PRACTICAL_FIXED_ARITHMETIC:
		return {
			.family = family,
			.eligibility = ELIGIBLE_OWNED_PLAN,
			.pure = true,
			.needs_callee_template = false,
			.needs_heap_payload = false,
			.needs_host_coordination = false,
			.max_nodes = 4,
			.max_ports = 7,
			.max_wires = 1,
			.max_payload_bytes = 15 * (usz)NetRef::size,
		};
	case PRACTICAL_NOMINAL_DISPATCH:
		return {
			.family = family,
			.eligibility = ELIGIBLE_ORDERED_COORDINATOR,
			.pure = false,
			.needs_callee_template = true,
			.needs_heap_payload = false,
			.needs_host_coordination = false,
			.max_nodes = 64,
			.max_ports = 256,
			.max_wires = 256,
			.max_payload_bytes = 64 * 8 * (usz)NetRef::size,
		};
	case PRACTICAL_GENERIC_SELECTION:
		return {
			.family = family,
			.eligibility = ELIGIBLE_OWNED_PLAN,
			.pure = true,
			.needs_callee_template = false,
			.needs_heap_payload = false,
			.needs_host_coordination = false,
			.max_nodes = 16,
			.max_ports = 64,
			.max_wires = 16,
			.max_payload_bytes = 16 * 2 * (usz)NetRef::size,
		};
	case PRACTICAL_SPREAD_LIFT_GATHER:
		return {
			.family = family,
			.eligibility = ELIGIBLE_ORDERED_COORDINATOR,
			.pure = false,
			.needs_callee_template = false,
			.needs_heap_payload = true,
			.needs_host_coordination = false,
			.max_nodes = 256,
			.max_ports = 1024,
			.max_wires = 1024,
			.max_payload_bytes = 1024 * 2 * (usz)NetRef::size,
		};
	case PRACTICAL_HANDLER_STATE:
		return {
			.family = family,
			.eligibility = ELIGIBLE_ORDERED_COORDINATOR,
			.pure = false,
			.needs_callee_template = false,
			.needs_heap_payload = true,
			.needs_host_coordination = true,
			.max_nodes = 64,
			.max_ports = 256,
			.max_wires = 64,
			.max_payload_bytes = 64 * 8 * (usz)NetRef::size,
		};
	case PRACTICAL_AFFINE_CELL:
		return {
			.family = family,
			.eligibility = ELIGIBLE_AWAITS_PREREQUISITE,
			.pure = false,
			.needs_callee_template = false,
			.needs_heap_payload = true,
			.needs_host_coordination = true,
			.max_nodes = 8,
			.max_ports = 32,
			.max_wires = 8,
			.max_payload_bytes = 8 * 8 * (usz)NetRef::size,
		};
	case PRACTICAL_OPAQUE_NATIVE:
		return {
			.family = family,
			.eligibility = ELIGIBLE_AWAITS_PREREQUISITE,
			.pure = false,
			.needs_callee_template = false,
			.needs_heap_payload = true,
			.needs_host_coordination = true,
			.max_nodes = 64,
			.max_ports = 256,
			.max_wires = 256,
			.max_payload_bytes = 64 * 8 * (usz)NetRef::size,
		};
	}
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
