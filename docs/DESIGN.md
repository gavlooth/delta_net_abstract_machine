# Mito design

Design decisions first agreed on 2026-11-23. Current syntax and runtime
behavior are covered in the [language reference](LANGUAGE.md).

## Aim

A small language that a reader with a mathematical background can read without
knowing programming notation. Symbols from school mathematics (`<`, `=`, `+`) keep
their usual meaning; everything else is a word. Mito is the successor of Mitos 1 and its syntax follows it
(`mitos_syntax.md` in the Mitos repository): `of` for types, `:` before a body,
`end` to close, `do` for a function value, `:=` for a binding.

## Types

Nominal types checked at run time, as in Julia and Mitos 1: `abstract Name`,
`type Name is Parent`, `enum`, `of` for annotations and type parameters.

A `type` or an `enum` takes parameters: `type Box of T: value of T end`,
`enum Option of T: Some(value of T) None end`, `type Pair of (A, B): first of
A second of B end`. `Box of I64` and `Pair of (I64, Text)` are instances, types
of their own; `Box of T`, `Pair of (A, B)` and `Box` stand for every instance.
An instance is a subtype of another instance of its type when each argument
is a subtype of the other's at the same place (decided 2026-11-26): values are
immutable, so a `Box of I64` is a `Box of Number`, and a `Pair of (I64, Text)`
is both a `Pair of (Number, Text)` and a `Pair of (I64, B)`. A value is of the
most specific instance the program names for the types of its fields of a
parameter (`Box(5)` is a `Box of I64`); a parameter that no field of a
constructor has is Any in its values' instances (`None`, `Ok(5)` of `enum
Result of (T, E)`), so a method for `Option of T` takes `None` and one for
`Option of I64` does not. The meet of every two named instances of one type is
added (`Pair of (I64, Text)` for the two above), so that instance is always
one type. An array is of the instance `Array of X` for its element type X.
Making a value reduces none of its fields, whatever instances the program
names: a method or a type test for an instance reduces the fields of a
parameter of its argument to find the instance, as a method for I64 reduces
its argument; a function without such a method never does.
A type variable written more than once in a method's head means one type,
checked where the method is selected: `same(a of T, b of T)` takes arguments
of one type exactly; `holds(b of Box of T, x of T)` takes an `x` of the
argument of `b`'s instance (a value of the type itself leaves `T` open).

## Methods and patterns

A function is a set of methods; a method is a match arm over its arguments.

```mito
fact(0): 1 end
fact(n): n * fact(n - 1) end

describe(0): "zero" end
describe(n of I64) when n < 0: "negative integer" end
describe(n of I64): "positive integer" end
describe(x of Number): "some other number" end
describe(_): "not a number" end

classify(age):
  match age:
    < 13: "child"
    < 20: "teen"
    _: "adult"
  end
