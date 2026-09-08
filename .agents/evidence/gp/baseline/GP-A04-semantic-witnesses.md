# GP-A04 — Semantic boundary witnesses (selected existing; exact symbol + expected output)

Plan ref: GP-A04. CORRECTION 2026-09-08: same-origin correlation was wrongly mapped to the
affine-duplicate rejection; affine-duplicate (status 7) is a SEPARATE Cell-ownership
adversary now listed only in GP-A05. Outcomes below are literal expected outputs from
in-tree sources, NOT rerun here.

| witness | exact path / test symbol | expected output / diagnostic |
|---|---|---|
| Same-origin correlation | test/runtime_contract_test.c3 `same_origin_tail_calls_preserve_correlation_and_result_failure` (L5745); inline source `choices := spread(1, 2); gather(walk(Next(Next(Zero())), shared) + shared)` | pass branch: `[2, 4]` (L5759); fail branch (bad dynamic type in Zero arm): DELTA_REDUCTION_RULE_ERROR via assert_net_and_native_failure |
| Independent-origins Cartesian | examples/spread.mitos (ebd7b439…): `shared := spread(1, 2); independent := spread(10, 20); gather(Pair(shared + shared, shared + independent))` | `[Pair(2, 11), Pair(2, 21), Pair(4, 12), Pair(4, 22)]` (file L11 comment); correlated first coordinate vs 4-combination second |
| Ordered gather | test/executable_net_test.c3 `closed_lambda_captures_keep_spread_correlation` (L44); inline `shared := spread(1, 2); action := do(delta): shared + delta end; gather(action(20) + action(20))` | `[42, 44]` — ordered array result (NOT a native-error case) |
| Recursion/closures | fixture .agents/evidence/cms6/sources/recursive-scale64-depth16.mitos (f2c830c1…): 64 `size(…depth-16…)` calls in main; .agents/evidence/cms6/validation-and-conclusion.json frozen_probe_matrix.expected_result | `64 values, each 16` across 16 routes, 0 semantic/resource mismatches (historical cms6 record, NOT rerun) |
| Nominal dispatch | test/runtime_contract_test.c3 `net_execution_preserves_nominal_widening_for_outer_dispatch` (L3270); examples/symbolic/missing_dispatch.mitos (102191ef…) | `"1"` (Dog classified after widen); positioned method error for missing dispatch per symbolic fixture |
| State | test/runtime_contract_test.c3 `state_and_cells_round_trip_aot` (L5155), State arm | `"41"` (get+state return) |
| Cells | same test, Cells arm (`Cells.create(42); Cells.freeze(cell)`) | `"42"` |
| Cell ownership (affine-duplicate → GP-A05) | test/runtime_contract_test.c3 `affine_cells_freeze_and_reject_implicit_replication` (L4924); cms5 cell-parallel-duplicate case | status 7 rejection — adversary, not correlation evidence |
| Errors | test/runtime_contract_test.c3 `assert_net_and_native_failure` (L365) / `assert_net_failure` (L399) applied to bad-typed sources (e.g. L3386 `"left" < "right"`); examples/symbolic/division_error.mitos (a3075a80…) | DELTA_REDUCTION_RULE_ERROR; positioned division error identical across routes (36-check symbolic app, plan §66-74) |
| AOT source-free | test/runtime_contract_test.c3 `state_and_cells_round_trip_aot` AOT path; /tmp/mitos-cms5/*.aot fixtures | `"41"`/`"42"` with sources deleted pre-load; cms5 42/50/74/170 outputs per aot matrix |

Work-count hygiene: beta/step/submission/round/peak figures in plan §§104-262 are
diagnostics attached to specific runs, never acceptance; identical output required, counts informational.
