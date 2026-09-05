# Mitos language and architecture requirements

## Authority and runtime scope

Mitos is a dynamically typed expression language with immutable bindings and concrete
nominal runtime types. Its sole executable semantic image is an owned typed
`DeltaProgram`. Source parsing and lowering establish that image once; generic
execution, MIR specialization, and portable artifacts consume its semantics rather
than independently compiling the surface language.

The [syntax reference](../mitos_syntax.md) is the canonical source-language contract,
including modules, dispatch, effects, State, Cells, spreads, arrays, iteration, and
REPL behavior. This document specifies the shared architecture and safety obligations.
[Delta nets](../docs/DELTA_NETS.md) describes the sharing calculus.
The [runtime roadmap](../docs/DELTA_RUNTIME_PLAN.md) specifies the planned executable-net
backend and its acceptance gates; **DR-00 through DR-08 remain unaccepted**.

Today, the practical runtime recursively evaluates `DeltaNode`s and reifies the
result into a net. Local interactions are coordinator-serialized. Neither an owned
`NetImage`, explicit `parallel` roots, nor MIR specialization establishes an automatic
parallel net reducer. The target is ordinary source lowered to sharing-preserving
executable Delta nets, evaluated by a serial reference, automatic parallel CPU, and
capability-validated Vulkan-compute backend. General independent native-library calls
must also overlap automatically on CPU under explicit contracts. Opaque Vulkan FFI,
whole-program branch cloning, or scheduling only explicit roots cannot satisfy that
roadmap.

## Language requirements

### Types, dispatch, and diagnostics

- Runtime values carry valid concrete `TypeId`s; bindings are immutable names, not
  mutable typed storage. Optional `of` annotations constrain dispatch and assert
  resulting values without implicit conversion. Unannotated parameters/results mean
  `Any`.
- Nominal types have at most one supertype and an acyclic hierarchy. Concrete types
  are final; abstract types cannot be instantiated. Parametric applications are
  canonical interned identities with checked constructor arity and parameter kinds.
  Registry growth and subtype traversal are bounded.
- `of` is right-associative; multiple type arguments use a grouped tuple. `is` belongs
  only in type headers. A single uppercase signature identifier is an implicit method
  type variable whose repeated occurrences must bind consistently. Bound variables
  apply to result constraints and method-body type references.
- Methods form generic functions by name and arity. Dispatch uses all concrete
  argument types at weak-head form and chooses the unique most-specific applicable
  method by nominal/parametric containment, never declaration order. Inspecting a type
  tag must not duplicate a shared argument; signature matching must not allocate
  ordinary graph values. Exact duplicate signatures are rejected in source programs;
  REPL replacement follows its explicit signature/epoch contract.
- An absent method produces `MethodError` with the generic and concrete argument
  tuple. Incomparable maximal candidates produce `AmbiguousMethodError` with stable
  candidate signatures. Type failures identify expected/actual nominal types and
  preserve source origin/position; type-variable conflicts identify the binding.
- Typed bindings, fields, constructor payloads, and function/lambda results enforce
  their runtime contracts. Known-contradiction result validation remains a planned
  DR-00/DR-02 obligation, not a completed general static type checker; unknown results
  retain runtime enforcement rather than being rejected merely for being unknown.
- Reflection consists of first-class nominal type values, `typeOf`, type identity
  equality/dispatch, and `assertType`. Canonical formatting uses `Type of T` and `of`
  applications, not a mutable registry or unrestricted metadata API.

### Expressions and library boundaries

The syntax reference defines signed I64 arithmetic/comparison and errors, bounded
escaped Strings, lexical closures, typed constructors, exhaustive enum matches,
sequential immutable definitions, and source-ordered simultaneous parallel bindings.
Every parallel root sees only the enclosing scope; the result is evaluated after
joining the roots. Concurrency must preserve deterministic first-error precedence.

