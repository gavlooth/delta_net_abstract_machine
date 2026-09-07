#ifndef MITOS_VULKAN_LAYOUT_H
#define MITOS_VULKAN_LAYOUT_H
/* ABI 4: little-endian uint32 words, std430 scalar array, no host pointers.
 * Slot indices never recycle within a device lease. Original 64-bit generations
 * survive export; append-only new slots start at generation 1. A quiescent import
 * maps appended indices to fresh host SlotRefs before publishing any endpoint.
 * Offsets and capacities are words/records respectively, never bytes.
 */
#define MV_MAGIC 0x4d564e31u
#define MV_VERSION 4u
#define MV_NONE 0xffffffffu
#define MV_HEADER 80u
#define MV_NODE_WORDS 32u
#define MV_PORT_WORDS 16u
#define MV_WIRE_WORDS 8u
#define MV_ROOT_WORDS 4u
#define MV_QUEUE_WORDS 4u
#define H_MAGIC 0u
#define H_VERSION 1u
#define H_WORDS 2u
#define H_STATE 3u
#define H_NODES 4u
#define H_NCAP 5u
#define H_NOFF 6u
#define H_PORTS 7u
#define H_PCAP 8u
#define H_POFF 9u
#define H_WIRES 10u
#define H_WCAP 11u
#define H_WOFF 12u
#define H_LINKS 13u
#define H_LCAP 14u
#define H_LOFF 15u
#define H_ROOTS 16u
#define H_ROFF 17u
#define H_QCAP 18u
#define H_QOFF 19u
#define H_QUEUED 20u
#define H_INFLIGHT 21u
#define H_DEFERRED 22u
#define H_COMPLETED 23u
#define H_FAILED 24u
#define H_HOST_COUNT 25u
#define H_HOST_OFF 26u
#define H_HOST_CAP 27u
#define H_STEPS 28u
#define H_BETA 29u
#define H_FAN_REPLICATION 30u
#define H_REP_ANNIHILATION 31u
#define H_REP_COMMUTATION 32u
#define H_META_WORDS 40u
#define H_META_OFF 41u
#define H_OP_COUNT 42u
#define H_SIG_COUNT 43u
#define H_RETURN 44u
#define H_PRACTICAL 45u
#define H_ROOT_INDEX 46u
#define H_ASSERT 47u
#define H_CONTINUATION 48u
#define H_MERGE 49u
#define H_TYPE_COUNT 54u
#define H_TYPE_OFF 55u
#define H_TEMPLATE_COUNT 56u
#define H_TEMPLATE_OFF 57u
#define H_DECAY 50u
#define H_ERROR_NODE 51u
#define H_NEXT_ORIGIN 52u
#define H_UNARY_OFF 58u
#define H_UNARY_COUNT 59u
#define H_TYPE_FLAGS 60u
#define H_RULE_ERROR 61u
#define H_FRONTIER_COUNT 63u
#define H_PARALLEL_STEPS 64u
#define H_PARALLEL_ROUNDS 65u
#define H_PEAK_CLAIMS 66u
#define H_ACTIVE_REWRITES 67u
#define H_PEAK_REWRITES 68u
#define H_CLAIM_CONFLICTS 69u
#define H_FRONTIER_COMMITTED 70u
/* Rule error 9 carries TypeIds for host-only diagnostic formatting. */
#define H_ERROR_ACTUAL 71u
#define H_ERROR_EXPECTED 72u
#define H_ERROR_DETAIL_A 73u
#define H_ERROR_DETAIL_B 75u
#define H_SHADER_DISPATCHES 74u
#define H_ROOT_CAP 76u
#define H_ORDERED_COMMITS 77u
#define H_TYPE_EXT 79u
#define MV_HOST_PENDING_PURE 5u
#define MV_HOST_PENDING_ORDERED 6u
#define MV_OP_WORDS 16u
#define MV_SIG_WORDS 8u
/* Practical node extension: type_id, descriptor, payload64, semantic span,
 * occurrence, closure identity64, immutable String offset/byte length, then
 * reserved zero words. Metadata starts with op_count fixed op records and
 * sig_count fixed signatures. All variable metadata offsets are relative to
 * the metadata base, including String bytes packed little endian into words.
 * Op: kind, arity, internal, resolved target/opcode, type, span, origin64,
 * constructor field-type offset/count, generic candidate offset/count,
 * match clause offset/count, reserved[2].
 * Signature: internal, arity, lexical captures, type-variable count,
 * exact result TypeId (Any for symbolic patterns), parameter offset, call
 * operation, explicitly-pure flag. Symbolic patterns and captured-variable
 * ordinals live in H_TYPE_EXT. Unknown/effectful signatures are never prepared
 * ahead of the first demanded redex.
 * Parameter offsets are relative to metadata, not live port-link storage. */
