# Mitos executable Delta runtime roadmap

Status: **Delta runtime incomplete.** A functional executable-net cutover exists,
but backend presence and bounded output parity do not establish the target runtime.
The 2026-09-12 source audit reopened owned-plan/incremental-scheduler acceptance.
The corrective integration below is a bounded repair, not completion of that work.

## Authority and scope

1. Current explicit user direction outranks recorded architectural decisions.
2. This file is the canonical current Mitos runtime roadmap and anti-drift decision record.
3. Source and reproducible observations establish what exists; a roadmap cannot prove it.
4. The [syntax reference](../mitos_syntax.md) records current language behavior;
   reconcile conflicts with this plan and user direction before changing semantics.
5. The [requirements contract](../tasks/prd-mitos-typed-delta.md) records current
   architecture and safety obligations; [Delta nets](DELTA_NETS.md) records the calculus.
   Neither document automatically accepts runtime milestones.
6. [`.agents/SESSION_REPORT.md`](../.agents/SESSION_REPORT.md) retains chronological
   evidence. [`.agents/PLAN.md`](../.agents/PLAN.md) concerns a separate Neovim/Jujutsu
   plugin, not the Mitos roadmap.
7. An earlier stop to optimization churn scoped resumed work to the functional net
  transition and concrete regression repair; that pause is retained as history. Current
  user authorization supersedes it for CMS-1..7, including CPU scaling (CMS-6) and
  Vulkan end-to-end benefit (CMS-7), under the written DR-08 gates. No DR gate is
  waived or accepted by authorization alone.
