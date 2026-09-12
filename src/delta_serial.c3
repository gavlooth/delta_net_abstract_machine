module delta_net_abstract_machine;

// The scheduler follows parent/child connectivity from the explicit interface.
// Its work list contains graph ports, never expressions, values, or call frames.
// Each successful rewrite restarts that traversal: no stale cursor can select a
// commutation ahead of a newly exposed outer beta contraction or unpaired merge.
enum DeltaReductionStatus
{
 DELTA_REDUCTION_DONE,
 DELTA_REDUCTION_BLOCKED,
 DELTA_REDUCTION_INVALID_NET,
 DELTA_REDUCTION_STEP_LIMIT,
 DELTA_REDUCTION_NODE_LIMIT,
 DELTA_REDUCTION_METADATA_LIMIT,
 DELTA_REDUCTION_ALLOCATION_FAILED,
 DELTA_REDUCTION_RULE_ERROR,
 DELTA_REDUCTION_CANCELLED,
}

enum DeltaLeafStatus
{
 DELTA_LEAF_BLOCKED,
 DELTA_LEAF_DONE,
 DELTA_LEAF_REWRITE,
 DELTA_LEAF_ERROR,
}

struct DeltaLeafResult
{
 DeltaLeafStatus status;
 NetRef demand_port;
 usz nodes;
 usz ports;
 usz wires;
 usz payload_bytes;
 String diagnostic;
 // Borrowed until the next callback/commit. Every entry must be an already
 // demanded, independently pure CHILD dependency owned by this practical node.
 NetRef[] demand_ports;
 // Coordinator-only structural preparation may be moved ahead of another
 // pure dependency. It must not commit effects or discover semantic errors.
 bool parallel_prepare;
}

// Probe (commit=false) must not mutate the graph. REWRITE declares peak new
// records and payload/scratch bytes, not net growth after retiring old records.
// The reducer reserves arena records before commit=true. The callback must
// acquire any fallible payload/storage resources before its first mutation.
// Commit performs exactly one bounded local rewrite and returns REWRITE; ERROR
// must leave connectivity unchanged. The callback may not recursively evaluate
// a body or run a reducer. diagnostic is borrowed and copied immediately.
// BLOCKED may request one CHILD port owned by the demanded practical node;
// INVALID_NET_REF means no dependency can make progress. DONE certifies WHNF
// only at that demanded port; root DONE terminates practical, not lambda mode.
alias DeltaLeafRewrite = fn DeltaLeafResult(Net*, NetRef, bool, void*);

alias DeltaLeafPreparation = fn bool(Net*, NetRef, void*);
alias DeltaCancellationProbe = fn bool(void*);
// Optional integrated work preparation at quiescence, after publication has
// drained and before any coordinator lease. It must not mutate the graph.
alias DeltaCoordinatorPrepare = fn DeltaReductionStatus(Net*, void*);
// Optional execution-owned capacity admission. It reserves only arena storage;
// the Delta interaction rules and the standalone reference path stay unchanged.
alias DeltaArenaCapacityReserve = fn DeltaReductionStatus(Net*, usz, usz, usz, void*);
// Core rules admit peak auxiliary/template bytes separately from arena pages
// and practical leaf staging. Settlement follows temporary frees and mutation,
// including failed rewrites; callbacks must be supplied together or left null.
alias DeltaCorePayloadAdmission = fn DeltaReductionStatus(Net*, usz, void*);
struct DeltaReductionConfig
{
 ulong max_steps;
 usz max_nodes;
 usz max_metadata_bytes;
 bool normalize_lambda;
 DeltaCoordinatorPrepare coordinator_prepare;
 void* coordinator_context;
 DeltaLeafRewrite leaf;
 // Explicit capability for integrated rules whose local rewrites preserve all
 // graph invariants. Replacing leaf revokes it without changing this field.
 DeltaLeafRewrite trusted_leaf;
 void* leaf_context;
 DeltaLeafPreparation prepare_leaf;
 // Matching integrated classifiers may retain an existing coordinator lease.
 // They must only inspect metadata: no foreign calls, blocking, graph mutation
 // or escaping pointers. Replacing prepare_leaf revokes this capability.
 DeltaLeafPreparation trusted_prepare;
 uint workers;
 // Bounded frontier capacity, independent of worker count; zero selects the
 // CPU scheduler default. Each worker may commit several disjoint jobs.
 uint cpu_batch_size;
 // Invoked only at coordinator quiescence. Cross-thread request publication
 // belongs to the callback (for example an atomic flag); callbacks never run
 // concurrently with graph rewrites.
 DeltaCancellationProbe cancelled;
 void* cancellation_context;
 DeltaArenaCapacityReserve reserve_arenas;
 void* arena_reservation_context;
 DeltaCorePayloadAdmission reserve_core_payload;
 DeltaCorePayloadAdmission settle_core_payload;
 void* core_payload_context;
 DeltaWorkspaceReserve reserve_workspace;
 DeltaWorkspaceRelease release_workspace;
 void* workspace_context;
 // Publisher-owned D04 association keys. The execution publishes its current
 // phase_version (nonzero, incremented at each serial phase transition) and
 // metadata_version (cloned program type-registry epoch) into the seed config
 // before work.init; waiters capture both and sweep requires exact equality.
 // Low-level callers must supply explicit nonzero values; zero is refused.
 ulong phase_version;
 ulong metadata_version;
 // Optional stable-boundary mutation observation. The pair is all-or-nothing;
 // the journal is borrowed and must already be initialized for this Net.
 DeltaMutationSink mutation_sink;
 // Internal metadata-only delivery may share the trusted reducer's validation
 // boundary. Replacing the sink revokes this capability; external observers
 // still require a checked graph before each delivered publication batch.
 DeltaMutationSink trusted_mutation_sink;
 void* mutation_context;
 DeltaMutationJournal* mutation_journal;
}

struct DeltaRuleCounters
{
 ulong beta;
 ulong fan_replication;
 ulong auxiliary_fan_replication;
 ulong replicator_annihilation;
 ulong replicator_commutation;
 ulong eraser_eraser;
 ulong fan_erasure;
 ulong replicator_erasure;
 ulong unpaired_merge;
 ulong unpaired_decay;
 ulong reachability_erasure;
 ulong erased_nodes;
 ulong practical;
 ulong phase_changes;
 ulong pairing_certifications;
}

struct DeltaReductionResult
{
 Allocator allocator;
 String diagnostic;
 DeltaReductionStatus status;
 DeltaRuleCounters counters;
 ulong steps;
 bool phase_two;
 bool canonical;
 // Unlike an ordinary speculative rule rejection, failed ownership settlement
 // cannot fall back to another mutation, even when no diagnostic was published.
 bool core_payload_settlement_failed;
 char[] diagnostic_buffer;
 usz workspace_bytes;
 DeltaWorkspaceRelease release_workspace;
 void* workspace_context;
 DeltaCpuCounters cpu;
}

fn bool DeltaReductionResult.ok(&self) => self.status == DELTA_REDUCTION_DONE;

fn void DeltaReductionResult.deinit(&self)
{
 if (self.allocator) alloc::free(self.allocator, self.diagnostic_buffer);
 if (self.workspace_bytes) self.release_workspace(self.workspace_bytes, self.workspace_context);
 *self = {};
}

struct DeltaSerialVisit @private
{
 NetRef port;
 // CPU discovery retains the generation-bearing source across coordinator
 // preparations; the serial traversal still consumes the cached target.
 NetRef outgoing;
 bool leave;
}

struct DeltaSerialWalk @private
{
 DeltaSerialVisit[] pending;
 uint[] ports_seen;
 uint[] nodes_seen;
 DeltaEraserWork erasers;
 uint epoch;
 usz used;
 usz bytes;
 bool cycle;
 Allocator allocator;
 usz workspace_bytes;
 DeltaWorkspaceRelease release_workspace;
 void* workspace_context;
}

fn void DeltaSerialWalk.free(&self)
{
 alloc::free(self.allocator, self.pending);
 alloc::free(self.allocator, self.ports_seen);
 alloc::free(self.allocator, self.nodes_seen);
 alloc::free(self.allocator, self.erasers.references);
 alloc::free(self.allocator, self.erasers.positions);
 if (self.workspace_bytes) self.release_workspace(self.workspace_bytes, self.workspace_context);
 *self = {};
}

// Publisher-owned D04 phase version. The runtime publishes its current
// phase_version into the seed config; the serial reducer owns the increment
// at each phase transition via the leaf-context runtime. Wraps to nonzero
// (zero is never a valid published phase).
fn void delta_net_advance_phase(DeltaNetRuntime* runtime) @private
{
	if (!runtime) return;
	runtime.phase_version++;
	if (!runtime.phase_version) runtime.phase_version = 1;
}

