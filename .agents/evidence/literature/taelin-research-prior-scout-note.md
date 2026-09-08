# Taelin / HigherOrderCO primary-source research — HVM lineage, Interaction Calculus, Bend, scheduling, GPU, benchmarks

Read-only research. No build, profile, runtime edit, benchmark, or GPU execution was performed. Purpose: identify transferable mechanisms for Mitos Delta under its sharing/polarity/levels/origins/effects/affinity/bounded-resource contracts, without cloning whole programs, host-enumerating spread, or opaque CPU fallback.

Mitos context at time of writing: CPU claimed waves average ~10 tiny commits with coordinator practical preparation; GPU uses one 32-lane workgroup with lane-0 practical work; K8 host wait ≈1.715 s and session ≈0.727 s versus fastest CPU ≈0.025 s; no GPU elapsed time has been inferred.

## 1. What was actually read

Primary sources only. Raw GitHub content was read directly unless noted.

- HVM4 `README.md`, `AGENTS.md`, `docs/theory/interaction_calculus.md`, `docs/hvm/memory.md`
  - `https://github.com/HigherOrderCO/HVM4/blob/main/README.md`
  - `https://github.com/HigherOrderCO/HVM4/blob/main/AGENTS.md`
  - `https://github.com/HigherOrderCO/HVM4/blob/main/docs/theory/interaction_calculus.md`
  - `https://github.com/HigherOrderCO/HVM4/blob/main/docs/hvm/memory.md`
- HVM4 `src/hvm.c` WNF rule region (APP/SUP/DUP implementations)
  - `https://raw.githubusercontent.com/HigherOrderCO/HVM4/main/src/hvm.c` (`:3700-3950`)
- Original Interaction Calculus README
  - `https://github.com/VictorTaelin/Interaction-Calculus/blob/master/README.md` (`:1-319`)
- HVM3 `IC.md`, `HVM.md`
  - `https://github.com/HigherOrderCO/HVM3/blob/main/IC.md` (`:1-305`)
  - `https://github.com/HigherOrderCO/HVM3/blob/main/HVM.md` (`:1-331`)
- HVM3 `INTERS.md` could not be read: HTTP 404 at both `Inters.md` and `INTERS.md` spellings during this session.
- HVM1 README
  - `https://github.com/HigherOrderCO/HVM/blob/master/README.md` (`:1-300`, `:500-546`)
- HVM2 README
  - `https://github.com/HigherOrderCO/HVM2/blob/main/README.md`
- HVM2 paper source
  - `https://github.com/HigherOrderCO/HVM2/blob/main/paper/HVM2.typst` (`:1-300`, `:300-650`, `:650-950`, `:950-1090`)
  - Binary PDF was not readable through the available reader; Typst source was used instead.
- HVM2 CUDA runtime
  - `https://github.com/HigherOrderCO/HVM2/blob/main/src/hvm.cu` (`:1-300`, `:300-520`)
- HVM2 benchmark workflow
  - `https://github.com/HigherOrderCO/HVM2/blob/main/.github/workflows/bench.yml`
- Bend current README and older GUIDE
  - `https://github.com/HigherOrderCO/Bend/blob/main/README.md`
  - `https://github.com/HigherOrderCO/Bend/blob/main/GUIDE.md` (partial)
  - `https://github.com/HigherOrderCO/Bend/blob/0ac443cd2f7df0b970d3bd98ea1b1d5aaf1347c1/GUIDE.md` (`:500-835`)
- Bend pinned compiler sources at `814453670d0e0d6777c1313c972764dba0491b7f`
  - `src/lib.rs:1-180`
  - `src/fun/term_to_net.rs:1-160`
  - `src/fun/transform/float_combinators.rs:1-140`
  - `src/hvm/add_recursive_priority.rs` (full, short file)
  - `src/hvm/check_net_size.rs` (full, short file)
  - `docs/compilation-and-readback.md` (full)
  - `docs/writing-fusing-functions.md` (full)
- Bend cross-backend issue
  - `https://github.com/HigherOrderCO/Bend/issues/341` (open; AMD user requests OpenCL/Vulkan/Metal; CUDA translation layer performance unsatisfactory)

