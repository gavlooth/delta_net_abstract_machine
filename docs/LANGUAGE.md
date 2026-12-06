# Mito on the machine now

The language the machine runs today, from source to standalone executables.
See [DESIGN.md](DESIGN.md) for the machine design.

```sh
scripts/capped.sh c3c build -O3
scripts/capped.sh ./build/mito --help
scripts/capped.sh ./build/mito --version
scripts/capped.sh ./build/mito examples/shapes.mito --agents 2 --stats
scripts/capped.sh ./build/mito examples/fact.mito --no-prelude
scripts/capped.sh ./build/mito --repl --agents 2
scripts/capped.sh ./build/mito check examples/shapes.mito
scripts/capped.sh ./build/mito format examples/shapes.mito --check
```

`--help` (`-h`) shows the command forms and `--version` (`-V`) prints the
version. Source and image runs accept `--agents N` from 1 to 256, with 1 by
default. `--stats` writes rule counts, total interactions, reduction time and
cells used to stderr, with the stored-array copy count when there are copies.
`--no-ffi` denies foreign calls that reach the runtime. See [Foreign functions](#foreign-functions).

A program is a file of declarations such as `abstract`, `type`, `enum`,
`effect`, `foreign library`, and methods, after an optional `module name`
line and `import` lines. Running it
reduces `main()` of that file and prints its value: `42`, `1.5`, `True`, `Some(3)`,
`Red`, `(3, 4)`, `Array(I64, 1 2 3)`, or `a Function`; a text that is the
whole result is printed as its characters (below). What the program writes
with `Console.print` comes before it, as it is performed ("Input and output"
below). An operation that no handler takes, NoMatch included, is printed as
an error with the place it was performed, and the program ends with status 1.
A result that is not a value (a call no method takes, a division by zero) is
reported in words, with its place when it is known (below), with status 1
too. Errors name the file, the line and the column.

## Runs that stop

A run stops without a value at a node no rule takes. The run command and the
session find the first such node the result waits for, innermost first
(`src/report.c3`), and say what it is:

- a call no method takes: the function, the argument values with their
  types, and the methods there are, each with its place;
- an ambiguous call: the arguments and the methods that take them with none
  more specific, each with its place;
- division or remainder by zero, an I64 result that does not fit, an F64
  result too large, the negation of the least I64;
- an operation on mixed or wrong types: the operator as written (`>` stays
  `>`, though it is made into `<`) and both values with their types; `mod` on
  F64s; minus before one operand on what is not a number;
- an index outside an array (index and length), `at` or `with` on what is
  not an array, an index of `at` or `with` that is not an I64, `length` on
  what is neither an array nor a text, a join of a part that is not a text or
  a number;
- a function value given more arguments than it has parameters, and the
  application of what is not a function;
- a value that must have a type and does not (`not 3`: a Bool is needed).

These are reports, not effects; whether some should be (as NoMatch and
TypeError are) is a question for the owner below.

The machine's nodes carry no source positions, and giving them one would
cost a cell or a rule per call. So the translation records, for each place
where it makes a call, an operation, an `at`, a `length`, a `with`, a join or an
application, what it made and which of its first two operands are written
numbers or texts (run sites), and each machine method keeps the place of the
first source method it is made of. A stopped node is put back to the places
that could have made it: the same function or operation, with the same
written operands, and only those that match the most written operands, so
`x / 0` rules out `a / b`. One place is given before the message, as for an
operation no handler takes; two or three are listed after it; with more, the
report has none. The prelude's places count too: `at(items, i)` in a
function of the program and the prelude's `at`s look the same to the report.
From an image, the run sites and method places come from the program's names in it.

## The pieces

- `src/lexer.c3`: tokens with their line, column and whether a space or a line
  start comes before them.
- `src/parser.c3` parses by recursive descent with precedence climbing.
  `src/syntax.c3` defines the syntax tree, one array of nodes for the source
  files and prelude. Each node knows its file and indexes its children.
- `src/translate.c3` and the `translate_*.c3` files translate types and
  generic functions into `Definitions`, and method bodies into the terms
  of `src/term.c3`. The translator parses once and settles which code can
  perform effects before encoding bodies. The terms also go to the
  substitution reducer in the tests. The kernel's term parser uses
  recursive descent.
- `src/effects.c3`, `src/effects_cps.c3`, and `src/effects_handlers.c3`
  translate effects and handlers.
- `src/outside.c3` performs Console, Files, Cells, and foreign calls that
  reach the run loop. `src/ffi.c3` and `csource/ffi_mir.c` implement the
  boundary to native functions.
- `src/prelude.c3`: the prelude, Mito source every program sees (below).
- `src/run_file.c3` runs source files, images, and standalone executables.
- `src/report.c3`: the report of a run that stops without a value (above).
- `src/image_program.c3`: `mito build`, program images from source (below).
- `src/printer.c3`: a syntax tree written back as Mito source, which parses
  to the same tree, with the comments of its file; `src/format.c3`:
  `mito format` on it (below).
- `src/check.c3`: `mito check`, every error of a program (below).
- `src/session.c3`: the session of `mito` and `mito --repl`. The kernel's REPL
  in its test notation stays reachable as `mito --term-repl`.
- `test/programs/` contains n-queens, an evaluator with errors as effects,
  merge sort, a sieve, and an inventory showcase with green threads and
  outside-world effects. `test/programs_test.c3` compares their output
  from source and images on one thread and on several agents.
- `test/random_programs_test.c3`: 3,000 random programs, one per seed, with
  typed and pattern parameters, guards, the forms of match, tuples, arrays,
  texts, F64s, function values, bindings and handlers that resume zero, one
  or two times; each is reduced on one thread, on agents and by substitution,
  which must agree, and its tree printed as source must parse to the same
  tree. It found one fault of the translation: the element type of
  `Array(I64, ...)` was taken for a value in code that performs.
- `docs/TUTORIAL.md`: Mito from the start for a reader with mathematics and
  no programming; `test/tutorial_test.c3` runs every program in it and
  compares what it prints with the result written under it.

## Program images

`mito build program.mito -o program.mitoimg [--no-prelude]` translates the
program with the files it imports and the prelude, encodes the call of
`main()` into a net, and writes the Definitions and that net as an image
(`src/image.c3`, the machine's format). `mito program.mitoimg [--agents N]`
loads it, with no translation and no work per node, reduces it and prints the
value as from source; a damaged image is refused with the reason the machine
gives (`image_fault_message`).

Printing a value needs more than Definitions: the constructors with their
names, field counts and field names (Definitions keeps a constructor's type
and tag, not its name), which constructors the translation added (a Range
prints as `1 to 9`), the type of computations, the places where operations
are performed, for the message of an operation that no handler takes, the
run sites and method places, for the report of a run that stops, and which
requests are the operations of Console, Files, and Cells the run command
performs. This section also stores foreign declarations and symbol names.
The runtime resolves those symbols when calls reach the outside-world loop.
These are the program's names, written as text (`src/image_program.c3`) in
the image's extra section, after the net, which the machine keeps without reading
it and covers with a checksum like every other section (`write_image` and
`load_image` take and give it as bytes). So one file is the whole program. An
image without names (written by the machine alone) is refused with its own
reason, and so are names that do not read.

Start-up of `test/programs/queens.mito` (test build, one thread): reading,
translating and encoding the source takes about 200 ms, loading its image
about 0.5 ms.

`mito build program.mito --executable -o output` copies the native Mito
runtime and embeds the translated image. Run `output` directly with the
same `--agents`, `--no-ffi`, and `--stats` options as an image. The binary
targets the build's platform, needs no separate Mito install or C compiler,
and still loads any shared libraries declared by the program at runtime.

## Formatting

`mito format program.mito` prints the program as `SyntaxTree.to_source`
writes it; `--write` replaces the file instead (and leaves it alone when
nothing changes). Before either, the result is parsed again and must give the
same tree and the same comments; if it did not, the command would refuse
rather than show it. A file that does not parse is refused with the error.
`--check` leaves the file alone and returns 0 if its layout matches, 1 if
formatting would change it, or 2 if the command cannot format it.

The layout:

- An operand is in parentheses only where the parser would read it
  otherwise: by precedence and grouping to the left, comparisons that do not
  chain, `not` (which takes a comparison), a minus before a number (`-(1)`,
  as `-1` is a number), and a left operand of `or` that ends with a pattern
  after `matches`, which would take the `or` as an alternative.
- A body that is one expression stays on the line of its head when it fits
  in 120 columns (`f(x): x * x end`, `0: 1` in a match, `do(n): n end`);
  otherwise bindings, statements, and the result go on lines of their own,
  two spaces a level.
- A tuple or an argument list that does not fit puts each item after the
  first on a line of its own, one level in, except a last function value or
  match, which starts on the line of the items before it (`fold(xs, 0,
  do(n, x):`). Elements separated by spaces go one a line, and so do the
  fields, constructors and operations of a long declaration.
- A blank line between declarations stays, and so does its absence.

The tree has no comments, so the lexer keeps them beside it
(`SyntaxTree.comments`, with line and column). A comment goes on a line of
its own before the first node that starts a line after it; a comment after
code goes at the end of the line that code is printed on, before the next
node. A body, a list or a declaration with a comment inside is not put on
one line. Blank lines around a group of comments stay; blank lines inside
bodies do not.

The examples, the test programs, the module fixtures and the prelude are
written as `mito format` writes them, which `test/printer_test.c3` checks.
Formatting changed two of them, and neither reads worse: in
`examples/shapes.mito` the continuation of a tuple moved by one space, and in
`test/modules/uses_geometry.mito` the elements of a long array went one a
line.

## Checking

`mito check program.mito [--no-prelude]` translates the program and the
files it imports, the prelude too, without running it, and prints every
error it finds, one a line with file, line and column, in the order of the
files and of the source; the status is 1 when there is one, 0 otherwise.

- The parser goes on after a syntax error at the next declaration: the next
  line that begins in the first column with something other than `end`.
  What lies between is skipped, so an error there is not seen, and a
  declaration missing its `end` takes the lines up to the next one. A file
  with a syntax error is not translated, and the files it imports are not
  read, as its tree is not whole: the errors given are the parser's in it.
- In a program that parses, the translation goes on after an error at the
  next machine method (a method and the methods of the same parameter types),
  and after the check of `spread` in `main()`; an error in the declarations
  of types and functions stops it, as what comes after depends on them. A
  method's arms are translated again in the body of each more specific
  method, so an error in them is found more than once; it is given once.

`mito program.mito` and the session still stop at the first error.

## The session

A line is a definition (a method, a type, an enum, an import) or an
expression, which may have bindings or statements before it. An entry that
is not complete yet (`fib(n of I64):`) waits for the next line, and `:cancel`
drops it. The session keeps the definitions: a method replaces the kept method
of the same function with the same parameter patterns and guard, a type or an
enum the kept one of its name, an import the kept import of its alias. Every
entry is translated together with the kept definitions, as one module without
a name whose imports are relative to the working directory; when that fails,
the error is printed with its line and column in the entry, and nothing of the
entry is kept. A method after one of the same parameter types that takes
every argument never runs: enter `fact(0): 1 end fact(n): n * fact(n - 1) end`
on one line. A function whose arms can all fail is kept and performs NoMatch
when they do.
An expression is reduced with the kept definitions and its value printed;
what it writes with Console comes first, and `Console.readLine()` reads the
next line of the session's input ("Input and output"). `:defs` lists the
definitions. `:reset` drops all kept definitions. `:limit N` sets the
interaction limit for a reduction, initially 10,000,000. `:limit` shows the
current setting. Start the session with `mito` or `mito --repl`, optionally
with `--agents N` or `--no-prelude`.

## What is translated

| Source | Machine |
|---|---|
| `42`, `-7`, `True`, `False` | number, Bool constructor |
| `1.5`, `-0.25`, `2.5e-3`, `1e6` | F64 number (below) |
| `"a\tb"`, `text(a, b, ...)`, `length(t)` | text, the machine's join of texts and numbers, its length node (below) |
| `a + b`, `-`, `*`, `/`, `a mod b`, `=`, `<` | operation nodes; calls when the operator has methods (below) |
| `a > b`, `a <= b`, `a >= b` | `<` with the operands swapped, and a match on the Bool for `<=` and `>=` |
| `-x` | `0 - x` for an I64, `-1.0 * x` for an F64; when the type is not known, a call of the added function `negate`, or of the program's methods of minus before one operand |
| `a and b`, `a or b`, `not a` | a match on the Bool; the right side is an arm, so it is not reduced when the left side decides |
| `x := v` then the rest of the block | `(λx.rest) v` |
| `(x, y) := v` then the rest of the block | a match of `v` with one arm, the tuple pattern, whose body is the rest |
| `v` on its own before the result, or `_ := v` | evaluates `v` and discards its value before continuing |
| `f(a, b)` for a generic function | a call node, which selects the method by the argument types |
| `f(a, b)` for a local name | applications, one per argument |
| `f` alone, a generic function with one arity | `do(a, b): f(a, b) end` |
| `do(a, b): body end`, `do(a of I64) of I64: a + 1 end` | abstractions with optional parameter and result checks |
| `Point(1, 2)`, `None`, `None()` | constructor |
| `Point(y := 2, x := 1)`, `Point(1, y := 2)` | constructor, the named values put at their fields' positions |
| `(3, 4)`, `(1, 2, 3)` | constructor of the tuple type of that size (below) |
| `1 to 9` | construction of a `Range`, with fields `low` and `high` |
| `v.field`, `v.f(x)` | field selection and a receiver-first call `f(v, x)` |
| `I64`, `typeOf(v)` as values | type values, resolved from the name or from the runtime type of `v` |
| `Array(I64, 2 3 4)`, `Array(I64)`, `Array(2 3 4)` | array; numbers only go to the array store |
| `length(a)`, `at(a, i)` | length and at nodes |
| `with(a, i, v)` | an update node: the array with `v` at `i`, written where it is when nothing else refers to it ("Changing an element") |
| `chain v: f, g(x) end` | `g(f(v), x)` |
| `abstract A is B`, `type T is A: x y end`, `enum E is A: C(x) D end` | type table entries; a `type` has one constructor named like the type |
| `type Box of T: value of T end`, `Box of I64`, `Array of I64` | a type that takes a parameter, and one type table entry per instance the program names (below) |
| `match`, `match (a, b)`, `match:`, method parameters | see below |
| `(cond : value or fallback)` | a subjectless match with a final fallback |
| `effect`, `Effect.op(...)`, `handle`, `resume`, `f(x) of T`, `x of T` in a type | see "Effects and handlers" |

A function without parameters, such as `main()`, becomes a machine function
with one parameter of type Any, and its calls pass 0, since a machine function
has at least one parameter.

### Methods, arms and the next method

All methods of one function (one name and one number of parameters) that have
the same parameter types become one machine method. A constructor pattern
counts as its type, `x of T` as `T`; a literal as its type (`0` as I64, `1.5`
as F64, `"a"` as Text, `True` as Bool); a comparison, a name, `_` and a guard
count as Any (rule 1 of "Which arm runs"). The literal's value plays no part in
choosing the method: it is tested as an arm, in source order. `p or q` counts
as the most specific type both share. So `fact(0)` and `fact(n)` are a method
for I64, whose arm tests `n = 0` without a type test, and a method for Any,
which it falls to.

The body of a machine method tries its source methods' arms in source order
(rule 2), and when they all fail, the arms of the next most specific method
(rule 3), and so on. The next method does not depend on the arguments: every
method that accepts arguments the selected method accepts has parameter types
that the selected method's are subtypes of, so the next one is the most
specific of those, known when the program is translated. Its arms are copied
into the failing branch; the parameter types the selected method guarantees
are known there, so tests they settle are left out.

When all arms can fail and no method follows, NoMatch is performed (rule 4):
the arms that cannot match end in `NoMatch.noMatch(Array(arguments))`, which a
handler can take like any operation, and which the run command reports with
the method and the arguments when none does. The same holds for a `match`
without a last arm that takes every value, and for `(x, y) := v` with a pattern
that can fail. An arm that can never run because the arms above take
everything it takes is refused.

### Statements in blocks

The last expression in a block supplies its result. An earlier expression
on its own is a statement. Write `Console.print("hi")` on a line before
the result to print and discard the text that `Console.print` returns.
`_ := Console.print("hi")` makes the discard explicit. In both forms, the
expression runs to a value before the block continues.

### Piecewise conditionals

`(x < 0 : -1 or x = 0 : 0 or 1)` tests the conditions in order and evaluates
the value for the first true condition. A final fallback expression is
required and runs if every condition is false. A condition can perform an
effect when tested. Unselected values and later conditions are skipped,
including any effects they contain.

Conditions have full expression precedence, as in
`(a = 1 or b = 2 : "yes" or "no")`. An `or` after a branch value separates
that value from the next condition or the fallback. Parenthesize a branch
value that uses boolean `or`, as in `(flag : (left or right) or False)`.
Use the same grouping for a branch value with `or` between patterns.

A condition with `matches` can bind names for later `and` operands and for
its branch value. For example,
`(stock.find("pens") matches Some(n) : n or 0)` returns `n` when the lookup
finds a value, then falls back to `0` for a missing key.
Group a `matches` test before a boolean `or` to distinguish it from a
pattern alternative.

### Function values and receiver calls

`do(n of I64) of I64: n + 1 end` checks the argument before running the
body and checks the result before returning it. An annotation is optional
on each parameter and on the result. A failed runtime check performs
`TypeError.typeError(value)`. A handler can resume with a replacement for
the failed argument or result.

`v.field` selects the named field from the receiver's constructor. The same
expression can select a field shared by several constructor types. A missing
field stops the run and reports the receiver and its type.
`v.f(x, y)` calls `f(v, x, y)`, with the receiver evaluated first. In
`geo.area(p)` and `Console.print(x)`, the prefix names a module alias or
an effect.

### Chains

`chain` passes a value through a series of steps. Write steps on separate
lines or separate them with commas, as in
`chain inventory: .stock, find(sku), valueOr(0) end`.

| Step | With incoming value `v` |
|---|---|
| `.stock` | `v.stock` |
| `find(sku)` | `find(v, sku)` |
| `Some` | `Some(v)` |
| `Console.print` | `Console.print(v)` |
| `Cells.write(slot, _ + 1)` | `Cells.write(slot, v + 1)` |

Function, constructor, and effect steps put the incoming value first by
default. A step with `_` in its arguments uses the written positions
instead. The incoming value is evaluated once even if the step uses `_`
more than once. Each effect runs in order, and its answer passes to the
next step. The final step supplies the chain's result.

### Variadic methods

The final parameter of a method can be `rest...`. The name receives an
array of the trailing arguments, empty when none follow. For example,
`total(first, rest...): first + sum(rest) end` accepts both `total(4)` and
`total(4, 5, 6)`.

At a call, a fixed-arity function with the requested number of arguments
takes priority. Otherwise Mito picks the visible variadic function with
the longest required prefix that fits, then uses ordinary method dispatch
on the packed arguments. Array patterns and call arguments have fixed
syntax, so `Array(first, rest...)` and `f(xs...)` are refused.

### Patterns

Patterns become tests on variables of the term:

- `0`, `-3`, `1.5`: `(= s 0)`, then a match on the Bool, after the type test
  of the literal's type (I64 or F64) when the subject is not known to have it.
  `True`, `False`: a match.
- `Some(x)`, `None`: a match node with one arm per constructor of the type; the
  arms bind the fields. A later arm on the same subject reuses that match.
- `< e`, `<= e`, `> e`, `>= e`, `= e`, `in a to b`: comparisons, then a match.
  When `e` (or both ends) is known to be an I64 or an F64, the subject must be
  of that type too, tested as a literal is; a subject of another type does
  not match, where comparing it would leave an unreduced operation (an I64
  with an F64) or a call no method takes.
  `in r`, where `r` is a range value, is a match on `r` (after `as Range`
  unless `r` is known to be a range) whose one arm compares the subject with
  the two ends; `in a to b` written out builds no range.
- `x of T`, `_ of T`: the type test below.
- `p or q`: two arms with the same body. `p as x`: `x` names the subject too.
- `(p, q)`: the tuple of that size, its parts taken apart as the fields of a
  constructor are. As the whole arm of a `match (a, b)`, the outer tuple is
  one test per subject instead, and no tuple is built; such tuples may be
  joined by `or`.
- `Array()`, `Array(p)`, `Array(p, q)`: arrays of exactly zero, one, or two
  elements. Each comma-separated part is a pattern and can itself contain
  patterns, as in `Array(Some(n), _)`. To construct an empty array, supply
  its element type, as in `Array(I64)`.
- `when c`: after the patterns, a match on `c`; when it is False, the next arm.
- `value matches pattern`: a Bool, translated as a match of the value with two
  arms, the pattern (giving True, or the rest of the conjunction) and `_`
  (giving False). The names the pattern binds are in scope for the conjuncts
  after it in a chain of `and`s, so in `when o matches Some(v) and v > 10` the
  guard can use `v`; they are not in scope in the arm's body, nor after `or`
  or `not`. `matches` has the precedence of a comparison and takes a whole
  pattern, `or` included: `x matches 0 or 1` tests both; write
  `(x matches 0) or y` for the Bool `or`.

A test that needs a type the subject is not known to have first calls `is T`,
a function the translation adds with the methods `is T(T)` (True) and
`is T(Any)` (False); dispatch is the machine's only type test. When no later
arm could take a value of another type (all of them need a `T` there, as in
`match option: Some(v): v  None: 0 end`), the translation calls `as T` instead,
whose one method `as T(T)` gives its argument: a value of another type is then
a call that no method takes, as any call with wrong argument types is. A
parameter of type `T`, a value made by a constructor of `T`, or a number from
an operation is known to have its type, and needs no test.

### Methods of operators

The operator stands between its two parameters, each a name, `_`, or a
pattern in parentheses; minus before one operand is written before its
parameter in parentheses:

```mito
(Vector(ax, ay)) + (Vector(bx, by)): Vector(ax + bx, ay + by) end
(v of Vector) * k: ... end
-(Vector(x, y)): Vector(-x, -y) end
(a of Color) = (b of Color): rank(a) = rank(b) end
```

`+ - * / mod = <` and minus before one operand can get methods; `>`, `<=` and
`>=` stay derived from `<`, and `and`, `or`, `not` cannot get methods. An
operator with no method in the program translates to the operation node, as
before. Once the program gives it a method, it becomes a generic function
named by its sign that also has built-in methods for (I64, I64) and (F64,
F64) (I64 and F64 for minus before one operand; (I64, I64) only for `mod`)
whose body is the operation node; a method of the program for exactly those
types is refused. A use whose operands are both known to be numbers of one
type (numbers, results of operations on numbers, parameters `of I64`) still
translates to the operation node; any other use is a call, whose result is
not known to be a Bool, so a condition or a comparison pattern on it goes
through `as Bool`.

### Types as values

With the prelude, a bare type name such as `I64` or `Point` can be a value
of type `Type of I64` or `Type of Point`. `typeOf(v)` selects the type value
for the runtime type of `v`. Type values compare with `=`. A source run
prints a type value by name, and a run from an image currently prints its
constructor form, such as `Type(7)` for `I64`. Methods can dispatch on type
values. For example, `zeroOf(t of Type of I64): 0 end` and
`zeroOf(t of Type of F64): 0.0 end` select different zeros.

### Types that take parameters

```mito
type Box of T: value of T end
describe(b of Box of I64): "a box of a whole number" end
describe(b of Box of Number): "a box of a number" end
describe(b of Box of T): "some other box" end

type Pair of (A, B): first of A second of B end
kind(p of Pair of (I64, Text)): 1 end
kind(p of Pair of (Number, B)): 2 end
kind(p of Pair of (A, B)): 3 end
```

A `type` or an `enum` takes parameters, each a capital letter that names no
type, written after its name: `of T`, or `of (A, B)` for several; a field
whose type is a parameter (`value of T`) is a parameter field of that
parameter. `Box of I64` and `Pair of (I64, Text)` name instances. They are
written where a type is: in a parameter (`b of Box of I64`), a pattern (`_ of
Pair of (A, Text)`), a result type and a field's type, and nest: `Option of
Option of I64` is `Option of (Option of I64)`, `Box of (I64)` is `Box of I64`.
`Array` takes a parameter too. An argument that is one capital letter naming
no type is a type variable and stands for Any at its place: `Box of T` and
`Pair of (A, B)` are the types themselves, `Pair of (I64, B)` is the instance
`Pair of (I64, Any)`. An instance whose arguments are all Any is the type
itself. An abstract type, an effect and a parent take no parameter, and a
type given another number of arguments than it takes is refused.

Each instance the program names is a type of its own in the type table,
added when the program is translated, whose parent is its type. An instance
is a subtype of another of its type when each argument is a subtype of the
other's at the same place: values are immutable, so a `Box of I64` is a `Box
of Number`, and a `Pair of (I64, Text)` is a `Pair of (Number, B)`. For every
two named instances of one type that are not subtypes of each other, the
instance of the meets of their arguments is added when each pair has one:
`Pair of (I64, Text)` for `Pair of (Number, Text)` and `Pair of (I64, B)`.
So the instances a value fits always have one most specific among them.

A type variable written more than once in a method's head means one type,
checked where the method is selected. Written as whole types only
(`same(a of T, b of T)`), the arguments must be of one type exactly. Written
among an instance's arguments (`holds(b of Box of T, x of T)`), it stands for
that argument of the value's instance, the same at every such place, and an
argument where it is the whole type must be of it; a value of the type itself
(no named instance fits it) leaves the variable open, and the position counts
as one with a method for an instance, so a value made without its instance
finds it there. A method with a variable is more specific than one with the
same parameter types without it, and `same(a of I64, b of I64)` is more
specific than `same(a of T, b of T)`, as I64 has no subtype. A variable
written once, alone (`identity(x of T) of T`), is Any. Cost per call: none
for a function without such a method or a method for an instance (its
selection is compiled apart); for one with, a few reads of the type table per
variable. Variables in constructor patterns and result types are not
checked.

A value is of the instance for the types of its parameter fields: `Box(5)`
is a `Box of I64` when the program names that instance, a `Box of Number`
when it names only that one, and a `Box` when it names neither. A parameter
that no field of a constructor has is Any in its values' instances: `None`
and `Empty` are an `Option` and a `List`, which methods for `Option` and
`Option of T` take and a method for `Option of I64` does not, and `Ok(5)` of
`enum Result of (T, E): Ok(value of T) Error(reason of E) end` is at most a
`Result of (I64, E)`, which a method for `Result of (I64, Text)` does not
take. With several parameter fields of one parameter, the argument is the
common type of their types. A field whose type has a type variable as
argument (`tail of List of T`) is checked against the type (`List`).

Making a value reduces none of its fields, whatever instances the program
names. When the translation knows the types of the parameter fields
(`Box(5)`, `Box(n + 1)`), the value is made as a value of that instance.
Otherwise (`Box(f(x))`, or a parameter's value, whose type the term alone
does not show) it is made without its instance, as a value of the type itself,
and the instance is found where it is asked for, as `f(x of I64)` reduces
`x`: by a call of a function that has a method for an instance of the type at
that argument, and by a type test for an instance. There the argument goes
first to `instance of Box`, a function the translation adds: a value made
without its instance is taken apart, its parameter fields go to `instance of
Box(...)`, which has one method per instance and so reduces them as far as
their type shows, and the value is made again of its instance; any other
value is given as it is. A function without such a method never reduces a
field. So with `loop(x): loop(x) end` and `ignore(o of Option): 0 end`,
`ignore(Some(loop(1)))` gives 0 whether or not the program names `Option of
I64`, and `size(Some(loop(1)))` never ends when `size` has a method for
`Option of I64`.

The call gets the value made again; the value outside it stays without its
instance, so the next call that asks finds it again, from a field reduced
once. Measured (test `making_a_value_reduces_no_field_whatever_instances_the_program_names`,
at 1,000 and at 100,000 turns, in a net of constant size): making
`Some(id(n))` in a loop takes 15 rules a turn with and without `Option of
I64` named. A call of `size`, which has a method for `Option of I64` beside
one for `Option`, takes per call, beyond the same loop where `size` has only
the method for `Option`: 11 rules for a new `Some(id(n))` each call (the
reduction of `id(n)` included, which the loop without the method never
does), 10 for one `Some(id(7))` made before the loop and passed to every
call, and 4 for a `Some(7)` passed the same way, whose instance is known but
not from the parameter that holds it. An argument whose term shows its
instance (`size(Some(7))`) goes to `size` directly and costs nothing more.

What follows from finding the instance only where it is asked for:

- A field whose type is an instance (`inner of Option of I64` in a type) is
  checked when the value is made, as every field with a type is, and the
  check finds the instance, so making that value reduces the parameter field
  of that field's value. A result type `f(x) of Option of I64` is checked
  the same way when the method gives its result.
- `x of Option of I64` in a pattern of an arm, of a `match` or of `matches`
  is a type test for the instance, which reduces the parameter field. A name
  bound by `is` keeps the value as it was made, which a later call finds the
  instance of again; `as` gives the value made again.
- An array's element type is the one the machine computes from the types its
  elements have once they are reduced. A value made without its instance has
  the type itself, so `Array(Some(id(1)))` is an `Array of Option`, where
  `Array(Some(1))` is an `Array of Option of I64` when the program names that
  instance; a method for `Array of Option of I64` takes the second and not the
  first. Finding the instances of the elements would reduce the field of every
  element when the array is made, or at every call that asks for the array's
  instance; neither is done.
- A value prints as before, by its constructors and fields; an array prints
  its element type, so the array above prints as `Array(Option, Some(1))`.
- In a run report, an argument shows the type it has: the type itself for a
  value made without its instance and given to a function without a method
  for an instance (`no method of f takes (Some(1) (Option))`), its instance
  when the function has such a method. `no arm of f(...) takes` names the
  parameter types of the method that failed, as before.
- Images hold the added functions like any other; the image format does not
  change. The session translates each entry with the kept definitions, so a
  method for an instance added later applies to the calls translated with it.
- The substitution reducer runs the same methods, the added ones included,
  and the random programs test compares it with the machine on one thread and
  on agents on programs that give boxes made without their instance to methods
  for an instance.

An array is of the instance of Array for its element type, found the same
way: `Array(1 2)` is an `Array of I64` when the program names that instance,
`Array(1 2.5)` (element type Number) an `Array of Number`, and an array whose
element type has no named instance among its ancestors an `Array`. The
element type is already in the array, so this costs nothing when the array
is made, and dispatch reads one entry of the type table.

Limits: the type table holds at most 65536 types, instances and the meets
added for them included (type indexes are 16 bits); a type takes at most 26
parameters (one capital letter each); an instance is never invariant (`Box
of Number` takes a `Box of I64`); selecting among methods for instances
costs about twice a selection among plain types (52 against 26 ns for 4
methods, measured); an element type in `Array(...)` is a type without
argument, so an array of `Option of I64`s prints as `Array(Option of I64,
Some(1))`, which cannot be read back as source. A whole-type variable
(`same(a of T, b of T)`) compares the types the arguments have, so a value
made without its instance is of the type itself there.

### Changing an element

`with(array, index, value)` gives the array with `value` as its element at
`index`, counting from 0. It is a value, not a cell: the array it was given
is not changed, and a name that holds it still sees the old element.

```mito
main():
  a := Array(1 2 3)
  b := with(a, 0, 9)
  (a, b)
end
```

gives `(Array(I64, 1 2 3), Array(I64, 9 2 3))`.

- `with` is built in like `length` and `at`: it takes three arguments, which
  `mito check` reports otherwise, and cannot get methods. It stays a word of
  `handle ... with state := ...` too; after the handled expression, `with`
  followed by a name and `:=` is the handler's state.
- The machine's update node takes the index, then the value, then the array,
  each once it is a value; the value is reduced to a value before it is put
  in, as an element of `Array(...)` is, so `with(a, 0, f())` reduces `f()`
  even when nothing reads that element.
- The element type of the result is the most specific type that the array's
  element type and the value's type share, as `Array(...)` finds one for its
  elements: `with(Array(1 2), 0, 2.5)` is `Array(Number, 2.5 2)` and
  `with(Array(1 2), 1, "two")` is `Array(Any, 1 "two")`. It never becomes
  narrower again: an array does not record whether its element type was
  written, and finding the type its elements share would read every element.
- An index outside the array, an index that is not an I64, or a first
  argument that is not an array (a text included, as for `at`) stops the run
  where `at` would, and the report names `with`.
- What it costs. An array of numbers of one type, or of constructors without
  fields, lives in the store. When the update's reference to it is the only
  one, the machine writes the word where the array is: one rule after taking
  the operands, whatever the length. When another reference is alive, such as
  a name used again after the `with` or the array kept in another value, it
  copies the words first, a copy of the whole array for each such `with`;
  `mito '<term>'` lists those copies as the rule
  `STORED_ARRAY_COPIED_FOR_UPDATE`, and the term REPL says how many arrays
  it copied. An array of other values is a node array: the value takes the
  element's place and the old element is erased, in one rule. A value that is
  not a number of the stored array's type or a constructor without fields
  turns a stored array into a node array of one node per element, in one rule,
  whatever its length: an array node keeps the upper 16 bits of its element
  count in its header's tag, so it is not held to 65535 elements as other
  nodes are. Writing `Array(...)` of more than 65535 elements that are not all
  numbers of one type still stops the machine (the construction node has a
  16-bit arity), where the substitution reducer gives the array.
- On several agents the result is the same: the update writes in place only
  while it holds the array's only reference under its lock, and no rule can
  make a second reference to the array without that lock
  (`ArrayStore.has_one_reference` in `src/array_store.c3`).
- Measured on one thread, in a loop of 100,000 turns that each update one
  element of an array of 10,000 numbers: 18 rules and 1.3 µs a turn, in a net
  of 111 cells after 1,000 turns as after 100,000, against 17 rules and 1.2 µs
  for the same loop without the update; with a second reference kept alive,
  22 rules and 8.7 to 9.7 µs a turn, one copy of 10,000 words each; building
  the array again with `Array(...)` of 10,000 elements, as programs had to,
  70,026 rules and 0.33 to 0.35 s a turn.

### F64 numbers

An F64 literal has a fraction, an exponent or both, as in common
mathematical writing and in Julia: `1.5`, `0.25`, `2.5e-3`, `1e6`, `1E+2`.
`1.` and `.5` are not numbers. Mitos 1 has no F64, so there was nothing to
follow. A literal that does not fit (`1e400`) is refused where it is written.

- Arithmetic and comparisons on two F64s are the machine's operations: IEEE
  754, so `1.0 / 0.0` is `inf` and `0.0 / 0.0` is `nan`. Nothing converts: an
  I64 with an F64 (`1 + 2.0`) stays an unreduced operation, printed as not a
  value; `mod` takes I64s only. A finite result that comes out infinite is an
  overflow and stays unreduced too.
- The type of an operation is known from one operand: with an I64 operand the
  result is an I64 (or no value), with an F64 an F64, otherwise unknown.
- A result prints with the fewest digits that read back as the same number,
  positional with at least one digit after the point when the decimal
  exponent is from -4 to 15 (`100.0`, `0.0025`, `-0.0`), otherwise with an
  exponent (`1e16`, `2.5e-7`); `inf`, `-inf` and `nan`, which have no literal,
  as the machine's join of texts writes them. The join writes an F64 the same
  way (`text(100.0)` gives `100.0`, `text(1e6)` gives `1000000.0`).
- `of F64` in parameters, fields and results; F64s go into arrays (the store
  keeps an array of F64s as it does one of I64s), tuples and constructors.
- `Number` is the abstract parent of I64 and F64, built into the machine:
  `x of Number` takes either, and a method for I64 or F64 is more specific
  than one for Number, so DESIGN.md's `describe` runs as written. An array of
  I64s and F64s has the element type Number (`Array(1 2.5)` prints as
  `Array(Number, 1 2.5)`). Arithmetic still takes two numbers of one type.

### Texts

A text literal is written in double quotes with the escapes of Mitos 1 and of
the machine, `\" \\ \n \r \t`; another escape, or a text without its closing
quote on its line, is refused where it is. Nothing is substituted inside.

- `text(a, b, ...)` is the machine's join: texts and numbers, a number written
  as the machine writes it; `text()` is the empty text. `text` is built in
  like `length`, `at` and `with`, and cannot get methods. A part of another type
  (a Bool, a constructor) keeps the join unreduced, which the run reports.
  Parts that perform are performed in order before the join.
- `length(t)` is the length node, which counts the characters of a text and
  the elements of an array: the machine tells them apart, so the translation
  need not know which it has.
- `=` and `<` compare two texts in byte order (the order of code points);
  `>`, `<=`, `>=` come from `<` as for numbers. An operator with methods keeps
  built-in methods for (Text, Text) beside those for numbers.
- A text literal is a pattern, in method heads (where it counts as Text, rule
  1) and in arms (a type test of Text, then `=`); `< "m"` and `in "a" to "f"`
  match only texts.
- `of Text`; texts go into arrays, tuples and constructors.
- Printing: a text inside a value is written as in source, with quotes and
  escapes (`("a\tb", 1)`); a text that is the whole result of a program is
  written as its characters, so that `main(): "done" end` prints `done`. A
  session prints every result as a value, so a text result keeps its quotes
  there. Messages of unhandled operations, NoMatch and type checks write the
  values they carry as values, texts with quotes.

### Modules

As in Mitos 1 (`mitos_syntax.md`, `src/mitos_modules.c3`):

```mito
module geometry                  # first line; an imported file must have it
import "shapes.mito" as shapes   # after it, before the declarations
export abstract Shape            # private unless exported
export area(Circle(r)): 3 * r * r end
```

- An import names a file relative to the importing file's directory (relative
  to the working directory for source not read from a file); an absolute path
  is refused. A file is one module, known by its path without `.`, `..` and
  links: imported twice, it is loaded once, so its types are the same for both
  importers. An import cycle is an error at the import that closes it, naming
  every file of the cycle. Two files may not take the same module name. At most
  256 files, imported at most 64 deep.
- `alias.name` names an exported function, type or constructor of the imported
  module, in calls, function values, constructor calls and patterns, `of`
  annotations, parents (`is alias.Shape`) and array element types. A name
  without an alias means the file's own declaration or a built-in one; imported
  declarations always take the alias. A name in scope that equals an alias is
  an error where the alias is used, and an alias that equals a function of the
  file is an error at the import.
- Exporting a type exports its constructor; exporting an enum, its
  constructors. A function is exported when its methods are; they must all
  agree.
- `alias.name(...): ... end` adds a method to an imported, exported function. It
  must take a parameter of a type its own file declares, and is not exported
  itself. Types are declared, and functions collected, module by module, each
  after the modules it imports, so the function exists when a method is added.
- Methods of operators belong to every module: one generic function per
  operator, with methods from any file. `export` before one is refused.
- As in Mitos 1, two methods of one function from different modules are
  refused when some arguments are taken by both and neither method is more
  specific than the other: `describe(c of Circle, _)` in one file and
  `describe(_, s of Square)` in another both take `(Circle, Square)`. The
  error is at one of them and names both with their file, line and column.
  Methods of one module may overlap so; a call that both take and no more
  specific method takes stays in the net, as any call no method takes does.
  Two types overlap when one is a subtype of the other and some concrete type
  is a subtype of both. As in Mitos 1, a method for the arguments both take
  does not lift the refusal.

### Effects and handlers

The surface is Mitos 1's: `effect Reader: read() end` declares operations,
`Reader.read()` performs one, and

```mito
handle expression with state := first:
  Reader.read(): resume(42)
  State.put(value): resumeWithState(0, value)
  return(value): (value, state)
end
```

handles them. The machine has no effects; the translation makes them values,
and needs no change of the machine.

- A computation is a value of the added type Computation: `Done(value)`, or
  `Performed(site, request, continuation)`. Every request is a constructor of
  one added type, Request, one per operation of the program, named
  `Reader.read`; the site says where it was performed.
- A continuation is a constructor of a type made for the place it continues
  from, which holds the values the rest needs; the generic function
  `continue(continuation, value)` has one method per such type, whose body is
  the rest. It is not an abstraction, because the machine reduces under
  abstractions: in `λx.count(n - 1)` the rest of a loop unfolds before the
  handler applies it, and every turn copies it (measured in
  `test/effects_test.c3`).
- Code that performs is translated in order, left to right: a perform followed
  by the rest of a block gives `Performed(site, request, continuation)`
  directly; a call of a function that performs followed by more goes through
  `bind(computation, continuation)`; a call in tail position is the result
  itself, so a loop that performs keeps no space.
- Computations that do not depend on each other, the arguments of a call
  (`merge(sort(left), sort(right))`), the operands of an operator, the
  elements of an array or a tuple, the arguments of an operation and the
  subjects of a match, go side by side when at least two of them call a
  function: `both(c1, both(c2, c3))` gives the computation of `Two(v1,
  Two(v2, v3))`, which the rest takes apart. `both` selects its method by c1
  alone (DESIGN.md, "a function may be defined to select its method by its
  first k arguments"), so while the call waits for c1 the machine reduces c2
  beside it as a task, and c2 goes to the method unreduced. The operations
  are still performed in order: when c1 performs, its request goes out with
  c2 kept in the continuation as far as it got (`BothThen(k1, c2)`), and a
  handler that does not resume drops it without reducing more of it; c2 is
  looked at once c1 is done (`PairWith(v1)`). Effects reach handlers in
  source order (`test/effects_test.c3`, also
  `what_is_written_after_an_abort_is_not_waited_for`).
- A handler is a generic function of its own, `handle(environment, [state,]
  computation)`, whose environment holds the variables its arms use. On
  `Done(v)` it gives the return arm, or `v` when there is none; on `Performed`
  it takes the request apart with one match, whose arm for each operation the
  handler has arms for tries them in order, and passes the request on
  otherwise, with a continuation that puts this handler around the rest
  (deep handlers). `resume(v)` is the handler around `continue(k, v)`; a
  continuation can be resumed any number of times, or dropped.
- Nested handlers: the innermost handler with an arm for the operation takes
  it; the others pass it outward, and the operations a handler takes are not
  seen outside it.
- What may perform is found by translating. Each generic function, all
  function values together, and each handler is an owner; one translated as
  pure that turns out to perform notes the operations it performs, and the
  translation starts again, until no owner performs anything new. An owner
  that performs nothing keeps the direct translation, so pure code pays
  nothing (a test pins one).
- Function values give computations when any function value of the program
  may perform (a `do` whose body performs, or a generic function that
  performs used as a value); otherwise none do.
- An operation that reaches `main()` without a handler ends the run with
  `file: line L, column C: Reader.read() was performed, and no handler takes it`.
  The root of a run, main() or a session's expression, is `unlift(root)` in a
  program that gives computations: a Performed that comes out becomes
  `unlift(continue(k, unhandled operation(site, request)))`, whose inner call
  is of a function that ends the run (DESIGN.md), so its continuation, which
  may hold computations written after it, is not reduced, and stays in the
  net. The report reads that call (status 1), unless the request is one the
  run command performs ("Input and output" below).
- NoMatch is the operation `NoMatch.noMatch(arguments)` (rule 4 above), and a
  failed check of a result type `f(x) of I64:` or of a field type
  `type P: x of I64 end` is `TypeError.typeError(value)`; a check is made only
  where the value is not known to have the type. Both are taken by handlers
  like other operations; resuming gives the value in place of the result or
  of the field. Unhandled, the run command reports `no arm of f(Any) takes
  (3)` and `the result of f must be a value of type I64, and is True`.
- Code that may perform only NoMatch and TypeError, in a program where no
  handler arm (the prelude's and imported files' included) names them, takes
  the strict form: it gives values, not computations. Where it fails it calls
  `unhandled operation(site, request)`, so the run ends there with the
  report and status of an unhandled NoMatch or TypeError. The order of the
  performing form stays: a value that may fail is held before the code after
  it, `[hold(v) (λx.rest)]`, so the rest waits and a failure stops it;
  failures are reported in source order whatever the order of the result, and
  a failing value that is never used still fails. A generic call, an
  operation, `at`, `length`, `text` and Array take such values as they are,
  as they take their operands in order; a constructor, a tuple or a function
  value get them held, two or more by `holdPair(a, holdPair(b, c))`, whose
  second argument the machine reduces beside the first. Code of the strict
  form called from performing code is lifted, `lift(v)`; a handler's
  computation in code of the strict form is unlifted, `unlift(c)`. A handler
  arm for NoMatch or TypeError anywhere keeps every owner in the performing
  form. A stop of the machine written before a failure (`h(10 / 0, f(3))`)
  does not stop the walk, so the failure is reported, as in the performing
  form.

Measured on the machine (one thread, counted as the rules of 2,000 turns less
those of 1,000): a loop that performs once per turn under a handler with a
state takes 49 rules a turn with the prelude (57 on master before input and
output came; 65 without the prelude and 69 with it when first counted), and
its net stays the same after 1,000 and after 100,000 turns.
Every call of a handler copies its match on the request and erases the arms
not taken. The match has an arm for each operation up to the highest one the
handler names or the handled expression performs, by index; no other request
can reach it. An operation of those that the handled expression never
performs gets an arm of one node, a number, which takes no fields as it is
never taken. The prelude's effects are declared after every module's, so
their operations have the highest indexes and cost a handler of the
program's own effects nothing. On several agents the live nodes stay the
same (about 35), but the array of cells grows: cells freed by one agent are
not yet taken by another.

### The prelude

Every program and every session sees the module `prelude` of
`src/prelude.c3` without an import; `--no-prelude` (and `with_prelude = false`
in `Program.translate`, `translate_file`, `translate_parts` and
`Session.init`) leaves it out. It is Mito source, translated with the program
as a module of its own, so it runs as program code does: on one thread, on
agents and under handlers. A method of the program (or of a session) whose name and number of parameters equal a prelude function's is added to that function, and does not hide it: the prelude's `min` also takes a program's `min(a of Money, b of Money)`. Specificity is the usual rule on that one function. A method whose parameter types are the same as a prelude method's is refused, as `min(a of I64, b of I64)` is, since the prelude's `min` already takes two I64s; a method that overlaps a prelude method with no order between them is refused, as between modules. A program's function with another number of parameters stays its own; a program's type of a prelude type's name hides that type.

| Name | Takes | Gives |
|---|---|---|
| `Option` | `Some(value of T)`, `None` | an enum that takes a parameter: `Option of I64` |
| `List` | `Link(head of T, tail)`, `Empty` | an enum that takes a parameter, for what arrays cannot do: grow; the tail has no type, so that making a link does not reduce it |
| `min`, `max` | two I64 or two F64 | the smaller, the larger |
| `abs` | an I64 or an F64 | its distance from zero; `abs(-0.0)` is `0.0` |
| `valueOr` | an Option and a value | the value in `Some`, or the given one for `None` |
| `Range` | `low to high` or `Range(low, high)` | the two inclusive ends, available as `r.low` and `r.high` |
| `forEach` | an Array, List or Range and `f` | calls `f` on each element in order and returns the number of elements visited |
| `fold` | an Array, List or Range, a first value, and `f` | `f(accumulator, element)` from the first element to the last |
| `sum` | an Array or List of numbers of one type, or a Range of I64s | their sum from the first element on, 0 for none |
| `count` | an Array, List, Range or Map and a predicate | how many elements satisfy the predicate, which takes `(key, value)` for a Map |
| `any`, `all` | an Array, List or Range and a predicate | whether it holds for one or for all, stopping at the first element that decides |
| `toList` | an Array, List or Range | a List of its elements in order |
| `map`, `filter` | a List and `f` | a List of `f` of each element; of the elements `f` keeps |
| `append` | two Lists | the elements of the first, then those of the second |
| `isEmpty`, `size` | a List, Array or Map | whether it is empty and how many elements it has, respectively |
| `reverse`, `take`, `drop` | a List, with a count for `take` and `drop` | reverse order, its first `n` elements, or its elements after the first `n` |
| `zip` | two Lists | a List of pairs in order, stopping when either List ends |
| `flatMap` | a List and a function that returns a List | one List made by joining the results in order |
| `Spread`, `spread`, `gather` | see "Spread and gather" | |
| `Thread`, `spawn`, `threads` | see "Green threads" | |
| `Console`, `Files`, `FileError` | see "Input and output" | |
| `Cell`, `Cells`, `CellError` | see "Mutable cells" | |
| `ForeignHandle`, `ForeignError` | see "Foreign functions" | |
| `Map` | `Node(left, key of K, value of V, right, height)`, `Leaf`; written `Map()`, `Map("ann" 31, "bob" 27)` | an enum of two parameters: a balanced binary search tree (AVL) of keys compared with `<` and `=`; `Map(...)` is `Leaf` given to `insert` once per part, a key and its value separated by a space |
| `insert`, `remove` | a Map, a key (and a value) | the map with the value at the key, in place of an equal key's; the map without the key |
| `find` | a Map and a key | `Some(value)`, or `None` when it has no such key |
| `keys`, `values` | a Map | the keys and the values as Lists, in the order of the keys |
| `fold` | a Map, a first value, `f` | `f(accumulator, key, value)` for the keys in order |

Range operations visit `low`, `low + 1`, and so on through `high`. A range
whose low end exceeds its high end visits no elements. For example,
`sum(2 to 4)` is `9` and `toList(4 to 2)` is `Empty`.

Measured on Map (test `ten_thousand_keys_take_rules_in_proportion_to_n_log_n`):
inserting and then finding 1,000 keys takes 1,970,877 rules, 10,000 keys
26,226,048 (13.3 times, as n log n gives), about 2,600 rules per key at 10,000
keys; after either run five nodes are left, the result's; 4 agents give the
same value. The tree lives in the net, and the inserts follow one another, so
agents find little to do beside the walk.

What could not be written, and why:

- `map` and `filter` over an Array: Mito has no way to build an array whose
  length is computed; `Array(...)` takes written elements only. They are
  written for List, and `toList` turns an array into one.
- An empty array needs its element type, `Array(I64)`, as any array value
  does.

### Spread and gather

As DESIGN.md says, `spread(a, b, ...)` performs a `choose` effect and
`gather` is its handler. Both are prelude definitions in Mito; the parser
only rewrites two forms into calls of them:

```mito
gather:                       # gather(do(): ... end)
  left := spread(1, 2)        # spread(do(): 1 end, do(): 2 end)
  right := spread(10, 20)
  left + right
end                           # Link(11, Link(21, Link(12, Link(22, Empty))))
```

```mito
export effect Spread: choose() end
export spread(first, second):
  match Spread.choose():
    0: first()
    _: second()
  end
end
export gather(block):
  handle block():
    Spread.choose(): append(resume(0), resume(1))
    return(value): Link(value, Empty)
  end
end
```

- `spread(a, b, c)` becomes `spread(do(): a end, do(): spread(do(): b end,
  do(): c end) end)`: one choice of two at a time, and an alternative is
  evaluated only when it is chosen. `spread(a)` is `a`; `spread()` is refused.
  `gather` followed by `:` begins the block; elsewhere `gather` is a name.
- What gather gives follows Mitos 1 (`mitos_syntax.md`, "Deterministic
  spreads"; its tests and `examples/spread.mitos`): every result, the first
  alternative first, depth first, so the first spread reached varies
  slowest; `left + right` above gives 11, 21, 12, 22 as Mitos 1 does. A name
  bound to a spread is one choice, so `shared + shared` gives 2 and 4, not
  four results. A spread among the alternatives of another adds its
  alternatives in place: `spread(spread(1, 2), spread(3, 4))` gives 1, 2, 3,
  4. The alternatives run in source order, with what they perform.
- The result is a List, not an Array as in Mitos 1: Mito cannot build an
  array whose length is computed.
- A spread written in `main()` (or in an expression entered in a session)
  that is not inside a `gather` block or a handler of `Spread.choose` there is
  refused at its place: nothing outside main can take its choice. A spread in
  another function, reached outside any gather, ends the run with `a spread
  was reached outside any gather: Spread.choose() was performed, and no
  handler takes it`. A function value is not looked into, as it may be called
  inside a gather.
- A handler of `Spread.choose` written in the program picks its own
  alternatives: `resume(1)` takes the second.
- Without the prelude, `spread` and `gather` are refused with "comes with the
  prelude".

### Green threads

As DESIGN.md says, green threads are a handler that keeps a queue of
continuations in its state, written in Mito in the prelude. Mitos 1 has no
green threads, so the names are chosen here:

```mito
main():
  threads(do():
    a := spawn(do(): worker("a") end)
    b := spawn(do(): worker("b") end)
    "main"
  end)
end
```

- `threads(main)` runs `main()` under the scheduler and gives its result,
  after every thread has ended. `spawn(work)` queues a thread that runs
  `work()`; the spawner goes on first. `Thread.yield()` puts the running
  thread at the end of the queue and runs the first one: round robin.
- `spawn` is a function over the operation `Thread.fork()`, which the
  scheduler resumes twice, once as the spawner (False) and, when its turn
  comes, once as the new thread (True), which runs `work()` and then
  performs `Thread.finish()`. A thread is the rest of the handled
  computation, so one handler takes the operations of every thread.
- The state is a queue represented by two Lists. It removes threads from
  the front List and adds them to the back List, reversing the back List
  when the front is empty. The average cost per removal or addition is
  constant over a sequence of operations. Each entry pairs the value to
  resume with and a function that takes that value with the queue and does
  `resumeWithState(value, queue)`. When `main()` has its result while
  threads still wait, a waiting entry that gives that result goes round the
  queue until it is alone.
- Operations a thread performs that are not `Thread`'s pass outward, so a
  handler around `threads(...)` sees them in the order the threads run (the
  tests record the interleaving through such a handler).
- Measured on one thread: a thread that yields 10,000 times runs in a net of
  the size it has after 1,000 (468 cells), and so do two threads that yield
  to each other (629 cells; 677 before master cf9f146, which merges the
  replicators a rule leaves facing each other). An earlier scheduler grew by
  about 8.5 cells a yield with two threads, as the machine reduced inside a
  waiting thread's resume function and left cells behind. A yield takes 176
  rules with one thread and 419 with two (457 with two before `bind`
  selected its method by its first argument alone; about 290 and 520 when
  first counted).

### Input and output

As DESIGN.md says, only the outermost handler acts on the outside world, on
one thread: the run command and the session. The prelude declares the
effects, with the name Mitos 1 gives printing (`Console.print`):

```mito
export effect Console: print(value) readLine() end
export effect Files: read(path) write(path, value) end
export effect FileError: cannotRead(path, reason) cannotWrite(path, reason) end
```

- `Console.print(value)` writes the value as the run command writes a
  result, a text as its characters and any other value as it is written in
  source, then a line end, and gives the text it wrote (without the line
  end). A value that is not one (`Console.print(1 / 0)`) stops the run with
  the report of why, as a result that is not a value does.
- `Console.readLine()` gives `Some(line)`, the line without its line end and
  without a `\r` before it, or `None` at the end of the input; a last line
  without a line end is a line.
- `Files.read(path)` gives the bytes of the file as a text. `Files.write(path,
  value)` writes the value as print does, without a line end, in place of the
  file's contents, and gives the text it wrote. A relative path is relative
  to the working directory.
- When the outside world fails, `FileError.cannotRead(path, reason)` or
  `FileError.cannotWrite(path, reason)` is performed at the place of the
  operation of Files, so a handler of FileError around it takes it, and its
  `resume(v)` gives `v` as the answer of the operation. The reason is a text
  in words: `no such file`, `no permission`, `it is a directory`, `no such
  directory`, `no space left`, `the path is not a text`, or the name of the
  fault in lower case. Unhandled, the run reports `line 1, column 9: the
  file "notes.txt" cannot be read (no such file): FileError.cannotRead was
  performed, and no handler takes it`, status 1.
- Output is flushed after every operation, so what a program writes appears
  as it is written, before it reads the next line.
- The run prints the value of `main()` after what the program wrote, as
  Mitos 1 does.

How it runs (`src/outside.c3`; no new node in the machine):

- An operation of Console or Files that no handler of the program takes
  reaches the root as any other, `unlift(continue(k, unhandled
  operation(site, request)))`, and the reduction ends at the inner call with
  `k` in the net. `Program.reduce_with_the_outside_world` reads that call;
  for a request of the prelude's Console or Files it performs the operation
  on the thread that called it, puts the answer in the call's place
  (`resume_at_ending_call`, which erases the call and its arguments), and
  reduces again, so `continue(k, answer)` goes on; for any other request the
  run ends with the report, as before. `continue` selects its method by both
  arguments, so the rest waits for the answer.
- Order: the walk from the root reaches that call only once everything
  written before it is performed, so operations happen in source order on
  one thread and on any number of agents, and no worker performs one.
  Computations side by side keep it: `both` reduces c2 beside c1, but a
  request of c2 waits until c1 is done, and what is written after an abort
  is dropped without being performed. `test/outside_test.c3` runs 19
  programs that perform in call arguments, array elements, tuple parts,
  operands, the parts of `text`, the subjects of a match, bindings and side
  by side, with aborts, and with a computation that never ends written after
  a print, 380 times on 2 and on several agents with random pauses; every
  run writes what one thread writes.
- A failure is answered with the request of FileError, which a program
  cannot make itself: an operation of Files continues with
  `AnswerChecked(site)`, and `continue(AnswerChecked(site), r)` for a request
  `r` is `Performed(site, r, Returned)`, for any other value `Done(value)`.
  The program's handlers around the operation then take it. A handler of
  the program that resumes an operation of Files gives its value to the same
  check, which reduces it far enough to show its type.
- A program can take Console, Files and FileError with its own handler, as
  the tests do to capture output; nothing is then performed. The return arm
  of such a handler is outside it. A program's own effect named Console,
  and Console in a program without the prelude, are ordinary effects:
  unhandled, they are the error of an operation no handler takes.
- The session performs them the same way and prints the value after what
  the expression wrote. An image keeps the operations' tags in its names
  (an `outside` line), so a program runs from its image as from source.
- The machine's part, `resume_at_ending_call`, is checked as machine changes
  are: the random programs of `test/reduction_test.c3` that end at a call
  are run again with their calls answered by up to three numbers in turn,
  on one thread, on 2 and several agents with random pauses, and by
  substitution, which answers them the same way
  (`reduce_by_substitution(..., answers)`).

Measured (O3, a loop that prints 100,000 lines to /dev/null, the fastest and
slowest of three runs, against the same loop whose `Console.print` a handler
of the program resumes):

| | rules a turn | 1 thread | 4 agents | cells |
|---|---|---|---|---|
| performed by the run command | 43 | 50 to 57 µs a turn | 60 to 65 µs | 144 after 1,000 and after 100,000 turns |
| handled in the program | 75 (52 now, below) | 8.6 to 10 µs | 8.9 to 10.5 µs | 269 after both |

So leaving the reduction and starting it again costs 5 to 7 times a handled
operation, which keeps this design; continuing from the request inside the
reduction would be the next step if that ever matters. The first
measurement took 85 µs and 116 µs a turn: every turn's pools came out of the
caller's, which the translation had filled, so each got its memory from the
heap; the run loop now takes one pool for all its turns. The prelude's
seven new operations first added an arm with its fields to every handler's
match on the request (75 rules a turn here, 78 for the same loop with an
effect of the program, 56 on master); handlers now match only up to the
operations they name or receive, and the loops take 52 and 48 rules a turn.
The loop performed by the run command still takes 43.

### Mutable cells

`Cells.create(initial)` allocates a mutable slot in the outside world and
returns a `Cell` handle. `Cells.read(cell)` gives its current value.
`Cells.write(cell, value)` replaces that value and returns the value
written. These are ordinary effects and can be handled in Mito. Requests
that reach the run loop are performed in source order on the calling thread.
An invalid handle performs `CellError.invalidCell(cell, reason)`.

A cell handle is an integer identifier in a particular outside world. Two
copies of the same handle refer to the same slot. Each run starts with an
empty store. Expressions in the same interactive session share its outside
world. Images store the program's cell operation tags.

### Foreign functions

Foreign function declarations define effects. `foreign library "c" as Sys`
resolves names in a native library and `foreign host Greeter` resolves names
through the embedding application's callback registry. Calls that reach
the run loop happen on the calling thread in source order. The optional
`pure` annotation records the declaration's intent. The current runtime
also routes those calls through the effect handler and the run loop.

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

This gives `(9.0, 4, 100)`. The three lines of `handle` intercept
`Sys.strlen` and resume with `100`, bypassing the native call. The same
technique works for a host callback. Within a declaration, `symbol "name"`
selects a C symbol whose name differs from the Mito operation's.

The SQLite demo reads the library version and FTS5 compile option, then
mocks the compile-option query to demonstrate the enabled case.
[SQLite demo](../examples/sqlite_demo.mito)

The runtime uses MIR to generate and cache C-ABI call adapters. Common
library names include `"m"` for libm, `"c"` for libc, and `"self"` for
symbols exported by the current process. The library signature uses
boundary types that specify how to pass each argument and return value.

| Boundary type | Mito value and C representation |
|---|---|
| `I64`, `CInt`, `CUInt`, `CSize` | I64 values passed as signed 64-bit, C `int`, C `unsigned int`, or `size_t`, respectively, with range checks |
| `F64`, `F32` | F64 values passed as C `double` or `float` |
| `Bool` | `True` or `False`, passed as a C integer |
| `CString`, `Text` | Text passed as a NUL-terminated string, with embedded NUL bytes rejected |
| `SliceI64`, `SliceF64` | Array copied to a temporary numeric buffer and passed as a pointer followed by the element count |
| `ForeignHandle` or a declared handle type | A Mito handle resolved to a pointer in the outside world's table |
| `Void` | A C `void` return gives `0` in Mito. This is the default for a library operation with no result annotation. |

A library operation takes at most 16 C arguments, counting a slice as two.
String and slice arguments are valid for the duration of the call. A
library may return a scalar, string, or handle. It can return `Void` as
well. The caller supplies declarations that match the actual C signatures.

```mito
foreign library "c" as Mem:
  handle Buffer closed by free
  allocate(bytes of CSize) of Buffer symbol "malloc"
  release(buffer of Buffer) symbol "free"
end
```

The runtime stores the pointer outside the net and gives Mito a table slot
number and a generation. Reusing the slot changes its generation, so old
references fail. An operation calling the named closer with the handle as
its first argument invalidates that handle. The runtime calls the closer on
live handles of that declaration when the outside world is freed. The
closer must accept the pointer as a single argument.

With the prelude, boundary failures such as a missing symbol, out-of-range
argument, or stale handle perform `ForeignError.failed(operation, reason)`.
Both fields are text. A Mito handler may resume with a replacement value.
`--no-ffi` denies both library calls and host callbacks that reach the
runtime with this same error. A mock supplied by the program can still
answer an operation, and Console, Files, and Cells remain available.

#### Embedding from C

Build the `libmito` target with `scripts/capped.sh c3c build libmito -O3`.
On Linux, link the application with `-Lbuild -lmito`. If the executable
and library live in the same directory, `-Wl,-rpath,'$ORIGIN'` lets the
dynamic loader find the library there. [Build and link example](../README.md#native-libraries-and-c-embedding)

For host operations, write `foreign host Greeter: greet(name of Text)
of Text end`. The C embedding API in `include/mito.h` registers or replaces
the callback for `("Greeter", "greet")` with `mito_register_host` and removes
it with `mito_unregister_host`. A callback receives NUL-terminated strings
and user data. It returns a `malloc`-allocated string that Mito frees, or
reports an error through the supplied error buffer. The runtime interprets
the result using the declared result type. `mito_eval_source` and
`mito_run_file` evaluate `main()` and return its printed value or an error
message. Release those strings with `mito_free_string`. The optional status
is 0 for success, 1 for a runtime error, or 2 for a source error. Pass `0`
for `with_prelude` to omit the prelude or for `allow_ffi` to deny library
and host calls handled by the runtime. [C header](../include/mito.h) · [Greeting callback example](../examples/embed_c/main.c)

#### Generating bindings from C headers

`mito bindgen header.h --library m --as Math` scans supported C prototypes
and prints a formatted `export foreign library` declaration. Add
`-o math.mito` to write the declaration to a file. The scanner reads the
given header directly, so check the generated boundary types, symbol names,
and handle ownership against the C API before importing it.

## Choices the design did not settle

- A line break ends an expression before an operator that starts the next line
  (outside parentheses), so `< 20: ...` on a new line is the next arm. An
  expression that goes on over lines ends its lines with the operator.
- A call's `(` follows the callee without a space.
- In a list of elements, `1 -2` is two elements and `1 - 2`, `1-2` one
  subtraction. This holds in every call's parts; only `Array` takes a list.
- The remainder is written `a mod b`, a word, with the precedence of `*`.
- Comparisons do not chain: `a < b < c` is refused.
- `to` binds more loosely than `+` and more tightly than a comparison.
  `1 to n + 1` means `1 to (n + 1)`. A range has two ends, so `1 to 5 to 9`
  is refused. A range prints as `1 to 9`, and in an array as `(1 to 9)`.
- `not` takes a comparison: `not a < b` is `not (a < b)`.
- Built-in equality covers numbers, texts, and type values. A program can
  add methods of `=` for other types.
- A literal pattern on a subject of another type does not match (after the
  type test); a comparison pattern on one stays unreduced, as `<` would.
- The condition of `match:`, a guard, and both sides of `and` and `or` that are
  not known to be a Bool go through `as Bool`.
- A nullary constructor is written `None` or `None()`.
- Fields are listed by name, each with a type or not: `type Point: x of I64 y
  end`.
- Two methods with the same parameter types are two arms of one method; the
  later one does not replace the earlier.
- The element type of an array is a type name in the first part; a name that
  is both a type and its constructor (`Point`) is the type.
- `length` and `at` are built in and cannot get methods.
- Named arguments are taken only by constructors, after the positional ones;
  each names a field of the constructor once, and together they give every
  field. A field name used twice in one type is refused.
- Tuples have one type per size, `Tuple2`, `Tuple3` and so on, which the
  translation adds to the type table on the first use of the size, each with
  one constructor; a method that takes `(a, b)` dispatches on `Tuple2`. The
  source cannot name these types (a method takes a pair by its pattern), and
  they do not clash with a type of the same name in the program. `()` is
  refused. A tuple prints as `(3, 4)`, and an array of pairs as
  `Array(Tuple2, (1, 2) (3, 4))`.
- `(x, y) := v` takes `v` apart with a pattern; one that fails performs
  NoMatch, as a match does.
- Effects: `multi` before an operation and an operation's result type are read
  and not used, as every continuation can be resumed any number of times and
  a result is not checked. Mitos 1's effect rows (`f() effect Reader:`) are
  read and not checked; the translation finds what performs. An operation's
  parameters are names or `_`.
- A handler's return arm may be left out; the handler then gives the value.
  An operation's arm has no guard; when its patterns do not match, the next
  arm for the operation is tried, and then the request is passed outward.
- In a handler with a state, `resume(v)` keeps the state; `resumeWithState(v,
  s)` gives the rest the state `s`.
- A guard, the condition of `match:`, and a value in a pattern (`< e`, `in r`)
  cannot perform. Methods of operators cannot perform, NoMatch included, so
  that comparisons in patterns need no handler.
- A field of a request that the handler's arm does not use is reduced before
  the arm runs (one call of `force`); the machine would otherwise keep the
  replicators that brought the value in until the end of the run.
- A value of a type that no arm of a match can take, after a type test the
  translation knows is the last one (`as T`), stays an unreduced call, as a
  call that no method takes does; it does not perform NoMatch (see the
  questions). Division by zero and overflow stay as the machine leaves them.
- The prelude is extended, not hidden: a program's `min(a, b)` of types the
  prelude's `min` does not take adds a method to that generic function, so the
  prelude's own calls of `min` reach it too.

## Questions for the owner

- NoMatch for values of the wrong type. Rule 4 says NoMatch is performed only
  when every applicable arm has failed. The translation performs it when the
  arms' patterns fail, but a value whose type no arm can take, once the
  translation knows that only one type is left (`match option: Some(v): v
  None: 0 end` given 5, which goes through `as Option`), stays an unreduced
  call, as does a call that no method takes. Performing NoMatch there too
  would make every match that tests a type perform, so that most functions
  would give computations. Should a wrong type perform NoMatch (or another
  error), and should a call that no method takes? Today both stop the run,
  which reports them in words (Runs that stop); they are not effects.
- `resume(v)` in a handler with a state keeps the state. Mitos 1 has
  `resumeWithState` for a new state and `resume` for handlers without one;
  the reading here lets a stateful arm resume without naming the state.
- An operation's arm whose patterns do not match passes the request outward,
  as an operation without an arm does, rather than performing NoMatch.
- Methods of operators cannot perform. Allowing it would need comparisons in
  patterns to be computations too.
- Whether function values give computations is decided for the whole program
  (all of them, or none). A finer analysis (per call site) would keep more
  code direct, but changes nothing a program can observe. The census of
  `test/performing_test.c3` (`MITO_CENSUS=1`) counts what it costs: in 3,000
  random programs 7,847 of 10,324 functions perform, 4,821 of them because
  they apply a function value, and in the tutorial 12 of 48; the prelude's
  scheduler and spreads make function values perform in every program.
- The prelude's functions are extended, not hidden. Julia's `Base.min` is the model. The cost: a program's `fold` method changes what the prelude's `sum` calls, because `sum` calls the prelude's `fold`. Should the prelude grow (`length` of a List, `reverse`, `range` as an array once arrays can be built) or stay small?
- A comparison pattern whose value is known to be an I64, an F64 or a text
  (`< 13`, `< 0.5`, `< "m"`) matches only subjects of that type, after a type
  test, as a literal pattern does. Without it, `classify(2.5)` with `< 13`
  would compare an F64 with an I64 and stay unreduced. A comparison whose
  value is of unknown type still compares directly. Is that the reading you
  want, or should such a comparison also convert or refuse?
- The whole result of a program that is a text prints as its characters;
  inside a value, and in a session, a text keeps its quotes and escapes.
- Spread and gather:
  - `gather` is the block DESIGN.md names (`gather: ... end`); Mitos 1 writes
    `gather(expression)`. Should the call form be accepted too?
  - The alternatives of a spread may have different types; Mitos 1 requires
    one concrete type for all of them.
  - A handler with a state around a gather sees the branches one after the
    other, each starting from the state the one before left (the log test
    in `test/prelude_test.c3`). Mitos 1 starts each multi-shot resumption
    from its own snapshot of the state. Which should hold for spreads?
  - A spread outside any gather is refused only where it is written in
    `main()`; elsewhere it is the run's error. Refusing it everywhere needs
    to know which functions are always called inside a gather, which effect
    rows on methods would give.
- Green threads: Mitos 1 has none, so the names `Thread` (with `fork()`,
  `yield()`, `finish()`), `spawn(work)` and `threads(main)` are chosen here.
  A spawner goes on before the thread it spawns; `threads` takes a function
  rather than a block (`threads: ... end` would need the parser, as
  `gather:` does). Do you want other names, the new thread first, or a block?
- Ambiguous calls. Two methods of one module whose parameter types are
  incomparable (`f(Square(r), _)` for (Shape, Any) and `f(_, n of I64)` for
  (Any, I64)) are both accepted, and a call that both take, `f(Square(3), 4)`,
  stays an unreduced call, the same on every reducer. The random programs
  make such calls often. DESIGN.md carries over from Mitos 1 that "an
  ambiguous call lists the candidates"; should the translation refuse such
  pairs within one module too (as it does across modules), or should the
  run report the call with its candidates?
