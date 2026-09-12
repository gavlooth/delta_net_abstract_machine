module delta_net_abstract_machine;
import delta_net_abstract_machine::mitos;
import std::thread;

const usz DELTA_NET_EFFECT_LIMIT = 4096;
const usz DELTA_NET_EFFECT_ALIAS_LIMIT = 65536;
const usz DELTA_NET_SCOPE_LIMIT = 512;

enum DeltaNetAuthorityKind : char { NET_AUTH_RESUME, NET_AUTH_CELL, NET_AUTH_RESOURCE }
enum DeltaNetAuthorityState : char { NET_AUTH_LIVE, NET_AUTH_USED, NET_AUTH_RELEASED }
const usz DELTA_NET_REQUEST_LIMIT = 64;

struct DeltaNetAuthority
{
 DeltaNetAuthorityKind kind;
 DeltaNetAuthorityState state;
 usz aliases;
 bool multi;
 bool aborted;
 // Cells own one runtime RESOURCE_ROOT and holder; aliases never own copies.
 NetRef root;
 NetRef holder;
 mitos::TypeId element_type;
 mitos::TypeId result_type;
 ulong scope_identity;
 usz resource_slot;
}
struct DeltaNetAuthorityAlias { NetRef node; usz authority; bool live; bool occupied; }
struct DeltaNetRequestToken { ulong high; ulong low; ulong sequence; }
// The owner must keep runtime, image, program and the *same* Net alive while
// suspended. No expression tree, replay cursor or copied net is retained here.
struct DeltaNetExternalRequest
{
 DeltaNetRequestToken token;
 mitos::EffectId effect;
 mitos::OperationId operation;
 mitos::TypeId result_type;
 uint span;
 ulong source_order;
 uint arity;
 ulong effect_epoch;
 NetRef operation_node;
 bool active;
 bool submitted;
 bool cancelled;
}
struct DeltaNetEffectControl
{
 Allocator allocator;
 Net* net;
 DeltaExecutableImage* image;
 mitos::DeltaProgram* program;
 DeltaNetAuthority[] authorities;
 DeltaNetAuthorityAlias[] aliases;
 usz used;
 usz alias_count;
 DeltaNetExternalRequest[DELTA_NET_REQUEST_LIMIT] requests;
 usz request_count;
 ulong sequence;
 ulong ordered_commits;
}

fn usz delta_net_effect_control_bytes(DeltaNetRuntime* runtime)
{
 if (!runtime || !runtime.effects) { return 0; }
 return (usz)DeltaNetEffectControl::size
  + runtime.effects.authorities.len * (usz)DeltaNetAuthority::size
  + runtime.effects.aliases.len * (usz)DeltaNetAuthorityAlias::size;
}

fn bool delta_net_effects_init(DeltaNetRuntime* runtime)
{
 if (!runtime || runtime.effects || !runtime.net || !runtime.image || !runtime.program) { return false; }
 usz bytes = (usz)DeltaNetEffectControl::size
  + DELTA_NET_EFFECT_LIMIT * (usz)DeltaNetAuthority::size
  + DELTA_NET_EFFECT_ALIAS_LIMIT * (usz)DeltaNetAuthorityAlias::size;
 bool admitted = runtime.execution && runtime.execution.metadata_budget_initialized.load();
 if (admitted && !runtime.execution.reserve_reservation_budget(bytes)) { return false; }
 bool initialized = false;
 defer
 {
  if (admitted && !initialized) { runtime.execution.release_reservation_budget(bytes); }
 }
 DeltaNetEffectControl[]? allocated = alloc::new_array_try(runtime.allocator, DeltaNetEffectControl, 1);
 if (catch allocated) { return false; }
 DeltaNetEffectControl[] storage = allocated;
 DeltaNetEffectControl* control = &storage[0];
 *control = { .allocator = runtime.allocator,
  .net = runtime.net, .image = runtime.image, .program = runtime.program };
 DeltaNetAuthority[]? records = alloc::new_array_try(runtime.allocator, DeltaNetAuthority, (sz)DELTA_NET_EFFECT_LIMIT);
 if (catch records) { alloc::free(runtime.allocator, control); return false; }
 control.authorities = records;
 DeltaNetAuthorityAlias[]? aliases = alloc::new_array_try(runtime.allocator, DeltaNetAuthorityAlias, (sz)DELTA_NET_EFFECT_ALIAS_LIMIT);
 if (catch aliases) { alloc::free(runtime.allocator, control.authorities); alloc::free(runtime.allocator, control); return false; }
 control.aliases = aliases;
 runtime.effects = control;
 if (admitted)
 {
  runtime.execution.reservation_metadata_committed -= bytes;
  runtime.execution.metadata_dynamic_bytes.sub((ulong)bytes);
  runtime.execution.effect_control_bytes = bytes;
 }
 initialized = true;
 return true;
}

fn void delta_net_effects_deinit(DeltaNetRuntime* runtime)
{
 if (!runtime || !runtime.effects) { return; }
 DeltaNetEffectControl* control = runtime.effects;
 // Net.free owns every payload, including detached Cell storage roots.
 alloc::free(control.allocator, control.authorities);
 alloc::free(control.allocator, control.aliases);
 alloc::free(control.allocator, control);
 runtime.effects = null;
 if (runtime.execution && runtime.execution.effect_control_bytes)
 {
  runtime.execution.metadata_available_bytes.add((ulong)runtime.execution.effect_control_bytes);
  runtime.execution.effect_control_bytes = 0;
 }
}

fn bool delta_net_effect_control_valid(DeltaNetRuntime* runtime)
{
 return runtime && runtime.effects && runtime.effects.net == runtime.net
  && runtime.effects.image == runtime.image && runtime.effects.program == runtime.program;
}

fn usz delta_net_alias_bucket(NetRef node)
{ return (usz)(((ulong)node.id * 11400714819323198485UL ^ (ulong)node.generation) % (ulong)DELTA_NET_EFFECT_ALIAS_LIMIT); }

fn DeltaNetAuthorityAlias* delta_net_alias(DeltaNetRuntime* runtime, NetRef node, bool insertion = false)
{
 if (!delta_net_effect_control_valid(runtime) || !runtime.net.nodes.contains_ref(node)) { return null; }
 usz bucket = delta_net_alias_bucket(node);
 for (usz probe = 0; probe < runtime.effects.aliases.len; probe++)
 {
  DeltaNetAuthorityAlias* entry = &runtime.effects.aliases[bucket];
  if (entry.live && entry.node == node) { return entry; }
  if (insertion && !entry.live) { return entry; }
  if (!entry.occupied) { return null; }
  bucket = (bucket + 1) % (usz)runtime.effects.aliases.len;
 }
 return null;
}

fn DeltaNetAuthority* delta_net_authority(DeltaNetRuntime* runtime, NetRef node)
{
 DeltaNetAuthorityAlias* entry = delta_net_alias(runtime, node);
 return entry && entry.authority < runtime.effects.used ? &runtime.effects.authorities[entry.authority] : null;
}

fn usz delta_net_free_aliases(DeltaNetRuntime* runtime)
{ return runtime.effects ? (usz)runtime.effects.aliases.len - runtime.effects.alias_count : 0; }

fn usz delta_net_authority_slot(DeltaNetRuntime* runtime)
{
 if (!runtime.effects) { return usz::max; }
 if (runtime.effects.used < runtime.effects.authorities.len) { return runtime.effects.used; }
 foreach (index, &record : runtime.effects.authorities[:runtime.effects.used])
 { if (!record.aliases && record.state == NET_AUTH_RELEASED) { return (usz)index; } }
 return usz::max;
}

fn bool delta_net_authorize(DeltaNetRuntime* runtime, NetRef node, DeltaNetAuthority record)
{
 DeltaNetEffectControl* control = runtime.effects;
 usz index = delta_net_authority_slot(runtime);
 if (!control || index == usz::max) { return false; }
 DeltaNetAuthorityAlias* entry = delta_net_alias(runtime, node, true);
 if (!entry || entry.live) { return false; }
 if (index == control.used) { control.used++; }
 record.aliases = 1;
 control.authorities[index] = record;
 *entry = { .node = node, .authority = index, .live = true, .occupied = true };
 control.alias_count++;
 return true;
}

// Called by practical sharing only after every fallible graph allocation, but
// before the first wire change. Probe merely checks available authority slots.
fn bool delta_net_effect_share(DeltaNetRuntime* runtime, NetRef source, NetRef[] copies, bool commit)
{
 if (!runtime.net.nodes.contains_ref(source)) { return false; }
 AgentType kind = runtime.net.nodes.get_ref(source).type;
 if (kind != NET_RESUMPTION_AGENT && kind != NET_CELL_AGENT) { return true; }
 DeltaNetAuthority* authority = delta_net_authority(runtime, source);
 if (!authority || authority.state == NET_AUTH_RELEASED || delta_net_free_aliases(runtime) < copies.len) { return false; }
 if (!commit) { return true; }
 usz index = (usz)(authority - &runtime.effects.authorities[0]);
 foreach (copy : copies)
 {
  DeltaNetAuthorityAlias* entry = delta_net_alias(runtime, copy, true);
  assert(entry && !entry.live);
  *entry = { .node = copy, .authority = index, .live = true, .occupied = true };
  authority.aliases++;
  runtime.effects.alias_count++;
 }
 return true;
}

