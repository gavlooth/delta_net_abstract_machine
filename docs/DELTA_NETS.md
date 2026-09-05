# Delta nets: theory and runtime boundaries

This is the repository's reference for the lambda-calculus basis of **ΔK-nets**:
local interactions, explicit sharing, erasure, canonicalization, and readback.
The mathematical account follows Daniel Augusto Rizzi Salvadori's
[Δ-Nets paper, sections 2–4](https://arxiv.org/html/2505.20314v4).
It describes the paper's system, not a claim that every Mitos execution uses that
system or inherits its optimality results.

For language behavior, use [Mitos syntax](../mitos_syntax.md). For the executable
net backend destination and acceptance criteria, use the
[Delta runtime roadmap](DELTA_RUNTIME_PLAN.md). [README](../README.md) describes
current public execution routes.

## Theory, practical evaluation, and planned backends

These are distinct layers:

- **The mathematical ΔK system** translates unrestricted lambda terms to canonical
  nets, reduces them using interactions plus ordered canonicalization, and reads
  the resulting canonical net back to a lambda term.
- **The current practical Mitos evaluator** operates on source-free `DeltaProgram`
  nodes. In [mitos_typed_runtime.c3](../src/mitos_typed_runtime.c3),
  `run_typed_delta_program` invokes `typed_delta_evaluate`, which dispatches on
  node kinds and recursively evaluates inputs and bodies. Selected-root parallel
  evaluation is handled by `typed_delta_evaluate_parallel`. After obtaining a
  typed value, `typed_delta_finish_result` uses `typed_delta_reify_value` to build
  a result net and `readback_practical_root` to read it. Result reification is
  not evidence that the source computation ran as graph rewrites.
- **The planned executable-net backends** preserve sharing during source
  computation, with a serial reference reducer, automatic parallel CPU reduction,
  and Vulkan-compute reduction under one semantic contract. These runtime
  milestones remain unaccepted; the roadmap is their authority. Explicit parallel
  roots and opaque Vulkan foreign calls do not establish those capabilities.

Active graph machinery is separate from that distinction.
[net_model.c3](../src/net_model.c3) defines ports, polarity, interfaces, fans,
replicators, and practical agents.
[delta_translate.c3](../src/delta_translate.c3) materializes a `DeltaProgram` root
into generation-bearing slots and validates the net.
[reductions.c3](../src/reductions.c3) contains local interactions whose mutations
are coordinator-serialized.
[delta_readback.c3](../src/delta_readback.c3) provides practical result readback.
These are current code locations, not a proof that Mitos implements the complete
lambda-net normalization algorithm below.

## Lambda terms and explicit sharing

A lambda term is a variable `x`, an abstraction `λx.M`, or an application `M N`.
Application associates to the left: `f x y` means `(f x) y`. An abstraction's body
extends to the right: `λx.x y` means `λx.(x y)`.

The central computation rule is capture-avoiding β-reduction:

```text
(λx.M) N → M[x := N]
```

The full **λK-calculus** permits a bound variable to occur zero, one, or many
times. Its linear restriction permits exactly one occurrence; the affine
restriction permits at most one; the relevant restriction permits at least one.
ΔK-nets support both erasure and sharing, as unrestricted terms require.

A tree representation can duplicate a reducible expression when substituting an
argument. Interior graph sharing instead allows parts of a function to remain
shared while other parts are replicated. The question is not merely whether two
pointers refer to the same object, but which sharing contexts may safely cancel
or commute when they meet.

An **interaction net** is a graph of agents and wires. Each agent has one
principal port and an ordered family of auxiliary ports. A wire joining two
principal ports forms an **active pair**, on which a local interaction can act.

| Agent | Structure and role |
|---|---|
| Fan | Two auxiliaries; represents abstraction or application according to its position and polarity. Fan annihilation expresses β-reduction in translated lambda nets. |
| Eraser | No auxiliaries; expresses an unused value. |
| Replicator | An ordered family of auxiliaries with level metadata; expresses controlled sharing and replication. |

The three agents are not interchangeable. In particular, a fan's two auxiliaries
have opposite polarity, while a replicator's auxiliaries all have the same
polarity.

## Ports, polarity, and the interface

**Parent** and **child** classify endpoints relative to the term structure; they
are not a direction in which reductions execute. A proper net's wires always
join opposite polarities. Ports' local identities and their polarities are
separate facts.

| Fan reading | Principal | First auxiliary | Second auxiliary |
|---|---|---|---|
| Abstraction | Parent: abstraction result | Child: body | Parent: bound variable |
| Application | Child: function | Parent: application result | Child: argument |

![Abstraction and application readings of a fan](../diagrams/rendered/fan-readings.png)

The same fan shape has both readings; a root-based traversal determines which
one applies. Auxiliary order is agent-local, not a page-side coordinate. Fan
annihilation connects corresponding auxiliaries: body to application result,
and bound variable to argument. A crossing in a drawing is not an extra node.

![Root-to-child polarity traversal](../diagrams/rendered/polarity.png)

A canonical net has one non-agent **root** marking the whole term's result and
named non-agent interfaces for its free variables. These interfaces do not fire
interactions. The root anchors traversal and readback; free names distinguish
open terms such as `λx.y` and `λx.z`. Allocation order cannot substitute for this
semantic interface.

All canonical replicators are unpaired **fan-ins**. Reduction can also produce
**fan-outs**:

| Orientation | Principal | Auxiliaries |
|---|---|---|
| Fan-in | Child | Parent |
| Fan-out | Parent | Child |

![Replicator orientations](../diagrams/rendered/replicators.png)

Fan–replicator commutation produces one fan-in and one fan-out. Consequently,
copying a replicator's level metadata does not mean blindly retaining its old
port polarities. Each result has the polarity required by its orientation.

## Levels and canonical translation

The paper uses absolute levels:

- The outermost term has level zero.
- An abstraction's body has the abstraction's level.
- An application's function has the application's level; its argument has one
  greater level.
- A binder's replicator has one greater level than the abstraction.
- For occurrence `i`, `delta[i] = occurrence_level[i] - replicator_level`.

A replicator therefore has a non-negative level and an **ordered vector of
signed deltas**. Reordering auxiliaries without their deltas changes meaning.
For example, an abstraction at level zero using its parameter once at level
zero has a level-one replicator with delta `-1`; a single use does not alone
justify replacing that replicator with a wire.

Canonical translation distinguishes these binder cases:

1. No occurrences: the abstraction's variable port connects to an eraser.
2. One occurrence with zero delta: a direct wire replaces the replicator.
3. Otherwise: an unpaired replicator connects the variable port to the ordered
   occurrence sites, including a single occurrence with nonzero delta.

Bound variables are wires into this binding structure, not independent variable
agents. Free variables retain named interfaces. De Bruijn indices are a useful
notation for binding identity: `λx.λy.x` becomes an abstraction containing an
abstraction whose body refers to index one, whereas the inner-bound occurrence
in `λx.λx.x` has index zero. This avoids confusing shadowing with free names.

Two replicators are equal when their levels, arities, and ordered delta vectors
agree. The paper's translated nets maintain additional invariants under which
equal levels suffice to identify equal replicators; that shortcut is not a
definition of equality for arbitrary graph data.

Pairing status is also meaningful. Canonical replicators start **unpaired**.
When an unpaired replicator interacts with a fan, both resulting replicators'
status becomes **unknown**. This records what can be established about pairing;
unknown does not mean known to be paired.

## Core interactions

The active wire is undirected: reversing its stored endpoints does not select
a different mathematical rule.

| Active pair | Result |
|---|---|
| Eraser–eraser | Both disappear. |
| Eraser–fan | Both disappear; an eraser is attached to each former fan auxiliary context. |
| Eraser–replicator | Both disappear; an eraser is attached to each former replicator auxiliary context. |
| Fan–fan | Both disappear; corresponding auxiliary contexts are spliced. |
| Fan–replicator | Two copies of the replicator and one fan per replicator auxiliary. |
| Equal replicator–replicator | Both disappear; corresponding auxiliaries connect. |
| Unequal replicator–replicator | The replicators commute through a Cartesian grid of copies. |

For unequal replicators `A` and `B` with levels `l < k`, let `A` have `p`
auxiliaries with deltas `d[i]`, and `B` have `q` auxiliaries. There is one replica
of `B` for each auxiliary of `A`, at level `k + d[i]`, and one unchanged-level
copy of `A` for each auxiliary of `B`. The two families connect in a `p × q`
grid, preserving corresponding auxiliary positions. The level adjustment is
why *replication* need not produce exact copies.

Signed delta arithmetic must still produce valid non-negative levels. A machine
representation additionally has finite bounds; unsigned wrapping does not
implement the mathematical rule.

The core interaction system has the one-step diamond property for independent
active pairs. This property alone does not establish a correct full ΔK reduction
strategy: canonicalization adds rules outside principal-to-principal interaction.
Nor does mathematical independence remove an implementation's obligations around
concurrent graph mutation and resource ownership.

## Canonicalization and erasure

A structurally proper graph need not be canonical or directly readable as a
lambda term. Canonicalization simplifies sharing and removes dead structure;
it is not an additional β-contraction.

**Unpaired merging.** Consecutive replicators in a replicator tree may merge
when they are known to be unpaired. If auxiliary `i` of unpaired `A` connects
to the principal of `B`, the paper supplies this sufficient local constraint
for establishing that `B` is also unpaired:

```text
0 ≤ level(B) - level(A) ≤ delta(A, i)
```

This is a safety condition, not merely an optimization hint. Merging as early
as the ordered strategy permits avoids commuting and copying sharing structure
that could instead have been composed.

**Unpaired decay.** Auxiliaries attached directly to erasers can be removed from
an unpaired replicator. If one auxiliary remains with zero delta, the replicator
is equivalent to a wire. The paper includes decay in erasure canonicalization
and also permits applying it lazily before a rule replicates the affected agent.

**Reachability erasure.** Traversal follows the rooted parent–child structure,
not arbitrary undirected connectivity. Unreachable nodes are erased, and wires
from retained structure into erased nodes acquire erasers. Unpaired decay is
part of this cleanup. Local eraser interactions alone cannot remove every dead
subnet: an eraser can reach an auxiliary port where no active pair exists.

Reachability erasure can occur during reduction to reduce space, and is required
at the end for the full system. Its interaction with order is visible in:

```text
(λx.y) Ω → y
Ω = (λx.x x) (λx.x x)
```

Normal order contracts the outer redex without reducing the discarded `Ω`.
Entering `Ω` first can diverge. Erasure therefore affects which work is needed,
not just which allocations survive.

## Reduction and readback are different operations

The paper's sequential strategy is **leftmost-outermost**, determined by the
rooted term structure rather than the order of stored wires. It ensures that
outer erasure and legal merging precede unnecessary work. The paper permits
earlier reduction of pairs proved to reach that position unchanged; this is
not permission to commute arbitrary unpaired sharing structures early.

For systems with sharing, normalization has two phases:

1. Apply core interactions and unpaired merging in leftmost-outermost order
   until no further phase-one reduction applies, with the prescribed decay.
2. Replace fan replication with **auxiliary fan replication**, equivalently
   treating each fan's first auxiliary as its principal for this phase. This
   eliminates fan-outs and brings fan-ins to abstraction-variable positions.

Final reachability erasure and decay produce a normal canonical ΔK-net.
Stopping merely because no original principal-port active pair exists does
not establish that result.

**Readback** reconstructs syntax from the canonical graph. From the root,
abstraction fans contribute binders and bodies; application fans contribute
function and argument terms; named interfaces contribute free variables; and
paths through the variable-sharing structure identify bound occurrences.
Readback does not itself perform the computation. De Bruijn representation
allows comparison modulo bound-variable renaming, while printed names must
avoid capturing free variables.

For a normalizing term `t`, the semantic relationship is:

```text
readback(normalize(translate(t))) ≡α beta_normal_form(t)
```

Here `≡α` ignores only bound-variable names. This states the lambda-net result
contract, not Mitos's evaluation order or effect semantics. It also separates
several claims that require different evidence: a valid graph, a correct local
rewrite, normalization to the right term, preservation of sharing, and an
optimality or runtime performance result. None follows solely from the name
“Delta,” from a serialized net image, or from a final value reified as a graph.

## Sources

- Daniel Augusto Rizzi Salvadori,
  [Δ-Nets: Interaction-Based System for Optimal Parallel λ-Reduction](https://arxiv.org/abs/2505.20314),
  especially [sections 2–4 of version 4](https://arxiv.org/html/2505.20314v4).
  The mathematical rules and algorithmic claims above refer to this presentation.
- [Author's interactive evaluator](https://deltanets.org/) and
  [project repository](https://github.com/danaugrs/deltanets): executable reference
  material, not evidence of Mitos backend completion.
