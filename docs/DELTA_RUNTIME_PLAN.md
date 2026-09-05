# Mitos executable Delta runtime roadmap

Status: approved direction, new roadmap; runtime milestones below are not accepted.
This document records the target and the evidence required to reach it, not functionality
established by creating the document. The next milestone is **DR-00**.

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
- Existing assurance infrastructure is described in `README.md` and lives under
  `tools/fuzz/` and `scripts/`. The previously reported 137 tests and bounded
  campaigns covered earlier vocabulary work, not this new runtime destination.
- Neither an automatic CPU net scheduler nor a Vulkan net backend is accepted here.
  No runtime execution, benchmark, or new test result is claimed by this document.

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

Use a minimal versioned host ABI for bounded primitives, immutable buffers, Console/IO,
and explicit resource lifecycle/completion operations; preserve existing capability
negotiation rather than inventing a competing library system. Package management and
broad library expansion are not prerequisites. Arbitrary C remains opaque: optimal
sharing evaluation applies to visible nets, not computations hidden inside FFI calls.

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