// Publisher-owned D04 phase version helper is delta_net_advance_phase above.
// Metadata version is the cloned program type-registry epoch, read directly
// at bind/drift/sweep sites (no helper): audit confirms it is the sufficient
// conservative mutable metadata scalar; other relevant domains are immutable
// or orthogonally journal-stamped.

fn void delta_serial_error(DeltaReductionResult* result,
 DeltaReductionStatus status, String message) @private
{
 result.status = status;
 usz length = (usz)message.len;
 if (length > (usz)result.diagnostic_buffer.len) length = result.diagnostic_buffer.len;
 if (length) result.diagnostic_buffer[:length] = message[:length];
 result.diagnostic = (String)result.diagnostic_buffer[:length];
}

fn bool delta_serial_reserve_workspace(DeltaReductionConfig* config,
 DeltaReductionResult* result, usz bytes) @private
{
 if (!config.reserve_workspace && !config.release_workspace) return true;
 if (!config.reserve_workspace || !config.release_workspace)
 {
  result.status = DELTA_REDUCTION_RULE_ERROR;
  result.diagnostic = "Delta workspace reservation requires paired reserve and release callbacks";
  return false;
 }
 if (bytes && !config.reserve_workspace(bytes, config.workspace_context))
 {
  result.status = DELTA_REDUCTION_METADATA_LIMIT;
  result.diagnostic = "Delta workspace metadata byte budget exhausted";
  return false;
 }
 return true;
}

fn NetRef delta_serial_principal(Node* node) @private
{
 switch (node.type)
 {
 case FAN: return node.agent.fan.principal;
 case REPLICATOR: return node.agent.replicator.principal;
 case ERASER: return node.agent.eraser.principal;
 default: return node.agent.practical.principal;
 }
}

fn NetRef delta_serial_peer(Net* net, NetRef port) @private
{
 Port* value = net.ports.get_ref(port);
 return other_endpoint(net, value.wire_id, port);
}

// Conservative high-water accounting includes empty arena slots and scheduler
// metadata. Reserving spare pages is allowed on allocation failure, but no graph
// mutation is allowed. Zero budgets are literal zero, never an unlimited mode.
fn bool delta_serial_reserve(Net* net, DeltaReductionConfig* config,
 DeltaReductionResult* result, usz scratch, usz nodes, usz ports,
 usz wires, usz payload, bool step = true) @private
{
 if (step && result.steps >= config.max_steps)
 {
  delta_serial_error(result, DELTA_REDUCTION_STEP_LIMIT, "Delta rewrite step budget exhausted");
  return false;
 }
 if (net.nodes.live_count > config.max_nodes
  || nodes > config.max_nodes - net.nodes.live_count)
 {
  delta_serial_error(result, DELTA_REDUCTION_NODE_LIMIT, "Delta peak node budget exhausted");
  return false;
 }
 usz bytes;
 usz growth;
 if (!replicator_net_owned_bytes(net, &bytes)
  || !replicator_footprint_add(bytes, scratch, &bytes)
  || !replicator_footprint_add(bytes, payload, &bytes)
  || !replicator_arena_growth(net.nodes.next_id, net.nodes.free_count,
   net.nodes.pages.size, net.nodes.pages.capacity,
   stable_slot_arena::STABLE_SLOT_PAGE_CAPACITY{Node},
   (usz)stable_slot_arena::StableSlotPage{Node}::size, nodes, &growth)
  || !replicator_footprint_add(bytes, growth, &bytes)
  || !replicator_arena_growth(net.ports.next_id, net.ports.free_count,
   net.ports.pages.size, net.ports.pages.capacity,
   stable_slot_arena::STABLE_SLOT_PAGE_CAPACITY{Port},
   (usz)stable_slot_arena::StableSlotPage{Port}::size, ports, &growth)
  || !replicator_footprint_add(bytes, growth, &bytes)
  || !replicator_arena_growth(net.wires.next_id, net.wires.free_count,
   net.wires.pages.size, net.wires.pages.capacity,
   stable_slot_arena::STABLE_SLOT_PAGE_CAPACITY{Wire},
   (usz)stable_slot_arena::StableSlotPage{Wire}::size, wires, &growth)
  || !replicator_footprint_add(bytes, growth, &bytes)
  || bytes > config.max_metadata_bytes)
 {
  delta_serial_error(result, DELTA_REDUCTION_METADATA_LIMIT, "Delta graph and metadata byte budget exhausted");
  return false;
 }
 if (!delta_serial_mutation_grow(net, config, result, nodes, ports, wires))
 { return false; }
 if (config.reserve_arenas)
 {
  DeltaReductionStatus status = config.reserve_arenas(
   net, nodes, ports, wires, config.arena_reservation_context);
  if (status != DELTA_REDUCTION_DONE)
  {
   delta_serial_error(result, status, "Could not admit Delta rewrite arena capacity");
   return false;
  }
  return true;
 }
 if (!net.nodes.try_reserve(nodes) || !net.ports.try_reserve(ports)
  || !net.wires.try_reserve(wires))
 {
  delta_serial_error(result, DELTA_REDUCTION_ALLOCATION_FAILED, "Could not reserve Delta rewrite arena records");
  return false;
 }
 return true;
}

fn bool delta_serial_reserve_core_payload(Net* net, DeltaReductionConfig* config,
 DeltaReductionResult* result, usz bytes) @private
{
 if (!config.reserve_core_payload && !config.settle_core_payload) return true;
 if (!config.reserve_core_payload || !config.settle_core_payload)
 {
  delta_serial_error(result, DELTA_REDUCTION_RULE_ERROR,
   "Delta core payload admission requires both reserve and settlement callbacks");
  return false;
 }
 DeltaReductionStatus status = config.reserve_core_payload(
  net, bytes, config.core_payload_context);
 if (status == DELTA_REDUCTION_DONE) return true;
 delta_serial_error(result, status, "Could not admit Delta core rewrite payload");
 return false;
}

fn bool delta_serial_settle_core_payload(Net* net, DeltaReductionConfig* config,
 DeltaReductionResult* result, usz bytes) @private
{
 if (!config.settle_core_payload) return true;
 DeltaReductionStatus status = config.settle_core_payload(
  net, bytes, config.core_payload_context);
 if (status == DELTA_REDUCTION_DONE) return true;
 result.core_payload_settlement_failed = true;
 // Cleanup failure cannot replace an earlier allocation/rule diagnostic.
 if (result.status == DELTA_REDUCTION_DONE || result.status == DELTA_REDUCTION_BLOCKED)
 {
  delta_serial_error(result, status, "Could not settle Delta core rewrite payload");
 }
 return false;
}
// Observer admission is deliberately strict: an observer may only accompany
// the integrated reducer whose writes are instrumented below. Raw/untrusted
// leaf callbacks cannot provide a complete stable-boundary record.
fn bool delta_serial_validate_mutations(Net* net,
 DeltaReductionConfig* config, DeltaReductionResult* result) @private
{
 bool sink = config.mutation_sink != null;
 bool journal = config.mutation_journal != null;
 if (sink != journal)
 {
  delta_serial_error(result, DELTA_REDUCTION_RULE_ERROR,
   "Mutation observation requires sink and journal together");
  return false;
 }
 if (!sink) return true;
 if (!config.mutation_journal.net
  || config.mutation_journal.net != net)
 {
  delta_serial_error(result, DELTA_REDUCTION_RULE_ERROR,
   "Mutation journal belongs to a different Net");
  return false;
 }
 if (config.leaf && !delta_serial_trusted(config))
 {
  delta_serial_error(result, DELTA_REDUCTION_RULE_ERROR,
   "Mutation observation requires a trusted integrated leaf callback");
  return false;
 }
 if (config.prepare_leaf
  && (!config.trusted_prepare || config.prepare_leaf != config.trusted_prepare))
 {
  delta_serial_error(result, DELTA_REDUCTION_RULE_ERROR,
   "Mutation observation requires a trusted integrated preparation callback");
  return false;
 }
 return true;
}

fn bool delta_serial_mutation_grow(Net* net, DeltaReductionConfig* config,
 DeltaReductionResult* result, usz nodes, usz ports, usz wires) @private
{
 if (!config.mutation_journal) return true;
 if (net_mutation_reserve_growth(net, nodes, ports, wires, 0)) return true;
 DeltaReductionStatus failure = config.mutation_journal.failure;
 if (failure == DELTA_REDUCTION_BLOCKED || failure == DELTA_REDUCTION_RULE_ERROR
  || failure == DELTA_REDUCTION_ALLOCATION_FAILED
  || failure == DELTA_REDUCTION_METADATA_LIMIT)
 {
  delta_serial_error(result, failure,
   failure == DELTA_REDUCTION_ALLOCATION_FAILED
    ? "Could not reserve mutation journal capacity"
    : "Could not admit mutation journal capacity");
 }
 else
 {
  delta_serial_error(result, DELTA_REDUCTION_METADATA_LIMIT,
   "Could not admit mutation journal capacity");
 }
 return false;
}