// This hook must also run for reachability collection, not only Eraser redexes.
fn void delta_net_effect_erase(DeltaNetRuntime* runtime, NetRef node)
{
 if (!runtime.effects || !runtime.net.nodes.contains_ref(node)) { return; }
 AgentType kind = runtime.net.nodes.get_ref(node).type;
 if (kind == NET_OPERATION_AGENT)
 {
  foreach (&request : runtime.effects.requests)
  {
   if (!request.active || request.operation_node != node) { continue; }
   request.cancelled = true;
   if (request.submitted && runtime.host) { runtime.host.cancel(request.token); }
   else { *request = {}; runtime.effects.request_count--; }
  }
  return;
 }
 if (kind != NET_RESUMPTION_AGENT && kind != NET_CELL_AGENT) { return; }
 DeltaNetAuthorityAlias* entry = delta_net_alias(runtime, node);
 if (!entry) { return; }
 entry.live = false;
 runtime.effects.alias_count--;
 DeltaNetAuthority* authority = &runtime.effects.authorities[entry.authority];
 if (authority.aliases) { authority.aliases--; }
 if (!authority.aliases)
 {
  authority.state = NET_AUTH_RELEASED;
  if (authority.kind == NET_AUTH_CELL) { delta_net_cell_release_holder(runtime, authority); }
  if (authority.kind == NET_AUTH_RESOURCE && runtime.host)
  {
   runtime.host.mutex.lock();
   delta_host_release_resource(runtime.host, authority.resource_slot);
   runtime.host.mutex.unlock();
  }
 }
}


struct DeltaNetEffectWire { NetRef from; NetRef to; NetRef retained; bool empty; }
struct DeltaNetEffectPlan
{
 DeltaNetStage stage;
 DeltaNetEffectWire[] wires;
 usz used;
 usz wire_list_bytes;
}
fn bool DeltaNetEffectPlan.init(&self, DeltaNetRuntime* runtime, usz capacity)
{
 *self = {};
 if (capacity > (usz)sz::max / (usz)DeltaNetEffectWire::size)
 { delta_net_fail(runtime, "Effect wire-list capacity overflow"); return false; }
 if (!self.stage.init(runtime, capacity)) { return false; }
 bool initialized = false;
 defer { if (!initialized) { self.deinit(); } }
 usz bytes = capacity * (usz)DeltaNetEffectWire::size;
 if (runtime.execution && !runtime.execution.reserve_reservation_budget(bytes))
 { delta_net_fail(runtime, "Could not admit effect wire list"); return false; }
 self.wire_list_bytes = runtime.execution ? bytes : 0;
 DeltaNetEffectWire[]? allocation = alloc::new_array_try(runtime.allocator, DeltaNetEffectWire, (sz)capacity);
 if (catch allocation) { delta_net_fail(runtime, "Could not stage effect wires"); return false; }
 self.wires = allocation;
 initialized = true;
 return true;
}
fn void DeltaNetEffectPlan.deinit(&self)
{
 alloc::free(self.stage.runtime.allocator, self.wires);
 self.wires = {};
 if (self.stage.runtime.execution && self.wire_list_bytes)
 { self.stage.runtime.execution.release_reservation_budget(self.wire_list_bytes); }
 self.wire_list_bytes = 0;
 self.stage.deinit();
}
fn void DeltaNetEffectPlan.take(&self, NetRef from, NetRef to)
{
 assert(self.used < self.wires.len);
 self.wires[self.used++] = { .from = from, .to = to, .retained = INVALID_NET_REF };
}
fn bool DeltaNetEffectPlan.borrow(&self, NetRef from, NetRef to)
{
 DeltaNetRuntime* runtime = self.stage.runtime;
 NetRef rep = self.stage.keep(delta_net_new_replicator(runtime, 2, CHILD, 0, false, 0));
 if (rep == INVALID_NET_REF) { return false; }
 Replicator* ports = &runtime.net.nodes.get_ref(rep).agent.replicator;
 connect(runtime.net, ports.auxiliaries[1], to);
 assert(self.used < self.wires.len);
 self.wires[self.used++] = { .from = from, .to = ports.principal, .retained = ports.auxiliaries[0] };
 return true;
}
fn bool DeltaNetEffectPlan.erase(&self, NetRef from)
{
 NetRef eraser = self.stage.keep(delta_net_new_eraser(self.stage.runtime, CHILD));
 if (eraser == INVALID_NET_REF) { return false; }
 self.take(from, delta_net_principal(self.stage.runtime.net, eraser));
 return true;
}
fn bool DeltaNetEffectPlan.commit(&self)
{
 Net* net = self.stage.runtime.net;
 foreach (index, &wire : self.wires[:self.used])
 {
  Port* source = net.ports.find_ref(wire.from);
  if (!source && wire.from != INVALID_NET_REF)
  { delta_net_fail(self.stage.runtime, "Effect source wire became stale"); return false; }
  if (source && source.wire_id != INVALID_NET_REF
   && (!net.wires.contains_ref(source.wire_id)
    || delta_net_peer(net, wire.from) == INVALID_NET_REF))
  { delta_net_fail(self.stage.runtime, "Effect source wire became stale"); return false; }
  Port* target = net.ports.find_ref(wire.to);
  if (!target)
  { delta_net_fail(self.stage.runtime, "Effect eraser target disappeared"); return false; }
  if (target.wire_id != INVALID_NET_REF
   && (!net.wires.contains_ref(target.wire_id)
    || delta_net_peer(net, wire.to) == INVALID_NET_REF))
  { delta_net_fail(self.stage.runtime, "Effect target wire became stale"); return false; }
  bool source_connected = source && source.wire_id != INVALID_NET_REF;
  bool target_connected = target.wire_id != INVALID_NET_REF;
  // Model earlier moves without publishing them. Cell writes erase the old
  // content before moving the replacement into that same port.
  foreach (previous : self.wires[:index])
  {
   if (previous.empty)
   {
    if (previous.to == wire.from || previous.to == wire.to || previous.to == wire.retained)
    { delta_net_fail(self.stage.runtime, "Effect eraser target is not owned"); return false; }
    continue;
   }
   if (previous.from == wire.from) { source_connected = previous.retained != INVALID_NET_REF; }
   if (previous.to == wire.from
    || (previous.retained != INVALID_NET_REF && previous.retained == wire.from))
   { source_connected = true; }
   if (previous.from == wire.to) { target_connected = previous.retained != INVALID_NET_REF; }
   if (previous.to == wire.to
    || (previous.retained != INVALID_NET_REF && previous.retained == wire.to))
   { target_connected = true; }
  }
  wire.empty = !source_connected;
  if (wire.empty)
  {
   NetRef eraser = target.node_id;
   bool owned;
   foreach (reference : self.stage.nodes[:self.stage.used])
   { if (reference == eraser) { owned = true; break; } }
   if (!owned || !net.nodes.contains_ref(eraser)
    || net.nodes.get_ref(eraser).type != ERASER
    || net.nodes.get_ref(eraser).agent.eraser.principal != wire.to
    || target.wire_id != INVALID_NET_REF || target_connected
    || wire.retained != INVALID_NET_REF)
   { delta_net_fail(self.stage.runtime, "Effect eraser target is not owned"); return false; }
   foreach (previous : self.wires[:index])
   {
    if (previous.to == wire.to || previous.from == wire.to || previous.retained == wire.to)
    { delta_net_fail(self.stage.runtime, "Effect eraser target is not owned"); return false; }
   }
   continue;
  }
  if (!source || wire.from == wire.to || source.polarity != target.polarity || target_connected)
  { delta_net_fail(self.stage.runtime, "Effect wire move is invalid"); return false; }
  if (wire.retained != INVALID_NET_REF)
  {
   Port* retained = net.ports.find_ref(wire.retained);
   if (!retained || retained.wire_id != INVALID_NET_REF
    || retained.polarity == source.polarity)
   { delta_net_fail(self.stage.runtime, "Effect retained connection is invalid"); return false; }
   foreach (previous : self.wires[:index])
   {
    if (previous.to == wire.retained || previous.retained == wire.retained)
    { delta_net_fail(self.stage.runtime, "Effect retained connection is invalid"); return false; }
   }
  }
 }
 // Empty erasers belong exclusively to this stage. Retire them before any
 // external wire changes, and transfer failed destruction to retirement records
 // rather than leaving the same generation in the abort-owned node list.
 foreach (wire : self.wires[:self.used])
 {
  if (!wire.empty) { continue; }
  NetRef eraser = net.ports.get_ref(wire.to).node_id;
  foreach (index, reference : self.stage.nodes[:self.stage.used])
  {
   if (reference != eraser) { continue; }
   self.stage.nodes[index] = self.stage.nodes[--self.stage.used];
   break;
  }
  if (!delta_net_destroy_checked(self.stage.runtime, &self.stage, eraser))
  { delta_net_fail(self.stage.runtime, "Could not retire empty effect eraser"); return false; }
 }
 foreach (wire : self.wires[:self.used])
 {
  if (wire.empty) { continue; }
  bool moved = delta_net_move_port(net, wire.from, wire.to);
  assert(moved);
  if (wire.retained != INVALID_NET_REF) { connect(net, wire.retained, wire.from); }
 }
 self.stage.committed = true;
 return true;
}
fn NetRef delta_net_effect_agent(DeltaNetEffectPlan* plan, AgentType kind, usz arity, uint descriptor = 0, uint type_id = 0)
{
 if (!type_id && (kind == NET_HANDLER_SCOPE_AGENT || kind == NET_RESUMPTION_AGENT)) { type_id = (uint)mitos::TYPE_ID_ANY; }
 return plan.stage.keep(delta_net_new_agent(plan.stage.runtime, kind, arity, type_id, 0, descriptor));
}