Web search was used only for discovery/orientation; substantive claims below come from the primary reads above. Scout subagents supplied additional pinned commit identifiers and file/line pointers, but quoted mechanism evidence below is limited to what this session directly read.

## 2. Inspected commits (not verified HEADs)

Fetching content at a SHA proves existence at that commit, not latest. The table below
lists *inspected* commits only. Dates for HVM3/HVM4 are the inspected last-commit dates,
not first-release dates. The HVM1 date (2024-02-07) is assignment-provided; primary
commit link
`https://github.com/HigherOrderCO/HVM1/commit/7365a56cca56a5853c979755891cb86aa343c42d`
was not separately fetched — cite as reported date until verified.

| Generation | Repository | Inspected commit | Date basis | Status |
| --- | --- | --- | --- | --- |
| Minimal IC (older snapshot) | `VictorTaelin/Interaction-Calculus` | `6a2ff10791ad35f3c111b12c3aa7a390b0971770` | metadata Mar 2025, scout-inspected | Superseded snapshot, see next row |
| Minimal IC (current, verified this session) | `VictorTaelin/Interaction-Calculus` | `e9f0185682ba8b41205691efd4f58491dc405a53` | Nov 2025, raw README `:1-60` read | Active reference; diff notes below |
| ICVM | `HigherOrderCO-archive/ICVM` | `dbd89e59c0c6da35d216593256a0f8a11133e3f4` | 2023-05-19, scout-inspected | Archived |
| HVM1 | `HigherOrderCO/HVM` (note: `HVM`, not `HVM1`) | `7365a56cca56a5853c979755891cb86aa343c42d` | 2024-02-07, reported date, scout-inspected master | Prototype |
| HVM2 | `HigherOrderCO/HVM2` | `654276018084b8f44a22b562dd68ab18583bfb5b`; paper source `c68effbc0a4d5f74b4c833c59197b65381b13349` | Aug 2024 history; paper commit scout-pinned | C/CUDA backend generation |
| HVM3 | `HigherOrderCO/HVM3` | `fba2e9c82faf6e2f019c9ecea94c32f19a8b7820` | 2026-01-29 inspected last commit, scout-inspected | Haskell+C, WIP |
| HVM4 | `HigherOrderCO/HVM4` | `6defdfc7dae2a3cca5dd6e74ed0612385b5646a8` | 2026-05-30 inspected last commit, scout-inspected main | C rewrite, pre-launch: README says “NOTE: you're here before launch. Use at your own risk.” |
| Bend | `HigherOrderCO/Bend` | `814453670d0e0d6777c1313c972764dba0491b7f` | 2026-07-07 commit page, scout-pinned | Active language frontend |

Current-vs-older IC README differences (both read this session): the current revision
keeps affine+global vars and first-class SUP/DUP, adds `ERA: "*"` to the term grammar,
points the HVM link at `HigherOrderCO/HVM3` (older snapshot pointed elsewhere), and
announces a plain-C reference implementation plus a single-file Haskell learning
implementation (`make clean && make`, `./bin/ic run examples/test_0.ic`). No semantic
rule change was established from the `:1-60` window; the full current spec was not
re-read, so rule-level diffs remain unverified.

Peer-review status wording: the HVM2 paper is an *inspected WIP draft; no
peer-reviewed publication was identified* in this corpus. README/GUIDE/issues are
author or reporter claims, not peer review.

## 3. Core calculus: exact mechanisms

### 3.1 Grammar and four rules

The original IC README gives the grammar as lambda, application, superposition `{term term}#N`, duplication `dup #N {p q} = term; term`, and globally scoped variables. The four primitive rules are (`Interaction-Calculus/README.md`):

- `((λx f) a)` → `x <- a; f` (lambda application).
- `({u v}#i a)` → `dup #i x0 x1 = a; {(u x0) (v x1)}#i` (superposition application).
- `dup #i p q = λx f` → `p <- λx0 r; q <- λx1 s; x <- {x0 x1}#i; dup #i r s = f` (lambda duplication).
- `dup #i p q = {r s}#j` → equal labels substitute both branches; unequal labels duplicate each branch under `#i` and reassemble under `#j` (superposition duplication).

