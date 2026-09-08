# Taelin / HigherOrderCO primary-implementation research

Owner: `taelin-implementation-research` (sole owner per Main; old shared writer
`vulkan-next-evidence-design` acked stop, checkpoint `98a81bac`, no retained
unpublished notes). The 228-line prior scout note overwritten into this path is
preserved separately at `.agents/evidence/literature/taelin-research-prior-scout-note.md`
(md5 `f8548278…`); useful facts from it are integrated below, not lost. No report or
version-control operations were performed.

Date: 2026-09-08. Scope: Taelin-authored and HigherOrderCO-primary
implementations/writings relevant to the Mitos CPU/GPU scaling failure. Formal calculus
is the academic worker's lane (`academic-research.md`, independent); this file is
implementations, author writings, mechanism evidence, Mitos mapping. Research-only: no
code edits, builds, profiles, benchmarks, or GPU runs. Every citation was fetched live
(raw/API/blob/atom) this session; access limits recorded. Nothing invented.

Mitos context (plan + Main's primary reads of CPU 535–675 / shader 87–126): CPU waves
average ~10 tiny commits with coordinator-owned preparation; the measured profile is
dominated by ~112 ms frontier work + ~68 ms probes, not the ~1 ms lane commits — so
mechanisms below are judged by whether they address frontier/probe/discovery cost and
lane-0-only practical work, not by micro-commit speed. GPU uses one 32-lane workgroup
with lane-0 practical work; host wait ≈1.715 s, session ≈0.727 s vs fastest CPU
≈0.025 s. Mitos EXPERIMENTED with a queued eligibility index (7.42% warm-drive gain in
that experiment) but did NOT adopt it — mutation-notification and claim-scratch-lifetime
proof are missing — so "add a redex queue" must NOT be sold as an untried trivial patch.
Goal direction: workers own safe
LOCAL PROGRESS including discovery/practical work, not only tiny splices; core-claim
and effect-ordering proof obligations remain.

## 1. Inspected commits (not verified HEADs)

Fetching content at a SHA proves existence at that commit, not latest. Dates for
HVM3/HVM4 are inspected last-commit dates, not first-release dates. HVM1 date is
assignment-provided; primary commit link
`https://github.com/HigherOrderCO/HVM1/commit/7365a56cca56a5853c979755891cb86aa343c42d`
not separately fetched — cite as reported date until verified.

| Generation | Repository | Inspected commit | Date basis | Status |
|---|---|---|---|---|
| Minimal IC (older snapshot) | `VictorTaelin/Interaction-Calculus` | `6a2ff10791ad35f3c111b12c3aa7a390b0971770` | metadata Mar 2025, scout-inspected | Superseded snapshot |
| Minimal IC (current, verified this session) | `VictorTaelin/Interaction-Calculus` | `e9f0185682ba8b41205691efd4f58491dc405a53` | Nov 2025, raw README `:1-60` read | Active reference |
| ICVM | `HigherOrderCO-archive/ICVM` | `dbd89e59c0c6da35d216593256a0f8a11133e3f4` | 2023-05-19, scout-inspected | Archived |
| HVM1 | `HigherOrderCO/HVM1` | `7365a56cca56a5853c979755891cb86aa343c42d` | 2024-02-07 reported date | Rust prototype, lazy |
| HVM2 | `HigherOrderCO/HVM2` | `654276018084b8f44a22b562dd68ab18583bfb5b`; paper `c68effbc0a4d5f74b4c833c59197b65381b13349` | Aug 2024 history; pushed 2024-11-21 per org API | C/CUDA backend generation |
| HVM3 | `HigherOrderCO/HVM3` | `fba2e9c82faf6e2f019c9ecea94c32f19a8b7820` | 2026-01-29 inspected last commit | Haskell+C, WIP |
| HVM4 | `HigherOrderCO/HVM4` | `6defdfc7dae2a3cca5dd6e74ed0612385b5646a8` | 2026-05-30 inspected last commit | C rewrite, pre-launch ("Use at your own risk") |
| Bend | `HigherOrderCO/Bend` | `814453670d0e0d6777c1313c972764dba0491b7f` | 2026-07-07 commit page | Active language frontend |
| bench | `HigherOrderCO/bench` | `56a8e1615cd9539b22733f5c4b792556ec6fdce6` | 2026-03-18 via `commits/main.atom` (API rate-limited) | Harness only, no results |

Current-vs-older IC README (both read): current keeps affine+global vars and
first-class SUP/DUP, adds `ERA: "*"` to the grammar, points the HVM link at
`HigherOrderCO/HVM3`, announces a plain-C reference implementation plus a single-file
Haskell learning implementation. No rule-level diff established (only `:1-60` re-read).

Peer-review status: the HVM2 paper is an *inspected WIP draft; no peer-reviewed
publication was identified* in this corpus. README/GUIDE/issues are author or reporter
claims.

Access limits: GitHub REST `contents`/`trees`/commit lookup rate-limited mid-session
(HTTP 403/429); pins above combine assignment values, org API `pushed_at`, successful
blob fetches at pin, and the bench atom feed.

## 2. Author timeline

- **2022 — HVM1 prototype (Rust).**
  `https://github.com/HigherOrderCO/HVM1/blob/7365a56cca56a5853c979755891cb86aa343c42d/README.md`.
  "Pure functional… lazy, non-garbage-collected and massively parallel… beta-optimal,"
  but "The code here is a prototype… tons of optimizations and — most importantly —
  correctness work." Lazy model (vs HVM2's later eager). Tree at pin: `runtime/` +
  `api.rs`, `lib.rs`, `main.rs`.
- **2024-08 — HVM2 (Rust/C/CUDA).**
  `https://github.com/HigherOrderCO/HVM2/blob/654276018084b8f44a22b562dd68ab18583bfb5b/README.md`.
  "Successor to HVM1… simpler, faster and, most importantly, more correct."
  `run/run-c/run-cu`, `gen-c/gen-cu`; "CUDA versions have much higher peak performance
  but are less stable. As a rule of thumb, `gen-c` should be used in production." CUDA
  12.x, NVIDIA-only, Windows unsupported. Paper source at pin `…/paper/HVM2.typst`
  (PDF pp. 1–25 read), header "work in progress".
- **2024→2026-07 — Bend on HVM2.**
  `https://github.com/HigherOrderCO/Bend/blob/814453670d0e0d6777c1313c972764dba0491b7f/README.md`.
  "High-level, massively parallel… powered by the HVM2 runtime." Admissions: 10k+
  threads design goal, **lower single-core performance**, NVIDIA-only, codegen "early…
  not as mature as GCC/GHC".
- **2025-03→2025-11 — IC model repo.** Older pin `6a2ff10…`, current `e9f0185…` (§1).
  Explicit caveat: IC ≠ λ-calculus (`λx.(x x)` not representable; conversely call/cc,
  O(1) queues, linear HOAS). Repo claim, not peer review.
- **2026-01 — HVM3 (Haskell, WIP).** README at pin: successor combining HVM1+2, main
  Bend compile target, WIP. Specs `IC.md`, `HVM.md`, `INTERS.md` (rules doc still WIP).
  `hvm run file.hvml [-c]`; `-c` emits standalone C.
- **2026-03 — bench harness (TS).** Runner at pin `…/bench/blob/main/bench.ts`:
  defaults warmup=1, min/max runs=1, min_secs=0 (one warmup + one timed call); 64 MiB
  cap; 20-min timeout; HVM runs pass `-S -T<N>`; modes cover bend-bun/node, Bend-via-HVM
  interpreted/compiled with thread counts, native TS, HVM interpreted/compiled. No
  results files found — methodology evidence only.
- **2026-05 — HVM4 (single-file C, pre-launch).** README at pin: runtime for the IC,
  "before launch. Use at your own risk." `clang -O2 -o src/hvm src/hvm.c`; flags `-s`
  stats, `-D` step trace, `-C10` collapse/flatten limit. Docs `docs/theory/…`,
  `docs/hvm/{core,memory}.md`, `docs/hvm/interactions/`.

## 3. HVM2 mechanisms (pinned source, line-anchored; blob URLs at `6542760…`)

### 3.1 Memory: 32-bit ports, 64-bit nodes, atomic buffers

- `src/hvm.c#L43-L77`: `typedef u8 Tag; typedef u32 Port; typedef u64 Pair;` tags
  VAR/REF/ERA/NUM/CON/DUP/OPR/SWI, rules LINK..SWIT. `new_port` packs
  `(val << 3) | tag` (`L148-L179`); a node is two ports in one u64, implicit principal
  port omitted (paper §3.1/§7.1: "key to making parallel C and CUDA versions efficient").
- `src/hvm.c#L89-L116`: `APair node_buf[1<<29]; APort vars_buf[1<<29];
  APair rbag_buf[…]; a64 itrs; a32 idle` — fixed atomic arrays (paper §13.4 admits
  29-bit/4 GB and 24-bit-numeral limits).
- `src/hvm.c#L118-L132`: `struct TM { tid; nput/vput/sidx/nloc/vloc; Pair
  hbag_buf[HLEN]; }` — local high-priority stack + partition of the global bag, not one
  global queue. Rust (`src/hvm.rs#L1-L105`, `#L420-L510`, `#L859-L934`) mirrors
  representation but its evaluator drains one local RBag; **parallel Rust orchestration
  was not found** — the parallel CPU story is the C/pthreads runtime.

### 3.2 Atomic linker (the single synchronization primitive)

- `src/hvm.c#L793-L849` (`peek/enter/link`): `vars_exchange(…, B)`; partner occurrence
  already in the substitution map → build redex, else defer. Paper §5 pseudocode plus
  three worked interleavings (§5.1–5.3). Relaxed atomics. No CAS redex-claim and no
  lock: `atomic_exchange` take *is* the claim (`interact`, `L1071-L1120`; failure pushes
  the redex back).
- Paper §8: "just compute global redexes concurrently, until there is no more work to
  do… every work that **can** be done in parallel **will** be done in parallel… strong
  confluence… total work is independent of order." Order-independence of *work count*
  (Lafont confluence), not a speedup guarantee.

### 3.3 Interactions (LINK non-local; CALL; VOID/ERAS; COMM/ANNI; OPERATE/SWITCH)

- Paper §4: LINK (global substitution, only non-local rule); CALL (REF expand by copying
  static Book def); VOID/ERAS (granular parallel GC); COMM (different-type clone);
  ANNI (same-type → two redexes; β/pattern-match); OPERATE/SWITCH (native numbers).
  Table §4.9 with author's own flag: **"CON-SWI being comm is problematic"**.
- C `L912-L1007`: `node_exchange(…,0)`/`node_take` consume words; COMM reserves "4
  nodes + 4 vars". Paper §7.3 five-step pattern (allocate → load → fresh vars → store →
  atomically link): "other than the linking, all operations here are local… thread that
  holds a redex implicitly owns both trees."
