/* MIR-backed C-ABI FFI trampoline generator and dynamic library loader.
   Zero libffi dependency: uses the vendored MIR compiler (lib/mir) to JIT a
   tiny trampoline per unique C signature:
     void trampoline(void *fn_ptr, const uint64_t *args, uint64_t *ret)
*/
#include <dlfcn.h>
#include <errno.h>
#include <setjmp.h>
#include <stdarg.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include "mir-gen.h"

/* C ABI type tags shared with src/ffi.c3. */
enum MitoFfiAbiType {
    MITO_ABI_VOID = 0,
    MITO_ABI_I64  = 1,
    MITO_ABI_I32  = 2,
    MITO_ABI_U32  = 3,
    MITO_ABI_U64  = 4,
    MITO_ABI_F64  = 5,
    MITO_ABI_F32  = 6,
    MITO_ABI_PTR  = 7,
};

#define MITO_FFI_MAX_ARGS 16

typedef void (*MitoFfiTrampoline)(void *fn_ptr, const uint64_t *args, uint64_t *ret);

struct MitoFfiCompiler {
    MIR_context_t context;
    int gen_initialized;
    int unusable;
    unsigned int counter;
    char message[256];
};

static _Thread_local struct MitoFfiCompiler *ffi_compiling;
static _Thread_local jmp_buf ffi_failure;

static _Noreturn void ffi_mir_error(MIR_error_type_t type, const char *format, ...) {
    (void)type;
    if (ffi_compiling == NULL) abort();
    va_list arguments;
    va_start(arguments, format);
    vsnprintf(ffi_compiling->message, sizeof ffi_compiling->message, format, arguments);
    va_end(arguments);
    longjmp(ffi_failure, 1);
}

struct MitoFfiCompiler *mito_ffi_compiler_create(void) {
    struct MitoFfiCompiler *compiler = calloc(1, sizeof *compiler);
    if (compiler == NULL) return NULL;
    ffi_compiling = compiler;
    if (setjmp(ffi_failure) != 0) {
        ffi_compiling = NULL;
        if (compiler->gen_initialized) MIR_gen_finish(compiler->context);
        if (compiler->context != NULL) MIR_finish(compiler->context);
        free(compiler);
        return NULL;
    }
    compiler->context = MIR_init();
    if (compiler->context == NULL) {
        ffi_compiling = NULL;
        free(compiler);
        return NULL;
    }
    MIR_set_error_func(compiler->context, ffi_mir_error);
    MIR_gen_init(compiler->context);
    compiler->gen_initialized = 1;
    MIR_gen_set_optimize_level(compiler->context, 1);
    ffi_compiling = NULL;
    return compiler;
}

void mito_ffi_compiler_destroy(struct MitoFfiCompiler *compiler) {
    if (compiler == NULL) return;
    if (!compiler->unusable) {
        MIR_gen_finish(compiler->context);
        MIR_finish(compiler->context);
    }
    free(compiler);
}

const char *mito_ffi_compiler_message(const struct MitoFfiCompiler *compiler) {
    if (compiler == NULL) return "FFI compiler is null";
    return compiler->message;
}

static MIR_type_t abi_to_mir_type(int abi_type) {
    switch (abi_type) {
        case MITO_ABI_I64: return MIR_T_I64;
        case MITO_ABI_I32: return MIR_T_I32;
        case MITO_ABI_U32: return MIR_T_U32;
        case MITO_ABI_U64: return MIR_T_U64;
        case MITO_ABI_F64: return MIR_T_D;
        case MITO_ABI_F32: return MIR_T_F;
        case MITO_ABI_PTR: return MIR_T_P;
        default:           return MIR_T_I64;
    }
}

static MIR_type_t abi_to_reg_type(int abi_type) {
    switch (abi_type) {
        case MITO_ABI_F64: return MIR_T_D;
        case MITO_ABI_F32: return MIR_T_F;
        default:           return MIR_T_I64;
    }
}