fn DeltaLeafResult delta_net_effect_budget(usz size)
{
 usz capacity = 64 + size * 8;
 return { .status = DELTA_LEAF_REWRITE, .demand_port = INVALID_NET_REF,
  .nodes = capacity, .ports = capacity * 4, .wires = capacity * 4,
  .payload_bytes = capacity * 8 * (usz)NetRef::size };
}
fn bool delta_net_effect_plan(DeltaNetEffectPlan* plan, DeltaNetRuntime* runtime, DeltaLeafResult budget)
{
	if (!plan.init(runtime, budget.nodes)) return false;
	bool initialized;
	defer { if (!initialized) { plan.deinit(); } }
	if (budget.payload_bytes
		&& !plan.stage.runtime.execution.reserve_stage_graph_budget(budget.payload_bytes))
	{ delta_net_fail(runtime, "Could not reserve effect payload"); return false; }
	plan.stage.metadata_bytes_precharged += budget.payload_bytes;
	if (!delta_net_stage_precharge_growth(&plan.stage, 0, 0, budget.wires))
	{ delta_net_fail(runtime, "Could not precharge effect wires"); return false; }
	if (!runtime.net.wires.try_reserve(budget.wires))
	{ delta_net_fail(runtime, "Could not reserve effect wires"); return false; }
	initialized = true;
	return true;
}

// A negative result names a not-yet-reduced scope edge; zero denotes the empty
// Unit scope. Lookups never demand a function's Fan body.
fn int delta_net_scope(DeltaNetRuntime* runtime, NetRef port, NetRef* scope)
{
 NetRef value = delta_net_unwrap(runtime.net, delta_net_value_at(runtime.net, port));
 if (value == INVALID_NET_REF) { return -1; }
 Node* node = runtime.net.nodes.get_ref(value);
 if (node.type == I64_AGENT && node.agent.practical.type_id == (uint)mitos::TYPE_ID_UNIT) { *scope = value; return 0; }
 if (node.type != NET_HANDLER_SCOPE_AGENT || node.agent.practical.descriptor >= runtime.image.operations.len) { return -2; }
 DeltaNetOperation* op = &runtime.image.operations[node.agent.practical.descriptor];
 if (op.kind != NET_HANDLE || node.agent.practical.auxiliaries.len != op.clauses.len + 4) { return -2; }
 *scope = value;
 return 1;
}

fn DeltaLeafResult delta_net_handle_rule(DeltaNetRuntime* runtime, NetRef operation, bool commit)
{
 Net* net = runtime.net;
 PracticalAgent* p = &net.nodes.get_ref(operation).agent.practical;
 DeltaNetOperation* op = &runtime.image.operations[p.descriptor];
 usz clauses = op.clauses.len;
 if (op.arity != clauses + 3) { return delta_net_rule_error(runtime, "Invalid handler operand layout", op.span); }
 for (usz i = 0; i < op.arity; i++)
 {
  NetRef value = delta_net_value_at(net, p.auxiliaries[i]);
  if (value == INVALID_NET_REF) { return delta_net_blocked(p.auxiliaries[i]); }
  if (i < (usz)op.arity - 1 && net.nodes.get_ref(value).type != NET_FUNCTION_AGENT)
  { return delta_net_rule_error(runtime, "Handler body and clauses must be functions", op.span); }
 }
 NetRef parent;
 int scope_status = delta_net_scope(runtime, p.auxiliaries[op.arity + 1], &parent);
 if (scope_status == -1) { return delta_net_blocked(p.auxiliaries[op.arity + 1]); }
 if (scope_status < 0) { return delta_net_rule_error(runtime, "Invalid parent handler scope", op.span); }
 if (runtime.next_origin == ulong::max) { return delta_net_rule_error(runtime, "Handler identity space exhausted", op.span); }
 DeltaLeafResult result = delta_net_effect_budget(op.arity);
 if (!commit) { return result; }
 if (!op.type_id || !delta_net_assert_type(runtime,
  delta_net_runtime_type(runtime, delta_net_value_at(net, p.auxiliaries[op.arity - 1])), op.type_id, op.span))
 { return delta_net_rule_error(runtime, "Handler initial state does not satisfy its declared type", op.span); }
 DeltaNetEffectPlan plan;
 if (!delta_net_effect_plan(&plan, runtime, result)) { return delta_net_rule_error(runtime, runtime.diagnostic.message); }
 defer plan.deinit();
 NetRef scope = delta_net_effect_agent(&plan, NET_HANDLER_SCOPE_AGENT, clauses + 4, (uint)p.descriptor);
 NetRef returned = delta_net_effect_agent(&plan, NET_OPERATION_AGENT, 4, runtime.image.handler_return);
 if (scope == INVALID_NET_REF || returned == INVALID_NET_REF) { return delta_net_rule_error(runtime, runtime.diagnostic.message); }
 PracticalAgent* h = &net.nodes.get_ref(scope).agent.practical;
 net_mutation_touch_node(net, scope);
 h.effect_epoch = runtime.next_origin++;
 PracticalAgent* ret = &net.nodes.get_ref(returned).agent.practical;
 NetRef continuation = delta_net_stage_continuation(runtime, &plan.stage, returned, 0, 3);
 NetRef call = delta_net_stage_call(runtime, &plan.stage, delta_net_value_at(net, p.auxiliaries[0]));
 if (continuation == INVALID_NET_REF || call == INVALID_NET_REF) { return delta_net_rule_error(runtime, runtime.diagnostic.message); }
 PracticalAgent* invoke = &net.nodes.get_ref(call).agent.practical;
 if (invoke.auxiliaries.len != 3) { return delta_net_rule_error(runtime, "Handled body must be a thunk", op.span); }
 plan.take(p.auxiliaries[0], invoke.auxiliaries[0]);
 plan.take(p.auxiliaries[op.arity + 1], h.auxiliaries[0]);
 plan.take(p.auxiliaries[op.arity], h.auxiliaries[1]);
 for (usz i = 0; i < clauses + 1; i++) { plan.take(p.auxiliaries[i + 1], h.auxiliaries[i + 2]); }
 plan.take(p.auxiliaries[op.arity - 1], h.auxiliaries[clauses + 3]);
 connect(net, delta_net_principal(net, continuation), invoke.auxiliaries[1]);
 // Retain the immutable original scope to identify this return boundary.
 // Current State and exit_k always come from the explicitly threaded h.
 NetRef sharing = plan.stage.keep(delta_net_new_replicator(runtime, 2, CHILD, 0, false, 0));
 NetRef ignored = delta_net_effect_agent(&plan, I64_AGENT, 0, 0, (uint)mitos::TYPE_ID_UNIT);
 if (sharing == INVALID_NET_REF || ignored == INVALID_NET_REF) { return delta_net_rule_error(runtime, runtime.diagnostic.message); }
 Replicator* split = &net.nodes.get_ref(sharing).agent.replicator;
 connect(net, h.principal, split.principal);
 connect(net, split.auxiliaries[0], ret.auxiliaries[1]);
 connect(net, delta_net_principal(net, ignored), ret.auxiliaries[2]);
 connect(net, split.auxiliaries[1], invoke.auxiliaries[2]);
 plan.take(p.principal, invoke.principal);
 if (!plan.commit()) { return delta_net_rule_error(runtime, runtime.diagnostic.message); }
	if (!delta_net_destroy_checked(runtime, &plan.stage, operation))
	{ return delta_net_rule_error(runtime, "Committed effect cleanup failed"); }
 return result;
}

fn DeltaLeafResult delta_net_handler_return_rule(DeltaNetRuntime* runtime, NetRef operation, bool commit)
{
 Net* net = runtime.net;
 PracticalAgent* p = &net.nodes.get_ref(operation).agent.practical;
 NetRef scope;
 int status = delta_net_scope(runtime, p.auxiliaries[3], &scope);
 if (status == -1) { return delta_net_blocked(p.auxiliaries[3]); }
 if (status != 1) { return delta_net_rule_error(runtime, "Handler return lost its current scope"); }
 PracticalAgent* h = &net.nodes.get_ref(scope).agent.practical;
 NetRef saved = delta_net_value_at(net, p.auxiliaries[1]);
 if (saved == INVALID_NET_REF) { return delta_net_blocked(p.auxiliaries[1]); }
 if (net.nodes.get_ref(saved).type != NET_HANDLER_SCOPE_AGENT || net.nodes.get_ref(saved).agent.practical.effect_epoch != h.effect_epoch)
 { return delta_net_rule_error(runtime, "Handler return scope identity mismatch"); }
 DeltaNetOperation* handler = &runtime.image.operations[h.descriptor];
 NetRef function = delta_net_value_at(net, h.auxiliaries[2]);
 if (function == INVALID_NET_REF) { return delta_net_blocked(h.auxiliaries[2]); }
 if (net.nodes.get_ref(function).type != NET_FUNCTION_AGENT) { return delta_net_rule_error(runtime, "Invalid handler return function"); }
 DeltaLeafResult result = delta_net_effect_budget(h.auxiliaries.len);
 if (!commit) { return result; }
 DeltaNetEffectPlan plan;
 if (!delta_net_effect_plan(&plan, runtime, result)) { return delta_net_rule_error(runtime, runtime.diagnostic.message); }
 defer plan.deinit();
 NetRef call = delta_net_stage_call(runtime, &plan.stage, function);
 if (call == INVALID_NET_REF) { return delta_net_rule_error(runtime, runtime.diagnostic.message); }
 PracticalAgent* invoke = &net.nodes.get_ref(call).agent.practical;
 usz arity = handler.stateful ? 2 : 1;
 if (invoke.auxiliaries.len != arity + 3) { return delta_net_rule_error(runtime, "Handler return function arity mismatch"); }
 plan.take(p.auxiliaries[0], invoke.auxiliaries[1]);
 if (!plan.borrow(h.auxiliaries[2], invoke.auxiliaries[0])
  || !plan.borrow(h.auxiliaries[1], invoke.auxiliaries[arity + 1])
  || !plan.borrow(h.auxiliaries[0], invoke.auxiliaries[arity + 2])
  || (handler.stateful && !plan.borrow(h.auxiliaries[h.auxiliaries.len - 1], invoke.auxiliaries[2])))
 { return delta_net_rule_error(runtime, runtime.diagnostic.message); }
 for (usz i = 1; i < 4; i++) { if (!plan.erase(p.auxiliaries[i])) { return delta_net_rule_error(runtime, runtime.diagnostic.message); } }
 plan.take(p.principal, invoke.principal);
 if (!plan.commit()) { return delta_net_rule_error(runtime, runtime.diagnostic.message); }
	if (!delta_net_destroy_checked(runtime, &plan.stage, operation))
	{ return delta_net_rule_error(runtime, "Committed handler cleanup failed"); }
 return result;
}

