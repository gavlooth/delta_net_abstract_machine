module delta_net_abstract_machine::mitos_mir;

// Native code is an owned kernel bank, not an alternative language runtime.
// Keep this ABI independent of source operation and host-value representations.
enum NetNativeOpcode : uint
{
 ADD, SUBTRACT, MULTIPLY, DIVIDE, REMAINDER, EQUAL,
 LESS, LESS_EQUAL, GREATER, GREATER_EQUAL,
}

enum NetNativeStatus : uint
{
 OK, DIVISION_ZERO, DIVISION_OVERFLOW, REMAINDER_ZERO, UNAVAILABLE,
}

extern fn void* mitos_net_native_create(uint opcode_mask);
extern fn void mitos_net_native_destroy(void* code);
extern fn NetNativeStatus mitos_net_native_apply(void* code, NetNativeOpcode opcode,
 long lhs, long rhs, long* result);

$assert long::size == 8;
$assert NetNativeOpcode::size == 4;
$assert NetNativeStatus::size == 4;
