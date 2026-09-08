# Literature synthesis: a research-backed direction for Mitos CPU/GPU scaling
Scope: CPU/GPU scaling literature only; language, persistence, and packaging tracks are out of scope for this note.

Research-only synthesis of the two companion notes (no code, build, profile,
benchmark, report, roadmap, or version-control operation):
- `.agents/evidence/literature/taelin-research.md` (HVM lineage / IC / Bend /
  schedulers / GPU / benchmarks; sole owner `taelin-implementation-research`)
- `.agents/evidence/literature/academic-research.md` (formal foundations, cost
  models, CPU/GPU machines, suitability strategy)

## 1. Core conclusion

Mitos's bounded route agreement is real — serial, CPU, JIT, AOT, and Vulkan routes
agree on values, errors, effects, and resource lifecycles — but narrow in scope. Its scaling failure is
not a missing queue or a slow splice — it parallelizes narrow ~1.3 ms commit spans
(15,202 tiny worker jobs fitting in ~1.3 ms lane-0 elapsed) while ~112 ms frontier
work + ~68 ms preparation/leaf probes run coordinator-side (241.6 ms coordinator
total; N2−N1 delta 23.3 ms, of which publish/join+reclaim is 13.5 ms / 57.7%).
Instrumentation is coarse, so **no Amdahl-quantified speedup claim is made here**;
the direction the evidence supports is persistent admissible-work bookkeeping plus
worker-owned bounded local progress (discovery + practical work + allocation +
publication), then GPU multi-block with explicit quiescence — never more blind
wake/batching experiments.

## 2. CPU: what the two literatures jointly say

- **HVM2 (implementation): local ownership + bags + atomic boundary linking.**
  Pinned C runtime (`6542760…`, `src/hvm.c#L588-L630`, `#L793-L849`, `#L1126-L1175`):
  per-thread local high-priority bag plus a partition of the global bag, steal from
  the other end via `atomic_exchange`, the atomic substitution-map exchange as the
  linking primitive alongside other counter atomics and barriers (not the program's
  sole synchronization primitive), barriers plus `pthread_create/join` per normalization (not
  sync-free). Mitos contrast: per-small-wave global joins with coordinator-owned
  preparation is the anti-pattern — but Mitos already *experimented* with a queued
  eligibility index (7.42% warm-drive, NOT adopted: mutation-notification and
  claim-scratch-lifetime proof missing), so "add a queue" is not an untried fix.
  Goal: workers own safe local progress under DR-03 disjoint-footprint/generation
  claims; core-claim and effect-ordering obligations stay.
- **Hassan–Mackie–Sato 2015, §§4–5 (formal machine): directional/indirection
  representation.** Ordered equations with Var1/2 and Indirection1/2 rules plus the
  LL0 abstract machine localize boundary updates, trading indirection operations for
  bidirectional neighbour rewiring. That trade is not universally better — the paper's
  own Church-benchmark rows can run slower — but it is the representation-level lever
  worth testing. Mackie–Sato 2016 adds ∗L/∗R in-place reuse plans with Match()
  scoring: per-rule cell/pointer reuse computed once, executed worker-side in bounded footprints.
- **Salikhmetov 2017 draft (needed reduction): notification + delegation counted
  honestly.** Needed-entity queues with parent-link delegation; the read-back example
  counts 5 interactions + 4 indirections + 5 delegations *separately* — i.e. the
  draft explicitly prices administrative work rather than claiming O(1) semantic
  λ-steps. Template for Mitos: workers drain local needed-queues with delegation,
  metered like Mitos already meters probes.
- **Accattoli–Dal Lago 2016 / Accattoli–Sacerdoti Coen 2015 (cost models):**
  leftmost-outermost β-count is reasonable (via useful sharing); parallel-β-count is
  NOT reasonable; explicit substitutions alone do not cure size/length explosion.
  Never use fewer β-steps or rewrites/sec as speedup proof (DR-08 already forbids
  it). Mitos probes are readiness/type/effect checks, NOT literally Accattoli
  usefulness tests — the usefulness mapping is an analogy requiring proof, so batch
  and price probes without claiming they implement the formal test.
- **Existing Mitos assets are the starting point, not an alternative evaluator:**
  finite callee Fan-template instantiation, handwritten practical rules, and optional
  MIR specialization stay. No general compiled-rewrite-recipe IR is claimed to exist.
  The open question is only a more efficient implementation of the same mechanisms
  (e.g. a re-derived "safe template" predicate under
  polarity/levels/origins/affinity), with no fewer-rewrites guarantee asserted.

