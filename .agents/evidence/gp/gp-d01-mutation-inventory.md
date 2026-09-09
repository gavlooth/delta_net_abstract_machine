# GP-D01 runtime readiness mutation inventory (current-source handoff)

Snapshot: 2026-09-09, refreshed from current host source and the stopped
`agent://VulkanHostOwnership` indexed-source handoff. **This inventory does not
decide GP-C07/C08 acceptance; GP-D behavior is not enabled or accepted.**
It records mutation families, actual direct-write forms, existing observation
hooks, and unresolved integration work; neither symbol discovery nor test/grep
counts establish notification completeness.
Source references below use file and symbol names rather than moving line ranges.
No tests, builds, linters, or formatters were run for this documentation refresh.

## Preservation and publication contract

Canonical scope: `docs/DELTA_RUNTIME_PLAN.md`, “Preservation boundary and verified
starting point” and GP-D01/D02/D07/D08. Keep the independently usable serial
reference, Delta port roles/polarities, variable arity, signed deltas, levels,
observable origins, occurrence order, finite callee templates, and explicit
payload/resource retirement. Do not introduce a whole-heap collector or replace
the stable slot arenas to implement notifications.

- `StableSlotArena` in `src/stable_slot_arena.c3` owns slot identity and the
  FREE/LIVE/CLAIMED/RETIRED lifecycle. `push`, reservation spend, `claim`,
  `release_claim`, `retire_claimed`, and `erase` are allocation/ownership events,
  not proofs that a valid runnable subnet was published. Reuse changes generation;
  rewiring a surviving node or port does not.
- Low-level `connect`, `splice`, `delta_net_move_port`, direct field stores, and
  stage construction can occur inside an unfinished rewrite. Notification must
  describe the **completed outer publication**, including surviving boundary
  ports, retired generations, newly published records, and readiness-affecting
  metadata. A private abort must not enqueue runnable work.
- A local `stage.committed = true` transfers cleanup ownership; it is not a
  universal scheduler publication hook. Nested finish/effect/template stages can
  commit before their caller finishes authority, root, ordering, or cleanup work.
  Failed post-rewire cleanup must remain fail-closed and retained for retirement,
  not be mislabeled as a successfully rolled-back transaction.
- `Net.begin_observation_lease`, coordinator ownership, and execution
  `begin_stage_observation`/`end_stage_observation` authorize observation; they do
  not identify changes. Slot generation, storage authentication, runtime/image
  identity, type/generic epochs, handler identity, authority state, request
  sequence, and memory admission are separate domains.

## Host graph primitives and raw-write families

| Family and source symbols | Actual mutation | Stable boundary / D02 obligation |
|---|---|---|
| `src/net_operations.c3`: `connect`, `disconnect`, `splice`; `src/mitos_net_values.c3`: `delta_net_move_port`, `delta_net_stage_connect` | Wire allocation/removal, `Wire.a/b` replacement, both endpoint `Port.wire_id` updates/clears. Splice preserves one wire and changes an external endpoint without replacing its owner node. Reservation-backed connect directly assigns back-references after spend. | Collect old/new generation-bearing endpoints and wires under the caller's transaction; do not notify from each intermediate store. |
| `net_operations.c3`: `new_fan`, `new_eraser`, `new_replicator`, `new_practical_agent`, `new_interface`, `clone_port_value`; `mitos_net_values.c3`: `delta_net_new_*`, `delta_net_stage_new_*`, `delta_net_stage_discard_partial_node` | Node/port/interface pushes, port owner/principal/auxiliary role setup, polarity, ordered position/delta metadata, auxiliary arrays, payload/type/descriptor initialization. Partial-constructor cleanup erases only privately acquired records. | Initial construction is seeded only after image/runtime activation; runtime constructors belong to their enclosing stage. In-place role/owner transfer must be recorded even when the slot generation survives. |
| `net_operations.c3`: `destroy_node_record`, `destroy_node_with_claim`, `destroy_node`, `destroy_port`, `practical_agent_drop` | Storage release precedes destruction; wires and port back-references are disconnected; auxiliary/text allocations and payload charges are released; claimed nodes retire before free-list return. | Record retirement only after semantic cleanup succeeds. Record-only destruction is not full port/wire destruction. Failure and pending retirement cannot silently produce new runnable work. |
| `net_operations.c3`: `practical_agent_take_storage`, `practical_agent_release_storage`, `practical_agent_retire_storage` | Authenticated owner move into `PracticalAgent.storage`; `storage_policy/count/stride` set or cleared. Attachment invalidates the source owner token. | Storage ownership and graph attachment publish under the enclosing coordinator operation, not merely the storage mutex. |
| `net_operations.c3`: `net_account_node_payload_allocate/free`, `net_account_node_references_allocate` | Node payload accounting fields and net totals change on copies, ownership transfers, vector replacement, and destruction. | Admission/lifetime metadata, not graph generations or RSS. Needed for charged notification/preparation ownership, not a substitute for readiness changes. |

## Core reductions, serial administration, and CPU worker stores

- `src/reductions.c3`: `eraser_eraser_reduction`/`erase_redex`,
  `fan_eraser_reduction`, `fan_fan_reduction`, `replicator_fan_reduction`,
  `replicator_replicator_reduction`, `replicator_eraser_reduction`,
  `practical_eraser_reduction`, `practical_pair_consume`/`practical_pair_reduction`,
  and `interact` are distinct mutation entrances. These include direct node/port/
  wire erase, reused auxiliary ports becoming principals, `Port.node_id` and
  `Port.slot` replacement, cloned polarity/delta metadata, Replicator status,
  level/origin copying, and Cartesian auxiliary/wire construction. Fan/Replicator
  erasure publishes newly installed erasers. Equal-coordinate annihilation and
  unequal-coordinate commutation must not share an assumed fixed-size footprint.
  The local `committed` flag in Cartesian expansion protects allocated rows; the
  graph is not complete at that flag. Publication follows the completed rule.
- `src/delta_serial.c3`: `delta_serial_merge` moves child ownership, composes signed
  deltas, renumbers positions, replaces the surviving auxiliary vector, and erases
  the bridge and consumed node. `delta_serial_decay` compacts the vector and
  positions, erases consumed branches, changes a zero-arity Replicator into an
  Eraser **in place**, or splices a unary identity away. These are readiness and
  canonicalization changes without necessarily changing the surviving generation.
- `delta_serial_practical_erase` also handles an Eraser meeting the auxiliary of
  `NET_DEMAND_AGENT`: splice the Demand and destroy it without evaluating its
  discarded body. This path is outside ordinary principal-only leaf dispatch.
- `delta_serial_collect` is the existing lambda-only structural cut/erase path:
  it repurposes cut ports as eraser principals and destroys unretained core nodes.
  It explicitly rejects practical agents/effect resources. Inventorying this
  existing path is **not** permission to use reachability collection for GP
  runtime lifetime management.
- `src/delta_cpu.c3`: `delta_cpu_splice` writes through claimed `port_values` and
  `wire_values`, clears consumed back-references, and sets `dead_wires`;
  `delta_cpu_commit` applies the allocation-free admitted rule. `delta_cpu_wave`
  joins every participant before releasing claims, erasing dead wires/internal
  ports, and calling `destroy_node_record`. It now reserves core-payload ownership
  before claims and calls `delta_serial_settle_core_payload` after joined
  retirement, including the unary identity's released auxiliary allocation;
  stale-claim failure also settles after releasing claims. Successful settlement
  is required for wave success. The joined, retired, settled wave is the host
  publication boundary; worker stores and the wave epoch are not readiness events.
  Its captured footprint cannot cover coordinator practical mutations that are
  not worker jobs, and settlement does not emit a GP-D notification.

