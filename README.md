# Mito

Mito is a small, readable language with multimethods, pattern matching and
algebraic effects. Programs are reduced on a Δ-Nets machine: an array of
cells whose ports are named by node and slot, with hot rules compiled to
native code through MIR. The machine can run reductions in parallel on
several agents.

- Language reference: [docs/LANGUAGE.md](docs/LANGUAGE.md)
- First reading for someone new to programming: [docs/TUTORIAL.md](docs/TUTORIAL.md)
- Machine and language design: [docs/DESIGN.md](docs/DESIGN.md)

Status: the C3 kernel runs I64 and F64 arithmetic, text, typed constructors,
pattern matches, generic calls, immutable arrays, effects and handlers, modules,
foreign calls and program images. Known gaps and open design questions are
listed at the end of [docs/LANGUAGE.md](docs/LANGUAGE.md#choices-the-design-did-not-settle).

## Contents

- [Quick start](#quick-start)
- [A first program](#a-first-program)
- [The language](#the-language)
- [Effects and handlers](#effects-and-handlers)
- [Modules](#modules)
- [The prelude](#the-prelude)
- [Input, output and files](#input-output-and-files)
- [Foreign functions](#foreign-functions)
- [Command line](#command-line)
- [Program images and executables](#program-images-and-executables)
- [Checking and formatting](#checking-and-formatting)
- [The session (REPL)](#the-session-repl)
- [Errors and run reports](#errors-and-run-reports)
- [C embedding](#c-embedding)
- [Repository layout](#repository-layout)
- [Tests and CI](#tests-and-ci)
- [Build requirements](#build-requirements)

## Quick start

> Reference: [Tutorial §22](docs/TUTORIAL.md#22-checking-building-and-working-interactively) · [LANGUAGE: Command line, checking and images](docs/LANGUAGE.md#program-images)

Requirements are listed in [Build requirements](#build-requirements). From the
repository root:

```sh
scripts/capped.sh c3c build -O3
scripts/capped.sh ./build/mito --help
scripts/capped.sh ./build/mito --version
scripts/capped.sh ./build/mito examples/shapes.mito
scripts/capped.sh ./build/mito check examples/shapes.mito
scripts/capped.sh ./build/mito format examples/shapes.mito --check
scripts/capped.sh ./build/mito build examples/shapes.mito -o build/shapes.mitoimg
scripts/capped.sh ./build/mito build examples/shapes.mito --executable -o build/shapes
scripts/capped.sh ./build/shapes
scripts/capped.sh ./build/mito examples/ffi_math.mito
scripts/capped.sh ./build/mito
```

`scripts/capped.sh` wraps each command with a memory cap, a CPU quota and a
time limit. Run every build, test and program through it.

Running `mito` with no arguments starts the session. `--stats` writes
reduction counts and timing to stderr.

## A first program

> Reference: [Tutorial §1](docs/TUTORIAL.md#1-a-program-and-its-value) · [Tutorial §2](docs/TUTORIAL.md#2-functions-defined-by-cases)

A program is a file of declarations. Running it reduces `main()` and prints
its value.

```mito
main(): 2 + 3 * 4 end
```

```text
14
```

Functions are defined by name, arguments and a body. Several definitions may
share a name and are chosen by pattern and type:

```mito
factorial(0): 1 end
factorial(n): n * factorial(n - 1) end
main(): factorial(5) end
```

The file `examples/shapes.mito` shows dispatch on a small type hierarchy,
an array summed by index, and function values:

```mito
# Dispatch on a small type hierarchy, an array summed by index, and function
# values passed and applied.

abstract Shape
abstract Round is Shape
type Circle is Round: radius end
type Square is Shape: side end
type Rectangle is Shape: width height end

area(Circle(r)): 3 * r * r end
area(Square(s)): s * s end
area(Rectangle(w, h)): w * h end

# The most specific method runs; a guard that fails passes on to the next one.
describe(Circle(r)) when r > 10: "a large circle" end
describe(x of Round): "something round" end
describe(x of Shape): "a shape" end
describe(_): "not a shape" end

sum_from(items of Array, index of I64, total of I64):
  match index < length(items):
    True: sum_from(items, index + 1, total + at(items, index))
    False: total
  end
end

total_area(shapes): sum_from(Array(I64, area(at(shapes, 0)) area(at(shapes, 1)) area(at(shapes, 2))), 0, 0) end

twice(f, x): f(f(x)) end

main():
  shapes := Array(Circle(2) Square(3) Rectangle(2, 5))
  grow := do(n): n * 2 end
  (Array(total_area(shapes) twice(grow, total_area(shapes))),
    Array(describe(Circle(20)) describe(Circle(1)) describe(Square(1)) describe(7)))
end
```

## The language

> Reference: [LANGUAGE: What is translated](docs/LANGUAGE.md#what-is-translated) · [LANGUAGE: Methods, arms and the next method](docs/LANGUAGE.md#methods-arms-and-the-next-method) · [DESIGN: Types](docs/DESIGN.md#types) · [DESIGN: Methods and patterns](docs/DESIGN.md#methods-and-patterns)

### Values

> Reference: [Tutorial §5](docs/TUTORIAL.md#5-true-and-false) · [§6](docs/TUTORIAL.md#6-whole-numbers-and-decimal-numbers) · [§7](docs/TUTORIAL.md#7-text) · [§9](docs/TUTORIAL.md#9-arrays) · [LANGUAGE: Texts](docs/LANGUAGE.md#texts)

| Kind | Examples |
|---|---|
| Whole numbers (I64) | `42`, `-7`, `17 / 5` (= 3), `17 mod 5` (= 2) |
| Decimal numbers (F64) | `1.5`, `-0.25`, `2.5e-3`, `1e6`, `+inf.0`, `+nan.0` |
| Booleans | `True`, `False` |
| Text (UTF-8) | `"a\tb"`, escapes `\" \\ \n \r \t`; `text(a, b, ...)`, `length(t)` |
| Tuples | `(3, 4)`, `(1, 2, 3)` |
| Arrays | `Array(I64, 2 3 4)`, `Array(I64)`, `Array(2 3 4)`, `length(a)`, `at(a, i)` |
| Ranges | `1 to 9`, fields `low` and `high`, both ends inclusive |
| Constructors | `Point(1, 2)`, `None`, `Some(3)` |
| Functions | `do(a, b): a + b end`, `do(a of I64) of I64: a + 1 end` |

Operators: `+ - * /`, `mod` (I64 only), `=`, `<`, `>`, `<=`, `>=`, `and`,
`or`, `not`. `=` and `<` also compare texts. `-x` is negation.

A whole result that is a text prints as its characters. Inside a value, and
in the session, a text keeps its quotes and escapes.

### Definitions, bindings and statements

> Reference: [Tutorial §3](docs/TUTORIAL.md#3-names-for-values) · [LANGUAGE: Statements in blocks](docs/LANGUAGE.md#statements-in-blocks) · [LANGUAGE: Chains](docs/LANGUAGE.md#chains) · [LANGUAGE: Piecewise conditionals](docs/LANGUAGE.md#piecewise-conditionals)

- `x := v` binds a name for the rest of a block; `_ := v` evaluates and
  discards a value.
- `(x, y) := v` destructures a tuple.
- `(cond : value or fallback)` is a piecewise expression.
- `chain v: f, g(x) end` is `g(f(v), x)`.
- `v.field` selects a field; `v.f(x)` is the receiver-first call `f(v, x)`.
- `Point(y := 2, x := 1)` names fields in a constructor.

### Pattern matching

> Reference: [Tutorial §4](docs/TUTORIAL.md#4-choosing-by-cases-inside-a-definition) · [LANGUAGE: Patterns](docs/LANGUAGE.md#patterns)

`match` selects an arm by pattern. Method parameters may be patterns too:

```mito
match (a, b):
  (0, _): "zero first"
  (_, 0): "zero second"
  _: "neither"
end
```

Patterns cover literals, constructors, tuples, fixed-length `Array(...)`
patterns, `rest...` for variadic parameters, typed parameters (`x of I64`),
guards (`when`), and comparison patterns (`< 13`, `< "m"`), which match only
subjects of the same type.

### Types, parameters and families

> Reference: [Tutorial §10](docs/TUTORIAL.md#10-kinds-of-values-of-your-own) · [§11](docs/TUTORIAL.md#11-families-of-kinds) · [LANGUAGE: Types as values](docs/LANGUAGE.md#types-as-values) · [LANGUAGE: Types that take parameters](docs/LANGUAGE.md#types-that-take-parameters) · [DESIGN: Types](docs/DESIGN.md#types)

```mito
abstract Shape                  # an abstract type
abstract Round is Shape         # subtype of Shape
type Circle is Round: radius end
enum Color is Shape: Red Green Blue end
type Box of T: value of T end   # a type that takes a parameter
```

- Types are values: `I64`, `typeOf(v)`, `Array of I64`, `Box of I64`.
- A `type` has one constructor named like the type; an `enum` lists several.
- Methods are chosen by the most specific matching parameter types.
  Two methods of one module may overlap; a call that no method takes, or that
  two incomparable methods both take, is reported.

### Arrays

> Reference: [Tutorial §9](docs/TUTORIAL.md#9-arrays) · [LANGUAGE: Changing an element](docs/LANGUAGE.md#changing-an-element)

Arrays are immutable. `with(a, i, v)` gives the array with `v` at `i`
(written in place when nothing else refers to it). Arrays of one numeric type,
or of constructors without fields, are stored compactly.

### Functions as values and receiver calls

> Reference: [Tutorial §12](docs/TUTORIAL.md#12-functions-as-values) · [LANGUAGE: Function values and receiver calls](docs/LANGUAGE.md#function-values-and-receiver-calls)

A generic function with one arity used alone becomes a function value:
`f` is `do(a, b): f(a, b) end`. Functions passed to other functions are
applied as ordinary values: `twice(f, x): f(f(x)) end`.

### Variadic methods

> Reference: [Tutorial §18](docs/TUTORIAL.md#18-array-patterns-and-extra-arguments) · [LANGUAGE: Variadic methods](docs/LANGUAGE.md#variadic-methods)

A last parameter `rest...` takes the remaining arguments as an array.

### Operators

> Reference: [LANGUAGE: Methods of operators](docs/LANGUAGE.md#methods-of-operators)

Operators are generic functions. Methods of operators belong to every module
and may be added from any file, but `export` before one is refused.

### F64 numbers

> Reference: [Tutorial §6](docs/TUTORIAL.md#6-whole-numbers-and-decimal-numbers) · [LANGUAGE: F64 numbers](docs/LANGUAGE.md#f64-numbers)

F64 arithmetic follows IEEE 754 for `+ - * /` and comparisons. `mod` is not
defined on F64. `abs(-0.0)` is `0.0`. Printing shows an infinity as `inf` and
NaN as `nan` in the test notation.

### Errors

> Reference: [LANGUAGE: Runs that stop](docs/LANGUAGE.md#runs-that-stop)

Division or remainder by zero, I64 overflow, an index outside an array, a call
no method takes, and a value of the wrong type are runs that stop without a
value. They are reported with file, line, column and status 1 (see
[Errors and run reports](#errors-and-run-reports)).

## Effects and handlers

> Reference: [Tutorial §13](docs/TUTORIAL.md#13-asking-for-a-value-effects) · [LANGUAGE: Effects and handlers](docs/LANGUAGE.md#effects-and-handlers) · [DESIGN: Effects](docs/DESIGN.md#effects)

Effects are declared with `effect` and performed with `Effect.op(...)`.
A `handle` block gives the arms that take them:

```mito
effect Reader: read() end
```

A handler with a state and a return arm:

```mito
handle expression with state := first:
  Reader.read(): resume(42)
  State.put(value): resumeWithState(0, value)
  return(value): (value, state)
end
```

- `resume(v)` continues the computation with `v`. A continuation may be
  resumed any number of times, or dropped.
- Handlers are deep: an operation that a handler does not take passes to the
  next outer handler.
- Nested handlers: the innermost handler with an arm for the operation takes it.
- Effects reach handlers in source order.
- Code that does not perform effects is translated directly, so pure code
  pays nothing for the effect system.
- `NoMatch` and `TypeError` are effects too: a failed match and a failed type
  check (`f(x) of I64:`, `x of T` in a field) are operations that a handler
  can take.

The machine has no effect primitives. The translation makes computations and
continuations into ordinary values, so the machine itself does not change.

### Green threads

> Reference: [LANGUAGE: Green threads](docs/LANGUAGE.md#green-threads)

`Thread` (with `fork()`, `yield()`, `finish()`), `spawn(work)` and
`threads(main)` are the green-thread names. A spawner continues before the
thread it spawns. `threads` takes a function. `--agents N` (1 to 256) sets the
number of agents that run reductions.

### Spread and gather

> Reference: [Tutorial §14](docs/TUTORIAL.md#14-every-possibility-spread-and-gather) · [LANGUAGE: Spread and gather](docs/LANGUAGE.md#spread-and-gather)

`spread` and `gather` make every alternative of a choice available. A handler
with a state around a gather sees the branches one after the other.

## Modules

> Reference: [LANGUAGE: Modules](docs/LANGUAGE.md#modules) · [DESIGN: Carried over from Mitos 1](docs/DESIGN.md#carried-over-from-mitos-1)

```mito
module geometry                  # first line; an imported file must have it
import "shapes.mito" as shapes   # after it, before the declarations
export abstract Shape            # private unless exported
export area(Circle(r)): 3 * r * r end
```

- An import names a file relative to the importing file's directory. Absolute
  paths are refused.
- A file is one module, known by its path. Imported twice, it is loaded once.
- An import cycle is an error at the closing import; the message names every
  file of the cycle.
- Two files may not use the same module name. At most 256 files, imported at
  most 64 deep.
- `alias.name` names an exported function, type or constructor of an imported
  module.
- Two methods of one function from different modules are refused when some
  arguments are taken by both and neither method is more specific.

## The prelude

> Reference: [LANGUAGE: The prelude](docs/LANGUAGE.md#the-prelude) · [Tutorial §16](docs/TUTORIAL.md#16-kinds-with-several-parameters-and-maps)

Every program and session sees the module `prelude` without an import.
`--no-prelude` leaves it out. The prelude is Mito source in
`src/prelude.c3`.

| Name | Takes | Gives |
|---|---|---|
| `Option` | `Some(value of T)`, `None` | an enum with a parameter: `Option of I64` |
| `List` | `Link(head of T, tail)`, `Empty` | an enum with a parameter, which can grow |
| `min`, `max` | two I64 or two F64 | the smaller, the larger |
| `abs` | an I64 or F64 | its distance from zero |
| `valueOr` | an Option and a value | the value in `Some`, or the given one for `None` |
| `Range` | `low to high` or `Range(low, high)` | the two inclusive ends |
| `forEach` | an Array, List or Range and `f` | calls `f` on each element and returns the count |
| `fold` | an Array, List or Range, a first value, and `f` | `f(accumulator, element)` from first to last |
| `sum` | an Array or List of numbers of one type, or a Range of I64s | their sum |
| `count` | an Array, List, Range or Map and a predicate | how many elements satisfy it |
| `any`, `all` | an Array, List or Range and a predicate | whether it holds for one or for all |
| `toList` | an Array, List or Range | a List of its elements in order |
| `reverse`, `take`, `drop`, `zip`, `flatMap` | collections | the usual list operations |

A program's method whose name and number of parameters equal a prelude
function's is added to it and does not hide it. The prelude's `min` also takes
a program's `min(a of Money, b of Money)`.

## Input, output and files

> Reference: [Tutorial §15](docs/TUTORIAL.md#15-writing-reading-and-files) · [LANGUAGE: Input and output](docs/LANGUAGE.md#input-and-output) · [LANGUAGE: Mutable cells](docs/LANGUAGE.md#mutable-cells) · [DESIGN: Input and output](docs/DESIGN.md#input-and-output)

Only the outermost handler acts on the outside world, on one thread: the run
command and the session. The prelude declares the effects:

```mito
export effect Console: print(value) readLine() end
export effect Files: read(path) write(path, value) end
export effect FileError: cannotRead(path, reason) cannotWrite(path, reason) end
```

- `Console.print(value)` writes a text as its characters and any other value
  as it is written in source, then a line end.
- `Console.readLine()` reads the next line of input.
- `Files.read(path)` and `Files.write(path, value)` perform file access; a
  failure is `FileError`.
- Output from `Console.print` appears before the final result, as it is performed.

## Foreign functions

> Reference: [Tutorial §21](docs/TUTORIAL.md#21-calling-and-mocking-foreign-functions) · [LANGUAGE: Foreign functions](docs/LANGUAGE.md#foreign-functions) · [DESIGN: Native libraries and embedding](docs/DESIGN.md#native-libraries-and-embedding)

Foreign declarations define effects. A native library is bound by name, and
an embedding application can register callbacks:

```mito
foreign pure library "m" as Math: sqrt(x of F64) of F64 end
foreign library "c" as Sys: strlen(value of CString) of CSize end

main():
  actual := Sys.strlen("mito")
  mocked := handle Sys.strlen("mito"):
    Sys.strlen(_): resume(100)
  end
  (Math.sqrt(81.0), actual, mocked)
end
```

This prints `(9.0, 4, 100)`. The `handle` block intercepts `Sys.strlen` and
resumes with `100`, so the native call is bypassed.

- `foreign library "name" as Alias` resolves C symbols in a shared library.
  Common names: `"m"` (libm), `"c"` (libc), `"self"` (the current process).
- `foreign host Name` resolves callbacks registered by an embedding application
  through [include/mito.h](include/mito.h).
- `symbol "name"` maps a Mito operation to a C symbol with a different name.
- `pure` records the intent that a function has no side effects.
- `handle Buffer closed by free` declares a generational handle; its live
  resources are closed at the end of the run.
- `--no-ffi` on a source, image or standalone run denies native calls through
  `ForeignError`.
- `mito bindgen header.h --library name --as Name` emits bindings from C
  prototypes.

The runtime uses MIR to generate and cache C-ABI call adapters.

The [FFI example](examples/ffi_math.mito) calls `libm` and `libc`. The
[SQLite demo](examples/sqlite_demo.mito) reads the library version and FTS5
compile option from the system's SQLite, then mocks one query to show the
enabled case:

```sh
scripts/capped.sh ./build/mito examples/sqlite_demo.mito
```

## Command line

> Reference: [LANGUAGE: The pieces](docs/LANGUAGE.md#the-pieces) · [LANGUAGE: Program images](docs/LANGUAGE.md#program-images)

| Command | Meaning |
|---|---|
| `mito FILE` | run a source file, or a program image (`.mitoimg`) |
| `mito` / `mito --repl` | start the session |
| `mito --term-repl` | the kernel's term REPL in test notation |
| `mito check FILE` | report every error of a program, status 1 if any |
| `mito format FILE` | print the formatted program |
| `mito format FILE --write` | rewrite the file |
| `mito format FILE --check` | exit 0 if formatted, 1 if not, 2 on failure |
| `mito build FILE -o OUT.mitoimg` | write a program image |
| `mito build FILE --executable -o OUT` | write a standalone executable |
| `mito bindgen HEADER --library NAME --as NAME` | generate bindings from C prototypes |
| `mito --help` / `mito --version` | usage and version |

Options:

- `--agents N`: run on N agents (threads), 1 to 256, default 1.
- `--no-prelude`: leave out the prelude.
- `--no-ffi`: deny foreign calls.
- `--stats`: write rule counts, interactions, reduction time and cells used to stderr.
- `--stats` on a program with array copies also reports the stored-array copy count.

## Program images and executables

> Reference: [LANGUAGE: Program images](docs/LANGUAGE.md#program-images) · [DESIGN: Standalone executables](docs/DESIGN.md#standalone-executables)

`mito build program.mito -o program.mitoimg` translates the program with its
imports and the prelude, encodes the call of `main()` into a net, and writes
both as an image. An image loads without translation or work per node, so
starting one is fast. Measured: loading the image of `test/programs/queens.mito`
takes about 0.5 ms, against about 200 ms to read and translate the source
(test build, one thread).

`mito build program.mito --executable -o output` copies the native runtime and
embeds the image. The result runs without a Mito install or a C compiler, and
loads any shared libraries declared by the program at run time. It targets the
platform of the build.

A damaged image is refused with the reason the machine gives.

## Checking and formatting

> Reference: [LANGUAGE: Checking](docs/LANGUAGE.md#checking) · [LANGUAGE: Formatting](docs/LANGUAGE.md#formatting)

`mito check program.mito` translates the program without running it and
prints every error with file, line and column. Syntax errors are reported per
declaration; type and method errors are collected in source order.

`mito format program.mito` prints the program in canonical layout. Before
output, the result is parsed again and must give the same tree and comments;
otherwise the command refuses. Layout rules:

- Parentheses appear only where the parser needs them.
- A body that is one expression stays on its head's line if it fits in 120 columns.
- Long tuples and argument lists put each item on its own line.
- Blank lines between declarations are kept.
- Comments are kept in place.

## The session (REPL)

> Reference: [LANGUAGE: The session](docs/LANGUAGE.md#the-session) · [Tutorial §22](docs/TUTORIAL.md#22-checking-building-and-working-interactively)

Start with `mito` or `mito --repl`, optionally with `--agents N` or
`--no-prelude`. A line is a definition (method, type, enum, import) or an
expression. An unfinished entry such as `fib(n of I64):` waits for more lines;
`:cancel` drops it.

- A method replaces the kept method with the same name and parameter patterns.
- `:defs` lists the kept definitions. `:reset` drops them all.
- `:limit N` sets the interaction limit for one reduction (default 10,000,000);
  `:limit` shows it.
- `Console.readLine()` reads the next line of session input.

## Errors and run reports

> Reference: [LANGUAGE: Runs that stop](docs/LANGUAGE.md#runs-that-stop) · [LANGUAGE: Questions for the owner](docs/LANGUAGE.md#questions-for-the-owner)

A run that stops without a value reports the first failing place in source
terms: the call with the argument types and the methods that exist, the
division by zero, the index outside an array, a value of the wrong type. The
message gives the file, line and column. Status is 1.

An operation no handler takes, `NoMatch` included, is printed with the place it
was performed. The machine keeps no source positions; the translation records
where each call, operation and array access was made, so a stopped node is
traced back to its place.

## C embedding

> Reference: [LANGUAGE: Embedding from C](docs/LANGUAGE.md#embedding-from-c) · [LANGUAGE: Generating bindings from C headers](docs/LANGUAGE.md#generating-bindings-from-c-headers) · [DESIGN: Native libraries and embedding](docs/DESIGN.md#native-libraries-and-embedding)

`libmito` builds the library for C hosts as `build/libmito.so` on Linux.
[include/mito.h](include/mito.h) is the C API, and
[examples/embed_c/main.c](examples/embed_c/main.c) registers a greeting callback
and evaluates a Mito program that calls it:

```sh
scripts/capped.sh c3c build libmito -O3
scripts/capped.sh cc -std=c99 -Iinclude examples/embed_c/main.c \
  -Lbuild -lmito -Wl,-rpath,'$ORIGIN' -o build/embed_c_demo
scripts/capped.sh ./build/embed_c_demo
```

The example prints `Hello, Mito!`. `$ORIGIN` tells the loader to find the
library beside the executable.

## Kernel notation

> Reference: [DESIGN: Machine](docs/DESIGN.md#machine) · [LANGUAGE: Methods, arms and the next method](docs/LANGUAGE.md#methods-arms-and-the-next-method)

The kernel's test notation is a term language for the machine. Examples:

| Written | Meaning |
|---|---|
| `λx.x y` | abstraction and application; `\` works in place of `λ` |
| `42`, `-7` | an I64 |
| `1.5`, `-2.0e-3`, `+inf.0`, `+nan.0` | an F64 |
| `(+ a b)` | an operation on two numbers, `+ - * / % = <` |
| `"a\"é\n"` | UTF-8 text with escapes |
| `($ a b)` | join of texts or numbers |
| `{8:1 a b}` | constructor with tag 1 of type 8, fields `a` and `b` |
| `[v f g]` | match on `v`: `f` for tag 0, `g` for tag 1 |
| `<0 a b>` | call of the generic function 0 with `a` and `b` |
| `#[1: a b]` | array with element type 1 and elements `a` and `b` |
| `(# v)`, `(@ v i)`, `(! v i x)` | length, element at `i`, array with `x` at `i` |

Run `mito --term-repl` to use this notation interactively.

## Repository layout

> Reference: [LANGUAGE: The pieces](docs/LANGUAGE.md#the-pieces) · [DESIGN: Build order](docs/DESIGN.md#build-order)

| Path | Contents |
|---|---|
| `src/` | the kernel and the language: lexer, parser, translation, effects, reducer, JIT, FFI, prelude, session, CLI commands |
| `cli/main.c3` | the `mito` command |
| `include/mito.h` | the C API |
| `csource/` | C bridge to MIR and FFI |
| `lib/mir/` | vendored MIR code generator |
| `lib/mpc.c3l/` | parser-combinator library for C3 |
| `examples/` | small programs: shapes, patterns, factorial, FFI, SQLite, C embedding |
| `test/` | C3 tests, `test/programs/` whole programs with expected output, `test/modules/` module fixtures |
| `docs/` | [LANGUAGE.md](docs/LANGUAGE.md), [TUTORIAL.md](docs/TUTORIAL.md), [DESIGN.md](docs/DESIGN.md) |
| `scripts/` | `capped.sh` (resource-limited runner), `bench.sh` |

## Tests and CI

> Reference: [LANGUAGE: The pieces](docs/LANGUAGE.md#the-pieces) · [Tutorial](docs/TUTORIAL.md)

- `scripts/capped.sh c3c test` runs the test suite.
- `test/reduction_test.c3` compares the machine with the substitution reducer
  on random programs.
- `test/random_programs_test.c3` generates 3,000 random programs and checks
  that the machine, agents and the substitution reducer agree, and that
  printing a tree as source parses back to the same tree.
- `test/programs_test.c3` runs the programs in `test/programs/` from source
  and images, on one thread and on several agents.
- `test/tutorial_test.c3` runs every program in the tutorial and compares its
  output with the text under it.

CI ([workflow](.github/workflows/ci.yml)) builds with `-O3`, runs `c3c test`,
and checks examples and test programs for translation and formatting. The
ThreadSanitizer job runs weekly and on manual dispatch.

Parallel tests use at most half the cores:
`MITO_CORES=$(( $(nproc) / 2 )) scripts/capped.sh c3c test`.

## Build requirements

> Reference: [LANGUAGE: Questions for the owner](docs/LANGUAGE.md#questions-for-the-owner) · [DESIGN: Standalone executables](docs/DESIGN.md#standalone-executables)

- C3 0.8.2 or 0.8.4 (CI uses 0.8.4)
- A C compiler (for the bridge and for the C embedding example)
- `libdl` is linked
- MIR is vendored in `lib/mir`; no separate install is needed

`MITO_MEMORY` sets the memory cap for `scripts/capped.sh`: 2G by default, at
most 16G per job.
