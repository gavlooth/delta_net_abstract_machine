module delta_net_abstract_machine;

import std::thread;
import std::thread::cpu;
import std::atomic::types;
import std::time::clock;
import std::io;

const uint DELTA_CPU_MAX_WORKERS = 256;
const uint DELTA_CPU_DEFAULT_BATCH_SIZE = 64;
const uint DELTA_CPU_MAX_BATCH_SIZE = 256;
// Enough preparation for multiple jobs per worker, with a fixed fairness bound.
const uint DELTA_CPU_FRONTIER_INTERVAL = 64;

const usz DELTA_CPU_STACK_BYTES = 64 * 1024;

enum DeltaCpuAttrPhase : char
{
 DELTA_CPU_ATTR_DRIVER,
 DELTA_CPU_ATTR_FRONTIER,
 DELTA_CPU_ATTR_SERIAL_CORE,
 DELTA_CPU_ATTR_SERIAL_PRACTICAL,
 DELTA_CPU_ATTR_PREPARE_PROBE,
 DELTA_CPU_ATTR_LEAF_PROBE,
 DELTA_CPU_ATTR_RESERVE,
 DELTA_CPU_ATTR_COMMIT,
 DELTA_CPU_ATTR_WAVE_CLAIM,
 DELTA_CPU_ATTR_WAVE_JOIN,
 DELTA_CPU_ATTR_WAVE_RECLAIM,
 DELTA_CPU_ATTR_NONE,
}

struct DeltaCpuAttribution
{
 Clock clock;
 DeltaCpuAttrPhase phase;
 bool running;
 ulong switches;
 long[11] coordinator_ns;
 Atomic{ulong}[DELTA_CPU_MAX_WORKERS] lane_elapsed_ns;
 Atomic{ulong}[DELTA_CPU_MAX_WORKERS] lane_max_stripe_ns;
 Atomic{ulong}[DELTA_CPU_MAX_WORKERS] lane_stripes;
 Atomic{ulong}[DELTA_CPU_MAX_WORKERS] lane_jobs;
}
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

// A wave owns all graph observation until every execution lane is quiescent. Footprints
// include every rewritten agent, every incident wire and both wire endpoints.
// Boundary owner nodes are not mutated: distinct ports of one collector may be
// rewritten independently. Consuming that collector would claim all its ports.
// The coordinator claims and revalidates generation-bearing slots before
// publishing a wave. Its coordinator/helper lanes mutate only those stable
// pointers, without arena bookkeeping. The join barrier precedes claim release
// and slot reuse.
struct DeltaCpuJob @private
{
 NetRef outgoing;
 bool speculative;
 NetRef[2] nodes;
 NetRef[10] ports;
 NetRef[5] wires;
 Node*[2] node_values;
 Port*[10] port_values;
 Wire*[5] wire_values;
 Fan[2] agents;
 AgentType type;
 Port[10] port_snapshot;
 Wire[5] wire_snapshot;
 bool[5] dead_wires;
 usz node_count;
 usz port_count;
 usz wire_count;
 usz internal_ports;
 usz claimed_nodes;
 usz claimed_ports;
 usz claimed_wires;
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
 usz lanes;
 Net* net;
 DeltaCpuAttribution* attribution;
 usz count;
 // Only the coordinator touches count. Inactive workers may acknowledge an
 // older epoch after its active jobs retire; they must see that published
 // wave's size, never the next frontier while the coordinator builds it.
 usz wave_count;
 usz finished;
 usz created;
 uint frontier_transactions;
 bool frontier_yielded;
 ulong epoch;
 bool stopping;
 Atomic{uint} active;
 Atomic{uint} peak;
 Atomic{ulong} overlaps;
}

fn void delta_cpu_attr_add(DeltaCpuAttribution* attribution, DeltaCpuAttrPhase phase, long elapsed)
{
 if (phase <= DELTA_CPU_ATTR_WAVE_RECLAIM) attribution.coordinator_ns[(usz)phase] += elapsed;
}

fn void delta_cpu_attr_start(DeltaCpuPool* pool)
{
 if (!pool || !pool.attribution) return;
 pool.attribution.clock = clock::now();
 pool.attribution.phase = DELTA_CPU_ATTR_DRIVER;
 pool.attribution.running = true;
}

fn void delta_cpu_attr_switch(DeltaCpuPool* pool, DeltaCpuAttrPhase phase)
{
 if (!pool || !pool.attribution || !pool.attribution.running) return;
 long elapsed = (long)pool.attribution.clock.mark();
 delta_cpu_attr_add(pool.attribution, pool.attribution.phase, elapsed);
 pool.attribution.switches++;
 pool.attribution.phase = phase;
}