## Private stages, templates, runtime dispatch, and value rewrites

- `src/mitos_net_values.c3`: `DeltaNetStage.init/keep/deinit` owns staged nodes,
  reservation credits, and retirement capacity. Abort destruction can create
  `DeltaNetRetirementRecord`s; deinit hands them to execution before freeing the
  backing records and reconciles graph/payload credits. In
  `src/mitos_net_runtime.c3`, `delta_net_destroy_checked`,
  `retain_failed_retirement`, `retry_failed_stage_retirements`, and
  `retry_failed_stage_cleanup` preserve failed disposal for retry. Successful
  retry is retirement/admission progress, not a new semantic value publication.
- `delta_net_stage_template` clones finite image nodes, copies whole practical
  records while restoring fresh principal/auxiliary ownership, copies text,
  Replicator status and exact `Port.slot` metadata, maps ports, and connects the
  template root to the supplied destination. `delta_net_instantiate` commits the
  completed stage and checks cleanup. Calls to `delta_net_stage_call`,
  `delta_net_stage_continuation`, and `delta_net_stage_identity` create local
  activation subnets; continuation construction directly writes negative
  auxiliary deltas. A template destination may itself be a staged call port.
- `delta_net_demand_rule`, `delta_net_call_rule`, `delta_net_generic_rule`, and
  `delta_net_match_rule` perform coordinator preparation followed by commit-time
  wire moves/splices, template activation, eraser placement, and source cleanup.
  Call cleanup also uses `delta_net_compact_tail_carriers` (surviving port owner,
  position/delta and auxiliary-array swaps), `delta_net_drop_tail_assertion`, and
  Demand-chain splices. Reused tail assertions receive a new `semantic_id`.
  `delta_net_rewrite_direct`/`delta_net_rewrite` preserve sharing/erasure precedence
  and may route a blocked dependency to auxiliary-pivot sharing.
- `delta_net_share_rule` copies practical metadata, owns/copies or transfers text,
  replicates immutable storage leases, copies Replicator status/deltas, registers
  authority aliases, gives Function copies a shared closure identity, moves all
  external ports, and retires source/sharer. `delta_net_observable_share` carries
  observable origin/level separately; zero copies is an erasure path.
  `delta_net_erase_rule` stages erasers, moves auxiliary wires, erases effect
  authority, and disposes value/eraser. These are not equivalent to storage free.
- `delta_net_data_operation` covers primitive, construct, type-value/typeOf,
  assertion, spread/gather, arrayOf/length/at, and return. Result/branch records
  write type, payload, descriptor and occurrence coordinates. Aggregate and gather
  results **move** existing value endpoints; `delta_net_retire_containers` erases
  only traversed spread/branch containers and routes remaining leaves to erasers.
  Array-at extracts its selected endpoint and erases other inputs, wrappers and
  the consumed container. This CPU indexed-element access is not Vulkan import.
- `delta_net_lift_rule`, `delta_net_function_lift`, `delta_net_stage_wrappers`,
  `delta_net_connect_wrappers`, and result-assignment helpers publish sharing,
  per-branch operations/closures, origin/closure identities, and rejected-branch
  erasers. `delta_net_prepare_finish` is private; `delta_net_commit_finish` moves
  result, activation, continuation and scope ports, handles argument erasers,
  destroys the old operation, then settles the finish stage. The enclosing rule
  can still have its own stage and metadata to finish afterward.
- `src/mitos_net_iteration.c3`: `delta_net_for_each_begin` moves array items into a
  cursor chain; `delta_net_for_each_next` consumes one cursor and threads callback
  result/scope; `delta_net_join_begin` creates collector/calls/shared scopes;
  `delta_net_auto_join` either delegates to join/wait or advances a staged cursor
  payload while serially threading lexical scope; `delta_net_join_wait` moves
  completed roots into the result call. `delta_net_iteration_metadata` writes
  semantic/source/occurrence order. Each publishes after its outer graph moves
  and cleanup, not at cursor allocation or the first continuation wire.

## Cells and effect authority: branch-complete handoff

Source: `src/mitos_net_effects.c3`, `delta_net_cells_operation`,
`delta_net_cell_rule`, `delta_net_cell_release_holder`, `delta_net_authorize`,
`delta_net_effect_share`, `delta_net_effect_erase`.

| Branch | Mutation and ownership | Complete graph-facing boundary |
|---|---|---|
| Thaw, ordinal 0 | Stage holder (`NET_CELL_AGENT` with one auxiliary), alias (zero auxiliaries), return call; move immutable content to holder. Register LIVE Cell authority with invalid holder/root initially. On failed plan commit, erase that authority. After plan commit install `authority.holder`, allocate `RESOURCE_ROOT` interface/port, and connect it to holder. | **After** root/holder installation, ordered-commit update, operation cleanup, and stage settlement. `plan.commit()` alone is too early. |
| Read, ordinal 1 | Authenticate LIVE authority/element type; `plan.borrow` introduces a Replicator to retain the holder's content and supply a copy to the continuation; erase the consumed Cell argument wire. | After plan moves, ordered-commit update and cleanup. Holder remains owned; read is a topology change, not just a byte read. |
| Write, ordinal 2 | Validate fully ready immutable-copyable replacement with no live Cell/affine continuation capture; stage Unit; schedule old content to eraser **before** moving replacement into the same holder port; erase the Cell argument wire. | After the complete ordered pair of content moves and outer effect cleanup. A notification between erase-old and install-new would expose false readiness. |
| Freeze, ordinal 3 | Move content to returned value; erase consumed alias wire; after plan commit set authority USED and call `delta_net_cell_release_holder`. | After holder/root removal, ordered-commit update and cleanup. Other aliases observe the same consumed authority despite unchanged alias-node generations. |
| Last-alias erasure | `delta_net_effect_erase` clears alias live state, decrements counts, marks authority RELEASED, then releases the holder. | Enclosing erase/share/cleanup boundary. Authority and any resulting eraser are part of the same change. |
| Holder disposal | Disconnect holder principal/root wire, erase root interface/port and principal, release auxiliary allocation. If content is disconnected erase holder/content; otherwise overwrite the **same node** as ERASER, retag content port PRINCIPAL, call `net_publish_eraser`; clear authority root/holder. | Allocation-free disposal nested in freeze/last-alias erase, not a storage-runtime `freeze` call. |

`DeltaNetEffectPlan.take/borrow/erase` records deferred external moves while private
helper subnets can already contain wires. `DeltaNetEffectPlan.commit` validates
source/target/retained endpoints and earlier moves (including write-to-the-same-Cell
port), retires private empty erasers before external moves, then uses
`delta_net_move_port`/`connect` and marks the stage committed. It does not by itself
publish all authority metadata or settle all outer cleanup.

`delta_net_handle_rule` creates handler scope identity (`effect_epoch` and
`next_origin`), state/clauses and return continuation. `delta_net_handler_return_rule`
threads the current scope/state and erases obsolete scope operands.
`delta_net_perform_rule` selects the nearest handler, constructs captured
resumption/call, authorizes it before plan commit, and removes authorization on
commit failure. `delta_net_resume_rule` rebuilds/borrows scope prefixes and threads
state; single-shot resume and abort mark USED after plan commit, and abort also
sets `aborted`. Multi-shot resume preserves live authority subject to affine-capture
checks. Alias changes, scope identity and authority state need metadata versions,
not just slot generations. `delta_net_effect_claim_affine_captures` is a bounded
preflight ownership check; its traversal/owner scratch is not semantic publication.

