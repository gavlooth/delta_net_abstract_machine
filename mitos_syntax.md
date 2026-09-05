# Mitos syntax

Mitos source files use the `.mitos` extension. An executable source graph must provide a zero-argument `main()` in its entry module; imported libraries need no entry point. Parsing and validation produce an owned typed `DeltaProgram`; the Delta runtime, MIR JIT, REPL, and AOT consume that same semantic image.

Surface syntax is parsed to establish declarations and ownership, then lowered to the typed Delta image that defines execution. The ordinary runtime and the MIR backend consume that image; MIR preserves Delta-first semantics and performs runtime `TypeId` dispatch whenever a call tuple is not statically concrete rather than compiling an abstract tuple as a concrete dispatch choice.

MIR's dynamic dispatch does not make every dynamic value usable by every native
primitive. For example, unannotated enum payloads returned through a match can
remain nonconcrete at an integer operation: generic `run` evaluates the program,
but `jit` and MIR-selected `aot-run` reject it. Concrete payload and result
annotations enable that path. Backend selection never retries a native failure.

**Runtime scope:** this reference describes current language behavior. An owned image does not imply completed net-native execution: the practical evaluator still recursively evaluates `DeltaNode`s and reifies values. The [canonical runtime roadmap](docs/DELTA_RUNTIME_PLAN.md) targets sharing-preserving executable Delta nets with serial reference, automatic parallel CPU, and Vulkan-compute evaluation—not FFI-only GPU acceleration—without changing the eager spread/gather or deterministic effects/error contracts below.

## Source modules

An optional `module Name` header precedes imports and declarations. Every imported
library must declare its module; distinct files cannot claim the same module name.

```mitos
module arithmetic
adjust(value of I64): value + 1 end
export answer() of I64: adjust(41) end
```

A separate entry file loads it with:

```mitos
import "arithmetic.mitos" as arithmetic
main() of I64: arithmetic.answer() end
```

Imports resolve relative to the importing file. Paths are canonicalized, diamonds
load once, and cycles fail. Limits: 256 source files, import depth 64, 16 MiB per
file, 64 MiB total source bytes, 8192 graph declarations, and 4096-byte paths.
There is no package search, network loading, runtime initialization, or textual
inclusion. `check`, `run`, `jit`, and `aot` load the graph; `eval`, REPL entries,
and the string-only `parse_program` API do not resolve imports.

Declarations are private unless prefixed with `export`. Exporting an enum exposes
its variants; exporting a concrete type exposes its constructor. Qualification
works in expressions, type annotations, constructor patterns, and effect rows.
An imported effect call is `library.Effect.operation(...)`. Record destructuring
is not introduced: constructor match arms remain enum variants.

Aliases are lexical names, not identities. Two aliases for one module share
nominal types; different modules' user-defined same-spelled types remain distinct.
Lexical bindings cannot accidentally resolve through a shadowed import alias.
Imported generics may receive qualified method declarations, but the method's
module must own the generic or a nominal argument head; overlapping incomparable
cross-owner methods are rejected. Export the owning generic, not its imported
method contribution. There are no wildcard imports or implicit re-exports.

## Types

Built-in nominal types are `Any`, `Never`, `Type`, `I64`, `Bool`, `Unit`, `String`, `Function`, `Array`, `Spread`, and `Cell`. Type application uses `of`, never brackets, `::`, unions, or nullable suffixes:

```mitos
abstract Number
type I64 is Number

type Point:
  x of I64
  y of I64
end

enum Option of T:
  Some(value of T)
  None
end
```

`abstract Name` declares an abstract nominal type that cannot be instantiated. `type Name` declares a concrete final type; it may open a field block. `is Parent` declares the single nominal parent in a type header; the hierarchy must be acyclic. A generic declaration uses `of T` or `of (T, U)`, and an applied type is written `Option of I64`. Applications are canonical interned identities. `of` is right-associative: `Array of Option of I64` means `Array of (Option of I64)`; multiple arguments require a tuple such as `Map of (String, I64)`.
The built-in `Spread` type constructor has reserved `TypeId` 10. Its public applied form is `Spread of T`, produced by `spread`; source declarations cannot redefine the built-in.
The built-in `Cell` type constructor has reserved `TypeId` 11. `Cell of T` is the value type and is opaque: source cannot redeclare or construct it directly. `Cells of T` is its privileged effect adapter, and only that adapter can create a live value.

