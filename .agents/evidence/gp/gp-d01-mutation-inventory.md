# GP-D01 runtime readiness mutation inventory (current-source handoff)

Snapshot: 2026-09-09, refreshed from source while C07/C08 ownership work is in
progress. **GP-C07/C08 remain open; GP-D behavior is not enabled or accepted.**
This handoff replaces the stale host/effect hold rows. It records mutation families,
actual direct-write forms, existing observation hooks, and unresolved integration
work; neither symbol discovery nor grep counts establish notification completeness.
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
  ports, and calling `destroy_node_record`. The joined, retired wave is the
  publication point; worker stores and the wave epoch are not readiness events.
  Its captured footprint is useful input to a change record, but cannot cover
  coordinator practical mutations that are not worker jobs.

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
Runtime type metadata **can grow** through `delta_net_intern_unary`,
`delta_net_runtime_type`, constructor inference in `delta_net_data_operation`,
function result-type resolution, and host `HOST_TYPE` materialization.
`delta_net_prepare_leaf`/generic-rule preparation also call metadata dispatch;
`commit=false` means no runnable graph publication, not “all memory is immutable.”
The transitive registry/cache write closure still needs exact version ownership.

`src/mitos_jit.c3`: `net_native_identity` checks runtime/image pointers, type owner/
epoch, method counts and generic epochs; `net_native_region_current` compares
operation/primitive metadata. Failure sets `invalidated` and increments its
counter. `NetNativeContext.ready` is **code eligibility**, not graph readiness.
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
arrays/text and arena capacity before host mutation. It pushes mapped roots/nodes/
ports/wires, releases/replaces old payload vectors, assigns **whole Node/Port/Wire
records**, erases removed original port/wire generations, and updates/removes
interfaces. `src/delta_vulkan_effects.c3:delta_vk_commit_authorities` rebuilds aliases,
updates authority state/root/holder/ordered commits, and performs final native
resource releases. `src/delta_vulkan_image.c3:delta_vk_stage_types` validates and
remaps appended types; import temporarily installs the staged registry and restores
it if preparation fails. The successful import plus caller `next_origin` and device
boundary/request publication is the host-facing boundary. An indexed ID must be
translated through these mappings; do not notify using it as a host SlotRef.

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

1. No GP-D change record/version/waiter protocol is implemented. This is an
   evidence-backed family inventory, not D01 acceptance or D08 differential proof.
   Every family above still needs an instrumented boundary and an exact old/new
   footprint (including discarded and surviving boundary ports) before enabling
   incremental discovery. Variable arity cannot be replaced by a fixed small cap.
2. Nested/local stage flags and eraser publication are not a single outer commit
   protocol. The Cell post-plan root/authority transitions, disconnected host result
   construction, finish callers, cleanup failure and retirement retry must be
   explicitly classified. Private stage aborts may currently touch the eraser
   index; they must not become runnable notifications in D02.
3. Direct metadata writes need distinct version owners: type interning and
   transitive dispatch/cache updates, handler/closure identity, Cell/resource
   alias state, request availability/sequence and service progress. The complete
   transitive registry/index implementation behind `dispatch_method`,
   `resolve_method_result_type`, and constructor/type interning was not audited
   here. Compiler/image construction is mapped at finalization, not as an
   exhaustive inventory of every frontend descriptor write or external image edit.
4. Indexed import has no exact change log. In particular `delta_vk_import` ignores
   the return of `destroy_node_record` for removed original nodes; do not infer
   successful semantic retirement solely from validated device words. Its
   no-failure-after-first-publication assumption and eligibility restrictions must
   be discharged for each admitted payload/authority family before D02 integration.
   Other void/ignored cleanup sites must be classified by their admitted node kind,
   not blanket-certified from a helper name.
5. Storage API writers/attachment are traced, but no storage-version subscription
   exists. Arbitrary embedding writes outside these inspected APIs and transitive
   metadata clients are not certified. Such a newly admitted mutation is a release
   blocker, not a cache exception or license for a steady-state full scan.
6. Host/effect branches and current atomic charging are no longer “awaiting owner
   refresh,” but concurrent C07/C08 producer/admission fixes still require their
   owner's executable evidence. This document does not seal them or assert that
   stale/cancel/failure/teardown cases have passed validation.

## Smallest D02 integration surface

This is the proposed next cut, not an existing API or acceptance claim:

1. Give the existing execution/stage/owned CPU-job path one bounded, charged
   **outer-publication change accumulator**. Record generation-bearing old/new
   endpoints, created/retired references and named metadata-domain changes. Use
   the existing reservation/retirement ownership rather than another arena or
   semantic root. Reserve notification capacity before the first irreversible
   mutation; a completed change must not be droppable on overflow.
2. Instrument common topology primitives (`connect`, `disconnect`, `splice`,
   `delta_net_move_port`, stage connect and destruction) as **record-only**
   operations, plus explicit direct owner/slot/kind/vector/payload/authority
   writers listed above. Helpers without an execution observer must continue to
   support the independent serial reference; they must not become scheduler
   adapters. Do not turn private construction or metadata scratch into work.
3. Flush only at the complete coordinator leaf/core rewrite or joined CPU-wave
   boundary, after outer metadata changes and settled cleanup. Add explicit
   service events for request publish/resume/cancel/retire and coordinator host
   materialization; fold nested effect/finish/template stages into that outer
   record. Preserve a failed-publication/retirement outcome without advertising
   runnable success. Observe initial compile/activation once, not per constructor.
4. Treat Vulkan as a separate validated lease producer: initially collect the
   exact host mappings changed by import and publish after graph, authority,
   type and request-boundary reconciliation. This does not instrument device
   incremental discovery or accept GP-H/I. The shared C/GLSL family list above
   remains mandatory when device-side notifications are introduced.
5. Keep current serial discovery/checkpoints independent while wiring the
   notification contract. A one-bit dirty flag or global epoch can invalidate
   everything but cannot satisfy exact affected-work delivery. Establish bounded
   fan-out, duplicate handling and metadata ownership before D03–D07 consumers;
   compare admissible obligations at stable boundaries in D08, then remove
   steady-state oracle scans only under D09. Do not claim acceptance from this map.
