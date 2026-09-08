# Academic primary literature: automatic CPU/GPU performance in sharing-preserving Delta nets

Read-only. No runtime edit, build, test, profile, or new experiment.
Companion worker: Taelin/HVM-line implementation research is in
`.agents/evidence/literature/taelin-research.md` — this file is the ACADEMIC
primary-literature side and does not duplicate it.

Mitos empirical context (from roadmap + session attribution; not claims of this file):
- CPU: 73996 steps with 15202 tiny worker commits / 1523 global join waves +
  29401 coordinator preparations; stripe 0 correct but N2/4/8 slower than
  zero-helper N1.
- Absolute attribution (`.agents/SESSION_REPORT.md:2879-2922`, three-round
  attribution-only diagnostic, instrumented/control wall ratios 1.1533 N1 /
  1.1383 N2, coarse attribution only): candidate N1/N2 median coordinator
  intervals (ms): driver 2.067/2.360, **frontier 112.536/116.682**,
  serial practical 14.167/15.155, **preparation probe 24.033/24.820**,
  **leaf probe 44.328/45.856**, reserve 9.164/9.623, **commit 30.368/32.165**,
  wave claim 1.931/2.023, wave publish/join 1.462/12.472, post-join reclaim
  1.577/4.034. Coordinator totals 241.633/264.977 ms vs probe-drive medians
  244.856/267.982 ms. N2-minus-N1 delta 23.345 ms: publish/join +11.010 ms
  (47.16%) + reclaim +2.457 ms (10.53%) = 13.467 ms (57.69%); frontier +4.146,
  commit +1.798, leaf probe +1.528, prep probe +0.787 ms.
- Per-lane monotonic elapsed medians (overlap + descheduling included, NEVER
  summed into coordinator wall): N1 lane0 1.318 ms across 1523 stripes/15202
  jobs; N2 lane0 0.796 ms (1523 stripes/7978 jobs), lane1 2.212 ms
  (1441 stripes/7224 jobs). Max stripe medians 0.0065/0.0037/0.0183 ms.
- Reading: it is NOT just wake overhead — most work is unparallelized
  frontier/probes (frontier 112.5 of 241.6 ms coord; prep+leaf probes
  68.4 ms; true commit only 30.4 ms; lane0 ALL 15202 worker jobs fit in
  1.318 ms coarse-overhead elapsed). Map literature to
  discovery/materialization granularity and broader local progress, not only
  rendezvous tuning.
- GPU: one 32-lane workgroup, lane0 practical reductions, limited frontier
  311/6631 peak 2, warm 2.51 s vs CPU 0.025 s, session 0.727 s and host wait
  1.715 s (NOT GPU time).
- No parallelism benchmark claims as proof of Mitos. DR-08 gates unaccepted.

Status vocabulary used below:
- READ (sections + pages noted) vs METADATA-ONLY (citation + abstract/landing
  page only, clearly marked).
- FORMAL RESULT (theorem/proof or measured data with method) vs AUTHOR CLAIM
  (asserted without proof/data in what was read).
- Peer-review status stated per item. No invented citations; access limits honest.

---

## 0. The Delta paper itself — what it does and does not establish

### [D1] READ — Salvadori, "Δ-Nets: Interaction-Based System for Optimal Parallel λ-Reduction", arXiv:2505.20314v4 (22 Jul 2026). 9 pages, secs 1–5 + refs. Preprint, NOT peer-reviewed. Author repo https://github.com/danaugrs/deltanets (README + demo link only, no hardware benchmark).
- Read: entire PDF (pp 1–9), all sections.
- Sec 1 (pp 1–3): positions λL/λA/λI/λK, Lévy optimality (no unnecessary
  β-steps, [Lev78, Lev80]), Wadsworth graph reduction + cycles problem,
  Lamping [Lam89]/Kathail [Kat90] interior sharing, Lafont interaction nets
  [Laf90]→[Laf97], GAL “[GAL92a,b]” bracket/croissant systems, [AG98]
  variants, [LM99] efficiency comparison, Lambdascope [OL04] delimiter
  accumulation + unbounded index growth + missing global order.
  Author-claim language ("solving the longstanding enigma with groundbreaking
  clarity") is RHETORIC, not settled consensus — see §5 below.
- Sec 2 (p 4): core = interaction system (fan/eraser/replicator with absolute
  levels + signed deltas). Equal agents annihilate; fan–replicator commutes
  (2 replicator copies + 1 fan per aux); unequal replicators replicate at
  k+d[i] in a p×q grid. READ Figure 4 rules.
- Sec 3 (pp 5–6): φ translation, absolute level law, canonical binder cases,
  fan-in/fan-out polarity discipline, dual relative-level formulation noted.
- Sec 4 (pp 7–8) — THE load-bearing section for Mitos scheduling:
  - Core has perfect (one-step diamond) confluence: "every normalizing
    interaction order produces the same result in the same number of
    interactions" — for the CORE ONLY.
  - Full nonlinear system = core + NON-INTERACTION canonicalizations
    (replicator-tree merging, unpaired decay, reachability erasure) + GLOBAL
    leftmost-outermost order + TWO PHASES (phase 1: core + merging to
    saturation; phase 2: aux-fan-replication replacing fan replication, i.e.
    first aux becomes principal; then final erasure). "Since all normal
    Δ-nets are canonical, the systems are all Church–Rosser confluent."
  - Merge-safety constraint READ: 0 ≤ l_B − l_A ≤ d (aux i of A into B's
    principal); else B could meet another replicator first. Merge-early
    reduces total reductions/agents.
  - Order licence is NARROW: "any reducible pair that eventually reaches the
    leftmost-outermost position UNCHANGED can be reduced at any time" (e.g.
    spine annihilations not involving unpaired replicators). "A potential
    commutation that involves an unpaired replicator may NOT reach the top
    unchanged, as the replicator may be merged beforehand, rendering early
    application SUBOPTIMAL." In ΔK the LO order is also needed so normalizing
    nets normalize (erasure/starvation, cf. (λx.y)Ω).
  - "No synchronization" (p 2) is a MATH sentence about the interaction
    paradigm (locality + diamond), NOT a machine protocol: it does not supply
    claiming, ownership, allocation publication, reclamation, quiescence, or
    effect ordering. DR-03's footprint/claim/revalidate/publish/quiescence
    obligations stand untouched.