fn DeltaLeafResult delta_net_perform_rule(DeltaNetRuntime* runtime, NetRef operation,
 bool commit, bool external_only)
{
 Net* net = runtime.net;
 PracticalAgent* p = &net.nodes.get_ref(operation).agent.practical;
 DeltaNetOperation* op = &runtime.image.operations[p.descriptor];
 if (!runtime.effects || op.target >= runtime.program.effects.operations.len || op.parameters.len != op.arity)
 { return delta_net_rule_error(runtime, "Invalid resolved effect operation", op.span); }
 mitos::DeltaOperationDescriptor* performed = &runtime.program.effects.operations[op.target];
 for (usz i = 0; i < op.arity; i++)
 {
  NetRef argument = delta_net_value_at(net, p.auxiliaries[i]);
  if (argument == INVALID_NET_REF) { return delta_net_blocked(p.auxiliaries[i]); }
  argument = delta_net_unwrap(net, argument);
  if (argument == INVALID_NET_REF || net.nodes.get_ref(argument).type == REPLICATOR)
  { return delta_net_rule_error(runtime, "Effect arguments cannot contain implicit Spread alternatives", op.span); }
  if (commit && !delta_net_assert_type(runtime, delta_net_runtime_type(runtime, argument), op.parameters[i], op.span))
  { return delta_net_rule_error(runtime, runtime.diagnostic.message); }
 }
 NetRef cursor = p.auxiliaries[op.arity + 1];
 NetRef selected = INVALID_NET_REF;
 usz clause_index;
 usz depth;
 for (; depth < DELTA_NET_SCOPE_LIMIT; depth++)
 {
  NetRef scope;
  int status = delta_net_scope(runtime, cursor, &scope);
  if (status == -1) { return delta_net_blocked(cursor); }
  if (status < 0) { return delta_net_rule_error(runtime, "Malformed effect handler chain", op.span); }
  if (!status) { break; }
  PracticalAgent* h = &net.nodes.get_ref(scope).agent.practical;
  DeltaNetOperation* handler = &runtime.image.operations[h.descriptor];
  bool handles;
  foreach (i, clause : handler.clauses)
  {
   if (clause.effect != op.effect) { continue; }
   handles = true;
   if (clause.operation == performed.id) { selected = scope; clause_index = (usz)i; break; }
  }
  if (handles)
  {
   if (selected == INVALID_NET_REF) { return delta_net_rule_error(runtime, "Nearest handler is missing the performed operation clause", op.span); }
   break;
  }
  cursor = h.auxiliaries[0];
 }
 if (depth == DELTA_NET_SCOPE_LIMIT) { return delta_net_rule_error(runtime, "Effect handler chain exceeds its depth bound", op.span); }
 if (selected == INVALID_NET_REF)
 {
  if (external_only)
  {
   mitos::TypeId element;
   mitos::TypeId cell_type;
   if (performed.host_kind != mitos::DeltaEffectHostKind.DELTA_EFFECT_EXTERNAL
    || delta_net_cells_operation(runtime, op, &element, &cell_type) >= 0) { return delta_net_blocked(); }
  }
  return delta_net_host_rule(runtime, operation, commit);
 }
 if (external_only) { return delta_net_blocked(); }
 PracticalAgent* h = &net.nodes.get_ref(selected).agent.practical;
 DeltaNetOperation* handler = &runtime.image.operations[h.descriptor];
 DeltaNetClause* clause = &handler.clauses[clause_index];
 if (clause.parameters.len != op.arity || clause.result != op.type_id || clause.multi != performed.multi)
 { return delta_net_rule_error(runtime, "Handler clause does not match the concrete operation signature", op.span); }
 NetRef function = delta_net_value_at(net, h.auxiliaries[clause_index + 3]);
 if (function == INVALID_NET_REF) { return delta_net_blocked(h.auxiliaries[clause_index + 3]); }
 if (net.nodes.get_ref(function).type != NET_FUNCTION_AGENT) { return delta_net_rule_error(runtime, "Handler clause is not a function", clause.span); }
 if (delta_net_authority_slot(runtime) == usz::max || !delta_net_free_aliases(runtime))
 { return delta_net_rule_error(runtime, "Continuation authority budget exhausted", op.span); }
 if (clause.multi && (delta_net_effect_captures_affine(runtime, p.auxiliaries[op.arity])
  || delta_net_effect_captures_affine(runtime, p.auxiliaries[op.arity + 1])))
 { return delta_net_rule_error(runtime, "Multi-shot continuation cannot capture a live affine resource", op.span); }
 DeltaLeafResult result = delta_net_effect_budget(op.arity + h.auxiliaries.len);
 if (!commit) { return result; }
 DeltaNetEffectPlan plan;
 if (!delta_net_effect_plan(&plan, runtime, result)) { return delta_net_rule_error(runtime, runtime.diagnostic.message); }
 defer plan.deinit();
 NetRef resumption = delta_net_effect_agent(&plan, NET_RESUMPTION_AGENT, 2, (uint)h.descriptor);
 NetRef call = delta_net_stage_call(runtime, &plan.stage, function);
 if (resumption == INVALID_NET_REF || call == INVALID_NET_REF) { return delta_net_rule_error(runtime, runtime.diagnostic.message); }
 PracticalAgent* resume = &net.nodes.get_ref(resumption).agent.practical;
 PracticalAgent* invoke = &net.nodes.get_ref(call).agent.practical;
 usz arity = (usz)op.arity + (handler.stateful ? (usz)2 : (usz)1);
 if (invoke.auxiliaries.len != arity + 3) { return delta_net_rule_error(runtime, "Handler clause function arity mismatch", clause.span); }
 if (!plan.borrow(h.auxiliaries[clause_index + 3], invoke.auxiliaries[0])
  || !plan.borrow(h.auxiliaries[1], invoke.auxiliaries[arity + 1])
  || !plan.borrow(h.auxiliaries[0], invoke.auxiliaries[arity + 2])
  || (handler.stateful && !plan.borrow(h.auxiliaries[h.auxiliaries.len - 1], invoke.auxiliaries[op.arity + 1])))
 { return delta_net_rule_error(runtime, runtime.diagnostic.message); }
 for (usz i = 0; i < op.arity; i++) { plan.take(p.auxiliaries[i], invoke.auxiliaries[i + 1]); }
 plan.take(p.auxiliaries[op.arity], resume.auxiliaries[0]);
 plan.take(p.auxiliaries[op.arity + 1], resume.auxiliaries[1]);
 connect(net, resume.principal, invoke.auxiliaries[arity]);
 plan.take(p.principal, invoke.principal);
 if (!delta_net_authorize(runtime, resumption, { .kind = NET_AUTH_RESUME, .state = NET_AUTH_LIVE,
  .multi = clause.multi, .holder = INVALID_NET_REF, .result_type = clause.result, .scope_identity = h.effect_epoch }))
 { return delta_net_rule_error(runtime, "Could not register continuation authority", op.span); }
 if (!plan.commit())
 {
  delta_net_effect_erase(runtime, resumption);
  return delta_net_rule_error(runtime, runtime.diagnostic.message);
 }
	if (!delta_net_destroy_checked(runtime, &plan.stage, operation))
	{ return delta_net_rule_error(runtime, "Committed continuation cleanup failed"); }
 return result;
}

fn bool delta_net_capture_push(Net* net, NetRef port, NetRef[] pending, usz* count)
{
 if (!net.ports.contains_ref(port) || net.ports.get_ref(port).polarity != CHILD) { return true; }
 if (*count == pending.len) { return false; }
 NetRef peer = delta_net_peer(net, port);
 if (peer == INVALID_NET_REF) { return false; }
 pending[(*count)++] = peer;
 return true;
}

