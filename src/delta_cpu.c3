module delta_net_abstract_machine;

import std::thread;
import std::thread::cpu;
import std::atomic::types;

const uint DELTA_CPU_MAX_WORKERS = 256;

const usz DELTA_CPU_STACK_BYTES = 64 * 1024;
struct DeltaCpuCounters
{
 uint workers_started;
 uint workers_used;
 uint peak_inflight;
 ulong batches;
 ulong rewrites;
 ulong overlapping_rewrites;
 ulong footprint_conflicts;
 ulong stale_claims;
 ulong coordinator_preparations;
}

// A wave owns all graph observation until every worker is quiescent. Footprints
// include both agents, every incident wire, both wire endpoints and their owner
// nodes (including shared boundaries). Workers claim generation-bearing slots;
// no allocation/reclamation or metadata access occurs during a commit. Rewiring
// is published at the join barrier, before claims are released and slots reused.
// Arena mutexes protect slot bookkeeping only, never a complete rewrite.
struct DeltaCpuJob @private
{
 NetRef[6] nodes;
 NetRef[10] ports;
 NetRef[5] wires;
 Node*[6] node_values;
 Port*[10] port_values;
 Wire*[5] wire_values;
 Node[2] agents;
 Port[10] port_snapshot;
 Wire[5] wire_snapshot;
 bool[10] dead_ports;
 bool[5] dead_wires;
 usz node_count;
 usz port_count;
 usz wire_count;
 usz claimed_nodes;
 usz claimed_ports;
 usz claimed_wires;
 NetRef principal;
 bool claimed;
 bool committed;
}

struct DeltaCpuWorker @private
{
 DeltaCpuPool* pool;
 Thread thread;
 usz index;
 ulong epoch;
 bool used;
}

struct DeltaCpuPool @private
{
 Allocator allocator;
 Mutex mutex;
 ConditionVariable available;
 ConditionVariable completed;
 DeltaCpuWorker[] workers;
 DeltaCpuJob[] jobs;
 Net* net;
 usz count;
 usz ready;
 usz finished;
 usz created;
 uint frontier_transactions;
 ulong epoch;
 bool commit;
 bool stopping;
 Atomic{uint} active;
 Atomic{uint} peak;
 Atomic{ulong} overlaps;
}

fn void delta_cpu_lock(DeltaCpuPool* pool) @private
{
 if (catch pool.mutex.lock()) unreachable("Could not lock Delta CPU scheduler");
}

fn bool delta_cpu_add_ref(NetRef[] refs, usz* count, NetRef ref) @private
{
 if (ref == INVALID_NET_REF) return true;
 foreach (existing : refs[:*count]) if (existing == ref) return true;
 if (*count == refs.len) return false;
 refs[(*count)++] = ref;
 return true;
}