fn bool delta_serial_trusted(DeltaReductionConfig* config) @private
{
 return config.trusted_leaf && config.trusted_leaf == config.leaf;
}

fn void delta_serial_touch_node(Net* net, NetRef reference) @private
{
 if (reference != INVALID_NET_REF && net.nodes.contains_ref(reference))
 { net_mutation_touch_node(net, reference); }
}

fn void delta_serial_touch_port(Net* net, NetRef reference) @private
{
 if (reference != INVALID_NET_REF && net.ports.contains_ref(reference))
 { net_mutation_touch_port(net, reference); }
}

fn void delta_serial_touch_wire(Net* net, NetRef reference) @private
{
 if (reference != INVALID_NET_REF && net.wires.contains_ref(reference))
 { net_mutation_touch_wire(net, reference); }
}

fn void delta_serial_coordinator_begin(Net* net) @private
{
 net.nodes.begin_coordinator();
 net.ports.begin_coordinator();
 net.wires.begin_coordinator();
 net.interfaces.begin_coordinator();
}

fn void delta_serial_coordinator_end(Net* net) @private
{
 net.interfaces.end_coordinator();
 net.wires.end_coordinator();
 net.ports.end_coordinator();
 net.nodes.end_coordinator();
}

// CPU discovery may retain pending source ports across a preparation, but no
// visited slot mark survives mutation: destroyed IDs may already be reused.
fn void DeltaSerialWalk.invalidate(&self)
{
 self.cycle = false;
 if (self.epoch >= uint::max - 2)
 {
  foreach (&seen : self.ports_seen) *seen = 0;
  foreach (&seen : self.nodes_seen) *seen = 0;
  self.epoch = 0;
 }
 self.epoch += 2;
}

fn void DeltaSerialWalk.reset(&self)
{
 self.used = 0;
 self.invalidate();
}

fn bool delta_serial_walk_bytes(usz ports, usz nodes, bool erasers, usz* bytes) @private
{
 usz component;
 return replicator_footprint_multiply(ports,
   2 * (usz)DeltaSerialVisit::size + (usz)uint::size, bytes)
  && replicator_footprint_multiply(nodes, (usz)uint::size
   + (erasers ? (usz)NetRef::size + (usz)usz::size : 0), &component)
  && replicator_footprint_add(*bytes, component, bytes)
  && replicator_footprint_add(*bytes, 512, bytes)
  && ports <= (usz)sz::max / 2 && *bytes <= (usz)sz::max;
}

fn bool delta_serial_walk_init(Net* net, DeltaSerialWalk* walk,
 DeltaReductionConfig* config, DeltaReductionResult* result) @private
{
 usz ports;
 usz nodes = (usz)net.nodes.next_id;
 bool erasers = !config.normalize_lambda && config.leaf;
 if (net.ports.next_id > (SlotId)sz::max || net.nodes.next_id > (SlotId)sz::max
  || !replicator_footprint_add((usz)net.ports.next_id, 1, &ports))
 {
  delta_serial_error(result, DELTA_REDUCTION_METADATA_LIMIT, "Delta traversal metadata exceeds addressable memory");
  return false;
 }
 if (ports <= (usz)walk.ports_seen.len && nodes <= (usz)walk.nodes_seen.len)
 {
  walk.reset();
  return true;
 }
 usz port_capacity = ports;
 usz node_capacity = nodes;
 if ((usz)walk.ports_seen.len <= (usz)sz::max / 2
  && port_capacity < (usz)walk.ports_seen.len * 2)
 { port_capacity = (usz)walk.ports_seen.len * 2; }
 if ((usz)walk.nodes_seen.len <= (usz)sz::max / 2
  && node_capacity < (usz)walk.nodes_seen.len * 2)
 { node_capacity = (usz)walk.nodes_seen.len * 2; }
 usz bytes;
 usz owned;
 usz peak;
 // Spare traversal capacity is optional. Retry the exact requirement before
 // reporting a limit, so geometric growth never manufactures exhaustion.
 if (!delta_serial_walk_bytes(port_capacity, node_capacity, erasers, &bytes)
  || !replicator_net_owned_bytes(net, &owned)
  || !replicator_footprint_add(owned, bytes, &peak)
  || peak > config.max_metadata_bytes)
 {
  port_capacity = ports;
  node_capacity = nodes;
  if (!delta_serial_walk_bytes(ports, nodes, erasers, &bytes))
  {
   delta_serial_error(result, DELTA_REDUCTION_METADATA_LIMIT, "Delta traversal metadata exceeds addressable memory");
   return false;
  }
 }
 if (!delta_serial_reserve(net, config, result, bytes, 0, 0, 0, 0, false)) return false;
 // No traversal is live here. Release old allocations before acquiring their
 // replacements: the charged scratch is the actual peak, not two copies.
 if (walk.allocator) walk.free();
 // The estimate already includes the separately retained diagnostic buffer.
 usz workspace_bytes = bytes - 512;
 DeltaReductionStatus prior_status = result.status;
 String prior_diagnostic = result.diagnostic;
 if (!delta_serial_reserve_workspace(config, result, workspace_bytes))
 {
  if (result.status != DELTA_REDUCTION_METADATA_LIMIT
   || (port_capacity == ports && node_capacity == nodes)) return false;
  // Shared admission can reject optional spare capacity even when the static
  // bound permits it. Preserve already admitted native work and try only the
  // actual requirement, just as for the static metadata bound above.
  port_capacity = ports;
  node_capacity = nodes;
  if (!delta_serial_walk_bytes(ports, nodes, erasers, &bytes)
   || !delta_serial_reserve(net, config, result, bytes, 0, 0, 0, 0, false))
  { return false; }
  workspace_bytes = bytes - 512;
  if (!delta_serial_reserve_workspace(config, result, workspace_bytes)) return false;
  result.status = prior_status;
  result.diagnostic = prior_diagnostic;
 }
 *walk = { .allocator = result.allocator, .bytes = bytes,
  .workspace_bytes = config.reserve_workspace ? workspace_bytes : 0,
  .release_workspace = config.release_workspace,
  .workspace_context = config.workspace_context };
 DeltaSerialVisit[]? pending_visits = alloc::new_array_try(result.allocator, DeltaSerialVisit, (sz)(port_capacity * 2));
 if (catch pending_visits) { return false; }
 walk.pending = pending_visits;
 uint[]? pending_ports_seen = alloc::new_array_try(result.allocator, uint, (sz)port_capacity);
 if (catch pending_ports_seen) { return false; }
 walk.ports_seen = pending_ports_seen;
 uint[]? pending_nodes_seen = alloc::new_array_try(result.allocator, uint, (sz)node_capacity);
 if (catch pending_nodes_seen) { return false; }
 walk.nodes_seen = pending_nodes_seen;
 if (erasers)
 {
  NetRef[]? pending_erasers = alloc::new_array_try(result.allocator, NetRef, (sz)node_capacity);
  if (catch pending_erasers) return false;
  walk.erasers.references = pending_erasers;
  usz[]? pending_positions = alloc::new_array_try(result.allocator, usz, (sz)node_capacity);
  if (catch pending_positions) return false;
  walk.erasers.positions = pending_positions;
  walk.erasers.rebuild = true;
 }
 foreach (&seen : walk.ports_seen) *seen = 0;
 foreach (&seen : walk.nodes_seen) *seen = 0;
 walk.reset();
 return true;
}

