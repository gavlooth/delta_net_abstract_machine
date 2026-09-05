# Mitos executable Delta runtime roadmap

Status: approved direction; LS-00/LS-01 language-surface work is implemented and
verified below, with explicit backend capability exclusions. Runtime milestones
remain unaccepted; **DR-00** remains the next executable-net runtime milestone.

## Authority and scope

1. Current explicit user direction outranks recorded architectural decisions.
2. This file is the canonical current Mitos runtime roadmap and anti-drift decision record.
3. Source and reproducible observations establish what exists; a roadmap cannot prove it.
4. `mitos_syntax.md` records the language contract; reconcile conflicts explicitly with
   this plan and user direction before changing behavior, rather than choosing silently.
5. `tasks/prd-mitos-typed-delta.md`, the Delta guides, and `.agents/SESSION_REPORT.md`
   provide design/theory/history, not automatic acceptance of these new milestones.
   Preserve their historical evidence; distinguish superseded plans from completed work.
6. `.agents/PLAN.md` concerns a separate Neovim/Jujutsu plugin, not the Mitos roadmap.

## Approved destination and rejected substitutions

Ordinary Mitos source must lower to **sharing-preserving executable Delta nets**, with
one semantic contract across a serial reference reducer, automatic parallel CPU net
reduction, and Vulkan-compute net reduction. Explicit `parallel` remains supported,
but independent reducible work in ordinary source must be discovered without it.

General native-library interoperability is part of this runtime, not a Vulkan-only
facility. Automatically overlap independent foreign calls when their declared
contracts permit it, without requiring `parallel` blocks. This is parallelism
**between** opaque calls; discovering parallelism inside arbitrary native code is
still a non-goal. General foreign-call scheduling is a CPU milestone, not deferred
until the Vulkan backend exists.

Rejected replacements for this destination:
- A recursive CPU evaluator followed by graph-shaped result reification.
- CPU evaluation plus opaque Vulkan FFI calls presented as a Vulkan net backend.
- Scheduling only explicit parallel roots, or cloning the entire program/net once per
  spread alternative instead of preserving and reducing shared computation.
- Restricting completion to arithmetic, first-order code, or hand-written device nets.
- Renaming ordinary branch enumeration as sharing-preserving optimal evaluation.
- Treating native code, SPIR-V specialization, or tuned ML kernels as exemptions from
  sharing, language, effect, ownership, or result-contract preservation.

Non-goals: a general static type checker, arbitrary automatic parallelization inside
opaque C, universal GPU speedups, a new mutation language, and quantum semantics.
Current `spread`/`gather`/`Spread` are deterministic alternatives; quantum coherence,
interference, amplitudes, and measurement would require separate future semantics.