HVM3 `IC.md` repeats the same rules with pseudocode: `app_lam` inserts `sub[lam.nam] = app.arg`; `app_sup` creates fresh variables/applications plus a DUP; `dup_lam` clones the lambda shell and makes a SUP for the bound variable; `dup_sup` substitutes children on equal labels. HVM4 theory (`docs/theory/interaction_calculus.md`, “The Four Core Interactions”) states the same four-rule system and explicitly says every other HVM interaction is a practical extension for numbers/constructors/matching.

### 3.2 Labels: annihilation versus commutation

Equal `DUP`/`SUP` labels annihilate (direct projection). Different labels commute: the duplication is pushed through the superposition, duplicating each branch and reassembling correlated copies. HVM4 theory demonstrates both with `&A`/`&B` addition examples and states: “Labels let us control whether superpositions collapse together or stay independent.”

Mitos mapping: labels are duplication identities/scope markers. Mitos already has semantic IDs, occurrence/source order, origins, levels, and affinity. A transferable idea is to treat sharing expansion as labeled lazy duplication rather than eager cloning, with label equality deciding projection versus propagation. This does not by itself solve Mitos wave granularity; it changes how shared structure is expanded.

### 3.3 Affinity, global scope, O(1) substitution

HVM3 `IC.md` states variables are affine (at most one occurrence) and global (may occur anywhere, including outside the binder). Because names are globally unique, `x <- t` is implemented as one global-map write; the README claims this makes every rewrite rule O(1). The pseudocode WHNF loops on `Var`, `App`, and `Dup`.

Mitos mapping: Mitos cannot naively adopt global substitution because it has origins, levels, effects, affinity, bounded resources, and host/device ownership. The transferable part is narrower: keep substitution local and single-writer where possible, and avoid traversals for the common affine case. Any Mitos analogue must preserve polarity/level/origin checks rather than copying HVM's unchecked global map.

### 3.4 Lazy duplication, floating DUPs

HVM3 `HVM.md` states there is no explicit DUP AST/body: DUP nodes “float” on the heap and are accessed only through `DP0`/`DP1`. Its DUP-SUP pseudocode returns one substitution immediately and stores the other at the DUP location on equal labels; on unequal labels it allocates cloned children, two SUPs, and one returned/stored substitution. HVM4 theory shows list duplication proceeding layer by layer, with tail duplication triggering only when both copies are accessed. HVM4 `wnf_dup_lam` clones the lambda shell, superposes the bound variable, and recursively duplicates the body (`src/hvm.c`, `wnf_dup_lam`, `wnf_dup_sup`, `wnf_app_sup` region).

This is the strongest transferable mechanism: avoid whole-term cloning; expand sharing incrementally and only along demanded paths. Mitos relevance is direct because Mitos already distinguishes practical/shared structure from per-copy structure. But HVM's laziness is untyped with respect to Mitos effects/affinity: a Mitos version must decide which shared nodes may remain shared across device waves and which must be materialized per claim.

### 3.5 Optimality claim and explicit caveat

The IC README claims the calculus “matches perfectly Lamping's optimal reduction algorithm,” is fully linear/GC-free, inherently concurrent, and has a well-defined cost model. It simultaneously cautions that IC is **not equivalent** to lambda calculus: `λx (x x)` self-exponentiation is impossible in IC, while IC supports call/cc, O(1) queues, and fully linear HOAS unavailable in plain lambda calculus.

Therefore “optimal” must not be read as “faster on every Mitos workload.” It is an asymptotic sharing claim within a different model, and the inspected primary sources contain no optimality proof or controlled quantitative optimality comparison. HVM3's interaction table is explicitly a WIP/incomplete document. Flag every downstream use accordingly.

## 4. HVM2 architecture: compact nodes, atomic linking, task stealing

### 4.1 Agents and memory

HVM2 has seven agent/node types: `ERA`, `REF`, `NUM`, `CON`, `DUP`, `OPE`/`OPR`, `SWI`, plus `VAR` wires (`paper/HVM2.typst`, syntax section). Each binary node is two 32-bit ports in one 64-bit word; implicit main ports make this packing possible. `REF` is a global-definition extension for fast function application, laziness in a strict setup, and constant-space tail calls. `NUM`/`OPE`/`SWI` are performance extensions so numeric work need not be Church/Scott encoded.