Local modules use compile-time relative imports and explicit exports. Canonical
module/symbol identity is independent of aliases and display spelling. Diamonds load
once; cycles, duplicate identities, private access, alias shadowing violations, and
orphan/incoherent imported methods fail deterministically. Exporting a concrete type
or enum exposes its constructor surface. Source-free artifacts do not need imported
files at execution time. Package/network resolution and cross-artifact linking are
not current interfaces.

Immutable `arrayOf`, `length`, and bounds-checked `at` support ordered `forEach` in
block and unary-callable forms. Collection/action are evaluated once, each element
receives a fresh lexical binding, results are discarded, and the loop returns Unit.
An empty array invokes no body. No implicit Spread iteration, accumulation, mutation,
or early break is provided. Pure loops do not consume a recursive call frame per
element or copy the entire input per iteration. Lexical handlers, abort/resume, State,
and suspension preserve completed prefixes and remaining iterations. Capturing an
enclosing effect handler is honestly generic-only under `ITERATION_HANDLERS`.

### Deterministic alternatives

`spread` is a reserved nonempty eager built-in producing `Spread of T`; `gather` is a
reserved strict observation producing an ordered `Array of T`, never an implicit
singleton conversion. Nested spreads flatten while retaining origin assignments and
require one identical concrete alternative `TypeId`, not just a common abstract
parent. Each lowered source node retains its stable origin in `DeltaNode.descriptor`.
Repeated references to one origin correlate branch indexes; distinct origins form a
lexicographic Cartesian product in origin-encounter and source-branch order.

Arithmetic/comparison, constructors, generic calls, lambda creation/application, and
matches lift over compatible alternatives, retaining their assignments and dispatching
on each concrete alternative. Eager errors and effects remain source ordered under
every supported backend/worker count. Effect operations are explicit branch boundaries,
not implicit scalar consumers of spreads. Ungathered formatting is `spread(a, b)` and
gathered formatting is `[a, b]`, retaining singleton wrappers.

The observable physical boundary is a marked core `REPLICATOR`, with `PARENT`
principal polarity, `CHILD` auxiliaries, and a stable origin distinct from reduction
level. Practical spread/gather and array operations do not introduce a second sharing
calculus or separate core sharing agent. `Spread` retains built-in `TypeId` 10;
opaque `Cell` has built-in `TypeId` 11.

### Effects, State, and affine resources

Effects are nominal and optionally parametric. Qualified operation calls need no
additional perform syntax. Finite inferred/explicit effect rows belong to methods and
lambdas; explicit rows are assertions, and transitive inference is bounded. The source
has no open-row-tail syntax. Multiplicity belongs solely to each operation: one-shot
by default, `multi` only on operations that permit repeated resumption.

Handlers select the nearest lexical boundary. One-shot continuation reuse fails;
returning without resumption aborts and erases unreachable continuation work.
Multi-shot paths preserve source resume order and sharing rules. Handler scope,
continuation generations/ownership, and deterministic external effect commits must
survive parallel scheduling and stale work. There is no implicit multi-shot behavior,
ambient thread-local handler model, native-stack unwinding contract, or unordered I/O.

State handlers thread explicit immutable snapshots with
`resumeWithState(value, next_state)`. Stateless clauses use `resume(value)`. Abort
commits no next state; each multi-shot path receives its explicit snapshot; nested
handlers remain independent and nearest-scoped. State may be returned with a result
in an immutable nominal value.

`Cell of T` is opaque and affine; only the privileged `Cells of T` effect adapter
creates live values. Its exact ordered operations are `create`, `read`, `write`, and
consuming `freeze`, as specified in the syntax reference. Every live cell owns a
runtime-local authenticated generation-bearing `COPY_AFFINE` lease. Access validates
type, bounds, runtime, program, generation, and lifecycle. Freeze consumes the lease
and returns its immutable payload. Frozen/stale/foreign/released capability use fails.