- Extensions buy speed, not expressivity (paper §3.2): REF (fast globals, laziness in
  strict setup, constant-space tail-calls), NUM/OPR/SWI (native integers; Church/Scott
  emulation "very inefficient").
- **CALL invariant correction (overrestrictive draft fixed):** Mitos forbids cloning the
  ENTIRE program/net PER SPREAD alternative and host enumeration; ordinary
  function-call/template instantiation is required and legal (finite Fan templates).
  REF-style definition instantiation CAN transfer provided captured sharing, origin
  markers, and effect contracts are preserved. Distinguish the concrete unsound case —
  HVM2's single-DUP cloning of a higher-order cloner (Church `2^2`, paper §13.1) — from
  legitimate materialization of a callee graph. No "only ALO" ban: ALO lazy-layer
  expansion is one transferable shape, not the only legal one.

### 3.4 CPU scheduler: local bags + stealing, WITH barriers and per-normalization spawn

- `push_redex/pop_redex`, `L588-L630`: high-priority → local `hbag`; low →
  `atomic_store` into the thread's own global-rbag slice; pop local-first, then own
  slice via `atomic_exchange`.
- `evaluator`, `L1126-L1175` (read this session): `atomic_store(idle, TPC-1)` +
  `sync_threads()` init barrier; busy/idle atomic accounting; steal from previous
  thread's slice via `atomic_exchange`; `sched_yield`; halt on all-idle with end
  coordination; `normalizer` does `pthread_create/join` **per normalization** (with a
  thread-caching TODO). **Do NOT claim no-barriers/no-sync/persistent threads.**
  Paper §8.1: steal from the other end ("old redexes… more likely to produce long
  independent workloads"); "full CPU occupancy in all cases tested" (author claim).
- Mitos contrast: 15,202 tiny commits / 1,523 join waves / 29,401 coordinator
  preparations is the anti-pattern of this design — but Mitos already tried a queued
  eligibility index (7.42% warm-drive, proof-incomplete), so the takeaway is NOT "add a
  queue." It is worker-owned LOCAL PROGRESS (discovery + practical work claimed and
  executed worker-side under the DR-03 disjoint-footprint/generation protocol), with
  core-claim and effect-ordering obligations unchanged.