[Bend](https://github.com/HigherOrderCO/Bend) and
[HVM2](https://github.com/HigherOrderCO/HVM) are architectural references for ordinary
source, executable nets, automatic parallelism, and compiled execution. Their rules,
CUDA implementation, and published claims do not prove Mitos optimality or speedups.

## Evidence-based starting point

- `src/mitos_delta_program.c3`: `DeltaNodeKind`, `DeltaNode`, `NetImage`, and
  `DeltaMethodRoot` encode practical source-free nodes, identities, and signatures.
  The name `NetImage` alone does not establish net-native operational semantics.
- `src/delta_translate.c3`: `translate_delta_program_with_budget` materializes an
  immutable program root, builds effect metadata, and calls `validate_net`.
- `src/mitos_typed_runtime.c3`: `typed_delta_evaluate` switches on `DeltaNode.kind`
  and recursively evaluates inputs/bodies; `run_typed_delta_program` invokes it.
  `typed_delta_evaluate_parallel` orchestrates typed evaluation of selected roots.
- In that file, `typed_delta_finish_result` calls `typed_delta_reify_value` into a
  fresh result net and performs practical readback after obtaining a typed value.
  This is evidence of reification, not proof the source computation ran as rewrites.
- `src/net_model.c3`: `Net` uses generation-bearing slot arenas; `Fan`, `Replicator`,
  and `PracticalAgent` carry polarity-related ports, levels, origins, and resources.
- `src/reductions.c3`: the opening comment explicitly says local interactions are
  coordinator-serialized and future parallel scheduling must replace quiescence
  with slot claims; `practical_interact` rejects stale queued generations.
- Existing lambda/method call paths in `mitos_typed_runtime.c3` consult result types
  and assert runtime compatibility. Complete known-contradiction validation and
  cross-backend preservation remain DR-00/DR-02 obligations, not assumptions.
- `src/delta_runtime.c3` already defines host ABI 2.0, registered handler entries,
  borrowed call/value views, and READY/SUSPEND/FAIL outcomes. The external invocation
  path in `src/mitos_typed_runtime.c3` calls the registered handler and validates its
  result; `Console.print` has a built-in adapter. These non-Vulkan effect adapters
  are an interoperability starting point, not proof of general C bindings or
  automatic concurrent foreign-call scheduling. ABI 2.0 entries do not currently
  describe purity, resource conflicts, reentrancy, or thread affinity.
- Existing assurance infrastructure is described in `README.md` and lives under
  `tools/fuzz/` and `scripts/`. The previously reported 137 tests and bounded
  campaigns covered earlier vocabulary work, not this new runtime destination.
- Neither an automatic CPU net scheduler nor a Vulkan net backend is accepted here.
  No runtime execution, benchmark, or new test result is claimed by this document.

## Approved library-facing language work

The user reopened the library-facing surface to implement modules and a `forEach`
loop. The old core-lock phase's module/import deferral no longer blocks this work.
This is not permission for speculative syntax or a claim of language/backend
completion. Imports/exports and collection construction/access are supporting
mechanisms; a large standard library, mutation syntax, macros, traits, break/continue,
and package/network resolution are not part of these two milestones.

### LS-00 — source modules and public library boundaries
Status: implemented; public-route, source-free artifact, and rejection checks passed.
Contract: an optional `module Name` header identifies a source module; imported
library files declare their module. `import "relative.mitos" as alias` loads a local
dependency. Declarations are private unless marked `export`; imported public names
are accessed through `alias.name`, including types, constructors, functions, and
effects. Exporting a type/enum exposes its public construction/pattern surface.
Imports are compile-time dependencies, not runtime effects or textual inclusion.

Canonicalize source paths, load a diamond dependency once, reject dependency cycles,
duplicate aliases/module identities, missing/private names, and unsupported paths with
bounded source bytes/module counts/depth. Preserve lexical capture and nominal
ModuleKey/SymbolKey ownership independently of aliases; never merge every declaration
into the entry module's identity. Preserve generic method ownership/coherence rather
than using imports to bypass orphan/overlap checks. Imported source diagnostics must
identify their origin. Plain single-file source remains valid.

Gate: actual libraries with private helpers and exported functions/types/effects work
through `check`, `run`, `jit`, and `aot`/`aot-run` within the existing backend capability
contract. Same-module values imported through different aliases retain identity;
different modules' same-spelled nominal types remain distinct. Diamond imports,
private access, duplicate identities, cycles, lexical shadowing, and generic coherence
have executable witnesses. AOT runs after original sources are removed.

### LS-01 — ordered iteration and minimal immutable collections
Status: implemented; ordered generic/native iteration and negotiated generic-only handlers verified.
Contract: `forEach item in collection: BODY end` binds each array element immutably
in a fresh lexical iteration scope. It is also callable as `forEach(collection, action)`
with a unary function. Evaluate collection/action once, visit elements in array order,
discard body results, and return Unit; an empty array performs zero iterations. The
construct may be a block result or precede further block work. There is no assignment,
implicit accumulation, early-break syntax, or implicit iteration over Spread.

Support `arrayOf(Type, values...)`, including a typed empty array; `length(array)`;
and `at(array, index)` with zero-based I64 indices and checked negative/upper bounds.
Array elements obey concrete type/result and existing copy/affinity contracts.
Use `gather` explicitly to turn alternatives into an ordered collection. Loop bodies
retain ordinary closures, effects, State, handlers, and abort/resume semantics; no
replayed prefix after suspension or lost remaining iterations after resumption.
Ordered observations do not authorize a permanent ban on scheduling independent
pure work in the future net backend.

Gate: public generic/MIR/AOT routes agree on typed empty/nonempty arrays, iteration
order/count, nested captures, first errors, and supported effect traces; invalid
types/arity/indices and affine misuse fail deterministically. Exercise abort, resumed
continuations, and existing unsupported MIR effect capabilities honestly. Long pure
loops must not consume a recursive call frame per element or copy their entire input
per iteration. New persistent operations carry explicit capability/version negotiation;
old opcode identities remain stable and malformed images fail closed.

Implementation boundary: loops capturing enclosing lexical effect handlers require
`ITERATION_HANDLERS`. Generic Delta preserves abort, one-/multi-shot resumption,
State, and suspended host execution; direct MIR rejects this bit, and AOT selects
generic execution before emission. Pure loops and eligible external Console loops
remain native. Existing State/Cell/suspension/dynamic-closure restrictions remain.
Schema 4.1/helper ABI 2.1 add explicit iteration/source-module features without
renumbering old operations or changing the AOT v4.0 container or external host ABI 2.0.

Verification checkpoint (2026-09-05):
- `c3c build mitos` and all 156 C3 regressions passed; the ASan launcher also passed
  its full 156-test suite and runtime/JIT/AOT smoke gate.
- A byte-exact 65-check public-route matrix passed on both normal and ASan builds:
  empty/nested/captured/shadowed loops, typed/gathered arrays, abort/multi-shot
  behavior, bounds/type/arity rejection, imported methods/effects/Console, and
  AOT execution after removing source files.
- Twenty ASan route checks preserved native diagnostic origins across imported
  calls, callbacks, frame restoration, parallel workers, type assertions, and bounds.
  Four corrupted source-map/owner artifacts were rejected without sanitizer errors.
- Bounded differential/stateful campaigns passed: 10 examples each, workers 1/2,
  seeds 79/83, and 12 stateful steps with mandatory family coverage.
- A live REPL retained an array, executed callable iteration, and returned 42.
  Examples: `examples/modules/main.mitos` and `examples/iteration.mitos`.

These are bounded correctness results, not a net-runtime performance claim or
exhaustive validation of every feature combination.

LS-00/LS-01 acceptance does not accept DR-00 through DR-08 or complete general parallel
FFI. The minimal foreign binding/data/ownership surface and real native-library
concurrency remain explicitly required by INV-FFI and the corresponding runtime gates.

## Invariants: mandatory at every milestone

**INV-NET — actual sharing.** Preserve Delta interaction rules, opposite endpoint
polarities, stable fan auxiliary identities, replicator levels/status, and observable
origin markers. Same-origin alternatives correlate; distinct origins combine in the
specified order. Do not replace origin identity with reduction levels. Translation,
rewriting, reclamation, readback, and specialization must preserve these properties.

**INV-LANG — practical semantics.** Preserve recursion, lexical closures and captures,
nominal TypeIds and dispatch specificity/ambiguity, constructors, exhaustive matches,
strings, immutable arrays, type reflection/assertions, and existing numeric errors.
`:=` remains immutable; useful programs cannot require explicit parallel annotations.

**INV-SPREAD — eager observations.** Branch expressions remain eager and source ordered
at observable boundaries; nested flattening retains assignments and requires one
concrete alternative TypeId. `gather` is strict and returns ordered arrays, including
singleton wrappers. Shared origins yield `[2, 4]` for gathered `choices + choices`
when `choices := spread(1, 2)`; distinct origins retain Cartesian enumeration.

**INV-EFFECT — deterministic boundaries.** Preserve first-error/effect precedence,
ordered occurrence commits, nearest lexical handlers, one-shot abort/erasure,
multi-shot resumptions, immutable State snapshots, and explicit `resumeWithState`.
Scheduling can speculate pure work, never duplicate or reorder observable effects.

**INV-RESOURCE — ownership.** Preserve copy policies and authenticated generation,
program, runtime, and lifecycle checks. Live Cells remain affine and cannot escape
as final results or be copied into arrays/constructors/spreads, multi-shot captures,
or simultaneous roots. Freeze consumes the lease. External resources are not made
copyable by putting handles in nets or buffers; erasure/cancellation must release once.

**INV-RESULT — annotations are contracts.** Explicit `of I64` results are not hints:
validation rejects a known contradictory result such as a String literal in that
function; unresolved/dynamic results retain runtime enforcement at return boundaries.
Resolve generic result patterns and enforce nominal compatibility for methods,
lambdas, resumed continuations, and host results, including after specialization.
Do not reject an unknown result merely for being unknown; no general static checker
is required. Preserve positioned diagnostics and deterministic failure precedence.

**INV-IMAGE — fail closed.** Source-free images retain canonical identities, spans,
capability requirements, and static contracts; live pointers, leases, suspensions,
and callbacks are runtime-only. Unsupported capabilities are diagnosed before an
ineligible backend starts; never silently restart after an effect or native failure.

**INV-FFI — contract-driven foreign concurrency.** A foreign call is a schedulable
net operation with explicit argument/result, dependency, effect, thread-safety,
affinity, and ownership contracts, not a global serialization barrier by definition.
Ready independent calls with compatible contracts must be eligible to overlap.
Purity does not imply reentrancy; thread safety does not imply effect commutativity.
Unknown contracts take a conservative ordered/nonconcurrent path. Preserve existing
ordered effects at the actual external observation boundary: sorting completion
values cannot undo reordered native I/O. Do not speculate, retry, duplicate, or
coalesce effectful calls merely because arguments match or a continuation is copied.
Ordinary Delta sharing still applies to a shared pure call and its result.

## Milestones and acceptance evidence

A milestone is accepted only with dated, reproducible evidence linked beside its ID:
revision, commands/inputs, backend/device configuration, observed results, and limits.
Until then it remains unaccepted. Dependencies below are acceptance dependencies;
independent implementation work may overlap without claiming its gates passed.

### DR-00 — contract and executable-net design baseline
Dependencies: none. Establish a per-feature matrix for existing generic/JIT/AOT
behavior and the new serial/CPU/Vulkan paths, naming unsupported cases explicitly.
Specify agent ports, demand/continuation rules, sharing boundaries, copy policies,
phase transitions, and deterministic observation ordering for every practical node.
Map result annotation validation and runtime checks, separating known contradictions
from unknown results. Define small source witnesses for each invariant and error path.
Include general foreign-call bindings and scheduling contracts: supported native ABI
signatures/layouts, purity/effect ordering, resource alias/conflict domains, reentrancy,
thread affinity, blocking behavior, callbacks/reentry, and borrowed/retained lifetimes.
Resolve these before scheduler implementation; version/negotiate added requirements
instead of treating existing host ABI 2.0 handlers as implicitly concurrency-safe.
Gate: reviewed rule/ownership matrix covers every current `DeltaNodeKind`, identifies
recursive host-evaluation escape hatches, and has no unexplained semantic boundary.

### DR-01 — executable sharing vertical slice and serial core
Dependencies: DR-00. Lower ordinary source application, lexical binding, duplication,
erasure, recursion, and a primitive result to a net reduced by a serial worklist.
Represent recursive definitions without eagerly unfolding forever; preserve sharing
of captured environments instead of substituting copied trees or whole programs.
Read the answer from the reduced net, not from a separately computed host value.
Gate: source-to-net traces show beta/sharing/erasure and recursive progress; repeated
use of an expensive shared value avoids repeated semantic work. Reduced-net readback
matches the existing evaluator and small independent semantic witnesses.
This is an early vertical slice only; arithmetic success cannot accept DR-02 or DR-08.

### DR-02 — full practical serial reference and differential corpus
Dependencies: DR-01. Give net-native rules to recursion/closures, nominal generic
calls, constructor payloads, matches, strings, arrays, reflection/assertions, spreads,
gather, parallel joins, handlers, resumptions, State, Cells, and host boundaries.
Keep dispatch and storage helpers bounded leaf operations; they cannot recursively
evaluate arbitrary Mitos bodies behind practical-agent tags. Define demand and
sequencing so eager errors/effects survive erasure and sharing transformations.
Build a differential corpus from existing examples/assurance cases plus interacting
features: recursive closures through constructors/matches, correlated and independent
spreads, dynamic result mismatches, multi-shot state, affine rejection, abort cleanup,
and suspended host results. Use independent expected outcomes for intentional fixes.
Gate: serial net evaluation matches values, concrete types, ordered effect traces,
errors/spans, and resource lifecycles across that matrix; known contradictory returns
fail validation and unknown invalid returns fail at runtime. The serial net reducer
becomes the reference for later backends, not an unexamined replacement oracle.
Include typed bindings/adapters to non-Vulkan native libraries in the host matrix.
Specify supported scalar/buffer/resource representations and reject unsupported
signatures/layouts before calling native code. Preserve serial foreign-call results,
ordered effects/errors, and cleanup as the reference for concurrent execution.

### DR-03 — automatic parallel CPU reduction
Dependencies: DR-02. Schedule redexes exposed by ordinary source, not just explicit
roots. Define a complete rewrite footprint including shared-boundary endpoints;
claim it, revalidate generations/connectivity, and publish rewiring atomically to
observers. Pair-only locking is insufficient when different redexes touch one boundary.
Specify lock/claim order, conflict retry, fairness, and completion detection including
in-flight work. Publish initialized allocator slots before queue exposure; forbid
retained unstable pointers, ABA reuse, and reclamation before all readers/claims end.
Handle allocation failure without exposing half-rewrites; phase changes require real
quiescence, not merely an empty queue. Preserve deterministic effect/error commits.
Gate: adversarial overlapping rewrites, allocation/reuse pressure, cancellation, and
varied worker schedules preserve validated nets and DR-02 observations; ordinary
recursive/shared workloads visibly perform concurrent redex work without annotations.
Integrate general foreign-call readiness and conflict/affinity checks into scheduling.
Use bounded host execution capacity for blocking calls rather than blocking every net
worker or spawning an unbounded thread per call; count in-flight calls in quiescence.
Gate additionally: real independent non-Vulkan native calls overlap without explicit
parallel syntax, while dependent/conflicting/ordered calls remain correctly sequenced.
Exercise thread-affine and nonreentrant adapters, continued net progress during a
blocked call, adverse completion/error order, capacity pressure, and cancellation.

### DR-04 — portable indexed execution image and Vulkan capability baseline
Dependencies: DR-02. Define versioned fixed-width node/port/wire indices, generation
and claim fields, tagged payload buffers, roots, origins/levels, and work/effect queues.
Specify checked offsets, alignment, byte order, capacity arithmetic, ownership, and
host/device transfer semantics; never upload host pointers or live native handles.
Validate the image on a CPU interpreter of the device layout before GPU execution.
Query the actual Vulkan API/features, SPIR-V target, integer/atomic support, memory
model, storage limits, alignment, descriptor limits, queue support, and dispatch sizes.
I64 semantics must use a validated supported implementation or reject that device;
subgroups, 64-bit atomics, and memory coherence are not assumed from GPU branding.
Gate: round-trip nets preserve topology/metadata and DR-02 observations; malformed,
overflowing, and unsupported images/devices fail clearly with recorded capability data.

### DR-05 — Vulkan net-reduction vertical slice
Dependencies: DR-03, DR-04. Implement actual device redex claiming/rewriting and
publication over indexed nets, with bounded reduction dispatches and explicit buffers
for queued, in-flight, deferred, completed, failed, and host-boundary work.
Use correct shader memory ordering and host barriers; no global synchronization by
assuming all workgroups run together. Establish quiescence between reduction phases,
canonicalization/cleanup, and readback; include producers and pending effects.
Bound node/queue growth and counter arithmetic. Overflow must preserve resumable state
for a specified safe growth/retry path or fail deterministically without corrupting it.
Handle device loss, cancellation, dispatch limits, and allocation failure explicitly.
Gate: ordinary source with sharing/recursion executes measurable device net rewrites,
matches the serial reference, and survives tiny-capacity/dispatch-boundary cases.
This proves a device slice, not full Mitos GPU evaluation or a performance claim.

### DR-06 — full Vulkan semantics and asynchronous resource boundaries
Dependencies: DR-02, DR-05. Extend the device path to the complete DR-02 matrix;
practical dispatch/match/data/spread work must not silently revert to CPU interpretation.
Keep external I/O and nonduplicable resource adapters at explicit host boundaries:
queue ordered requests, retain suspended net ownership, and inject validated completion
values exactly once. Carry generation/epoch/occurrence identity across asynchronous
completion, failure, cancellation, and teardown; reject stale/double completion.
State and Cells keep their language semantics; a privileged host adapter may own a
live lease, but device copies of an index never become extra ownership or authority.
Gate: mixed recursive/spread programs cross ready/suspend/fail/abort boundaries with
identical results, effect traces, errors, and exactly-once resource retirement on
serial, parallel CPU, and Vulkan paths, including adverse completion orders.
Reuse the general CPU host-call service for device-originated foreign operations:
Vulkan shaders cannot call arbitrary CPU function pointers. Suspend only dependent
net work; continue eligible device reduction and independent host calls. Include
non-Vulkan native-library calls in this cross-backend acceptance evidence.

### DR-07 — optional native and SPIR-V net-region specialization
Dependencies: DR-02; CPU integration also DR-03, device integration DR-06.
Specialize validated net regions with explicit entry/exit, sharing, effect, allocation,
resource, and result contracts. Preserve unconsumed shared boundaries and expose work
accounting; invalidate stale code when program/type/dispatch identities change.
Gate for any enabled specialization: compare against unspecialized nets on the same
corpus and sharing witnesses, including failure/deoptimization before observable
commit. No whole-program branch clones or opaque interpreter calls count as fusion.
This optimization is optional; DR-08 must remain achievable without enabling it.

### DR-08 — workload acceptance, honest performance, and clean cutover
Dependencies: DR-03, DR-06; DR-07 only for specializations actually enabled.
Run real source workloads: recursive tree processing with closures/nominal dispatch,
string/array transformation, correlated spread search, and state/effect pipelines.
Include inherently serial, low-parallelism, and sharing-heavy controls; tuned ML leaf
kernels may supplement these workloads but cannot replace net-runtime acceptance.
Include independent and dependent non-Vulkan foreign calls, plus blocking host work
overlapped with net reduction. Separate native-library time, host queueing, concurrency,
and any library-internal threads from net rewrite work; do not claim FFI overlap proves
parallelism inside the native library or substitutes for CPU/Vulkan net acceptance.
Report input sizes, expected outputs, hardware/drivers, repetitions/variance, and
cold/warm compilation separately from end-to-end and steady-state execution time.
Account for lowering/materialization, rewrites by rule, duplicated versus shared work,
allocations/peak memory, claims/retries, queue traffic, transfers, dispatches, host
waits, and readback. Count output-size cost separately; raw rewrites/sec is not proof
of less semantic work. Compare serial net, parallel CPU, and Vulkan on identical jobs.
Gate: full matrix passes through public execution routes, ordinary-source parallelism
is demonstrated, sharing witnesses avoid redundant work, and at least one substantial
net workload shows repeatable CPU scaling and one shows Vulkan end-to-end benefit.
Publish negative results and supported limits; failed performance gates mean further
work, not weakened semantics or renamed completion. Remove obsolete execution paths
and migrate callers/docs without hidden fallbacks. No universal optimality claim is
allowed without a stated calculus, cost model, and proof beyond these measurements.

## Library boundary and change protocol

Build on the versioned host ABI for general native-library bindings/adapters, immutable
buffers, Console/IO, and explicit resource lifecycle/completion operations; preserve
existing capability negotiation rather than inventing a competing library system.
Long-running/blocking native operations are supported scheduling targets, not excluded
because early host primitives were bounded. Package management and broad library
expansion are not prerequisites. Arbitrary C remains opaque: optimal sharing applies
to visible nets, not computations hidden inside FFI calls.

Foreign scheduling must distinguish:
- Pure, reentrant operations over immutable/disjoint inputs: automatically run ready
  independent calls concurrently, subject to capacity and declared affinity.
- Mutable-resource operations: use authenticated ownership and alias/conflict domains,
  including foreign global state, not merely unequal handle values. Overlap only if
  the established effect contract permits it; disjoint buffers alone do not prove this.
- Ordered observable I/O: preserve invocation/observable commit order. Parallel
  preparation is valid only when it has no early observable effects and the adapter
  genuinely supports an ordered commit boundary; result buffering alone is insufficient.
- Nonreentrant or thread-affine libraries: serialize the relevant conflict domain or
  dispatch on the required thread, without serializing unrelated eligible foreign work.

Binding metadata is an explicit trust contract, not a proof about arbitrary C. Do not
infer purity or thread safety from a symbol name, C signature, or Vulkan association.
Validate supported calling conventions, layouts/lengths, result contracts, and resource
access before invocation; ordinary in-process FFI is not a native-code sandbox.
Do not retain ABI 2.0 borrowed views across return or asynchronous submission. Retained
buffers, callbacks, handler contexts, and library code need explicit lifetime ownership
until work and permitted callbacks have retired. Define cancellation honestly: dropping
a continuation does not stop an in-flight native call, undo an external effect, or allow
its buffers/library to be freed. Reuse authenticated completion identity and exactly-once
retirement; never implicitly replay a call after failure or cancellation.

Before each change, name its milestone, invariants, dependencies, and acceptance
witnesses. Compare implementation claims with source, not historical checkmarks.
A changed user decision must update this plan and affected contract/evidence together;
record the superseded decision and reason, never silently reinterpret the destination.
New discoveries update current-state evidence and gates without fabricating acceptance.
The native read-only `MitosArchitecture` advisor in root `WATCHDOG.yml`, enabled by
project `.omp/config.yml`, checks proposals against these IDs; it is not a test oracle.
Use `/advisor status` to inspect activation and `/advisor on` when needed; config edits
do not guarantee refresh of an already-running session. Final reports must distinguish
milestone acceptance, bounded experiments, known gaps, and overall DR-08 completion.
