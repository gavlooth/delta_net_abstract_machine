#ifndef MITO_H
#define MITO_H

#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

/* C-ABI host callback for `foreign host Effect: op(...) end`.
 * `argv` contains `argc` NUL-terminated UTF-8 strings (printed Mito values / text).
 * On success, return a heap-allocated (malloc) NUL-terminated string (freed by Mito),
 * or NULL for Void / 0.
 * On error, write a NUL-terminated reason into `err_buf` (up to `err_cap` bytes)
 * to raise `ForeignError.failed("Effect.op", err_buf)` inside Mito.
 */
typedef char *(*mito_host_fn)(int argc, const char *const *argv, void *user_data,
                              char *err_buf, size_t err_cap);

/* Registers or replaces a host callback for `foreign host <effect_name>: <op_name>(...)`. */
void mito_register_host(const char *effect_name, const char *op_name,
                        mito_host_fn fn, void *user_data);

/* Unregisters a previously registered host callback. */
void mito_unregister_host(const char *effect_name, const char *op_name);

/* Translates `source` and evaluates `main()`.
 * Sets `*status_out` (if non-NULL) to 0 on success, 1 on runtime/unhandled error,
 * or 2 on parse/translation error.
 * Returns a heap-allocated NUL-terminated string containing the printed result
 * (or error message). Free with `mito_free_string`.
 */
char *mito_eval_source(const char *source, int with_prelude, int allow_ffi, int *status_out);

/* Translates and runs a `.mito` file at `path` with `agents` workers (1..64).
 * Returns a heap-allocated NUL-terminated string (result or error); free with `mito_free_string`.
 */
char *mito_run_file(const char *path, int with_prelude, int allow_ffi, int agents, int *status_out);

/* Frees a string returned by `mito_eval_source` or `mito_run_file`. */
void mito_free_string(char *s);

#ifdef __cplusplus
}
#endif

#endif /* MITO_H */