### 3.5 CUDA: phased kernels, shared scratch, LEAK, `!` annotations — and host sync

- Geometry `src/hvm.cu#L1-L180`: TPB=128, BPG=128 (16,384 threads), local `LNet`
  0x2000, global double A/B rbag buffers, SEED/GROW/WORK modes. Alloc `L760-L1000`
  (`atomicExch`, zero-slot scans). Evaluator `L1550-L1758` (one thread per TM, shared
  `LNet` + `__syncthreads`, 512-tick WORK). Host loop `L1770-L1835`: alternate
  `evaluator<<<BPG,TPB,sizeof(LNet)>>>` with `inbetween<<<1,1>>>` until rlen/itrs = 0,
  then host copies counters. **NOT host-free**: host launches + counter copies; most
  cuda-sync calls commented out. Cross-block sync = repeated launches/global memory.
- Paper §8.1–8.2: (1) block-wise warp-sync sharing + global transpose hit 74k MIPS on
  tree-map but warp-diverged on irregular recursion → **`!` annotation on
  branching-recursive functions, share only those** → bitonic 1,300 → 12,000 MIPS (9×,
  author-claimed); (2) 96 KB shared-memory local buffers (8,192 nodes+vars; 64/thread)
  + **LEAK** for local→global escape (`^A ~ (b1 b2)` → global view with two
  future-variables) → 13k → 54k MIPS (author-claimed).