A value annotation is also introduced by `of`:

```mitos
identity(value of T) of T:
  value
end
```

A single uppercase identifier in a method signature is an implicit method type variable; repeated occurrences must bind consistently. Unannotated parameters and results mean `Any`. Annotations assert runtime contracts without implicit conversion.

An explicit result annotation such as `of I64` is a result contract. The [planned validation improvement](docs/DELTA_RUNTIME_PLAN.md) will reject known contradictions before execution and retain runtime enforcement for unknown results; early rejection is not claimed implemented, and this does not introduce a general static type checker.

## Generic methods and dispatch

Functions with the same name and arity form one generic function. Each declaration is a method. At a call boundary, argument values reach weak-head normal form, their concrete `TypeId` tuple is formed, and the unique most-specific applicable method is selected.

An optional finite effect declaration appears at the end of a method header, after the optional `of Result` annotation and before `:`. Write `effect Effect` for one effect or `effect (A, B)` for a nonempty row of effects. Thus the supported header shapes include `name(parameters) effect Effect:`, `name(parameters) of Result effect Effect:`, and `name(parameters) of Result effect (A, B):`. Each row entry is an effect type expression, so a parameterized effect uses the normal `Effect of T` type-application syntax. The source grammar has no notation for an open row tail.

```mitos
select(value of I64) of I64:
  value + 1
end

select(value of Bool) of I64:
  42
end

main():
  select(20 < 22)
end
```

A missing method reports `MethodError` with the concrete tuple. Incomparable maximal candidates report `AmbiguousMethodError` and list their signatures. Method table epochs participate in semantic dispatch, so adding or replacing a method in the REPL changes the next applicable call.

## Type values and reflection

Reflection is deliberately minimal. A nominal type name used as an expression produces a first-class runtime type value; `Type of T` is that value's runtime representation, not declaration syntax. `typeOf(value)` evaluates `value` and produces the runtime type of the resulting concrete value. The value has the interned nominal identity `Type of T` and is formatted with the same canonical `of` syntax:

```mitos
main():
  typeOf(42)
end
```

This prints `Type of I64`. A method may therefore dispatch on `value of Type of I64`, and equality compares the represented type identity. Nested parametric identities retain their canonical form, such as `Type of Option of I64`. `assertType(value, I64)` evaluates to `value` when its runtime type is a subtype of `I64`; otherwise it reports a positioned diagnostic naming both the actual and required nominal types. There is no member enumeration, dynamic invocation, source reflection, or unrestricted runtime metadata API.

## Enums and constructors

Enums declare one or more constructors. Constructor payloads may carry annotations and determine arity:

```mitos
enum Option:
  Some(value of I64)
  None
end
```

Every constructor expression uses parentheses, including nullary constructor calls such as `None()`. Nullary constructor patterns omit parentheses and use the bare name, such as `None`.

## Blocks, bindings, and results

Functions always have a parenthesized parameter list, including `main()`. A block contains zero or more immutable definitions written `name := expression`, followed by exactly one result expression. Definitions are sequential and visible only to later definitions and the final expression.

```mitos
sum(left of I64, right of I64) of I64:
  total := left + right
  total
end
```

There is no assignment or mutation: `:=` creates an immutable binding.

## Expressions

Integer literals are signed 64-bit values. Unary `-` negates an expression. String literals are concrete `String` values enclosed in double quotes. They may use only `\"`, `\\`, `\n`, `\r`, and `\t`; NUL bytes, raw line breaks, unknown escapes, and unterminated literals are rejected. Both the encoded token and decoded value are bounded, and a decoded literal may contain at most 1,048,576 bytes.

```mitos
label := "Mitos\tDelta\n"
```

Binary operators, from highest to lowest precedence, are:

```text
* / %
+ -
= < <= > >=
```

Operators of the same precedence associate left. Arithmetic requires `I64`; comparisons produce `Bool` values formatted as `True` or `False`. Parentheses group expressions.

A lambda starts with `do`, has a parenthesized parameter list, and captures its lexical scope:

