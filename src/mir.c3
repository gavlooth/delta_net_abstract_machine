module mito;

// The compiler behind src/jit.c3: MIR (lib/mir), reached through csource/mir_bridge.c.

extern fn void* delta_rule_compiler_create();
extern fn void delta_rule_compiler_destroy(void* compiler);
extern fn ZString delta_rule_compiler_message(void* compiler);

// `text` is one MIR module defining the functions `first` and `second`. Returns
// 1 and their addresses, or 0 after an error; the compiler then accepts no more text.
extern fn int delta_rule_compiler_add(void* compiler, ZString text, ZString first, ZString second,
	void** first_code, void** second_code);