// Structural capability reachability, not demand or evaluation: inspect Fan
// wiring without entering user code. Binder outputs do not make their defining
// contexts reachable. Unrelated live Cells in other branches are not rejected.
fn bool delta_net_effect_claim_affine_captures(
	DeltaNetRuntime* runtime,
	NetRef input,
	uint[] owners,
	uint owner,
	bool* conflict
)
{
	*conflict = false;
	if (!runtime.effects) return true;
	bool has_authority;
	foreach (&record : runtime.effects.authorities[:runtime.effects.used])
	{
		if (record.state == NET_AUTH_LIVE && record.aliases
			&& (record.kind == NET_AUTH_CELL || !record.multi))
		{ has_authority = true; break; }
	}
	if (!has_authority) return true;
	if (!owner || owners.len < runtime.effects.used)
	{
		delta_net_fail(runtime, "Invalid affine capture ownership table");
		return false;
	}
	Net* net = runtime.net;
	usz port_capacity = net.ports.live_count;
	if (port_capacity > DELTA_NET_EFFECT_ALIAS_LIMIT)
	{ port_capacity = DELTA_NET_EFFECT_ALIAS_LIMIT; }
	usz node_capacity = net.nodes.live_count;
	if (node_capacity > DELTA_NET_EFFECT_ALIAS_LIMIT)
	{ node_capacity = DELTA_NET_EFFECT_ALIAS_LIMIT; }
	if (!port_capacity || !node_capacity)
	{
		delta_net_fail(runtime, "Empty affine capture graph");
		return false;
	}
 usz scratch_bytes = (port_capacity + node_capacity * 2) * (usz)NetRef::size;
 if (runtime.execution && !runtime.execution.reserve_reservation_budget(scratch_bytes))
 {
  delta_net_fail(runtime, "Could not admit affine capture scratch");
  return false;
 }
 defer
 {
  if (runtime.execution) { runtime.execution.release_reservation_budget(scratch_bytes); }
 }
	NetRef[]? pending_allocation =
		alloc::new_array_try(runtime.allocator, NetRef, (sz)port_capacity);
	if (catch pending_allocation)
	{
		delta_net_fail(runtime, "Could not allocate affine capture worklist");
		return false;
	}
	NetRef[] pending = pending_allocation;
	defer alloc::free(runtime.allocator, pending);
	NetRef[]? seen_allocation =
		alloc::new_array_try(runtime.allocator, NetRef, (sz)node_capacity * 2);
	if (catch seen_allocation)
	{
		delta_net_fail(runtime, "Could not allocate affine capture visited set");
		return false;
	}
	NetRef[] seen = seen_allocation;
	defer alloc::free(runtime.allocator, seen);
	usz count;
	usz visited;
	if (!delta_net_capture_push(net, input, pending[..], &count))
	{
		delta_net_fail(runtime, "Malformed affine capture boundary");
		return false;
	}
	while (count)
	{
		NetRef port = pending[--count];
		if (!net.ports.contains_ref(port))
		{
			delta_net_fail(runtime, "Stale affine capture wire");
			return false;
		}
		Port* incoming = net.ports.get_ref(port);
		NetRef reference = incoming.node_id;
		if (!net.nodes.contains_ref(reference)) continue;
		Node* node = net.nodes.get_ref(reference);
		if (node.type == FAN && port == node.agent.fan.right
			&& net.ports.get_ref(node.agent.fan.principal).polarity == PARENT)
		{ continue; }
		usz bucket = delta_net_alias_bucket(reference) % (usz)seen.len;
		while (seen[bucket].generation && seen[bucket] != reference)
		{ bucket = (bucket + 1) % (usz)seen.len; }
		if (seen[bucket] == reference) continue;
		seen[bucket] = reference;
		if (++visited > node_capacity)
		{
			delta_net_fail(runtime,
				"Affine capture graph exceeds its traversal bound");
			return false;
		}
		if (node.type == NET_CELL_AGENT || node.type == NET_RESUMPTION_AGENT)
		{
			DeltaNetAuthority* authority = delta_net_authority(runtime, reference);
			if (!authority)
			{
				delta_net_fail(runtime,
					"Graph capture contains forged affine authority");
				return false;
			}
			if (authority.state == NET_AUTH_LIVE
				&& (authority.kind == NET_AUTH_CELL || !authority.multi))
			{
				usz index = (usz)(authority
					- &runtime.effects.authorities[0]);
				if (index >= owners.len)
				{
					delta_net_fail(runtime,
						"Affine capture authority is outside its ownership table");
					return false;
				}
				if (owners[index] && owners[index] != owner)
				{ *conflict = true; return true; }
				owners[index] = owner;
			}
		}
		bool valid = true;
		switch (node.type)
		{
		case FAN:
			if (net.ports.get_ref(node.agent.fan.principal).polarity == PARENT)
			{ valid = delta_net_capture_push(net, node.agent.fan.left,
				pending[..], &count); }
			else
			{
				valid = delta_net_capture_push(net, node.agent.fan.principal,
					pending[..], &count)
					&& delta_net_capture_push(net, node.agent.fan.right,
						pending[..], &count);
			}
		case REPLICATOR:
			if (net.ports.get_ref(node.agent.replicator.principal).polarity
				== CHILD)
			{ valid = delta_net_capture_push(net,
				node.agent.replicator.principal, pending[..], &count); }
			else
			{
				foreach (aux : node.agent.replicator.auxiliaries)
				{
					if (!delta_net_capture_push(net, aux, pending[..], &count))
					{ valid = false; break; }
				}
			}
		case NET_DEMAND_AGENT:
			// Executable bodies enter a demand adapter through its PARENT
			// auxiliary. Its dependency is the CHILD principal.
			valid = node.agent.practical.auxiliaries.len == 1
				&& delta_net_capture_push(net,
					node.agent.practical.principal, pending[..], &count);
		case ERASER: break;
		default:
			if (!is_practical_agent_type(node.type))
			{ valid = false; break; }
			foreach (aux : node.agent.practical.auxiliaries)
			{
				if (!delta_net_capture_push(net, aux, pending[..], &count))
				{ valid = false; break; }
			}
		}
		if (!valid)
		{
			delta_net_fail(runtime,
				"Affine capture graph exceeds its traversal bound or has an open wire");
			return false;
		}
	}
	return true;
}
fn bool delta_net_effect_captures_affine(
	DeltaNetRuntime* runtime,
	NetRef input
)
{
	if (!runtime.effects) return false;
	uint[DELTA_NET_EFFECT_LIMIT] owners;
	foreach (&entry : owners) *entry = 0;
	bool conflict;
	if (!delta_net_effect_claim_affine_captures(runtime, input,
		owners[..], 1, &conflict)) return true;
	foreach (owner : owners[:runtime.effects.used])
	{ if (owner) return true; }
	return false;
}


fn DeltaLeafResult delta_net_resume_rule(DeltaNetRuntime* runtime, NetRef operation, bool commit, bool abort)
{
 Net* net = runtime.net;
 PracticalAgent* p = &net.nodes.get_ref(operation).agent.practical;
 DeltaNetOperation* op = &runtime.image.operations[p.descriptor];
 if (op.arity != (usz)(op.stateful && !abort ? 3 : 2))
 { return delta_net_rule_error(runtime, "Invalid resumption operand layout", op.span); }
 NetRef resumption = delta_net_value_at(net, p.auxiliaries[0]);
 if (resumption == INVALID_NET_REF) { return delta_net_blocked(p.auxiliaries[0]); }
 DeltaNetAuthority* authority = delta_net_authority(runtime, resumption);
 if (!authority || authority.kind != NET_AUTH_RESUME || authority.aborted
  || (authority.state != NET_AUTH_LIVE && !(abort && authority.state == NET_AUTH_USED)))
 { return delta_net_rule_error(runtime, "Continuation is forged, consumed, cancelled or released", op.span); }
 PracticalAgent* captured = &net.nodes.get_ref(resumption).agent.practical;
 if (captured.auxiliaries.len != 2) { return delta_net_rule_error(runtime, "Invalid continuation graph", op.span); }
 NetRef value = delta_net_value_at(net, p.auxiliaries[1]);
 if (value == INVALID_NET_REF) { return delta_net_blocked(p.auxiliaries[1]); }
 if (!abort && commit && !delta_net_assert_type(runtime, delta_net_runtime_type(runtime, value), authority.result_type, op.span))
 { return delta_net_rule_error(runtime, runtime.diagnostic.message); }
 NetRef[DELTA_NET_SCOPE_LIMIT] chain;
 usz count;
 NetRef cursor = captured.auxiliaries[1];
 bool found;
 for (; count < chain.len; count++)
 {
  NetRef scope;
  int status = delta_net_scope(runtime, cursor, &scope);
  if (status == -1) { return delta_net_blocked(cursor); }
  if (status != 1) { return delta_net_rule_error(runtime, "Continuation lost its captured handler scope", op.span); }
  chain[count] = scope;
  PracticalAgent* h = &net.nodes.get_ref(scope).agent.practical;
  if (h.effect_epoch == authority.scope_identity) { count++; found = true; break; }
  cursor = h.auxiliaries[0];
 }
 if (!found) { return delta_net_rule_error(runtime, "Continuation handler prefix exceeds its depth bound", op.span); }
 PracticalAgent* selected = &net.nodes.get_ref(chain[count - 1]).agent.practical;
 DeltaNetOperation* handler = &runtime.image.operations[selected.descriptor];
 if (!abort && handler.stateful != op.stateful)
 { return delta_net_rule_error(runtime, "Stateful continuation requires resumeWithState", op.span); }
 if (op.stateful && !abort)
 {
  NetRef state = delta_net_value_at(net, p.auxiliaries[2]);
  if (state == INVALID_NET_REF) { return delta_net_blocked(p.auxiliaries[2]); }
  if (!handler.type_id) { return delta_net_rule_error(runtime, "Handler has no declared state type", op.span); }
  if (commit && !delta_net_assert_type(runtime, delta_net_runtime_type(runtime, state), handler.type_id, op.span))
  { return delta_net_rule_error(runtime, runtime.diagnostic.message); }
 }
 if (!abort && authority.multi && (delta_net_effect_captures_affine(runtime, captured.auxiliaries[0])
  || delta_net_effect_captures_affine(runtime, captured.auxiliaries[1])
  || delta_net_effect_captures_affine(runtime, p.auxiliaries[1])
  || (op.stateful && delta_net_effect_captures_affine(runtime, p.auxiliaries[2]))))
 { return delta_net_rule_error(runtime, "Multi-shot resume cannot duplicate live affine ownership", op.span); }
 usz size = op.arity;
 foreach (scope : chain[:count]) { size += net.nodes.get_ref(scope).agent.practical.auxiliaries.len; }
 DeltaLeafResult result = delta_net_effect_budget(size);
 if (!commit) { return result; }
 DeltaNetEffectPlan plan;
 if (!delta_net_effect_plan(&plan, runtime, result)) { return delta_net_rule_error(runtime, runtime.diagnostic.message); }
 defer plan.deinit();
 NetRef call = delta_net_effect_agent(&plan, NET_OPERATION_AGENT, 3, runtime.image.return_call);
 if (call == INVALID_NET_REF) { return delta_net_rule_error(runtime, runtime.diagnostic.message); }
 PracticalAgent* invoke = &net.nodes.get_ref(call).agent.practical;
 plan.take(p.auxiliaries[1], invoke.auxiliaries[1]);
 if (abort)
 {
  if (!plan.borrow(selected.auxiliaries[1], invoke.auxiliaries[0])
   || !plan.borrow(p.auxiliaries[op.arity + 1], invoke.auxiliaries[2]))
  { return delta_net_rule_error(runtime, runtime.diagnostic.message); }
 }
 else
 {
  NetRef rebuilt = INVALID_NET_REF;
  for (usz reverse = count; reverse > 0; reverse--)
  {
   PracticalAgent* old = &net.nodes.get_ref(chain[reverse - 1]).agent.practical;
   NetRef fresh = delta_net_effect_agent(&plan, NET_HANDLER_SCOPE_AGENT, old.auxiliaries.len, (uint)old.descriptor);
   if (fresh == INVALID_NET_REF) { return delta_net_rule_error(runtime, runtime.diagnostic.message); }
   PracticalAgent* next = &net.nodes.get_ref(fresh).agent.practical;
   net_mutation_touch_node(net, fresh);
   next.effect_epoch = old.effect_epoch;
   for (usz slot = 0; slot < old.auxiliaries.len; slot++)
   {
    if (reverse == count && slot == 0) { if (!plan.borrow(p.auxiliaries[op.arity + 1], next.auxiliaries[slot])) { return delta_net_rule_error(runtime, runtime.diagnostic.message); } }
    else if (reverse == count && slot == 1) { if (!plan.borrow(p.auxiliaries[op.arity], next.auxiliaries[slot])) { return delta_net_rule_error(runtime, runtime.diagnostic.message); } }
    else if (reverse == count && slot == old.auxiliaries.len - 1 && op.stateful) { plan.take(p.auxiliaries[2], next.auxiliaries[slot]); }
    else if (slot == 0) { connect(net, delta_net_principal(net, rebuilt), next.auxiliaries[slot]); }
    else if (!plan.borrow(old.auxiliaries[slot], next.auxiliaries[slot])) { return delta_net_rule_error(runtime, runtime.diagnostic.message); }
   }
   rebuilt = fresh;
  }
  if (!plan.borrow(captured.auxiliaries[0], invoke.auxiliaries[0])) { return delta_net_rule_error(runtime, runtime.diagnostic.message); }
  connect(net, delta_net_principal(net, rebuilt), invoke.auxiliaries[2]);
 }
 for (usz i = 0; i < p.auxiliaries.len; i++)
 {
  if (i == 1 || (i == 2 && op.stateful && !abort)) { continue; }
  if (!plan.erase(p.auxiliaries[i])) { return delta_net_rule_error(runtime, runtime.diagnostic.message); }
 }
 plan.take(p.principal, invoke.principal);
 if (!plan.commit()) { return delta_net_rule_error(runtime, runtime.diagnostic.message); }
 if (abort || !authority.multi) { authority.state = NET_AUTH_USED; }
 if (abort) { authority.aborted = true; }
	if (!delta_net_destroy_checked(runtime, &plan.stage, operation))
	{ return delta_net_rule_error(runtime, "Committed effect cleanup failed"); }
 return result;
}

