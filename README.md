# Mitos

Mitos is a small typed expression language implemented in C3. Computation runs on executable Delta nets; MIR specializes eligible local net reductions.

## Runtime direction and architecture advisor

**Implemented today:** source lowering produces typed compile-time IR and a `DeltaExecutableImage` of finite graph templates, signatures, and practical operations. `DeltaNetExecution` instantiates and reduces that graph directly. Serial execution, CPU scheduling, native specialization, REPL, and source-free AOT share these net semantics; there is no recursive source-node evaluator or result-reification execution path.

**Target:** the canonical [Delta runtime roadmap](docs/DELTA_RUNTIME_PLAN.md) governs the next runtime work: ordinary Mitos source → sharing-preserving executable Delta nets → serial reference, automatic parallel CPU, and capability-validated Vulkan-compute evaluation. This means evaluating the nets themselves, not merely a CPU evaluator calling opaque Vulkan FFI, limiting parallelism to explicit roots, or cloning the whole program for each spread alternative. Native code and SPIR-V net-region specialization must preserve Delta sharing rules, polarity, levels, origins, eager spread/gather, and deterministic effects/errors. Foreign libraries and tuned ML kernels are complementary leaf operations, not substitutes for this execution backend.

The read-only `MitosArchitecture` advisor is declared in root [`WATCHDOG.yml`](WATCHDOG.yml), with project advisor enablement in [`.omp/config.yml`](.omp/config.yml). Use `/advisor status` to discover the active session state and `/advisor on` to enable it when needed; repository configuration alone does not promise that an already-running session has refreshed its roster.

**Native interoperability:** graph-attached host ABI **3.0** describes observation order, reentrancy, affinity, conflicts, callbacks, and ownership. Default bindings remain ordered. Only an explicit positive binding contract permits speculative foreign-call preparation; operation names do not imply purity. Ordered native I/O must remain ordered at its external observation boundary, not merely in returned results.

## Build

```sh
c3c build
```

The executable is `build/mitos`. MIR is vendored under `lib/mir`; its generated kernels replace eligible checked graph reductions, not the graph executor.

For optimized execution with contracts and bounds checks retained:

```sh
c3c build mitos -O2 --safe=yes --single-module=yes
```

Single-module compilation exposes checked arena accessors to cross-module
inlining. The default build remains unoptimized for development; neither build
selects another evaluator or weakens Mitos result/ownership contracts.

Build the complete Vulkan kernel module with Vulkan SDK tools installed:

```sh
python3 tools/build_delta_shader.py -o build/delta_net.spv
build/mitos vulkan examples/iteration.mitos build/delta_net.spv
```

The builder compiles and validates one complete persistent reducer before
publishing the indexed ABI **4**, scheduler ABI **1** module. Rebuild older
modules; a mismatched scheduler descriptor fails before buffer binding or device
execution. Vulkan requires a supported Vulkan 1.2 device with `shaderInt64` and
at least 26,956 bytes of compute shared memory; preflight rejects lower limits.
One execution retains its device, pipeline, and reusable command buffer across
native host boundaries. One 32-lane workgroup runs bounded scheduling cycles;
workgroup and Vulkan barriers publish rewrites. A touched-claim log and eraser
index avoid repeated whole-graph bookkeeping; saturation uses a complete scan.
After a complete empty frontier scan, up to 15 serial reductions amortize the next
discovery. This delay resets at submission boundaries; queued waves are not delayed.
Graph buffers prefer CPU-cached host-visible memory. Noncoherent mappings use
explicit upload/readback visibility and atom-aligned control updates; cancellation
preserves host-written state before final invalidation.
Device failure never switches to CPU interpretation.

## Modules and ordered iteration

Local libraries declare `module Name` and mark public declarations with `export`.
Consumers use `import "relative.mitos" as library` and qualified names such as
`library.answer()`. Private helpers remain private; aliases do not change nominal
identity. See [`examples/modules/main.mitos`](examples/modules/main.mitos).

```mitos
main() of I64:
  values := arrayOf(I64, 20, 22)
  forEach value in values:
    value + 1
  end
  at(values, 0) + at(values, 1)
end
```

`forEach` visits the array in order, discards body results, and returns Unit.
It does not mutate `values`. `arrayOf(Type)` makes a typed empty array;
`length(values)` and zero-based, bounds-checked `at(values, index)` provide access.
The callable form is `forEach(values, do(value): BODY end)`. Use `gather`
explicitly before iterating a Spread.

