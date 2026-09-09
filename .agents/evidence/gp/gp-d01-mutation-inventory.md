# GP-D01 runtime readiness mutation inventory (current-source snapshot)

Snapshot: 2026-09-09. This is a source inventory for future D implementation; D behavior is
not enabled. Host mutable-budget rows are deliberately held for owner refresh. This file
separates mutation operations from transaction publication and does not claim grep-count
coverage.

## Observer/transaction rule
A low-level write is not itself a committed notification. `connect`, `splice`, slot writes,
and staged `push`es are mutation operations; they are private intermediate when executed by
an uncommitted `DeltaNetStage`/effect plan. Publication boundaries are stage commit,
effect-plan commit, or the coordinator's committed reduction. Observer mutexes only serialize
legal observation; they are not readiness signals.

## Net arena API and direct writes
- `src/net_operations.c3:697-702` `connect`: pushes wire and directly writes both
  `Port.wire_id`; `760-787` `disconnect`: clears/removes connectivity. These are mutation
  operations; transaction visibility depends on caller/stage commit.
- `src/net_operations.c3:790-827` `destroy_node`: practical storage release, port/auxiliary
  destruction, payload accounting, practical drop, retirement and erase. Retirement/generation
  changes are committed only when caller has passed the transaction boundary.
- `src/net_operations.c3:525-560` `net_publish_eraser`: rebuild flag and eraser links. The
  flag is a committed next-quiescent traversal notification; do not publish it from private
  staging.
- Direct slot/reference writes: `src/net_operations.c3:697-702`; `src/reductions.c3:44-46,
  722-724,762-763,806-807,818-819`; `src/mitos_net_effects.c3:254-264` effect-plan wire
  writes. Direct fields bypass helper APIs and require transaction classification by caller.
- Arena identity changes are `push`, `claim`, `release_claim`, `retire_claimed`, and `erase`
  in `src/stable_slot_arena.c3`; node/port/wire/interface generations are not storage/type
  generations.

## Core reduction and practical callsites
- `src/reductions.c3:7-14` `erase_redex`: node retirement precedes wire/port erase.
  `44-47,723-724,763,807,819` rewrites slots and eraser work. `566-607` replicator
  expansion allocates pending rows, reserves, then marks its local commit boundary at 607.
  `744-766` practical-eraser storage retirement precedes graph rewrite; `782-821` practical
  pair retires both owners then rewrites. These are mutation families, not all notifications.
- `src/mitos_net_runtime.c3:583-650` demand; `652-852` call; `853-937` generic; `938-1080`
  match; `1378-1450` direct and wrapped rewrite. Each has `commit`-false preparation and
  commit-true mutation; call/template publication is later than private construction.
- Practical storage transfer/drop: `src/net_operations.c3:135-166` take storage,
  `224-289` retire/drop storage; `421-447` replicator footprint recomputation. Storage
  owner/authentication generations are separate from `NetRef` generations.

## Iteration, dispatch, JIT fast paths
- `src/mitos_net_iteration.c3:51-155` `delta_net_for_each_begin`, `157-238`
  `for_each_next`, `240-322` `join_begin`, `324-383` `auto_join`, `385-430` `join_wait`,
  `431-448` iteration dispatcher. Readiness changes include operation cursor/auxiliary
  rewrites, staged node creation, and commit-time splice; `commit=false` is preparation.
- Dispatch entry families are the runtime rules above plus `src/mitos_net_runtime.c3:1078-1210`
  dispatch/leaf orchestration and `1378-1450` rewrite wrappers; `prepare_leaf`/trusted
  preparation is metadata-only and must not publish graph changes.
- JIT: `src/mitos_jit.c3:145-148` `NetNativeContext.ready` is code/invalidated readiness,
  not graph generation; `210-276` native rewrite fast path invokes staged graph operations.
  Code/image invalidation and runtime owner identity are distinct from slot reuse.
- Image/compiler metadata is mutable only at explicit compile/load boundaries: validation
  at `src/mitos_net_compile.c3:1280-1308`, image signature/type tables around 1309+;
  ordinary runtime dispatch must treat image metadata immutable.

## Cells, effects, host completion and settled metadata budget

- Cell authority/read/write/thaw/freeze transitions are in `src/mitos_net_effects.c3:19-62,153-186`
  and value/effect handlers in `src/mitos_net_values.c3:1025-1101,1316-1500,1728-1911`.
  Track holder/authority state, alias/resource-root ownership, cancellation and release
  separately from graph generations. Exact Cell branches remain a refresh area.
