# Symbolic application and native embedding

This directory contains a small extensible symbolic library, an application, and a
separate host-embedding example. The `.mitos` files are ordinary source modules.
`project.json` exists only to build the isolated C3 embedding executable.

## Pure application

Build the Mitos executable from the repository root, then run the application through
the serial, automatic CPU, and JIT routes:

```sh
c3c build mitos
./build/mitos run examples/symbolic/main.mitos --threads 1
./build/mitos run examples/symbolic/main.mitos --threads 4
./build/mitos jit examples/symbolic/main.mitos
```

The deterministic structured result is:

```text
SymbolicResult(1, \x40mitos\x3asource\x3asymbolic_core\x3aLit(9), \x40mitos\x3asource\x3asymbolic_core\x3aLit(3), 14, [5, 6, 5, 5, -6], 4)
```

The source-qualified constructor spelling
(`\x40mitos\x3asource\x3asymbolic_core\x3aLit`) is observable formatting. The fields
are nested evaluation, folded addition, double-negation cleanup, batch total 14,
approved dispatch results, and the `8 / 2` result. The batch is an `Array of Expr`
whose roots are `Add`, `Div`, and `Lit`; the `Add` contains a nested independently
owned `Neg`, so batch evaluation exercises extension dispatch without weakening the
array's concrete element contract.

The negative fixtures retain independent failure paths:

```sh
./build/mitos run examples/symbolic/missing_dispatch.mitos --threads 1
./build/mitos run examples/symbolic/division_error.mitos --threads 1
```

The first exits 1 with a `MethodError` for the concrete `(Expr, NegExpr)` tuple. The
second exits 1 with `division by zero` at the `Div` evaluation in `core.mitos` line
16. Simplification does not erase that failure; the maintained behavior is equivalent
to:

```mitos
core.eval(core.simplify(core.Div(core.Lit(1), core.Lit(0))))
```

## Library boundary

`collections.mitos` exports one application-led collection operation:

```mitos
foldLeft(items of Array of T, initial of U, combine of Function) of U
```

It visits items in source order and threads immutable State snapshots through a
private non-parameterized `Fold` effect. An empty array returns `initial` without
invoking `combine`. Element type `T` and accumulator type `U` are independent. The
private `sameAccumulator(value of U, previous of U)` helper uses repeated-`U` generic
dispatch to reject a callback result whose concrete type differs from the current
accumulator. The implementation makes no generic-effect-instance inference claim and
adds no host/native contract.

`core.mitos` imports `collections.mitos`, owns `Expr` (`Lit`, `Add`, and `Div`), and
exports the `eval`, `simplify`, `sumEvaluations`, and `combine` generics.
`sumEvaluations(Array of Expr)` delegates every element to the existing `eval`; it is
not a second evaluator. `neg.mitos` owns `NegExpr` and contributes qualified methods
only to `core.eval`, `core.simplify`, and `core.combine`. It does not extend
`sumEvaluations`; nested `Neg` values in an `Expr` root reach the extension through
the existing `eval` dispatch. The base source never imports or names `NegExpr`.
A base-only consumer therefore copies/imports both `collections.mitos` and
`core.mitos`; it does not need `neg.mitos` unless it uses the extension.

Useful entrypoints are:

- `collections.foldLeft(items, initial, combine)`
- `core.Lit`, `core.Add`, and `core.Div`
- `core.eval(expr)`, `core.simplify(expr)`, and `core.sumEvaluations(values)`
- `core.combine(left, right)`
- `neg.Neg(expr)` and the qualified extension methods supplied by `neg.mitos`

## Local bundles (CMS-2)

`scripts/package-symbolic.sh` publishes a verified local directory. It has no loader,
registry, network access, or archive format. The output path must not already exist,
even as an empty directory or symlink. The script stages in an owned temporary
directory beside the destination, verifies the relocated candidate, and publishes it
with a no-clobber move. It never recursively removes a requested output path.

