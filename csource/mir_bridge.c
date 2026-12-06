/* Compiles the MIR text written by src/jit.c3 to machine code in this process.
   MIR reports every error by calling a function that must not return, so a
   compilation runs under setjmp and an error jumps back out of it. */
#include <setjmp.h>
#include <stdarg.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include "mir-gen.h"

struct RuleCompiler {
    MIR_context_t context;
    int gen_initialized;
    int unusable; /* an error left MIR in the middle of a module */
    char message[256];
};

static _Thread_local struct RuleCompiler *compiling;
static _Thread_local jmp_buf failure;

static _Noreturn void report_and_leave(MIR_error_type_t type, const char *format, ...) {
    (void)type;
    if (compiling == NULL) abort();
    va_list arguments;
    va_start(arguments, format);
    vsnprintf(compiling->message, sizeof compiling->message, format, arguments);
    va_end(arguments);
    longjmp(failure, 1);
}

struct RuleCompiler *delta_rule_compiler_create(void) {
    struct RuleCompiler *compiler = calloc(1, sizeof *compiler);
    if (compiler == NULL) return NULL;
    compiling = compiler;
    if (setjmp(failure) != 0) {
        compiling = NULL;
        if (compiler->gen_initialized) MIR_gen_finish(compiler->context);
        if (compiler->context != NULL) MIR_finish(compiler->context);
        free(compiler);
        return NULL;
    }
    compiler->context = MIR_init();
    if (compiler->context == NULL) {
        compiling = NULL;
        free(compiler);
        return NULL;
    }
    MIR_set_error_func(compiler->context, report_and_leave);
    MIR_gen_init(compiler->context);
    compiler->gen_initialized = 1;
    MIR_gen_set_optimize_level(compiler->context, 2);
    compiling = NULL;
    return compiler;
}

void delta_rule_compiler_destroy(struct RuleCompiler *compiler) {
    if (compiler == NULL) return;
    if (!compiler->unusable) {
        MIR_gen_finish(compiler->context);
        MIR_finish(compiler->context);
    }
    free(compiler);
}

const char *delta_rule_compiler_message(const struct RuleCompiler *compiler) {
    return compiler->message;
}

/* `text` is one MIR module that defines the functions `first` and `second`.
   Stores their machine code addresses and returns 1; returns 0 after an error,
   and then the compiler accepts no further text. */
int delta_rule_compiler_add(struct RuleCompiler *compiler, const char *text, const char *first,
                            const char *second, void **first_code, void **second_code) {
    if (compiler->unusable) return 0;
    *first_code = *second_code = NULL;
    compiling = compiler;
    if (setjmp(failure) != 0) {
        compiling = NULL;
        compiler->unusable = 1;
        return 0;
    }
    MIR_context_t context = compiler->context;
    MIR_scan_string(context, text);
    MIR_module_t added = DLIST_TAIL(MIR_module_t, *MIR_get_module_list(context));
    MIR_load_module(context, added);
    MIR_link(context, MIR_set_gen_interface, NULL);
    for (MIR_item_t item = DLIST_HEAD(MIR_item_t, added->items); item != NULL;
         item = DLIST_NEXT(MIR_item_t, item)) {
        if (item->item_type != MIR_func_item) continue;
        if (strcmp(item->u.func->name, first) == 0) *first_code = MIR_gen(context, item);
        if (strcmp(item->u.func->name, second) == 0) *second_code = MIR_gen(context, item);
    }
    compiling = NULL;
    return *first_code != NULL && *second_code != NULL;
}