fn DeltaCpuAttrPhase delta_cpu_attr_enter(DeltaCpuPool* pool, DeltaCpuAttrPhase phase)
{
 DeltaCpuAttrPhase prior = pool && pool.attribution && pool.attribution.running
  ? pool.attribution.phase : DELTA_CPU_ATTR_NONE;
 delta_cpu_attr_switch(pool, phase);
 return prior;
}

fn void delta_cpu_attr_leave(DeltaCpuPool* pool, DeltaCpuAttrPhase prior)
{
 delta_cpu_attr_switch(pool, prior);
}

fn void delta_cpu_attr_stop(DeltaCpuPool* pool)
{
 if (!pool || !pool.attribution || !pool.attribution.running) return;
 delta_cpu_attr_switch(pool, DELTA_CPU_ATTR_NONE);
 pool.attribution.running = false;
}

fn void delta_cpu_attr_lane(DeltaCpuPool* pool, usz lane, usz jobs, long elapsed)
{
 if (!pool || !pool.attribution || lane >= DELTA_CPU_MAX_WORKERS) return;
 ulong duration = elapsed > 0 ? (ulong)elapsed : 0;
 pool.attribution.lane_elapsed_ns[lane].add(duration);
 pool.attribution.lane_stripes[lane].add(1);
 pool.attribution.lane_jobs[lane].add((ulong)jobs);
 ulong peak = pool.attribution.lane_max_stripe_ns[lane].load();
 while (duration > peak && !pool.attribution.lane_max_stripe_ns[lane].compare_exchange(&peak, duration)) {}
}

fn long delta_cpu_attr_total(DeltaCpuAttribution* attribution)
{
 long total = 0;
 for (usz index = 0; index < 11; index++) total += attribution.coordinator_ns[index];
 return total;
}