// Full validation remains mandatory on entry, publication, and every raw
// callback traversal. Its sparse owner table is charged only when it is used.
fn bool delta_serial_checkpoint(Net* net, NetRef root_interface,
 DeltaReductionConfig* config, DeltaReductionResult* result, usz scratch) @private
{
 usz bytes;
 if (!replicator_footprint_multiply(net.nodes.live_count,
   2 * (usz)ObservableOriginArity::size, &bytes)
  || !replicator_footprint_add(bytes, (usz)net.ports.next_id, &bytes)
  || !replicator_footprint_add(bytes, scratch, &bytes))
 {
  delta_serial_error(result, DELTA_REDUCTION_METADATA_LIMIT, "Delta traversal metadata exceeds addressable memory");
  return false;
 }
 usz owner_slots = 0;
 for (SlotId id = 0; id < net.nodes.next_id; id++)
 {
  if (!net.nodes.contains_id(id)) continue;
  Node* node = net.nodes.get_ref_id(id);
  if (!is_practical_agent_type(node.type)
   || node.agent.practical.storage == mitos_storage::INVALID_STORAGE_HANDLE) continue;
  ulong owner = node.agent.practical.storage.id;
  if (owner >= (ulong)sz::max)
  {
   delta_serial_error(result, DELTA_REDUCTION_INVALID_NET, "Invalid practical storage owner slot");
   return false;
  }
  if (owner_slots <= (usz)owner) owner_slots = (usz)owner + 1;
 }
 if (!replicator_footprint_add(bytes, owner_slots, &bytes)
  || bytes > config.max_metadata_bytes)
 {
  delta_serial_error(result, DELTA_REDUCTION_METADATA_LIMIT, "Delta validation metadata byte budget exhausted");
  return false;
 }
 if (!delta_serial_reserve(net, config, result, bytes, 0, 0, 0, 0, false)) return false;
 if (!net.interfaces.contains_ref(root_interface)
  || net.interfaces.get_ref(root_interface).type != ROOT)
 {
  delta_serial_error(result, DELTA_REDUCTION_INVALID_NET, "Malformed Delta graph: ownership, polarity, generations, wires, or payload invariants failed");
  return false;
 }
 // Only the validator's extra footprint is new ownership; scratch already
 // includes the admitted walk and diagnostic allocations.
 usz workspace_bytes = bytes - scratch;
 if (!delta_serial_reserve_workspace(config, result, workspace_bytes)) return false;
 DeltaWorkspaceRelease release_workspace = config.release_workspace;
 void* workspace_context = config.workspace_context;
 defer if (release_workspace && workspace_bytes) release_workspace(workspace_bytes, workspace_context);
 if (!validate_net(net))
 {
  delta_serial_error(result, DELTA_REDUCTION_INVALID_NET, "Malformed Delta graph: ownership, polarity, generations, wires, or payload invariants failed");
  return false;
 }
 return true;
}

fn void delta_serial_push(Net* net, DeltaSerialWalk* walk, NetRef outgoing) @private
{
 NetRef target = delta_serial_peer(net, outgoing);
 if (walk.ports_seen[(usz)target.id] == walk.epoch + 1) return;
 walk.pending[walk.used++] = { .port = target, .outgoing = outgoing };
}

struct DeltaSerialMergeMatch
{
 NetRef outer;
 NetRef inner_port;
 NetRef outer_port;
 long offset;
}

struct DeltaSerialPairMatch
{
 NetRef other;
 bool auxiliary;
}

// Pure read guard for the unpaired merge at inner: outer is the auxiliary-side
// replicator, inner_port its principal port, outer_port the auxiliary port it
// faces, and offset that port's delta level. No allocation or mutation.
fn bool delta_serial_merge_match(Net* net, NetRef inner, DeltaSerialMergeMatch* match)
{
 Node* b_node = net.nodes.get_ref(inner);
 if (b_node.type != REPLICATOR || b_node.agent.replicator.observable) return false;
 Replicator* b = &b_node.agent.replicator;
 NetRef bridge_b = b.principal;
 NetRef bridge_a = delta_serial_peer(net, bridge_b);
 Port* a_port = net.ports.get_ref(bridge_a);
 if (a_port.slot.type != AUXILIARY || !net.nodes.contains_ref(a_port.node_id)) return false;
 NetRef a_ref = a_port.node_id;
 Node* a_node = net.nodes.get_ref(a_ref);
 if (a_ref == inner || a_node.type != REPLICATOR) return false;
 Replicator* a = &a_node.agent.replicator;
 if (a.status != UNPAIRED || a.observable) return false;
 long offset = a_port.slot.properties.value.delta_level;
 int128 level_gap = (int128)b.delta_level - (int128)a.delta_level;
 if (b.status != UNPAIRED && !(level_gap >= 0 && level_gap <= (int128)offset)) return false;
 match.outer = a_ref;
 match.inner_port = bridge_b;
 match.outer_port = bridge_a;
 match.offset = offset;
 return true;
}

// Pure read guard for unpaired decay: counts erased branches and reports
// whether the replicator must decay. No allocation or mutation.
fn bool delta_serial_decay_ready(Net* net, NetRef reference, usz* erased)
{
 Node* node = net.nodes.get_ref(reference);
 if (node.type != REPLICATOR) return false;
 Replicator* rep = &node.agent.replicator;
 if (rep.status != UNPAIRED || rep.observable) return false;
 usz count = 0;
 foreach (port : rep.auxiliaries)
 {
  Port* peer = net.ports.get_ref(delta_serial_peer(net, port));
  if (net.nodes.contains_ref(peer.node_id)
   && net.nodes.get_ref(peer.node_id).type == ERASER) count++;
 }
 bool trivial = rep.auxiliaries.len == 1
  && net.ports.get_ref(rep.auxiliaries[0]).slot.properties.value.delta_level == 0;
 if (!count && rep.auxiliaries.len && !trivial) return false;
 *erased = count;
 return true;
}

// Pure read guard for core pair endpoints: 0 no core pair, -1 self-pair, 1
// valid core endpoints with other and the phase-two auxiliary flag. Decay,
// replication phase gating, and diagnostics stay with the reducer caller.
fn int delta_serial_pair_match(Net* net, NetRef reference, bool phase_two, DeltaSerialPairMatch* match)
{
 Node* node = net.nodes.get_ref(reference);
 NetRef principal = delta_serial_principal(node);
 NetRef peer_ref = delta_serial_peer(net, principal);
 Port* peer = net.ports.get_ref(peer_ref);
 if (!net.nodes.contains_ref(peer.node_id)) return 0;
 NetRef other_ref = peer.node_id;
 Node* other = net.nodes.get_ref(other_ref);
 if ((node.type == REPLICATOR && node.agent.replicator.observable)
  || (other.type == REPLICATOR && other.agent.replicator.observable)) return 0;
 bool auxiliary = phase_two && node.type == REPLICATOR
  && other.type == FAN && peer_ref == other.agent.fan.left;
 if (peer.slot.type != PRINCIPAL && !auxiliary) return 0;
 if (reference == other_ref) return -1;
 AgentType a = node.type;
 AgentType b = other.type;
 if (is_practical_agent_type(a) || is_practical_agent_type(b)) return 0;
 match.other = other_ref;
 match.auxiliary = auxiliary;
 return 1;
}