- **Budget non-transferability: the 96 KB shared-memory budget does NOT fit Mitos's
  current Arc 32 KB shared budget — no blanket port.** Any shared-scratch design must
  be re-budgeted to actual device limits with proof.
- GUIDE (Feb-2025 `0ac443c` era): depth-18 sort, 4 GB cap, memory-hungry, manual TPC
  tuning 22k → 40k MIPS — layout/tuning-sensitive, not automatic.

### 3.6 Reclamation — corrected: no tracing GC, but real local reclamation

- HVM2 has **no tracing GC and no free-list** (`node_alloc*`, `L663-L754`: circular
  cursor scans for zero slots; `FIXME` + `OOM` print). Reclamation is
  interaction-driven: `node_take`/`vars_take` exchange cells to zero on consume
  (`L663-L690`); ERAS/VOID clear out-of-scope subnets in parallel (paper §9: "fully
  linear… no global GC pass"). Linearity + eager erasure reuses cells; exhaustion is
  explicit OOM — a bounded-resource protocol with failure, not a drop-in allocator
  (relevant to INV-RESOURCE; HVM4 by contrast is `mmap` monotonic `heap_alloc` +
  process-end `runtime_free` only — separate allocation policy, verified include/CLI
  analysis below).

## 4. HVM4/HVM3/IC deltas; HVM4 thread-support RESOLVED

- IC core (model README + HVM4 theory, read in full): DUP (one value, two locations) +
  SUP (two values, one location); APP-LAM, DUP-SUP, APP-SUP, DUP-LAM; labels decide
  same-label annihilate vs different-label commute (`&A/&B` worked examples).
- HVM4 memory doc (read in full): one 64-bit word `TAG(8)|EXT(24)|VAL(32)`, SUB flag,
  SUB-cell binder resolution, linked-vs-quoted (collapse to de Bruijn), ALO static↔heap
  bridge with lazy one-layer expansion.
- **HVM4 thread support — resolved by call-graph, not README omission:** `src/hvm.c`
  includes are only stdio/stdlib/stdint/string/ctype/time/assert/sys/mman
  (`L9-L16`) — no pthread, no atomics, no CUDA; a full-file grep for
  pthread/atomic/spawn/parallel/workers found only `term_clone` matches (unrelated
  label-clone helper). CLI (`parse_opts`/`main`) accepts only
  `-h/-v/-s/-S/-D/-d/-C/--collapse` — **no `-T` exists at this pin**. Bench `-S -T<N>`
  support therefore proves nothing about HVM4. HVM4 at this pin is a sequential
  observational tool (WNF explicit-stack normalizer, CNF SUP-lifter, `-C`
  priority/INC-credit collapse printer), not a parallel backend. HVM2's single-DUP
  restriction must NOT be imputed to HVM4's multi-label system — pin limits by
  generation.
- HVM3: floating-DUP/SUB-cell idea, older field split, Haskell + C Runtime, `-c`
  compiled mode; INTERS.md WIP. HVM3→HVM4: 64-bit word, static/quoted/ALO, dynamic
  labels (DSU/DDU), collapse scheduler.

## 5. Bend: ordinary source → parallel nets (pinned compiler source at `8144536…`)

- Pipeline `src/lib.rs#L40-L117` (`compile_book` → desugar `desugar_bend/desugar_fold`/
  linearization/sharing-dup → `book_to_hvm` + opt passes incl. recursive priority).
  `src/fun/term_to_net.rs#L20-L64` (net + redex bag, `encode_term`), `#L128-L148`
  (lambda/application → Con + port connects), `#L176-L188` (Fan → Dup/Tup),
  `#L255-L291` (`link`/`new_ctr`). `src/net/mod.rs#L1-L85` (Rot/Era/Ctr/Tup/Dup/Ref/
  Num/Opr/Swi), `src/hvm/mod.rs#L1-L34`, `src/main.rs#L20-L75, #L260-L315`
  (RunRs/RunC/RunCu/GenC/GenCu). Mechanism: independent recursive calls become separate
  coexisting redexes; the backend, not annotations, decides parallelism.
- **`add_recursive_priority` exact semantics (read full file this session,
  `src/hvm/add_recursive_priority.rs`):** builds def dependency graph, finds recursive
  cycles, and — **if the count of matching recursive-REF redexes is > 1 — flags ALL of
  them** (`*pri = true`, iterating `rev()`). The stale `// …add a priority to one of
  those redexes` comment is wrong about "one". **Compiler hint, not a user parallel
  requirement**: no source annotation needed; it only aligns already-recursive work for
  GPU sharing (warp-equivalence), it does not discover parallelism.
- Examples: midpoint `Sum`, `examples/parallel_sum.bend#L1-L35` (depth-16 fork tree +
  fold), `examples/bitonic_sort.bend#L1-L60`, GUIDE `bend/fork` generator; FEATURES
  affine/linear vars + compiler-inserted sharing. "Fusion" (`writing-fusing-functions.md`)
  = source-level sharing discipline (lift shared binders, sink duplicating binders,
  avoid unused duplication — which could hang eager HVM2), not a backend loop-fusion IR.
  Other passes: `float_combinators` (closed combinators, size heuristics,
  `MAX_NET_SIZE_CUDA`, skips `main`), `inline_hvm_book` (nullary nets only, cycle
  checks), `check_net_sizes` (4095 C / 64 CUDA nodes per def), `expand_main`,
  serialization/subprocess host execution (no host spread enumeration found).
- Timing claims all author-claimed/unreproduced: README bitonic run-rs 12.15 s (M3 Max,
  sequential interpreter) / run-c 0.96 s (parallel compiled) / run-cu 0.21 s (RTX 4090)
  — **confounded across interpreter/compiled AND hardware; cannot isolate CPU worker
  scaling**. GUIDE fork-tree 147 s @65 MIPS / 8.49 s @1137 / gen-c 5.81 s @1661.91 /
  CUDA 0.82 s @11803.24; GUIDE bitonic 12.33 s / 0.96 s / 0.24 s ("mutable arrays
  preferable for sorting" admitted). Only same-binary/same-hardware `-T` sweeps
  (bench.ts supports) could isolate scaling; none reproduced here.

## 6. Limitations / negative evidence (author + external, status-labeled)

Inspected WIP draft + READMEs/GUIDE (author claims, not peer review); issues
(external reporters, README-cited):

1. Single DUP → unsound higher-order clone (HVM2-only): Church `2^2` not soundly
   reducible; invariant "a higher-order lambda that clones its variable can not be
   cloned"; fixes (more duplicators/EAL, Lamping bookkeeping ~10×) deferred.
2. Ultra-eager only (vs lazy HVM1): whole structures allocated, infinite structures
   hang; recursion split across REF defs so dead branches erase; full laziness (uplinks
   + reachability scheduler) reserved future — Mitos's demand/reachability-erasure gate
   is the analog control that any expose-more-redexes change must respect.
3. Single-core ~5× slower than GHC, up to 100× loops/mutable arrays; λ-encoded ADTs
   2–5× memory; no vectors/strings/textures; tail-call optimization "soon". HVM1 FAQ:
   50%-faster-to-3×-slower, worse with ST/arrays/inlining/loops; "NOT claiming faster
   today."
4. 32-bit addressing (~500M nodes/4 GB vs 256 GB GPUs), 24-bit numerals; 128-bit needs
   nonexistent 128-bit GPU atomics.
5. Issue #60 (external 2022, README-cited, Victor engaged):
   `https://github.com/HigherOrderCO/HVM2/issues/60` — shared lazy list expected linear,
   measured quadratic: n=8000 → 5.039 s/1.6 GB vs GHC 15 ms/5 MB; n=16000 → 31.018 s/
   5.9 GB vs 20 ms/5.6 MB. Standing sharing-pathology counterexample.
6. Issue #167 (external, unanswered): `…/issues/167` — automatic deforestation/fusion;
   **no evidence HVM fuses automatically**.
7. HVM1 README: Bubble Sort no-scaling (inherently sequential); Radix 8-thread 2.5× GHC
   but single-thread inferior; full-λ needs bookkeeping (~10×); unsupported terms
   deterministic-under-IC but differ from LC; work-stealing + dup-lock/atomics;
   prototype, bugs expected.
8. Bend: lower single-core, WSL2, NVIDIA-only (issue #341 open, AMD translation-layer
   unsatisfactory — no Vulkan/OpenCL/Metal backend found), immature codegen.
9. IC non-equivalence (§2/§4); HVM4 pre-launch; HVM3 WIP; bench harness-only.

## 7. Mechanism → Mitos mapping (predictive, not promised speedups)

No Mitos speedup is claimed — every item is a falsifiable prediction with the
obligation that would prove or kill it. Default: no further instrumentation unless new
information is needed (frontier/probe costs already dominate lane commits).

**M1. Worker-owned local progress incl. discovery + practical work (highest leverage
on the 112 ms frontier + 68 ms probes).** HVM2's transferable lesson is not the queue
(Mitos tried one: +7.42%, proof-incomplete) but *stewardship*: the thread holding a
redex owns its footprint's discovery, classification, and practical execution, with the
coordinator doing quiescence-epochs only. Prediction: moving one practical-rule family
plus its discovery scan worker-side under DR-03 disjoint-footprint/generation claims
reduces preparations/waves at equal step counts; if preparations don't fall, the
bottleneck is work exposure (M4), not ownership. Obligations: claim-validate-publish,
pair-locking insufficiency (DR-03), effect/error ordering, no retained unstable
pointers.
**M2. Expose coexisting independent redexes (Bend mechanism).** Midpoint-Sum/bitonic
parallelize because lowering leaves independent calls as simultaneous redexes.
Fixture-scoped observations (do NOT conflate): the GPU 6,631-step closure fixture
showed peak claimed width 2 with lane-0 practical work; the separate CPU 73,996-step
64×depth-16 witness showed waves up to 64 wide (37 waves ≥ 32). Neither fixture's
observed eligible/claimed width equals intrinsic available parallelism — the
scheduler's eligibility/preparation may serialize available work. Hypothesis (needs
graph proof, not stated as fact): audit whether demand/continuation discipline or
coordinator preparation serializes the depth-16 traversal. Prediction: any change
raising simultaneously-runnable practical redexes ≥ workers at equal semantics
precedes any worker-count win. Gate: leftmost-outermost/
demand order (§6.2 analog) — never commute sharing structures early to fake width.

**M3. Interaction-driven local erasure/reuse (no new claim).** ERAS/VOID fire as ordinary
parallel work with cells zeroed on take and exhaustion explicit; Mitos keeps its bounded
quotas and proof obligations. Prediction: firing already-correct erasure worker-side
shifts coordinator mass only where the resource proof already allows — no new reclamation
guarantee is asserted here.
**M4. Callee-graph materialization (CALL done right).** Finite callee Fan-template
instantiation already exists in Mitos — this is the existing mechanism, not a new
feature. The open question is only whether a more efficient implementation (instantiate
trusted callee templates with captured sharing/origins/effects preserved, instead of
incremental per-lane duplication of shared structure) reduces duplicated-vs-shared work
on the sharing witness; no fewer-rewrites outcome is guaranteed. Boundary: never
whole-program/whole-net per-spread-alternative clones, never host enumeration. The
"safe template" predicate (cf. HVM2 `safe` REF: no DUPs → copy port) must be
re-derived under polarity/levels/origins/affinity — open question, not a patch.

**M5. GPU: phased multi-block + re-budgeted scratch + branch-priority sharing (design
spike on paper only).** Source establishes one 32-lane workgroup with lane-0 practical
work plus 1.715 s host wait; that profile does NOT by itself diagnose warp divergence,
global-allocation, or sync cost as the bottleneck. HVM2's documented failure modes
(global sync cost, warp divergence, per-interaction global allocation) make phased
dispatch/scratch/priority CANDIDATE mechanisms, not a diagnosis.
`!`-style priority (ALL matching recursive redexes when >1 exist — compiler hint) is
the warp-equivalence mechanism; LEAK is the local/global visibility mechanism; both
need ownership/memory-model proofs Mitos doesn't have (`coherent` removal was reverted
unproved). Constraint: 96 KB HVM2 budget ≠ 32 KB Arc budget. No further single-WG
tuning is predicted to pass DR-08 end-to-end.