fn bool delta_cpu_job(Net* net, NetRef reference, DeltaCpuJob* job) @private
{
 Node* first = net.nodes.get_ref(reference);
 if (first.type != FAN && first.type != ERASER) return false;
 NetRef principal = delta_serial_principal(first);
 NetRef peer = delta_serial_peer(net, principal);
 Port* endpoint = net.ports.get_ref(peer);
 if (endpoint.slot.type != PRINCIPAL || !net.nodes.contains_ref(endpoint.node_id)
  || endpoint.node_id == reference) return false;
 Node* second = net.nodes.get_ref(endpoint.node_id);
 if (first.type != second.type) return false;
 // Effect continuation bookkeeping remains exclusively coordinator-owned.
 for (SlotId id = 0; id < net.effects.continuations.next_id; id++)
 {
  if (!net.effects.continuations.contains_id(id)) continue;
  EffectContinuation* c = net.effects.continuations.get_ref_id(id);
  if (c.eraser == reference || c.eraser == endpoint.node_id) return false;
 }
 *job = {};
 job.principal = principal;
 job.nodes[0] = reference;
 job.nodes[1] = endpoint.node_id;
 job.node_count = 2;
 job.agents[0] = *first;
 job.agents[1] = *second;
 foreach (agent : job.agents)
 {
  if (!delta_cpu_add_ref(job.ports[..], &job.port_count, delta_serial_principal(&agent))) return false;
  if (agent.type == FAN)
  {
   if (!delta_cpu_add_ref(job.ports[..], &job.port_count, agent.agent.fan.left)
    || !delta_cpu_add_ref(job.ports[..], &job.port_count, agent.agent.fan.right)) return false;
  }
 }
 usz internal_ports = job.port_count;
 for (usz i = 0; i < internal_ports; i++)
 {
  NetRef wire = net.ports.get_ref(job.ports[i]).wire_id;
  if (!delta_cpu_add_ref(job.wires[..], &job.wire_count, wire)) return false;
 }
 foreach (wire_ref : job.wires[:job.wire_count])
 {
  Wire wire = net.wires.get(wire_ref);
  if (!delta_cpu_add_ref(job.ports[..], &job.port_count, wire.a)
   || !delta_cpu_add_ref(job.ports[..], &job.port_count, wire.b)) return false;
 }
 for (usz i = 0; i < job.port_count; i++)
 {
  job.port_snapshot[i] = net.ports.get(job.ports[i]);
  if (!delta_cpu_add_ref(job.nodes[..], &job.node_count, job.port_snapshot[i].node_id)) return false;
  job.dead_ports[i] = i < internal_ports;
 }
 for (usz i = 0; i < job.wire_count; i++) job.wire_snapshot[i] = net.wires.get(job.wires[i]);
 return true;
}

fn bool delta_cpu_conflict(DeltaCpuJob* a, DeltaCpuJob* b) @private
{
 foreach (x : a.nodes[:a.node_count]) foreach (y : b.nodes[:b.node_count]) if (x == y) return true;
 foreach (x : a.ports[:a.port_count]) foreach (y : b.ports[:b.port_count]) if (x == y) return true;
 foreach (x : a.wires[:a.wire_count]) foreach (y : b.wires[:b.wire_count]) if (x == y) return true;
 return false;
}

fn void delta_cpu_release(Net* net, DeltaCpuJob* job) @private
{
 for (usz i = 0; i < job.claimed_wires; i++) (void)net.wires.release_claim(job.wires[i]);
 for (usz i = 0; i < job.claimed_ports; i++) (void)net.ports.release_claim(job.ports[i]);
 for (usz i = 0; i < job.claimed_nodes; i++) (void)net.nodes.release_claim(job.nodes[i]);
 job.claimed_nodes = job.claimed_ports = job.claimed_wires = 0;
}

fn bool delta_cpu_claim(Net* net, DeltaCpuJob* job) @private
{
 // Nonblocking claims and all-or-release eliminate lock-order deadlock. The
 // coordinator already excluded overlaps; a failure is stale external work.
 foreach (ref : job.nodes[:job.node_count])
 {
  if (!net.nodes.claim(ref)) return false;
  job.node_values[job.claimed_nodes++] = net.nodes.get_ref(ref);
 }
 foreach (ref : job.ports[:job.port_count])
 {
  if (!net.ports.claim(ref)) return false;
  job.port_values[job.claimed_ports++] = net.ports.get_ref(ref);
 }
 foreach (ref : job.wires[:job.wire_count])
 {
  if (!net.wires.claim(ref)) return false;
  job.wire_values[job.claimed_wires++] = net.wires.get_ref(ref);
 }
 for (usz i = 0; i < job.port_count; i++)
 {
  Port* p = job.port_values[i];
  Port* old = &job.port_snapshot[i];
  if (p.node_id != old.node_id || p.wire_id != old.wire_id
   || p.slot.type != old.slot.type || p.polarity != old.polarity) return false;
 }
 for (usz i = 0; i < job.wire_count; i++)
 {
  Wire* w = job.wire_values[i];
  if (w.a != job.wire_snapshot[i].a || w.b != job.wire_snapshot[i].b) return false;
 }
 for (usz i = 0; i < 2; i++)
 {
  Node* n = job.node_values[i];
  Node* old = &job.agents[i];
  if (n.type != old.type || delta_serial_principal(n) != delta_serial_principal(old)) return false;
  if (n.type == FAN && (n.agent.fan.left != old.agent.fan.left
   || n.agent.fan.right != old.agent.fan.right)) return false;
 }
 return true;
}