## 3. GPU: candidates, budgets, and portability bars

- **HVM2 CUDA (implementation):** 128×128 threads, per-thread high/low bags,
  block-local shared memory with the LEAK global-view escape, `!` recursive-priority
  marks so warp-mates share equivalent redexes, repeated kernel launches (no in-kernel
  cross-block barrier; kernel boundaries DO synchronize), host launches + counter copies (not host-free). **96 KB shared budget
  does NOT port to the current Arc 32 KB budget** — any scratch design must be
  re-budgeted; no quota lifting.
- **Bend (implementation):** compiler-inferred recursive priority (ALL matching
  recursive-REF redexes when count > 1; stale "one" comment) — a compiler hint, **no
  user parallel annotation required**. Timing claims (12.15 s vs 0.96 s vs 0.21 s)
  confound sequential-interpreter vs parallel-compiled across hardware; unreproduced.
- **Jiresch 2014 (EPTCS 143 / DCM 2012 proceedings, peer-reviewed workshop):**
  on the Ackermann profile specifically, the interaction kernel was <0.1% of time
  while communication + result-merge dominated; only the high-parallelism L-system
  workload was competitive. Mitos's host wait does NOT establish the same GPU phase
  breakdown — the Jiresch split is a cautionary analogy, not a Mitos diagnosis.
  Transferable: bulk phases only for proven-wide workloads, id-indexed representation,
  interface-adjacent communication, atomics/scan for variable RHS. NOT transferable:
  sort-based global communication or CUDA/Thrust specifics to Vulkan.