Ordered iteration, lexical handlers, State, affine Cells, and suspension use the same
graph rules in `run`, `jit`, REPL, and `aot-run`. Native specialization is local:
an unspecialized iteration or effect remains a graph operation rather than selecting
a second evaluator. [`examples/iteration.mitos`](examples/iteration.mitos)
demonstrates ordered Console output.

## Command line

```text
build/mitos run FILE [--threads N]
build/mitos jit FILE
build/mitos vulkan FILE KERNELS
build/mitos check FILE
build/mitos eval SOURCE
build/mitos repl
build/mitos aot FILE OUTPUT
build/mitos aot-run ARTIFACT
```

- `run` parses and validates a `.mitos` program, compiles executable Delta nets, and reduces them. `--threads 1` selects the serial reference; the default discovers CPU capacity, and explicit counts bound CPU workers.
- `jit` uses the same executor with MIR-generated kernels attached to eligible scalar primitive redexes. Graph ownership, sharing, result checks, effects, and errors remain authoritative; unsupported regions continue as net reductions, without recompiling or replaying source.
- `vulkan` compiles ordinary source to the same executable nets and reduces a validated indexed graph on the device. `KERNELS` is the trusted module from `tools/build_delta_shader.py`; external effects use the graph-attached host service.
- `check` parses, validates, and lowers a program without executing it.
- `eval` wraps one source expression in `main()` and runs the resulting Delta image.
- `repl` retains declarations, bindings, effects, and methods. Each successful entry reparses retained source and compiles a fresh executable net image. Same-name, same-arity, same-parameter-signature method replacement advances that generic's epoch; the next applicable graph call observes it.
- `aot FILE OUTPUT` atomically writes portable AOT **6.0** over Delta schema **6.0**. A fixed little-endian header carries container versions, header length, and checked artifact length. The manifest is first; all 10 current records are required ascending singletons with checked payload lengths.
- The artifact persists canonical identities and owners, generic coherence, types and copy policies, constructors, primitives, effects, source spans, capabilities, and executable graph templates/signatures/operations. Source contents and compile-time expression nodes are not embedded. Runtime pointers, callbacks, registries, live resources, borrowed views, and authority tokens are never serialized.
- `aot-run ARTIFACT` validates and executes those graph templates without source files. Container **6.0** and schema major **6** are required; supported higher schema minors negotiate capabilities and records. Unknown optional records skip by checked length; unknown required, missing, duplicate, misflagged, out-of-order, or incoherent records fail closed. There is no legacy evaluator decoder, helper ABI, or compatibility execution path.

`run` accepts simultaneous `parallel` bindings and uses `--threads N` to bound parallel work while preserving source-order joins and deterministic error precedence. Thread counts must be from 1 through 256. Source input is limited to 16 MiB; decoded string literals are limited to 1 MiB; and AOT artifacts are limited to 64 MiB. Before allocating decoded collections, the AOT reader proves structural bounds using checked lengths, count ceilings, bounded record readers, and one cumulative allocation budget. After reconstruction it validates all semantic identities, owners, rows, layouts, local-ID mappings, and graph references before execution.

External `Console` and `IO` operations require explicit compatible host bindings; missing bindings or mismatched signatures produce deterministic diagnostics. `DELTA_HOST_READY` and `DELTA_HOST_FAIL` finish a call; retained completion uses `DELTA_HOST_SUSPEND`, authenticated request tokens, and the required `SUSPENSION` capability. The bounded host service never lets native workers mutate the graph. All public graph routes enroll ordered `Console.print`. One-shot handlers may abort without `resume`; multi-shot handlers may resume repeatedly, with source-order observation and result precedence.

`handle COMPUTATION with state := INITIAL:` provides lexical logical state without mutable language bindings. Stateful operation clauses resume with `resumeWithState(value, next_state)`, committing that explicit next state; stateless clauses use `resume(value)`. Every multi-shot path receives its explicit immutable snapshot, abort commits nothing, and nested handlers select the nearest boundary. [`examples/state.mitos`](examples/state.mitos) returns both result and final state as a nominal value.

`Cell of T` is opaque and affine; only its privileged `Cells of T` adapter creates live cells. A live cell owns a runtime-local authenticated generation-bearing authority and a graph-owned resource root. Checked `create`, `read`, `write`, and consuming `freeze` never expose addresses or serialize live state. Constructor/array embedding, spreads, multi-shot capture, host crossing, final-result escape, and shared capture by simultaneous parallel roots are rejected. Independently created branch-local cells may be frozen before returning. `:=` remains immutable definition syntax; there is no reassignment, mutable field, `SharedCell`, lock, transaction, or mutation operator.