## External requests, host completion/cancel, and resource transfer

Sources: `src/mitos_net_effects.c3` request functions;
`src/mitos_net_host.c3` service functions; `src/mitos_net_runtime.c3` execution drive.

- `delta_net_host_rule(commit=true)` writes an authenticated active request and
  increments request sequence/count without rewriting the operation. A duplicate
  active operation and a full request table block. This is a suspension/admission
  change even though the graph is unchanged. `delta_net_request_resume` validates
  a disconnected ready result, commits a finish, clears the request, and updates
  ordered commits; its returned result must be respected, not inferred from its
  counters. `delta_net_request_cancel` marks cancellation, delegates submitted
  jobs, clears unsubmitted requests, and marks runtime failure without freeing a
  graph/native lifetime.
- `DeltaHostService.pump` is the quiescent coordinator boundary: refresh type
  snapshot, cancel requests whose operation generation disappeared, retire
  completed jobs in request-sequence order (not completion order), materialize a
  result with `delta_host_result_node`, and resume its request. It also snapshots
  arguments/leases into queued jobs, sets `request.submitted`, and releases native
  workers. Submission, completion, failure, cancellation, retirement and restored
  request capacity are distinct scheduler obligations.
- `DeltaHostService.complete`/`acknowledge_cancel` authenticate token/state under
  the service mutex, record completion, transition retained jobs to COMPLETE and
  broadcast `completed`. `delta_host_invoke` transitions RUNNING to RETAINED or
  COMPLETE after the handler returns. `cancel` makes queued jobs COMPLETE, but a
  running/retained native user must return/acknowledge before disposal. These
  callbacks mutate job/resource/counter state, **not** graph arenas; the signal
  wakes the coordinator, not a graph-dependent work item directly.
- `delta_host_result_copy` copies string/buffer/diagnostic bytes and takes a
  completion resource lease; `delta_host_argument` snapshots values and retains
  resource arguments. `delta_host_result_node` builds scalar/Type/string/buffer
  graphs and authorizes resource aliases. Its local stages can be committed while
  results are still disconnected and awaiting `delta_net_request_resume`.
  `resource_value` is a coordinator-only embedding boundary producing an owned,
  disconnected authorized graph value; it transfers the enrollment owner only
  after construction succeeds. It must not enqueue that value as rooted work.
- `register_resource`, `release_resource`, `delta_host_release_resource`,
  `delta_host_retire`, and `shutdown` update `active`, `owner_live`, lease counts,
  tokens and final release callbacks. Resource aliases use `NET_CELL_AGENT` but
  `NET_AUTH_RESOURCE`, not Cell holder ownership. Final graph-alias erasure releases
  the resource through `delta_net_effect_erase`; native result/call retirement
  releases its separate leases. `shutdown` joins workers and refuses final teardown
  while native work remains retained. Cancellation alone is not retirement.
- `DeltaNetExecution.drive` pumps before/after reduction, checks requests and
  `host.has_work()` before DONE, and uses `completed` waiting for native progress.
  It is an existing service/progress loop, not an incremental graph waiter index.

## Current memory-admission rows (not C07/C08 acceptance)

`DeltaNetExecution.initialize_metadata_budget`, `sync_metadata_limit`,
`try_charge_metadata`, `try_charge_native_metadata`, `release_metadata_charge`,
`reserve_reservation_budget`, `reserve_stage_graph_budget`, `reconcile_graph_budget`,
and `release_stage_graph_budget_reconciled` in `src/mitos_net_runtime.c3` separate
published graph bytes, staged/temporary charges, static host bytes and atomic
available/dynamic metadata. Native charging uses only the initialized published
atomic quota; it does not scan graph/storage or take graph/host locks.
`delta_host_allocate_bytes` charges before LIBC allocation, releases on allocation
failure, and updates atomic owned/peak counters; `delta_host_retire` frees bytes
before releasing their execution charge. Reservation callers are coordinator-owned.
`observation_allowed` rejects active staging and failed reservation/retirement
state. These are admission/lifetime events to include in progress accounting;
they do not implement readiness notification, and their presence does not close
C07/C08 producer coverage or exhaustion/reuse evidence.

Current host ownership is more specific than an unowned “workspace” category:
`delta_serial_reserve_workspace` uses paired execution callbacks; the serial
result diagnostic and walk capture their own refund endpoint, checkpoint scratch
has lexical ownership, and the CPU pool's lexical charge outlives worker stop,
including partial startup failure. Freeing precedes refund. Core payload settlement
uses `release_stage_graph_budget_reconciled`; failure retains its graph credit in
the existing failed-stage reservation owner and fails closed. In
`mitos_net_values.c3`, `delta_net_format_value` measures, admits and allocates the
bounded output; `DeltaNetExecution.formatted` retains that charge until
`delta_net_free_string_bytes` on replacement/teardown. These are current host
lifetimes, not the unadmitted indexed scratch/diagnostics described below.

`replicator_net_owned_bytes` is the graph footprint used by initialization and
core/stage settlement; it does not measure `runtime.program.types`. Persistent
registry admission and final retirement therefore cannot be inferred from graph
settlement, nor can a successful imported registry be refunded as temporary
workspace. That is an H/D ownership integration boundary, not a request to add
another allocator or arena in GP-C.

## Storage bytes, leases, and graph attachment

Source: `src/mitos_storage.c3`.

- `reserve_allocation`/`allocate_reserved_bytes` hold capacity/pending bytes;
  `allocate_bytes` copies source bytes and `allocate_affine_bytes` zeroes bytes
  before `publish_allocation` creates record and authenticated owner. Private
  initialization is not a graph change; successful storage publication yields an
  owner, not a graph root.
- `store` is the actual payload writer: after authenticated view, region,
  COPY_AFFINE and no-active-read checks under the storage lock, it assigns
  `record.bytes[offset + byte_index]`. No graph readiness/content-version hook is
  emitted. `load`, `copy_all`, and `bytes_equal` read storage; writes to their
  caller-owned outputs are not writes to the storage record.
- `view`/`close_view`, `acquire_storage_read_unlocked`/
  `drop_storage_read_unlocked`, `replicate`, `release`, and `retire_record` change
  view/read/owner counts and slot lifetimes; the last owner/view/read permits
  record disposal. `freeze` requires the sole affine owner and no views, changes
  copy policy, and replaces the owner generation. It is distinct from Cell
  freeze, which moves graph content. There is no storage `thaw` function here.
- `attach_owner` replaces an authenticated immutable owner and invalidates the
  supplied token; `practical_agent_take_storage` accepts only immutable storage.
  Thus `store` is not an ordinary in-place writer of an attached practical value.
  A future storage-dependent preparation still must name authenticated record/
  owner/view identity and policy; a raw owner count or graph generation cannot
  stand in for a content/ownership version.
- Storage locks/control entrant gates serialize storage lifetime, not runtime
  work discovery. No exported mutable payload pointer was identified in these
  APIs; this is scoped to the inspected storage API and graph attachment paths,
  not an assertion about arbitrary external raw-pointer clients.

## Runtime metadata and native-code invalidation

The former statement that all runtime type tables are immutable is incorrect.
`compile_delta_nets` in `src/mitos_net_compile.c3` constructs and validates method/
entry graphs and finalizes image signatures/operations before returning the image.
That compile-time construction is distinct from mutation of a running net.
Runtime type metadata **can grow**. The transitive closure below distinguishes
descriptor/identity publication, rebuildable lookup indexes, per-call scratch,
and native eligibility. These are existing writers/observers, **not** implemented
GP-D notifications or a claim that every metadata client is admitted.