- No Vulkan HVM backend was found (Bend #341 open; CUDA/NVIDIA-only documented).

## 4. Semantics that no design may weaken

A semantic global property is not a physical coordinator necessity — but the
preserved order is: Delta §4 phase discipline (core + merge-early to saturation,
then aux-fan phase, then final erasure), merge-safety `0 ≤ l_B − l_A ≤ d`, narrow
early-reduction licence (only pairs proved to reach the spine unchanged), and
Mitos's eager arguments/spreads, ordered errors/effects, and affine bounds all
stand. Parallelize only the commute-safe class. Delta §4 p7 binary replicators are a
possible core agent/rule-cost encoding — but any use must still prove
levels/deltas/ordered-origins/resource handling, and must NOT λ-encode all native
ADTs (native strings/arrays/constructors keep their own rules and cost).

## 5. Explicit non-transfers

HVM2 higher-order copy restriction (single-DUP generation fact) and ultra-eager
evaluation do not transfer; no-tracing-GC ≠ no-reclamation (HVM2 reclaims via
ERAS/VOID + take-to-zero with explicit OOM; HVM4 is monotonic-mmap + process-end
free); HVM3/HVM4 are not HVM2-parallel (HVM4 at pin: no threads/atomics/CUDA, no
`-T` flag — call-graph resolved); headline MIPS/speedup figures are unreproduced
demos across incomparable hardware/paths.

## 6. Recommended next design (validation obligations, not promises)

1. Persistent admissible-work/dependency bookkeeping (needed-queue + delegation
   form) preserving Delta merge/erasure/phase order — a semantic-order requirement,
   not a mandate that a coordinator thread own it forever. Obligation:
   commute-safe predicate stated over Delta levels/polarity/origins.
2. Worker-owned bounded local progress: discovery + practical work + allocation +
   publication inside generation-checked disjoint footprints, quiescence by
   epoch/counter, delegation/probe steps metered separately. Obligation:
   footprint/generation claims plus delegation metering. Source grounding (Mitos
   `src/delta_cpu.c3:629-645`): `leaf(false)` yields borrowed preparation state, and
   the line-641 comment requires committing that exact admitted occurrence before any
   further probe may replace borrowed state or a published host-request identity — via
   coordinator reserve + `leaf(true)` commit. That borrow-then-coordinator-commit is a
   concrete obstruction to parallelizing practical work, not just wake cost. Design
   question (not a leaf-API mandate, no implementation here): whether an owned, bounded
   per-job/region preparation + local-progress contract could hold under existing
   claims/effects disciplines. Read with the frontier scan (`:535-588`), root walk,
   dirty refresh (`:458-482`), and GPU shader (`:87-126`): together they are why the
   architecture needs co-design rather than callback relocation.
3. Per-rule ∗L/∗R-style reuse plans for precomputed commits. Obligation:
   bounded-footprint plans with allocation-failure paths exposing no half-rewrites.
4. Proven runnable width before any worker-count claim. Obligation: demonstrate
   simultaneously-runnable practical redexes ≥ workers at equal semantics.
5. Then GPU multi-block with re-budgeted scratch, branch-priority sharing, and
   explicit quiescence. Protocol: specify the memory-model/ownership protocol first,
   verify it before adoption — not proof of everything before any shader edit.
6. DR-08 accounting throughout (widths, allocations/peak, claims/retries,
   transfers/dispatches/host-waits, cold/warm split); rewrites/sec allowed only as a
   diagnostic, never as acceptance proof.

## 7. Key table (12 fetch-verified items)

| # | Item | Status | Primary link |
|---|---|---|---|
| 1 | Salvadori, Δ-Nets v4 (9pp, §§1–5 + Thm) | Preprint; no peer review identified for inspected version | https://arxiv.org/html/2505.20314v4 |
| 2 | Accattoli–Dal Lago 2016, LO invariance (LMCS) | Peer-reviewed journal | https://arxiv.org/abs/1601.01233 |
| 3 | Accattoli–Sacerdoti Coen 2015, fireballs/usefulness | Peer-reviewed venue | https://arxiv.org/abs/1505.03791 |
| 4 | Hassan–Mackie–Sato 2015, implementation model §§1–4 | Peer-reviewed workshop | https://arxiv.org/abs/1505.07164 |
| 5 | Mackie–Sato 2016, in-place rewriting §§1–7 | Peer-reviewed workshop | https://arxiv.org/abs/1609.03641 |
| 6 | Jiresch 2014, GPU interaction nets §§1–5 | Peer-reviewed workshop | https://arxiv.org/abs/1404.0076 |
| 7 | Salikhmetov 2017 needed-reduction draft (3pp) | Draft, NO perf data | https://arxiv.org/abs/1702.06092 |
| 8 | HVM2 C/CUDA runtime at `6542760…` | Pinned source, WIP paper | https://github.com/HigherOrderCO/HVM2/blob/654276018084b8f44a22b562dd68ab18583bfb5b/src/hvm.c |
| 9 | HVM2 paper source at `c68effb…` | Inspected WIP draft | https://github.com/HigherOrderCO/HVM2/blob/c68effbc0a4d5f74b4c833c59197b65381b13349/paper/HVM2.typst |
| 10 | Bend recursive priority at `8144536…` | Pinned source (full file read) | https://github.com/HigherOrderCO/Bend/blob/814453670d0e0d6777c1313c972764dba0491b7f/src/hvm/add_recursive_priority.rs |
| 11 | HVM4 `src/hvm.c` at `6defdfc…` (no `-T`/threads) | Pinned source, pre-launch | https://github.com/HigherOrderCO/HVM4/blob/6defdfc7dae2a3cca5dd6e74ed0612385b5646a8/src/hvm.c |
| 12 | Kahl 2015 Haskell parallel nets (Tables 1–3) | Peer-reviewed workshop | https://arxiv.org/abs/1504.02603 |

## 8. Coverage, limits, and access status (no PENDING items)

- Asperti & Mairson POPL'98 "Parallel beta reduction is not elementary recursive"
  READ complete 13pp via official author PDF
  (https://www.cs.unibo.it/~asperti/PAPERS/p303-asperti.pdf, truncated first fetch
  repaired; local pdftotext conversion, symbol OCR noise so no long theorem quotes).
  Core: few parallel β-steps can still require nonelementary
  machine/bookkeeping/readback cost; §6 superposition discussion is explicit intuition,
  not proved. Cost sentence for Mitos: price bookkeeping, probes, and readback as real
  work that can dominate parallel-step counts.
- Other academic reads per `academic-research.md` §§[C4b]/9: Lafont 1998 intro-paper
  FULL (author PS converted, figures lost; POPL'90 stays metadata-only for theorem
  text); Lafont 1997 Interaction Combinators PARTIAL (mid-file conversion failure,
  symbols degraded); HMS §5 single-link locality caveat noted; Lawall96
  abstract-only (Crossref-verified, ACM PDFs 403); Pinto MPINE STOPPED after Minho
  502×3/API 502 (alternatives exhausted); Mackie–Sato ECEASST-2205 PDF failed.
  Partial-access limits above are explicit and nothing beyond them is cited.
- Taelin-side pins, line refs, and claim-vs-evidence separation: see
  `taelin-research.md` §§1–6, 8–9 (this session's fetch-verified record).
- No citations invented; no full-paper redistribution.
- Draft for Main review before any canonical report; no roadmap/report edits made.
Final cross-check: §6 mappings state obligations that must still be proven for transfer; none is presented as a proven transfer.