Live Cells cannot escape as final results, be practically reified, cross the external
host ABI, be serialized, or be implicitly copied into constructors, arrays, spreads,
multi-shot captures, or simultaneous roots. Independently created branch-local cells
may be frozen before returning. Erasure, handler exit, abort, cancellation, and partial
construction release owned storage exactly once. No implicit alias, snapshot,
copy-on-write, synchronized sharing, mutable field/binding, or mutation operator is
introduced by the resource adapter.

## Owned image and backend interfaces

```text
source graph -> owned Program/type syntax -> typed DeltaProgram / NetImage
                                            -> generic Delta execution
                                            -> per-program MIR specialization
                                            -> portable AOT artifact
artifact -> validated owned DeltaProgram -> capability-selected execution
```

- Owned source syntax and persistent metadata must not borrow parser token lifetimes.
  `DeltaProgram` owns identities, types, constructors, generics/methods, primitives,
  effect signatures/rows, practical nodes, roots/joins, spans, and graph metadata.
  Executable operations use typed descriptors rather than post-readback name matching.
- `ModuleKey` and `SymbolKey` are structural allocator-owned identities with explicit
  clone/deinit/equality. Core, default, and REPL keys are reserved. Hashes and display
  names alone never establish identity. Generic ownership and cross-owner coherence
  apply equally to loaded source and reconstructed artifacts.
- `ResolvedEffectRow` owns sorted unique required `EffectId`s and an optional canonical
  symbol tail. Normalization, clone/deinit, equality, and membership share one contract;
  parsed source rows remain separately owned.
- `LayoutDescriptor` carries kind, copy policy, explicit sized/unsized state, checked
  size/stride, nonzero power-of-two alignment, element `TypeId`, and stable key, never
  a runtime address. Unsized/abstract layouts cannot be allocated. Type metadata has
  program lifetime; ordinary net resources use stable-slot generations and erasure.
- Preserve opposite-polarity wires, fan auxiliary identity, replicator levels/status,
  observable origins, exact ownership, stale-generation rejection, and eraser
  reclamation. MIR is the only native JIT and specializes the current Delta image;
  it cannot define a competing source evaluator or silently fall back after failure.
- Concrete call tuples specialize; unresolved tuples use runtime `TypeId` dispatch.
  MIR supports recoverable closure provenance and eligible ready-only external calls.
  It does **not** advertise `SUSPENSION`, `DYNAMIC_EFFECT_CLOSURES`, `HANDLER_STATE`,
  `AFFINE_CELLS`, or `ITERATION_HANDLERS`. Direct `jit` rejects required exclusions
  before emission. After validation, `aot-run` uses the same required-feature predicate
  to select generic Delta when needed, not as recovery from native failure.
  Feature eligibility does not prove every value representation can be specialized:
  unannotated enum-match results used by integer primitives can still be rejected
  as nonconcrete by MIR, while generic execution succeeds. Concrete payload/result
  contracts support that path; native rejection does not trigger a retry.
- REPL retains successful source declarations/bindings and reparses/lowers a fresh
  image per successful entry. Same-name/arity/parameter-signature replacement advances
  only that generic's epoch; the next applicable call observes it without world-age
  restrictions. `:clear` removes retained source and epochs.

## Persistence and host contracts

The current persistence contract is **AOT container 5.0**, **Delta schema 5.0**, and
**runtime helper ABI 2.1**. The external host-call ABI is separately **2.0**. AOT is a
portable source-free semantic artifact, not native object/executable/library emission.
No other major layout is decoded or upgraded.

The canonical little-endian header carries major/minor versions, header length, and
checked artifact length. A required manifest is the first tagged record. All 13
current records are required ascending singletons with checked payload lengths;
the record format distinguishes REQUIRED from OPTIONAL for capability negotiation.
Every span encodes `source_id`. Every artifact includes the bounded source-name/module-owner
record, including an empty table when appropriate. `SOURCE_MODULES` is required when
that table is nonempty, not merely because the record exists. Source
contents and surface ASTs are not embedded. Effect-level multiplicity metadata does
not exist; operation descriptors retain multiplicity.