### Registry writers and version owners

| Family and source symbols | Actual writer / phase and visibility | Existing owner / D02–D07 obligation |
|---|---|---|
| `src/mitos_types.c3`: `type_registry_append`, `intern_type`, `intern_type_value_type`, `intern_function_type` | Append assigns the next program-local `TypeId`, pushes the descriptor and inserts its key/name/instance buckets. A new ordinary or Function instance publishes its canonical key, layout, arguments or parameter/result/effect signature; successful interning then increments `TypeRegistry.epoch`. An existing-instance hit returns the same ID without incrementing the epoch. | The descriptor list belongs to the program's `TypeRegistry`; `TypeId` alone is not cross-program identity. New interning extends language-visible type identity, not merely a cache. Existing IDs are not rewritten by these interners. Capture program/registry identity and relevant type/signature/layout dependencies; a global epoch rejects stale observations but does not identify exact affected work. |
| `mitos_types.c3`: `instantiate_type_pattern`, `infer_constructor_instance`, `derive_tagged_layout`, `resolve_type_expr`; `src/mitos_dispatch.c3`: `resolve_method_result_type` | Pattern/result application recursively interns argument types. Constructor inference first matches concrete fields and binds parameters, then interns the result. Tagged layout derivation can instantiate and append nested field types before the outer type completes. ANY/EXACT/VARIABLE result resolution only writes caller-owned output/bindings. | Successful nested interning survives a later outer failure or graph-stage abort; there is no registry rollback tied to `DeltaNetStage`. Account for each actual descriptor publication, not just the final returned type or successful graph rewrite. Result contracts, constructor field/layout checks, Type values, and Spread/Array type-dependent operations consume these observations. |
| `mitos_types.c3`: `type_registry_prepare_indexes`, `type_registry_register_indexes`, `type_registry_index_descriptor`, `type_registry_clear_indexes`; callers `find_type_by_key`, `find_type_in_module`/`find_type`, and both interners | Lazily allocate/zero/rebuild key, name and instance indexes from descriptors; bucket stores, registry handle replacement, module-owned slot enrollment and release/free are real metadata writes. Lookup or an existing-instance intern hit can rebuild them without adding a type. | Cache capabilities use slot/generation/identity plus `runtime_index_owner` and module-key ownership. Registration assigns an owner if absent and a fresh cache identity; clearing preserves the registry owner. Cache slot lifecycle is guarded, but that guard is not a concurrent descriptor-mutation/observation lease. Rebuilding does not increment `TypeRegistry.epoch` or change language identity. Charge/retire cache storage separately; do not wake language work merely for bucket population, or retain index/descriptor pointers across unowned mutation. |
| `mitos_types.c3`: `build_type_registry`, `type_registry_bootstrap`, `derive_completed_type_layouts` | Pre-activation construction starts epoch 1, appends nominal/enum descriptors and writes accepted declaration spans, nominal parents and field arrays. Layout completion replaces existing layouts or marks them unsized and may transitively intern field instances. These direct descriptor writes do not individually advance the epoch. | Construction must finish and validate before activation. They are not runtime hot-edit APIs. If same-ID parent/field/layout editing is ever admitted, append-only interning and its epoch increments cannot stand in for a publication/version owner for those edits. |
| `src/mitos_dispatch.c3`: `build_generic_function_table`, `build_method_descriptor`, `dispatch_constructor_name_insert`, `dispatch_generic_index_insert` | Build canonical method descriptors, append generics/methods, update `method_count` and source-function maps; new generics start epoch 1. Constructor-name and generic-key hash arrays are temporary build indexes freed before return, not live dispatch caches. | `GenericFunctionTable` owns method membership; each `GenericFunction.epoch` is the semantic generic version consumed by native identity checks. The builder does not increment it for each accepted method. Publish the completed program/image, not an individual build insertion; method selection, ambiguity/no-method outcomes, source-function template lookup and effect eligibility depend on this domain. |
| `src/mitos_delta_lower.c3`: `lower_delta_program`, lambda lowering through `intern_function_type`, `delta_preintern_aggregate_types`; `src/mitos_aot.c3`: `aot_read_types`, `aot_read_methods`; `src/mitos_net_runtime.c3`: `clone_runtime_type_registry` | Lowering establishes a fresh program runtime identity and preinterns signature/aggregate types. AOT hydration directly fills descriptor and method lists and reads serialized epochs. Registry cloning deep-copies descriptors/epoch and nested owned fields, but not runtime index handles/owner; the clone is private until its caller installs it. Unlike initial construction, `delta_vk_import` can replace a running program's registry with this clone (boundary below). | Rebuilt indexes are runtime-local, not serialized language identity. Function interning normalizes/copies its effect row and reads canonical effect keys; it does not register new effects. Seed initial construction only after validated activation; registry replacement separately requires persistent ownership and identity publication, not just numeric epoch comparison. This row does not certify every frontend or external image writer. |
| `src/mitos_repl.c3`: `repl_prepare_epoch_update`, `ReplEpochUpdate.commit`, `ReplEpochs.clear`, `repl_advance_epoch` | Prepare fingerprints on a newly lowered program, assign its type/effect epochs and per-generic epochs; changed generic fingerprints or explicit replacement advance that generic. Commit updates retained REPL epoch records only after `repl_execute` compiles, initializes and drives successfully. Clear drops fingerprints/generic records and advances type/effect epochs. | REPL-owned semantic history is distinct from in-execution interning growth. `repl_advance_epoch` resets exhausted/zero epochs to 1; interners use plain `epoch++`. Neither is a GP-D nonwrapping version protocol. Future retained preparations must reject lifecycle/identity changes as well as version changes; no epoch-wrap safety is established here. |

`type_registry_append` pushes before `type_registry_index_descriptor` can report
failure, with no pop/rollback on that branch; its interner caller increments the
epoch only after append reports success. Thus an error return is not evidence of
no descriptor/index mutation. D02 must settle or fail closed on this partial-write
outcome as well as on nested-success/outer-failure; it must not advertise runnable
graph success. This is an identified publication obligation, not a source fix.

### Dispatch and preparation visibility

- `select_method` performs canonical-key lookup through `find_generic_by_key`,
  scans applicability (`method_applicable`/`unify_method_pattern`), and compares
  specificity (`method_more_specific`, tuple relations, `method_head_is_subtype`,
  `type_is_subtype`). It uses bounded stack scratch and returns borrowed
  selection metadata. Both `delta_net_prepare_leaf` and `delta_net_generic_rule`
  use it without allocating unused binding copies. The source evaluator's
  `dispatch_method` delegates to this algorithm and materializes the bindings
  its consumer needs. `type_is_subtype_inner` and `resolved_effect_row_satisfies`
  do not memoize results: there is no persistent selected-method/subtype cache
  in this traced closure. These probes do not intern a result type or update
  generic epochs. Runtime dispatch/annotation diagnostics measure and render
  directly into one admitted retained buffer; they are not readiness mutations.
- `delta_net_prepare_leaf` selects a generic/template and checks signature effects,
  while its constructor branch rejects parametric constructors for preparation.
  `delta_net_call_rule` returns its probe budget before runtime argument-type
  derivation and `delta_net_bind_function_types`; the latter resolves the signature
  result through `resolve_method_result_type`. `delta_net_check_function_types` in
  `src/mitos_net_iteration.c3`'s forEach path is likewise reached after the
  `!commit` return. Do not move these checks earlier merely to prepopulate types:
  their type errors and dependencies must retain earlier error/effect precedence.