The paper's interaction table has 64 active pairs with exactly one rule per pair (`LINK`, `CALL`, `VOID`, `ERAS`, `ANNI`, `COMM`, `OPER`, `SWIT`), preserving strong confluence: redex order does not change the reduction count. This is why HVM2 can evaluate redexes in any order without complexity blowup. Mitos does not inherit this property automatically because its practical leaves, effects, affinity, bounded quotas, and host/device boundaries add non-local constraints.

### 4.2 Link/call/void/erase semantics

- `LINK`: global substitution; the only non-local rule.
- `CALL`: expands a `REF` by copying its static net into memory; preferred over incremental `COMM` cloning for large networks.
- `VOID`/`ERAS`: granular parallel reclamation; consumed out-of-scope subnets are cleared. The paper's GC section says no global GC pass is required and memory should be left holding only the final result.
- Numeric `REF`/`NUM` erasure behaves as copy; `DUP-REF` copies the port rather than expanding when the definition is `safe` (no DUPs).

Mitos mapping: `CALL` is the closest analogue to expanding a trusted device template once per wave rather than incrementally duplicating shared structure per lane. Mitos already expands trusted shader/modules through bounded sessions; the transferable question is whether a Mitos “safe template” predicate can identify subgraphs safe to copy by port rather than expand by traversal.

### 4.3 CPU scheduling

The paper describes a simple task-stealing queue: each thread has a local redex bag; starving threads steal from the opposite end with a single 64-bit `atomic_exchange`. It reports full CPU occupancy in tested cases with minimal overhead and low impact on non-parallel programs. The runtime scout adds that HVM2 uses bounded partitioned pools, per-thread high/low redex bags, round-robin stealing, periodic global-idle checks, linear per-thread bump allocation, and pthread create/join per normalize with a thread-caching TODO.

Mitos contrast: this is an architecture gap for Mitos CPU waves, not merely a constant factor. Mitos waves average ~10 tiny commits with coordinator preparation; HVM2's design assumes abundant independent redexes plus cheap stealing. Copying the stealing primitive without increasing independent wave width would not address Mitos's granularity bottleneck.

### 4.4 GPU mapping and its limits

CUDA is the only implemented GPU target found. No OpenCL/Vulkan/Metal backend was found. Bend issue `#341` remains open and explicitly reports unsatisfactory CUDA-translation-layer performance on AMD hardware.

HVM2 CUDA (`src/hvm.cu`): 128 threads/block, 128 blocks, 16,384 threads total; per-thread 256-entry high/low redex bags; ~536M node/variable buffers; evaluator plus `inbetween<<<1,1>>>` host normalization loop; per-block shared memory with per-thread local net; SEED/GROW/WORK phases and spawn/steal behavior. Cross-block synchronization happens through repeated kernel launches/global memory, not one persistent global barrier.

Paper-reported peaks: 400 MIPS single-thread M3 Max; 5,200 MIPS 16-thread M3 Max; 74,000 MIPS RTX 4090 with 32,768 threads. The abstract presents these as near-ideal scaling “within a single device.” But the paper body calls itself work in progress, its Benchmarks section says “TODO: include some benchmarks,” and the 74,000 MIPS figure is qualified as a shader-like/tree-map peak. The paper separately warns that more involved communication performs worse.

Two GPU mechanisms matter for Mitos:

1. Block-local shared-memory execution with 64 nodes/vars per thread at 128 threads/block, plus a GPU-only `LEAK` sub-interaction that publishes a global view of a local node without interrupting local reduction. The paper reports ~13,000→54,000 MIPS on a stress test from this change alone.
2. Recursive-call priority annotation: redexes for branching recursive calls are flagged (`!`) so GPU threads share “equivalent” redexes and avoid warp divergence. On functional bitonic sort this reportedly raised throughput from ~1,300 to ~12,000 MIPS (9x).