- `src/mitos_net_effects.c3:153-176` `effect_share` mutates aliases only on commit;
  `178-186` cancellation marks requests and either delegates host cancel or clears request
  state. `254-264` effect-plan commit writes staged wires and sets committed.
- Host contract/state definitions: `src/mitos_net_host.c3:19-47,104-136` disposition,
  callback/lifetime, completion/cancel/failure flags and counters. `host.c3:540-544,
  572-603,761-809,885-892,895-909,911-933,996-1008` cover callback completion,
  job selection, resource leases, `resource_value`, retirement/free, pump cancellation,
  and counters. Graph-facing host APIs remain coordinator-only (`29-33`); callback
  completion is not a graph publication event.
- Settled metadata budget: `src/mitos_net_runtime.c3:1517-1553` atomic
  `metadata_dynamic_bytes` charge/release CAS; `1555-1585` reservation and staged-graph
  charges; `1588-1594` observation_allowed also rejects failed reservation/retirement
  state; `1596-1600` graph budget release. Native completion charges share the atomic
  ledger without host/arena mutexes (1555-1558), while coordinator reservation callers
  require execution ownership/quiescence. Host budget rows are now current as of sealed
  C08 source; no claim is made for later edits.


## Storage payload/data writers and versions
- Identity: `src/mitos_storage.c3:30-52,168-178` StorageHandle/View runtime identity,
  authenticated generation and control gates. These are independent version domains.
- Writers/ownership: `mitos_storage.c3:940-1000` reserve/publish allocation,
  `1027-1104` allocate bytes/shared/affine, `1212-1274` release/replicate,
  `1285-1410` view/close/write boundary, `1414-1554` freeze/thaw/release-related paths.
  `311-338,467-470` storage enter/lock/leave establish storage ownership, not readiness.
- Payload bytes and node payload flags are tracked by `net_account_node_payload_free` and
  lifecycle snapshot fields; retained arena/page bytes are not payload or RSS.

## Delta Vulkan import/reconciliation and indexed C/GLSL writes
- `src/delta_vulkan.c3:239-241` validates imported net; import reconciliation is
  `505-558` (roots/nodes/ports/wires references, reserve), `559-565` (push new records),
  `566-575` (destroy/update node payload/aux), `617-630` (erase removed ports/wires and
  roots). These are device-import commit mutations; they are not ordinary CPU indexed
  erasure rules.
- `csource/mitos_vulkan_rules.inc` is the device-side append/dead-mark mirror. Direct
  indexed C/GLSL writes and dead marks must be inventoried separately from host arena
  generations; device records are not a generational host free-list.
- `shaders/delta_net.comp` is the shader execution path; no host readiness signal is inferred
  from a device write until import/reconciliation returns through the validated boundary.

## Template commit/abort, failed retirement, and indexed erasure
- `src/mitos_net_values.c3:204-317` `DeltaNetStage` owns fresh disconnected nodes and
  reservation; abort destroys/records failed retirement and hands records to execution at
  294-299 before backing arrays are freed; commit publishes erasers and releases reservation
  at 301-317. These are private intermediate vs publication boundaries.
- `src/mitos_net_runtime.c3:386-546` stage template, `547-556` instantiate commit/abort;
  `583-850` call construction; all must keep `commit=false` private. `runtime.c3:1959-1977`
  retries failed retirement records. `src/mitos_net_values.c3:1878-1930` indexed container
  discard/erase is ordinary CPU container mutation, not Vulkan import.

## Exhaustive callsite map and known unmapped areas
Mapped current entry families: Net connect/disconnect/destroy/publish; all core reduction
families; demand/call/generic/match/rewrite; forEach/join iteration; JIT native rewrite;
Cell/effect share/cancel/commit; storage allocate/publish/view/write/freeze/release; host
completion/cancel/resource paths; stage template commit/abort/failed-retirement retry;
Vulkan import/reconciliation; C/GLSL append/dead-mark. Remaining unmapped/refresh-required:
mutable host budget/atomic counters while owner edits; every individual Cell handler branch;
all generated device direct writes beyond identified include; every image/type table mutation
outside compile/load; storage payload writer aliases not visible in current symbol pass; and
callers that ignore `destroy_node` failure. This is deliberately a callsite-family map,
not a claim that raw pointer writes or all generated code are covered. Refresh only host
budget/effect rows after owner says settled.