A spread carries alternatives through shared computation: references to the same spread stay aligned, while independent spreads combine. `spread(a, b, ...)` is nonempty and eager. Its recursively flattened alternatives must share one concrete runtime `TypeId`, and it produces `Spread of T`. Operations, constructors, generic calls, lambdas/applications, and matches lift over compatible alternatives. Repeated uses of the same source origin correlate their branch indexes; distinct origins form a lexicographic Cartesian product ordered by origin encounter and branch position. Effect operations remain explicit branch boundaries: use `spread(Effect.op(a), Effect.op(b))` rather than passing a spread as one scalar effect argument. Ungathered values format as `spread(a, b)`. `gather(value)` strictly requires a spread and preserves its ordered individual results in an `Array of T`, formatted `[a, b]`.

The physical boundary is an observable, origin-marked core `REPLICATOR`: its principal port is `PARENT` and its auxiliaries are `CHILD`. Spreads introduce no separate core agent; practical spread/gather and array operations expose and read back the marked replicator without introducing a second sharing calculus. See [Delta nets](docs/DELTA_NETS.md) for the calculus and runtime boundary.

Diagnostics go to stderr. Method errors print the concrete argument tuple and ambiguity candidates; type assertions print the actual and required types with their source span. Reflected values use canonical nominal syntax—`typeOf(42)` prints `Type of I64`. Successful `run`, `jit`, `eval`, and `aot-run` invocations print the resulting value; `Console` effects may emit additional output during execution.

The AOT output is a portable source-free Delta artifact, **not a native executable, object file, or linkable library**. Imported source files are unnecessary after validation and graph reconstruction. Package/network resolution and cross-artifact linking are not supported. Full cross-backend coverage, automatic CPU scaling, and Vulkan performance acceptance remain governed by the runtime roadmap, not implied by the presence of backend code.

```sh
./build/mitos check examples/typed_dispatch.mitos
./build/mitos run examples/typed_dispatch.mitos
./build/mitos jit examples/typed_dispatch.mitos
# 42

./build/mitos run examples/effects_abort.mitos
./build/mitos jit examples/effects_abort.mitos
# 42

./build/mitos run examples/effects.mitos
# 42

./build/mitos run examples/effects_parallel.mitos --threads 2
# 42

./build/mitos run examples/state.mitos
# StateResult(6, 5)

./build/mitos aot examples/state.mitos /tmp/state.mita
./build/mitos aot-run /tmp/state.mita
# StateResult(6, 5)

./build/mitos run examples/cells.mitos
# 84

./build/mitos aot examples/cells.mitos /tmp/cells.mita
./build/mitos aot-run /tmp/cells.mita
# 84

./build/mitos run examples/spread.mitos
./build/mitos jit examples/spread.mitos
# [Pair(2, 11), Pair(2, 21), Pair(4, 12), Pair(4, 22)]

./build/mitos aot examples/spread.mitos /tmp/spread.mita
./build/mitos aot-run /tmp/spread.mita
# [Pair(2, 11), Pair(2, 21), Pair(4, 12), Pair(4, 22)]

./build/mitos aot examples/effects_abort.mitos /tmp/effects-abort.mita
./build/mitos aot-run /tmp/effects-abort.mita
# 42

printf 'effect Abort:\n  abort(message of String) of I64\nend\nx of I64 := handle Abort.abort("cancelled") + 1:\n  Abort.abort(message of String): 42\n  return(value of I64): value\nend\nx\n:quit\n' | ./build/mitos repl
# 42
# 42

./build/mitos eval "20 + 22"
# 42
```

This smoke matrix covers nominal/parametric specificity and `typeOf`, deterministic one-shot abort with continuation erasure, immutable State snapshots, affine Cell lifecycle, multi-shot resumption, parallel effect scheduling, and same-origin correlation plus distinct-origin Cartesian combinations of spreads across the supported run/REPL/JIT/AOT boundaries.

## Assurance