- Sec 5 + Theorem (pp 8–9): λ-calculus as projection (φ∘Ω idempotent);
  nonlinear proper nets have extra sharing degrees of freedom enabling
  Lévy-style "no unnecessary / no repeated necessary operation".
  FORMAL PROOF STATUS: definitions + theorem stated in 9pp preprint; no
  mechanization, no peer review identified for the inspected version, no
  cost-model proof beyond interaction counts, no hardware data. Treat as
  PROPOSAL with precise scheduling obligations, not as validated optimality
  theorem.
- Author repo: demo/visualizer only. No benchmark, no scheduler, no GPU code.
  Cite as executable reference material, never as performance evidence.

Mitos consequence (evidence-weighted #1): preserve Sec 4 semantic
merge/erasure/phase priority (merge-early admissibility, erasure-aware
neededness gating, commute-safe-only parallelism). Current
thread-ownership (coordinator-owned preparation) is an implementation
choice, not the semantic requirement: a logically global admissibility
property can have incremental/distributed/compile-time certificates
(cf. [C2] machine co-design). Parallelize ONLY the commute-safe class
(pairs proved to reach the spine unchanged); unpaired-replicator
commutations and erasure-adjacent work stay ordered until a new protocol
is proved. Any "broader local progress" design must be a proof preserving
Delta levels/polarity/origins/spread correlation, not a blanket swap to
HVM eagerness (see §6).

---

## 1. Foundations: interaction nets, combinators, optimal reduction

### [F1] READ (author-primary intro paper, converted) — Lafont, "Introduction to interaction nets" (English version of "Les réseaux d'interaction"), 26 Nov 1998, 6pp. Author-primary PS retrieved from Lafont homepage and converted via safe document processing (gs ps2ascii): https://www.i2m.univ-amu.fr/perso/yves.lafont/pub/nets.ps (HEAD 200, application/postscript). Homepage/bibliography: https://www.i2m.univ-amu.fr/perso/yves.lafont/publications.html (read; lists POPL'90, I&C'97, LMS-222, intro docs).
- Read: full converted text (306 cleaned lines; math figures/diagrams lost in conversion, prose intact): models-of-computation motivation (sequential TM vs synchronous cellular automata vs local+asynchronous nets); principles of interaction (cells/ports, two cells per left member, ONE principal port per cell, principal–principal connection, ≤1 rule per symbol pair); disjointness corollary ("if two rules apply to the same net, one can execute both ... simultaneously, since they apply necessarily to disjoint subnets ... no need for a global temporality: the transitions are local and asynchronous"); programming sketches (unary +/×, duplicator δ + eraser ε with explicit rules); vicious-circle/deadlock configurations; universality via 3-combinator translation with genetic-code/duplication discussion; hard-interaction (geometry-preserving) alternative; concrete machines (TM/λ-calculus appendices); bibliography pointer to Girard linear logic, Danos–Regnier, [Laf90][Laf95][Laf97].
- Formal status: expository intro, NOT the POPL'90 paper itself. POPL'90 ("Interaction Nets", pp 95–108, DOI 10.1145/96709.96718, peer-reviewed foundational) remains METADATA-ONLY for theorem text. Cite converted doc for design principles + exact primary URLs, never for POPL theorem numbers.
- CAUTION for Mitos (unchanged): diamond/disjointness ≠ concurrent-mutation safety. Overlapping footprints (shared boundary endpoints), allocation publication, ABA reuse, reclamation-before-readers-end are machine obligations no confluence theorem discharges (DR-03 states this explicitly).
### [F2] READ (author-primary, converted, partial — prose + section structure; figures/symbols degraded) — Lafont, "Interaction Combinators", Information and Computation 137(1), 1997, pp 69–101. DOI 10.1006/inco.1997.2643. Peer-reviewed. Author-primary PS: https://www.i2m.univ-amu.fr/perso/yves.lafont/pub/combinators.ps (HEAD 200, application/postscript; 22 pages; gs conversion errored mid-file but emitted 1305 cleaned lines — label PARTIAL).
- Read: abstract/introduction (3 symbols + 6 rules universal distributed-computation model; local synchronization = no global time, "time is relativistic"; deterministic in a strong sense — unique computation up to trivial commutations; explicitly NOT able to encode parallel-or), §1 net/cell/port/rule definitions (Prop 1 one-step diamond with disjointness proof sketch indexed via grep), universality/translation machinery (§2), directed/modified combinator translations with Prop 7 (2-translation cost factor), closing honesty passages (geometry-of-interaction execution can take exponential time where reduction is linear; translation ≠ useful compilation without a physical reduction machine; typed versions deferred).
- Cite: definition/diamond/universality framing + exact primary URLs. Rule-table specifics beyond the 3-symbol/6-rule annihilation-vs-commutation structure: NOT verified from conversion — do not cite.

### [F3] METADATA-ONLY — Lamping, "An Algorithm for Optimal Lambda Calculus Reduction", POPL 1990, pp 16–30. Peer-reviewed.
- Fan-in/fan-out + integer-indexed fans + 3 delimiter types; equal-index
  annihilate else duplicate. Via Delta-paper + Asperti/Mairson-line secondary
  accounts only. Formal rule text not fetched.

### [F4] METADATA-ONLY — Gonthier–Abadi–Lévy [GAL92a/b]; Asperti–Guerrini [AG98]; van Oostrom–van de Looij Lambdascope [OL04]; Kathail [Kat90]; Lévy theses [Lev78,80]; Wadsworth [Wad71]; Barendregt et al. needed/spine [Bar87/BKKS87].
- Known through Delta-paper §§1–4 + Accattoli-line papers below. BKKS87
  neededness (leftmost contracts needed redexes; neededness undecidable;
  spine approximations) cross-checked via search summary only — METADATA-ONLY,
  do not cite theorem numbers.

---

## 2. Optimality ≠ machine cost (the primary cross-check on Delta rhetoric)

### [C1] READ (pp 1–10 + intro/related-work/proofs-skimmed) — Accattoli & Dal Lago, "(Leftmost-Outermost) Beta Reduction is Invariant, Indeed", LMCS 12(1:4) 2016, pp 1–46. DOI 10.2168/LMCS-12(1:4)2016. Peer-reviewed journal (extended CSL-LICS 2014). arXiv:1601.01233.
- Read: abstract, intro (pp 2–5), §1 (pp 5–10: size-explosion family
  t_n x@m →^n_LOβ x@(n+m) Prop 1.1; head-case via LSC delay dB + linear-head
  substitution; length-explosion; usefulness as contextual/global property),
  §§2–4 (rewriting/λ-calculus/LSC statics+dynamics, LO order §§3–4), related
  work. Proof sections §§5–15 skimmed for structure, not line-verified.
- FORMAL RESULTS (peer-reviewed): (a) LO β-step count IS a reasonable
  (polynomial-simulation) time cost model — via LSC + USEFUL sharing that
  stops on compact useful normal forms; (b) parallel-β-step count is NOT
  reasonable (cites [LM96, AM98] family: polynomial parallel steps yet
  non-elementary intrinsic complexity); (c) size-explosion (§1.1) and
  length-explosion (§1.3) constructions; (d) useful steps are inherently
  GLOBAL/contextual ("cannot be first defined at top level then extended by
  contexts") and need polynomial-time testability argument.
- Direct Mitos relevance: (i) NEVER use "fewer β-steps" or "rewrites/sec" as
  speedup proof (DR-08 already forbids raw rewrites/sec); (ii) useful =
  contributes to a future β-redex — the principled form of Mitos "neededness
  gating"; (iii) CORRECTION (Main review): the global/contextual nature of
  usefulness does NOT mathematically necessitate a single coordinator or
  coordinator-owned preparation. A logically global property can have
  incremental, distributed, or compile-time certificates — [C2]'s own
  machine-level constant-time usefulness test via labelling + CBV invariants
  is the exhibit. Current coordinator-owned preparation is a conservative
  IMPLEMENTATION, not the destination. Likewise Delta §4 ordering demands an
  admissibility/phase PROOF, not necessarily a globally sequential
  implementation of all eligible work. Preserve the current coordinator until
  a new protocol is proved; recommend proof-preserving local progress as an
  explicit design target.

### [C2] READ (pp 1–7 core + theorems) — Accattoli & Sacerdoti Coen, "On the Relative Usefulness of Fireballs", 2015 (arXiv:1505.03791; published version). Peer-reviewed venue paper.
- Read: abstract, §§I–VII (recipe: Useful FBC quadratic → distillation via
  GLAMoUr bilinear → unchaining linear), Theorems 1–4, Props 1–3 (size
  explosion in FBC AND in Explicit FBC: t_n A (⊸m⊸e)^{3n} with exponential
  output — explicit substitutions ALONE do not cure explosion).
- FORMAL RESULTS: (→f, ⊸f) is a high-level implementation system (Thm 4) but
  NOT locally bounded (counterexample u_n = (λx.x^n)A); useful sharing +
  machine distillation + renaming-unchaining yields bilinear (linear in
  β-steps AND input size) implementation. Usefulness test "surprisingly in
  constant time" AT THE MACHINE level via labelling + CBV invariants —
  but that is a machine/calculus co-design result for the Fireball calculus,
  NOT a portable claim that Mitos probes are cheap.
- Mitos relevance: the three-ingredient recipe (useful calculus → distilling
  machine → unchaining) is the closest academic template for Mitos's
  serial-reference → coordinator/worker → bounded-allocation stack. And the
  Prop-3 warning cuts directly: Mitos's sharing representation does not by
  itself prevent length-explosion; the USEFULNESS gate does.

### [C3] READ (abstract + §§I–III skim, results noted) — Accattoli, "Useful sharing ..." / "On the relative usefulness" follow-ups; Accattoli et al. call-by-need useful sharing (arXiv:2107.06591 abstract fetched: correctness+completeness in harder call-by-need setting).
- METADATA/ABSTRACT-level for 2107.06591; cited only for direction
  (need-gated substitution is harder under environments — matches Mitos
  practical/suspension complexity). Not a transfer source.

### [C4a] ABSTRACT-ONLY (Crossref-verified) — Lawall & Mairson, "Optimality and inefficiency: what isn't a cost model of the lambda calculus?", ACM SIGPLAN Notices 31(6), 1996, pp 92–101. DOI 10.1145/232629.232639 (verified via api.crossref.org record read this session; ACM PDFs via both DOI forms return 403 — record access limit, NOT full read).
- Verified subtitle: "what isn't a cost model of the lambda calculus?"
### [C4b] READ (full 13pp, converted) — Asperti & Mairson, "Parallel beta reduction is not elementary recursive", POPL '98 proceedings, pp 303–313. DOI 10.1145/268946.268971 (Crossref record read); journal version Information and Computation 170(1), 2001, pp 49–80. DOI 10.1006/inco.2001.2869 (Crossref record read, no abstract). Peer-reviewed (conference + journal).
- Source: official author PDF https://www.cs.unibo.it/~asperti/PAPERS/p303-asperti.pdf (1,800,685 bytes, 13 pages, fetched after one truncated 655 kB attempt failed xref repair; converted locally via pdftotext -layout; OCR noise on symbols — theorem STRUCTURE verified, symbol-level quotes avoided). Full third-party copies preserved OUTSIDE the repo at /tmp/cache/asperti98-popl-official-author.pdf + /tmp/cache/asperti98-popl-converted.txt (moved out of tracked literature dir; not redistributed). This note keeps URL/bytes/pages/method only. Paraphrase + small quotes only in this note.
- Read: abstract, §1 intro (Def 1.1 cost-of-parallel-β-reduction: arbitrary work-to-step assignment, at least one step bears t/n; Kalmar-elementary K_c stack-of-2s; Main Theorem preview), §2 Lamping graph reduction (§2.1 simply-typed translation: fans as binary trees per variable, principal vs auxiliary ports, abstract vs bracket/croissant control rules), §3 q-expansion (size blowup only constant factor; Lemmas 3.2–3.3: normalized parallel-step count linear in size, sharing nodes driven to base type), §4 higher-order-logic coding (Thms 4.1 factorial-size hierarchy terms, 4.2 formula truth ⇔ typed-term equivalence, TM time-bound hacking), §5 main results, §6 superposition/higher-order sharing (illustrative, explicitly theorem-free), §7 conclusions, references.
- FORMAL RESULTS (peer-reviewed): Thm 5.3 (Main): closed typed En : Bool with |En| = O(n log^c n) normalizing in O(|En|) parallel β-steps, yet implementation cost on ANY first-class machine grows as Ω(K_e(n)) for every fixed e (nonelementary). Cor 5.4: Lamping bookkeeping instructions to normalize En grow as Ω(K_e(n)) — the bookkeeping lower bound matching [C4a]'s Ω(2^n) claim at full strength. Cor 5.5 (Readback): polynomial-size β-redex-free sharing graphs coding constant-size terms whose readback work grows as Ω(K_e(n)). Cor 5.6: ordinary-vs-parallel step gap b_E = Ω_e(p_E), answering Frandsen–Sturtivant (terms with b ≥ 5p known; b = Ω(2^p) constructed in [LM96]).
- Author positions (NOT theorems, §6–7): superposition (true/false, Church numerals sharing interface nodes; "Superposition says P = NP, among other falsehoods, if sharing is free"; SIMD analogy) and nested higher-order-sharing networks (Lemma 6.1 binary-tree normalization) are presented as intuition pumps — "We resist stating theorems in this section". §7 explicitly refuses pessimist over-reading: "None of this means that optimal evaluation is a bad idea"; parallel β-step "not even remotely an atomic operation"; Lamping technology "remains a leading candidate for correct evaluation without duplicating work".
- Mitos relevance (strongest cost bound in file): (i) implementation-AGNOSTIC lower bound — no scheduler/encoding escapes it by cleverness, only by changing the cost metric; (ii) Cor 5.4 prices Mitos's own bookkeeping class (probes/claims/merges) as real work that can dominate parallel-step counts; (iii) Cor 5.5 prices READBACK as potentially nonelementary — readback accounting belongs in DR-08 cost vocabulary; (iv) §6 superposition is the precise warning against treating shared-structure step counts as machine work.
- Standing: Delta intro rhetoric remains NOT settled consensus — now with [C4b] READ (not merely cited): β-optimal ≠ machine-efficient at nonelementary strength. No invented citations; section-accurate.

## 3. Parallel CPU: abstract machines, Haskell, needed reduction, in-place compilation

### [P1] READ (pp 1–15 + Tables 1–3) — Kahl, "A Simple Parallel Implementation of Interaction Nets in Haskell", EPTCS 179 (DCM 2014), pp 33–47. DOI 10.4204/EPTCS.179.3. Peer-reviewed workshop. arXiv:1504.02603.
- Read: §§1–6 incl. literate-Haskell kernel (§3: MVar connections, polarity-
  directed, per-function forkIO reduce threads, short-circuit movers),
  polarity deduction heuristic for Inets front-end (§4), benchmarks (§5).
- Design (exact): connections = MVars (empty/full); constructor deposits node;
  function forks a thread waiting on the MVar; rule RHS instantiated from
  NetDescription via replaceNet (mdo recursive-do allocation); interface
  short-circuits fork moveMVar threads. Polarity (Lafont/Banach-Papadopoulos)
  avoids two-way-connection races.
- EMPIRICAL (GHC, 6-core Phenom II + 16-hyperthread Xeon; heap-methodology
  discussion pp 11–14, READ): fib/ack/sort speedups typically ~1.4–3.8× on
  6 cores (e.g. ackND 3 9: 141.7s N1 → 38.5s N6 default-heap; fib30 139.6s →
  44.5s); optimum heap per workload; beyond task-dependent core count adding
  cores SLOWS reduction (Table 2); interpreted RunInets 10–20× slower than
  compiled Inets single-core; best parallel-interpreted ≈5–6× compiled time.
  Author's own conclusion: "surprisingly good" for ULTRAFINE-GRAINED
  concurrency with NO coarse-grain effort; expects better on larger-RHS,
  sparsely-connected rules.
- Mitos map (frontier/probe-dominated profile): Kahl is the closest CPU
  precedent that ultrafine active-pair threads + GC/allocation dominate, and
  that heap sizing is first-order performance work. Corroborates the
  discovery/materialization-granularity hypothesis: Mitos's 15202 jobs in
  1.318 ms elapsed with 30 ms true commit is the same disease (per-redex
  overhead ≫ rule work). Transferable: polarity-directed connections;
  per-worker deque + stealing (NOT in Kahl — combine with [P4]); batch
  larger-RHS/sparser rules; heap discipline. NOT transferable: GHC-thread-
  per-redex (Mitos needs bounded waves + generation-checked footprints).

### [P2] READ (3pp full) — Salikhmetov, "Parallel needed reduction for pure interaction nets", arXiv:1702.06092 (2017; PDF marked DRAFT Jul 2021). Preprint, NOT peer-reviewed, NO perf data.
- Read: all (§§1–6 + example). Calculus: terms t ::= !α(...) | α(...) | x;
  configurations as equation multisets; interaction + indirection +
  DELEGATION (needed parent propagation); queue of NEEDED entities (not
  active pairs) + parent links; only needed equations enqueued post-
  interaction; read-back example ω with 5 interactions + 4 indirections + 5
  delegations counted SEPARATELY.
- Status: "properties studied more carefully / implementation compared" =
  FUTURE WORK (conclusion). Good CONCRETE IDEA (needed-queue + delegation
  count) that preserves Delta ordering, not a proven plug-in. Mitos map:
  needed-queue is the natural form of "broader local progress": workers drain
  needed-queues locally with parent-link delegation instead of returning to
  the coordinator per micro-step; delegation steps metered separately like
  Mitos already meters probes.

### [P3] READ (pp 1–10) — Hassan–Mackie–Sato, "An Implementation Model for Interaction Nets", EPTCS 183 (TERMGRAPH 2014), pp 66–80. DOI 10.4204/EPTCS.183.5. Peer-reviewed. arXiv:1505.07164.
- Read: §§1–4 (Lightweight → Simpler calculus: ordered equations, Var1/2,
  Indirection1/2, Interaction; Thms 3.1–3.4 determinacy/equivalence;
  abstract machine (E|ũ|Q) with A/B1/B2/C1/C2; LL0 data structures §4).
  Tail (§§5–6, Match scoring details) partially read via [P3b].
- Exact transferable content: Agent {int id; Agent *port[]}; Equation stack;
  fixed interface array; LL0 ops mkInterface/mkAgent/mkName/free/assign
  port/push/stackFree; rule procedures with L/R pointers; compile schemes
  Compile_s/t/i/e/es. The paper's cost thesis: interaction (build RHS +
  connect + free LHS) dominates; other steps = few instructions/equivalences.
- REPRESENTATION CAVEAT (Main, HMS2015 §5): the single-link directed-wire
  representation has a locality tradeoff — it can SLOW Church-numeral-style
  workloads; it is NOT a universal representation winner. Quote as the
  commit-level technique with workload-dependent cost, not as the endorsed
  Mitos memory layout. Attacks the 15202-tiny-commits disease at the commit level.
- Mitos map: worker-local commit should look like LL0 rule procedures —
  reuse cells, fewest pointer updates, no coordinator round-trip per
  assignment. This is the granularity fix at the commit level, complementary
  to [P2]'s queue fix at the discovery level.

### [P3b] READ (pp 1–10 + conclusion) — Mackie & Sato, "In-place Graph Rewriting with Interaction Nets", EPTCS 225 (TERMGRAPH 2016), pp 15–24. DOI 10.4204/EPTCS.225.4. Peer-reviewed. arXiv:1609.03641.
- Read: §§1–7 (Case 1: 2-node RHS ⇒ in-place; Case 2: <2 nodes ⇒ reuse;
  Case 3: >2 nodes ⇒ choose reuse well; ∗L/∗R annotations + name-cast;
  fixed-size-node advantage; Match() auto-annotation scoring
  (agentPts,namePts) with worked Add⊲⊳S / A2⊲⊳S examples; §6 rule-pairing
  strategy note; conclusion "fewest updates").
- FORMAL-ish: annotation algorithm + case analysis (workshop-level proof,
  no benchmarks — "benchmarks at a future time"). Mitos map: ∗L/∗R +
  Match() is the concrete technique for Mitos "precomputed commit" design:
  per-rule reuse plans computed once (trusted preparation) executed by
  workers with bounded footprints. Caveat (§6): pairing rules by STRATEGY
  for in-placeness is future work — matches Mitos's open wave-scheduling
  question.

### [P4] METADATA-ONLY (download exhausted) — Pinto, "Parallel Evaluation of Interaction Nets with MPINE", RTA 2001, LNCS 2051, pp 353–356. DOI 10.1007/3-540-45127-7_26. Peer-reviewed. + FOSSACS 2000 (LNCS 1784, pp 267–282) / TLCA 2001 machines.
- Access: Minho RepositóriUM bitstream download attempted 3× (landing metadata read; /download → 502 Bad Gateway nginx/1.30.1; DSpace /server/api discovery → 502); author homepage https://jspdium.github.io/ read (confirms PhD École Polytechnique on Interaction Nets + Geometry of Interaction, now Minho/HASLab professor; publication list links point back to paywalled/closed venues). STOPPED per instruction —Alternatives exhausted, no 403/404 bypass attempted.
- Known via citations + author page: POSIX-threaded MPINE evaluator; concurrent abstract-machine transitions; thesis "Parallel Implementation with Linear Logic" (École Polytechnique, Feb 2001). Cite only as prior SMP evaluator + machine-design perspective; combine Pinto's machine view + per-core stealing deque (theory [P6]) + Jiresch's interaction/communication split (§4). Needed-queue alternative ([P2]) stays a CONCRETE IDEA regardless — Pinto closure would have corroborated machine framing, not replaced the Delta-order proof.

### [P6] METADATA-ONLY — Blumofe & Leiserson, "Scheduling Multithreaded Computations by Work Stealing", FOCS 1994 / JACM 46(5) 1999. DOI 10.1145/324133.324234. Peer-reviewed (foundational).
- Via search summary only: E[T_P] = O(T_1/P + T_∞), S_P ≤ S_1·P, fully-strict
  (spawn/sync) computations. Mitos relevance is CONDITIONAL: bounds apply to
  strict fork-join DAGs, not arbitrary net rewriting with shared boundaries,
  speculation, and effect ordering. Cite only as scheduler-analysis frame
  (work/span/parallelism T_1/T_∞), never as guarantee for Delta waves.

---

## 4. GPU: an independent implementation case study and cost-model frame

### [G1] READ (pp 1–13 + refs) — Jiresch, "Towards a GPU-based implementation of interaction nets", EPTCS 143 (DCM 2012 proceedings; journal-style workshop paper dated 2014 in arXiv), pp 41–53. DOI 10.4204/EPTCS.143.4. Peer-reviewed workshop. arXiv:1404.0076. Code: github.com/euschn/ingpu (experimental, CUDA/Thrust).
- Read: all (§§1–5, Thm 1, Prop 3.7 proof, Figs 1–3, benchmark table, §4.2
  optimizations).
- SCOPE CORRECTION: <0.1% interaction-kernel figure is specifically the
  ACKERMANN workload profiling (§4.1), not a whole-paper constant; L-system
  differs. Do NOT infer Mitos GPU stages from Mitos host-wait/session times
  (host wait 1.715 s / session 0.727 s are NOT GPU time — roadmap states this
  explicitly and this file repeats it).
- Author's §4.2 future fixes (NOT done in paper): restrict communication to
  equations adjacent to active pairs (needs pointer structure); id-indexed
  array representation for O(1) access (kills sort); atomic-append / parallel-
  scan for variable-size RHS (kills dummy+merge). Status: proposals, no data.
- Mitos map (cautionary analogy, not matched device-stage attribution):
  the measured GPU fixture exposed 311 parallel steps out of 6631 and peak
  claims 2; its 1.715 s host wait does not identify device communication,
  discovery, or interaction time. Jiresch's Ackermann result motivates
  checking those costs and available work, but does not establish the same
  breakdown or inherent parallelism limit for Mitos.
  Transferable: equation-vector + bulk phases ONLY for high-parallelism
  workloads; id-indexed representation; interface-adjacent communication;
  atomics/scan for variable RHS. NOT transferable: CUDA/Thrust specifics to
  Vulkan portability (no Vulkan evidence in paper); sort-based global
  communication (Mitos must not copy the bottleneck Jiresch diagnoses).

### [G2] READ (pp 1–10 skim + theorems noted) — Gimenez & Moser, "The Complexity of Interaction", arXiv:1511.01838 (2015; journal version Oct 2018). Peer-reviewed track (EPTCS/DCM lineage).
- Read: §§1–3 (sized/scheduled types, timed sequential −→s / parallel −→p
  with redex counters c(r)<d(r), space–time bounds γ:T→S, replication via
  functorial promotion boxes + w/c/?/¿, Fig-1 fully-parallel map example).
  Theorems 1–2 (potential-based bounds) NOTED, not line-verified.
- Mitos map: the only read cost-model frame covering BOTH sequential and
  parallel net reduction with explicit durations — candidate vocabulary for
  DR-08 accounting (phase ticks vs elapsed, nested-counter overlap). Cite as
  frame, not as Mitos numbers.

### [G3] From Taelin worker (no duplication; pointer only)
- HVM2 CUDA: 128×128 threads, per-thread high/low bags, block-local shared
  memory + LEAK, recursive-priority (!) anti-divergence marks, repeated kernel
  launches (kernel boundaries synchronize; no in-kernel grid barrier is assumed),
  ~500M-node/4GB + 24-bit-int limits, peaks as
  shader/tree-map demos with "TODO: benchmarks". CUDA/NVIDIA-only; Bend
  issue #341 (OpenCL/Vulkan/Metal request) open. HVM limits Main read:
  full-cloning unsound with one DUP; ultra-eager; REFs lazily guard branches;
  ~10× bookkeeping author-claim. See taelin-research.md §§4–6, 9.

---

## 5. Suitability / strategy: which nets repay parallelism, which order is safe

### [S1] METADATA-ONLY (honest gap) — Mackie & Sato, "Parallel Evaluation of Interaction Nets: Case Studies and Experiments", ECEASST 73 (GCM 2015). DOI 10.14279/tuj.eceasst.73.1034. Peer-reviewed.
- Landing page + abstract READ; PDF fetch failed (binary abort). Thesis known
  via abstract + citations: some nets sequential, some highly parallel;
  Pinto = machines, Jiresch = GPU compilation. DO NOT cite data/figures.
  Re-fetch before quoting.

### [S2] READ (3pp, §§3–6 + example) — Sato 2024 nested/conditional matching paper exists in two records: EPTCS 408 version READ PARTIAL (arXiv:2410.00540 §§1–5: conditional NAPs, local sequentiality Def 3.4/3.8, translation T via fresh κ agents Props 4.3–4.5, guard/case notation §5).
- FORMAL (workshop peer review): pairwise-distinct + disjoint conditions ⇒
  one-step confluence preserved (Prop 3.9); T is conservative (Prop 4.5).
- Mitos map: the ONLY read result for compiling Mitos nominal dispatch/
  deep matching into local rules WITHOUT breaking confluence: nested
  conditions → fresh-intermediary flat rules + disjointness/local-
  sequentiality proof obligation. Directly relevant to moving dispatch into
  compiled local rules (Main's 2410.00540 pointer).

### [S3] Secondary-only — Barendregt–Kennaway–Klop–Sleep needed/spine (1987).
- Needed-redex characterization + undecidability + spine approximation via
  search summary; NO theorem numbers cited. Directional support only for
  needed-gated scheduling.

---

## 6. HVM-line limits (from Main + Taelin worker; academic-side restatement)
- MATH vs MITOS PRACTICAL SEMANTICS (mapping required, not blanket ban):
  the paper's argument/discipline concerns the pure λI/λK interaction
  fragment (erasure starvation + unpaired-merge suboptimality); no peer
  review was identified for the inspected preprint version. Mitos's
  ordinary-eager args, spread observation order, first-error/effect
  precedence, State/Cells affinity, and host-call contracts are PRACTICAL
  semantics on top: each neededness/progress proposal must state its mapping
  (which practical leaves are speculable-pure vs ordered-effectful; how
  eager args and spread/error boundaries are preserved) and its proof —
  importing lazy weak normalization UNCONDITIONALLY would change language
  semantics.
- BINARY-REPLICATOR ENCODING POSSIBILITY (Delta §4 p 7, author-explicit):
  "It is possible to limit replicators to have at most two auxiliary ports,
  or even exactly two auxiliary ports. This imposes the smallest possible
  upper bound on interaction rule complexity and agent size, making the
  total number of interactions an effective measure of time complexity, and
  the total number of agents an effective measure of space complexity. A
  tree of such replicators can stand in for any replicator with any number
  of auxiliary ports." This bridges Delta → compact bounded local
  representation WITHOUT switching to the HVM calculus. Treat strictly as
  ENCODING POSSIBILITY needing Mitos proof: level/delta composition across
  the tree, ordered-aux/origin-correlation preservation, extra admin
  interactions + allocation/resource costs, and native payloads (I64/storage
  ADTs must NOT be blindly λ-encoded — HVM2 itself admits 2–5× constructor
  overhead). NOT already implemented, NOT a guaranteed win. Needed-redex
  incremental availability ([P2] queue + delegation, [C1–C2] usefulness
  tests) is the Delta-preserving progress path.
---
## 7. Evidence-weighted ranked Mitos implications
Preserving Delta levels/polarity/origins/spread-correlation, deterministic
errors/effects/resource contracts throughout. Ordered by (strength of primary
evidence × fit to the measured bottleneck).
1. **Needed-gated discovery + merge-early admissibility proved; parallelize
   only the commute-safe class; current coordinator preserved until a new
   protocol is proved.** (Delta §4 + [C1][C2].) Frontier 112.5 ms /
   prep+leaf probes 68.4 ms dominate; true commit 30.4 ms. The probes are the
   Mitos-side ANALOGUE (mapping to be proved, not a literal identity) of the
   literature's usefulness/safety tests — price them, batch them, prove them;
   do not delete them. Mitos readiness/type/effect probes are not literally
   Accattoli-usefulness; the analogy must be proved per proposal. Usefulness
   being global/contextual does NOT entail a single coordinator ([C2] machine
   co-design exhibits local certificates) — the coordinator is the current
   conservative implementation, and
   proof-preserving local progress (needed-queues, distributed/incremental
   or compile-time certificates) is the explicit design target. N2's
   +13.5 ms publish/join+reclaim (57.7% of the N2−N1 delta) is rendezvous
   cost, but removing it only erases regression, not speedup (session
   report's own caution).
2. **Needed-entity queues + delegation instead of per-micro-step coordinator
   round-trips.** ([P2] + [C2] machine.) Workers drain local needed-queues via
   parent links; delegation steps metered separately. This is "broader local
   progress" with Delta ordering intact.
3. **Rule-procedure commits with ∗L/∗R reuse plans (in-place compilation).**
   ([P3][P3b].) Precompute per-rule cell/pointer reuse (Match scores) once;
   workers execute bounded-footprint commits. Attacks the 15202-tiny-commits
   disease at the commit level.
4. **Batch/coarsen: larger-RHS, sparsely-connected rules; heap discipline;
   per-worker deques + stealing.** ([P1] Tables 1–3 + [P6] frame.) Kahl shows
   ultrafine grain + GC dominate and heap sizing is first-order; stealing only
   helps once independent width exists. No Mitos scaling claim without
   demonstrating width first (available-parallelism lesson [G1]).
5. **GPU: id-indexed representation + interface-adjacent communication +
   atomics/scan for variable RHS; bulk phases ONLY for proven-wide
   workloads.** ([G1] §4.2 + measurements.) Mitos's frontier-311/6631-peak-2
   profile predicts Jiresch's outcome (interaction <0.1%, communication
   dominates) unless width is proven first. Vulkan portability needs its own
   memory-model proof; CUDA evidence does not transfer ([G3]).
6. **Compile nominal dispatch/deep matching via conservative nested→flat
   translation with disjointness proof.** ([S2] Props 3.9/4.5.) Moves work
   into local rules instead of coordinator traversal.
7. **Cost accounting in sized/scheduled-type vocabulary; never rewrites/sec.**
   ([G2] + [C1] + DR-08.) Report input sizes, widths, allocations/peak,
   claims/retries, transfers/dispatches/host-waits, cold/warm separately.

## 8. What is NOT transferable (explicit non-goals)

- HVM ultra-eagerness / global substitution / full-cloning (unsound + breaks
  effects/affinity/quotas; violates Delta §4 order).
- Blanket "perfect confluence ⇒ lock-free parallelism" (confluence ≠ mutation
  safety; DR-03 footprint discipline stays).
- β-count/parallel-β-count as cost or speedup proof ([C1][C4]).
- Jiresch sort-based communication, CUDA/Thrust specifics, HVM MIPS peaks,
  Kahl thread-per-redex — all either diagnosed bottlenecks or non-portable
  demos.
- Erasure/speculation of effectful or resource-bearing work
  (INV-EFFECT/INV-RESOURCE; Delta §4 erasure ordering).

## 9. Access log (exact)

READ FULL/PARTIAL (cite with section/page precision):
- Salvadori 2505.20314v4: full 9pp, §§1–5 + refs (§0).
- Lafont "Introduction to interaction nets" 1998 (author-primary PS converted via gs ps2ascii, 306 cleaned lines, prose intact / figures lost): full intro-paper read [F1]. POPL'90 itself stays METADATA-ONLY for theorem text.
- Lafont "Interaction Combinators" I&C 137(1) 1997 (author-primary PS converted, 1305 cleaned lines, PARTIAL — mid-file gs error, figures/symbols degraded): abstract/intro/§1 defs/Prop-1 diamond sketch/universality/Prop-7 2-translation/closing honesty passages [F2].
- Lafont homepage + publications page: read (exact primary URLs + bibliography placement verified).
- Jiresch 1404.0076: full 13pp, §§1–5 + refs + Figs/Tables (Ackermann-scoped <0.1% correction noted).
- Kahl 1504.02603: §§1–6 + Tables 1–3 (pp 1–15 of 15pp extraction).
ABSTRACT-ONLY (Crossref-verified, cite abstract sentences only):
- Lawall & Mairson 1996 "Optimality and inefficiency: what isn't a cost model of the lambda calculus?", SIGPLAN Notices 31(6) pp 92–101, DOI 10.1145/232629.232639 [C4a]. ACM PDFs 403 on both DOI variants (Main-confirmed); Brandeis author page cert-expired.
READ (peer-reviewed, converted from official author PDF; full third-party copies at /tmp/cache/, not in repo):
- Asperti & Mairson POPL'98 "Parallel beta reduction is not elementary recursive", DOI 10.1145/268946.268971; journal I&C 170(1) 2001 pp 49–80, DOI 10.1006/inco.2001.2869 [C4b]. 1,800,685 bytes, 13pp; first 655 kB fetch truncated (xref-broken), retry complete; symbol OCR noise noted, theorem structure verified. Brandeis Esploro record HEAD 200.
METADATA-ONLY (do not cite beyond abstract/citation):
- Lamping90, GAL92, AG98, OL04, Kat90, Lévy78/80, Wad71, BKKS87,
- Pinto01 (+FOSSACS00/TLCA01): Minho bitstream 502×3 + DSpace API 502, author homepage read, STOPPED — alternatives exhausted.
- Banach–Papadopoulos97, Fernandez–Mackie99,
- HMS10, Sinot06, Pinto03, Blumofe–Leiserson94/99, Mackie–Sato ECEASST-2205
- (PDF failed), Accattoli call-by-need 2107.06591 (abstract), HVM2 paper
- (binary; via Main reads, not this file).

Paraphrase with small quotes/citations only; no full-paper redistribution.