- `delta_net_data_operation` performs constructor inference and Type/Array
  interning after its probe return, inside staging but before graph completion.
  `delta_net_runtime_type` recursively inspects Spread branches and interns
  `Spread of element`; ordinary values return their stored type. Application type
  arguments, data typeOf/Spread assertions, handler-state and continuation checks,
  and `delta_net_request_resume` use this helper. Effect-rule type checks are
  commit-gated; request resume is a coordinator mutation entrance. Metadata may
  therefore be visible even if later stage reservation, annotation checking or
  graph construction fails. `commit=false` is not a blanket immutability contract
  for arbitrary metadata APIs, but these traced phase guards must not be erased.
- `src/mitos_net_host.c3`: `delta_host_result_node` materializes `HOST_TYPE` through
  `intern_type_value_type` on the coordinator before the disconnected result is
  resumed. `delta_host_refresh_types`, at initialization and the mutex-held joined
  `DeltaHostService.pump` boundary, appends constructor/element rows to
  `boundary_types` and advances `type_count`. Native completion validation reads
  that snapshot rather than interning or reading a mutating registry. Its owner is
  the host service and its cursor is descriptor count, not a content epoch:
  same-ID descriptor edits would not refresh old rows. Reconcile newly interned
  types with native validation and preparation dependencies at stable boundaries;
  snapshot population alone does not publish a graph result.

### Native eligibility invalidation (existing polling, not notifications)

`NetNativeContext.init` in `src/mitos_jit.c3` snapshots runtime/program/image/net
identity, `runtime_index_owner`, type epoch, method/generic counts and each generic
epoch, plus operation/primitive regions and image array identities.
`net_native_identity` compares these on use; `net_native_region_current` compares
the selected operation/primitive contents. A mismatch latches `invalidated` and
increments its counter, then rewrite delegates to the generic net path. This is
context-owned, conservative code invalidation (even a new unrelated interned type
can trip the type epoch), not an exact affected-preparation subscription.
Same-count method edits require their semantic epoch/lifecycle owner; counts alone
are not content versions. A cache rebuild with unchanged owner/type epoch is not
a type change, although first owner assignment can trip a captured native owner.
`NetNativeContext.ready` is **code eligibility**, not graph readiness.
`delta_net_native_prepare` delegates structural classification;
`delta_net_native_rewrite` can compute scalar kernel output on probe but graph
construction/finish commit is on the commit path. Include that successful outer
rewrite in graph notifications; do not use native-call counters as publications.

## Indexed import and direct C/GLSL writes

The indexed implementation is not just `mitos_vulkan_rules.inc`. That shared C/GLSL
file includes `mitos_vulkan_practical.inc` and `mitos_vulkan_schedule.inc`; the
practical include brings in scratch, types, spread, authority, collections, data,
dispatch rules, match, lift, function lift, iteration, effects, and Cells.
`shaders/delta_net.comp` additionally includes `mitos_vulkan_frontier.inc`.
Device records append and are dead-marked; they are **not** a host generational
free-list. The following direct word writes must be classified separately:

| Source / symbols | Raw-write family |
|---|---|
| `csource/mitos_vulkan_rules.inc`: `mv_set64`, `mv_node`, `mv_port`, `mv_connect`, `mv_link`, `mv_splice`, `mv_rep_metadata`, `mv_retire_pair`, `mv_rewrite`, `mv_erase_demand_aux` | Counts, whole-record initialization, liveness, owners, port roles/polarities/deltas, endpoints/back-references, link vectors, level/status/origin metadata, consumed records/dead marks. Core erasure reuses existing ports as new principals. |
| `mitos_vulkan_practical.inc`: `mv_move`, `mv_drop`, `mv_fresh`, `mv_practical_pair`, `mv_decay`, `mv_merge` | Moved endpoints, peer disconnect/dead marks, practical metadata copies, restored pivot slots, closure origin allocation, alias adjustment, compacted auxiliary positions, in-place Eraser conversion, rewritten link offsets/counts and owner/delta transfers. |
| `mitos_vulkan_practical.inc`: `mv_continuation`, `mv_call`, `mv_compact_tail_carriers`, `mv_drop_tail_carriers`, `mv_drop_tail_assertion`, `mv_drop_operation_demands`, `mv_finish`; `mitos_vulkan_dispatch_rules.inc`: `mv_instantiate`, `mv_generic` | Activation/continuation/finish wiring; carrier slot ownership and delta composition; dead wrapper/assertion/Demand records; relocated whole template node/port/wire/link copies and removal of its temporary root port. |
| `mitos_vulkan_data.inc`: `mv_data`; `mitos_vulkan_collections.inc`: `mv_spread_make`, `mv_gather`; `mitos_vulkan_spread.inc`: wrapper/wrap/drop helpers, `mv_identity` | Result kind/type/payload/descriptor, assignment coordinates, value endpoint moves, spread origin; gather dead-marks traversed containers and installs cut erasers. Indexed array-at also erases the selected auxiliary and shifts surviving link positions/count in the old Array after finish. |
| `mitos_vulkan_match.inc`: `mv_match`; `mitos_vulkan_lift.inc`: `mv_lift`; `mitos_vulkan_function_lift.inc`: `mv_function_lift` | Selected-branch field moves and discarded operands, copied operation/Function metadata, output origin and closure identity, helper sharing/continuations/wrappers, rejected-branch erasers and consumed spread/wrapper records. |
| `mitos_vulkan_iteration.inc`: `mv_site`, `mv_stage_call`, `mv_for_each_begin/next`, `mv_join_begin/wait`, `mv_auto_join` | Source/occurrence metadata, cursor payload and collector descriptor writes, explicit callback/scope/result wiring and cursor/container retirement. Join preflight clears per-node affine-claim scratch; JOIN_WAIT writes a private validated rooted-demand epoch marker to the principal port. |
| `mitos_vulkan_effects.inc`: `mv_handle`, `mv_handler_return`, `mv_perform`, `mv_resume`, `mv_borrow`, `mv_erase`; `mitos_vulkan_cells.inc`: `mv_cells`; `mitos_vulkan_authority.inc`: `mv_authority_shared`, `mv_cell_release` | Scope identity/state wiring, owner index/alias count/USED/RELEASED/aborted flags, Cell holder/root append/removal, content borrow/replace/move and in-place holder-to-Eraser conversion, ordered commits. Native resource release is deliberately deferred to host authority commit. `mv_affine`/`mv_claim_affine` write traversal/ownership scratch, not semantic state. |
| `mitos_vulkan_types.inc`: `mv_intern` (also reached through `mv_unary`, resolution and runtime-type helpers) | Appended type descriptors/argument words/flags and used/type counts. It can execute before graph-capacity admission; these are metadata mutations, not proof of a completed graph rewrite. |
| `mitos_vulkan_frontier.inc`: `mv_frontier_enqueue`, `mv_claim_word`, claim/select/rewrite/retire, `mv_parallel_apply`; `mitos_vulkan_schedule.inc`: `mv_traversal_begin`, serial scan/finish, native/host-boundary helpers | Queue words, captured generations, claim atomics and claim log, liveness/topology writes for admitted rewrites, epoch/visited/rooted-demand markers, request-boundary records, error/status and counters. Queue completion/claim clearing must not be confused with semantic graph publication. |
| `shaders/delta_net.comp`: `mv_note_eraser`, `mv_refresh_erasers`, phase functions, `mv_persistent_batch`, `main`; `csource/mitos_vulkan_dispatch.inc`: `mitos_vulkan_net_reduce` | Eraser list insertion/compaction or invalidation, saved scheduler prefix, phase/barrier visibility, host upload, stop-control and cancellation-header writes. Only one workgroup owns the lease; host publication follows fence/readback validation, not an individual GLSL assignment. |