Both are narrowly scoped. The priority mark is not general parallelism discovery; it only aligns already-recursive work. `LEAK` solves local/global visibility for HVM's substitution graph, not Mitos device/host authority, effects, or bounded buffers. Mitos's current GPU shape is one workgroup and lane-0 practical work; these mechanisms do not by themselves create multi-workgroup correctness or practical-leaf parallelism.

## 5. Bend compiler: what fusion really is

At pinned Bend `814453670…`, compilation is `desugar_book` → `book_to_hvm` → eta/cycle/inline/prune/size-check/recursive-priority (`src/lib.rs`, `compile_book`, `desugar_book`). Term-to-net lowering maps lambda and application to `CON` nodes with different port roles/polarities; duplication and superposition both become `DUP` nodes distinguished by context/polarity; pairs/elimination, erasure, numbers, switches, operators, and top-level refs have explicit node mappings (`docs/compilation-and-readback.md`; `src/fun/term_to_net.rs`).

“Fusion” in Bend docs is not a backend loop-fusion IR. `writing-fusing-functions.md` teaches lifting shared lambdas and pushing duplicating lambdas down so self-composition does not grow terms. Example: rewriting `not` from `λboolean (boolean false true)` to `λboolean λt λf (boolean f t)` prevents `(not (not x))` from growing. It also warns that unused duplicated values are suboptimal and, as of the cited commit, could hang eager HVM2 on recursive definitions.

Other relevant passes:

- `desugar_bend`/`desugar_fold` extract generated recursive `__bend`/`__fold` functions with captured free variables.
- `float_combinators` extracts closed combinators using safety/size heuristics (`MAX_NET_SIZE_CUDA` downstream), skipping `main` to avoid unexpected laziness.
- `inline_hvm_book` inlines only nullary nets (`rbag` empty and root childless), with cycle detection.
- `check_net_sizes` enforces 4095 nodes for C and only 64 nodes for CUDA per definition.
- `add_recursive_priority` marks binary recursive-cycle redexes for GPU distribution.
- `expand_main` ensures `main` contains computation rather than only lazy refs/data.
- Host execution is serialization/subprocess launch/stdout parsing; no host enumeration of spread alternatives was found.

Mitos mapping: the actionable analogue is source-level sharing discipline—lift shareable binders, sink duplicating binders, avoid unused duplication, float closed combinators under size bounds—rather than a new backend optimizer. But Bend's fusion guidance assumes HVM's DUP/SUP semantics; Mitos must re-derive it under polarity/levels/origins/effects/affinity.

## 6. Benchmarks and negative evidence

Do not cite HVM/Bend headline numbers as independently validated results.

- Bend current README bitonic sorter: `run-rs` M3 Max 12.15 s; `run-c` M3 Max 0.96 s; `run-cu` RTX 4090 0.21 s. No warmup, repetition count, compiler flags, input-size statement, or timing protocol in the benchmark table. Cross-hardware and cross-interpreter comparison.
- Older Bend GUIDE concrete bitonic program: 12.33 s / 102 MIPS one thread; 0.96 s / 1315 MIPS 16 threads; 0.24 s / 5334 MIPS RTX 4090 16k threads; “51x speedup.” Baseline is Bend's own interpreters, not GCC/GHC, native CUDA mutable-array sort, or equal hardware.
- GUIDE explicitly says the immutable-tree sorter is “very memory-hungry,” “not a great way to sort lists,” and Bend has a 4GB/32-bit memory limit after which performance degrades considerably.
- Shader demo: 65,536 pixels fill an RTX 4090; low-allocation shader fits shared memory; 22,000 MIPS stock and 40,000+ MIPS after manually doubling TPC/threads-per-block. Hand-tuned low-allocation demo, not general proof.
- HVM2 paper abstract peaks are not accompanied by a reproducible benchmark table/protocol in the read source. PR benchmark workflow uses a self-hosted CUDA runner and 20-second timeout with no documented warmup/repetition count.
- HVM1 README negative evidence: single-thread HVM is 50% faster to 3x slower, worse with ST/mutable arrays/inlining/loops; bubble sort is inherently sequential; bitonic's higher raw cost can erase gains. HVM2 README: CUDA has higher peak but is less stable; production rule of thumb is `gen-c`.
- HVM2 paper architectural limits: ~500M nodes/~4GB from 29-bit addressing, cannot use up-to-256GB modern GPU memory; only 24-bit machine ints/floats; 128-bit extension deferred for lack of 128-bit GPU atomics; lambda-encoded ADTs carry 2–5x memory overhead; single-thread HVM2 can be ~5x slower than GHC and up to ~100x on loops/mutable arrays.
- HVM3/HVM4 runtimes inspected by the scout are sequential monotonic/\mmap heaps with no parallel scheduler or reclamation pass; HVM2 scaling must not be projected onto them.

