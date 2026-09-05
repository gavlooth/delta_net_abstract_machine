#include "mitos_mir_bridge.h"
#include <stdarg.h>
#include "mir-gen.h"
#include <setjmp.h>
#include <stdio.h>
#include <stdlib.h>

/* MIR owns executable memory. Calls use only generated arithmetic/branches;
   there are deliberately no host arithmetic helpers or MIR interpreter paths. */
typedef int64_t (*ScalarKernel)(int64_t, int64_t, int64_t *);
struct MitosNetNativeCode {
    MIR_context_t context;
    ScalarKernel kernels[MITOS_NET_OPCODE_COUNT];
    int generator_initialized;
};

static _Thread_local jmp_buf *compilation_failure;
static _Noreturn void native_compile_error(MIR_error_type_t type, const char *format, ...) {
    (void)type;
    (void)format;
    if (compilation_failure != NULL) longjmp(*compilation_failure, 1);
    abort();
}

static void emit_return(MIR_context_t ctx, MIR_item_t function, int64_t status) {
    MIR_append_insn(ctx, function,
                    MIR_new_ret_insn(ctx, 1, MIR_new_int_op(ctx, status)));
}

static MIR_item_t emit_kernel(MIR_context_t ctx, uint32_t opcode) {
    static const MIR_insn_code_t instructions[MITOS_NET_OPCODE_COUNT] = {
        MIR_ADD, MIR_SUB, MIR_MUL, MIR_DIV, MIR_MOD, MIR_EQ,
        MIR_LT, MIR_LE, MIR_GT, MIR_GE
    };
    MIR_type_t result_type = MIR_T_I64;
    MIR_var_t arguments[] = {
        { .type = MIR_T_I64, .name = "lhs" },
        { .type = MIR_T_I64, .name = "rhs" },
        { .type = MIR_T_P, .name = "output" }
    };
    char name[40];
    snprintf(name, sizeof(name), "net_scalar_%u", opcode);
    MIR_item_t function = MIR_new_func_arr(ctx, name, 1, &result_type, 3, arguments);
    MIR_func_t body = MIR_get_item_func(ctx, function);
    MIR_op_t lhs = MIR_new_reg_op(ctx, MIR_reg(ctx, "lhs", body));
    MIR_op_t rhs = MIR_new_reg_op(ctx, MIR_reg(ctx, "rhs", body));
    MIR_reg_t output = MIR_reg(ctx, "output", body);
    MIR_op_t value = MIR_new_reg_op(ctx, MIR_new_func_reg(ctx, body, MIR_T_I64, "value"));
    MIR_insn_t normal = NULL, zero = NULL, store = NULL;
    if (opcode == MITOS_NET_DIVIDE || opcode == MITOS_NET_REMAINDER) {
        normal = MIR_new_label(ctx);
        zero = MIR_new_label(ctx);
        store = MIR_new_label(ctx);
        MIR_append_insn(ctx, function, MIR_new_insn(ctx, MIR_BEQ,
            MIR_new_label_op(ctx, zero), rhs, MIR_new_int_op(ctx, 0)));
        MIR_append_insn(ctx, function, MIR_new_insn(ctx, MIR_BNE,
            MIR_new_label_op(ctx, normal), lhs, MIR_new_int_op(ctx, INT64_MIN)));
        MIR_append_insn(ctx, function, MIR_new_insn(ctx, MIR_BNE,
            MIR_new_label_op(ctx, normal), rhs, MIR_new_int_op(ctx, -1)));
        if (opcode == MITOS_NET_DIVIDE) {
            emit_return(ctx, function, MITOS_NET_NATIVE_DIVISION_OVERFLOW);
        } else {
            /* Signed machine division traps for MIN/-1 even when only its
               remainder is requested. The language remainder is exactly zero. */
            MIR_append_insn(ctx, function,
                MIR_new_insn(ctx, MIR_MOV, value, MIR_new_int_op(ctx, 0)));
            MIR_append_insn(ctx, function,
                MIR_new_insn(ctx, MIR_JMP, MIR_new_label_op(ctx, store)));
        }
        MIR_append_insn(ctx, function, normal);
    }
    /* MIR's ordinary integer ADD/SUB/MUL are wrapping 64-bit instructions. */
    MIR_append_insn(ctx, function, MIR_new_insn(ctx, instructions[opcode], value, lhs, rhs));
    if (store != NULL) MIR_append_insn(ctx, function, store);
    MIR_append_insn(ctx, function, MIR_new_insn(ctx, MIR_MOV,
        MIR_new_mem_op(ctx, MIR_T_I64, 0, output, 0, 1), value));
    emit_return(ctx, function, MITOS_NET_NATIVE_OK);
    if (zero != NULL) {
        MIR_append_insn(ctx, function, zero);
        emit_return(ctx, function, opcode == MITOS_NET_DIVIDE
            ? MITOS_NET_NATIVE_DIVISION_ZERO : MITOS_NET_NATIVE_REMAINDER_ZERO);
    }
    MIR_finish_func(ctx);
    return function;
}

void mitos_net_native_destroy(MitosNetNativeCode *code) {
    if (code == NULL) return;
    if (code->generator_initialized) MIR_gen_finish(code->context);
    if (code->context != NULL) MIR_finish(code->context);
    free(code);
}

MitosNetNativeCode *mitos_net_native_create(uint32_t opcode_mask) {
    if (opcode_mask == 0 || opcode_mask >> MITOS_NET_OPCODE_COUNT) return NULL;
    MitosNetNativeCode *code = calloc(1, sizeof(*code));
    if (code == NULL) return NULL;
    code->context = MIR_init();
    if (code->context == NULL) { free(code); return NULL; }
    jmp_buf failure;
    jmp_buf *previous = compilation_failure;
    compilation_failure = &failure;
    if (setjmp(failure) != 0) {
        compilation_failure = previous;
        mitos_net_native_destroy(code);
        return NULL;
    }
    MIR_set_error_func(code->context, native_compile_error);
    MIR_gen_init(code->context);
    code->generator_initialized = 1;
    MIR_gen_set_optimize_level(code->context, 1);
    MIR_module_t module = MIR_new_module(code->context, "executable_net_scalars");
    MIR_item_t functions[MITOS_NET_OPCODE_COUNT] = {0};
    for (uint32_t opcode = 0; opcode < MITOS_NET_OPCODE_COUNT; opcode++)
        if (opcode_mask & (UINT32_C(1) << opcode)) functions[opcode] = emit_kernel(code->context, opcode);
    MIR_finish_module(code->context);
    MIR_load_module(code->context, module);
    MIR_link(code->context, MIR_set_gen_interface, NULL);
    for (uint32_t opcode = 0; opcode < MITOS_NET_OPCODE_COUNT; opcode++) {
        if (functions[opcode] == NULL) continue;
        code->kernels[opcode] = (ScalarKernel)MIR_gen(code->context, functions[opcode]);
        if (code->kernels[opcode] == NULL) {
            compilation_failure = previous;
            mitos_net_native_destroy(code);
            return NULL;
        }
    }
    compilation_failure = previous;
    return code;
}

uint32_t mitos_net_native_apply(const MitosNetNativeCode *code, uint32_t opcode,
                                int64_t lhs, int64_t rhs, int64_t *result) {
    if (code == NULL || result == NULL || opcode >= MITOS_NET_OPCODE_COUNT
        || code->kernels[opcode] == NULL) return MITOS_NET_NATIVE_UNAVAILABLE;
    return (uint32_t)code->kernels[opcode](lhs, rhs, result);
}