8. The user's subsequent granular-planning instruction preserves the basic Delta
  abstract-machine implementation and the no-GC approach. The [GP work packages](#granular-execution-plan-gp)
  refine this roadmap around the existing stable slot arenas; they do not authorize
  replacing Delta with HVM, replacing the allocator, or weakening language semantics.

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

## Current implementation boundary

Functional checkpoint, 2026-09-07: the repaired executable-net runtime passes all
171 C3 regressions plus the bounded differential and mandatory stateful campaigns.
The symbolic multi-module application passes 36 exact checks (33 execution
outcomes and three AOT writes): serial, CPU4, JIT, actual Vulkan, and source-free
AOT agree on successful values and positioned division/method errors; its imported
native `IO.abs` binding reaches libc `llabs` on each live backend and rejects I64
minimum before the C call. Copied module sources are deleted before source-free
AOT execution. This is functional and bounded resource evidence, not exhaustive
lifecycle proof, fresh performance measurement, or acceptance of DR-08.

- `src/mitos_delta_program.c3` is compile-time typed IR and semantic metadata.
  `src/mitos_net_compile.c3` produces finite executable Fan subnets, not recursive
  source-node evaluation callbacks.
- `src/mitos_net_runtime.c3`, `mitos_net_values.c3`, `mitos_net_effects.c3`, and
  `mitos_net_iteration.c3` implement practical graph reductions and graph readback.
  Calls, captures, handlers, resumptions, State, Cells, and iteration remain nets.
- `src/delta_serial.c3` supplies reference demand order; `src/delta_cpu.c3`
  schedules bounded, generation-checked worker waves over disjoint footprints.
  Practical preparation and publication remain coordinator-owned.
- `src/mitos_net_host.c3` supplies host ABI 3.0: bounded native workers, explicit
  observation/reentrancy/affinity/conflict contracts, authenticated completion,
  and retained resource lifetimes. Unknown contracts remain ordered.
- `src/delta_vulkan*.c3`, the shared indexed C/GLSL rules in `csource/`, and
  `shaders/delta_net.comp` execute device graph rewrites. The portable indexed
  reference and validator are not a CPU fallback for device execution.
- `src/mitos_jit.c3` and `csource/mitos_mir_bridge.c` specialize eligible local
  graph reductions. Unspecialized work stays on the same graph runtime.
- REPL and source-free AOT use executable graph images. The old recursive
  evaluators, result-reification path, and runtime-helper ABI have been removed.
- Bounded CPU/Vulkan execution demonstrates an independent computed operand
  reaching a pure native call while another pure call is blocked, including
  recursive nominal dispatch and wide ordinary-source joins. Earlier native
  failures retain precedence over later arithmetic and nominal errors.
  Retained-completion probes cover authentication, cancellation acknowledgement,
  exactly-once release, and conservative ordering for unknown conflict domains.
- Four workload families pass 20 exact-output comparisons through public serial,
  CPU4, JIT, Vulkan, and source-free AOT routes. Assurance passes 165 regressions
  and bounded fuzz campaigns; 56 focused graph/native/classifier tests pass under TSan.
- DR-08 remains unaccepted. On 64 independent depth-16 traversals, a one-worker
  CPU-scheduler control takes 1.131–1.167 seconds after the current optimizations,
  versus 1.156–1.225 for 2/4/8 workers. Concurrency is observed, but additional
  workers do not reduce time.
- Method selection considers only populated applicable candidates, including when
  an earlier same-type generic method rejects heterogeneous arguments. Counted
  binding and spread-assignment scratch no longer clears unused array tails.
  Eight serial/CPU4 Memcheck workload runs and the six-mode dispatch regression
  pass. The recursive control drops from 700.75M to 638.36M instruction references
  with identical work and graph growth; overlapping timing ranges establish no
  wall-clock speedup or worker scaling from this change.
- Nullable checked arena lookup consolidates membership and fetch in peer/value
  traversal and the practical eraser sweep, retaining active-generation checks,
  mutex/coordinator leases and claimed-pointer lifetimes. Blocked erasers remain
  registered, with unchanged scan order: continuation retirement can enable one
  without rewiring. The recursive control drops from 638.36M to 596.93M and then
  573.84M instruction references with unchanged work. Five substantial CPU4 pairs
  measure 1.876–1.944 seconds before the eraser change and 1.735–1.765 afterward
  (about 7.13% lower median). A final one-worker scheduling control still overlaps
  CPU4 timings, so this is less coordinator work, not demonstrated worker scaling.
- Checked arena accessors are explicitly inline; the documented optimized build
  uses `-O2 --safe=yes --single-module=yes`, retaining all checks and development
  defaults. Within single-module controls, instruction references fall from
  523.70M to 466.40M and substantial CPU4 medians from 1.562 to 1.470 seconds
  across three pairs, with identical work/growth. Text grows by 175,776 bytes
  (5.96%); separate-module annotations alone establish no gain. This compiler
  optimization is not worker-scaling or Vulkan end-to-end evidence.
- An exact `trusted_prepare`/`prepare_leaf` match retains an existing coordinator
  lease only for integrated metadata-only classifiers. Unknown/replaced callbacks
  still run unlocked; the revocation regression waits for another thread's
  actual graph observation. Generic and native metadata adapters opt in, not
  foreign functions. Instruction references fall from 466.40M to 365.30M; five
  substantial CPU4 pairs lower the median from 1.492 to 1.186 seconds (20.48%),
  with unchanged work/growth. The renewed one-worker control above still wins.
- Inline and mixed-storage String equality uses length-bounded libc comparison,
  retaining empty-slice guards, stored-handle authentication and readback lifetimes.
  Three CPU4 pairs on 16 independent depth-16 checks of 1 MiB Strings lower the
  median drive from 0.984 to 0.774 seconds (21.35%), with identical output,
  20,784 reduction steps, 4,401 beta reductions, 12,227 practical reductions and
  unchanged graph growth. This is intrinsic-operation savings, not worker scaling.
- An isolated String-only worker transaction compares borrowed inline bytes after
  generation/boundary claims and publishes the Bool at coordinator quiescence.
  Stored Strings and recursive aggregate equality remain outside that experiment.
  Seven independent final-byte comparisons of 1 MiB operands produce matching
  results and work across a matching one-worker scheduler and CPU2/4/8.
  Four serially launched, rotating-order repeats give median drives of
  8.332/8.240/8.360/9.226 ms respectively, with overlapping ranges despite
  observed String-comparison overlap. Selected sharing, spread, error, complete
  workload, Memcheck and TSan checks pass; these are not exhaustive lifetime
  proofs. The prototype is not retained: this bounded experiment establishes
  neither substantial worker scaling nor end-to-end benefit.
- Template instantiation and owned inline String replication allocate uninitialized
  byte buffers, then fill their entire length before publication. Ownership,
  payload charging, failure handling and immutable storage policies are unchanged.
  In the matching isolated one-worker experiment, all-thread drive instruction
  references fall from 9,603,178 to 8,799,411 (8.37%) with unchanged output/work.
  Six alternating-order pairs have overlapping drive ranges despite medians
  of 8.326/7.968 ms, so no wall-clock improvement or scaling is established.
  The retained two-line allocation change passes 25 public-route comparisons,
  selected CPU4 Memcheck cases and the 165-regression assurance entrypoint.
- Practical sharing transfers an owned inline String leaf's byte allocation to its
  first replica only after all fallible staging; remaining replicas still copy.
  Failed staging leaves the source owner intact, and publication transfers its
  payload charge exactly once. Stored handles, resource preflight and sharing
  boundaries are unchanged. The depth-16 String control avoids 514 allocations
  and copies totaling 514 MiB with unchanged output, reduction work and graph growth.
  Four fresh CPU4 pairs have overlapping ranges and medians 0.748273/0.740604
  seconds; no repeatable wall-clock benefit or worker scaling is established.
  The retained path passes 12 successful allocation/erasure boundary cases and
  28 injected allocation failures under Memcheck, 25 public-route comparisons,
  selected source lifetime checks and the 165-regression assurance entrypoint.
- A temporary authenticated shared-storage String representation reduces the
  recursive control's whole-process peak RSS from about 51 MiB to 18 MiB.
  Its existing bytewise leased comparison is slower; a separate bounded libc
  comparison control lowers four-pair CPU4 median drive from 0.727426 to
  0.696496 seconds (4.25%), with unchanged output/work and nonoverlapping samples.
  Neither conversion is retained: an ordinary depth-six tree of independent
  1 MiB String leaves returns `64` under production limits but fails at the
  shared-storage quota after conversion. The depth-five control passes both.
  This resource-contract counterexample prevents treating the representation
  as a drop-in optimization; no quota increase or fallback is introduced.
- Cached host mappings remove measured readback overhead: approximately 1.95
  seconds becomes 37–41 ms on the recursive 16-by-depth-4 control. Initial
  indexed validation takes about 50 microseconds and remains intact.
- Earlier subgroup-clock percentages are historical diagnostics, not current
  attribution. The post-refresh probe ended frontier timing before all lanes
  retired; corrected synchronized measurements below supersede those proportions.
- A complete empty frontier now permits at most 15 serial reductions before
  rediscovery; incomplete bounded scans never start that delay. Cancellation,
  native ordering, and eraser checks remain active, queued waves run immediately,
  and each submission resets the private delay. Paired warm drives fall from
  7.29–7.34 seconds to 3.02–3.10 seconds, with unchanged 5,405 reduction steps and
  indexed graph growth. Submissions rise from 322 to 364; recorded parallel steps
  fall from 1,163 to 238, rounds from 24 to 17, and peak width remains two.
  Fence waits still take 2.89–2.97 seconds. These drive timings exclude
  initialization and do not establish Vulkan end-to-end benefit.
- During bounded discovery delay, a valid eraser index whose scanned watermark
  equals the append-only node count remains complete. In-place conversions
  register themselves and every use still rejects dead entries; new nodes,
  invalidity/saturation and rooted discovery force refresh. Three warm pairs
  fall from 2.956–2.990 to 2.774–2.783 seconds (6.62% lower median), retaining
  5,405 reduction steps, 364 submissions, 238 parallel steps, 17 rounds and peak two.
  Malformed-image, saturation, shared/overlapping boundary, epoch-wrap,
  bounded-resume, cancellation and retained-native checks pass. This remains
  drive-time improvement, not Vulkan end-to-end benefit.
- With refresh reuse and the empty-range guard, the corrected probe starts
  frontier timing before the existing uniform claim-entry barrier and ends
  after the existing all-lane retirement barrier; no barrier is added. After
  warm-ups, three clock runs followed by three count-only runs execute serially,
  with no other harness-launched diagnostic/compiler jobs and recorded
  nonoverlapping intervals. Clock runs attribute 34.427–34.438% of summed phase
  ticks to preparation, 41.526–41.559% to scanning, 16.862–16.876% to practical
  leaves and 0.397–0.400% to frontier work. Nested predecessor lookup is
  28.238–28.264%, refresh about 5.26%; nested counters overlap phase totals.
  These are instrumented phase proportions, not full GPU elapsed-time
  accounting, a claim of system-wide GPU exclusivity, or an isolated effect
  of the timing fix.
  Each run retains 5,405 reduction steps, 1,163 beta and 1,600 practical reductions,
  364 submissions, 238 parallel steps and 20,629 persistent cycles.
- A separate counting-only probe reports identical counts over three runs:
  88,099 predecessor calls, including 82,946 empty-range returns and 5,153
  indexed searches; 33,586 binary-search iterations and 689,056 backward
  candidate examinations (567 dead, 687,928 ineligible, 561 matches).
  Examinations include repeated visits, not distinct erasers. No predecessor
  fallback occurs on this control or the existing discovery-saturation fixture;
  a separate 513-eraser/practical-value fixture exercises one successful fallback.
  These counts identify search work, not its time or a bitmap's net benefit.
- An empty eraser predecessor range returns immediately, without index lookup.
  Five paired warm controls, including reversed run order, lower median drive
  from 2.778 to 2.691 seconds (3.14%), with identical output, work and graph
  growth. Nonempty lookup and eraser eligibility remain unchanged. This is
  same-backend drive-time savings, not Vulkan end-to-end acceptance.
- A temporary queued principal-pair eligibility index lowers three-pair warm
  median drive from 2.745 to 2.541 seconds (7.42%), preserving the recursive
  control's work and output. Rearmed eraser pairs, bounded/overlapping waves,
  saturation and five public workloads pass. It is not production code:
  mutation notifications and claim-log reuse need broader invalidation evidence.
  Its first complete rearm process takes 190.77 seconds and 4.55 GiB peak RSS
  while assurance also runs; this is not a controlled cold-start comparison.
- Indexed String equality compares whole packed words and masks the final partial
  word. Three warm pairs on four depth-four checks of 16,387-byte Strings lower
  median drive from 0.739 to 0.659 seconds (10.80%), retaining 1,520 reduction
  steps, 345 beta reductions, 460 practical reductions, 103 submissions and graph
  growth. Separate fresh Mesa caches measure cold
  initialization at 153.112 seconds for the byte loop and 152.322 for packed
  words; warm initialization is 0.740–0.752 seconds. This pair does not show an
  introduced cold-start penalty; both retain a serious cold compilation cost.
  Empty, embedded-NUL, prefix-length and ignored-padding checks pass, as do
  25 public-route comparisons including source-free AOT. Neither same-backend
  String optimization satisfies the outstanding CPU-scaling/Vulkan-benefit gates.
- A bounded sharing witness computes one recursive Nat traversal before adding
  its result to a spread, versus explicitly repeating the traversal in each
  alternative. At widths two/eight, raising depth two to eight adds 84 beta
  rewrites to the shared version at either width, versus 168/672 to the repeated
  version. Serial, CPU4 and Vulkan agree on beta counts; 40 public-route output
  checks pass, including JIT and source-free AOT. Indexed node growth for the
  deeper traversal is 600 at either shared width, versus 1,200/4,800 when repeated.
  This witnesses preserved computation sharing, not general optimality or
  parallel speedup.
- Shared device buffers retain `coherent` as well as disjoint-range `restrict`
  qualifiers and explicit Vulkan visibility barriers. The attempted removal of
  shader `coherent` was reverted because its memory-model equivalence was not
  proved. Host mappings separately prefer cached memory, using explicit full
  upload/readback visibility and atom-aligned control flush/invalidate operations
  when not host-coherent; cancellation flushes host state before invalidation.
  One 32-lane workgroup runs bounded persistent cycles; a touched-claim log and
  eraser index avoid repeated bookkeeping scans except on saturation. Preflight
  requires the module's 26,956-byte shared-memory footprint. Same-device parity
  is not a portability proof.
- Assurance tools under `tools/fuzz/` and `scripts/` remain bounded checks.
  Neither code presence nor a small passing corpus establishes DR-08 scaling,
  cross-backend lifecycle coverage, or universal optimality.

## Recursion and tail-live-space readiness contract

Core freeze and application-led standard-library expansion require the following
runtime contract to be implemented and evidenced first. This is a correctness and
resource-readiness gate for DR-02, DR-03, and DR-06; it neither resumes optimization
work nor changes the unaccepted DR-08 performance gates.

- Executing another source call must not add a C/C3 call frame. Reducer,
  scheduler, host-worker, JIT, AOT, and Vulkan control stacks are bounded
  independently of source recursion depth. A bounded run ending at its explicit
  graph step limit is valid evidence; raising a recursion or host-stack limit,
  adding a source interpreter or trampoline, or suppressing a failure is not.
- A call is in semantic tail position when its result is passed directly to the
  current activation's inherited success continuation, with no pending ordinary
  computation. Across direct recursion, mutual recursion, higher-order/closure
  calls, and multi-argument generic dispatch, replacing such an activation must
  retain only depth-independent live activation, continuation, result-contract,
  branch-assignment, and runtime metadata state. For a fixed program and backend,
  after separating the fixed input/output and genuinely pending semantic work,
  the live-state bound may depend on the program and enabled capabilities but not
  on the number of completed tail transitions.
- Input values, unconsumed data, suspended effects, live handler authority, and
  non-tail continuations remain real live state. They may grow when source
  semantics keep more work pending. A depth-$n$ `Nat` spine is therefore not by
  itself a tail-space failure: evidence using it must separately count the
  shrinking input and retained return chain. Conversely, an avoidable chain of
  ordinary application/result-contract nodes is not exempt merely because it is
  graph state rather than a host call stack.
- Every declared result remains a return-boundary contract. Tail replacement may
  coalesce checks only when the checks' order and implication prove the removed
  check redundant. The first check that would fail in uncollapsed execution must
  still determine the expected type and source span. Alternating compatible and
  distinct contracts, dynamically resolved generic contracts, successful
  subtype returns, and mismatches are required witnesses. Branch assignments
  cannot be dropped or reordered during coalescing.
- Tail replacement preserves deterministic errors and effects, lexical handler
  selection, State snapshots, Cells and affine ownership, suspension identity,
  captures, sharing, and exactly-once resource retirement. Semantically pending
  work may remain; completed activations may not retain authority or resources.
- Acceptance compares bounded increasing depths by live nodes/ports/wires,
  specifically retained application, continuation, result-check and metadata
  records, plus effect/host/resource state. Timings and cumulative allocation
  counts are not evidence. A non-tail recursive case is the required positive
  control for legitimate continuation growth. Serial, automatic CPU, JIT,
  source-free AOT, and actual Vulkan device execution must agree; the portable
  indexed reference is not a substitute for the Vulkan run.

The initial bounded reproduction on 2026-09-07 used constant-size nonterminating
source cycles stopped only by budgets 128, 256, 512, and 1,024. The safe optimized
single-module host probe completed under a 256 KiB process stack. Before repair,
direct and mutual typed tail cycles retained 253/475/947/1,849 live nodes and
15/29/58/114 result assertions; default and explicit-`Any` cycles retained
14/25/49/95 Demand nodes, and a fixed same-origin `spread(1, 2)` cycle retained
14/26/49/96 branch wrappers. The non-tail control grew as required.

The repaired call rule stages every fallible allocation before mutation, tags only
an exact generated return-continuation shape, matches complete ordered spread
assignments, coalesces only implied result checks, updates the surviving assertion
span at the reuse commit, and splices the exact consecutive Demand frontier of a
proven tail result. Automatic CPU preparation can copy a generated continuation
through unary sharing carriers; the coordinator therefore recognizes only bounded
auxiliary-to-principal chains of unobservable, unpaired, arity-one Replicators and
composes repeated carriers in place with the core merge rule's signed delta law.
Workers never mutate or retain that external continuation state. Compiler lowering
records whether an explicit declared-result wrapper was generated; net compilation
validates that metadata against the source declaration and exact typed-IR boundary
before removing the duplicate. Unannotated methods, lambdas, and user typed
bindings are not stripped.

Final 128/1,024 host samples use the same direct, default-result, explicit-`Any`,
mutual, closure, two-type dispatch, alternating-contract, fixed same-origin spread,
fixed-size tail arithmetic, and non-tail control programs. Serial node-slot samples
are 31/31, 31/31, 31/31, 31/31, 78/78, 66/66, 50/50, 60/60,
39/39, and 258/1,949 respectively. Automatic CPU4, attached JIT, and freshly
reloaded source-free AOT agree at 33/33, 33/33, 33/33, 33/33, 86/86,
74/74, 60/60, 65/65, 42/42, and 259/1,950. The JIT arithmetic
witness records 6/49 native rewrites, proving that an eligible native leaf executed;
no speed claim follows. Every nonterminating host run ended normally at
`DELTA_REDUCTION_STEP_LIMIT`. The pure witnesses observed zero in-flight, retained,
and owned host state with submitted equal to retired; this is not evidence about
resource-bearing recursion.

For source-free AOT, each ordinary source image was serialized, then its parsed,
lowered, compiled, and runtime-owned objects were destroyed and every copied
`.mitos` source removed. Only then was the artifact read into a fresh program,
image, and execution. Application output parity alone is not counted as this
live-space evidence.

The final portable indexed C run validates after every individual rewrite. Its
fixed arithmetic sample reports 24/32 imported node slots, two Demand nodes, one
result check, and 2/3 continuations. A shader rebuilt from the same shared rule
reports the same actual-Vulkan arithmetic state, exact device steps 128/1,024,
and 6/48 dispatches. The final rebuilt-shader witness set reports typed,
unannotated-default, and explicit-`Any` at 28/25 each, mutual 28/25,
closure 42/38, two-type dispatch 37/37, alternating contracts 32/42,
fixed-origin spread 57/53, and the non-tail control 256/1,950. These are
imported live slot counts; the indexed lease's append-only arena high-water
remains cumulative work and is not relabeled
as live space.

Permanent regressions cover the CPU4 prepared-carrier and arithmetic-Demand
frontiers as well as bounded serial typed/default/`Any` and fixed-origin tail
state, legitimate non-tail growth, same-origin correlation, terminating result
failure, and first-failure spans. The final assurance run passes 171/171 tests,
mandatory differential and stateful campaigns, and the final symbolic/native
application parity passes all 36 checks. Earlier focused MemorySanitizer and
ThreadSanitizer tail runs passed four checks each, and host Memcheck reported no
error or definite leak. Vulkan-under-Valgrind timed out before application output
and remains negative evidence only.

The recursion and tail-live-space readiness gate is accepted for these explicit
128/1,024 bounded observation windows across serial, automatic CPU, JIT,
source-free AOT, portable indexed validation, and actual Vulkan. This is not a
mathematical claim for unlimited depth: structural walks are deliberately bounded
(1,024 host entries and 128 indexed entries), malformed or over-limit topology
uses the correctness-preserving ordinary-call path, indexed/device capacity errors
remain explicit, and no CPU redispatch or source evaluation substitutes for device
execution. DR-08 performance and general scaling remain outside this gate.

## Current language and persistence boundary

Local source modules, explicit public exports, immutable arrays, and ordered iteration
are part of the current [syntax contract](../mitos_syntax.md), not runtime milestones.
Modules/imports are compile-time dependencies with bounded canonical path resolution,
diamond deduplication, cycle rejection, alias-independent nominal identity, lexical
visibility, and generic ownership/coherence. Source diagnostics retain imported
origins, and source-free artifacts execute without their original files.

`arrayOf(Type, values...)`, including typed empty arrays, `length`, and bounds-checked
zero-based I64 `at` support `forEach item in collection: BODY end` and the unary
callable form `forEach(collection, action)`. Collection/action are evaluated once;
fresh immutable element bindings are visited in order, body results are discarded,
and the loop returns Unit. Empty arrays invoke no body. Use `gather` explicitly for
Spread values. The loop can be a result or precede further block work; there is no
assignment, implicit accumulation, early-break syntax, or automatic Spread iteration.
Concrete element types, copy policies, lexical capture, State, effects, abort/resume,
and suspension retain their ordinary contracts. Completed prefixes are not replayed
on resumption, and remaining iterations are not lost. Pure loops use neither a
recursive call frame per element nor a whole-input copy per iteration.

Loops capturing enclosing lexical effect handlers require `ITERATION_HANDLERS`.
That capability describes language semantics, not a whole-program JIT exclusion:
native specialization handles eligible local reductions while other operations
remain graph reductions. State, Cells, dynamic closures, and suspension do not
select a second evaluator or replay work after native failure.

The current image is **AOT container 6.0 / Delta schema 6.0**; the external
host-call ABI is **3.0**. All 10 current records are required ascending singletons.
Every span encodes `source_id`; every artifact includes the bounded
source-name/module-owner record, even for an empty table. `SOURCE_MODULES` is
required when that table is nonempty. Multiplicity belongs only to operation
descriptors. No source contents, compile-time expression nodes, or live runtime
authority are embedded. Container 6.0 and schema major 6 are required; higher
schema minors negotiate required/optional capabilities and records. Unsupported
major layouts have no decoder/upgrader. Malformed required data fails closed.
See the [artifact contract](../mitos_syntax.md#aot-artifacts) for bounds and ownership rules.

These language interfaces do not complete any DR milestone or general parallel FFI.
The minimal foreign binding/data/ownership surface and real native-library concurrency
remain required by INV-FFI and the corresponding runtime gates. A large standard
library, package/network resolution, mutation syntax, macros, traits, and
break/continue are not prerequisites for the runtime roadmap.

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

**INV-ARENA — stable slots, explicit reclamation, no tracing GC.** Keep
`StableSlotArena`, generation-bearing `SlotRef`/`NetRef`, stable page addresses,
explicit destruction, and free-list reuse. A stable address alone is not a lifetime
lease. A retired slot is not reusable until all relevant readers/claims and retained
resource uses have ended and explicit cleanup has completed. Retain existing
storage-owner/view accounting; it is not a new graph garbage collector. No moving,
compacting, mark-sweep, background tracing, or new graph reference-counting collector.
Existing Delta canonicalization/reachability operations remain semantic operations
where required by the reference machine; do not turn them into a general allocator
sweep or remove them merely because they traverse a graph.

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
instead of treating a registered host binding as implicitly concurrency-safe.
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
matches preserved language contracts and independent semantic witnesses.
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
The earlier first practical worker-intrinsic experiment was deliberately String-only
and was not retained as a scaling solution. Generic `delta_net_equal` recursively
traverses arrays/constructors and does not fit the existing bounded job footprint.
That historical experiment does not permanently restrict new practical work to
Strings. GP-B/GP-E must establish owned preparation, complete read/write footprints,
bounded allocation and safe publication before another rule family becomes worker
eligible. Until then it stays on the existing coordinator path in the same net engine.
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

## Cleanup and language maturity sequence

Authorized 2026-09-07 and continued 2026-09-08: the user directs "proceed with all the plan items, and also add the scaling", superseding the prior performance pause for CMS-1..7. This authorizes active work on all plan items below, including CPU scaling (CMS-6) and Vulkan end-to-end benefit (CMS-7), under their written DR-08 gates, invariants, and non-goals. No DR gate is waived or accepted by this authorization; historical evidence and negative results stay as recorded. Reflection (CMS-3) and immutable State/Cells (CMS-4) remain deliberate positions, not new features.

### CMS-0 — legacy cleanup acceptance (ACCEPTED for bounded cleanup, 2026-09-07)
Audit finding (2026-09-07): no legacy source evaluator, result reifier, or
runtime-helper ABI implementation exists in the tree. The retained AOT
major-version rejection and the active host ABI 3.0 are not obsolete.
Removal list (four unused graph-era source surfaces, 172 lines total, zero
retired exact-symbol production references):
- `fn bool delta_net_finish_value(DeltaNetRuntime*, NetRef, NetRef)` in
  `src/mitos_net_values.c3`.
- `struct DeltaNetIndependentDemand` and
  `fn usz delta_net_iteration_demands(DeltaNetRuntime*, NetRef, DeltaNetIndependentDemand[])`
  in `src/mitos_net_iteration.c3`.
- `fn usz delta_net_effect_roots(DeltaNetRuntime*, NetRef[])` in
  `src/mitos_net_effects.c3`.
- `struct DeltaApplyProvenanceSummary`, `struct DeltaApplyProvenanceResult`,
  the `apply_summaries` field, `fn void delta_note_apply_provenance(...)`, and
  `fn DeltaApplyProvenanceResult delta_program_apply_provenance(...)` in
  `src/mitos_delta_program.c3`.
`examples/symbolic/project.json` has no net change: the attempted
`mitos_aot.c3` input removal failed standalone build because active
`mitos_net_image.c3` needs `MITOS_AOT_MAX_EDGES` and `AotWriter`/`AotReader`
from `mitos_aot.c3`; it is retained as an active image-serialization
dependency, not a legacy evaluator. Retained: the active compile-time closure
capability analyzer, serial/indexed reference, JIT generic graph path, and AOT
decoder. Verification: fresh full assurance 171/171 plus differential and
mandatory stateful campaigns passed; fresh CLI symbolic-main matched the exact
result on five routes: serial, CPU4, JIT, actual Vulkan, and source-free AOT.
The AOT artifact executed only after all copied `.mitos` sources were deleted;
standalone embedding rebuild with restored AOT input passed; `native_main` on all four routes
(serial/CPU/JIT/Vulkan) gave result 5 and `native_min_error` on all four gave
the expected diagnostic exit 1. No live production/build references to the
retired surfaces remain (historical documentation references stay). Chronology:
[session report](../.agents/SESSION_REPORT.md) entry "2026-09-07 — Legacy
cleanup and language maturity plan". This accepts the bounded
cleanup only, not any other DR gate.
Non-goals: semantic change; removing active serial/indexed validators,
compiler traversals, FFI/host-ABI code, vendored code, historical evidence, or
`.agents/PLAN.md` (a separate Neovim/Jujutsu plugin plan, per Authority item 6).

### CMS-1 — application-led minimal library (COMPLETE for fold/batch slice, 2026-09-07)
Seed is the existing examples/symbolic application with eval/simplify plus
independent Neg plus native `llabs` — not future work to rebuild. Accepted concrete
deliverable in tree: `examples/symbolic/collections.mitos` exports
`foldLeft(items of Array of T, initial of U, combine of Function) of U` (repeated `U`
supports the same accumulator) via a private non-parameterized `Fold` effect plus
`forEach` plus immutable State; `core.mitos` adds `sumEvaluations(Array of Expr)
of I64` delegating to the existing `eval`; `main.mitos` extends `SymbolicResult` with the
batch total 14. Verified on all five routes including source-free AOT over all four
copied sources. Exact output is recorded in `examples/symbolic/README.md`; no
generic-effect-inference claim is made. Positive immutable-State use comes from this
fold; no new reflection API or Cells syntax is introduced (CMS-3/CMS-4 remain positions,
not features). Each further proposed application feature selects the actual missing
operations it needs, each addition with a tests note and docs reference; a host-ABI
contract is specified for native additions only, not for ordinary pure library additions.
Dependency: CMS-0; DR-02 reference behavior.
Acceptance: consumer behavior smoke passes on the affected public route; a
permanent regression test is added only for a plausible contract bug or on user
request. Non-goals: mandatory broad APIs, broad stdlib ecosystem, numeric
tower, macros/traits, static checker, quantum semantics.

### CMS-2 — local packaging, tooling, and docs (COMPLETE for local bundle slice, 2026-09-08)
`scripts/package-symbolic.sh` publishes three verified local modes: pure
source/AOT (`none`), a platform native executable (`binary`), or a
preserved-layout native build tree (`sources`). The requested output must not
exist, including as an empty directory or symlink. The publisher stages only
in mktemp-owned directories beside the destination, retires the AOT compiler
source path and publisher stage, checks the relocated candidate, then uses a
no-clobber move. It never recursively removes a requested output.

The pure mode contains the exact nine maintained `.mitos` sources,
`main.aot`, Mitos license, and executable checks; it was also published with
deliberately invalid C3/Python paths, proving those tools are not pure-mode
requirements. Binary mode adds the rebuilt embedding plus MIR/MPC
redistribution notices. Sources mode uses Python's standard JSON parser to
account for every `project.json` source entry rather than duplicating its
list, and contains the declared C3 sources, C bridge include closure, shader
header, MIR C/header/license closure, MPC manifest/source/license, and project
license. Its relocated `check-all` performed a real isolated C3 build.

All modes published and passed again after a second relocation. Exact
`SymbolicResult`, positioned negative diagnostic families with exit 1,
source-free AOT, native result 5/min-error, and explicit actual Vulkan passed
using shader SHA-256
`383ed2158567f028ffc2cfd12e5669998ec834eca20372955ccdad3a5b14aa15`.
The native integration exposed and repaired one application precondition:
the loaded inventory legitimately contains private
`symbolic_collections.Fold.step` plus external
`symbolic_native.IO.abs`; the embedding now selects exactly one canonical
`IO.abs` without requiring one global operation. Every owner, effect
parameter, arity, exact-I64, external-host, and source-module check remains,
and wrong-owner/parameterized-IO fixtures still reject before registration.
No runtime changed.

Safety proof covers existing file, empty/nonempty directory, live/dangling
symlink refusal with sentinel preservation; HUP/INT/TERM after a synchronized
native-build marker exit 129/130/143 and remove owned state; forced binary and
relocated-source build failures leave no output or build residue. Inventories
verify exact allowlists, declared sources/includes, producer/artifact/file
hashes, required licenses, and exclusion of repository/private history.
Format/ABI numbers are labeled expected contracts; actual producer and
artifact identities are recorded, so semantic verification is not
misrepresented as byte reproduction. Raw commands, outputs, manifests, and
harnesses are retained under `.agents/evidence/cms2/`.

Acceptance is limited to this concrete local source/artifact/native bundle
and clean-consumer workflow. Non-goals remain a loader/registry, package
manager, network resolution, remote registry, or bit-reproducible-build
claim.

### CMS-3 — reflection stays deliberately minimal (VERIFIED position, 2026-09-08)
`typeOf`, `assertType`, and nominal identity remain the complete deliberate
surface from the syntax contract; there is no member enumeration, dynamic
invocation, source reflection, or metadata API. Maintained
`typed_dispatch.mitos` returned exact `42` on serial, CPU4, JIT, actual
Vulkan, and source-free AOT. The focused host-Type test
`ready_string_and_type_results_validate_the_full_host_shape` also passed in
the final 171/171 assurance run. Neither CMS-1 nor CMS-2 required reflection
expansion. Future expansion still requires a concrete application need.

### CMS-4 — immutable bindings, State, and Cells stay deliberate (VERIFIED position, 2026-09-08)
`:=` remains immutable; State keeps immutable snapshots with explicit
`resumeWithState`; live Cells remain affine (`COPY_AFFINE`, with no
`var`/reassignment/mutable fields). CMS-1 `foldLeft` is a useful positive
State witness. Maintained State and Cells examples matched on serial, CPU4,
JIT, actual Vulkan, and source-free AOT, while focused regressions retain
lexical/branch-local State and affine Cell ownership rules. The frontend
canonical-signature defect for explicit `Cell of I64` parameters was fixed by
reusing the complete builtin-type classifier; this was a classifier bug, not
evidence that Cells are unsupported. General mutation remains a non-goal.

### CMS-5 — capability and resource-limit evidence (COMPLETE for bounded correctness matrix, 2026-09-08)
The dated matrix and exact fixtures are retained under
`.agents/evidence/cms5/`; it is bounded correctness evidence, not an
unlimited-depth/capacity or performance claim.

- Cell normal executions passed 28/28: inline plus tail and non-tail depths
  8/32/128 across serial, CPU4, JIT, and Vulkan. Host per-step traces passed
  21/21. Six disposable tail/non-tail source-free AOT cases returned exact
  `42`/`50`/`74`/`170` after source deletion, with an inline AOT control.
- Retained foreign-resource tail executions passed 12/12 across the same four
  live routes; host per-step traces passed 9/9. Completion-before-cancel and
  cancel-before-completion retained registration through acknowledgement,
  rejected duplicates, and released exactly once.
- Serial and Vulkan both reject duplicate cross-root affine ownership with
  status 7 while valid one-root transfer passes. `DeltaHostService` registered
  256 foreign resources, rejected the next registration, retained/released
  exactly 256, and rejected forged/duplicate release tokens. No saturated
  runtime authority-table case is claimed; removal risk for the discarded
  audit-only authority record was source analysis.
- Vulkan per-step export/import traces are explicit negatives: seven Cell and
  three foreign traces return status 4 at `max_steps=1`,
  `max_nodes=2,000,000`, `max_metadata_bytes=268,435,456`, queue 256, and
  exported growth 72. Host traces pass through depth 128; normal uninterrupted
  Vulkan runs prove the supported path. No quota was raised to manufacture a
  pass.
- The archived full Vulkan normal matrix predates removal of the audit-only
  dead authority record. Current final-device evidence is therefore the
  separately pinned K8 Cell and foreign witnesses using shader SHA-256
  `383ed2158567f028ffc2cfd12e5669998ec834eca20372955ccdad3a5b14aa15`:
  Cell returns 42 with two ordered commits and no live holder/resource/alias;
  foreign transfer suspends with one authenticated alias, returns 42, retires
  both requests, and invokes one final release.
- Maintained reflection/State/Cells five-route checks and the focused affine
  and host-Type regressions passed. Final connected assurance rebuilt the CLI,
  passed 171/171 C3 tests, the differential campaign, and mandatory stateful
  campaigns.

The three scoped repairs are the frontend Cell canonical-signature
classification, local allocation-free erased-Demand cleanup in serial/indexed
mirrors, and root-ordinal authenticated AUTO_JOIN affine ownership. There is
no global DONE sweep and no new general mutation, reflection, registry, or
capacity increase. The earlier 128/1,024 pure tail windows remain separate
from this resource-bearing evidence.

### CMS-6 — CPU scaling gate (ACTIVE under DR-08 gate, not complete)
The eraser-drain and coordinator stripe-zero experiments are complete, negative
scaling evidence; neither candidate was adopted. The subsequent attribution is
coarse because its clocks perturb timing, but it locates substantial coordinator
frontier/probe work rather than substantial work inside the current tiny commits.
See `.agents/evidence/cpu-stripe0/` and the literature synthesis.

The next implementation sequence is GP-A through GP-G below, followed by GP-J.
It preserves the abstract machine and stable arenas, establishes incremental
admissible work and owned preparation first, then changes work distribution.
Deliverable: repeatable automatic CPU scaling on a substantial ordinary-source
net workload. Compare serial reference and the same CPU scheduler at 1/2/4/8
lanes with actual helper counts, identical inputs/limits, end-to-end wall time,
work, sharing, memory, and variance. Removing a regression, observed overlap,
or lower coordinator cost alone does not accept this gate.

### CMS-7 — Vulkan end-to-end gate (ACTIVE under DR-08 gate, not complete)
The bounded K1/K8 submission experiment is complete. K8's measured 4.05% warm
K1-relative improvement is retained, but it remained about 98.9 times slower
than the fastest same-job CPU control. Host-stage attribution is not GPU timing;
its later unprovenanced control cannot establish instrumentation overhead.
Those experiments' fixed shader/ABI/checkpoint constraints remain their historical
scope, not an instruction to repeat them or a permanent ban on a necessary,
explicitly versioned backend-internal layout change.

GP-H/GP-I address indexed lifetime management and multi-workgroup execution,
after their shared contracts and functional prerequisites pass; GP-J accepts
performance. The abstract-machine rules, language surface, host slot arenas,
and no-GC requirement remain fixed. Deliverable: actual Vulkan net execution
beating the fastest applicable honest CPU control on the same substantial
ordinary-source job, with cold/warm costs, work, sharing and memory reported.
No CPU fallback, host enumeration of spread alternatives, quota lifting,
or handwritten leaf-only benchmark may substitute for that result.

## Granular execution plan (GP)

Status: **implementation in progress**. GP-A and GP-B specification deliverables
are accepted; GP-C01 through GP-C08 have implementation and executable evidence.
GP-D01's source-owner inventory, GP-D02's host stable-publication mechanism,
GP-D03's executable initial work seeding, GP-D04's live versioned dependency
waiters, GP-D05's affected-work wake propagation, GP-D06's canonicalization
and error priorities, GP-D07's exact affected preparation invalidation, GP-D08's
removal, GP-D09's steady-state execution, GP-E01's practical rule family
classification, GP-E02's owned practical preparation contract, GP-E03's
callee-template preparation mechanism, GP-E04's local rewrite and reuse recipes,
GP-E05's owned one-lane execution path, GP-E06's stale-plan and
partial-allocation fail-closed behavior, GP-E07's admitted FIXED_ARITHMETIC
family, GP-F01's lane and service-thread accounting, GP-F02's bounded
worker-local work bags, GP-H01's retained indexed-reference inventory, and GP-H02's
device slot reservation and explicit free-list specification are
recorded as accepted
(GP-D01 through GP-D09, GP-E01 through GP-E07, GP-F01/GP-F02, GP-H01 and GP-H02: historical tally 46/80 packages, 57.5%).
GP-F03 remains blocked and GP-F04 through GP-J remain unimplemented/unaccepted.
That tally is not a verified implementation-completion percentage; the source
audit below disputes integration evidence behind some checked packages.
Checked packages do not imply whole-process heap accounting, CPU scaling or
Vulkan performance acceptance.

**2026-09-12 source-audit qualification (pre-repair evidence):** GP-D09, GP-E05
and GP-E07 require acceptance re-review; historical checkmarks are not integration proof.
`DeltaNetExecution.drive` still enters the ordinary serial/CPU reducers;
`seed_work`, `consume_wake`, and `delta_net_execute_owned_lane` have no production
callers in `src/`. Mutation/waiter mechanisms and standalone recipe execution
exist, but they are not an integrated incremental work executor.
In `net_work_plan.c3`, `delta_owned_lane_leaf` increments `owned_plan_steps`
during probing, disposes the prepared plan, and delegates `commit=true` to
`delta_net_rewrite`. Its counter is not an owned-plan commit counter. The fixed
4-node/7-port/1-wire probe result also replaces a fallback's resource declaration.
The historical tests and checkmarks above remain evidence of their exercised
component paths, not proof that the requested owned execution path is complete.

Hardcoded traversal policy has an observed ordinary-source consequence:
the serial route checks a shallow program constructing `Nat` values successfully,
then returns `False` for comparisons against `Z()` at depths 255/511 but fails
at depth 512 with `Demanded practical result has no available local rewrite`.
`delta_net_ready` conflates its fixed 512-depth exhaustion with a genuinely
unready value. Repair requires an explicit traversal/resource outcome and
budget-admitted traversal state, not a larger literal or a suppressed error.
See the 2026-09-12 status-review update in `.agents/SESSION_REPORT.md` for
reproduction and source evidence. Preserve the basic Delta machine, stable
arenas, no-GC constraint and existing semantic goals while repairing these gaps.

### 2026-09-12 corrective integration checkpoint

- Host value readiness now distinguishes ready, blocked, invalid graph and resource
  exhaustion. Readiness, equality, aggregate/spread readback, value/type/Cell
  traversal and structural preparation use explicit admitted state instead of
  the old traversal depth ceilings. Structural eligibility still checks callable
  purity and retained authority; readiness alone does not authorize copying.
  Ordinary-source `Nat` equality returns `False` at depths 511, 512 and 1536 on
  serial, CPU4 and JIT; depth-512 aggregate readback matches exactly.
- Semantic matching, instantiation and subtyping have explicit compatibility,
  mismatch, invalid-metadata and resource-exhaustion results, with fallible,
  budget-admitted workspaces. Type-format depth remains a formatting policy.
  Function instances remain subtypes of nominal `Function`; a generic constructor
  compared with an instantiated type is a mismatch, not malformed metadata.
  Deep function-type interning is still limited by recursively escaped canonical
  key expansion; this repair does not change that representation or its ABI.
- The eligible stock CPU route seeds maintained descriptors and refreshes affected
  demand boundaries at drained coordinator turns. A matching descriptor permits
  owned arithmetic preparation; the standard reducer retains canonical demand
  order, cancellation, admission, pooled workers and journal publication.
  Serial reference, JIT, custom callbacks and Vulkan retain their existing routes.
- Owned arithmetic now stages and commits its prepared recipe. Per-execution
  callback state replaces the global pointer; fallback resource declarations are
  preserved. Probes and actual commits are distinct counters. The ordinary CPU4
  expression `(10 + 20) + (100 * 2)` returns `230` with three owned commits.
  `(42 / 0) + (10 % 0)` preserves the serial first error and exact source span.
  Sharing/branch wrappers and equality retain their canonical semantic paths.
- Root-anchor changes and retired descriptor boundaries still restart rooted
  discovery. `scan_count` includes those restarts. This is **not** GP-D09's
  scan-free steady state, worker-local dependent progress, or broad practical
  family coverage. A 128-element loop initially measured about 2.35 seconds on
  CPU4 versus 0.15 seconds serial. Profiling exposed redundant whole-graph
  checkpoints for internal journal batches; these now share the trusted
  reducer's entry/final validation boundary. External observers retain checked
  per-batch delivery, and replacing the sink revokes the internal capability.
  Non-arithmetic leaves no longer scan owned descriptors; trusted refresh holds
  one coordinator lease for its drained metadata snapshot. Subsequent CPU4
  smoke timings were 0.87/3.09/11.96 seconds for 128/256/512 elements before
  lease retention, and 7.48 seconds for 512 afterward. Root-refresh overhead
  remains; these are diagnostic observations, not scaling acceptance.
- Removed inert CPU `service_turn`; lane storage derives from the worker maximum.
  Generic application scratch follows the existing parser parameter contract,
  rather than an unrelated runtime literal. ABI layouts, supported rewrite
  shapes, explicit quotas and indexed-device limits are not indiscriminately removed.
- Existing resource/admission, native lifecycle, effect/readback and AOT regressions
  exercise the repaired paths. Five public examples agree on actual Vulkan;
  no claim follows for deeper device traversal, indexed reuse or multiworkgroup
  execution. The final session report records exact assurance and sanitizer scope.

The next architecture step remains replacing conservative rooted refreshes with
complete local successor ownership and notification-driven scheduling, under the
existing GP-D/GP-E/GP-F gates. GP-H/GP-I device work and DR-08 remain unaccepted.

Evidence: `.agents/evidence/gp/baseline/`, `contracts/GP-B-corrected.md`,
the C01/C02/C03/C04 proof files and `gp-c05-c06-final-handoff.txt`.
The host-exit checkpoint passes **229/229 tests**, differential comparison and
all mandatory stateful campaigns. Nested stage/core/joined-wave settlement,
temporary/final String ownership, serial and CPU workspace lifetimes, fixed
effect control, failed-retirement replacement peaks, native buffer auxiliaries
and runtime diagnostics have admitted owners. Generic selection no longer
allocates unused bindings; formatted runtime errors render into one exact
admitted retained buffer. Exhaustion witnesses cover slot/token/issuer/binding
generation limits; sixteen 257-slot reuse cycles preserve the same two pages,
addresses and retained bytes while rejecting stale generations.
Evidence: `main-host-credit-proof.txt`, `main-host-exit-proof.txt`,
`main-dispatch-exit-proof.txt` and their full assurance transcripts under
`.agents/evidence/gp/`; producer scope and exclusions are explicit in
`gp-c07-c08-admission-matrix.txt`. Persistent runtime type-registry ownership and
indexed host/device integration remain the recorded D/H obligations, not an
implied global-memory pass. D01's inventory and source-owner closure appendix
cover the named host/metadata/indexed families and explicit release obligations,
not notification implementation or optimized discovery acceptance. The CLI was recovered from
preserved Jujutsu history after an out-of-scope subagent Git operation; final
assurance and public smokes used the restored executable.
See `.agents/SESSION_REPORT.md` for chronological evidence and qualifications.

### Preservation boundary and verified starting point

- Keep `net_model.c3`, `net_operations.c3`, `net_allocation.c3`, `reductions.c3`,
  and `delta_serial.c3` as the basic Delta abstract-machine foundation.
  Keep an independently usable serial reference; do not make it an adapter to the
  optimized scheduler or silently change its oracle while comparing candidates.
- `Net` already owns `StableSlotArena{Node}`, `{Port}`, `{Wire}`, and
  `{InterfacePort}`. `SlotRef` carries a 64-bit ID and generation. Arena pages
  contain 256 slots, never move, and are freed only at arena teardown.
  Source: `src/net_model.c3`, `src/stable_slot_arena.c3`.
- Existing slot states are FREE, LIVE, CLAIMED, RETIRED. `push` increments the
  generation on reuse; `retire_claimed` does not put the slot on the free list;
  `erase` does. `CLAIMED -> LIVE` releases a nonconsumed claim. Erasing a LIVE
  slot requires coordinator-established quiescence. `try_reserve` reserves page
  capacity, **not exclusive ownership of particular slots for a worker**.
- Destruction is semantic, not just allocator bookkeeping: `destroy_node` and
  `destroy_node_record` release payload/storage obligations before slot reuse.
  `StorageRuntime` separately uses stable arenas for layouts, records, owners,
  and views, with authenticated lifetimes. Keep those mechanisms.
- The current indexed C/GLSL allocator appends nodes, ports, wires and links and
  marks consumed records dead (`csource/mitos_vulkan_rules.inc`). Do not describe
  it as already having the host's reusable generational slot lifecycle.
  GP-H extends that device representation under the same lifetime discipline;
  it does not transplant a C3 mutex or host pointer into device memory.
- Keep current Fan/eraser/replicator meanings, variable arity, levels, deltas,
  polarity, origin assignments, and canonicalization order. Binary-replicator
  re-encoding, HVM atomic-wire replacement, and wholesale packed-node conversion
  are **not prerequisites or planned changes in this sequence**. The research
  identified possibilities, not permission to replace the basic implementation.
- Preserve native I64, strings, arrays and nominal data rules. No lambda-encoding
  of native data for benchmark convenience, alternate source evaluator, or
  whole-program copies per spread branch. Existing finite callee Fan-template
  instantiation is legitimate and remains the mechanism for entering calls.

### Plan contracts and execution discipline

The names below describe responsibilities, not already-exported APIs:

| Planned object | Minimum information and ownership contract |
|---|---|
| Work descriptor | Runtime/image identity; generation-bearing target/dependency refs; admissibility and mutation versions; phase and observable occurrence identity. No unleased raw pointer in a queue. |
| Owned preparation | One occurrence's immutable observations, read/write footprint, required slots/bytes, result/error contract, and explicitly retained payload/resource leases. Another probe cannot overwrite it. |
| Reservation | Arena-owned slot/payload credits with a bounded owner, accounting and return path. Capacity reservation alone never grants mutation rights. |
| Mutation notification | Exact changed references and readiness-affecting metadata versions; bounded fan-out and duplicate handling. It is not a new semantic root or a substitute for generation validation. |
| Retirement record | Consumed slot generation, completed semantic cleanup, outstanding readers/claims/device/native users, and the condition permitting explicit free-list return. |

Keep scheduler-descriptor states distinct from arena slot states. The intended
descriptor progression is blocked/ready -> prepared -> reserved -> claimed ->
executing -> published -> retiring/disposed. Invalidations, cancellation and
failures have explicit exits at every boundary. This is a specification to
implement and verify; the existing arena state machine is not silently extended.

Each work package is one independently reviewable deliverable, not necessarily
one commit. Its scope and acceptance evidence must accompany implementation.
Within a phase, follow the stated dependencies; an earlier gate must pass before
dependent optimized behavior becomes active. A failed gate stops adoption of that
package, not the user's overall CPU/GPU goal.

Only one owner edits any shared file. Arena and notification work may be developed
independently after GP-B, but `net_operations.c3` integration has one writer.
Builds, assurance, profiling, and measurements use one exclusive execution lease;
read-only design/review can run concurrently. Preserve described `jj` history.
Use existing test conventions and `scripts/run-assurance.sh` when implementation
changes make it applicable; no assurance run is needed merely to edit this plan.

Every executable proof records actual commands, source/compiler/shader identities,
configuration, expected observations, raw output, and a conclusion under
`.agents/evidence/`. Add permanent regressions for plausible contract failures,
not source-text assertions or tests that only prove wiring.

### GP-A — Freeze preservation and acceptance boundaries

Targets: abstract-machine files above, existing arena/node/runtime contract tests,
canonical syntax/IR contracts. Dependencies: none. Exit: a reviewed preservation
matrix and reusable witnesses, not another execution implementation.

- [x] **GP-A01 — Pin the unchanged reference baseline.** Record the source and
  artifact identities of the working core/reference, executable templates and
  current backends. Check: comparisons identify the exact reference; do not rerun
  preserved experiments merely because a new plan exists.
- [x] **GP-A02 — Inventory semantic rule ownership.** List core interactions,
  canonicalizations and practical rule families with their current mutation and
  observation boundaries. Check: each operation has a reference entrypoint; none
  is reclassified as parallel-safe from its name or mathematical confluence alone.
- [x] **GP-A03 — Map explicit destruction obligations.** For nodes, ports, wires,
  interfaces, auxiliaries, stored values, Cells and foreign resources, record who
  retires, cleans and reuses each allocation. Check: each allocation has an owner
  and terminal release route; no tracing collector is proposed.
- [x] **GP-A04 — Select semantic boundary witnesses.** Reuse the maintained
  recursion/closures, nominal dispatch, same-origin correlation, Cartesian
  alternatives, ordered gather, State/Cells and error examples. Check: expected
  results/effects/errors are written down separately from incidental work counts.
- [x] **GP-A05 — Select memory and schedule adversaries.** Reuse stale refs,
  `retired_slots_become_reusable_only_after_erase`, claim conflicts, allocation
  failure, cancellation and retained-native cases. Check: each later ownership
  transition has a witness capable of failing, including generation-slot reuse.
- [x] **GP-A06 — Fix honest workload comparisons.** Retain both the CPU
  64-by-depth-16 witness and the distinct 6,631-step GPU closure witness, plus
  serial/low-width controls. Check: claimed width is not called intrinsic
  parallelism; new larger workloads are ordinary source and fixed before tuning,
  not a repeat of the failed long Tree run or a quota-expanded substitute.

### GP-B — Specify ownership, readiness and observation protocols

Targets: contracts around `delta_cpu.c3`, `delta_serial.c3`,
`mitos_net_runtime.c3`, effects/host/storage boundaries. Depends: GP-A.
Exit: state/ownership/ordering tables sufficient to implement C, D and E.

- [x] **GP-B01 — Define execution-local work descriptors.** Specify identities,
  generation-bearing refs, phases, occurrence order and dependency versions.
  Check: old runtime/image descriptors and stale generations cannot become work
  for a new execution; queued work cannot keep a dead net semantically alive.
- [x] **GP-B02 — Define admissibility without changing evaluation.** Separate
  needed work, safe pure speculation, canonicalization priority, and ordered
  observations. Check: Mitos eagerness/errors and Delta merge/phase obligations
  survive; neither HVM eagerness nor lambda weak normalization replaces them.
- [x] **GP-B03 — Define complete read and write footprints.** Include boundary
  endpoints, observed values, storage borrows and metadata versions, not only the
  consumed pair. Check: two apparently separate redexes with a shared boundary
  have an explicit conflict or an independently proved compatible access mode.
- [x] **GP-B04 — Define preparation ownership transitions.** Specify disposal,
  invalidation, rebasing/re-preparation, and publication of one occurrence's plan.
  Check: two preparations can coexist without overwriting borrowed scratch or
  issuing a host request during a supposedly pure probe.
- [x] **GP-B05 — Define shared resource credits.** Account for arena pages,
  auxiliary/payload bytes, queues, watchers, reservations, plans and retired work.
  Check: credit conservation holds across success and every failure; worker count
  does not multiply a global step/node/byte allowance.
- [x] **GP-B06 — Define cancellation and ordered failure publication.** Specify
  how earlier effects/errors dominate later speculative work and how uncommitted
  plans release ownership. Check: no native effect is issued speculatively,
  repeated, or undone by pretending that buffered results restore ordering.
- [x] **GP-B07 — Define quiescence and servicing progress.** Include running
  work, producers, notifications, reservations, retirements, native requests and
  device submissions. Check: empty queues alone never mean DONE; an allocation
  service or callback cannot deadlock behind claims held by its waiting client.
- [x] **GP-B08 — Define bounded local progress and fairness.** Set a quantum in
  semantic steps and bounded administrative work/bytes, with explicit yield
  points for large operations. Check: cancellation, the oldest ordered operation
  and allocator requests cannot be starved by a long local reduction stream.

### GP-C — Extend arena services without replacing arena semantics

Targets: `stable_slot_arena.c3`, `net_allocation.c3`, destruction in
`net_operations.c3`, `mitos_storage.c3`; existing arena tests in
`test/node_interaction_test.c3`. Depends: GP-B03..08. Exit: reservations,
cleanup and reuse have executable evidence before workers allocate through them.

- [x] **GP-C01 — Expose lifecycle accounting at stable boundaries.** Distinguish
  live, claimed, retired, free, reserved capacity, retained pages and payload.
  Check: a decrease in live nodes is not falsely reported as an RSS decrease;
  reusable capacity and actual retained bytes are reported separately.
- [x] **GP-C02 — Specify bulk reservation under existing arena locks.** Define
  how exclusive per-plan credits/slots are acquired after `try_reserve` provides
  capacity. Check: two plans cannot spend the same free slots; no new lock-free
  allocator, relocated page, or raw-pointer lifetime bypass is introduced.
  Deliver an actual exclusive-reservation mechanism, not a wrapper that merely
  calls capacity-only `try_reserve`; rollback concerns unpublished work and
  ownership, not undoing already published generations.
- [x] **GP-C03 — Implement private staging and publication boundaries.** Fully
  initialize reserved records before an authorized observer can discover them.
  Check: staged state is isolated by the specified claims/observation protocol;
  adding a slot to LIVE storage is not mistaken for publishing a valid subnet.
- [x] **GP-C04 — Implement bounded reservation return paths.** Return unused
  credits and explicitly destroy staged values on abort. Check: failure at each
  allocation/staging boundary leaves original connectivity and external leases
  intact; retained spare page capacity remains truthfully charged.
- [x] **GP-C05 — Separate retirement from reuse.** Reuse existing
  `claim`, `release_claim`, `retire_claimed` and `erase` transitions through a
  bounded retirement handoff. Check: no FREE transition while readers, claims,
  native users or device uses remain; reuse changes generation and rejects ABA.
- [x] **GP-C06 — Integrate payload and storage disposal.** Preserve the order
  in `destroy_node`, `destroy_node_record` and authenticated storage release.
  Check: auxiliaries, inline payloads, owner/view leases and failed-release cases
  do not leak, double release, or become free-list entries prematurely.
  Audit and repair cleanup-failure propagation at every affected caller before
  admitting that rule family. Preserve allocator/deallocator and thread ownership
  across stealing; route disposal to its owner when the allocator is thread-bound.
- [x] **GP-C07 — Verify capacity and generation exhaustion.** Exercise page
  boundaries, free-list exhaustion, generation maximum and exact byte limits.
  Check: deterministic refusal precedes partial publication; no wrapping IDs,
  uncharged staging memory, raised quota or oversized reservation false pass.
- [x] **GP-C08 — Verify bounded reuse over repeated reductions.** Exercise
  repeated allocation/erasure and teardown with retained users. Check: reuse
  follows the existing explicit lifecycle, page addresses stay stable, teardown
  waits for users, and no whole-heap reachability collector is needed.

### GP-D — Maintain admissible work incrementally on the existing net

Targets: `delta_cpu_frontier`/`delta_cpu_refresh`, `net_operations.c3`,
practical mutation boundaries and scheduler-owned metadata. Depends: GP-B;
use GP-C accounting before enabling additional persistent metadata.
Exit: single-lane optimized discovery agrees with the independent reference.

- [x] **GP-D01 — Inventory all readiness-changing mutations.** Cover wiring,
  node kind/value changes, templates, sharing, erasure, handlers, suspension,
  native completion and indexed import. Check: direct raw writes are included;
  an uninstrumented mutation path is a release blocker, not a cache exception.
- [x] **GP-D02 — Establish stable-boundary mutation notifications.** Emit
  changes only after a completed, validated rewrite publication. Check: aborted
  staging emits no runnable work and successful changes cannot be silently lost.
  Host execution evidence: `gp-d02-publication-proof.txt` under the GP evidence
  directory; 233-test final-tree assurance and four focused Memcheck cases pass.
  Optional observation rejects unsupported raw/Vulkan paths; indexed integration
  and metadata subscriptions remain explicit D07/D08/H obligations.
- [x] **GP-D03 — Seed work once from the executable image.** Build initial
  dependency/admissibility state using current graph semantics. Check: all
  originally eligible work is discoverable; definitions are not source-evaluated
  and spread alternatives are not pre-enumerated on the host.
  Execution evidence: `gp-d03-seed-proof.txt` under the GP evidence directory;
  13-case focused `work_seed_` suite, 13-case Memcheck pass, and 246-test
  final-tree assurance with differential and mandatory stateful campaigns.
- [x] **GP-D04 — Register bounded dependency waiters.** Associate blocked work
  with generation-bearing dependencies and phase/metadata versions.
  Check: subscriptions are charged, deduplicated, removable on erasure and not
  semantic roots; capacity exhaustion has an explicit same-backend outcome.
  Execution evidence: `gp-d04-waiter-proof.txt` under the GP evidence directory;
  8-case focused `work_waiter_` suite, 21-case `work_seed_` suite (13 D03 + 8 D04),
  both Memcheck passes (70,629 and 284,831 allocs==frees, zero errors/live bytes),
  and 254-test final-tree assurance with differential and mandatory stateful
  campaigns. Waiters bind publisher-owned live phase_version (serial-owned) and
  cloned type-registry epoch; sweep receives live publisher values post-drain and
- [x] **GP-D05 — Wake affected work instead of rescanning roots.** Propagate
  readiness changes and account for delegation/update work separately.
  Check: unrelated changes do not force whole-frontier reconstruction; lost
  wake-ups, repeated wake-ups and stale queued entries cannot alter results.
  Execution evidence: `gp-d05-wake-proof.txt` under the GP evidence directory;
  7-case focused `work_wake_` suite through the real journal drain hook, 8-case
  `work_waiter_` and 28-case `work_seed_` suites with no regressions, Memcheck
  wake pass (511 allocs==frees, zero errors/live bytes), and 261-test
  final-tree assurance with differential and mandatory stateful campaigns.
  Bounded (node, incoming, dependency) watcher index avoids O(W) scans; every
  wake carries token/refs/stamps with runnable=false, coordinator_update=true.
- [x] **GP-D06 — Enforce canonicalization and error priorities.** Integrate
  merge/decay/eraser enablement, eager argument dependencies and occurrence order.
  Check: local readiness does not authorize a forbidden early commutation or
  allow a later diagnostic/effect to overtake the earlier required boundary.
  Execution evidence: `gp-d06-priority-proof.txt` under the GP evidence directory;
  6-case focused `work_priority_` suite, 7-case `work_wake_`, 8-case `work_waiter_`
  and 34-case `work_seed_` suites with no regressions, Memcheck priority pass
  (35,956 allocs==frees, zero errors/live bytes), and 267-test final-tree
  assurance with differential and mandatory stateful campaigns. Canonical merge
  precedes decay, pair, commutation; eager demand_index orders left-to-right with
  deterministic first-error precedence; refused commutations seed WORK_BLOCKED
- [x] **GP-D07 — Invalidate exact affected preparations.** Check captured
  versions and complete footprints before reuse. Check: unchanged active nodes
  with rewired boundary ports invalidate the old plan; type/image/handler
  dependencies are not hidden behind node-generation checks alone.
  Execution evidence: `gp-d07-preparation-proof.txt` under the GP evidence directory;
  6-case focused `work_preparation_` suite, 6-case `work_priority_`, 7-case
  `work_wake_`, 8-case `work_waiter_` and 40-case `work_seed_` suites with no
  regressions, Memcheck preparation pass (289 allocs==frees, zero errors/live
  bytes), and 273-test final-tree assurance with differential and mandatory
  stateful campaigns. Footprints carry boundary wire_ids, type/semantic/handler
  identities and publisher versions; in-place rewires and type drift invalidate
  while unrelated preparations stay reusable.
- [x] **GP-D08 — Differentially verify notification completeness.** In an
  isolated debug oracle, compare maintained admissible work with fresh reference
  discovery at stable boundaries over mutation/adverse schedules. Check: compare
  allowed obligations, not identical incidental queue order; no missed live work.
  Execution evidence: `gp-d08-oracle-proof.txt` under the GP evidence directory;
  5-case focused `work_oracle_` suite, 6-case `work_preparation_`, 6-case
  `work_priority_`, 7-case `work_wake_`, 8-case `work_waiter_` and 45-case
  `work_seed_` suites with no regressions, Memcheck oracle pass (313
  allocs==frees, zero errors/live bytes), and 278-test final-tree assurance
  with differential and mandatory stateful campaigns. Multiset comparison of
  admissible obligations detects missed/spurious/mismatched-kind drift while
- [ ] **GP-D09 — Remove steady-state oracle scanning from the optimized path (acceptance reopened).**
  Keep the untouched reference as a separate oracle, not a silent hot fallback.
  Check: the new path exposes scan/update counts and explicit invalidation errors;
  the prior unadopted eligibility-index proof gaps are actually closed.
  Execution evidence: `gp-d09-steady-state-proof.txt` under the GP evidence directory;
  4-case focused `work_steady_` suite, 5-case `work_oracle_`, 6-case
  `work_preparation_`, 6-case `work_priority_`, 7-case `work_wake_`, 8-case
  `work_waiter_` and 49-case `work_seed_` suites with no regressions, Memcheck
  steady pass (246 allocs==frees, zero errors/live bytes), and 282-test
  final-tree assurance with differential and mandatory stateful campaigns.
  scan_count pinned at 1 across wake updates, consumes, invalidations and
  corruption paths; update/invalidation counters advance exactly; the oracle
  runs only on explicit demand.
  Correction: these historical component tests did not exercise production
  scheduling. Current integration counts rooted restarts and still uses reference
  demand traversal; the stated no-scan acceptance criterion is not satisfied.

### GP-E — Own practical preparation before distributing it

Targets: `delta_cpu.c3:leaf(false)/leaf(true)` boundary, current practical-rule
modules, executable templates, pure dispatch helpers. Depends: GP-C and GP-D.
Exit: at least one substantial bounded practical family has an owned plan and
single-lane equivalence; unsupported families still use their existing net path.
- [x] **GP-E01 — Classify every practical rule family.** Record read sets,
  mutations, allocation bounds, retained resources, possible errors and effect
  behavior. Check: each family is eligible, explicitly ordered, or awaits a named
  prerequisite; no arithmetic slice is called full practical coverage.
  Execution evidence: `gp-e01-classification-proof.txt` and
  `gp-e01-practical-family-classification.md` under the GP evidence directory;
  7 families (fixed-shape arithmetic, nominal/closure dispatch, generic
  selection, spread lift/gather, handlers/State/resumptions, affine Cells,
  opaque native) with executable `delta_practical_classify` mapping and exact
  per-family property bounds; 7-case `practical_classification_` suite plus
  work_steady_/oracle/preparation/priority/wake/waiter/seed suites with no
  regressions, Memcheck classification pass (12 allocs==frees, zero
  errors/live bytes), and 290-test final-tree assurance with differential
- [x] **GP-E02 — Replace the selected family's borrowed scratch contract.**
  Each occurrence has owned, bounded preparation with explicit disposal.
  Check: two prepared occurrences coexist, and cancellation/invalidation of one
  leaves the other and any authenticated host-request identity unaffected.
  Execution evidence: `gp-e02-plan-proof.txt` under the GP evidence directory;
  owned `DeltaPracticalPlan` records with prepare/execute/cancel/dispose in
  `src/net_work_plan.c3`, 4-case `practical_plan_` suite plus
  classification/steady/oracle/preparation/priority/wake/waiter/seed suites
  with no regressions, Memcheck plan pass (140,303 allocs==frees, zero
  errors/live bytes), and 294-test final-tree assurance with differential
  and mandatory stateful campaigns.
- [x] **GP-E03 — Preserve the existing callee-template mechanism.** Prepare
  finite Fan instantiation/binding data from the immutable executable image.
  Check: captures, recursive calls, generic/nominal identities and return contracts
  agree with reference; neither source AST execution nor whole-program copies appear.
  Execution evidence: `gp-e03-template-proof.txt` under the GP evidence directory;
  owned `DeltaCalleeTemplatePlan` records with prepare/validate/dispose in
  `src/net_work_plan.c3`, 4-case `callee_template_` suite plus
  practical_plan_/classification and work_seed suites with no regressions,
  Memcheck template pass (144,987 allocs==frees, zero errors/live bytes),
  and 298-test final-tree assurance with differential and mandatory stateful campaigns.
- [x] **GP-E04 — Specify local rewrite and reuse recipes.** Separate immutable
  observations, staging, writes, newly enabled work and explicit destruction.
  Check: reuse is legal for the exact existing slot/agent state; structural
  similarity alone never reuses a live Cell, storage lease or foreign authority.
  Execution evidence: `gp-e04-recipe-proof.txt` under the GP evidence directory;
  `DeltaRewritePhase` (observe/stage/write/enable/destroy) and `DeltaReuseLegality`
  enums plus owned `DeltaRewriteRecipe` records with `delta_rewrite_check_reuse_legality`
  and `delta_practical_plan_execute_recipe` in `src/net_work_plan.c3`, 6-case
  `practical_recipe_` suite plus callee_template_/practical_plan_/classification and
  work_seed suites with no regressions, Memcheck recipe pass (209,847 allocs==frees,
  zero errors/live bytes), and 304-test final-tree assurance with differential
  and mandatory stateful campaigns.
- [ ] **GP-E05 — Execute owned plans with one lane first (acceptance reopened).** Use the new
  discovery/plan path on the same graph and compare with the unchanged reference.
  Check: values, positioned errors, effects, sharing and resources match; changed
  administrative counts are explained rather than hidden.
  Execution evidence: `gp-e05-lane-proof.txt` under the GP evidence directory;
  owned-lane probe (`delta_owned_lane_leaf`, commit delegates to `delta_net_rewrite`)
  plus `delta_net_execute_owned_lane` one-worker lane in `src/net_work_plan.c3`,
  4-case `owned_lane_` suite plus 11-case `practical_recipe_` and 3-case
  `practical_admission_` suites with no regressions, Memcheck lane/recipe/admission
  passes (247,433/385,025/105,468 allocs==frees, zero errors/live bytes), and
  316-test final-tree assurance with differential and mandatory stateful campaigns.
  Correction: that probe delegated commits and did not establish owned execution.
  The corrective path now commits prepared scalar arithmetic recipes, with real
  commit counters and preserved fallback admission. Broader milestone acceptance
  remains separate from this bounded integrated family.
- [x] **GP-E06 — Exercise stale-plan and partial-allocation failures.** Intervene
  between observation, reservation, claim, staging and publication.
  Check: stale inputs cause disposal/re-preparation or a defined failure before
  mutation; no half-rewrite, stale pointer, double release or skipped diagnostic.
- [ ] **GP-E07 — Admit the first useful owned practical family (acceptance reopened).** Start with
  bounded pure call/template/constructor work justified by the measured bottleneck,
  not just tiny pointer splices or a benchmark-specific rule.
  Check: a work ledger shows that useful preparation/execution moved out of the
  shared borrowed slot without weakening checks; this alone is not scaling acceptance.
  Execution evidence: `gp-e07-admission-proof.txt` under the GP evidence directory;
  FIXED_ARITHMETIC admitted via the owned recipe+lane path (GP-E04/GP-E05) with
  GP-E06 fail-closed discipline, non-admitted families on reference dispatch with
  zero owned steps (gate: 2 eligible / 3 ordered / 2 awaiting), `practical_admission_`
  3 passed plus `owned_lane_` 4 and `practical_recipe_` 11 with no regressions,
  Memcheck admission/lane/recipe passes (105,468/247,433/385,025 allocs==frees,
  zero errors/live bytes), and 316-test final-tree assurance with differential
  and mandatory stateful campaigns.
  Correction: scalar arithmetic now genuinely uses owned recipes in the eligible
  CPU route, but this does not establish the substantial call/template/constructor
  preparation coverage or bottleneck reduction required above.

### GP-F — Give CPU workers bounded local reduction streams

Targets: `delta_cpu.c3`, the proven GP-D/GP-E path, arena reservation services.
Depends: GP-E07. Exit: adversarially correct local-progress CPU execution, with
same-scheduler one-lane and public-route controls ready for GP-J.

- [x] **GP-F01 — Define lane and service-thread accounting.** Specify the
  calling thread's role, actual helper count and allocation-service fairness.
  Check: the same worker loop is usable at N=1 and N>1; public `--threads 1`
  remains the serial reference, while the diagnostic CPU1 is clearly separate.
  Execution evidence: `gp-f01-lane-proof.txt` and `gp-f01-identity.txt` under
  the GP evidence directory; explicit `DeltaCpuLaneRole`/`DeltaCpuLaneCounters`
  lane records and the single-site `delta_cpu_service_yield` fairness helper in
  `src/delta_cpu.c3`, public `delta_reduce_net_cpu` delegating to unchanged
  serial `delta_reduce_net` at one worker (`workers_started == 0`,
  `lanes_used == 0`), test-only `delta_reduce_net_cpu_diagnostic` CPU1 lane
  (`workers_started == 1`, `lanes_used == 2`, `coordinator_waves > 0`,
  `rewrites == 6`, `steps == 6`) and the parallel 4-worker route
  (`workers_started == 4`, `rewrites == 6`) all `DELTA_REDUCTION_DONE` on the
  same six values in `cpu_lane_serial_and_parallel_loops_agree`, with `cpu_`
  7/0, `node_interaction_` 59/0, `runtime_contract_` 94/0, Memcheck `cpu_`
  (367,580 allocs==frees, zero errors/live bytes) and 319-test assurance.
- [x] **GP-F02 — Introduce bounded worker-local work bags.** Queue owned
  descriptors, not unleased pointers or partially constructed subnets.
  Check: local enqueue/dequeue, empty/full behavior and descriptor disposal are
  correct and charged before adding stealing.
  Execution evidence: `gp-f02-bag-proof.txt` and `gp-f02-identity.txt` under
  the GP evidence directory; owned `DeltaCpuWorkBag` init/enqueue/dequeue/dispose
  over a bounded FIFO of indices into the pool-owned admitted job array with
  fixed per-lane `bag_slots`, refuse-without-loss at capacity, and a counted
  fail-closed `DELTA_REDUCTION_INVALID_NET` on the impossible-overflow path in
  `src/delta_cpu.c3`; bag records and index storage charged in the
  `delta_reduce_net_cpu` pool byte formula with the C08 workspace expectation
  extended accordingly; `cpu_bag_enqueue_dequeue_dispose_charged_bounds` and
  `cpu_bag_over_capacity_refuses_without_loss` pass with `cpu_` 7/0,
  `node_interaction_` 59/0, `runtime_contract_` 94/0, Memcheck `cpu_`
  (367,580 allocs==frees) and the C08 workspace test (35,009 allocs==frees)
  both zero errors/live bytes, and 319-test assurance.
- [ ] **GP-F03 — Drain locally within the admitted quantum.** Allow dependent
  local discovery and practical steps without a global join after each tiny group.
  Check: stop before exhausting reserved slots/bytes/steps or crossing an unproved
  boundary; ordered work and allocator-service requests still make progress.
- [ ] **GP-F04 — Add stealing at explicit transfer boundaries.** Steal only
  well-formed transferable work and revalidate/claim its complete footprint.
  Check: no duplicate execution, ownership loss, plan scratch aliasing or transfer
  of thread-affine resources; a correct locked queue is acceptable initially.
- [ ] **GP-F05 — Service allocation without arena-lock deadlock.** Refill
  bounded credits through the existing arena authority, before mutation claims.
  Check: a worker never waits for a service that needs its held claims; page growth,
  metadata directory access and external observers follow the preserved arena rules.
- [ ] **GP-F06 — Publish, notify and retire without premature reuse.** Release
  completed writes before newly enabled work is observable; batch explicit
  retirement only under proved lifetime conditions.
  Check: parked readers and late workers cannot see recycled generations or partial graphs.
- [ ] **GP-F07 — Verify termination, fairness and cancellation races.** Exercise
  idle/steal races, pending notifications, blocked allocation, native completions,
  partial quanta and shutdown. Check: no empty-queue false DONE, lost work,
  starvation or teardown while a user still retains graph/resource access.
- [ ] **GP-F08 — Run the CPU ownership correctness campaign.** Cover varied
  lanes/schedules, overlapping boundaries, stale slots, payloads, quotas and
  corruption rejection; use applicable TSan/Memcheck checks and assurance.
  Check: exact semantic/resource observations and truthful lane counts; report
  unavailable race tooling rather than declaring race freedom.

### GP-G — Cover the ordinary language and effectful boundaries

Targets: existing runtime/values/effects/iteration/host/storage/JIT modules,
source-free execution and maintained examples. Depends: GP-F functional gate.
Exit: an explicit whole-language/backend capability ledger, not a pure-only claim.

- [ ] **GP-G01 — Cover closures, recursion and nominal dispatch.** Include
  captured values, recursive constructors, matches, generic results and ambiguous
  methods. Check: positioned errors and declared result contracts match; ordinary
  independent calls progress without user-written parallel annotations.
- [ ] **GP-G02 — Cover native scalar and aggregate values.** Include I64
  boundaries, inline/stored strings, arrays and nominal records. Check: stable
  storage authentication, homogeneity and payload accounting survive; large
  comparisons remain ordered until a bounded owned implementation is proved.
- [ ] **GP-G03 — Cover correlated and Cartesian spread work.** Exercise shared
  origins, independent origins, nested flattening and ordered gather.
  Check: eager errors/effects and correlation remain exact; increased width is
  not generated by cloning the program or enumerating alternatives on the host.
- [ ] **GP-G04 — Cover handlers, State and resumptions.** Exercise lexical
  ordering, abort, one-shot/multi-shot use and independent immutable snapshots.
  Check: no replayed effect, cross-branch State leakage or retention cycle caused
  by scheduling descriptors and waiters.
- [ ] **GP-G05 — Cover affine Cells and discarded work.** Include one-root
  transfer, duplicate-root rejection, freeze, recursion and erased branches.
  Check: exact once-only cleanup after all users retire, with no global tracing
  sweep introduced to compensate for a missing local ownership notification.
- [ ] **GP-G06 — Preserve general native-call concurrency.** Exercise compatible
  pure/reentrant calls, conflicting buffers, ordered I/O and thread-affine calls.
  Check: compatible calls can overlap without explicit parallel syntax; unknown
  contracts remain conservative, and no opaque call is internally parallelized by fiat.
- [ ] **GP-G07 — Cover asynchronous completion and cancellation.** Include
  completion-before-cancel, cancel-before-completion, duplicate/forged tokens and
  capacity pressure. Check: libraries, callbacks, buffers and resources remain
  retained until acknowledged retirement; graph erasure is not native cancellation.
- [ ] **GP-G08 — Verify execution-route parity and capability reporting.** Run
  applicable public serial/CPU/JIT/REPL/source-free AOT routes and existing native
  embeddings. Check: no stale plan/pointer/lease is serialized; unsupported routes
  are explicit, and unchanged source-free execution does not depend on copied sources.

### GP-H — Give indexed device storage explicit reusable-slot lifetimes

Targets: `delta_vulkan*.c3`, `mitos_vulkan_layout.h`, shared indexed C/GLSL
allocation/rule/validation code, existing effect/host import boundaries.
Depends: GP-B contracts and GP-C/GP-D/GP-E single-lane proofs; full GPU adoption
also depends on GP-G. CPU speedup is not a prerequisite for independent device
design. Exit: indexed-reference lifecycle parity before concurrent device allocation.

- [x] **GP-H01 — Inventory retained indexed references.** Cover live edges,
  queues, eraser indexes, suspended cursors, template links, host aliases and
  exported/imported boundaries. Check: every reference that can survive retirement
  has a generation/ownership validation rule; a bare recycled index is insufficient.
  Execution evidence: `.agents/evidence/gp/gp-h01-indexed-reference-inventory.md`
  (14-row R1–R14 inventory, sections 0–5). This is an inventory deliverable only:
  it records which retained references currently lack generation validation and
  the smallest rule each would need, and claims no GP-H02..GP-H07 design or fix.
  Already generation/authority-validated: frontier queue
  (`frontier.inc:108-110,213-217`, `net.c:224-227`), host boundary manifest
  (`schedule.inc:141-153`, `net.c:229-241`, `delta_vulkan_image.c3:405-429`),
  suspended cursor wire (`schedule.inc:221-229`), native request/resource tokens
  (`mitos_net_effects.c3:1208-1220`, `mitos_net_host.c3:331-332,799-834`).
  Liveness-only, no generation: device eraser index list, suspended scan
  node/port state, device live-edge dereferencers, claim/epoch marks.
  Highest-risk latent asymmetry: `delta_vk_import` binds existing host slots via
  `generation_ref` without comparing the exported 64-bit generation
  (`delta_vulkan.c3:530,554,556,569`) while that generation is used only for
  erase (`:617-624`) and presence (`:568`); latent, not reproducible today
  because the device lease is synchronous and quiescent. AOT deliberately
  renumbers to dense ordinals and drops generations
  (`mitos_net_image.c3:8-11,40-60,168-187`) and is the safe pattern. The device
  ABI is append-only by contract, so bare indices are safe only because nothing
  is recycled.
- [x] **GP-H02 — Specify device slot reservation and explicit free lists.**
  Preserve the host lifecycle semantics with device-appropriate storage/atomics.
  Check: reserve/initialize/publish/claim/retire/reuse ordering is defined without
  a tracing collector, host pointers, or unsupported atomic-width assumptions.
  Execution evidence: `.agents/evidence/gp/gp-h02-device-slot-spec.md`
  (515 lines / 45,520 bytes; sections 0–6 plus a confirmed-vs-inference split).
  This is a specification deliverable only: it defines the device ordering contract
  O1 reserve → O2 initialize(FREE, gen 0) → O3 publish/spend(generation bump, LIVE)
  → O4 claim → O5 retire → O6 erase → O7 reuse under a single-owner ledger
  (reservation is a preflight, not a stash), without a tracing collector or host
  pointers, and the storage/atomic choices S1–S8 each state their assumption and the
  query that replaces it (ABI/endianness/canonical offsets/layout overflow at
  `mitos_vulkan_net.c:31/60/64-65/32-43`; `shaderInt64` required but 64-bit atomics
  probed-and-unused; only 32-bit atomicAdd/Max/Exchange; intrusive free links in
  already-reserved words node +15 / port +14,+15 / wire +7; heads/counts in the
  private scheduler descriptor, never in the ABI). It keys the phase barriers B0–B6
  to `delta_net.comp:107/111/113/115/116/126/143/150` and the lane-zero serial
  segment, and closes each ranked H01 risk as a rule (H2-R1..H2-R10), with H2-R1
  binding only on equal exported/host generation (a newer generation erases the old
  life and pushes+remaps; an older one fails), and records append-only carve-outs
  (link words, String payload, immutable metadata, template table/bodies,
  H_TYPE_EXT interning, root slots) with explicit deferrals to GP-H03..GP-H07.
  The headline design is that lifecycle parity needs zero new atomic primitives
  because all device allocation already runs on lane zero (the parallel phases call
  `mv_parallel_apply`, which allocates nothing): reserve is a preflight over spare
  capacity plus the free list, spend is an infallible write plus a generation bump,
  and erase is a single-owner LIFO push after the claim-clearing retirement barrier.
  Nothing is implemented and no GP-H03..GP-H07 decision is claimed.
- [ ] **GP-H03 — Implement bounded node, port and wire reuse in the indexed reference.**
  Replace append-only exhaustion where explicit retirement permits reuse.
  Check: stale queued generations fail, live adjacency is preserved, and partial
  allocation cannot publish a malformed graph; keep core Delta rule meanings unchanged.
- [ ] **GP-H04 — Account for auxiliary links and payload extents.** Define
  explicit ownership/reuse for variable-sized runtime storage separately from
  immutable image metadata. Check: node reuse cannot conceal unbounded link/string
  growth; every extent, free-list entry and staging buffer is charged.
- [ ] **GP-H05 — Preserve host/device authority reconciliation.** Keep runtime
  identities, Cell/resumption ownership and genuine foreign resource leases
  authenticated across reuse/import. Check: a recycled slot neither resurrects
  dead authority nor frees resources still used by native/device work.
- [ ] **GP-H06 — Version only genuinely changed indexed contracts.** If layout
  or scheduler scratch changes, update producers, validators, consumers and shader
  checks together. Check: incompatible old modules fail clearly; source-free AOT
  remains a static image, never a serialization of free lists or live reservations.
- [ ] **GP-H07 — Verify bounded indexed lifetime behavior.** Compare the indexed
  reference with host semantics under repeated reuse, tiny capacities, wrap
  boundaries and failure injection. Check: live/high-water/free/payload growth is
  explicit; the old status-4 trace-capacity negatives are not silently called fixed.

### GP-I — Execute independent device work across workgroups

Targets: `shaders/delta_net.comp`, shared practical/frontier/scheduler includes,
`mitos_vulkan_dispatch.inc`, bridge and capability preflight. Depends: GP-H;
reuse GP-D/GP-E contracts and GP-G language witnesses. Exit: actual device
execution and ownership proof before claiming Vulkan performance.

- [ ] **GP-I01 — Specify bounded multi-workgroup epochs.** Use kernel boundaries
  for required grid-wide ordering, not a spin barrier assuming all groups are
  resident. Check: total admitted steps/resources respect one global allowance,
  not a per-group copy of it; cancellation/checkpoint semantics remain explicit.
  Parameterize actual dispatch geometry and partition the formerly single-owner
  scheduler prefix; merely launching more groups against that shared state is invalid.
- [ ] **GP-I02 — Partition descriptor queues and scratch by capability.** Keep
  authoritative graph records in the indexed arena; start with local descriptors
  and immutable metadata, not escaping shared-memory graph pointers.
  Check: actual shared-memory limits, queue/storage bounds and atomics are queried;
  HVM's 96 KiB scratch is not copied onto the current 32 KiB device.
- [ ] **GP-I03 — Execute the proven pure practical family on device workers.**
  Port the owned-plan and local-progress protocol, not a host interpreter call.
  Check: device counters and source-program results prove practical work actually
  executes outside the old lane-zero-only path.
  Replace singleton-only practical staging with bounded independently owned
  candidates. Preserve callback lease transitions; never call the current shared
  preparation context concurrently just because its inputs look independent.
- [ ] **GP-I04 — Publish and route newly enabled device work.** Integrate
  dependency updates, transfer/steal eligibility and stable-slot identities.
  Check: cross-group producer/consumer visibility, duplicate notification,
  stale entries and bounded spill/overflow behavior are correct.
- [ ] **GP-I05 — Apply optional compiler-derived locality hints.** Identify
  independent recursive work using executable templates and existing source
  structure, never mandatory user annotations or benchmark names.
  Check: hints affect placement only; ignoring them preserves results and all
  sharing/effect contracts. Do not treat hints as proof of available width.
- [ ] **GP-I06 — Retire only after device and host users quiesce.** Integrate
  erasure, cancelled work, global queue drain and host/foreign holds.
  Check: no reuse with in-flight references, no cache/fence/barrier removal,
  and no local graph view escapes without a proved global identity/publication rule.
- [ ] **GP-I07 — Verify host boundaries and failure accounting.** Exercise
  real ready/suspend/fail/cancel native paths plus submit/wait/device failure.
  Check: original graph publication policy, attempted API counters, poisoned
  sessions and drain-before-destruction remain correct, without effect replay.
  Show eligible independent device/host work progressing while another native
  request is blocked; suspend dependent work without turning every pending
  ordered occurrence into a global execution stop. Include all existing host,
  queue and scratch caps in the shared reservation budget.
- [ ] **GP-I08 — Complete the actual Vulkan semantic/resource matrix.** Use
  ordinary source, sharing witnesses and supported artifact-loading embeddings.
  Check: serial/CPU/indexed-reference/device agreement at observable boundaries,
  explicit remaining capability gaps, and no CPU fallback or leaf-shader-only claim.

### GP-J — Measure, accept and integrate without changing the target

Targets: existing assurance/scripts/examples, canonical capability documentation,
benchmark evidence and execution-route integration. Depends: applicable CPU
and/or GPU functional gates above. This phase is executed after implementation,
not during this planning-only request.

- [ ] **GP-J01 — Repair comparator provenance before new measurements.** Build
  matched controls from pinned sources/flags and record actual compiler/binary
  identities. Check: the old BHSA stdout-only control is not reused as a matched
  timing control; preserve its valid instrumented observations and qualification.
- [ ] **GP-J02 — Confirm useful work and sharing before timing claims.** Record
  eligible width, local progress, preparation/scan counts, semantic rewrites and
  graph/payload growth per workload. Check: reduced bookkeeping is real, no
  duplicated shared work, and no arithmetic-only or FFI-only stand-in for net scaling.
- [ ] **GP-J03 — Measure same-scheduler CPU scaling.** Compare CPU1/2/4/8 plus
  the public serial reference, with rotating paired runs and actual helper counts.
  Check: report end-to-end wall, distributions/intervals, work and RSS; a faster
  coordinator-only control or overlap alone cannot accept CMS-6.
- [ ] **GP-J04 — Measure Vulkan against the fastest honest CPU.** Use the same
  ordinary-source job, result, limits and current correctness tree.
  Check: public end-to-end benefit, cold/warm startup split, actual device work,
  transfers and memory—not K8-relative gain, occupancy or host wait as GPU time.
- [ ] **GP-J05 — Validate only the profiling needed to explain a result.**
  Bound observer effect with matched controls; device timestamps, if needed, get
  their own validity/wrap/availability and lifetime checks.
  Check: disjoint host intervals, separate device elapsed scopes, no double-counted
  waits, unprovenanced comparators or repeated unrelated cold/Tree experiments.
- [ ] **GP-J06 — Run final applicable assurance and route checks.** Run
  `scripts/run-assurance.sh`, selected race/resource witnesses and actual backend
  source programs after the chosen implementation settles.
  Check: no unavailable backend is reported passing; keep core/reference/arena
  tests and update only contracts that were intentionally changed.
- [ ] **GP-J07 — Make one evidence-backed cutover and checkpoint.** Remove
  only obsolete optimized-path scaffolding after proof; retain the basic Delta
  machine, reference, stable arenas and explicit destructors. Update roadmap,
  affected docs and the chronological session report; immediately describe the
  `jj` change and create its successor. Check: CMS-6/7 stay open if their measured
  gates fail; no partial slice or mere successful build is renamed completion.

### Dependency summary and stopping rules

Primary sequence:

```text
GP-A -> GP-B -> GP-C + GP-D -> GP-E -> GP-F -> GP-G -> CPU GP-J
                         \-> GP-H -> GP-I + GP-G parity ---> GPU GP-J
```

GP-H may be designed after GP-B and implemented once the stated C/D/E proofs
exist; it need not wait for a positive CPU speedup. Shared mutation boundaries
are still integrated serially. Each phase's exit evidence is required before
its dependent optimized path is enabled.
GPU GP-J requires the GP-G language/effect/resource evidence on the device path
through GP-I08, not merely a first pure-family demonstration.

Stop adoption on semantic drift, missing mutation coverage, stale-reference or
reclamation failures, unbounded metadata, changed resource-limit behavior not
accounted for by the contract, or an invalid benchmark comparison. Keep the last
working same-net implementation while repairing the failed obligation. Ordered
rules remaining on a coordinator are explicit scheduling policy, not a second
evaluator or a silently unavailable language feature.

The plan deliberately does not promise that local queues alone produce speedup.
It makes the expensive discovery/preparation/allocation work part of the
ownership protocol while retaining the Delta abstract machine and non-GC arenas.
Acceptance remains the existing DR-08 behavior, sharing, CPU scaling and Vulkan
end-to-end gates.

## Library boundary and change protocol

Build on the versioned host ABI for general native-library bindings/adapters, immutable
buffers, Console/IO, and explicit resource lifecycle/completion operations; preserve
existing capability negotiation rather than inventing a competing library system.
Long-running/blocking native operations are supported scheduling targets, not excluded
because current host primitives are bounded. Package management and broad library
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
Do not retain borrowed ABI views across return or asynchronous submission. Retained
buffers, callbacks, handler contexts, and library code need explicit lifetime ownership
until work and permitted callbacks have retired. Define cancellation honestly: dropping
a continuation does not stop an in-flight native call, undo an external effect, or allow
its buffers/library to be freed. Reuse authenticated completion identity and exactly-once
retirement; never implicitly replay a call after failure or cancellation.

Before each change, name its milestone, invariants, dependencies, and acceptance
witnesses. Compare implementation claims with source and reproducible observations.
A changed user decision must update this plan and affected contracts directly;
record the decision and reason in the session report, not as competing current rules.
New discoveries update current-state evidence and gates without fabricating acceptance.
The read-only `MitosArchitecture` and `MitosScopeGuard` advisors in root `WATCHDOG.yml`,
enabled by project `.omp/config.yml`, review architecture and scope respectively.
Neither advisor is a test oracle or authority to expand the user's request.
Use `/advisor status` to inspect activation and `/advisor on` when needed; config edits
do not guarantee refresh of an already-running session. Final reports must distinguish
milestone acceptance, bounded experiments, known gaps, and overall DR-08 completion.
