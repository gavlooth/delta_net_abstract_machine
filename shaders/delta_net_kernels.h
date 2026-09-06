#ifndef MITOS_DELTA_NET_KERNELS_H
#define MITOS_DELTA_NET_KERNELS_H
/* Private persistent-scheduler descriptor, never imported into the graph ABI. */
/* Bump when the private descriptor layout changes. The entry-point name
 * rejects mismatched modules before the host binds a differently sized buffer. */
#define MV_SCHEDULER_VERSION 1u
#define MV_SCRATCH_WORDS (S_CLAIM_WORDS+MV_CLAIM_WORD_CAPACITY)
#define S_MODE 0u
#define S_USED 1u
#define S_ROOT 2u
#define S_BOUNDARY 3u
#define S_INCOMING 4u
#define S_NODE 5u
#define S_ACTION 6u
#define S_HOST_COUNT 7u
#define S_ERASER_CURSOR 8u
#define S_PREPARATIONS 9u
#define S_STOP 10u
/* Even traversal epochs; bit zero marks validated rooted JOIN_WAIT collectors.
 * Zero scratch starts a new lease and forces imported traversal marks clear. */
#define S_EPOCH 11u
#define S_ERASER_VALID 12u
#define S_ERASER_COUNT 13u
#define S_CLAIM_COUNT 14u
#define S_ERASER_SCANNED 15u
#define S_HOST_RECORDS 528u
#define S_HOST_CAP 64u
#define S_PENDING 16u
#define S_IDLE 0u
/* Practical workspaces are used only by lane zero of the persistent scheduler.
 * They never alias the suspended scheduler frontier or pending host records.
 * LEAF holds gather's five 512-word arrays, lift shares, call type values, or
 * a resumption chain: these leaf rules never call one another.
 * BINDINGS survives runtime-type discovery, unification and resolution.
 * COORDS holds a leaf's common coordinates; BRANCH_COORDS holds lift's trial
 * coordinates or equality's two coordinate sets, nested under data's COORDS.
 * TRAVERSAL is reused by non-nesting readiness, affine/element walks, equality,
 * unification, resolution and forced pattern equality. CONTAINMENT has its own
 * stack because it calls forced equality while its pending pairs remain live.
 * UNARY cannot alias bindings, resolved values, or a leaf's retained workspace.
 * Helpers borrow views; every stack/coordinate prefix is initialized by its
 * owner before reading it, so early returns need no reset or scratch clearing. */
#define P_LEAF 784u
#define P_BINDINGS 3344u
#define P_COORDS 3600u
#define P_BRANCH_COORDS 3792u
#define P_TRAVERSAL 4176u
#define P_CONTAINMENT 5200u
#define P_UNARY 6224u
/* Bounded indices accelerate bookkeeping, not graph semantics. Saturation
 * uses the complete device scan; no graph capability depends on these caps. */
#define S_ERASER_NODES (P_UNARY+1u)
#define MV_ERASER_CAPACITY 512u
#define S_CLAIM_WORDS (S_ERASER_NODES+MV_ERASER_CAPACITY)
#define MV_CLAIM_WORD_CAPACITY 8192u
/* Cache only the ABI-1 prefix in shared memory. The touched-claim log stays
 * descriptor-backed; include the shader's two batch-control uints in the cap. */
#define MV_SCHEDULER_SHARED_BYTES ((S_CLAIM_WORDS+2u)*4u)
#define MV_SCHEDULER_CYCLES 64u
#define S_SCAN 1u
#define S_MERGE 2u
#define S_PAIR 3u
#define S_LEAF 4u
#define S_RESULT 5u
#endif