A lambda places the same optional finite declaration after its optional result annotation and before `:`: `do(parameters) effect Effect:`, `do(parameters) of Result effect Effect:`, or `do(parameters) of Result effect (A, B):`. Parenthesized rows must be nonempty; no open-tail form is accepted.

```mitos
twice := do(f, value):
  first := f(value)
  f(first)
end
```

The Delta runtime supports closure values. MIR specializes concrete named calls and retains runtime `TypeId` dispatch whenever closure provenance is statically recoverable, including immutable bindings, returned wrappers, constructor fields, and match bindings. Distinct effectful closures selected by a branch or carried in a spread require the `DYNAMIC_EFFECT_CLOSURES` capability: `run` and `aot-run` execute them through generic Delta, while `jit` rejects them before MIR emission. This closure capability is independent of the separately unsupported `SUSPENSION` capability described below; dynamic closures are not the only reason a program can be ineligible for MIR. Both routes are explicit required-feature negotiation, not fallback after native failure.

## Deterministic spreads

A spread carries alternatives through shared computation. References to the same spread stay aligned; independent spreads combine. Gathering preserves the ordered individual results rather than selecting or reducing them.

`spread(first, rest...)` eagerly evaluates one or more branch expressions in source order and produces `Spread of T`. An empty call is invalid. After recursively flattening nested spreads, every alternative must have the same concrete runtime `TypeId`; abstract compatibility or a shared nominal parent is not enough. Flattening preserves the assignments already attached to nested alternatives.

`gather(value)` is strict: `value` must be a spread, and any ordinary value is a positioned error rather than an implicit singleton. It returns an `Array of T` containing every alternative in deterministic order. An ungathered value formats canonically as `spread(a, b)`; a gathered array uses bracket-and-comma formatting such as `[a, b]`. Singleton forms retain their wrappers: `spread(a)` and `[a]`.

Each lowered source node retains a stable origin in `DeltaNode.descriptor`. Reusing a value from the same `spread` origin reuses its branch index, so occurrences correlate rather than multiply:

```mitos
choices := spread(1, 2)
gather(choices + choices)
```

The result is `[2, 4]`, not `[2, 3, 3, 4]`. Distinct origins form a Cartesian product. Its order is lexicographic by origin encounter and then by source branch position: for `left := spread(1, 2)` followed by `right := spread(10, 20)`, `gather(left + right)` produces `[11, 21, 12, 22]`.

Arithmetic and comparison operations, constructors, generic calls, lambda creation/application, and matches lift over compatible alternatives. Generic dispatch and pattern selection occur separately for each resulting concrete alternative. A lifted expression retains the assignment map that produced it, which keeps same-origin references correlated through nested calls and constructors.

Evaluation remains source ordered at the observable boundary: the first branch error or effect is the one reported or performed, even when Delta work is scheduled in parallel. Effect operations do not implicitly accept a spread as one scalar operation argument; write `spread(Effect.op(first), Effect.op(second))` to perform one source-ordered request per branch. A spread is physically represented by a marked core `REPLICATOR` whose principal port has `PARENT` polarity, whose auxiliary ports have `CHILD` polarity, and whose observable marker and origin delimit branch enumeration. Spreads introduce no separate core agent; `SPREAD`, `GATHER`, and array construction are practical Delta operations around that replicator boundary.

## Match expressions

A match scrutinee must evaluate to a constructor. Constructor patterns bind payloads; nullary patterns omit parentheses. `_` is a final wildcard arm. Each arm is a block whose final expression is the arm result.

```mitos
match option:
  Some(value):
    adjusted := value + 1
    adjusted
  None: 0
end
```

A match must use constructors from one enum and be exhaustive unless it ends with `_`.

## Simultaneous parallel bindings

A parallel block has at least two bindings and one final result expression:

```mitos
parallel:
  left of I64 := compute_left()
  right of I64 := compute_right()
  left + right
end
```

Every root sees the scope outside the parallel block, never another root. Phase one materializes and evaluates roots in deterministic source order; phase two joins the values and evaluates the final expression. The threaded Delta runtime may execute phase-one work concurrently while preserving deterministic error precedence.

## Arrays and ordered iteration

`arrayOf(Type, values...)` evaluates the element Type and values once and builds
an immutable `Array of T`. Every value must match that concrete runtime TypeId;
`arrayOf(I64)` is a typed empty array. Affine values cannot be copied into arrays.
`length(array)` returns I64. `at(array, index)` uses a zero-based I64 index and
rejects both negative indices and indices at or beyond the length.