`csource/mitos_vulkan_net.c:mitos_vulkan_net_reference` executes `mv_batch` on a
private copy, validates that result, then copies it back. In the Vulkan bridge,
`mitos_vulkan_net_reduce` validates the completed mapped buffer before copying it
to caller words; failed submissions are drained before freeing device resources.
These are indexed-buffer publication boundaries, not host Net notifications.

`src/delta_vulkan.c3:delta_vk_import` prepares type/authority mappings, auxiliary
arrays/text and arena capacity before its first **graph** publication (root/node/
port/wire pushes). Registry replacement already occurs during preparation; thus
“before host mutation” would be too broad. Import releases/replaces old payload
vectors, assigns **whole Node/Port/Wire records**, erases removed original port/
wire generations, and updates/removes interfaces.

| Existing boundary / owner | Concrete partial-state or lifetime finding | D01 coverage / remaining D02–H obligation |
|---|---|---|
| `delta_vulkan_image.c3:delta_vk_stage_types`; `mitos_net_runtime.c3:clone_runtime_type_registry` | With appended device types, staging deep-clones a materialized registry, allocates forward/reverse arrays of `max_types + 1`, interns device instances (which can recursively intern field instances), clones again into the staged registry, and allocates/reorders an owned descriptor array. Device IDs are retained while extra materialized instances are mapped after them. Original, materialized and staged registry storage can coexist. | The identity writer and simultaneous lifetimes are inventoried. H/D still needs a bounded persistent registry footprint/admission owner and explicit old/new retirement; descriptor arrays, nested descriptor allocations and runtime-local indexes cannot be treated as only graph payload or only temporary maps. This is not a new GP-C allocator. |
| `delta_vulkan.c3:delta_vk_import` staged-type install/defer | Temporarily replaces `runtime.program.types` before authority/import allocation checks. Preparation failure deinitializes the staged registry and restores the original. Success sets `types_committed` and deinitializes the original; the replacement survives import. Diagnostic-only staging does not install this registry. | Separate registry identity publication from completed graph publication. Graph accounting via `reserve_core_payload`/`settle_core_payload` does not own the persistent registry. Retained metadata observers, host type snapshots and native identity checks must reconcile replacement and old-registry retirement before dependent work can use it. No such notification/subscription contract is implemented. |
| `delta_vk_import` owners, node/port/wire/root maps, auxiliary/text descriptors and payloads, `try_reserve` | Scratch, fresh auxiliary vectors and fresh text allocate without shared execution admission. Sequential arena reserves may leave retained capacity on a later refusal, even before graph pushes. After pushes begin, removed-node `destroy_node_record` results are discarded while surviving records are overwritten. | Partial preparation is not “no allocation,” and validated indexed words are not successful semantic retirement. H requires admission before first graph publication, retaining actual arena/payload growth as graph credit; reuse the existing graph-credit and Stage failed-retirement/reservation owners rather than refunding retained memory as workspace. Prove prepublication retirement safety or retain checked failure ownership; no exact imported change log exists. |
| `delta_vulkan_effects.c3:delta_vk_prepare_authorities`, `delta_vk_commit_authorities`; `delta_reduce_net_vulkan` caller | Preparation authenticates the unchanged host manifest and original generations. Commit rebuilds aliases, installs Cell/resumption state/root/holder and ordered commits, and releases final native resource leases. Caller then reconciles `next_origin` and the device request boundary. | A successful host-facing import boundary includes graph, registry, authority/resource and caller request/origin publication. Its no-failure-after-publication assumption remains to be discharged for every admitted payload/authority family. An indexed ID must pass through host mappings; it is not a host SlotRef. |