fn bool delta_net_effect_share_probe(DeltaNetRuntime* runtime, NetRef source, usz count)
{
 if (!runtime.net.nodes.contains_ref(source)) { return false; }
 AgentType kind = runtime.net.nodes.get_ref(source).type;
 if (kind != NET_RESUMPTION_AGENT && kind != NET_CELL_AGENT) { return true; }
 DeltaNetAuthority* authority = delta_net_authority(runtime, source);
 return authority && authority.state != NET_AUTH_RELEASED && delta_net_free_aliases(runtime) >= count;
}

fn bool delta_net_effect_exact(mitos::TypePattern* pattern, mitos::TypeId type_id)
{ return pattern.kind == mitos::TypePatternKind.TYPE_PATTERN_EXACT && pattern.constructor == type_id && !pattern.variable.len && !pattern.arguments.len; }
fn bool delta_net_effect_variable(mitos::TypePattern* pattern, String variable)
{ return pattern.kind == mitos::TypePatternKind.TYPE_PATTERN_VARIABLE && pattern.variable == variable && !pattern.arguments.len; }
fn bool delta_net_effect_cell_pattern(mitos::TypePattern* pattern, String variable)
{
 return pattern.kind == mitos::TypePatternKind.TYPE_PATTERN_APPLICATION && pattern.constructor == mitos::TYPE_ID_CELL
  && pattern.arguments.len == 1 && delta_net_effect_variable(&pattern.arguments[0], variable);
}

// Match the canonical effect declaration and its concrete instance, not just
// the spelling \"Cells\" or an attacker-supplied graph descriptor.
fn int delta_net_cells_operation(DeltaNetRuntime* runtime, DeltaNetOperation* op, mitos::TypeId* element, mitos::TypeId* cell_type)
{
 if (!(runtime.program.feature_manifest.required & mitos::DELTA_FEATURE_AFFINE_CELLS)) { return -1; }
 mitos::DeltaEffectInstanceDescriptor* instance;
 foreach (&candidate : runtime.program.effects.instances) { if (candidate.id == op.effect) { instance = candidate; break; } }
 if (!instance || !instance.constructor || (usz)instance.constructor > runtime.program.effects.effects.len || instance.arguments.len != 1) { return -1; }
 mitos::DeltaEffectDescriptor* effect = &runtime.program.effects.effects[(usz)instance.constructor - 1];
 if (effect.id != instance.constructor || effect.key.name != "Cells" || effect.parameters.len != 1 || effect.operations.len != 4
  || !mitos::symbol_key_is_canonical(&effect.key) || effect.key.kind != mitos::SymbolKind.SYMBOL_EFFECT
  || !mitos::source_linkage_matches(effect.name, &effect.key) || effect.key.arity != 1
  || !mitos::source_module_is_known(&effect.key.owner, &runtime.program.module_key, runtime.program.source_modules)
  || !mitos::symbol_key_is_canonical(&instance.key) || instance.key.kind != mitos::SymbolKind.SYMBOL_EFFECT
  || instance.key.name != effect.key.name || instance.key.arity != 1
  || !mitos::module_key_equal(&instance.key.owner, &effect.key.owner)) { return -1; }
 int matched = -1;
 foreach (index, operation_id : effect.operations)
 {
  if (!operation_id || (usz)operation_id > runtime.program.effects.operations.len) { return -1; }
  mitos::DeltaOperationDescriptor* operation = &runtime.program.effects.operations[(usz)operation_id - 1];
  if (operation.id != operation_id || operation.effect != effect.id
   || operation.host_kind != mitos::DeltaEffectHostKind.DELTA_EFFECT_ORDERED || !operation.ordered
   || !mitos::symbol_key_is_canonical(&operation.key) || operation.key.kind != mitos::SymbolKind.SYMBOL_EFFECT_OPERATION
   || operation.key.name != operation.name || operation.key.arity != operation.parameter_types.len
   || !mitos::module_key_equal(&operation.key.owner, &effect.key.owner)
   || operation.parameter_patterns.len != operation.parameter_types.len) { return -1; }
  String variable = effect.parameters[0];
  bool valid;
  switch (index)
  {
  case 0: valid = operation.name == "create" && operation.parameter_types.len == 1
   && delta_net_effect_variable(&operation.parameter_types[0], variable) && delta_net_effect_cell_pattern(&operation.result_type, variable);
  case 1: valid = operation.name == "read" && operation.parameter_types.len == 1
   && delta_net_effect_cell_pattern(&operation.parameter_types[0], variable) && delta_net_effect_variable(&operation.result_type, variable);
  case 2: valid = operation.name == "write" && operation.parameter_types.len == 2
   && delta_net_effect_cell_pattern(&operation.parameter_types[0], variable) && delta_net_effect_variable(&operation.parameter_types[1], variable)
   && delta_net_effect_exact(&operation.result_type, mitos::TYPE_ID_UNIT);
  case 3: valid = operation.name == "freeze" && operation.parameter_types.len == 1
   && delta_net_effect_cell_pattern(&operation.parameter_types[0], variable) && delta_net_effect_variable(&operation.result_type, variable);
  default: return -1;
  }
  if (!valid) { return -1; }
  if ((usz)op.target == (usz)operation_id - 1) { matched = (int)index; }
 }
 if (matched < 0 || !op.parameters.len) { return -1; }
 *element = instance.arguments[0];
 *cell_type = matched == 0 ? op.type_id : op.parameters[0];
 mitos::TypeDescriptor* type = mitos::type_descriptor(&runtime.program.types, *cell_type);
 if (!type || type.kind != mitos::TypeDescriptorKind.TYPE_DESCRIPTOR_INSTANCE
  || type.constructor != mitos::TYPE_ID_CELL || type.arguments.len != 1 || type.arguments[0] != *element) { return -1; }
 bool concrete;
 switch (matched)
 {
 case 0: concrete = op.arity == 1 && op.parameters[0] == *element && op.type_id == *cell_type;
 case 1:
 case 3: concrete = op.arity == 1 && op.parameters[0] == *cell_type && op.type_id == *element;
 case 2: concrete = op.arity == 2 && op.parameters[0] == *cell_type && op.parameters[1] == *element && op.type_id == mitos::TYPE_ID_UNIT;
 default: return -1;
 }
 return concrete ? matched : -1;
}