## 7. Architecture gap versus constant factor

Architecture gaps for Mitos:

- Independent-work exposure: HVM parallelizes only work the program already exposes; Bend docs distinguish parallelizable `H(f(x), g(y))` from sequential `f(g(x))`. Mitos's ordinary closure workload has limited practical/parallel width (311 parallel of 6631 steps, peak claims 2), so scheduler tuning alone cannot manufacture HVM-style scaling.
- Sharing model: HVM uses labeled lazy duplication with global/affine substitution; Mitos uses origins/levels/polarity/effects/affinity/bounded quotas plus device/host authority. These are not drop-in substitutes.
- GPU execution model: HVM2 uses thousands of threads, block-local shared memory, repeated kernel turns, and recursive-priority alignment. Mitos uses one workgroup and lane-0 practical execution. Closing that gap needs a new correctness/memory-model proof, not merely larger launches.
- Resource model: HVM2's 32-bit/4GB limits, 24-bit numerics, constructor overhead, and GC-free-via-linearity claims do not satisfy Mitos bounded-resource contracts without separate proof.

Plausible constant-factor areas (still requiring proof under Mitos contracts):

- Closed-combinator floating under size bounds.
- Nullary REF inlining with cycle checks.
- Avoiding unused duplication by pushing duplicating binders down.
- Template/call-style expansion for “safe” subgraphs rather than incremental per-lane duplication.
- Larger claimed-wave batching if semantic independence can actually be established.

## 8. Claims not independently validated

- IC/HVM “optimal,” “never duplicates work,” GC-free, and cost-model claims.
- HVM2 400 / 5,200 / 74,000 MIPS peaks and “near-ideal” scaling language.
- Bend 12x/51x/181x speedups across different interpreters/hardware without full methodology.
- Shared-memory and recursive-priority MIPS deltas as general improvements rather than workload-specific effects.
- Any projection of HVM2 parallelism onto HVM3/HVM4 or onto Mitos without re-proof.

## 9. Unresolved questions

1. What exact commit/date should be cited for each HVM generation in durable provenance? Scout pins need direct verification.
2. Can Mitos define a “safe template” predicate analogous to HVM2 `safe` REF/DUP-REF under polarity/levels/origins/effects/affinity?
3. Which shared Mitos structures may remain shared across device waves versus materialized per claim?
4. What is the smallest Mitos workload with enough independent practical width to test sharing/scheduling changes without changing semantics?
5. Does Mitos need an analogue of recursive-priority marking, or does its frontier already expose equivalent redex classes?
6. What bounded-resource proof would allow block-local/shared-memory-style device execution without violating Mitos authority/teardown rules?
7. What would a reproducible Mitos benchmark methodology require before any HVM-style MIPS/speedup language is used?
8. Is there any primary-source Vulkan HVM backend? None was found; CUDA/NVIDIA-only remains the documented GPU target.

## 10. Bottom line for the director

The answer is partly in Taelin's work, but not as a ready-made speedup. Transferable mechanisms are labeled lazy duplication, template/call expansion for safe subgraphs, closed-combinator floating under size bounds, unused-duplication elimination, recursive-work alignment, and block-local execution with explicit leak handling. All require re-proof under Mitos contracts. The headline MIPS/speedup figures are demo/headline evidence with incomplete methodology and explicit memory/architecture limits, plus direct negative evidence on sequential workloads, single-core performance, stability, hardware support, and memory footprint. No HVM claim by itself resolves Mitos's tiny-wave CPU bottleneck or wait-dominant GPU profile.