The stopped investigation made no source changes and its proposed test was removed.
Additional unchanged HOST producers are `delta_vk_error` (new diagnostic copy
before old free), detailed type/generic diagnostics (staged registry, format and
message copies, plus `runtime.diagnostic`'s retained copy), indexed export words
from `mitos_vulkan_net_create`, and graph/template validation `calloc` scratch in
`mitos_vulkan_net.c`/`mitos_vulkan_template_validation.inc`. Export's optional growth
uses the configured ceiling, not a reservation of simultaneous execution HOST
credit. H must bound the combined export/import/validation/payload/arena/registry
peak; the pure C `layout` helper is an existing basis for exact nonallocating size
calculation, not an implemented admission API. An available-quota snapshot does
not replace atomic reservation. Device-resident cache/session/driver allocations
remain separate H/I work.

Canonical GP-H explicitly owns these existing export/import and effect boundaries
and requires GP-C/GP-D/GP-E single-lane proofs before implementation. D01 includes
their mutation and ownership inventory now; it does not bypass that gate or make
indexed reconciliation an immediate host D02 implementation slice.

## Existing scan/invalidation hooks: useful, not GP-D implementation

- `net_publish_eraser` maintains `DeltaEraserWork.references/positions` or sets
  `rebuild` when scratch must grow. `delta_serial_erasers_seed` reseeds at quiescence;
  `delta_serial_practical_erase` removes stale generations and retains live erasers
  whose peer is not yet reducible. It is a narrow eraser index, not a dependency
  notification system. **Important:** ordinary `new_eraser` invokes this hook
  during construction, including non-reservation stages; reservation-backed
  `delta_net_stage_new_eraser` defers publication to committed stage deinit. D02
  cannot simply reinterpret the existing hook as “outer transaction committed.”
- `DeltaSerialWalk.invalidate` advances/reset-clears traversal marks;
  `delta_cpu_frontier` walks rooted dependencies and marks itself dirty after
  coordinator rewrites. `delta_cpu_refresh` reconstructs every retained candidate
  footprint, even if active nodes survive; `delta_cpu_prepared` checkpoints as
  required, refreshes candidates, and invalidates the walk. No exact mutation
  versions or bounded dependency subscribers are maintained by these hooks.
- `delta_net_prepare_leaf`, trusted callback configuration and
  `delta_serial_checkpoint` govern admission/validation and error order. They do
  not report all rewritten external ports. `net_native_identity` is a separate
  metadata/code invalidation mechanism. Host `completed`/`available` broadcasts
  service progress, not rooted graph dependency changes.
- Indexed `mv_note_eraser` catches in-place decay/Cell conversion;
  `mv_refresh_erasers` scans appended records and rebuilds when invalid.
  `mv_traversal_begin`, frontier footprint validation/claiming, serial validity
  checks, and phase/retirement barriers protect current scans. There is no
  host-generation-aware changed-reference stream emitted by these device stores.

## Explicit unresolved coverage / release blockers

1. No GP-D change record/version/waiter protocol is implemented. The source-owner
   inventory is completed by the closure appendix below; this is not D02
   implementation or D08 differential proof. Every family still needs an
   instrumented boundary and exact old/new footprint before enabling incremental
   discovery. Variable arity cannot be replaced by a fixed small cap.
2. Nested/local stage flags and eraser publication are not a single outer commit
   protocol. The Cell post-plan root/authority transitions, disconnected host result
   construction, finish callers, cleanup failure and retirement retry must be
   explicitly classified. Private stage aborts may currently touch the eraser
   index; they must not become runnable notifications in D02.
3. The transitive registry/dispatch closure is mapped above: append/interner,
   index lifecycle, method construction, REPL epoch, host snapshot and native
   invalidation owners are identified. Exact D02/D07 publication/subscriptions
   remain unimplemented, including partial append/index failure, nested interning
   surviving graph abort, and epoch/lifecycle exhaustion. Cache rebuild is not
   language identity change and traced dispatch has no persistent selection cache.
   Handler/closure identity, Cell/resource alias state, request availability/
   sequence and service progress still need their distinct notification versions.
   Compiler/image construction is mapped at finalization and the listed registry
   writers, not as an exhaustive audit of every frontend descriptor or external
   image edit.
4. Indexed import's raw writes, registry replacement and authority/resource
   reconciliation are inventoried above, including partial allocation and ignored
   retirement failure. Exact change logging, persistent registry admission/
   retirement, simultaneous HOST peak admission and checked graph retirement
   remain H/D integration obligations, gated by H's C/D/E single-lane proofs.
   Other void/ignored cleanup sites must be classified by their admitted node kind,
   not blanket-certified from a helper name.
5. Storage API writers/attachment are traced, but no storage-version subscription
   exists. Arbitrary embedding writes outside these inspected APIs and mapped
   metadata clients are not certified. Such a newly admitted mutation is a release
   blocker, not a cache exception or license for a steady-state full scan.
6. Host arena admission and retained lifetimes are accepted at `6f6f1d3e`;
   `main-dispatch-exit-proof.txt` and the admission matrix state their actual
   scope. Indexed HOST/type-registry ownership remains H/D work. Neither host
   test counts nor this source-only inventory close indexed implementation gaps.

## D01 inventory coverage versus implementation

The named D01 families are covered at mutation-family/source-owner level: wiring,
node kind/value and direct record writes, templates, sharing/erasure, handlers,
suspension, native completion and indexed import. Registry/dispatch identity,
storage attachment and native invalidation readers/writers are also distinguished.
This covers D01's inventory obligation, not instrumented-path completeness.
The release blocker applies before admitting incremental discovery: no mapped
family may be silently omitted from D02/D07/D08 or retained as a cache exception.
It does not invert the order by demanding D02 implementation before its D01
inventory. The closure appendix makes each remaining implementation obligation
explicit; it does not narrow D01 to host-only paths.

D02 notifications and exact publication footprints, D04 subscriptions, D07
metadata versions/invalidation and D08 differential obligations remain
unimplemented. H's indexed ownership/admission/reconciliation fixes are later
gated implementation obligations even though their existing writers belong in
D01 now. No family may be enabled as an uninstrumented cache exception.

## Smallest host D02 publication-domain and nested-owner surfaces

These are the existing owner surfaces the handoff exposes after the C accounting
proofs, not a new API, implementation plan or acceptance claim:

| Publication domain | Smallest existing host owner surface / required distinction |
|---|---|
| Completed graph rewrite | `DeltaNetExecution`, coordinator practical/core rule entry/exit, and the joined/retired/settled `delta_cpu_wave`. `connect`/`disconnect`/`splice`, move/stage-connect, destruction and direct owner/slot/kind/vector/payload stores provide record-only old/new generation-bearing references under that outer owner; they cannot individually enqueue intermediate work. Charged bounded change ownership must precede irreversible mutation and cannot silently drop successful publication. |
| Nested private construction and failed retirement | `DeltaNetStage`, `DeltaNetEffectPlan.commit`, prepare/commit-finish, template/continuation stages, iteration callers and disconnected host result construction. Their local flags transfer cleanup ownership, not scheduler publication. The enclosing rule owns final moves, Cell post-plan holder/root installation, authority/order updates and settlement; `delta_net_request_resume` owns rooted host-result publication. Existing failed-retirement/reservation owners retain cleanup failure without runnable-success notification; private abort emits no runnable work. |
| Registry/language identity, distinct from graph success | `runtime.program.types` interners/partial append and registry lifecycle, program/image identity, semantic generic/effect epochs, host-service type snapshot and native eligibility observers. Nested successful interning may survive graph abort, so graph-commit-only flushing would lose real metadata changes. Exact versions/subscriptions must distinguish descriptor publication or registry replacement from rebuildable lookup indexes and transient dispatch/format scratch; graph credit is not persistent registry credit. |
| Authority, suspension and service progress | Coordinator effect control (Cell/resumption/resource aliases, handler/closure identities, ordered commits), active request publish/resume/cancel and `DeltaHostService.pump` materialization/retirement. Native callbacks only publish authenticated completion/resource state under service ownership; they do not mutate graph arenas. Request sequence/capacity and authority states are distinct from slot generations and storage tokens. |
| Initial activation and external owned storage | Completed compile/image/runtime activation seeds graph discovery once, not per constructor. Storage record/owner/view identity and policy remain storage-owned; graph attachment publishes through the enclosing coordinator. No storage-version subscription is implemented. |

Keep the independent serial reference and current checkpoints intact. The later
D03–D07 consumers still require bounded fan-out, duplicate handling, exact versions
and metadata ownership; a dirty bit/global epoch is not exact affected-work
delivery. D08 compares stable-boundary obligations before D09 removes steady-state
oracle scans. The indexed lease/import boundary remains the separately gated H
producer described above, not another nested host stage to enable ahead of H.

## Source-owner closure appendix — 2026-09-09

Two task agents independently checked host and metadata/indexed coverage.
Their raw findings are `gp-d01-host-coverage.txt` and
`gp-d01-metadata-coverage.txt` beside this file. Main integrates them below.
No source edits, build or test were performed for this inventory-only pass.
The core file is **`src/reductions.c3`**; singular `reduction.c3` and separate
replication/annihilation files named in the initial assignment do not exist.

### Additional exact producers and consumers

| Surface | Exact source closure | Publication/footprint obligation |
|---|---|---|
| Port cloning and teardown | `clone_port` delegates to `clone_port_value`; `clone_ports` allocates/account-charges an N-reference vector and clones N ports. `Net.free` owns final live-node payload/storage disposal and all arena teardown. | Record cloned port births under the outer rule, not once per wrapper. Whole-execution teardown revokes the owner; it is not another runnable rewrite. |
| Core surviving-port transfers | `fan_eraser_reduction`, `replicator_eraser_reduction`, `practical_eraser_reduction` and surplus branches of `practical_pair_consume` wrap existing branch ports in new erasers. `replicator_fan_reduction` and `replicator_replicator_reduction` reuse old auxiliary ports as new principals, clone/connect the variable-arity grid, and change owner/slot/polarity/Delta-level roles. | Preserve the old and new generation-bearing owner references of surviving ports, even though port generation is unchanged. Include new nodes/cloned ports, deleted principal ports/wires, each changed slot property and old/new auxiliary membership. Cardinalities derive from actual arities, including the Cartesian product, not a fixed small record cap. |
| Canonicalization and eraser index | `delta_serial_pair` is the decay-first dispatch owner; the final `delta_serial_run` pairing certification writes `replicator.status = UNPAIRED` without rewiring. `delta_serial_erasers_seed` and practical-erase swap removal rebuild/maintain the eraser index. | Status changes need a mutation stamp. Reseeding, positions and swap removal are rebuildable index work, not logical graph publication. |
| CPU wave | `delta_cpu_job`, `delta_cpu_claim`, `delta_cpu_conflict`, `delta_cpu_release`, `delta_cpu_commit`, `delta_cpu_wave`, and frontier/refresh/prepared/push form the observed path. Worker stores change wire endpoints/back-references; joined cleanup erases dead wires/internal ports and calls record-only `destroy_node_record`. | Claims and job discovery are not publication. Successful wave publication follows join, claim release, erasure/retirement and payload settlement under coordinator ownership. Shared incident wires conflict; sharing only an untouched boundary owner is distinct. |
| Reserved constructors | `delta_net_stage_spend_node`/`spend_port`, staged agent/eraser/fan/replicator constructors, `discard_partial_node`, and `delta_net_stage_connect` write arena records directly. Precharge-growth/leaf helpers own their credit. | Birth/spend/back-reference writes remain private until the enclosing rule publishes. Partial-constructor erasure produces no runnable birth. A copied slot reservation is not an independent notification owner. |
| Finish protocol | `delta_net_prepare_finish`, `delta_net_discard_finish`, `delta_net_commit_finish`, private `delta_net_publish_finish` and `delta_net_retire_finish` split preparation, moves and cleanup. Empty erasers can be retired before external moves. | The function named publish is not the stable notification boundary. Include final result/activation/continuation/scope moves, discarded branches, operation retirement and deferred stage settlement in the enclosing rule's outcome. |
| Practical same-generation fields | Call assertion/continuation `semantic_id` and payload, `delta_net_compact_tail_carriers` owner/position/composed Delta offsets, `delta_net_stage_identity` offset, template slot copies, branch `type_id`, effect/occurrence/source ordering, replicator status/Delta copies and unary-identity splice all have existing direct stores. | Node/port versions must cover value/kind/vector/slot changes, not only wiring or slot reuse. Origin/order allocators are distinct semantic metadata; later subscriptions track actual dependencies rather than invalidating every preparation on any counter change. |
| Cell and handler post-plan work | `delta_net_cell_rule` installs holder/root/connectivity after `plan.commit`, marks a frozen authority USED and releases its holder; `delta_net_cell_release_holder` can convert the existing node to an eraser. Perform/thaw authorize before commit and explicitly erase that authorization on failure; read/write/freeze have different ownership paths. `delta_net_request_resume` finishes, clears the request and advances ordered commits. | Publish only after these post-plan operations and checked destruction/deferred settlement. Preserve in-place node/port identities and authority/request states; do not collapse asymmetric abort paths into a generic rollback. |
| Storage layout ownership | `StorageRuntime.init/free`, `register_layout`, `runtime_owns_layout`, `allocate_shared_bytes` and the `register_type_registry` wrapper close the layout-table surface. Layout entries carry runtime identity, slot ID and generation; accepted registration installs `type_layouts[type_id]` and the immutable descriptor. | Same-descriptor re-registration returns the existing handle; contradictory re-registration fails `STORAGE_INVALID_LAYOUT` and is **not** a new publication. Control-byte accounting is not a semantic version. `register_type_registry` has only definition/test callers currently; future embedding wiring is not certified. |
| Storage consumers | `storage_metadata`, `byte_length`, `copy_all`, `retained_bytes`, and transient acquire/drop read guards feed host argument snapshots, share/erase policy, storage attachment/copy, validation and footprint accounting. | Job-owned copied bytes are not writes to storage. Subscription dimensions include record/owner identity, policy and content publication; read guards/accounting counters alone are not semantic versions. |
| Native binding and service gates | `DeltaHostService.register_handler`, `delta_host_binding`, `delta_host_prepare`, `delta_host_operation_valid`, `delta_host_conflicts`, `delta_host_next_job`, `delta_host_invoke`, snapshot/has_work and retained-byte accounting close enrollment and worker scheduling. | Enrollment is pre-start activation seeding. Binding lookup revalidates program identity/effect epoch/descriptor; it is not a cached grant. Queued/running/retained/complete/cancel transitions and availability broadcasts are service progress, with ordered/nonreentrant/resource conflicts preserved. Host callbacks never mutate graph arenas; pump/result materialization/request resume owns graph publication. |
| Authority/alias/request closure | `delta_net_request_find/peek/argument/count`, `delta_net_effect_control_valid`, alias/bucket/authority/slot/free-alias helpers, authorize/share/erase, affine-capture/live-Cell checks, console-operation classification, effect budget/control-byte helpers and handler `next_origin++` are accounted for. | Alias insertion/removal, authority state, active/submitted/cancelled requests, request sequence and ordered commits require distinct metadata versions. Control byte/budget queries are accounting; table lookups are readers. A graph SlotRef generation does not version an alias table or handler scope. |
| Registry and code lifetime | `clone_runtime_type_descriptor/registry`, execution `metadata.types` clone/install/deinit, `TypeRegistry.deinit`, `TypeDescriptor.deinit`, clone pattern/layout helpers, method/build/dispatch-result destructors, `net_native_scan` and `NetNativeContext.deinit` identify persistent versus temporary owners. | Execution registry adoption/retirement is persistent metadata, not graph payload credit. Initialization scan and native-code teardown belong to activation/code eligibility. Transient dispatch binding/format buffers are neither registry publication nor code invalidation. |
| Indexed closure | `delta_vk_export`, encode graph/strings/pending requests, export authorities/resource-lease validation, type/generic failure staging, `DeltaVulkanSession.init/deinit`, create/free/validate/reduce/reference/cancel, and the existing import/authority/type owners cover the lease boundary. | Request boundary words, next-origin, ordered-commit/authority flags, registry replacement, text ownership and host resource releases publish only at the validated fenced import boundary. Diagnostic-only staged registries do not install. Device IDs are not host SlotRefs. All ownership/peak/version integration stays H-gated. |

### Owner decisions needed by D02 implementation

1. A successful host rule's notification boundary is **after** its nested stage
   and finish destructors, checked retirements, Cell/handler post-plan changes,
   and accounting settlement. The coordinator must not deliver while any
   participant can still write the batch. Stage flags and `net_publish_eraser`
   remain local ownership/index operations, not scheduler delivery.
2. A CPU stale-claim failure occurs before `pool.available.broadcast`:
   `delta_cpu_wave` releases claims and settles without starting graph writers.
   It therefore has no successful graph mutation to publish. A failure after
   an executed/joined wave is different: retain exact invalidation/retirement
   information and the ordered failure, never label it a rolled-back private abort.
3. Cell root capacity/credit is precharged and reserved **before** `plan.commit`;
   the current post-plan root/holder installation has no separate recoverable
   allocation branch. Notification storage must also be admitted before that
   irreversible boundary. Later cleanup failure cannot undo the published
   effect; retain its owner/failure without issuing runnable-success notification.
4. Private birth-and-abort is not runnable work. A failure after touching an old
   published boundary is not equivalent to that case. Metadata publication that
   genuinely survives graph abort (e.g. type interning) retains its independent
   version/publication obligation.
5. Notification capacity must cover actual live/high-water and variable-arity
   touched references; admit all new backing before mutation, including any
   old-plus-new replacement peak. No allocation, silent drop or fallible capacity
   repair is permitted after the mutation has become irreversible. Generation
   stamps, touched-record versions, boundary connectivity and owner lifetime are
   separate checks.
6. D02–D08 implement and verify the mapped host notification/metadata consumers.
   H implements the existing indexed ownership/reconciliation boundary after its
   C/D/E prerequisites. One agent's raw final sentence inverted that dependency;
   **D02 is not blocked on H**. Unsupported arbitrary embedding pointer writes
   are not certified; newly admitting one requires adding it to this coverage
   and notification contract, not a steady-state scan exception.

**D01 acceptance:** source-owner inventory complete with these explicit
implementation/release obligations. D02 stable notification records, D04
subscriptions, D07 metadata invalidation and D08 differential completeness remain
unimplemented. No incremental scheduler or indexed capability is enabled by this
inventory acceptance.