fn usz delta_cpu_port_index(DeltaCpuJob* job, NetRef ref) @private
{
 for (usz i = 0; i < job.port_count; i++) if (job.ports[i] == ref) return i;
 unreachable("CPU rewrite escaped its port footprint");
}
fn usz delta_cpu_wire_index(DeltaCpuJob* job, NetRef ref) @private
{
 for (usz i = 0; i < job.wire_count; i++) if (job.wires[i] == ref) return i;
 unreachable("CPU rewrite escaped its wire footprint");
}

fn void delta_cpu_splice(DeltaCpuJob* job, NetRef a_ref, NetRef b_ref) @private
{
 Port* a = job.port_values[delta_cpu_port_index(job, a_ref)];
 Port* b = job.port_values[delta_cpu_port_index(job, b_ref)];
 NetRef a_wire = a.wire_id;
 NetRef b_wire = b.wire_id;
 usz ai = delta_cpu_wire_index(job, a_wire);
 usz bi = delta_cpu_wire_index(job, b_wire);
 Wire* aw = job.wire_values[ai];
 Wire* bw = job.wire_values[bi];
 if (ai == bi)
 {
  job.dead_wires[ai] = true;
  a.wire_id = b.wire_id = INVALID_NET_REF;
  return;
 }
 NetRef external_a = aw.a == a_ref ? aw.b : aw.a;
 NetRef external_b = bw.a == b_ref ? bw.b : bw.a;
 if (aw.a == a_ref) aw.a = external_b;
 else aw.b = external_b;
 job.port_values[delta_cpu_port_index(job, external_a)].wire_id = a_wire;
 job.port_values[delta_cpu_port_index(job, external_b)].wire_id = a_wire;
 a.wire_id = b.wire_id = INVALID_NET_REF;
 job.dead_wires[bi] = true;
}

fn void delta_cpu_commit(DeltaCpuJob* job) @private
{
 NetRef principal_wire = job.port_values[delta_cpu_port_index(job, job.principal)].wire_id;
 if (job.agents[0].type == FAN)
 {
  bool parent_first = job.port_values[delta_cpu_port_index(job, job.principal)].polarity == PARENT;
  Fan a = job.agents[parent_first ? 0 : 1].agent.fan;
  Fan b = job.agents[parent_first ? 1 : 0].agent.fan;
  delta_cpu_splice(job, a.left, b.left);
  delta_cpu_splice(job, a.right, b.right);
 }
 job.dead_wires[delta_cpu_wire_index(job, principal_wire)] = true;
 job.committed = true;
}

fn int delta_cpu_worker(void* argument) @private
{
 DeltaCpuWorker* worker = (DeltaCpuWorker*)argument;
 DeltaCpuPool* pool = worker.pool;
 delta_cpu_lock(pool);
 while (true)
 {
  while (!pool.stopping && worker.epoch == pool.epoch) pool.available.wait(&pool.mutex);
  if (pool.stopping) { pool.mutex.unlock(); return 0; }
  worker.epoch = pool.epoch;
  if (worker.index >= pool.count) continue;
  DeltaCpuJob* job = &pool.jobs[worker.index];
  pool.mutex.unlock();
  job.claimed = delta_cpu_claim(pool.net, job);
  delta_cpu_lock(pool);
  pool.ready++;
  pool.completed.signal();
  while (!pool.commit && !pool.stopping) pool.available.wait(&pool.mutex);
  if (pool.stopping) { pool.mutex.unlock(); return 0; }
  pool.mutex.unlock();
  if (job.claimed)
  {
   uint active = pool.active.add(1) + 1;
   uint peak = pool.peak.load();
   while (active > peak && !pool.peak.compare_exchange(&peak, active)) {}
   if (active > 1) pool.overlaps.add(1);
   delta_cpu_commit(job);
   pool.active.sub(1);
   worker.used = true;
  }
  delta_cpu_lock(pool);
  pool.finished++;
  pool.completed.signal();
 }
}

