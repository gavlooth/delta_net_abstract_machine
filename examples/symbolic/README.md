# Symbolic application and native embedding

This directory contains a small extensible symbolic library, an application, and a
separate host-embedding example. The files are ordinary Mitos source modules; the
checked-in `project.json` is only for building the C3 embedding executable in an
isolated local target.

## Pure application

Build the normal Mitos executable from the repository root, then run the application
through the serial, automatic CPU, and JIT routes:

```sh
c3c build mitos
./build/mitos run examples/symbolic/main.mitos --threads 1
./build/mitos run examples/symbolic/main.mitos --threads 4
./build/mitos jit examples/symbolic/main.mitos
```

The deterministic structured result is:

```text
SymbolicResult(1, \x40mitos\x3asource\x3asymbolic_core\x3aLit(9), \x40mitos\x3asource\x3asymbolic_core\x3aLit(3), [5, 6, 5, 5, -6], 4)
```

The source-qualified constructor spelling (`\x40mitos\x3asource\x3asymbolic_core\x3aLit`) is
part of the observable formatting. The fields are the nested evaluation, folded
addition, double-negation cleanup, approved dispatch results, and `8 / 2` result.

The negative fixtures retain independent failure paths:

```sh
./build/mitos run examples/symbolic/missing_dispatch.mitos --threads 1
./build/mitos run examples/symbolic/division_error.mitos --threads 1
```

The first reports a `MethodError` for the concrete `(Expr, NegExpr)` tuple. The
second reports division by zero at the operation in `core.mitos`. The throwaway
simplification-preservation check is equivalent to:

```mitos
core.eval(core.simplify(core.Div(core.Lit(1), core.Lit(0))))
```

and must still report division by zero at the imported `core.mitos` operation.

## Library boundary

`core.mitos` is the reusable base library. It owns `Expr` (`Lit`, `Add`, and `Div`)
and the exported `eval`, `simplify`, and `combine` generics. `neg.mitos` imports
that library, owns `NegExpr`, and contributes qualified methods to those existing
generics. The base source does not import or name `NegExpr`; a base-only consumer
can import a copy of `core.mitos` and use `core.simplify`/`core.eval` without the
extension.

Useful entrypoints are:

- `core.Lit`, `core.Add`, `core.Div`
- `core.eval(expr)`, `core.simplify(expr)`, and `core.combine(left, right)`
- `neg.Neg(expr)` and the qualified extension methods supplied by `neg.mitos`

## Isolated native embedding target

Build the retained embedding example without changing the root project:

```sh
c3c --path examples/symbolic \
  --build-dir /tmp/mitos-symbolic-c3-build \
  --output-dir /tmp/mitos-symbolic-c3-output \
  build symbolic-embedding

/tmp/mitos-symbolic-c3-output/symbolic-embedding \
  examples/symbolic/native_main.mitos serial
```

The executable accepts `serial`, `cpu`, `jit`, or `vulkan KERNELS`. Vulkan requires
a trusted SPIR-V module path and a device capable of running the current net shader:

```sh
/tmp/mitos-symbolic-c3-output/symbolic-embedding \
  examples/symbolic/native_main.mitos vulkan /absolute/path/to/delta_net.spv
```

`native.mitos` exports the one shared operation `native.IO.abs(I64) -> I64`.
`native_embedding.c3` binds only that imported operation, whose canonical effect
owner is `mitos:source:symbolic_native`, with zero effect parameters and an exact
I64 parameter/result contract. It also requires canonical symbol identity,
operation/effect owner equality, and an external host operation. The host contract
is pure, reentrant, any-worker, borrowed-call, with no callbacks and no resource
result. This is an embedding example, not a plugin loader or a general native
binding system.

The normal imported-native program prints `5` (`abs(1) + abs(-4)`). The minimum
fixture rejects signed I64 minimum before entering libc `llabs` and exits nonzero
with:

```sh
/tmp/mitos-symbolic-c3-output/symbolic-embedding \
  examples/symbolic/native_min_error.mitos serial
```

The same source/operation must be exercised independently on CPU, JIT, and actual
Vulkan routes. A same-shaped local effect owner or a parameterized `IO` effect is
rejected before any host binding is registered. No timing, overlap, or performance
claim is implied by these examples.
