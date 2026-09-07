# Mitos executable Delta runtime roadmap

Status: functional executable-net cutover exists. The serial, CPU, native, and Vulkan
implementations below replace the former evaluators. Broader evidence and performance
acceptance remain in progress; implementation is not acceptance.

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
Any first practical worker-intrinsic experiment must remain String-only: generic
`delta_net_equal` recursively traverses arrays/constructors and does not fit the
current bounded job footprint. Claim and revalidate both value nodes and every
incident boundary, retain storage handles until the wave retires, and publish only
the precomputed Bool after quiescence. Preserve source-order error precedence,
generation authentication and sharing/erasure lifetimes; this is a design constraint,
not an implemented worker capability.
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
Measurement record first: Nat 64-depth-16 historical source, not a String-copy
assumption; profiled against serial and the same CPU scheduler at 1/2/4/8 workers.
Only a measured hot path justifies worker-prepared private-payload transactions.
No scaling is claimed yet.
Deliverable: repeatable worker scaling on one substantial net
workload with full DR-08 accounting. Dependency: DR-03. Acceptance: the DR-08
CPU-scaling gate as written; method compares identical jobs on a one-worker
control versus 2/4/8 workers with meaningful end-to-end wall-time/work/memory
accounting. No thresholds are set here. Non-goals:
claiming coordinator-work savings or observed
overlap as scaling.

### CMS-7 — Vulkan end-to-end gate (ACTIVE under DR-08 gate, not complete)
Candidate fixed after baseline: source-first ordinary tree with existing methods.
Actual work: preserve 64 semantic-step checkpoints/64 kernel cycles; measure a bounded
8-kernel VkDispatch bundle with compute-to-compute barriers versus a one-submit baseline;
report checkpoint/kernel-dispatch/queue-submit/fence distinctly; end-to-end benefit must
beat the fastest applicable CPU on the same job; cold/warm reported separately. No image
ABI/quota changes. Deliverable: Vulkan end-to-end benefit on one substantial workload
with cold/warm compilation split from steady-state execution. Dependencies:
DR-03, DR-06. Acceptance: the DR-08 Vulkan-benefit gate as written; method
compares identical jobs with meaningful end-to-end wall-time/work/memory
accounting, not drive-time alone. No thresholds
are set here. Non-goals: same-backend drive-time savings or
device-slice execution (DR-05) presented as end-to-end benefit.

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