fn void delta_cpu_stop(DeltaCpuPool* pool) @private
{
 delta_cpu_lock(pool);
 pool.stopping = true;
 pool.available.broadcast();
 pool.mutex.unlock();
 for (usz i = 0; i < pool.created; i++) (void)pool.workers[i].thread.join();
 alloc::free(pool.allocator, pool.workers);
 alloc::free(pool.allocator, pool.jobs);
 pool.available.destroy();
 pool.completed.destroy();
 pool.mutex.destroy();
}

fn bool delta_cpu_start(DeltaCpuPool* pool, uint workers, uint capacity, Allocator allocator) @private
{
 *pool = { .allocator = allocator };
 if (catch pool.mutex.init()) return false;
 if (catch pool.available.init()) { pool.mutex.destroy(); return false; }
 if (catch pool.completed.init()) { pool.available.destroy(); pool.mutex.destroy(); return false; }
 DeltaCpuWorker[]? pending_workers = alloc::new_array_try(allocator, DeltaCpuWorker, (sz)workers);
 if (catch pending_workers) { delta_cpu_stop(pool); return false; }
 pool.workers = pending_workers;
 DeltaCpuJob[]? pending_jobs = alloc::new_array_try(allocator, DeltaCpuJob, (sz)capacity);
 if (catch pending_jobs) { delta_cpu_stop(pool); return false; }
 pool.jobs = pending_jobs;
 foreach (index, &worker : pool.workers)
 {
  worker.pool = pool;
  worker.index = (usz)index;
  if (catch worker.thread.create(&delta_cpu_worker, worker, { .stack_size = (sz)DELTA_CPU_STACK_BYTES }))
  { delta_cpu_stop(pool); return false; }
  pool.created++;
 }
 return true;
}

fn int delta_cpu_wave(DeltaCpuPool* pool, DeltaReductionConfig* config,
 DeltaReductionResult* result, usz scratch) @private
{
 ulong remaining = result.steps < config.max_steps ? config.max_steps - result.steps : 0;
 if (pool.count > remaining) pool.count = (usz)remaining;
 if (!pool.count) return 0;
 // All aggregate resource acquisition precedes worker claims/commits. These
 // annihilation rules allocate zero records and zero payload bytes.
 if (!delta_serial_reserve(pool.net, config, result, scratch, 0, 0, 0, 0)) return -1;
 delta_cpu_lock(pool);
 pool.ready = pool.finished = 0;
 pool.commit = false;
 pool.epoch++;
 pool.available.broadcast();
 while (pool.ready < pool.count) pool.completed.wait(&pool.mutex);
 bool valid = true;
 foreach (&job : pool.jobs[:pool.count]) if (!job.claimed) valid = false;
 if (!valid)
 {
  // Quiescent workers own no graph mutation yet. Abort the entire wave.
  foreach (&job : pool.jobs[:pool.count]) job.claimed = false;
 }
 pool.commit = true;
 pool.available.broadcast();
 while (pool.finished < pool.count) pool.completed.wait(&pool.mutex);
 pool.mutex.unlock();
 foreach (&job : pool.jobs[:pool.count])
 {
  delta_cpu_release(pool.net, job);
  if (!job.committed) continue;
  // Retirement/reuse happens only after every observer has joined.
  for (usz i = 0; i < job.wire_count; i++) if (job.dead_wires[i]) pool.net.wires.erase(job.wires[i]);
  for (usz i = 0; i < job.port_count; i++) if (job.dead_ports[i]) pool.net.ports.erase(job.ports[i]);
  pool.net.nodes.erase(job.nodes[0]);
  pool.net.nodes.erase(job.nodes[1]);
  if (job.agents[0].type == FAN) result.counters.beta++;
  else result.counters.eraser_eraser++;
  result.steps++;
  result.cpu.rewrites++;
 }
 if (!valid)
 {
  result.cpu.stale_claims++;
  delta_serial_error(result, DELTA_REDUCTION_INVALID_NET, "CPU wave footprint changed before generation claims");
  return -1;
 }
 result.cpu.batches++;
 pool.frontier_transactions++;
 return 1;
}