fn DeltaLeafResult delta_net_cell_rule(DeltaNetRuntime* runtime, NetRef operation, int ordinal, mitos::TypeId element, mitos::TypeId cell_type, bool commit)
{
 Net* net = runtime.net;
 PracticalAgent* p = &net.nodes.get_ref(operation).agent.practical;
 DeltaNetOperation* op = &runtime.image.operations[p.descriptor];
 DeltaNetAuthority* authority;
 NetRef holder = INVALID_NET_REF;
 if (ordinal)
 {
  NetRef cell = delta_net_unwrap(net, delta_net_value_at(net, p.auxiliaries[0]));
  authority = delta_net_authority(runtime, cell);
  if (!authority || authority.kind != NET_AUTH_CELL || authority.state != NET_AUTH_LIVE
   || authority.element_type != element || net.nodes.get_ref(cell).agent.practical.type_id != (uint)cell_type)
  { return delta_net_rule_error(runtime, "Cell is forged, frozen, released or belongs to another runtime or element type", op.span); }
  holder = authority.holder;
  if (!net.nodes.contains_ref(holder) || net.nodes.get_ref(holder).agent.practical.auxiliaries.len != 1)
  { return delta_net_rule_error(runtime, "Cell lost its owned graph content", op.span); }
 }
 else if (delta_net_authority_slot(runtime) == usz::max || !delta_net_free_aliases(runtime))
 { return delta_net_rule_error(runtime, "Cell authority budget exhausted", op.span); }
 if (ordinal == 0 || ordinal == 2)
 {
  NetRef payload = delta_net_value_at(net, p.auxiliaries[ordinal == 2 ? 1 : 0]);
  DeltaNetReadiness readiness = delta_net_ready(runtime, payload);
  if (readiness != DELTA_NET_READY) { return delta_net_readiness_leaf(runtime, readiness, p.auxiliaries[ordinal == 2 ? 1 : 0]); }
  usz remaining = delta_net_value_budget(net);
  DeltaNetCellContainment containment = delta_net_has_live_cell(runtime, payload, &remaining);
  // Exhaustion and malformed metadata already recorded their own diagnostic.
  if (containment == DELTA_CELL_EXHAUSTED || containment == DELTA_CELL_INVALID)
  { return delta_net_rule_error(runtime, runtime.diagnostic.message, op.span); }
  if (containment == DELTA_CELL_FOUND
   || delta_net_effect_captures_affine(runtime, p.auxiliaries[ordinal == 2 ? 1 : 0]))
  { return delta_net_rule_error(runtime, "Cell content must be immutable-copyable and contain no live Cell", op.span); }
  payload = delta_net_unwrap(net, payload);
  if (net.nodes.get_ref(payload).type == NET_RESUMPTION_AGENT || net.nodes.get_ref(payload).type == NET_HANDLER_SCOPE_AGENT)
  { return delta_net_rule_error(runtime, "Cell content cannot contain continuation authority", op.span); }
 }
 DeltaLeafResult result = delta_net_effect_budget((usz)op.arity + 4);
 if (!commit) { return result; }
 DeltaNetEffectPlan plan;
 if (!delta_net_effect_plan(&plan, runtime, result)) { return delta_net_rule_error(runtime, runtime.diagnostic.message); }
 defer plan.deinit();
 NetRef call = delta_net_effect_agent(&plan, NET_OPERATION_AGENT, 3, runtime.image.return_call);
 if (call == INVALID_NET_REF) { return delta_net_rule_error(runtime, runtime.diagnostic.message); }
 PracticalAgent* invoke = &net.nodes.get_ref(call).agent.practical;
 NetRef cell = INVALID_NET_REF;
 if (!ordinal)
 {
  holder = delta_net_effect_agent(&plan, NET_CELL_AGENT, 1, 0, (uint)cell_type);
  cell = delta_net_effect_agent(&plan, NET_CELL_AGENT, 0, 0, (uint)cell_type);
  if (holder == INVALID_NET_REF || cell == INVALID_NET_REF) { return delta_net_rule_error(runtime, runtime.diagnostic.message); }
  plan.take(p.auxiliaries[0], net.nodes.get_ref(holder).agent.practical.auxiliaries[0]);
  connect(net, delta_net_principal(net, cell), invoke.auxiliaries[1]);
 }
 else
 {
  NetRef content = net.nodes.get_ref(holder).agent.practical.auxiliaries[0];
  if (ordinal == 1)
  {
   if (!plan.borrow(content, invoke.auxiliaries[1])) { return delta_net_rule_error(runtime, runtime.diagnostic.message); }
  }
  else if (ordinal == 2)
  {
   NetRef unit = delta_net_effect_agent(&plan, I64_AGENT, 0, 0, (uint)mitos::TYPE_ID_UNIT);
   if (unit == INVALID_NET_REF || !plan.erase(content)) { return delta_net_rule_error(runtime, runtime.diagnostic.message); }
   plan.take(p.auxiliaries[1], content);
   connect(net, delta_net_principal(net, unit), invoke.auxiliaries[1]);
  }
  else { plan.take(content, invoke.auxiliaries[1]); }
  if (!plan.erase(p.auxiliaries[0])) { return delta_net_rule_error(runtime, runtime.diagnostic.message); }
 }
 plan.take(p.auxiliaries[op.arity], invoke.auxiliaries[0]);
 plan.take(p.auxiliaries[op.arity + 1], invoke.auxiliaries[2]);
 plan.take(p.principal, invoke.principal);
 if (!ordinal)
 {
  if (!net_mutation_reserve_growth(net, 0, 1, 1, 1))
  { return delta_net_rule_error(runtime, "Could not reserve Cell ownership root notification", op.span); }
  if (!delta_net_stage_precharge_growth(&plan.stage, 0, 1, 0, 1))
  { return delta_net_rule_error(runtime, "Could not precharge Cell ownership root", op.span); }
  if (!net.interfaces.try_reserve(1) || !net.ports.try_reserve(1))
  { return delta_net_rule_error(runtime, "Could not reserve Cell ownership root", op.span); }
 }
 if (!ordinal && !delta_net_authorize(runtime, cell, { .kind = NET_AUTH_CELL, .state = NET_AUTH_LIVE,
  .holder = INVALID_NET_REF, .root = INVALID_NET_REF, .element_type = element, .result_type = cell_type }))
 { return delta_net_rule_error(runtime, "Could not register Cell authority", op.span); }
 if (!plan.commit())
 {
  if (!ordinal) { delta_net_effect_erase(runtime, cell); }
  return delta_net_rule_error(runtime, runtime.diagnostic.message);
 }
 if (!ordinal)
 {
  authority = delta_net_authority(runtime, cell);
  authority.holder = holder;
  authority.root = new_interface(net, RESOURCE_ROOT, "");
  connect(net, net.interfaces.get_ref(authority.root).port, delta_net_principal(net, holder));
 }
 if (ordinal == 3) { authority.state = NET_AUTH_USED; }
 if (ordinal == 3) { delta_net_cell_release_holder(runtime, authority); }
 runtime.effects.ordered_commits++;
	if (!delta_net_destroy_checked(runtime, &plan.stage, operation))
	{ return delta_net_rule_error(runtime, "Committed ordered effect cleanup failed"); }
 return result;
}

fn bool delta_net_console_operation(DeltaNetRuntime* runtime, DeltaNetOperation* op)
{
 mitos::DeltaOperationDescriptor* operation = &runtime.program.effects.operations[op.target];
 if (!operation.effect || (usz)operation.effect > runtime.program.effects.effects.len) { return false; }
 mitos::DeltaEffectDescriptor* effect = &runtime.program.effects.effects[(usz)operation.effect - 1];
 return effect.key.name == "Console" && !effect.parameters.len && !effect.key.arity
  && mitos::symbol_key_is_canonical(&effect.key) && effect.key.kind == mitos::SymbolKind.SYMBOL_EFFECT
  && mitos::source_linkage_matches(effect.name, &effect.key)
  && mitos::source_module_is_known(&effect.key.owner, &runtime.program.module_key, runtime.program.source_modules)
  && operation.effect == effect.id && operation.name == "print"
  && operation.host_kind == mitos::DeltaEffectHostKind.DELTA_EFFECT_EXTERNAL
  && operation.parameter_patterns.len == 1 && operation.parameter_types.len == 1
  && delta_net_effect_exact(&operation.parameter_types[0], mitos::TYPE_ID_STRING)
  && delta_net_effect_exact(&operation.result_type, mitos::TYPE_ID_UNIT)
  && mitos::symbol_key_is_canonical(&operation.key) && operation.key.kind == mitos::SymbolKind.SYMBOL_EFFECT_OPERATION
  && operation.key.name == operation.name && operation.key.arity == 1
  && mitos::module_key_equal(&operation.key.owner, &effect.key.owner)
  && op.arity == 1 && op.parameters[0] == mitos::TYPE_ID_STRING && op.type_id == mitos::TYPE_ID_UNIT;
}