The assurance stack is intentionally contained: one Python/Hypothesis harness,
one AFL++ launcher, and one C3 sanitizer launcher. The Python harness runs each
CLI invocation in a separate process, compares generic/JIT/AOT results, and
shrinks stateful action sequences while retaining failing inputs and artifacts.
Generated cases cover arithmetic, one-shot/multi-shot/parallel effects,
storage-backed String/Array/constructor values, and REPL sessions with
declarations, bindings, `:clear`, and `:quit`. Parallel cases replay generic
execution twice per selected worker count. Each stateful campaign first runs one
mandatory lifecycle sequence for every generated family, then lets Hypothesis
shrink and explore additional check/backend/REPL/AOT actions; those sequences
interleave check, backend execution, REPL sessions, AOT creation/recreation/
execution, and bounded artifact mutation. The harness does not claim direct
`StorageHandle` coverage because that internal API has no public CLI boundary.
Use `--verbose` with `stateful` to print the mandatory family-coverage list.

```sh
python3 -m venv .venv
.venv/bin/pip install -r tools/fuzz/requirements.txt
scripts/run-assurance.sh

.venv/bin/python tools/fuzz/mitos_fuzz.py differential --max-examples 100
.venv/bin/python tools/fuzz/mitos_fuzz.py stateful --max-examples 50 --steps 20

c3c build
tools/fuzz/run_afl.sh source --duration 3600 -o /tmp/mitos-afl-source
tools/fuzz/run_afl.sh aot --duration 3600 -o /tmp/mitos-afl-aot

scripts/run-sanitizers.sh address
scripts/run-sanitizers.sh memory
scripts/run-sanitizers.sh thread
```

When targeting an AddressSanitizer executable with the Python harness, pass
`--no-memory-limit`; the ordinary POSIX `RLIMIT_AS` default prevents ASan from
reserving its shadow address range. Timeout, process cleanup, output bounds, and
core-dump suppression remain active in this mode.

The smoke runner builds `mitos`, runs the full C3 regression suite, and then
executes bounded differential and stateful campaigns. Override its defaults
with `MITOS_FUZZ_MAX_EXAMPLES`, `MITOS_FUZZ_STEPS`, `MITOS_FUZZ_TIMEOUT`,
`MITOS_FUZZ_WORKERS`, `MITOS_FUZZ_SEED`, and
`MITOS_FUZZ_STATEFUL_SEED`; use `MITOS_FUZZ_FAILURE_DIR` to retain failures
outside the system temporary directory.

GitHub Actions runs the same smoke runner from
`.github/workflows/assurance.yml`. The workflow provisions and verifies the
pinned C3 0.8.2 Linux compiler, installs the pinned Hypothesis dependency,
uses explicit bounded campaign settings, uploads retained fuzz failures when a
check fails, and runs the address-sanitizer smoke matrix. AFL++ and
memory/thread sanitizer campaigns remain separate commands because they
require longer runtimes or additional host toolchains.

The AFL launcher uses AFL++ QEMU mode by default because native C3 AFL
instrumentation is not assumed. It retains campaign output and refuses to
overwrite an existing campaign. Memory mode selects an installed Clang with
the MemorySanitizer runtime, compiles the MIR backend and bridge with MSan,
and runs the full C3 regression suite; set `MITOS_MEMORY_CC` when automatic
selection is not suitable. Thread mode compiles the MIR backend and bridge
with TSan, uses pthread-backed POSIX worker synchronization, and runs the full
C3 regression suite; generated MIR machine code remains outside the direct
TSan instrumentation claim.

The sanitizer launcher requires GNU coreutils `timeout` and uses no virtual
memory limit because sanitizer shadow mappings need a large address space.

## Language

A Mitos program contains enums and named functions and defines a zero-argument `main()`. Definitions use `:=`, calls and function declarations always use parentheses, and every block ends in its result expression. `match` is the only branching construct. A `parallel` block declares two or more simultaneous bindings and then computes a result after all bindings finish. `spread` expresses deterministic alternatives; `gather` is the explicit observable boundary that returns their ordered array.

```mitos
enum Choice:
  Left(value)
  Right(value)
end

unwrap(choice):
  match choice:
    Left(value): value
    Right(value): value
  end
end

main():
  parallel:
    left := unwrap(Left(20))
    right := unwrap(Right(22))
    left + right
  end
end
```

This unannotated example runs with `run`. MIR currently rejects its match results
as operands of integer arithmetic because they are not known as concrete `I64`s;
`jit` and MIR-selected `aot-run` report that limitation rather than falling back.
Declaring both variant payloads `value of I64` and `unwrap(choice of Choice) of I64`
provides the concrete contracts for this example's native path.

See [`mitos_syntax.md`](mitos_syntax.md) for the complete grammar and semantics.