// Discover only demanded frontier work. A selected redex cuts traversal; its
// arguments/body are not visited until that redex actually publishes. Practical
// callbacks off the serial path require an explicit non-erroring classifier.
fn int delta_cpu_frontier(DeltaCpuPool* pool, Net* net, NetRef root,
 DeltaSerialWalk* walk, DeltaReductionConfig* config, DeltaReductionResult* result) @private
{
 pool.net = net;
 pool.count = 0;
 // Neither later preparations nor alternating CPU waves can indefinitely
 // postpone the oldest coordinator-only rule or its source-positioned error.
 if (pool.frontier_transactions >= (uint)pool.jobs.len * 4)
 {
  pool.frontier_transactions = 0;
  return 0;
 }
 bool off_order = false;
 NetRef prepare = INVALID_NET_REF;
 DeltaLeafResult preparation;
 NetRef root_port = net.interfaces.get_ref(root).port;
 NetRef target = delta_serial_peer(net, root_port);
 delta_serial_push(net, walk, root_port);
 while (walk.used && pool.count < pool.jobs.len)
 {
  NetRef incoming = walk.pending[--walk.used].port;
  if (walk.ports_seen[(usz)incoming.id]) continue;
  walk.ports_seen[(usz)incoming.id] = 1;
  Port* port = net.ports.get_ref(incoming);
  if (port.node_id == INVALID_NET_REF) continue;
  NetRef reference = port.node_id;
  Node* node = net.nodes.get_ref(reference);
  DeltaCpuJob candidate;
  if (delta_cpu_job(net, reference, &candidate))
  {
   bool conflict = false;
   foreach (&job : pool.jobs[:pool.count]) if (delta_cpu_conflict(&candidate, job)) { conflict = true; break; }
   if (!conflict) pool.jobs[pool.count++] = candidate;
   else result.cpu.footprint_conflicts++;
   off_order = true;
   continue;
  }
  bool practical = is_practical_agent_type(node.type)
   || node.type == REPLICATOR && node.agent.replicator.observable;
  if (practical)
  {
   if (!config.leaf) continue;
   if (off_order && (!config.prepare_leaf || !config.prepare_leaf(net, incoming, config.leaf_context))) continue;
   DeltaLeafResult leaf = config.leaf(net, incoming, false, config.leaf_context);
   if (leaf.status == DELTA_LEAF_ERROR)
   {
    delta_serial_error(result, DELTA_REDUCTION_RULE_ERROR, leaf.diagnostic);
    return -1;
   }
   if (leaf.status == DELTA_LEAF_REWRITE)
   {
    if (leaf.parallel_prepare && prepare == INVALID_NET_REF) { prepare = incoming; preparation = leaf; }
    off_order = true;
    continue;
   }
   if (leaf.status != DELTA_LEAF_BLOCKED) continue;
   NetRef[] demands = leaf.demand_ports;
   if (!demands.len && leaf.demand_port != INVALID_NET_REF) demands = (&leaf.demand_port)[:1];
   // A pending host request owns first-error/effect precedence even when it
   // cannot name another graph dependency. Later siblings are speculative.
   if (!demands.len) off_order = true;
   for (sz i = demands.len; i > 0; i--)
   {
    NetRef dependency = demands[i - 1];
    if (!net.ports.contains_ref(dependency)
     || net.ports.get_ref(dependency).node_id != reference
     || net.ports.get_ref(dependency).polarity != CHILD)
    {
     delta_serial_error(result, DELTA_REDUCTION_RULE_ERROR, "CPU dependency is not an owned demanded CHILD port");
     return -1;
    }
    delta_serial_push(net, walk, dependency);
   }
   continue;
  }
  // Any unhandled core principal interaction is a frontier boundary. Serial
  // merge/decay/replication has precedence and may erase the work behind it.
  NetRef principal = delta_serial_principal(node);
  Port* peer = net.ports.get_ref(delta_serial_peer(net, principal));
  if (peer.slot.type == PRINCIPAL && net.nodes.contains_ref(peer.node_id))
  { off_order = true; continue; }
  if (node.type == FAN)
  {
   Fan* fan = &node.agent.fan;
   Polarity polarity = net.ports.get_ref(fan.principal).polarity;
   if (incoming == fan.principal && polarity == PARENT)
   {
    if (config.normalize_lambda) delta_serial_push(net, walk, fan.left);
    else if (incoming == target) return 0;
   }
   else if (incoming == fan.left && polarity == CHILD)
   {
    // The argument is not demanded before the callable exposes its binder.
    delta_serial_push(net, walk, fan.principal);
   }
  }
  else if (node.type == REPLICATOR)
  {
   Replicator* rep = &node.agent.replicator;
   if (net.ports.get_ref(rep.principal).polarity == CHILD) delta_serial_push(net, walk, rep.principal);
   else for (sz i = rep.auxiliaries.len; i > 0; i--) delta_serial_push(net, walk, rep.auxiliaries[i - 1]);
  }
 }
 if (pool.count > 1) return delta_cpu_wave(pool, config, result, walk.bytes);
 if (prepare != INVALID_NET_REF)
 {
  if (!delta_serial_reserve(net, config, result, walk.bytes, preparation.nodes,
   preparation.ports, preparation.wires, preparation.payload_bytes)) return -1;
  DeltaLeafResult committed = config.leaf(net, prepare, true, config.leaf_context);
  if (committed.status != DELTA_LEAF_REWRITE)
  {
   delta_serial_error(result, DELTA_REDUCTION_RULE_ERROR,
    committed.diagnostic.len ? committed.diagnostic : "CPU coordinator preparation violated its contract");
   return -1;
  }
  result.steps++;
  result.counters.practical++;
  result.cpu.coordinator_preparations++;
  pool.frontier_transactions++;
  return 1;
 }
 return 0;
}

