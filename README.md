# Mito

A small readable language with multimethods, pattern matching and algebraic
effects, reduced on Δ-Nets in parallel. The design is in [docs/DESIGN.md](docs/DESIGN.md).

The C3 kernel runs I64 and F64 arithmetic, text, typed constructors, pattern
matches, generic calls, and immutable arrays. MIR compiles hot reduction rules.
Mito supports typed `do` parameters and results, dot syntax for fields and
receiver-first calls, inclusive `Range` values, `Type` and `typeOf`,
fixed-length `Array(...)` patterns, and variadic `rest...` parameters.
Blocks support bare statements and explicit discards with `_ :=`. Use
`chain` for a series of field selections or calls, and `(condition : value
or fallback)` for a piecewise expression.
The prelude provides `Map`, collection utilities such as
`reverse`, `take`, `drop`, `zip`, and `flatMap`, and the `Console`, `Files`,
and `Cells` effects. See the [language reference](docs/LANGUAGE.md) and the
[tutorial](docs/TUTORIAL.md).

```sh
scripts/capped.sh c3c build -O3
scripts/capped.sh ./build/mito --help
scripts/capped.sh ./build/mito --version
scripts/capped.sh ./build/mito examples/shapes.mito --stats
scripts/capped.sh ./build/mito check examples/shapes.mito
scripts/capped.sh ./build/mito format examples/shapes.mito --check
scripts/capped.sh ./build/mito build examples/shapes.mito -o build/shapes.mitoimg
scripts/capped.sh ./build/mito build examples/shapes.mito --executable -o build/shapes
scripts/capped.sh ./build/shapes
scripts/capped.sh ./build/mito examples/ffi_math.mito
scripts/capped.sh ./build/mito
```

`--stats` writes reduction counts and timing to stderr. `--no-ffi` on a
source, image, or standalone run denies native calls through `ForeignError`.
In the Mito session (`mito --repl`), `:reset` clears saved definitions and
`:limit N` sets the interaction limit. `--term-repl` starts the kernel's
session in the test notation below.

A `foreign library` declaration binds C symbols, and `foreign host` binds
callbacks registered by an embedding application through `include/mito.h`.
`handle Buffer closed by free` declares a generational handle whose remaining
live resources are closed at the end of the run. `mito bindgen header.h
--library name --as Name` emits bindings from C prototypes. The FFI example
calls `libm` and `libc` and replaces one native call with a mock in three lines.
[FFI example](examples/ffi_math.mito) · [FFI reference](docs/LANGUAGE.md#foreign-functions)

## Native libraries and C embedding

The SQLite demo reads the version and FTS5 compile option from the system's
SQLite shared library. It then uses a Mito handler to make the same query
report `enabled`. [SQLite demo](examples/sqlite_demo.mito)

```sh
scripts/capped.sh ./build/mito examples/sqlite_demo.mito
```

The `libmito` target builds the library for C hosts as `build/libmito.so`
on Linux. The example registers a greeting callback and evaluates a Mito
program that calls it.
[C example](examples/embed_c/main.c) · [C API header](include/mito.h)

On Linux, build and run the example from the repository root. `$ORIGIN`
tells the loader to look for the library beside `build/embed_c_demo`.

```sh
scripts/capped.sh c3c build libmito -O3
scripts/capped.sh cc -std=c99 -Iinclude examples/embed_c/main.c \
  -Lbuild -lmito -Wl,-rpath,'$ORIGIN' -o build/embed_c_demo
scripts/capped.sh ./build/embed_c_demo
```

The example prints `Hello, Mito!`.

## Tests and kernel notation

CI builds with `-O3`, runs `c3c test`, and checks the examples and test
programs for translation and formatting. The ThreadSanitizer job runs weekly
and on manual dispatch. The combined program showcase runs from both source
and images on one thread and on several agents. [CI workflow](.github/workflows/ci.yml) · [Program showcase](test/programs/showcase.mito)

The test notation:

| Written | Meaning |
|---|---|
| `λx.x y` | abstraction and application; `\` works in place of `λ` |
| `42`, `-7` | an I64 |
| `1.5`, `-2.0e-3`, `+inf.0`, `-inf.0`, `+nan.0` | an F64 |
| `(+ a b)` | an operation on two numbers of one type, with one of `+ - * / % = <` (`%` for I64 only); `=` and `<` give a Bool and also compare two texts |
| `"a\"é\n"` | a text, UTF-8, with the escapes `\" \\ \n \r \t` |
| `($ a b)` | the text of the texts or numbers `a` and `b` joined; a number is written as the notation writes it, an F64 infinity or NaN as `inf`, `-inf`, `nan` |
| `{8:1 a b}` | the constructor with tag 1 of the type at index 8, with the fields `a` and `b`; `{2:0}` and `{2:1}` are the Bools False and True |
| `[v f g]` | a match on `v`: `f` is the arm for tag 0, `g` for tag 1 |
| `<0 a b>` | a call of the generic function at index 0 with the arguments `a` and `b` |
| `#[1: a b]` | an array with the element type at index 1 and the elements `a` and `b`; `#[1:]` is empty |
| `#[a b]` | an array whose element type is the most specific type its elements share; at least one element |
| `(# v)` | the length of the array `v`, or the characters of the text `v` |
| `(@ v i)` | the element of the array `v` at index `i`, from 0 |
| `(! v i x)` | the array `v` with `x` as its element at index `i`; written where it is when nothing else refers to it |

Type and function indexes refer to the tables in `src/definitions.c3`; the types
at indexes 0 to 7 are always Any, Number, Bool, Function, Array, F64, Text and I64,
where Number is the abstract parent of I64 and F64. The term REPL and the term
command line have no generic functions, so a call stays as it is there.
An array of numbers of one type, or of constructors without fields, is kept in
the array store of `src/array_store.c3` and prints the same as any other array.
Every text is kept there too, as its UTF-8 bytes.

Ordinary calls evaluate every argument far enough to determine its type, even
when all methods accept `Any`. A kernel function declared with
`add_function("first", 2, 1)` instead selects on its first argument and passes
the second to the body unreduced. Every method must accept `Any` there. Adding
methods does not change this convention; an omitted or zero prefix selects
on all arguments.

Build with C3 0.8.2 or 0.8.4 and a C compiler. CI uses C3 0.8.4. MIR is
vendored in `lib/mir`.