// Compose the ordered auxiliary vector in place of A[i]: d(A[i])+d(B[j]).
// UNKNOWN B is promotable only by section 4's sufficient level constraint.
// Observable source coordinates are not mathematical unpaired replicators.
fn int delta_serial_merge(Net* net, NetRef b_ref,
 DeltaReductionConfig* config, DeltaReductionResult* result, usz scratch) @private
{
 DeltaSerialMergeMatch guard;
 if (!delta_serial_merge_match(net, b_ref, &guard)) return 0;
 NetRef a_ref = guard.outer;
 NetRef bridge_b = guard.inner_port;
 NetRef bridge_a = guard.outer_port;
 long offset = guard.offset;
 Node* b_node = net.nodes.get_ref(b_ref);
 Replicator* b = &b_node.agent.replicator;
 Node* a_node = net.nodes.get_ref(a_ref);
 Replicator* a = &a_node.agent.replicator;
 Port* a_port = net.ports.get_ref(bridge_a);
 usz position = a_port.slot.properties.value.position;
 usz count;
 usz bytes;
 if (!replicator_footprint_add((usz)a.auxiliaries.len - 1,
  (usz)b.auxiliaries.len, &count)
  || !replicator_footprint_multiply(count, (usz)NetRef::size, &bytes)
  || bytes > (usz)sz::max)
 {
  delta_serial_error(result, DELTA_REDUCTION_METADATA_LIMIT, "Unpaired merge auxiliary vector overflow");
  return -1;
 }
 foreach (port : b.auxiliaries)
 {
  int128 sum = (int128)offset + (int128)net.ports.get_ref(port).slot.properties.value.delta_level;
  if (sum < (int128)long::min || sum > (int128)long::max)
  {
   delta_serial_error(result, DELTA_REDUCTION_RULE_ERROR, "Unpaired merge signed delta overflow");
   return -1;
  }
 }
 if (!delta_serial_reserve(net, config, result, scratch, 0, 0, 0, bytes)) return -1;
 if (!delta_serial_reserve_core_payload(net, config, result, bytes)) return -1;
 int action = 1;
 {
  defer if (!delta_serial_settle_core_payload(net, config, result, bytes)) action = -1;
  NetRef[]? pending_combined = alloc::new_array_try(mem, NetRef, (sz)count);
  if (catch pending_combined)
  {
   delta_serial_error(result, DELTA_REDUCTION_ALLOCATION_FAILED, "Could not allocate unpaired merge auxiliary vector");
   return -1;
  }
  NetRef[] combined = pending_combined;
  usz write_index = 0;
  foreach (index, port : a.auxiliaries)
  {
   if ((usz)index != position) { combined[write_index++] = port; }
   else { foreach (child : b.auxiliaries) combined[write_index++] = child; }
  }
  delta_serial_touch_node(net, a_ref);
  delta_serial_touch_node(net, b_ref);
  foreach (child : b.auxiliaries)
  {
   delta_serial_touch_port(net, child);
   Port* child_value = net.ports.get_ref(child);
   child_value.node_id = a_ref;
   child_value.slot.properties.value.delta_level =
    (long)((int128)offset + (int128)child_value.slot.properties.value.delta_level);
  }
  foreach (index, port : combined)
  {
   delta_serial_touch_port(net, port);
   net.ports.get_ref(port).slot.properties.value.position = (usz)index;
  }
  net_account_node_payload_free(net, a_node);
  mem::free(a.auxiliaries);
  a.auxiliaries = combined;
  net_account_node_references_allocate(net, a_node, count);
  NetRef wire = net.ports.get_ref(bridge_b).wire_id;
  delta_serial_touch_wire(net, wire);
  delta_serial_touch_port(net, bridge_a);
  delta_serial_touch_port(net, bridge_b);
  net.wires.erase(wire);
  net.ports.erase(bridge_a);
  net.ports.erase(bridge_b);
  (void)destroy_node_record(net, b_ref);
  result.steps++;
  result.counters.unpaired_merge++;
 }
 return action;
}
// Decay deletes only erased branches; shrinking retains the original allocation
// and its byte charge. Zero branches turn the existing principal into an eraser.
fn int delta_serial_decay(Net* net, NetRef reference,
 DeltaReductionConfig* config, DeltaReductionResult* result, usz scratch) @private
{
 usz erased = 0;
 if (!delta_serial_decay_ready(net, reference, &erased)) return 0;
 Node* node = net.nodes.get_ref(reference);
 Replicator* rep = &node.agent.replicator;
 if (!delta_serial_reserve(net, config, result, scratch, 0, 0, 0, 0)) return -1;
 if (!delta_serial_reserve_core_payload(net, config, result, 0)) return -1;
 int action = 1;
 {
 defer if (!delta_serial_settle_core_payload(net, config, result, 0)) action = -1;
 delta_serial_touch_node(net, reference);
 usz kept = 0;
 foreach (port : rep.auxiliaries)
 {
  NetRef peer_ref = delta_serial_peer(net, port);
  Port* peer = net.ports.get_ref(peer_ref);
  if (net.nodes.contains_ref(peer.node_id)
   && net.nodes.get_ref(peer.node_id).type == ERASER)
  {
   delta_serial_touch_node(net, peer.node_id);
   delta_serial_touch_wire(net, peer.wire_id);
   delta_serial_touch_port(net, peer_ref);
   delta_serial_touch_port(net, port);
   net.nodes.erase(peer.node_id);
   net.wires.erase(peer.wire_id);
   net.ports.erase(peer_ref);
   net.ports.erase(port);
  }
  else
  {
   rep.auxiliaries[kept] = port;
   delta_serial_touch_port(net, port);
   net.ports.get_ref(port).slot.properties.value.position = kept++;
  }
 }
 rep.auxiliaries = rep.auxiliaries[:kept];
 NetRef principal = rep.principal;
  if (!kept)
  {
   delta_serial_touch_node(net, reference);
   net_account_node_payload_free(net, node);
   mem::free(rep.auxiliaries);
   node.type = ERASER;
   node.agent = { .eraser = { .principal = principal } };
   net_publish_eraser(net, reference);
  }
 else if (kept == 1
  && net.ports.get_ref(rep.auxiliaries[0]).slot.properties.value.delta_level == 0)
 {
  NetRef auxiliary = rep.auxiliaries[0];
  delta_serial_touch_port(net, principal);
  delta_serial_touch_port(net, auxiliary);
  delta_serial_touch_node(net, reference);
  (void)splice(net, principal, auxiliary);
  net.ports.erase(principal);
  net.ports.erase(auxiliary);
  (void)destroy_node_record(net, reference);
 }
 result.steps++;
 result.counters.unpaired_decay++;
 }
 return action;
}

// Return 1 only after a real core rewrite, 0 when no core rule applies, -1 on
// failure. In phase two only fan replication changes its principal identity;
// fan fields and port polarities remain in their original readback orientation.
fn int delta_serial_pair(Net* net, NetRef reference,
 DeltaReductionConfig* config, DeltaReductionResult* result, usz scratch) @private
{
 DeltaSerialPairMatch guard;
 int endpoints = delta_serial_pair_match(net, reference, result.phase_two, &guard);
 if (endpoints <= 0)
 {
  if (endpoints < 0)
  {
   delta_serial_error(result, DELTA_REDUCTION_INVALID_NET, "An active pair cannot contain the same agent twice");
   return -1;
  }
  return 0;
 }
 Node* node = net.nodes.get_ref(reference);
 NetRef principal = delta_serial_principal(node);
 NetRef peer_ref = delta_serial_peer(net, principal);
 NetRef other_ref = guard.other;
 Node* other = net.nodes.get_ref(other_ref);
 bool auxiliary = guard.auxiliary;
 AgentType a = node.type;
 AgentType b = other.type;
 if (a == REPLICATOR)
 {
  int decay = delta_serial_decay(net, reference, config, result, scratch);
  if (decay) return decay;
 }
 if (b == REPLICATOR)
 {
  int decay = delta_serial_decay(net, other_ref, config, result, scratch);
  if (decay) return decay;
 }
 usz nodes = 0;
 usz ports = 0;
 usz wires = 0;
 usz payload = 0;
 bool replication = (a == REPLICATOR && b == FAN) || (a == FAN && b == REPLICATOR);
 if (replication)
 {
  if (result.phase_two && !auxiliary) return 0;
  Replicator* rep = a == REPLICATOR ? &node.agent.replicator : &other.agent.replicator;
  usz count = (usz)rep.auxiliaries.len;
  if (!replicator_footprint_add(count, 2, &nodes)
   || !replicator_footprint_multiply(count, 4, &ports)
   || !replicator_footprint_multiply(count, 2, &wires)
   || !replicator_footprint_multiply(wires, (usz)NetRef::size, &payload))
  {
   delta_serial_error(result, DELTA_REDUCTION_METADATA_LIMIT, "Fan replication footprint overflow");
   return -1;
  }
 }
 else if (a == ERASER || b == ERASER)
 {
  Node* target = a == ERASER ? other : node;
  if (target.type == FAN)
  {
   nodes = 2;
  }
  else if (target.type == REPLICATOR)
  {
   nodes = (usz)target.agent.replicator.auxiliaries.len;
  }
 }
 else if (a == REPLICATOR && b == REPLICATOR)
 {
  Replicator* first = &node.agent.replicator;
  Replicator* second = &other.agent.replicator;
  bool equal = first.observable && second.observable
   ? first.origin == second.origin
   : !first.observable && !second.observable && first.delta_level == second.delta_level;
  if (!equal)
  {
   usz cells;
   if (!replicator_footprint_add((usz)first.auxiliaries.len, (usz)second.auxiliaries.len, &nodes)
    || !replicator_footprint_multiply((usz)first.auxiliaries.len, (usz)second.auxiliaries.len, &cells)
    || !replicator_footprint_multiply(cells, 2, &ports)
    || !replicator_footprint_multiply(ports, (usz)NetRef::size, &payload))
   {
    delta_serial_error(result, DELTA_REDUCTION_METADATA_LIMIT, "Replicator Cartesian footprint overflow");
    return -1;
   }
   wires = cells;
   usz templates;
   if (!replicator_footprint_multiply(nodes, (usz)Port::size + (usz)NetRef[]::size, &templates)
    || !replicator_footprint_add(payload, templates, &payload))
   {
    delta_serial_error(result, DELTA_REDUCTION_METADATA_LIMIT, "Replicator template footprint overflow");
    return -1;
   }
  }
 }
 if (!delta_serial_reserve(net, config, result, scratch, nodes, ports, wires, payload)) return -1;
 if (!delta_serial_reserve_core_payload(net, config, result, payload)) return -1;
 int action = 1;
 {
 // Callee defers free Cartesian templates before this outer settlement runs.
 defer if (!delta_serial_settle_core_payload(net, config, result, payload)) action = -1;
 NetRef wire = net.ports.get_ref(principal).wire_id;
 if (replication)
 {
  if (!replicator_fan_reduction(net, a == REPLICATOR ? reference : other_ref,
   a == FAN ? reference : other_ref, auxiliary))
  {
   delta_serial_error(result, DELTA_REDUCTION_ALLOCATION_FAILED, "Fan replication allocation failed before mutation");
   return -1;
  }
  if (auxiliary)
  {
   result.counters.auxiliary_fan_replication++;
  }
  else
  {
   result.counters.fan_replication++;
  }
 }
 else if (a == ERASER && b == ERASER)
 {
  eraser_eraser_reduction(net, reference, other_ref, wire, principal, peer_ref);
  result.counters.eraser_eraser++;
 }
 else if ((a == ERASER && b == FAN) || (a == FAN && b == ERASER))
 {
  fan_eraser_reduction(net, a == FAN ? reference : other_ref,
   a == ERASER ? reference : other_ref, wire,
   a == FAN ? principal : peer_ref, a == ERASER ? principal : peer_ref);
  result.counters.fan_erasure++;
 }
 else if ((a == ERASER && b == REPLICATOR) || (a == REPLICATOR && b == ERASER))
 {
  replicator_eraser_reduction(net, a == REPLICATOR ? reference : other_ref,
   a == ERASER ? reference : other_ref);
  result.counters.replicator_erasure++;
 }
 else if (a == FAN && b == FAN)
 {
  fan_fan_reduction(net, reference, other_ref, principal);
  result.counters.beta++;
 }
 else if (a == REPLICATOR && b == REPLICATOR)
 {
  if (!replicator_replicator_reduction(net, reference, other_ref))
  {
   delta_serial_error(result, DELTA_REDUCTION_RULE_ERROR,
    "Replicator pair rejected: unequal metadata at equal level, invalid level arithmetic, or allocation/expansion limit");
   return -1;
  }
  if (nodes)
  {
   result.counters.replicator_commutation++;
  }
  else
  {
   result.counters.replicator_annihilation++;
  }
 }
 else
 {
  action = 0;
 }
 if (action) result.steps++;
 }
 return action;
}