/* Generic candidates are signature/template-index pairs. Match clauses hold
 * constructor ID, field arity, runtime TypeId, Bool literal payload.
 * Template table entries point at immutable compact graph headers (or NONE).
 * These graphs have local slot indices and one ROOT, never machine pointers.
 * Unary types are immutable constructor/argument/result triples for original
 * TypeIds. H_TYPE_EXT adds bounded indexed descriptors, argument storage and
 * patterns; device interning appends without modifying original records.
 * Type flags identify concrete nullary element types. The immutable subtype
 * matrix covers original TypeIds; appended instances use nominal traversal and
 * invariant argument comparison, preserving all original TypeId relationships.
 * NEXT_ORIGIN is a checked 64-bit identity allocator committed with rewrites.
 */
#define MV_I64 7u
#define MV_CONSTRUCTOR 8u
#define MV_TYPE 11u
#define MV_STRING 17u
#define MV_ARRAY 19u
#define MV_OPERATION 40u
#define MV_DEMAND 41u
#define MV_FUNCTION 42u
#define MV_HANDLER 43u
#define MV_RESUMPTION 44u
#define MV_BRANCH 45u
#define MV_CELL 46u
#define MV_CURSOR 47u
#define H_ERASER_ERASER 33u
#define H_FAN_ERASURE 34u
#define H_REP_ERASURE 35u
#define H_DISPATCHES 36u
#define H_CLAIM 37u
#define H_CANCEL 38u
#define H_ERROR 39u
#define MV_READY 0u
#define MV_QUIESCENT 1u
#define MV_YIELDED 2u
#define MV_BOUNDARY 3u
#define MV_FAILED 4u
#define MV_CANCELLED 5u
#define MV_QUEUE_QUEUED 1u
#define MV_QUEUE_INFLIGHT 2u
#define MV_QUEUE_COMPLETED 3u
#define MV_QUEUE_DEFERRED 4u
#define MV_QUEUE_FAILED 5u
#define MV_ERROR_CAPACITY 1u
#define MV_ERROR_LEVEL 2u
#define MV_ERROR_RULE 3u
#define MV_ERROR_UNSUPPORTED 4u
/* Node: gen64, live, claim, kind, principal, aux offset/count, level64,
 * status, observable, origin64, rotated, reserved. Kinds match core AgentType.
 * Port: gen64, live, claim, owner, wire, slot, polarity, position64,
 * signed delta-level64, has-properties, reserved[3]. Wire: gen64, live,
 * claim, endpoints[2], reserved[2]. Root: port, kind, reserved[2].
 * Queue: wire, generation64, lifecycle. Boundary: node, generation64, reason.
 * Links are stable auxiliary port indices in named/source order.
 * Parallel frontiers claim consumed nodes and every touched wire/endpoint;
 * distinct ports of an immutable boundary owner do not conflict by ownership.
 * Device phase barriers provide claim/commit/retirement quiescence; persistent
 * scheduling confines every phase participant to the same workgroup. */
#endif
