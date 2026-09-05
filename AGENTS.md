# Mitos repository direction

## Authority and scope

- The user's current explicit instructions take precedence over recorded project decisions. Do not silently reinterpret or weaken an approved goal; record an explicitly approved change in the canonical plan.
- `docs/DELTA_RUNTIME_PLAN.md` is the canonical Mitos execution roadmap. Before runtime, compiler, scheduling, Vulkan, or FFI work, read its current-state section, invariants, and relevant milestone. Identify the milestone and acceptance evidence in the work plan.
- `mitos_syntax.md` defines the current language surface. `tasks/prd-mitos-typed-delta.md` records existing language/IR contracts; historical checked stories do not prove completion of the new backend roadmap.
- `.agents/SESSION_REPORT.md` is chronological evidence and decision history, not a competing roadmap. Later explicit corrections supersede earlier proposals. `.agents/PLAN.md` is an unrelated Neovim/Jujutsu plan: preserve it and do not use it to direct Mitos work.
- Older Delta guides explain the calculus but are not current implementation-status or milestone authorities.

## Architecture that must not drift

The target is ordinary Mitos source lowered to sharing-preserving executable Delta nets, evaluated by a serial reference, an automatically parallel CPU backend, and a Vulkan-compute backend.

- An owned `DeltaProgram` image is not by itself evidence of net-native execution. The existing recursive practical evaluator and result reification are current implementation facts, not fulfillment of the target.
- Vulkan FFI calls or handwritten leaf shaders alone do not satisfy the Vulkan evaluation milestone. Delta reduction, sharing, and spread propagation must execute on the selected backend.
- Ordinary independent reductions must be schedulable without explicit `parallel` blocks. Do not restrict automatic parallelism to declared parallel roots.
- Preserve the Delta sharing discipline, polarity, levels, marked replicator origins, branch assignments, and phase boundaries. Do not clone an entire program per spread alternative or pre-enumerate alternatives on the host as a substitute for shared device evaluation.
- `spread(...)`, `gather(...)`, and `Spread of T` are the canonical vocabulary. Preserve eagerness, concrete-type homogeneity, same-origin correlation, independent Cartesian combinations, ordered gathering, and deterministic observable effects/errors.
- A declared result such as `of I64` is a contract, not `Any`. The planned contract repair rejects known contradictory results during validation and enforces dynamically determined results at return boundaries. This is not authorization for a general static type checker. Do not claim the early repair is implemented without executable evidence.
- FFI and optimized native/SPIR-V kernels are complementary operations. An opaque foreign function does not expose its internal evaluation to Delta. Specialization must preserve observable semantics and sharing obligations; no silent fallback, alternate surface evaluator, or independently defined language semantics.
- General FFI is not Vulkan-only. Independent non-Vulkan native calls must become automatically schedulable in parallel under explicit purity/effect, dependency/aliasing, reentrancy/affinity, and ownership contracts. This is parallelism between calls, not automatic parallelization inside opaque C; do not defer it until Vulkan or require explicit parallel blocks.
- Unknown foreign contracts remain conservatively ordered/nonconcurrent. Thread safety or disjoint buffers alone do not authorize effect reordering. Buffering results cannot undo reordered native I/O; retain resources until in-flight work and callbacks retire.
- Classical spreads are not coherent quantum states. No amplitudes, measurement, or quantum cloning semantics are implied by this roadmap.

## Implementation and evidence

- Treat the canonical roadmap as a target, not completed functionality. A pure arithmetic vertical slice is a milestone, not completion of the full Mitos backend. Keep every unsupported construct/capability explicit and tracked.
- For concurrent rewriting, validate claims, shared-boundary rewiring, publication, reclamation, and resource bounds. Thread-safe queues alone do not make graph mutation safe.
- Foreign/GPU resource cleanup must account for in-flight work; erasure cannot free a resource still used by submitted work or replay an already-issued effect.
- Distinguish correctness, preserved sharing, concurrency, and wall-clock performance. Report work/rewrite counts and graph/memory growth alongside timings. GPU occupancy, a successful build, or Bend/HVM examples do not prove Mitos speedup or optimality.
- Match verification to the changed path: actual Mitos programs, serial/CPU/Vulkan comparison where implemented, race/resource checks, and explicit negative cases. Never report unavailable backends as passing.
- Use the existing assurance entrypoint `scripts/run-assurance.sh` for applicable runtime changes; its build, regression, and bounded fuzz results are not substitutes for new-backend execution evidence.
- Do not create another plan or duplicate implementation solely to avoid the canonical roadmap. Prefer refactoring around demonstrated semantic and ownership boundaries.

## Repository advisor

`WATCHDOG.yml` declares the read-only `MitosArchitecture` advisor. `.omp/config.yml` enables the advisor subsystem for this project; model choice follows the harness's advisor-role resolution rather than a repo-pinned provider.

Use `/advisor status` to inspect activation and `/advisor on` if disabled for a session. A new session loads the project configuration; after live configuration changes, reload the configuration or restart the session before assuming the new roster is active. Advisors are not task-agent peers and cannot be addressed through hub messaging.

Advisor notes are evidence-backed review guidance, not authorization to change the user's goal. The advisor should identify concrete drift and the smallest correction, not block legitimate staged implementation, refactoring, or semantics-preserving specialization.