fn bool delta_serial_retained(Net* net, DeltaSerialWalk* walk, NetRef port) @private
{
 NetRef owner = net.ports.get_ref(port).node_id;
 return owner == INVALID_NET_REF || (owner.id < (SlotId)walk.nodes_seen.len
  && walk.nodes_seen[(usz)owner.id] == walk.epoch);
}

// A mark pass is structural, not undirected: abstraction variables do not make
// their discarded term contexts live. Preserve every interface and put erasers
// at cut edges; never evaluate unreachable principal pairs to discover garbage.
fn int delta_serial_collect(Net* net, DeltaSerialWalk* walk,
 DeltaReductionConfig* config, DeltaReductionResult* result) @private
{
 usz dead = 0;
 usz cuts = 0;
 SlotId old_node_end = net.nodes.next_id;
 // Erasers attached to retained ports are already the correct cut boundary.
 // Keeping them avoids replacing the same dead boundary at every collection.
 for (SlotId id = 0; id < old_node_end; id++)
 {
  if (!net.nodes.contains_id(id) || walk.nodes_seen[(usz)id] == walk.epoch) continue;
  Node* node = net.nodes.get_ref_id(id);
  if (node.type == ERASER
   && delta_serial_retained(net, walk, delta_serial_peer(net, node.agent.eraser.principal)))
  {
   walk.nodes_seen[(usz)id] = walk.epoch;
  }
 }
 for (SlotId id = 0; id < old_node_end; id++)
 {
  if (!net.nodes.contains_id(id) || walk.nodes_seen[(usz)id] == walk.epoch) continue;
  Node* node = net.nodes.get_ref_id(id);
  if (is_practical_agent_type(node.type))
  {
   delta_serial_error(result, DELTA_REDUCTION_RULE_ERROR,
    "Lambda reachability erasure cannot retire practical agents or effect resources");
   return -1;
  }
  dead++;
 }
 if (!dead) return 0;
 for (SlotId id = 0; id < net.wires.next_id; id++)
 {
  if (!net.wires.contains_id(id)) continue;
  Wire* wire = net.wires.get_ref_id(id);
  bool a = delta_serial_retained(net, walk, wire.a);
  bool b = delta_serial_retained(net, walk, wire.b);
  if (a != b) cuts++;
 }
 if (!delta_serial_reserve(net, config, result, walk.bytes, cuts, 0, 0, 0)) return -1;
 if (!delta_serial_reserve_core_payload(net, config, result, 0)) return -1;
 int action = 1;
 {
 defer if (!delta_serial_settle_core_payload(net, config, result, 0)) action = -1;
 for (SlotId id = 0; id < net.wires.next_id; id++)
 {
  if (!net.wires.contains_id(id)) continue;
  NetRef wire_ref = net.wires.generation_ref(id);
  Wire wire = net.wires.get_ref_id(id)[0];
  bool a = delta_serial_retained(net, walk, wire.a);
  bool b = delta_serial_retained(net, walk, wire.b);
  if (a && b) continue;
  if (!a && !b)
  {
   delta_serial_touch_port(net, wire.a);
   delta_serial_touch_port(net, wire.b);
   delta_serial_touch_wire(net, wire_ref);
   net.ports.erase(wire.a);
   net.ports.erase(wire.b);
   net.wires.erase(wire_ref);
   continue;
  }
  NetRef port = a ? wire.b : wire.a;
  NetRef eraser = net.nodes.push({ .type = ERASER,
   .agent = { .eraser = { .principal = port } } });
  net_mutation_touch_node(net, eraser);
  Port* endpoint = net.ports.get_ref(port);
  delta_serial_touch_port(net, port);
  endpoint.node_id = eraser;
  endpoint.slot = { .type = PRINCIPAL };
  net_publish_eraser(net, eraser);
 }
 for (SlotId id = 0; id < old_node_end; id++)
 {
  if (!net.nodes.contains_id(id) || walk.nodes_seen[(usz)id] == walk.epoch) continue;
  // New cut erasers can reuse old free slots, but never a still-live dead slot.
  Node* node = net.nodes.get_ref_id(id);
  NetRef principal = delta_serial_principal(node);
  if (net.ports.contains_ref(principal)
   && net.ports.get_ref(principal).node_id == net.nodes.generation_ref(id)
   && node.type == ERASER) continue;
  NetRef dead_ref = net.nodes.generation_ref(id);
  delta_serial_touch_node(net, dead_ref);
  (void)destroy_node_record(net, dead_ref);
 }
 result.steps++;
 result.counters.reachability_erasure++;
 result.counters.erased_nodes += dead;
 }
 return action;
}

fn bool delta_serial_canonical(Net* net) @private
{
 for (SlotId id = 0; id < net.nodes.next_id; id++)
 {
  if (!net.nodes.contains_id(id)) continue;
  Node* node = net.nodes.get_ref_id(id);
  if (node.type == ERASER
   && net.ports.get_ref(node.agent.eraser.principal).polarity == PARENT) return false;
  if (node.type != REPLICATOR) continue;
  Replicator* rep = &node.agent.replicator;
  if (rep.observable
   || net.ports.get_ref(rep.principal).polarity != CHILD || !rep.auxiliaries.len) return false;
  Port* peer = net.ports.get_ref(delta_serial_peer(net, rep.principal));
  if (peer.node_id == INVALID_NET_REF) continue;
  Node* binder = net.nodes.get_ref(peer.node_id);
  if (binder.type != FAN || peer.slot.type != RIGHT
   || net.ports.get_ref(binder.agent.fan.principal).polarity != PARENT) return false;
 }
 return true;
}

// Only entry, scratch growth, and untrusted callbacks require an arena scan.
// Blocked erasers stay registered: a continuation retirement can enable one
// without changing its wire, so dropping non-redex entries would delay release.
fn void delta_serial_erasers_seed(Net* net) @private
{
 DeltaEraserWork* work = net.eraser_work;
 work.used = 0;
 work.rebuild = false;
 foreach (&position : work.positions) *position = 0;
 for (SlotId id = 0; id < net.nodes.next_id; id++)
 {
  if (net.nodes.contains_id(id) && net.nodes.get_ref_id(id).type == ERASER)
  { net_publish_eraser(net, net.nodes.generation_ref(id)); }
 }
}