fn void delta_cpu_attr_emit(DeltaCpuPool* pool)
{
 DeltaCpuAttribution* a = pool.attribution;
 if (!a) return;
 io::eprintfn("CPU_ATTR coordinator_total_ns=%d driver_ns=%d frontier_ns=%d serial_core_ns=%d serial_practical_ns=%d prepare_probe_ns=%d leaf_probe_ns=%d reserve_ns=%d commit_ns=%d wave_claim_ns=%d wave_join_ns=%d wave_reclaim_ns=%d switches=%d lane0_elapsed_ns=%d lane0_max_stripe_ns=%d lane0_stripes=%d lane0_jobs=%d lane1_elapsed_ns=%d lane1_max_stripe_ns=%d lane1_stripes=%d lane1_jobs=%d",
  delta_cpu_attr_total(a),a.coordinator_ns[0],a.coordinator_ns[1],a.coordinator_ns[2],a.coordinator_ns[3],a.coordinator_ns[4],a.coordinator_ns[5],a.coordinator_ns[6],a.coordinator_ns[7],a.coordinator_ns[8],a.coordinator_ns[9],a.coordinator_ns[10],a.switches,
  a.lane_elapsed_ns[0].load(),a.lane_max_stripe_ns[0].load(),a.lane_stripes[0].load(),a.lane_jobs[0].load(),
  a.lane_elapsed_ns[1].load(),a.lane_max_stripe_ns[1].load(),a.lane_stripes[1].load(),a.lane_jobs[1].load());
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

// This is the serial decay rule's identity branch, not erased-branch decay.
// Principal interactions and unpaired merge keep their serial precedence; the
// sole auxiliary must survive decay. Retain values, never the borrowed vector.
fn bool delta_cpu_identity(Net* net, NetRef reference, Node* node) @private
{
 Replicator* rep = &node.agent.replicator;
 if (rep.status != UNPAIRED || rep.observable || rep.auxiliaries.len != 1
  || net.ports.get_ref(rep.auxiliaries[0]).slot.properties.value.delta_level != 0) return false;
 Port* principal_peer = net.ports.get_ref(delta_serial_peer(net, rep.principal));
 if (principal_peer.slot.type == PRINCIPAL && net.nodes.contains_ref(principal_peer.node_id)) return false;
 if (principal_peer.slot.type == AUXILIARY && principal_peer.node_id != reference
  && net.nodes.contains_ref(principal_peer.node_id))
 {
  Node* outer = net.nodes.get_ref(principal_peer.node_id);
  if (outer.type == REPLICATOR && outer.agent.replicator.status == UNPAIRED
   && !outer.agent.replicator.observable) return false;
 }
 Port* auxiliary_peer = net.ports.get_ref(delta_serial_peer(net, rep.auxiliaries[0]));
 return !net.nodes.contains_ref(auxiliary_peer.node_id)
  || net.nodes.get_ref(auxiliary_peer.node_id).type != ERASER;
}

fn bool delta_cpu_job(Net* net, NetRef reference, Node* first,
 DeltaReductionConfig* config, DeltaCpuJob* job) @private
{
 if (first.type != FAN && first.type != ERASER && first.type != REPLICATOR) return false;
 NetRef principal = delta_serial_principal(first);
 Node* second = null;
 NetRef second_ref = INVALID_NET_REF;
 if (first.type == REPLICATOR)
 {
  if (config.normalize_lambda || !delta_cpu_identity(net, reference, first)) return false;
 }
 else
 {
  NetRef peer = delta_serial_peer(net, principal);
  Port* endpoint = net.ports.get_ref(peer);
  if (endpoint.slot.type != PRINCIPAL || !net.nodes.contains_ref(endpoint.node_id)
   || endpoint.node_id == reference) return false;
  second_ref = endpoint.node_id;
  second = net.nodes.get_ref(second_ref);
  if (first.type != second.type) return false;
 }
 // Only the populated prefixes are read. Reusing a candidate must reset its
 // counters/death marks, not clear every reference, pointer and snapshot.
 job.port_count = job.wire_count = 0;
 job.claimed_nodes = job.claimed_ports = job.claimed_wires = 0;
 job.dead_wires = {};
 job.type = first.type;
 job.node_count = first.type == REPLICATOR ? 1 : 2;
 job.nodes[0] = reference;
 if (job.node_count == 2) job.nodes[1] = second_ref;
 if (first.type == FAN)
 {
  job.agents[0] = first.agent.fan;
  job.agents[1] = second.agent.fan;
 }
 else if (first.type == REPLICATOR)
 {
  job.agents[0].principal = principal;
  job.agents[0].left = first.agent.replicator.auxiliaries[0];
 }
 else
 {
  job.agents[0].principal = principal;
  job.agents[1].principal = second.agent.eraser.principal;
 }
 foreach (&agent : job.agents[:job.node_count])
 {
  if (!delta_cpu_add_ref(job.ports[..], &job.port_count, agent.principal)) return false;
  if (job.type == FAN)
  {
   if (!delta_cpu_add_ref(job.ports[..], &job.port_count, agent.left)
    || !delta_cpu_add_ref(job.ports[..], &job.port_count, agent.right)) return false;
  }
  else if (job.type == REPLICATOR
   && !delta_cpu_add_ref(job.ports[..], &job.port_count, agent.left)) return false;
 }
 job.internal_ports = job.port_count;
 for (usz i = 0; i < job.internal_ports; i++)
 {
  job.port_snapshot[i] = net.ports.get(job.ports[i]);
  if (!delta_cpu_add_ref(job.wires[..], &job.wire_count, job.port_snapshot[i].wire_id)) return false;
 }
 for (usz i = 0; i < job.wire_count; i++)
 {
  Wire* wire = &job.wire_snapshot[i];
  *wire = net.wires.get(job.wires[i]);
  if (!delta_cpu_add_ref(job.ports[..], &job.port_count, wire.a)
   || !delta_cpu_add_ref(job.ports[..], &job.port_count, wire.b)) return false;
 }
 for (usz i = job.internal_ports; i < job.port_count; i++)
 {
  job.port_snapshot[i] = net.ports.get(job.ports[i]);
 }
 return true;
}

fn bool delta_cpu_conflict(DeltaCpuJob* a, DeltaCpuJob* b) @private
{
 // Each active agent contributes every incident wire and both endpoints.
 // Shared ports (including an agent another job consumes) therefore imply a
 // shared incident wire. Boundary owner records are neither read nor written
 // during commit, so distinct boundary ports alone are not a conflict.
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
 // Admission runs at coordinator quiescence under the arena leases. Claims
 // are generation-bearing slot states, not thread-owned locks: publishing
 // their stable pointers transfers exclusive mutation to the worker wave.
 // A failed claim leaves the whole wave uncommitted; the caller releases
 // every acquired prefix, including this partially claimed job.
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
 for (usz i = 0; i < job.node_count; i++)
 {
  Node* n = job.node_values[i];
  Fan* old = &job.agents[i];
  if (n.type != job.type || delta_serial_principal(n) != old.principal) return false;
  if (n.type == FAN && (n.agent.fan.left != old.left
   || n.agent.fan.right != old.right)) return false;
  if (n.type == REPLICATOR && (!delta_cpu_identity(net, job.nodes[i], n)
   || n.agent.replicator.auxiliaries[0] != old.left)) return false;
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
 if (aw.a == a_ref) { aw.a = external_b; }
 else { aw.b = external_b; }
 job.port_values[delta_cpu_port_index(job, external_a)].wire_id = a_wire;
 job.port_values[delta_cpu_port_index(job, external_b)].wire_id = a_wire;
 a.wire_id = b.wire_id = INVALID_NET_REF;
 job.dead_wires[bi] = true;
}

fn void delta_cpu_commit(DeltaCpuJob* job) @private
{
 if (job.type == REPLICATOR)
 {
  delta_cpu_splice(job, job.agents[0].principal, job.agents[0].left);
  return;
 }
 NetRef principal_wire = job.port_values[0].wire_id;
 if (job.type == FAN)
 {
  bool parent_first = job.port_values[0].polarity == PARENT;
  Fan a = job.agents[parent_first ? 0 : 1];
  Fan b = job.agents[parent_first ? 1 : 0];
  delta_cpu_splice(job, a.left, b.left);
  delta_cpu_splice(job, a.right, b.right);
 }
 job.dead_wires[delta_cpu_wire_index(job, principal_wire)] = true;
}

// Every lane, including the coordinator, uses the same commit and atomic
// participation accounting. The published wave prefix stays immutable until
// every helper has joined.
fn void delta_cpu_stripe(DeltaCpuPool* pool, usz lane, usz count) @private
{
 Clock lane_clock = clock::now();
 usz lane_jobs = 0;
 for (usz index = lane; index < count; index += pool.lanes)
 {
  lane_jobs++;
  uint active = pool.active.add(1) + 1;
  uint peak = pool.peak.load();
  while (active > peak && !pool.peak.compare_exchange(&peak, active)) {}
  if (active > 1) pool.overlaps.add(1);
  delta_cpu_commit(&pool.jobs[index]);
  pool.active.sub(1);
 }
 delta_cpu_attr_lane(pool, lane, lane_jobs, (long)lane_clock.mark());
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
  if (worker.index >= pool.wave_count) continue;
  usz count = pool.wave_count;
  pool.mutex.unlock();
  // Helper lanes begin at one; lane zero is executed by the coordinator.
  // Stripes cover the immutable published prefix exactly once.
  delta_cpu_stripe(pool, worker.index, count);
  worker.used = true;
  delta_cpu_lock(pool);
  usz participants = count > 1 ? count - 1 : 0;
  if (participants > pool.workers.len) participants = pool.workers.len;
  if (++pool.finished == participants) pool.completed.signal();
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

fn bool delta_cpu_start(DeltaCpuPool* pool, uint lanes, uint capacity, Allocator allocator) @private
{
 *pool = { .allocator = allocator, .lanes = lanes };
 if (catch pool.mutex.init()) return false;
 if (catch pool.available.init()) { pool.mutex.destroy(); return false; }
 if (catch pool.completed.init()) { pool.available.destroy(); pool.mutex.destroy(); return false; }
 usz helpers = (usz)lanes - 1;
 if (helpers)
 {
  DeltaCpuWorker[]? pending_workers =
   alloc::new_array_try(allocator, DeltaCpuWorker, (sz)helpers);
  if (catch pending_workers) { delta_cpu_stop(pool); return false; }
  pool.workers = pending_workers;
 }
 DeltaCpuJob[]? pending_jobs = alloc::new_array_try(allocator, DeltaCpuJob, (sz)capacity);
 if (catch pending_jobs) { delta_cpu_stop(pool); return false; }
 pool.jobs = pending_jobs;
 foreach (index, &worker : pool.workers)
 {
  worker.pool = pool;
  worker.index = (usz)index + 1;
  if (catch worker.thread.create(&delta_cpu_worker, worker, { .stack_size = (sz)DELTA_CPU_STACK_BYTES }))
  { delta_cpu_stop(pool); return false; }
  pool.created++;
 }
 return true;
}

fn int delta_cpu_wave(DeltaCpuPool* pool, DeltaReductionConfig* config,
 DeltaReductionResult* result, usz scratch) @private
{
 DeltaCpuAttrPhase attribution_prior = delta_cpu_attr_enter(pool, DELTA_CPU_ATTR_WAVE_CLAIM);
 defer delta_cpu_attr_leave(pool, attribution_prior);
 ulong remaining = result.steps < config.max_steps ? config.max_steps - result.steps : 0;
 if (pool.count > remaining) pool.count = (usz)remaining;
 if (!pool.count) return 0;
 // All aggregate resource acquisition precedes worker claims/commits. These
 // annihilation and unary identity rules allocate zero records and payload.
 if (!delta_serial_reserve(pool.net, config, result, scratch, 0, 0, 0, 0)) return -1;
 // Admission is one coordinator transaction, not contended per-worker arena
 // lookups followed by a second wake barrier. Raw callbacks normally run
 // without leases, so acquire them here too before taking any claims.
 bool coordinator = pool.net.nodes.has_coordinator();
 if (!coordinator) delta_serial_coordinator_begin(pool.net);
 bool valid = true;
 foreach (&job : pool.jobs[:pool.count])
 {
  if (!delta_cpu_claim(pool.net, job)) { valid = false; break; }
 }
 if (!valid)
 {
  foreach (&job : pool.jobs[:pool.count]) delta_cpu_release(pool.net, job);
  if (!coordinator) delta_serial_coordinator_end(pool.net);
  result.cpu.stale_claims++;
  delta_serial_error(result, DELTA_REDUCTION_INVALID_NET, "CPU wave footprint changed before generation claims");
  return -1;
 }
 // Publish admitted jobs before waking helpers. Until every participating lane
 // joins, lanes access and commit only their admitted raw footprints: no arena
 // lookup/bookkeeping, allocation, or callbacks.
 delta_cpu_attr_switch(pool, DELTA_CPU_ATTR_WAVE_JOIN);
 delta_serial_coordinator_end(pool.net);
 delta_cpu_lock(pool);
 pool.wave_count = pool.count;
 usz wave_count = pool.wave_count;
 usz participants = wave_count > 1 ? wave_count - 1 : 0;
 if (participants > pool.workers.len) participants = pool.workers.len;
 pool.finished = 0;
 pool.epoch++;
 if (participants) pool.available.broadcast();
 pool.mutex.unlock();
 delta_cpu_stripe(pool, 0, wave_count);
 delta_cpu_lock(pool);
 while (pool.finished < participants) pool.completed.wait(&pool.mutex);
 pool.mutex.unlock();
 delta_cpu_attr_switch(pool, DELTA_CPU_ATTR_WAVE_RECLAIM);
 // The join barrier has retired every lane's graph observation.
 delta_serial_coordinator_begin(pool.net);
 foreach (&job : pool.jobs[:pool.count])
 {
  delta_cpu_release(pool.net, job);
  // Retirement/reuse happens only after every observer has joined.
  for (usz i = 0; i < job.wire_count; i++) if (job.dead_wires[i]) pool.net.wires.erase(job.wires[i]);
  for (usz i = 0; i < job.internal_ports; i++) pool.net.ports.erase(job.ports[i]);
  foreach (reference : job.nodes[:job.node_count])
   (void)destroy_node_record(pool.net, reference);
  if (job.type == FAN) { result.counters.beta++; }
  else if (job.type == REPLICATOR) { result.counters.unpaired_decay++; }
  else { result.counters.eraser_eraser++; }
  result.steps++;
  result.cpu.rewrites++;
 }
 if (!coordinator) delta_serial_coordinator_end(pool.net);
 result.cpu.batches++;
 pool.frontier_transactions++;
 return 1;
}

// A mutation invalidates every footprint, even when its active nodes survived:
// a preparation can rewire a boundary port without replacing either agent.
// Rebuild and compact only at the next candidate/claim boundary. No claims or
// worker pointers exist yet, and source generations prevent cursor ABA reuse.
fn void delta_cpu_refresh(DeltaCpuPool* pool, DeltaReductionConfig* config,
 DeltaReductionResult* result) @private
{
 usz kept = 0;
 for (usz i = 0; i < pool.count; i++)
 {
  NetRef outgoing = pool.jobs[i].outgoing;
  NetRef reference = pool.jobs[i].nodes[0];
  bool speculative = pool.jobs[i].speculative;
  if (!pool.net.ports.contains_ref(outgoing)
   || !pool.net.nodes.contains_ref(reference)) continue;
  NetRef incoming = delta_serial_peer(pool.net, outgoing);
  if (pool.net.ports.get_ref(incoming).node_id != reference) continue;
  DeltaCpuJob* candidate = &pool.jobs[kept];
  if (!delta_cpu_job(pool.net, reference, pool.net.nodes.get_ref(reference), config, candidate)) continue;
  bool conflict = false;
  foreach (&job : pool.jobs[:kept])
   if (delta_cpu_conflict(candidate, job)) { conflict = true; break; }
  if (conflict) { result.cpu.footprint_conflicts++; continue; }
  candidate.outgoing = outgoing;
  candidate.speculative = speculative;
  kept++;
 }
 pool.count = kept;
}

fn bool delta_cpu_push(Net* net, DeltaSerialWalk* walk, NetRef outgoing) @private
{
 if (walk.used == walk.pending.len) return false;
 delta_serial_push(net, walk, outgoing);
 return true;
}

// Match the outer loop's quiescent callback boundary after each coordinator
// commit, without discarding independent siblings. Growth happens only in the
// outer loop, where no cursor is live and its sizeof-based scratch budget can
// replace rather than duplicate the retained allocations.
fn int delta_cpu_prepared(DeltaCpuPool* pool, Net* net, NetRef root,
 DeltaSerialWalk* walk, DeltaReductionConfig* config, DeltaReductionResult* result) @private
{
 pool.frontier_transactions++;
 if (!delta_serial_trusted(config)
  && !delta_serial_checkpoint(net, root, config, result, walk.bytes)) return -1;
 if (config.cancelled)
 {
  bool coordinator = net.nodes.has_coordinator();
  if (coordinator) delta_serial_coordinator_end(net);
  bool cancelled = config.cancelled(config.cancellation_context);
  if (coordinator) delta_serial_coordinator_begin(net);
  if (cancelled)
  {
   delta_serial_error(result, DELTA_REDUCTION_CANCELLED, "Delta reduction cancelled at graph quiescence");
   return -1;
  }
 }
 if (net.ports.next_id >= (SlotId)walk.ports_seen.len
  || net.nodes.next_id > (SlotId)walk.nodes_seen.len
  || pool.frontier_transactions >= DELTA_CPU_FRONTIER_INTERVAL
  || pool.frontier_transactions >= (uint)pool.jobs.len * 4)
 {
  // A bounded restart must not throw away already-discovered independent
  // work. Revalidate its post-preparation boundaries and publish before the
  // serial fairness turn or traversal-metadata growth discards these cursors.
  delta_cpu_refresh(pool, config, result);
  if (pool.count > 1 || pool.count && pool.jobs[0].speculative)
  {
   if (delta_cpu_wave(pool, config, result, walk.bytes) < 0) return -1;
  }
  return 1;
 }
 walk.invalidate();
 return 0;
}

// Discover only demanded frontier work. A selected redex cuts traversal; its
// arguments/body are not visited until that redex actually publishes. Practical
// callbacks off the serial path require an explicit non-erroring classifier.
fn int delta_cpu_frontier(DeltaCpuPool* pool, Net* net, NetRef root,
 DeltaSerialWalk* walk, DeltaReductionConfig* config, DeltaReductionResult* result) @private
{
 DeltaCpuAttrPhase attribution_prior = delta_cpu_attr_enter(pool, DELTA_CPU_ATTR_FRONTIER);
 defer delta_cpu_attr_leave(pool, attribution_prior);
 pool.net = net;
 pool.count = 0;
 pool.frontier_yielded = false;
 // Neither later preparations nor alternating CPU waves can indefinitely
 // postpone the oldest coordinator-only rule or its source-positioned error.
 // Enlarging a batch must not enlarge the coordinator fairness interval.
 if (pool.frontier_transactions >= DELTA_CPU_FRONTIER_INTERVAL
  || pool.frontier_transactions >= (uint)pool.jobs.len * 4)
 {
  pool.frontier_transactions = 0;
  pool.frontier_yielded = true;
  return 0;
 }
 bool off_order = false;
 bool changed = false;
 bool dirty = false;
 NetRef root_port = net.interfaces.get_ref(root).port;
 NetRef target = delta_serial_peer(net, root_port);
 delta_serial_push(net, walk, root_port);
 while (walk.used && pool.count < pool.jobs.len)
 {
  DeltaSerialVisit visit = walk.pending[--walk.used];
  // The target cached by push may have been destroyed or rewired. An absent
  // source generation drops only that retired dependency, never its siblings.
  if (!net.ports.contains_ref(visit.outgoing)) continue;
  NetRef incoming = delta_serial_peer(net, visit.outgoing);
  if (walk.ports_seen[(usz)incoming.id] == walk.epoch) continue;
  walk.ports_seen[(usz)incoming.id] = walk.epoch;
  Port* port = net.ports.get_ref(incoming);
  if (port.node_id == INVALID_NET_REF) continue;
  NetRef reference = port.node_id;
  Node* node = net.nodes.get_ref(reference);
  if (dirty && (node.type == FAN || node.type == ERASER || node.type == REPLICATOR))
  {
   delta_cpu_refresh(pool, config, result);
   dirty = false;
  }
  DeltaCpuJob* candidate = &pool.jobs[pool.count];
  if (delta_cpu_job(net, reference, node, config, candidate))
  {
   bool conflict = false;
   foreach (&job : pool.jobs[:pool.count]) if (delta_cpu_conflict(candidate, job)) { conflict = true; break; }
   if (!conflict)
   {
    candidate.outgoing = visit.outgoing;
    candidate.speculative = off_order;
    pool.count++;
   }
   else { result.cpu.footprint_conflicts++; }
   off_order = true;
   continue;
  }
  bool practical = is_practical_agent_type(node.type)
   || node.type == REPLICATOR && node.agent.replicator.observable;
  // Administrative core rules run only at coordinator quiescence. Completed
  // preparations retain siblings, not pointers or pre-mutation footprints.
  if (!config.normalize_lambda && off_order && !practical)
  {
   DeltaReductionResult administrative = { .allocator = result.allocator,
    .steps = result.steps, .counters = result.counters };
   int rewritten = delta_serial_merge(net, reference, config, &administrative, walk.bytes);
   if (!rewritten) { rewritten = delta_serial_pair(net, reference, config, &administrative, walk.bytes); }
   if (rewritten > 0)
   {
    result.steps = administrative.steps;
    result.counters = administrative.counters;
    changed = dirty = true;
    int boundary = delta_cpu_prepared(pool, net, root, walk, config, result);
    if (boundary) { administrative.deinit(); return boundary; }
    target = delta_serial_peer(net, root_port);
    administrative.deinit();
    continue;
   }
   administrative.deinit();
   if (rewritten < 0) { return changed ? 1 : 0; }
  }
  if (practical)
  {
   if (!config.leaf) continue;
   if (off_order)
   {
    if (!config.prepare_leaf) continue;
    bool release_coordinator = net.nodes.has_coordinator()
     && (!config.trusted_prepare || config.trusted_prepare != config.prepare_leaf);
    if (release_coordinator) delta_serial_coordinator_end(net);
    delta_cpu_attr_switch(pool, DELTA_CPU_ATTR_PREPARE_PROBE);
    bool prepared = config.prepare_leaf(net, incoming, config.leaf_context);
    delta_cpu_attr_switch(pool, DELTA_CPU_ATTR_FRONTIER);
    if (release_coordinator) delta_serial_coordinator_begin(net);
    if (!delta_serial_trusted(config)
     && !delta_serial_checkpoint(net, root, config, result, walk.bytes)) return -1;
    if (!prepared) continue;
   }
   delta_cpu_attr_switch(pool, DELTA_CPU_ATTR_LEAF_PROBE);
   DeltaLeafResult leaf = config.leaf(net, incoming, false, config.leaf_context);
   delta_cpu_attr_switch(pool, DELTA_CPU_ATTR_FRONTIER);
   if (!delta_serial_trusted(config)
    && !delta_serial_checkpoint(net, root, config, result, walk.bytes)) return -1;
   if (leaf.status == DELTA_LEAF_ERROR)
   {
    delta_serial_error(result, DELTA_REDUCTION_RULE_ERROR, leaf.diagnostic);
    return -1;
   }
   if (leaf.status == DELTA_LEAF_REWRITE)
   {
    if (leaf.parallel_prepare)
    {
     // Commit this exact admitted occurrence before any further probe can
     // replace borrowed preparation state or a published host-request identity.
     delta_cpu_attr_switch(pool, DELTA_CPU_ATTR_RESERVE);
     if (!delta_serial_reserve(net, config, result, walk.bytes, leaf.nodes,
      leaf.ports, leaf.wires, leaf.payload_bytes)) return -1;
     delta_cpu_attr_switch(pool, DELTA_CPU_ATTR_COMMIT);
     DeltaLeafResult committed = config.leaf(net, incoming, true, config.leaf_context);
     delta_cpu_attr_switch(pool, DELTA_CPU_ATTR_FRONTIER);
     if (committed.status != DELTA_LEAF_REWRITE)
     {
      delta_serial_error(result, DELTA_REDUCTION_RULE_ERROR,
       committed.diagnostic.len ? committed.diagnostic : "CPU coordinator preparation violated its contract");
      return -1;
     }
     result.steps++;
     result.counters.practical++;
     result.cpu.coordinator_preparations++;
     changed = dirty = true;
     int boundary = delta_cpu_prepared(pool, net, root, walk, config, result);
     if (boundary) return boundary;
     target = delta_serial_peer(net, root_port);
    }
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
    if (!delta_cpu_push(net, walk, dependency)) return changed ? 1 : 0;
   }
   continue;
  }
  // Any unhandled core principal interaction is a frontier boundary. Serial
  // merge/decay/replication has precedence and may erase the work behind it.
  NetRef principal = delta_serial_principal(node);
  Port* peer = net.ports.get_ref(delta_serial_peer(net, principal));
  if (peer.slot.type == PRINCIPAL && net.nodes.contains_ref(peer.node_id))
  {
   // Inspect a mixed redex from its practical endpoint. In particular a
   // demanded immutable scope may still be shared by a core Replicator.
   if (is_practical_agent_type(net.nodes.get_ref(peer.node_id).type))
   {
    if (!delta_cpu_push(net, walk, principal)) return changed ? 1 : 0;
    continue;
   }
   off_order = true;
   continue;
  }
  if (node.type == FAN)
  {
   Fan* fan = &node.agent.fan;
   Polarity polarity = net.ports.get_ref(fan.principal).polarity;
   if (incoming == fan.principal && polarity == PARENT)
   {
    if (config.normalize_lambda)
    {
     if (!delta_cpu_push(net, walk, fan.left)) return changed ? 1 : 0;
    }
    else if (incoming == target) { return changed ? 1 : 0; }
   }
   else if (incoming == fan.left && polarity == CHILD)
   {
    // The argument is not demanded before the callable exposes its binder.
    if (!delta_cpu_push(net, walk, fan.principal)) return changed ? 1 : 0;
   }
  }
  else if (node.type == REPLICATOR)
  {
   Replicator* rep = &node.agent.replicator;
   if (net.ports.get_ref(rep.principal).polarity == CHILD)
   {
    if (!delta_cpu_push(net, walk, rep.principal)) return changed ? 1 : 0;
   }
   else
   {
    for (sz i = rep.auxiliaries.len; i > 0; i--)
    {
     if (!delta_cpu_push(net, walk, rep.auxiliaries[i - 1])) return changed ? 1 : 0;
    }
   }
  }
 }
 if (dirty) delta_cpu_refresh(pool, config, result);
 if (pool.count > 1 || pool.count && pool.jobs[0].speculative)
 {
  int wave = delta_cpu_wave(pool, config, result, walk.bytes);
  if (wave) return wave;
 }
 return changed ? 1 : 0;
}

fn DeltaReductionResult delta_reduce_net_cpu(Net* net, NetRef root_interface,
 DeltaReductionConfig config, Allocator allocator = mem)
{
 // Requested workers are total execution lanes: coordinator lane zero plus
 // one persistent helper for each remaining lane.
 uint workers = config.workers;
 if (!workers)
 {
  int available = cpu::native_cpu();
  workers = available > 0 ? (uint)available : 1;
  if (workers > DELTA_CPU_MAX_WORKERS) workers = DELTA_CPU_MAX_WORKERS;
 }
 uint capacity = config.cpu_batch_size ? config.cpu_batch_size : DELTA_CPU_DEFAULT_BATCH_SIZE;
 if (workers > DELTA_CPU_MAX_WORKERS || capacity < 2 || capacity > DELTA_CPU_MAX_BATCH_SIZE)
 { return { .status = DELTA_REDUCTION_RULE_ERROR,
   .diagnostic = "CPU workers must be 1..256 and batch size must be 2..256" }; }
 usz helpers = (usz)workers - 1;
 usz bytes = helpers * ((usz)DeltaCpuWorker::size + DELTA_CPU_STACK_BYTES)
  + (usz)capacity * (usz)DeltaCpuJob::size + 280;
 if (bytes > config.max_metadata_bytes)
 { return { .status = DELTA_REDUCTION_METADATA_LIMIT,
   .diagnostic = "CPU worker stacks and scheduler records exceed the metadata budget" }; }
 if (!allocator) return { .status = DELTA_REDUCTION_ALLOCATION_FAILED,
  .diagnostic = "CPU reduction requires an allocator" };
 DeltaCpuPool pool;
 DeltaCpuAttribution attribution = {};
 if (!delta_cpu_start(&pool, workers, capacity, allocator))
 { return { .status = DELTA_REDUCTION_ALLOCATION_FAILED,
   .diagnostic = "Could not create the requested bounded CPU worker pool" }; }
 defer delta_cpu_stop(&pool);
 pool.attribution = &attribution;
 // Retained worker/job allocations are charged on every serial/practical
 // reserve as well as every worker wave, by reducing the available budget.
 config.max_metadata_bytes -= bytes;
 DeltaReductionResult result = delta_reduce_net_internal(net, root_interface, config, allocator, &pool);
 result.cpu.workers_started = (uint)pool.created;
 // The coordinator participates in every nonempty wave; helper flags are read
 // only after their joined epochs, never from a live worker execution.
 if (result.cpu.rewrites) result.cpu.workers_used++;
 foreach (&worker : pool.workers) if (worker.used) result.cpu.workers_used++;
 result.cpu.peak_inflight = pool.peak.load();
 result.cpu.overlapping_rewrites = pool.overlaps.load();
 delta_cpu_attr_emit(&pool);
 return result;
}

fn void delta_cpu_attr_calibrate(usz samples, long* switch_elapsed, long* lane_elapsed)
{
 DeltaCpuPool pool = {};
 DeltaCpuAttribution attribution = {};
 pool.attribution = &attribution;
 Clock switch_wall = clock::now();
 delta_cpu_attr_start(&pool);
 for (usz index = 0; index < samples; index++)
 {
  delta_cpu_attr_switch(&pool, index % 2 ? DELTA_CPU_ATTR_FRONTIER : DELTA_CPU_ATTR_DRIVER);
 }
 delta_cpu_attr_stop(&pool);
 *switch_elapsed = (long)switch_wall.mark();
 attribution = {};
 pool.attribution = &attribution;
 Clock lane_wall = clock::now();
 for (usz index = 0; index < samples; index++)
 {
  Clock bracket = clock::now();
  delta_cpu_attr_lane(&pool, 0, 0, (long)bracket.mark());
 }
 *lane_elapsed = (long)lane_wall.mark();
}