```mitos
main() of I64:
  items := arrayOf(I64, 20, 22)
  forEach item of I64 in items:
    item + 1
  end
  length(items) + at(items, 0) + at(items, 1)
end
```

The block form is `forEach name [of Type] in expression: BODY end`.
The callable form is `forEach(collection, action)`, where `action` takes exactly
one argument. Collection/action are evaluated once; each element gets a fresh
immutable binding. Bodies execute in array order, their results are discarded,
and the loop returns Unit. An empty array does not invoke the body. A loop may
be the block result or precede more definitions/expressions. There is no mutation,
implicit reduction, early-break syntax, or automatic Spread iteration.

Use `gather` explicitly for a Spread. When element types are not inferred,
an annotation such as `items of Array of I64 := gather(choices)` supplies the
concrete collection contract; unknown potential closure values can otherwise
require the existing generic-only dynamic-closure capability.

Loop bodies preserve lexical captures, ordered effects, State snapshots,
abort/resume, and host suspension. Aborting an enclosing handler abandons the
remaining iterations; resuming continues without repeating completed elements.
Pure iteration uses a loop, not a recursive call frame per element or a copy
of the whole input per iteration. Callable intrinsics respect lexical shadowing;
the block form remains the language construct even if `forEach` is locally bound.

MIR supports pure and eligible external-host callbacks. Capturing an enclosing
lexical handler requires `ITERATION_HANDLERS`, which direct `jit` rejects;
`aot-run` chooses generic execution before native emission. State, Cells, host
suspension, and unresolved effectful-closure provenance retain their existing
capability restrictions. No failed native execution is retried generically.

## Effects

Effect declarations and effect rows are part of the typed source and owned `DeltaProgram` schema. An operation is one-shot unless its declaration starts with `multi operation`; multiplicity belongs to each operation, not the whole effect. A handler clause may call `resume(value)`; a one-shot clause may instead return directly, which aborts the captured continuation and erases its unreachable Delta graph.

```mitos
effect Abort:
  abort(message of String) of I64
end

main():
  handle Abort.abort("cancelled\n") + 1:
    Abort.abort(message of String): 42
    return(value of I64): value
  end
end
```

The result is deterministically `42`; the pending `+ 1` continuation is erased. Multi-shot handlers may resume the same continuation more than once. Effect requests preserve source occurrence order across parallel roots. Operations declared on `Console` or `IO` are external host effects: execution requires a compatible versioned host helper explicitly enrolled for the operation, and absence or signature mismatch is a deterministic diagnostic rather than an interpreter fallback. A ready-only helper returns `HOST_READY` (or `HOST_FAIL`) without retaining execution; its program requires `HOST`, keeps `SUSPENSION` optional, and remains MIR-eligible. The standard `jit` path explicitly enrolls the ready-only `Console.print` helper. If a helper may return `HOST_SUSPEND` and resume later, its manifest must require `SUSPENSION`; direct `jit` then rejects before MIR emission and `aot-run` chooses generic Delta.

The representative programs are [`examples/effects_abort.mitos`](examples/effects_abort.mitos) for one-shot abort/eraser cleanup, [`examples/effects.mitos`](examples/effects.mitos) for multi-shot resumption, and [`examples/effects_parallel.mitos`](examples/effects_parallel.mitos) for parallel effects with source-ordered joins.

### Immutable State handlers

`handle COMPUTATION with state := INITIAL:` creates a lexical immutable state snapshot. The state name is visible in operation and return clauses. Stateful clause resumption uses `resumeWithState(value, next_state)`, which commits that explicit next state; stateless resumption remains `resume(value)`. Each multi-shot resumption starts from its own explicit snapshot in source order. A clause that does not resume aborts the continuation without committing a new state. Nested handlers select the nearest lexical handler.

[`examples/state.mitos`](examples/state.mitos) implements `State.get` and `State.put` and returns the computation result plus final state in an immutable nominal `StateResult`. Stateful handler images require `HANDLER_STATE`: `run`, the REPL, and `aot-run` execute them through generic Delta; direct `jit` rejects the unsupported capability before MIR emission.