end
```

A parenthesized piecewise expression such as `(n < 0 : -1 or n = 0 : 0 or 1)`
tries its conditions in order and evaluates only the selected value. The
final fallback is required. A `matches` test can bind names for the remaining
`and` operands and the selected value. Conditions and selected values may
perform effects.

| Pattern | Matches |
|---|---|
| `0`, `"yes"`, `True` | that value |
| `name`, `_` | anything; a name binds it |
| `name of Type` | a value of that type or a subtype |
| `Point(x, y)` | a constructor and its fields |
| `< 13`, `= limit`, `in 1 to 9` | a comparison with the subject on the left |
| `p or q` | either pattern |
| `p as name` | the pattern, and names the whole value |
| `p when condition` | the pattern, if the condition holds |

Several subjects are matched together as a tuple: `match (a, b):` with arms
such as `(0, _):`. `match:` has no subject and each arm is a condition;
`value matches pattern` is a test that binds names for the remainder of a guard.

Which arm runs:

1. Argument types pick the most specific method, as in Julia. A constructor
   pattern or a literal counts as its type. The literal's value, comparisons
   and guards play no part.
2. Inside that method, arms are tried in source order.
3. If all fail, the next most specific method is tried.
4. Only when every applicable arm has failed is `NoMatch` performed. Moving from
   one arm to the next is not visible to any handler.

Dispatch reduces an argument only far enough to show its type.

## Effects

Algebraic effects with deep handlers, written as in Mitos 1 (`handle expr:` with
operation arms and `return(value):`).

- An effect is a value that carries its continuation. No stack is captured.
- Every continuation can be resumed any number of times.
- Effects and errors reach handlers in source order, whatever order workers
  reduce in.
- Only the outermost runtime handler acts on the outside world, on one thread.
  A worker never performs input or output.

`spread(a, b, ...)` performs a `choose` effect and `gather` is its handler, so a
spread exists only inside a `gather` block. Green threads are a handler that
keeps a queue of continuations; this needs handlers that carry state.

## Input and output

Decided 2026-11-26. The run command, session, and embedding API provide the
outermost runtime handler.

- The prelude declares the effects `Console` (`print(value)`, `readLine()`),
  `Files` (`read(path)`, `write(path, value)`) and `FileError`
  (`cannotRead(path, reason)`, `cannotWrite(path, reason)`). A program uses them
  as any effect, and may handle them itself.
- An operation of Console, Files, Cells, or a foreign binding reaches the
  root of the run if the program leaves it unhandled. The reduction ends at
  a call with the continuation still in the net. The runtime performs the
  operation on the calling thread, puts the answer in the call's place, and
  reduces again. The walk from the root reaches the call after earlier work
  is done, so the outside-world operations happen in source order on any
  number of agents.
- A file operation failure is answered with a request of FileError,
  which the program performs at the place of the operation of Files, so its
  handlers take it there; unhandled, it is the run's error, status 1.
- The run command and session flush console output after each print. The
  C embedding API captures console output internally and returns the rendered
  value of `main()`.
- Rejected: machine nodes that act on the outside world (a worker could reach
  one first), and output collected as a value and printed at the end (no
  interleaving with input).

### Mutable cells

`Cells.create`, `Cells.read`, and `Cells.write` are effects over a store in
the outermost runtime handler. A `Cell` value carries a slot number. Copies
of a handle refer to the same slot. An invalid handle raises
`CellError.invalidCell`. Each run starts with an empty store, and a session
keeps its store between entries.

### Native libraries and embedding

`foreign library` declares C symbols and `foreign host` declares callbacks
provided by an embedding application. They are effects that a Mito handler
can replace. The outermost handler resolves the symbols and caches MIR
trampolines for their C signatures. Calls that reach it run in source order
on the calling thread, including calls annotated `pure`. With the prelude,
boundary failures raise `ForeignError.failed`, also used when `--no-ffi`
denies a call.

Foreign handles carry a slot number and a generation. The pointer and its
closer live in the runtime table. Closing a handle invalidates its generation
so an old value cannot refer to a reused slot. `handle T closed by close`
declares the closer. The runtime closes remaining live handles with that
closer when it frees the table.

The `libmito` target exposes the C API in `include/mito.h` for evaluating
programs and registering host callbacks. `mito bindgen` generates foreign
library declarations from supported C prototypes. [C API](../include/mito.h) · [Foreign function reference](LANGUAGE.md#foreign-functions)

## Carried over from Mitos 1

- Modules: `module Name`, `import "file.mito" as alias`, `export`; private by default.
- Immutable bindings with `:=`. A block ends in one result expression.
  A bare expression before the result or `_ := expression` evaluates the
  expression in order and discards its value.
- Result annotations such as `of I64` are checked when a method returns.
- `typeOf(value)` and dispatch on `Type of T`.
- The REPL keeps definitions; entering a method again replaces it.
- Handlers that carry state: `handle ... with state := initial`, `resumeWithState`.
- A missing method names the argument types; an ambiguous call lists the candidates.
- Tail calls keep no space: a loop written as a tail call, through a method or
  a function value, runs in a net of constant size. Tests run long loops and
  check the size.
- Arrays, built with the constructor `Array` in place of `arrayOf`; `length`
  and `at` are kept. When the first part is a type it is the element type
  (`Array(I64, 20 22)`, `Array(I64)` for an empty array); otherwise the
  element type is the most specific type all the values share (`Array(20 22)`).
  In a pattern `Array()` matches an empty array of any element type; as an
  expression it is an error asking for the type.
  `forEach` is an ordinary method, not a built-in loop.

## Tuples, groups and literals

- A comma separates the parts of a tuple: `(3, 4)`. A call is a name followed
  by a tuple, so the arguments of `distance(3, 4)` are the same thing. A tuple
  can be taken apart in a binding, `(x, y) := point`, or in a pattern.
- A space separates the elements of a list inside one part:
  `Array(I64, 2 3 4 43)`, `Map("ann" 31, "bob" 27)`, `Matrix(1 2 3, 4 5 6)`.
- In such a list each element is a number, text, a name, a call or something
  in parentheses; an element with an operator needs parentheses:
  `Array((1 + 2) (3 * 4))`. A negative number is one element, so
  `Array(1 -2 3)` has three. A part that is a single expression needs none.
- A list of elements supplies elements; a tuple in parentheses is one value:
  `Array((1, 2) (3, 4))` holds two tuples.
- A literal is a constructor call. There are no brackets or braces and no
  block form for constructors.
- A named argument is written `name := value`, for constructors only:
  `Point(x := 3, y := 4)`. Dispatch stays on the positions.
- `chain` passes each value to the next step. A `.field` step selects a
  field. Functions, constructors, and effects receive the value as the first
  argument by default. Write `_` inside arguments to use the incoming value
  at those positions. Steps go on separate lines or are separated by commas.

  ```mito
  emails := chain users:
    filter(active)
    map(email)
    sort
  end
  ```

## Smaller choices

- `rest...` stands for "the rest", in a pattern and in a method's parameters.
- Operators are methods: `a + b` calls the method `+`, which can be defined
  for any type.
- Numbers are `I64` and `F64`. Overflow is an error.
- Logic is written `and`, `or`, `not`; `and` and `or` leave the right side
  alone when the left side decides.
- Text is joined with `text(...)`. Nothing is substituted inside a string.
- A range is written `1 to 9`.
- Errors are effects and are handled with `handle`.
- A comment starts with `#`.