**Known non-transferables / uncertainties:** relaxed-atomics exchange-take can't carry
ordered effects/errors, branch correlation (shared `[2,4]` vs Cartesian), affine/native
lifetimes, generations; 24-bit numerals ≠ I64/String/array semantics; HVM labels ≠
Delta levels/deltas (equality = level+arity+ordered deltas); same-binary/same-hardware
one-worker controls mandatory; every MIPS/seconds figure unreproduced across
incomparable hardware/paths.

## 8. Annotated primary bibliography (fetch-verified)

Paper/draft: HVM2 Typst source at `c68effb…` (inspected WIP draft; Benchmarks TODO).
Theory: HVM4 `docs/theory/interaction_calculus.md`, `docs/hvm/memory.md`,
`docs/hvm/core.md`, `docs/hvm/interactions/{app_lam,app_sup,dup_lam,dup_sup}.md`
(all `6defdfc…`, read in full). Specs: HVM3 `IC.md`/`HVM.md` (`fba2e9c…`),
`INTERS.md` WIP/404. Model: IC README `6a2ff10…` (scout) + `e9f0185…:1-60` (this
session). Code: HVM2 `src/hvm.c`/`hvm.cu`/`hvm.rs`/`hvm.h`/`hvm.cuh`/`run.c`/`run.cu`
(`6542760…`, line refs §3); HVM4 `src/hvm.c` (`6defdfc…`: tags L23–70, `heap_alloc`
L317, WNF/CNF/collapse, CLI L6311+); Bend `src/lib.rs`, `src/fun/term_to_net.rs`,
`src/hvm/{mod,add_recursive_priority}.rs` (full file read), `src/net/mod.rs`,
`src/main.rs`, `examples/{parallel_sum,bitonic_sort}.bend` (`8144536…`); bench
`bench.ts` (`56a8e16…`). Writings: HVM1/HVM2/Bend/HVM3/HVM4 READMEs, Bend
GUIDE/FEATURES, VictorTaelin gists `659e047c…`/`d565bee7…` (demos, no metadata).
Issues: HVM2 `#60` (quadratic), `#167` (fusion, unanswered), Bend `#341` (AMD/Vulkan).
Full scout transcripts: `history://taelin-implementation-research.{HVM2DeepSource,
HVM34Source,BendBenchSource,TaelinWritings}` (+ IRC summaries in-session).

## 9. Status of review corrections

- Inspected-commits (not HEADs) labeling, IC current-vs-snapshot diff, HVM1 reported-date
  qualification, WIP-draft peer-review wording: done (§1).
- CALL/no-clone overrestriction removed; callee materialization vs spread-clone
  boundary drawn: done (§3.3).
- HVM2 barriers + per-normalization pthread create/join (no "sync-free" claim): done (§3.4).
- `add_recursive_priority` exact ALL-if->1 + stale-comment note + compiler-hint status: done (§5).
- 96 KB vs 32 KB Arc budget non-port: done (§3.5).
- Eligibility-index prior art acked; worker-local-progress goal; proof obligations kept: done (header, §3.4, §7-M1).
- HVM4 no-`-T`/no-threads call-graph resolution: done (§4).
- No-GC vs local-reclaim distinction; HVM4 monotonic policy separated: done (§3.6).
- Predictive (not promissory) implications; no default instrumentation: done (§7).
- Frontier/probe-first framing (112 ms + 68 ms vs 1 ms commits): done (header, §7-M1).