// Discarded continuations and affine aliases must release while a program keeps
// running, not only when its final result is read. This pass executes erasure
// rules only; it never evaluates an unreachable body to discover its garbage.
fn int delta_serial_practical_erase(Net* net, NetRef root_interface,
 DeltaReductionConfig* config, DeltaReductionResult* result, usz scratch) @private
{
 DeltaEraserWork* work = net.eraser_work;
 usz index = 0;
 while (index < work.used)
 {
  NetRef reference = work.references[index];
  Node* node = net.nodes.find_ref(reference);
  if (!node || node.type != ERASER)
  {
   // The index belongs to a slot, but the work belongs to its generation.
   // Swap removal keeps retirement O(1), without touching any retired node.
   work.positions[(usz)reference.id] = 0;
   NetRef last = work.references[--work.used];
   if (index < work.used)
   {
    work.references[index] = last;
    work.positions[(usz)last.id] = index + 1;
   }
   continue;
  }
  index++;
  NetRef peer = delta_serial_peer(net, node.agent.eraser.principal);
  Port* port = net.ports.get_ref(peer);
  Node* opponent = net.nodes.find_ref(port.node_id);
  if (!opponent) { continue; }
  if (port.slot.type != PRINCIPAL)
  {
   if (port.slot.type != AUXILIARY || opponent.type != NET_DEMAND_AGENT
    || opponent.agent.practical.auxiliaries.len != 1
    || opponent.agent.practical.auxiliaries[0] != peer) { continue; }
   if (!delta_serial_reserve(net, config, result, scratch,
    0, 0, 0, 0)) { return -1; }
   if (!delta_serial_reserve_core_payload(net, config, result, 0)) return -1;
   int action = 1;
   {
   delta_serial_touch_port(net, opponent.agent.practical.principal);
   delta_serial_touch_port(net, peer);
   delta_serial_touch_node(net, port.node_id);
   splice(net, opponent.agent.practical.principal, peer);
   if (!destroy_node(net, port.node_id))
   {
    delta_serial_error(result, DELTA_REDUCTION_RULE_ERROR, "Serial node cleanup failed");
    return -1;
   }
   result.steps++;
   result.counters.practical++;
   }
   return action;
  }
  bool leaf_boundary = is_practical_agent_type(opponent.type)
   || opponent.type == REPLICATOR && opponent.agent.replicator.observable;
  if (!leaf_boundary)
  {
   int action = delta_serial_pair(net, reference, config, result, scratch);
   if (action) { return action; }
   continue;
  }
  DeltaLeafResult leaf = config.leaf(net, peer, false, config.leaf_context);
  if (!delta_serial_trusted(config)
   && !delta_serial_checkpoint(net, root_interface, config, result, scratch)) return -1;
  if (leaf.status == DELTA_LEAF_ERROR)
  { delta_serial_error(result, DELTA_REDUCTION_RULE_ERROR, leaf.diagnostic); return -1; }
  if (leaf.status != DELTA_LEAF_REWRITE) { continue; }
  if (!delta_serial_reserve(net, config, result, scratch,
   leaf.nodes, leaf.ports, leaf.wires, leaf.payload_bytes)) { return -1; }
  DeltaLeafResult committed = config.leaf(net, peer, true, config.leaf_context);
  if (committed.status != DELTA_LEAF_REWRITE)
  {
   delta_serial_error(result, DELTA_REDUCTION_RULE_ERROR,
    committed.diagnostic.len ? committed.diagnostic : "Practical erasure violated its preflight contract");
   return -1;
  }
  result.steps++;
  result.counters.practical++;
  return 1;
 }
 return 0;
}