Persist canonical identities/owners, generic coherence and local mappings, resolved
rows, layouts/copy policies, constructors/primitives, executable nodes, origins,
observable markers, static handler roots/signatures, and required/optional capabilities.
Runtime registries, storage handles, pointers, callbacks, refcounts, borrowed views,
live resources, contexts, and suspension/resumption tokens must never be serialized.

Container 5.0 and helper ABI 2.1 are required exactly. Higher schema minors within
major 5 negotiate capabilities: every required feature/record must
be supported, unknown optional records skip exactly by checked length, and overlapping
required/optional feature bits fail. Reject unknown required, missing, duplicate,
misflagged, out-of-order, feature-incoherent, truncated, overflowing, and trailing
records. Prove structural lengths/counts and cumulative allocation budgets before
allocating; after reconstruction validate identities, owners, types, rows, layouts,
local mappings, ports/wires/origins, source IDs, and ABI fields before execution.
Named feature positions and current operation/agent identities remain stable, including
effect/handler/resume/abort tags 32–35. `ARRAY_ITERATION`, `SOURCE_MODULES`, and
`ITERATION_HANDLERS` are negotiated requirements where applicable.

External operations require explicit enrollment of an exact compatible versioned
operation slot. Missing or mismatched helpers fail deterministically. Ready-only
helpers return `HOST_READY` or `HOST_FAIL`, require `HOST`, and leave `SUSPENSION`
optional. The standard direct JIT enrolls ready-only `Console.print`. A helper that
may retain execution and return `HOST_SUSPEND` requires `SUSPENSION` and generic Delta.
Borrowed ABI views cannot outlive their call. Suspension tokens are runtime-bound,
single-consumption capabilities; stale, duplicate, cross-runtime, and persisted-token
use must fail before resumption. Static capability requirements never confer live
resource authority.

General native binding syntax and automatic foreign-call scheduling are planned,
not supplied by host ABI 2.0. The runtime roadmap's INV-FFI and DR gates require exact
signature/layout, effect/dependency, resource conflict, reentrancy/affinity, blocking,
callback/reentry, lifetime, cancellation, and exactly-once completion contracts.
Independent eligible calls must overlap without explicit `parallel`; ordered native
I/O remains ordered at its actual external observation boundary. Sorting returned
values cannot repair reordered effects, and opaque calls do not expose their internal
computation to net sharing.

## Resource limits and assurance obligations

Source loading is bounded to 256 files, import depth 64, 16 MiB per file, 64 MiB total,
8192 graph declarations, and 4096-byte paths. Decoded string literals are bounded to
1 MiB; AOT artifacts to 64 MiB. Runtime worker counts are 1–256. Parser nesting,
registry growth, inference, decoding, allocation, and retained runtime resources must
preserve their checked implementation ceilings rather than relying on trusted input.

Every owned allocation needs a matching cleanup path for success, cloning, partial
failure, abort, cancellation, and teardown. Allocation arithmetic is checked before
use; authenticated ownership/generation/lifecycle checks precede access. No tracing
GC, raw-pointer persistence, hidden backend retry, or implicit affine replication
substitutes for these obligations.

Supported public routes must agree on canonical values/types, ordered effects,
deterministic errors/spans, and resource retirement; unsupported capabilities must fail
before ineligible execution. The [assurance tooling](../README.md#assurance) provides
regression, differential/stateful, malformed-input, and sanitizer routes. Bounded
results are evidence only for the exercised configurations, not automatic acceptance
of executable-net correctness, general FFI concurrency, CPU scaling, or Vulkan benefit.

Structural typing, traits, unions, macros, implicit conversion, unrestricted reflection,
ambient mutation, probabilistic/quantum choice, and a general static checker are not
current language contracts. The planned automatic CPU/Vulkan runtime is not a language
non-goal; its full scope and honest performance obligations remain in the roadmap.