/* Compiles a C-ABI trampoline for the given return type and argument types. */
MitoFfiTrampoline mito_ffi_compile_trampoline(struct MitoFfiCompiler *compiler,
                                              int ret_type, int arg_count,
                                              const int *arg_types) {
    if (compiler == NULL || compiler->unusable) return NULL;
    if (arg_count < 0 || arg_count > MITO_FFI_MAX_ARGS) {
        snprintf(compiler->message, sizeof compiler->message, "too many FFI arguments (%d)", arg_count);
        return NULL;
    }
    ffi_compiling = compiler;
    if (setjmp(ffi_failure) != 0) {
        ffi_compiling = NULL;
        compiler->unusable = 1;
        return NULL;
    }

    MIR_context_t ctx = compiler->context;
    unsigned int id = compiler->counter++;
    char mod_name[48], proto_name[48], func_name[48];
    snprintf(mod_name, sizeof mod_name, "mito_ffi_m_%u", id);
    snprintf(proto_name, sizeof proto_name, "mito_ffi_p_%u", id);
    snprintf(func_name, sizeof func_name, "mito_ffi_f_%u", id);

    MIR_module_t module = MIR_new_module(ctx, mod_name);

    /* Target C function prototype. */
    MIR_var_t proto_args[MITO_FFI_MAX_ARGS];
    char arg_names[MITO_FFI_MAX_ARGS][12];
    for (int i = 0; i < arg_count; i++) {
        snprintf(arg_names[i], sizeof arg_names[i], "p%d", i);
        proto_args[i].type = abi_to_mir_type(arg_types[i]);
        proto_args[i].name = arg_names[i];
        proto_args[i].size = 0;
    }
    MIR_type_t res_type = abi_to_mir_type(ret_type);
    size_t nres = (ret_type == MITO_ABI_VOID) ? 0 : 1;
    MIR_item_t proto = MIR_new_proto_arr(ctx, proto_name, nres, nres ? &res_type : NULL, (size_t)arg_count, proto_args);

    /* Wrapper function: void func(void *fn_ptr, const uint64_t *args, uint64_t *ret) */
    MIR_var_t wrap_args[3] = {
        { MIR_T_P, "fn_ptr", 0 },
        { MIR_T_P, "args",   0 },
        { MIR_T_P, "ret",    0 },
    };
    MIR_item_t func_item = MIR_new_func_arr(ctx, func_name, 0, NULL, 3, wrap_args);
    MIR_func_t func = func_item->u.func;

    MIR_reg_t fn_reg   = MIR_reg(ctx, "fn_ptr", func);
    MIR_reg_t args_reg = MIR_reg(ctx, "args", func);
    MIR_reg_t ret_reg  = MIR_reg(ctx, "ret", func);

    MIR_reg_t arg_regs[MITO_FFI_MAX_ARGS];
    for (int i = 0; i < arg_count; i++) {
        char rname[16];
        snprintf(rname, sizeof rname, "a%d", i);
        int t = arg_types[i];
        arg_regs[i] = MIR_new_func_reg(ctx, func, abi_to_reg_type(t), rname);
        int64_t disp = (int64_t)i * 8;
        if (t == MITO_ABI_F64) {
            MIR_append_insn(ctx, func_item, MIR_new_insn(ctx, MIR_DMOV,
                MIR_new_reg_op(ctx, arg_regs[i]),
                MIR_new_mem_op(ctx, MIR_T_D, disp, args_reg, 0, 1)));
        } else if (t == MITO_ABI_F32) {
            MIR_append_insn(ctx, func_item, MIR_new_insn(ctx, MIR_FMOV,
                MIR_new_reg_op(ctx, arg_regs[i]),
                MIR_new_mem_op(ctx, MIR_T_F, disp, args_reg, 0, 1)));
        } else {
            MIR_append_insn(ctx, func_item, MIR_new_insn(ctx, MIR_MOV,
                MIR_new_reg_op(ctx, arg_regs[i]),
                MIR_new_mem_op(ctx, MIR_T_I64, disp, args_reg, 0, 1)));
        }
    }

    MIR_reg_t res_reg = 0;
    if (ret_type != MITO_ABI_VOID) {
        res_reg = MIR_new_func_reg(ctx, func, abi_to_reg_type(ret_type), "res");
    }

    /* Build call operands: [proto, fn_ptr, (res_reg if non-void), arg_0, ..., arg_{n-1}] */
    MIR_op_t call_ops[2 + 1 + MITO_FFI_MAX_ARGS];
    size_t op_idx = 0;
    call_ops[op_idx++] = MIR_new_ref_op(ctx, proto);
    call_ops[op_idx++] = MIR_new_reg_op(ctx, fn_reg);
    if (ret_type != MITO_ABI_VOID) {
        call_ops[op_idx++] = MIR_new_reg_op(ctx, res_reg);
    }
    for (int i = 0; i < arg_count; i++) {
        call_ops[op_idx++] = MIR_new_reg_op(ctx, arg_regs[i]);
    }
    MIR_append_insn(ctx, func_item, MIR_new_insn_arr(ctx, MIR_CALL, op_idx, call_ops));

    /* Store result into *ret (normalized to 64-bit int or double). */
    if (ret_type == MITO_ABI_F64) {
        MIR_append_insn(ctx, func_item, MIR_new_insn(ctx, MIR_DMOV,
            MIR_new_mem_op(ctx, MIR_T_D, 0, ret_reg, 0, 1),
            MIR_new_reg_op(ctx, res_reg)));
    } else if (ret_type == MITO_ABI_F32) {
        MIR_reg_t dreg = MIR_new_func_reg(ctx, func, MIR_T_D, "res_d");
        MIR_append_insn(ctx, func_item, MIR_new_insn(ctx, MIR_F2D,
            MIR_new_reg_op(ctx, dreg),
            MIR_new_reg_op(ctx, res_reg)));
        MIR_append_insn(ctx, func_item, MIR_new_insn(ctx, MIR_DMOV,
            MIR_new_mem_op(ctx, MIR_T_D, 0, ret_reg, 0, 1),
            MIR_new_reg_op(ctx, dreg)));
    } else if (ret_type == MITO_ABI_I32) {
        MIR_append_insn(ctx, func_item, MIR_new_insn(ctx, MIR_EXT32,
            MIR_new_reg_op(ctx, res_reg),
            MIR_new_reg_op(ctx, res_reg)));
        MIR_append_insn(ctx, func_item, MIR_new_insn(ctx, MIR_MOV,
            MIR_new_mem_op(ctx, MIR_T_I64, 0, ret_reg, 0, 1),
            MIR_new_reg_op(ctx, res_reg)));
    } else if (ret_type == MITO_ABI_U32) {
        MIR_append_insn(ctx, func_item, MIR_new_insn(ctx, MIR_UEXT32,
            MIR_new_reg_op(ctx, res_reg),
            MIR_new_reg_op(ctx, res_reg)));
        MIR_append_insn(ctx, func_item, MIR_new_insn(ctx, MIR_MOV,
            MIR_new_mem_op(ctx, MIR_T_I64, 0, ret_reg, 0, 1),
            MIR_new_reg_op(ctx, res_reg)));
    } else if (ret_type != MITO_ABI_VOID) {
        MIR_append_insn(ctx, func_item, MIR_new_insn(ctx, MIR_MOV,
            MIR_new_mem_op(ctx, MIR_T_I64, 0, ret_reg, 0, 1),
            MIR_new_reg_op(ctx, res_reg)));
    }

    MIR_append_insn(ctx, func_item, MIR_new_ret_insn(ctx, 0));
    MIR_finish_func(ctx);
    MIR_finish_module(ctx);

    MIR_load_module(ctx, module);
    MIR_link(ctx, MIR_set_gen_interface, NULL);
    void *code = MIR_gen(ctx, func_item);
    ffi_compiling = NULL;
    return (MitoFfiTrampoline)code;
}