fn DeltaReductionResult delta_reduce_net_cpu(Net* net, NetRef root_interface,
 DeltaReductionConfig config, Allocator allocator = mem)
{
 uint workers = config.workers;
 if (!workers)
 {
  int available = cpu::native_cpu();
  workers = available > 0 ? (uint)available : 1;
  if (workers > DELTA_CPU_MAX_WORKERS) workers = DELTA_CPU_MAX_WORKERS;
 }
 if (workers == 1) return delta_reduce_net(net, root_interface, config, allocator);
 uint capacity = config.cpu_batch_size ? config.cpu_batch_size : workers;
 if (workers > DELTA_CPU_MAX_WORKERS || capacity < 2 || capacity > workers)
  return { .status = DELTA_REDUCTION_RULE_ERROR,
   .diagnostic = "CPU workers must be 2..256 and batch size must be 2..workers" };
 usz bytes = (usz)workers * ((usz)DeltaCpuWorker::size + DELTA_CPU_STACK_BYTES)
  + ((usz)capacity + 1) * (usz)DeltaCpuJob::size + (usz)DeltaCpuPool::size;
 if (bytes > config.max_metadata_bytes)
  return { .status = DELTA_REDUCTION_METADATA_LIMIT,
   .diagnostic = "CPU worker stacks and scheduler records exceed the metadata budget" };
 if (!allocator) return { .status = DELTA_REDUCTION_ALLOCATION_FAILED,
  .diagnostic = "CPU reduction requires an allocator" };
 DeltaCpuPool pool;
 if (!delta_cpu_start(&pool, workers, capacity, allocator))
  return { .status = DELTA_REDUCTION_ALLOCATION_FAILED,
   .diagnostic = "Could not create the requested bounded CPU worker pool" };
 defer delta_cpu_stop(&pool);
 // Retained worker/job allocations are charged on every serial/practical
 // reserve as well as every worker wave, by reducing the available budget.
 config.max_metadata_bytes -= bytes;
 DeltaReductionResult result = delta_reduce_net_internal(net, root_interface, config, allocator, &pool);
 result.cpu.workers_started = workers;
 foreach (worker : pool.workers) if (worker.used) result.cpu.workers_used++;
 result.cpu.peak_inflight = pool.peak.load();
 result.cpu.overlapping_rewrites = pool.overlaps.load();
 return result;
}
