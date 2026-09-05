#ifndef MITOS_MIR_BRIDGE_H
#define MITOS_MIR_BRIDGE_H

#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

/* Scalar instructions selected from validated executable-net descriptors. No
   source program, host-value interpreter, callback registry, or result formatter
   crosses this ABI. Generated code has two I64 inputs and one I64 output. */
enum MitosNetNativeOpcode {
    MITOS_NET_ADD, MITOS_NET_SUBTRACT, MITOS_NET_MULTIPLY,
    MITOS_NET_DIVIDE, MITOS_NET_REMAINDER, MITOS_NET_EQUAL,
    MITOS_NET_LESS, MITOS_NET_LESS_EQUAL, MITOS_NET_GREATER,
    MITOS_NET_GREATER_EQUAL, MITOS_NET_OPCODE_COUNT
};
enum MitosNetNativeStatus {
    MITOS_NET_NATIVE_OK, MITOS_NET_NATIVE_DIVISION_ZERO,
    MITOS_NET_NATIVE_DIVISION_OVERFLOW, MITOS_NET_NATIVE_REMAINDER_ZERO,
    MITOS_NET_NATIVE_UNAVAILABLE
};

typedef struct MitosNetNativeCode MitosNetNativeCode;

/* Creation emits only selected kernels. A null result declines optimization
   before graph execution. The owner must join all users before destruction. */
MitosNetNativeCode *mitos_net_native_create(uint32_t opcode_mask);
void mitos_net_native_destroy(MitosNetNativeCode *code);
uint32_t mitos_net_native_apply(const MitosNetNativeCode *code, uint32_t opcode,
                                int64_t lhs, int64_t rhs, int64_t *result);

#ifdef __cplusplus
}
#endif
#endif