/* Opens a shared library by exact path/soname or short name ("m", "c", "z", "sqlite3"). */
void *mito_ffi_open(const char *lib_name, char *err_buf, size_t err_cap) {
    if (err_buf && err_cap > 0) err_buf[0] = '\0';
    if (lib_name == NULL || lib_name[0] == '\0' || strcmp(lib_name, "self") == 0) {
        void *h = dlopen(NULL, RTLD_LAZY);
        if (!h && err_buf && err_cap > 0) {
            const char *e = dlerror();
            snprintf(err_buf, err_cap, "%s", e ? e : "dlopen(NULL) failed");
        }
        return h;
    }
    void *h = dlopen(lib_name, RTLD_LAZY);
    if (h != NULL) return h;

    /* Try conventional shared-library names when a short name was given. */
    if (strchr(lib_name, '/') == NULL && strstr(lib_name, ".so") == NULL && strstr(lib_name, ".dylib") == NULL) {
        const char *suffixes[] = {
#ifdef __APPLE__
            ".dylib",
#else
            ".so.6", ".so.0", ".so.1", ".so",
#endif
        };
        char candidate[256];
        for (size_t i = 0; i < sizeof suffixes / sizeof suffixes[0]; i++) {
            snprintf(candidate, sizeof candidate, "lib%s%s", lib_name, suffixes[i]);
            h = dlopen(candidate, RTLD_LAZY);
            if (h != NULL) return h;
        }
    }
    if (err_buf && err_cap > 0) {
        const char *e = dlerror();
        snprintf(err_buf, err_cap, "%s", e ? e : "library not found");
    }
    return NULL;
}

void mito_ffi_close(void *lib) {
    if (lib != NULL) dlclose(lib);
}

void *mito_ffi_sym(void *lib, const char *sym, char *err_buf, size_t err_cap) {
    if (err_buf && err_cap > 0) err_buf[0] = '\0';
    dlerror(); /* clear previous error */
    void *addr = dlsym(lib, sym);
    const char *e = dlerror();
    if (e != NULL) {
        if (err_buf && err_cap > 0) snprintf(err_buf, err_cap, "%s", e);
        return NULL;
    }
    return addr;
}

int mito_ffi_last_errno(void) {
    return errno;
}

void mito_ffi_clear_errno(void) {
    errno = 0;
}

/* Helper to copy a C string safely with a maximum byte cap (for Text returns). */
size_t mito_ffi_cstr_len(const char *s, size_t max_len) {
    if (s == NULL) return 0;
    return strnlen(s, max_len);
}

/* Built-in C test helpers reachable via `foreign library "self"` to test every ABI type. */
int64_t mito_ffi_test_sum_i64(const int64_t *xs, size_t n) {
    int64_t total = 0;
    for (size_t i = 0; i < n; i++) total += xs[i];
    return total;
}

double mito_ffi_test_dot_f64(const double *a, size_t na, const double *b, size_t nb) {
    size_t n = na < nb ? na : nb;
    double total = 0.0;
    for (size_t i = 0; i < n; i++) total += a[i] * b[i];
    return total;
}

float mito_ffi_test_add_f32(float a, float b) {
    return a + b;
}

uint32_t mito_ffi_test_add_u32(uint32_t a, uint32_t b) {
    return a + b;
}

int32_t mito_ffi_test_neg_bool(int32_t b) {
    return b ? 0 : 1;
}
