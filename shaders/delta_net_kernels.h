#ifndef MITOS_DELTA_NET_KERNELS_H
#define MITOS_DELTA_NET_KERNELS_H
/* Entry names and numeric IDs are shared by the builder, bridge and shader.
 * Scratch is a private descriptor: never imported into the public graph ABI. */
#define MV_KERNEL_PREPARE 0
#define MV_KERNEL_CLAIM 1
#define MV_KERNEL_SELECT 2
#define MV_KERNEL_PARALLEL 3
#define MV_KERNEL_RETIRE 4
#define MV_KERNEL_SCAN 5
#define MV_KERNEL_MERGE 6
#define MV_KERNEL_PAIR 7
#define MV_KERNEL_FINISH 8
#define MV_KERNEL_VALUE 9
#define MV_KERNEL_OPERATION 10
#define MV_KERNEL_UNSUPPORTED 35
#define MV_KERNEL_COUNT 36
#define S_DISPATCH 6225u
#define MV_SCRATCH_WORDS (S_DISPATCH+MV_KERNEL_COUNT*3u)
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
#define S_HOST_RECORDS 528u
#define S_HOST_CAP 64u
#define S_PENDING 16u
#define S_IDLE 0u
/* Practical workspaces are used only by invocation zero of serial kernels.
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
#define S_SCAN 1u
#define S_MERGE 2u
#define S_PAIR 3u
#define S_LEAF 4u
#define S_RESULT 5u
#endif
