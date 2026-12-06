#include "mito.h"
#include <stdio.h>
#include <stdlib.h>

static char *greet(int argc, const char *const *argv, void *user_data,
                   char *err_buf, size_t err_cap)
{
    (void)user_data;
    if (argc != 1) {
        snprintf(err_buf, err_cap, "expected one name");
        return NULL;
    }

    int length = snprintf(NULL, 0, "Hello, %s!", argv[0]);
    char *message = length < 0 ? NULL : malloc((size_t)length + 1);
    if (message)
        snprintf(message, (size_t)length + 1, "Hello, %s!", argv[0]);
    else
        snprintf(err_buf, err_cap, "could not make greeting");
    return message;
}

int main(void)
{
    const char *source = "foreign host Greeter: greet(name of Text) of Text end\n"
                         "main(): Greeter.greet(\"Mito\") end\n";
    int status;
    mito_register_host("Greeter", "greet", greet, NULL);
    char *result = mito_eval_source(source, 1, 1, &status);
    mito_unregister_host("Greeter", "greet");

    int exit_code = result && status == 0 ? EXIT_SUCCESS : EXIT_FAILURE;
    if (exit_code == EXIT_SUCCESS)
        puts(result);
    else
        fprintf(stderr, "%s\n", result ? result : "could not allocate the Mito result");
    mito_free_string(result);
    return exit_code;
}