A Mitos runtime is always required: the publisher uses it to create `main.aot`, and a
consumer supplies it explicitly as `MITOS_BIN` when checking the pure bundle. C3 is
required only when native code is actually built: during `binary` publication or a
`sources` bundle check. `none` mode does not require C3.
The `sources` publisher additionally uses Python 3's standard-library JSON parser to
account for every source declared by `project.json`; consumers of the completed
source bundle do not need Python. Native source builds need the ordinary platform C
toolchain and system headers used by `project.json` (including Vulkan headers on
Linux) plus the system `dl` library; these platform dependencies are not vendored.

```sh
# Pure Mitos sources plus AOT; no C3 compiler is needed.
MITOS_BIN="$PWD/build/mitos" \
  bash scripts/package-symbolic.sh \
  --output-dir /tmp/mitos-symbolic-none \
  --native none

# Platform-specific native binary plus relocated Mitos application sources.
MITOS_BIN="$PWD/build/mitos" MITOS_C3C=/path/to/c3c \
  bash scripts/package-symbolic.sh \
  --output-dir /tmp/mitos-symbolic-binary \
  --native binary

# Preserved-layout native source bundle; its check builds from the relocated copy.
MITOS_BIN="$PWD/build/mitos" MITOS_C3C=/path/to/c3c \
  bash scripts/package-symbolic.sh \
  --output-dir /tmp/mitos-symbolic-sources \
  --native sources
```

Every mode contains `pure/` with the nine maintained `.mitos` files, `main.aot`, and
`check-pure.sh`. The expected current contracts are AOT container 6.0 and Delta
schema 6.0; the manifest labels them as expectations, records the actual Mitos
producer path/hash and artifact hash, and publication is gated on that producer
accepting the artifact in an exact source-free run. The checks require the exact
`SymbolicResult` on serial, CPU4, and JIT; require both negative fixtures to exit
exactly 1 with their diagnostic families on those routes; and run the artifact after
its original four-file compiler source path and publisher stage have been retired,
from a temporary directory containing no `.mitos` files.

`binary` additionally contains `native/symbolic-embedding`, relocated app sources,
`check-native.sh`, and a recipe. `sources` contains `full/` with the source files
selected by `project.json`, the C bridge include closure, required shader header, MIR
C/header closure and license, MPC manifest/source/license, and the symbolic project.
`LICENSES/` always carries the Mitos license; both native modes additionally carry
the MIR MIT and MPC BSD notices required for binary redistribution. `sources` also
retains those notices beside the dependency sources.
Its `check-all.sh` performs a real isolated C3 build from that relocated tree, then
runs native checks. Repository metadata, tests, agent histories, editor state, and
unrelated project files are not copied.

The native checks require `native_main.mitos` to print `5` and
`native_min_error.mitos` to exit exactly 1 with the expected `IO.abs` diagnostic on
serial, CPU4, and JIT. To require actual Vulkan checks as well, explicitly identify a
trusted shader. A missing, unreadable, invalid, or unusable requested shader fails the
check; leaving the variable unset prints that Vulkan was not requested rather than a
false pass:

```sh
MITOS_BIN="$PWD/build/mitos" \
MITOS_VULKAN_SHADER=/absolute/trusted/path/delta_net.spv \
  bash /tmp/mitos-symbolic-binary/check-all.sh
```

`MANIFEST.txt` records expected format/ABI contracts, actual producer/artifact
identities, native mode, platform, C3 prerequisite, consumer commands, and a sorted
SHA-256 inventory. The host ABI 3.0 entry is an expected native contract, not a claim
derived from an overridden pure-artifact producer. The inventory identifies the
exact published bytes. Reproduction is established semantically by the functional
checks; timestamps, platform-native output, compiler details, and embedded source
origins mean this is not a byte-for-byte reproducible-build claim.

## Capability and resource matrix (2026-09-08)

The maintained CMS-3/4 checks and bounded CMS-5 evidence establish the following
current behavior. `pass` means exact result/diagnostic verification, not a timing
claim:

| Witness | Serial | CPU4 | JIT | Vulkan | Source-free AOT |
|---|---:|---:|---:|---:|---:|
| Maintained State and Cells examples | pass | pass | pass | pass | pass |
| Maintained `typed_dispatch` reflection (`42`) | pass | pass | pass | pass | pass |
| Cell inline/tail/non-tail 8/32/128 | 7/7 | 7/7 | 7/7 | 7/7 | 7/7 |
| Retained foreign tail 8/32/128 | 3/3 | 3/3 | 3/3 | 3/3 | not claimed |
| Cell per-step trace | 7/7 | 7/7 | 7/7 | status 4 bound | not applicable |
| Foreign-resource per-step trace | 3/3 | 3/3 | 3/3 | status 4 bound | not applicable |

The Vulkan trace negative is deliberate and exact: `max_steps=1`,
`max_nodes=2,000,000`, `max_metadata_bytes=268,435,456`, queue 256, and exported
growth 72 cannot publish the trace snapshot. Normal uninterrupted device executions
pass. Serial and Vulkan both reject duplicate cross-root affine ownership with status
7. `DeltaHostService` registered 256 foreign resources, rejected the next
registration, retained/released exactly 256, and rejected forged/duplicate release
tokens. This is not a saturated runtime authority-table test and no unlimited-capacity
claim is made.

The archived full Vulkan matrix predates removal of an audit-only dead authority
record. The final current-device witnesses use shader SHA-256
`383ed2158567f028ffc2cfd12e5669998ec834eca20372955ccdad3a5b14aa15`: the K8 Cell
case returns `42` with two ordered commits and no live holder/resource/alias; the K8
foreign case returns `42`, retires both requests, and performs exactly one final
release. Full commands and limits are in
[`CMS-5 evidence`](../../.agents/evidence/cms5/manifest.txt). This matrix verifies
minimal reflection, immutable State/affine Cells, and bounded resource correctness;
it makes no CPU/GPU performance or scaling claim.

## Native embedding

Build the checked-in embedding target without changing the root project:

```sh
c3c --path examples/symbolic \
  --build-dir /tmp/mitos-symbolic-c3-build \
  --output-dir /tmp/mitos-symbolic-c3-output \
  build symbolic-embedding

/tmp/mitos-symbolic-c3-output/symbolic-embedding \
  examples/symbolic/native_main.mitos serial
# 5
```

The executable accepts `serial`, `cpu`, `jit`, or `vulkan KERNELS`. Vulkan requires
an explicitly trusted SPIR-V module and a capable device:

```sh
/tmp/mitos-symbolic-c3-output/symbolic-embedding \
  examples/symbolic/native_main.mitos vulkan /absolute/path/to/delta_net.spv
```

`native.mitos` exports the one shared operation `native.IO.abs(I64) -> I64`.
`native_embedding.c3` binds only that imported operation, whose canonical effect owner
is `mitos:source:symbolic_native`, with zero effect parameters and exact I64
parameter/result contracts. It also requires canonical symbol identity,
operation/effect owner equality, and an external host operation. The host contract is
pure, reentrant, any-worker, borrowed-call, with no callbacks and no resource result.
The loaded directory may also contribute unrelated language-handled operations such
as private `symbolic_collections.Fold.step`; they do not weaken or consume the native
binding. The validator requires exactly one matching canonical `IO.abs`, not one
global operation.
This is an embedding example, not a plugin loader or a general native binding system.

The normal program prints `5` (`abs(1) + abs(-4)`). The minimum fixture rejects signed
I64 minimum before entering libc `llabs` and exits exactly 1:

```sh
/tmp/mitos-symbolic-c3-output/symbolic-embedding \
  examples/symbolic/native_min_error.mitos serial
```

Its diagnostic family is:

```text
IO.abs rejects I64 minimum before libc llabs
```

The same normal/minimum pair is checked independently on CPU and JIT, and on Vulkan
when an explicit trusted shader is supplied. A same-shaped local effect owner or a
parameterized `IO` effect is rejected before any host binding is registered. These
checks make no timing, overlap, scaling, or performance claim.