Left out: `parallel:` blocks (reduction is parallel by itself), `Spread of T`
as a type, the `multi` marker on operations, capability flags. Vulkan is a
separate later project.

## Standalone executables

`mito build program.mito --executable -o output` embeds a translated program
image in a copy of the Mito runtime. The resulting executable runs directly
on the target platform. Foreign bindings keep their declarations in the
image and resolve their shared libraries at runtime.

## Machine

The kernel is the Δ-Nets machine of `delta_net_abstract_machine`: one array of
cells, ports named `(node, slot)`, hot rules compiled with MIR.

Parallel reduction is a core feature, not an option:

- The sharing mechanism (replicators and levels) is kept.
- The guarantee of never doing unneeded work is given up: workers reduce
  arguments before it is known that they are needed. The leftmost-outermost
  walker always makes progress, so a program that should finish does, and
  workers stop when their subnet is erased.
- The cell array never moves (done), a port cell is one atomic word, the worker
  that takes a meeting pair owns both nodes, and only links to neighbouring
  nodes need atomic writes. MIR has no atomic instructions, so compiled rules
  make those links through a small C helper.

In the machine now: every value has a type (a number is `I64` or `F64`, an abstraction
`Function`, a constructor carries its type and tag), comparisons give `Bool`,
and a call of a generic function reduces its arguments left to right until their
types show, then runs the most specific method (rule 1 under "Which arm runs").
A function may be defined to select its method by its first k arguments only
(`Definitions.add_function(name, arity, k)`; its methods have Any for the
others): the call then takes the types of those k and gives the rest to the
body unreduced, so `first(1, loop(0))` gives 1. While it waits for the first k
the others still become tasks; a task whose call has selected its method is
asked to stop, as for any node that is gone, and the rules it applied stay in
the net. k is declared, not derived from the methods: deriving it (trailing
parameters that are Any in every method) left accumulators unreduced in
loops, and two green threads grew from 13 640 to 130 640 cells.
A function may be marked when defined as one that ends the run
(`Definitions.add_function(..., ends_the_run: true)`; it has no methods). When
the walk from the root, never a task, reaches a call of it whose selecting
arguments are values, outside the body of every abstraction on its path, the
reduction ends there (outcome ENDED_AT_A_CALL, with
the call's node in `Reduction.ending_call`): the walks of both phases go on
from that call only, so that its arguments reach their normal form, and the
rest of the net is left as it is, without the final erasure;
`readback_ending_call` reads the call. A task that reaches such a call leaves
it as it is. So `{Pair <stop 7> <loop 0>}` ends at `<stop 7>`, on one thread
and on agents. In the body of an abstraction on the walk's path, a function
nobody applied, the program does not run the call: it stays in the normal form
as a call without a method, its arguments reduced, so `{Pair λx.<stop 7> 5}`
is a normal form, and a Mito function value that is never called does not
report the failure in its body. Whether a call ends the run depends on the
path that reaches it, while a walk enters a node once and passes it by
afterwards. So in a program with a function that ends the run, what the walk
from the root saw below a node holds only for the same kind of path and only
while the net below is as it was: a node entered only in such a body is
entered again from outside every body, as `a` in
`(λa.{Pair λb.a a <stop 8>}) ((λx.<stop x>) 7)`, which ends at `<stop 7>`, and
each rule the walk applies, or the tasks it joins applied, makes it enter
again what it saw before, apart from its path, since an application reduced
after the walk went through the body that copies of a function share puts
its argument below that body, as in
`(λa.{Pair λb.a b (a <stop 9>) <loop 0>}) (λx.x [3 -2 x])`, which ends at
`<stop 9>`. A walk that marked only its path would decide the same, but walks a
term shared many times over once per path, which took minutes for a random
λ-term of 25 nodes that the walk with marks reduces at once. Each node on the
path carries a mark of its own, so that the walk never enters a node it
stands below. When a replicator on the walk's path shares the call, it is
first moved down the path to the call by AUX_FAN_REPLICATION, one node at a
time, so that the call the run ends at is this path's own copy, whose
arguments read back. The call the run ends at is the first in the walk's
order: the operand a node waits for first, and when that is stuck, everything
below it before the node's other operands, which for constructor fields,
arguments, operands, array elements and match arms is the order they are
written in. The substitution reducer follows the same order, and the random
programs of `test/reduction_test.c3` that draw such functions end at the same
call with the same arguments on one thread, on 2 and on 4 agents with random
pauses (39 000 runs of 3 000 terms), and by substitution. Images keep the
mark (format 6, which also holds the instances of types that take a parameter).
The translation builds two things on these (LANGUAGE.md, "Effects"): an
operation no handler takes, and a failure of code that may only fail, is a
call of `unhandled operation`, which ends the run, so what is written after it
is never reduced; and `both(c1, c2)` selects its method by c1 alone, so the
machine reduces c2 beside c1 and a handler that does not resume drops it.
The type and method tables hold indexes only, and method bodies are stored as
nets. Arms within a method, guards and the next method are not there yet.
What a rule drops is erased at once, without being reduced, and replicators a
rule leaves facing each other merge at once when they can; the walk also
merges the replicator it stands on into the one below it. A replicator that
passes a constructor or an array, or goes into the body of an abstraction whose
variable is unused, stays unpaired. So the loops in the tests (through a
method, through a function value, dropping unused arguments and results,
through an abstraction that drops its parameter, passing on the tail of a list,
two green threads that yield) run in a net of constant size, and folding a list
takes rules in proportion to its length.
Arrays are in the machine: `Array(I64, 20 22)`, `Array(I64)`, `Array(20 22)`,
`length` and `at` (one step). An array dispatches as the instance of Array
for its element type (below). Array patterns are not there.
Types that take parameters are in the machine: each instance a program names
is an entry of the type table whose parent is its type and whose arguments
are a table of their own (`Definitions.type_arguments`); `is_subtype` walks
up parents as before and, only when that misses and both types are instances
of one type, compares the arguments place by place. Selection compares
instance arguments only for a function that has a method for an instance or
with type variables; every other function selects with the walk up parents
alone, compiled apart, so a program without instances pays nothing (fib 22
and count_down(100000): rules identical to master, time within the spread of
runs; selection among 6 methods 38-39 ns against 56-62 ns on master). The
meets of named instances are added (`add_meets_of_instances`), so the
instance of a value, the method of `instance of C(...)` and the type of an
array are each one type. An entry also holds the type of an array of its
elements, so the type of an array costs one read. A method may carry type
variables (`Definitions.variable_words`), checked by
`type_variables_hold` where it is selected. The translation makes a value of
the instance its fields' types give when it knows them, and otherwise a value
of the type itself, whose instance a call of a function with a method for an
instance finds where it is asked for (LANGUAGE.md).
An array whose elements are all numbers of one type, or all constructors without fields,
lives in a store outside the net that holds indexes only; the net holds
counted references to it, so `length`, `at` and sharing cost the same for any
length. Other arrays are nodes in the net.
F64 numbers are in the machine: a number node holds the bits and a flag. An
operation takes two numbers of one type; an `I64` with an `F64` stays as it
is, since nothing converts implicitly. On two `F64`s, `+ - * /` follow IEEE
754, division by zero included (an infinity or NaN), as do `=` and `<`; a
finite sum, difference or product that comes out infinite is an overflow and
stays, and `F64` has no remainder. An index is an `I64`. `I64` and `F64` are
built-in types under the built-in abstract type `Number` (index 1; `I64` moved
to index 7, since a parent needs a lower index than its children), so a method
for `Number` takes both and a method for either is more specific. An array of
`I64`s and `F64`s has the element type `Number` and is a node array: a stored
array's words are read by one element kind for the whole array, and mixing
would need a kind per element.
Texts are in the machine as immutable UTF-8 bytes in the same store as the
arrays, in entries of their own kind, and the net holds counted references to
them that are copied and erased as references to stored arrays are. A join
(`text(...)`) of texts and numbers is one rule once every part is a text or a
number: a number is written in decimal, an `F64` in the shortest form that
reads back as the same number (with `.0` when it would look like an `I64`;
`inf`, `-inf`, `nan`). A part of any other type keeps the join as it is. The
length of a text counts characters; `=` and `<` compare two texts in byte
order, which is the order of their code points. `Text` is a built-in type at
index 6.
Program images are in the machine (`src/image.c3`): `write_image` writes the
Definitions (types, generic functions, methods, body nets, names, their stored
arrays and texts), optionally a net with its store, and optionally extra bytes
the machine keeps without reading them (the translator's names of a program)
to a file; `load_image` reads each table and the net's cells straight into
place, one read per table and no work per node, and gives the extra bytes
back when asked, after a header with magic bytes, format version, byte order,
record sizes, table sizes and three checksums (definitions, net, extra). A
file that is truncated, longer than its header says, of another format or
with a wrong checksum is refused with its own fault and message.

Parallel reduction in the machine now (`src/parallel.c3`):

- Agents. The walker is the thread that calls `normalize`; it walks from the
  root leftmost-outermost exactly as one thread does. Workers are threads made
  once (`Workers`) and reused; between reductions they sleep.
- What workers reduce. When a walk enters an operation, an at, a call or an
  array construction, each operand that the node needs after the first and that
  is not a value yet becomes a task on the agent's stack. A task is unpublished
  at first: no other agent sees it, and the walk that gets to its operand
  reduces it itself, with no switch, queueing or wait. Once the agent has
  applied 64 rules (`PUBLISH_AFTER_RULES`) since its oldest unpublished task
  was made, its unpublished tasks go on its deque (the walker working alone
  first gives the net to the agents). An idle worker takes the oldest task of
  another agent and reduces that operand to weak head normal form: through
  application-like nodes entered by their result and replicators entered by an
  auxiliary port, never under an abstraction, into a field, an argument or an
  arm. Before a walk reads the slot of an operand with a task, it takes the
  task back when it is unpublished or nobody took it, or waits until it is
  done. A handled loop that performs once a turn made a task every turn whose
  operand took 16 to 31 rules, which the walker reached a few rules later: 4
  agents took 1.18 s for what one thread did in 0.53 s; unpublished at first,
  those tasks are taken back before anyone sees them.
- Helping. While an agent waits for a task another agent took, it runs another
  task with a second walk of its own (`Agent.helper`): its own oldest queued
  task, or else the oldest task of another agent. The second walk waits for its
  tasks without running others, so an agent runs at most two tasks, one on top
  of the other, never at the same time: the first walk goes on only once the
  second's walk ends, which it does when its task is done or when the task the
  first walk waits for is done; a task cut short so is done, and its maker goes
  on from the rules it applied. Otherwise the walk from the root could wait on
  a task its own order would reach later or never, such as one written after a
  call that ends the run. The two walks share the agent's task stack, locks,
  free lists and holds; each has its own table of visits. A replicator the
  first walk holds counts as held for the second. Meanwhile the agent still
  says it waits for the runner of the first task, so cycles of waits through
  it are seen.
- Regions. A walk that enters a replicator by an auxiliary port holds it until
  it leaves it; another walk that reaches it waits. Walks that would wait for
  each other in a cycle treat the replicator as visited, as one thread does.
  So each part of the net is walked by one agent at a time; agents meet at the
  node that waits for an operand and at replicators.
- Locks. Beside the cell array is one 64-bit word per cell: a lock bit, the
  agent that locked the node, the agent that holds a replicator, and the node's
  generation. A rule locks its nodes and every neighbour whose port it rewires
  by compare-and-swap; when one is locked by another agent it releases all and
  tries again, so no agent waits while holding a lock. A new node is locked by
  its maker until the rule ends; a removed node gets a new generation and is
  freed when the rule ends. Every rule checks again under its locks that its
  nodes still meet. Port cells are read and written as single atomic words.
  Without a lock, a walk reads only port cells, lock words, and a node's kind
  and arity; every write to those is atomic (headers are written whole when a
  node is added or removed, the arity alone when a rule changes it, and the
  link of a free node in its first port cell; a method's body copied into the
  net gets a whole header and one atomic word per cell). Anything else of a
  node, such as whether two nodes have a rule, which operands a node still
  waits for and on which slots, is read under that node's lock.
  The nodes a rule locked and removed go on two stacks of the agent that are
  kept from rule to rule, so noting a lock is a store and an increment. A rule
  of fib or count_down locks about 5.5 words (3.8 to 4.0 compare-and-swaps on
  old nodes, 1.6 on new ones) and removes 1.6 nodes.
- Rules on several agents: every interaction, MERGE, and the erasure after
  each rule (ERASURE, ERASER_ANNIHILATION, RESULT_ERASURE, REPLICATOR_DECAY,
  the early interaction of a paired replicator). A merge, decay or early
  interaction that would replace a replicator another agent holds is left for
  later. When a walk of the walker applies no rule, the workers stop and the
  calling thread finishes alone: one more walk of the first phase, then
  AUX_FAN_REPLICATION and the final erasure, as on one thread.
- Memory. Each agent takes stretches of 1024 cells from the end of the cell
  array with an atomic addition and keeps its own free lists, counted per size.
  Freed nodes stay with the agent that freed them; past 512 of one size,
  batches of 256 go to a shared pool that agents without nodes of that size
  take from, and a worker that goes to sleep puts all its free nodes there.
  The net's single free lists are counted too, in the one-thread code and in
  compiled rules. The array store reserves its entries and words in ranges
  that never move; adding and giving back an array take a spin lock;
  reference counts change by atomic addition.
- Cancellation. A task notes the generation of the node that waits for it and
  stops at its next check once that node is removed. The interaction, size and
  time limits stop every agent. The walk from the root looks at the stop flag
  and the clock once every 1024 checks, alone or not, so a limit another agent
  reached stops it that many checks later; a task's walk looks at every check.
  A task's walk that leaves a node still there, which cannot go on with the
  operand it waits for, asks the tasks of the node's other operands to stop,
  since weak head normal form does not need them.
- A call that ends the run (`Definitions.add_function(..., ends_the_run)`)
  that the walker reaches while the net is shared stops every agent, and the
  calling thread walks from the root again alone: the part of the net before
  the call in the walk's order is normal, so the walk gets back to it at once.
- The walker alone. While no task is active, the walker works with the
  one-thread code: no locks, the net's single free lists, visited flags in
  the node headers, and compiled (MIR) rules. A task is active from just
  before it is queued until its maker takes it back, or until its runner has
  released every lock, left every frame (letting go of every replicator it
  held) and marked it done; `Workers.tasks_active` counts them. A worker
  without an active task reads only task deques and the stop flag, never the
  net. The walker starts a reduction alone.
  - To shared: before the walker's first task is queued (published), it takes the net's
    free lists as its own, with their counts, except that a list of more than
    512 nodes of one size goes to the pool whole, and the net's spare stretch
    as its stretch; it notes the current generation of each node on its
    path (removals while it worked alone did not change generations), which
    its unpublished tasks take as theirs, starts a
    new walk number so that no earlier visit counts, holds again the
    replicators on its path, and only then queues the tasks. The queue's lock
    publishes all of this to the worker that takes the task. No worker holds a
    lock, a replicator or a task at that moment, since none was active.
  - To alone: when the walker's own task stack is empty, the count of active
    tasks reads 0 (acquire; every runner decrements it with release after its
    last access to the net) and every worker sleeps, the walker lets go of the
    replicators it holds, puts its free nodes and the pool's on the net's
    single free lists (empty while the net is shared; two lists of one size
    are joined by walking the shorter one) and the rest of its stretch as the
    net's spare stretch, which the one-thread code takes cells from before new
    ones at the end, and marks the nodes on its path with visited flags
    (moved from its table of visits). Workers keep their own stretches; a sleeping
    worker holds no free nodes. Left in the pool, the nodes workers freed would
    wait while the walker alone took new cells.
    Generations are left as they are; the next switch to shared notes them
    afresh. The workers' sleeping is required only so that the walker does not
    switch back and forth; a test lets it switch whenever no task is active.
- Compiled (MIR) rules decline on the shared net; the walker uses them while
  it works alone and the calling thread once the workers stopped.
- One agent kept on the locked path applies the same rules, as often, as one
  thread; with one agent or none, `normalize` runs the one-thread code.

Ahead-of-time compilation, after the language exists:

- A program image is the translated net plus the method and type tables,
  written to a file; a standalone executable is that image with the runtime.
- The common node shapes are compiled when Mito itself is built. The run-time
  compiler stays for shapes and calls specific to one program.
- To keep this cheap, the net and the tables hold offsets and indexes only,
  never memory addresses. Tests check this.

Kept open for spreads as free-standing values later:

- Every node kind meets a copying node through the one general commutation rule.
- Readback takes a choice of branch instead of following a fixed path.

## Build order

1. Number, constructor, primitive-operation and match nodes, with rules against
   replicators and erasers, tested against a reference evaluator.
2. Atomic links, per-worker allocation and work sharing.
3. Parser and translation for the language above.
4. Program images and precompiled rules.
5. Effects and handlers, then `spread`/`gather` and green threads in Mito itself.