### Affine Cells

The standard adapter recognizes this exact ordered effect surface:

```mitos
effect Cells of T:
  create(initial of T) of Cell of T
  read(cell of Cell of T) of T
  write(cell of Cell of T, value of T) of Unit
  freeze(cell of Cell of T) of T
end
```

A live cell owns one runtime-local, authenticated, generation-bearing `COPY_AFFINE` storage lease. `read` and `write` validate the element type, runtime, program, generation, bounds, and lifecycle. `freeze` consumes the affine lease and returns the immutable payload. Frozen, stale, released, foreign-runtime, and foreign-program capabilities fail before access.

Live cells cannot be placed in copied constructors, arrays, or spreads, passed to `gather`, captured by a multi-shot continuation, shared by simultaneous parallel roots, exposed through external host ABI 2.0, serialized, reified as a practical value, or returned from the runtime. Independently created branch-local cells may be frozen before a branch returns. There is no `var`, reassignment, mutable field, `SharedCell`, lock, transaction, or mutation operator; `:=` remains an immutable definition.

## REPL persistence

The REPL retains successful type, effect, method, and immutable binding source. Single-line nominal headers such as `abstract Number` and `type I64 is Number` are declarations immediately; they do not wait for an `end`. Annotated bindings such as `x of I64 := 20` persist under the name `x`, and later entries may refer to them. String-valued bindings use the same escaped literal syntax as files.

Entering a method whose name, arity, and parameter signature match a retained method replaces that method in place instead of appending a duplicate. The generic's epoch advances, and semantic dispatch in the next program image observes the replacement. Other methods of the same generic remain installed. Every successful entry reparses the accumulated source and lowers it into a fresh current `DeltaProgram`; any MIR execution is a per-program specialization of that image. `:clear` removes retained declarations, bindings, and epochs.

For example, these are separate successful entries; the second `select` declaration replaces the first and the final call observes the new body:

```mitos
abstract Number
type I64 is Number
x of I64 := 20
select(value of I64) of I64:
  value + 1
end
select(value of I64) of I64:
  value + 22
end
select(x)
```

## AOT artifacts

AOT container **5.0** is a canonical little-endian, manifest-first tagged-record image of Delta schema **5.0** with runtime helper ABI **2.1**. It stores canonical identities/owners, generic coherence, effect rows, typed layouts/copy policies, executable nodes and metadata, and required/optional capabilities. Every span encodes `source_id`. The bounded source-name/module-owner record is always present, including an empty table when appropriate; source contents are never embedded. Artifacts run without their original files. Operation descriptors retain multiplicity; there is no effect-level multiplicity field.

All 13 current records are required, length-delimited ascending singletons. Container 5.0 and helper ABI 2.1 are required exactly. Higher schema minors within major 5 use required-capability negotiation; unknown optional records skip by bounded length, while unknown required, missing, duplicate, misflagged, out-of-order, truncated, overflowing, trailing, or incoherent records fail closed. Unsupported versions are rejected without a compatibility decoder or upgrader. Before allocating decoded collections, the reader checks structural lengths/counts and a cumulative allocation budget; after reconstruction it validates semantic identities, owners, types, rows, layouts, source IDs, local mappings, graph references, and ABI requirements before execution. Runtime registries, handles, pointers, callbacks, refcounts, live resources, contexts, and resumption tokens are never serialized.

`ARRAY_ITERATION` and `ITERATION_HANDLERS` are required capabilities where applicable; `SOURCE_MODULES` is required when the source table is nonempty, not merely because its record exists. After validation, `aot-run` uses MIR only when all required features are supported. MIR excludes `SUSPENSION`, `DYNAMIC_EFFECT_CLOSURES`, `HANDLER_STATE`, `AFFINE_CELLS`, and `ITERATION_HANDLERS`. The external host ABI is **2.0**; the in-process MIR bridge separately negotiates its source-aware diagnostic ABI. The current built-in TypeIds, feature positions, and operation/agent identities are stable.

Source files are bounded to 16 MiB each, decoded string literals to 1 MiB, and AOT artifacts to 64 MiB. Source-graph limits are listed under [Source modules](#source-modules). Runtime worker counts are 1–256.

## Comments

`//` starts a comment that continues to the end of the line.