// Caller owns the result so deferred publication can update its final status
// before the caller copies it, including sink refusal on an apparent DONE exit.
fn void delta_serial_run(Net* net, NetRef root_interface,
 DeltaReductionConfig config, Allocator allocator, DeltaCpuPool* cpu, bool* entered,
 DeltaReductionResult* result) @private
{
 *result = { .allocator = allocator, .status = DELTA_REDUCTION_BLOCKED };
 if (!delta_serial_reserve_workspace(&config, result, 0)) return;
 if (!allocator || config.max_metadata_bytes < 512)
 {
  result.status = allocator ? DELTA_REDUCTION_METADATA_LIMIT : DELTA_REDUCTION_ALLOCATION_FAILED;
  return;
 }
 if (!delta_serial_reserve_workspace(&config, result, 512)) return;
 result.workspace_bytes = config.reserve_workspace ? 512 : 0;
 result.release_workspace = config.release_workspace;
 result.workspace_context = config.workspace_context;
 char[]? pending_diagnostic_buffer = alloc::new_array_try(allocator, char, 512);
 if (catch pending_diagnostic_buffer)
 {
  result.deinit();
  result.allocator = allocator;
  result.status = DELTA_REDUCTION_ALLOCATION_FAILED;
  return;
 }
 result.diagnostic_buffer = pending_diagnostic_buffer;
 if (!net || !net.nodes.allocator || !net.ports.allocator || !net.wires.allocator
  || !net.interfaces.allocator
  || !net.interfaces.contains_ref(root_interface)
  || net.interfaces.get_ref(root_interface).type != ROOT)
 {
  delta_serial_error(result, DELTA_REDUCTION_INVALID_NET, "Delta reduction requires an initialized net and a live ROOT interface");
  return;
 }
 if (!delta_serial_validate_mutations(net, &config, result)) return;
 DeltaSerialWalk walk;
 defer
 {
  net.eraser_work = null;
  if (walk.allocator) walk.free();
 }
 while (true)
 {
  if (!delta_serial_trusted(&config) || !*entered)
  {
   if (!delta_serial_checkpoint(net, root_interface, &config, result,
    walk.allocator ? walk.bytes : 512)) return;
   *entered = true;
  }
  if (config.cancelled && config.cancelled(config.cancellation_context))
  {
   delta_serial_error(result, DELTA_REDUCTION_CANCELLED, "Delta reduction cancelled at graph quiescence");
   return;
  }
  if (config.coordinator_prepare)
  {
   DeltaReductionStatus prepared = config.coordinator_prepare(net, config.coordinator_context);
   if (prepared != DELTA_REDUCTION_DONE)
   {
    delta_serial_error(result, prepared, "Could not prepare maintained Delta work");
    return;
   }
  }
  bool mutation_batch = false;
  if (config.mutation_journal)
  {
   if (!config.mutation_journal.begin())
   {
    DeltaReductionStatus failure = config.mutation_journal.failure;
    delta_serial_error(result,
     failure == DELTA_REDUCTION_BLOCKED || failure == DELTA_REDUCTION_RULE_ERROR
      || failure == DELTA_REDUCTION_ALLOCATION_FAILED
      || failure == DELTA_REDUCTION_METADATA_LIMIT
      ? failure : DELTA_REDUCTION_RULE_ERROR,
     "Could not begin Delta mutation publication batch");
    return;
   }
   mutation_batch = true;
  }
  // Publication is registered before the unlock defer: C3 defers run LIFO,
  // so all coordinator leases are released before finish/drain can callback.
  defer if (mutation_batch)
  {
   bool successful = result.status == DELTA_REDUCTION_DONE
    || result.status == DELTA_REDUCTION_BLOCKED;
   if (successful && config.mutation_journal.has_changes()
    && (!delta_serial_trusted(&config) || !config.trusted_mutation_sink
     || config.trusted_mutation_sink != config.mutation_sink))
   {
    successful = delta_serial_checkpoint(net, root_interface, &config, result,
     walk.allocator ? walk.bytes : 512);
   }
   if (!config.mutation_journal.finish(successful))
   {
    if (result.status == DELTA_REDUCTION_DONE || result.status == DELTA_REDUCTION_BLOCKED)
    { delta_serial_error(result, config.mutation_journal.failure,
      "Could not finish Delta mutation publication batch"); }
   }
   else if (!config.mutation_journal.drain(config.mutation_sink, config.mutation_context))
   {
    if (result.status == DELTA_REDUCTION_DONE || result.status == DELTA_REDUCTION_BLOCKED)
    { delta_serial_error(result, DELTA_REDUCTION_BLOCKED,
      "Delta mutation publication sink refused pending changes"); }
   }
  }
  // Raw callbacks and cancellation run without an exclusive lease. Trusted
  // graph work holds each arena mutex once; every exit releases it before the
  // next externally observable quiescent checkpoint.
  bool coordinator = !config.leaf || delta_serial_trusted(&config);
  if (coordinator) delta_serial_coordinator_begin(net);
  defer if (coordinator) delta_serial_coordinator_end(net);
  if (!delta_serial_walk_init(net, &walk, &config, result))
  {
   if (result.status == DELTA_REDUCTION_BLOCKED)
   {
    delta_serial_error(result, DELTA_REDUCTION_ALLOCATION_FAILED, "Could not allocate Delta rooted traversal metadata");
   }
   return;
  }
  // Integrated rules preserve the validated entry invariants locally. Raw
  // callbacks retain full postcondition checks before following connectivity.
  if (!config.normalize_lambda && config.leaf)
  {
   net.eraser_work = &walk.erasers;
   if (walk.erasers.rebuild || !delta_serial_trusted(&config))
   { delta_serial_erasers_seed(net); }
   int erased = delta_serial_practical_erase(net, root_interface, &config, result, walk.bytes);
   if (erased < 0) { return; }
   if (erased > 0) { continue; }
  }
  if (cpu)
  {
   int parallel = delta_cpu_frontier(cpu, net, root_interface, &walk, &config, result);
   if (parallel < 0) return;
   if (parallel > 0) continue;
   walk.reset();
  }
  NetRef root_port = net.interfaces.get_ref(root_interface).port;
  NetRef root_target = delta_serial_peer(net, root_port);
  delta_serial_push(net, &walk, root_port);
  bool changed = false;
  bool blocked = false;
  while (walk.used)
  {
   DeltaSerialVisit visit = walk.pending[--walk.used];
   NetRef incoming = visit.port;
   usz visited_index = (usz)incoming.id;
   if (visit.leave) { walk.ports_seen[visited_index] = walk.epoch + 1; continue; }
   if (walk.ports_seen[visited_index] == walk.epoch + 1) continue;
   if (walk.ports_seen[visited_index] == walk.epoch) { walk.cycle = true; continue; }
   walk.ports_seen[visited_index] = walk.epoch;
   walk.pending[walk.used++] = { .port = incoming, .leave = true };
   Port* port = net.ports.get_ref(incoming);
   if (port.node_id == INVALID_NET_REF) continue;
   NetRef reference = port.node_id;
   Node* node = net.nodes.get_ref(reference);
   walk.nodes_seen[(usz)reference.id] = walk.epoch;
   bool leaf_boundary = is_practical_agent_type(node.type)
    || (node.type == REPLICATOR && node.agent.replicator.observable);
   if (config.normalize_lambda && leaf_boundary)
   {
    delta_serial_error(result, DELTA_REDUCTION_RULE_ERROR, "Lambda canonicalization requires a pure fan/replicator/eraser net");
    return;
   }
   if (!leaf_boundary)
   {
    int action = delta_serial_merge(net, reference, &config, result, walk.bytes);
    if (!action) action = delta_serial_pair(net, reference, &config, result, walk.bytes);
    if (action < 0) return;
    if (action > 0) { changed = true; break; }
   }
   if (leaf_boundary)
   {
    if (!config.leaf) { blocked = true; continue; }
    DeltaLeafResult leaf = config.leaf(net, incoming, false, config.leaf_context);
    if (!delta_serial_trusted(&config)
     && !delta_serial_checkpoint(net, root_interface, &config, result, walk.bytes)) return;
    switch (leaf.status)
    {
    case DELTA_LEAF_ERROR:
     delta_serial_error(result, DELTA_REDUCTION_RULE_ERROR, leaf.diagnostic);
     return;
    case DELTA_LEAF_REWRITE:
     if (!delta_serial_reserve(net, &config, result, walk.bytes,
      leaf.nodes, leaf.ports, leaf.wires, leaf.payload_bytes)) return;
     DeltaLeafResult committed = config.leaf(net, incoming, true, config.leaf_context);
     if (committed.status != DELTA_LEAF_REWRITE)
     {
      delta_serial_error(result, DELTA_REDUCTION_RULE_ERROR,
       committed.diagnostic.len ? committed.diagnostic : "Practical leaf commit did not perform its promised local rewrite");
      return;
     }
     result.steps++;
     result.counters.practical++;
     changed = true;
    case DELTA_LEAF_DONE:
     if (incoming == root_target)
     {
      result.status = DELTA_REDUCTION_DONE;
      return;
     }
    case DELTA_LEAF_BLOCKED:
     blocked = true;
     if (leaf.demand_port != INVALID_NET_REF)
     {
      if (!net.ports.contains_ref(leaf.demand_port)
       || net.ports.get_ref(leaf.demand_port).node_id != reference
       || net.ports.get_ref(leaf.demand_port).polarity != CHILD)
      {
       delta_serial_error(result, DELTA_REDUCTION_RULE_ERROR,
        "Practical leaf dependency is not a CHILD port owned by its demanded agent");
       return;
      }
      delta_serial_push(net, &walk, leaf.demand_port);
     }
    default:
     delta_serial_error(result, DELTA_REDUCTION_RULE_ERROR, "Invalid practical leaf outcome");
     return;
    }
    if (changed) break;
    continue;
   }
   if (node.type == FAN)
   {
    Fan* fan = &node.agent.fan;
    Polarity principal_polarity = net.ports.get_ref(fan.principal).polarity;
    if (incoming == fan.principal && principal_polarity == PARENT)
    {
     if (!config.normalize_lambda && incoming == root_target)
     {
      result.status = DELTA_REDUCTION_DONE;
      return;
     }
     delta_serial_push(net, &walk, fan.left);
    }
    else if (incoming == fan.left && principal_polarity == CHILD)
    {
     delta_serial_push(net, &walk, fan.right);
     delta_serial_push(net, &walk, fan.principal);
    }
   }
   else if (node.type == REPLICATOR)
   {
    Replicator* rep = &node.agent.replicator;
    if (net.ports.get_ref(rep.principal).polarity == CHILD)
    {
     delta_serial_push(net, &walk, rep.principal);
    }
    else
    {
     for (sz index = rep.auxiliaries.len; index > 0; index--)
     {
      delta_serial_push(net, &walk, rep.auxiliaries[index - 1]);
     }
    }
   }
  }
  if (changed) continue;
  if (!config.normalize_lambda)
  {
   if (!blocked && net.ports.get_ref(root_target).node_id == INVALID_NET_REF)
   {
    result.status = DELTA_REDUCTION_DONE;
    return;
   }
   // A bounded CPU preparation interval promises a serial turn, not global
   // quiescence. If that turn blocks, finish discovery before waiting for
   // native work; the next frontier clears this flag before doing any work.
   if (cpu && cpu.frontier_yielded) continue;
   delta_serial_error(result, DELTA_REDUCTION_BLOCKED, "Demanded practical result has no available local rewrite");
   return;
  }
  int collected = delta_serial_collect(net, &walk, &config, result);
  if (collected < 0) return;
  if (collected > 0) continue;
  // All live nodes are now root reachable. Decay is the prescribed final
  // erasure canonicalization (also applied lazily before replication above).
  for (SlotId id = 0; id < net.nodes.next_id; id++)
  {
   if (!net.nodes.contains_id(id)) continue;
   int decay = delta_serial_decay(net, net.nodes.generation_ref(id), &config, result, walk.bytes);
   if (decay < 0) return;
   if (decay > 0) { changed = true; break; }
  }
  if (changed) continue;
  if (!result.phase_two)
  {
   if (!delta_serial_reserve(net, &config, result, walk.bytes, 0, 0, 0, 0)) return;
   result.phase_two = true;
   delta_net_advance_phase((DeltaNetRuntime*)config.leaf_context);
   result.counters.phase_changes++;
   result.steps++;
   continue;
  }
  if (walk.cycle || !delta_serial_canonical(net))
  {
   delta_serial_error(result, DELTA_REDUCTION_BLOCKED,
    "Quiescent graph is not canonical: cyclic term path, residual fan-out, erased result, or non-binder fan-in");
   return;
  }
  // This is a global final-state proof, not a local UNKNOWN=>UNPAIRED
  // shortcut: every remaining replicator is a binder/free-variable fan-in,
  // no fan-out exists, and no term path cycles. There is no possible pairing
  // partner. Certify one record, then run its newly legal decay to a fixpoint.
  for (SlotId id = 0; id < net.nodes.next_id; id++)
  {
   if (!net.nodes.contains_id(id)) continue;
   Node* node = net.nodes.get_ref_id(id);
   if (node.type != REPLICATOR || node.agent.replicator.status == UNPAIRED) continue;
   if (!delta_serial_reserve(net, &config, result, walk.bytes, 0, 0, 0, 0)) return;
   delta_serial_touch_node(net, net.nodes.generation_ref(id));
   node.agent.replicator.status = UNPAIRED;
   result.steps++;
   result.counters.pairing_certifications++;
   changed = true;
   break;
  }
  if (changed) continue;
  result.canonical = true;
  result.status = DELTA_REDUCTION_DONE;
  return;
 }
}

fn DeltaReductionResult delta_reduce_net_internal(Net* net, NetRef root_interface,
 DeltaReductionConfig config, Allocator allocator, DeltaCpuPool* cpu) @private
{
 bool entered = false;
 DeltaReductionResult result;
 delta_serial_run(net, root_interface, config, allocator, cpu, &entered, &result);
 // Scratch has been released. Every published checkpoint, including blocked,
 // cancelled and failed callback returns, is checked against current retained
 // ownership; freed payload is never accumulated as artificial exhaustion.
 if (entered && result.status != DELTA_REDUCTION_INVALID_NET)
 { (void)delta_serial_checkpoint(net, root_interface, &config, &result, 512); }
 return result;
}

// Explicit serial reference: worker configuration never changes this entry.
fn DeltaReductionResult delta_reduce_net(Net* net, NetRef root_interface,
 DeltaReductionConfig config, Allocator allocator = mem)
{
 return delta_reduce_net_internal(net, root_interface, config, allocator, null);
}