fn DeltaLeafResult delta_net_host_rule(DeltaNetRuntime* runtime, NetRef operation, bool commit)
{
 Net* net = runtime.net;
 PracticalAgent* p = &net.nodes.get_ref(operation).agent.practical;
 DeltaNetOperation* op = &runtime.image.operations[p.descriptor];
 mitos::TypeId element;
 mitos::TypeId cell_type;
 int ordinal = delta_net_cells_operation(runtime, op, &element, &cell_type);
 if (ordinal >= 0) { return delta_net_cell_rule(runtime, operation, ordinal, element, cell_type, commit); }
 mitos::DeltaOperationDescriptor* performed = &runtime.program.effects.operations[op.target];
 if (performed.host_kind != mitos::DeltaEffectHostKind.DELTA_EFFECT_EXTERNAL)
 { return delta_net_rule_error(runtime, "Unhandled effect operation has no graph handler", op.span); }
 if (op.arity > DELTA_HOST_MAX_ARGUMENTS)
 { return delta_net_rule_error(runtime, "External operation exceeds the bounded native argument ABI", op.span); }
 foreach (&pending : runtime.effects.requests)
 { if (pending.active && pending.operation_node == operation) { return delta_net_blocked(); } }
 if (runtime.effects.request_count == DELTA_NET_REQUEST_LIMIT) { return delta_net_blocked(); }
 bool eligible = delta_host_prepare(runtime, operation);
 DeltaLeafResult result = { .status = DELTA_LEAF_REWRITE, .demand_port = INVALID_NET_REF };
 result.parallel_prepare = eligible;
 if (!commit) { return result; }
 if (runtime.effects.sequence == ulong::max) { return delta_net_rule_error(runtime, "External request identity space exhausted", op.span); }
 ulong[2] secret;
 if (!mitos::fill_secure_entropy(((char*)&secret)[:ulong[2]::size]) || !secret[0] || !secret[1])
 { return delta_net_rule_error(runtime, "Secure external request authority is unavailable", op.span); }
 runtime.effects.sequence++;
 foreach (&request : runtime.effects.requests)
 {
  if (request.active) { continue; }
  *request = { .token = { .high = secret[0], .low = secret[1], .sequence = runtime.effects.sequence },
   .effect = op.effect, .operation = performed.id, .result_type = op.type_id, .span = op.span,
   .source_order = op.source_order, .arity = op.arity, .effect_epoch = runtime.program.effects.epoch,
   .operation_node = operation, .active = true };
  runtime.effects.request_count++;
  break;
 }
 return result;
}

// Request APIs are coordinator-only. Concurrent native completion uses
// DeltaHostService.complete, which never reads or mutates the graph.
fn DeltaNetExternalRequest* delta_net_request_find(DeltaNetRuntime* runtime,
 DeltaNetRequestToken token, bool allow_failed = false)
{
 if (!delta_net_effect_control_valid(runtime) || (runtime.failed && !allow_failed)
  || !token.high || !token.low) { return null; }
 foreach (&request : runtime.effects.requests)
 {
  if (!request.active || request.token.sequence != token.sequence
   || ((request.token.high ^ token.high) | (request.token.low ^ token.low))) { continue; }
  if (!allow_failed && (request.effect_epoch != runtime.program.effects.epoch
   || !runtime.net.nodes.contains_ref(request.operation_node))) { return null; }
  return request;
 }
 return null;
}

fn usz delta_net_request_count(DeltaNetRuntime* runtime)
{ return delta_net_effect_control_valid(runtime) ? runtime.effects.request_count : 0; }

fn bool delta_net_request_peek(DeltaNetRuntime* runtime, DeltaNetExternalRequest* request,
 ulong after_sequence = 0)
{
 if (!delta_net_effect_control_valid(runtime) || runtime.failed || !request) { return false; }
 DeltaNetExternalRequest* earliest;
 foreach (&candidate : runtime.effects.requests)
 {
  if (!candidate.active || candidate.cancelled || candidate.token.sequence <= after_sequence) { continue; }
  if (!earliest || candidate.token.sequence < earliest.token.sequence) { earliest = candidate; }
 }
 if (!earliest) { return false; }
 *request = *earliest;
 return true;
}

fn NetRef delta_net_request_argument(DeltaNetRuntime* runtime, DeltaNetRequestToken token, usz index)
{
 DeltaNetExternalRequest* request = delta_net_request_find(runtime, token);
 if (!request || request.cancelled || index >= request.arity) { return INVALID_NET_REF; }
 return delta_net_value_at(runtime.net,
  runtime.net.nodes.get_ref(request.operation_node).agent.practical.auxiliaries[index]);
}

fn bool delta_net_request_resume(DeltaNetRuntime* runtime, DeltaNetRequestToken token, NetRef value)
{
 DeltaNetExternalRequest* request = delta_net_request_find(runtime, token);
 if (!request || request.cancelled || request.submitted || !delta_net_is_value(runtime.net, value)
  || delta_net_peer(runtime.net, delta_net_principal(runtime.net, value)) != INVALID_NET_REF) { return false; }
 DeltaNetReadiness readiness = delta_net_ready(runtime, value);
 if (readiness != DELTA_NET_READY)
 {
  if (readiness == DELTA_NET_INVALID || readiness == DELTA_NET_RESOURCE_EXHAUSTED)
  { delta_net_fail(runtime, readiness == DELTA_NET_INVALID ? "Invalid Delta value graph" : "Delta value traversal metadata exhausted"); }
  return false;
 }
 if (!delta_net_assert_type(runtime, delta_net_runtime_type(runtime, value), request.result_type, request.span)) { return false; }
 DeltaNetFinish finish;
 if (!delta_net_prepare_finish(runtime, request.operation_node, &finish)) { return false; }
 bool committed = delta_net_commit_finish(&finish, value);
 *request = {};
 runtime.effects.request_count--;
 runtime.effects.ordered_commits++;
 return committed;
}

fn bool delta_net_request_cancel(DeltaNetRuntime* runtime, DeltaNetRequestToken token)
{
 DeltaNetExternalRequest* request = delta_net_request_find(runtime, token, true);
 if (!request || request.cancelled) { return false; }
 request.cancelled = true;
 if (runtime.host && request.submitted) { runtime.host.cancel(token); }
 // Never free a graph or native lifetime from cancellation. The address-stable
 // execution owner joins workers and reports externally retained work instead.
 if (!request.submitted) { *request = {}; runtime.effects.request_count--; }
 delta_net_fail(runtime, "External graph request was cancelled");
 return true;
}

fn DeltaLeafResult delta_net_effect_rule(Net* net, NetRef incoming_port, bool commit, DeltaNetRuntime* runtime)
{
 if (!runtime || net != runtime.net || !net.ports.contains_ref(incoming_port)) { return delta_net_blocked(); }
 if (runtime.failed) { return delta_net_rule_error(runtime, runtime.diagnostic.message); }
 if (!delta_net_effect_control_valid(runtime)) { return delta_net_rule_error(runtime, "Effect authority belongs to another execution net"); }
 // A request blocks its own operation only, never unrelated graph work.
 NetRef operation = net.ports.get_ref(incoming_port).node_id;
 if (!net.nodes.contains_ref(operation) || net.nodes.get_ref(operation).type != NET_OPERATION_AGENT) { return delta_net_blocked(); }
 PracticalAgent* p = &net.nodes.get_ref(operation).agent.practical;
 if (p.descriptor >= runtime.image.operations.len) { return delta_net_rule_error(runtime, "Invalid effect operation descriptor"); }
 DeltaNetOperation* op = &runtime.image.operations[p.descriptor];
 if (p.auxiliaries.len != (sz)op.arity + 2 || op.internal) { return delta_net_rule_error(runtime, "Invalid effect continuation layout", op.span); }
 if (op.kind != NET_HANDLE && op.kind != NET_HANDLER_RETURN && op.kind != NET_PERFORM && op.kind != NET_RESUME && op.kind != NET_ABORT)
 { return delta_net_blocked(); }
 foreach (port : p.auxiliaries)
 {
  DeltaNetReadiness readiness = delta_net_ready(runtime, delta_net_value_at(net, port));
  if (readiness != DELTA_NET_READY) { return delta_net_readiness_leaf(runtime, readiness, port); }
 }
 switch (op.kind)
 {
 case NET_HANDLE: return delta_net_handle_rule(runtime, operation, commit);
 case NET_HANDLER_RETURN: return delta_net_handler_return_rule(runtime, operation, commit);
 case NET_PERFORM: return delta_net_perform_rule(runtime, operation, commit, false);
 case NET_RESUME: return delta_net_resume_rule(runtime, operation, commit, false);
 case NET_ABORT: return delta_net_resume_rule(runtime, operation, commit, true);
 default: return delta_net_blocked();
 }
}

// Retire the explicit ownership root without allocation. Live content becomes
// an ordinary Eraser wire; a frozen Cell has already moved its content away.
fn void delta_net_cell_release_holder(DeltaNetRuntime* runtime, DeltaNetAuthority* authority)
{
 Net* net = runtime.net;
 NetRef holder = authority.holder;
 if (!net.nodes.contains_ref(holder)) { return; }
 Node* node = net.nodes.get_ref(holder);
 NetRef principal = node.agent.practical.principal;
 NetRef content = node.agent.practical.auxiliaries[0];
 NetRef wire = net.ports.get_ref(principal).wire_id;
 if (net.wires.contains_ref(wire)) { net_mutation_touch_wire(net, wire); net_mutation_touch_port(net, principal); disconnect(net, wire); }
 if (net.interfaces.contains_ref(authority.root))
 {
  NetRef root_port = net.interfaces.get_ref(authority.root).port;
  net_mutation_touch_interface(net, authority.root);
  net_mutation_touch_port(net, root_port);
  net.ports.erase(net.interfaces.get_ref(authority.root).port);
  net.interfaces.erase(authority.root);
 }
 net_mutation_touch_port(net, principal);
 net.ports.erase(principal);
 net_account_node_payload_free(net, node);
 mem::free(node.agent.practical.auxiliaries);
 net_mutation_touch_node(net, holder);
 net_mutation_touch_port(net, content);
 if (delta_net_peer(net, content) == INVALID_NET_REF)
 {
  net.ports.erase(content);
  net.nodes.erase(holder);
 }
 else
 {
  *node = { .type = ERASER, .agent = { .eraser = { .principal = content } } };
  net.ports.get_ref(content).slot = { .type = PRINCIPAL };
  net_publish_eraser(net, holder);
 }
 authority.holder = INVALID_NET_REF;
 authority.root = INVALID_NET_REF;
}
