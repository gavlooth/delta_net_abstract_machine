module delta_net_abstract_machine;

import delta_net_abstract_machine::mitos;
import std::thread;
import std::io;

const uint DELTA_HOST_ABI_MAJOR = 3;
const uint DELTA_HOST_ABI_MINOR = 0;
const usz DELTA_HOST_MAX_WORKERS = 16;
const usz DELTA_HOST_MAX_BINDINGS = 4096;
const usz DELTA_HOST_MAX_ARGUMENTS = 64;
const usz DELTA_HOST_MAX_BYTES = 16 * 1024 * 1024;
const usz DELTA_HOST_MAX_VALUE_BYTES = 1024 * 1024;
const usz DELTA_HOST_MAX_RESOURCES = 256;

enum DeltaHostDisposition : char { DELTA_HOST_READY, DELTA_HOST_SUSPEND, DELTA_HOST_FAIL }
enum DeltaHostValueKind : char { HOST_I64, HOST_BOOL, HOST_UNIT, HOST_TYPE, HOST_STRING, HOST_BUFFER, HOST_RESOURCE }
enum DeltaHostObservation : char { HOST_ORDERED, HOST_PURE, HOST_UNORDERED }
enum DeltaHostAffinity : char { HOST_ANY_WORKER, HOST_DEDICATED_WORKER, HOST_COORDINATOR }
enum DeltaHostLifetime : char { HOST_BORROWED_CALL, HOST_RETAINED_COMPLETION }
enum DeltaHostCallbacks : char { HOST_NO_CALLBACKS, HOST_COMPLETION_CALLBACK }

// Zero-initialized contracts are ordered, nonreentrant, borrowed, no callbacks.
// Purity is an adapter trust assertion, never inferred from an operation name.
// A conflict_domain names library/global state, not a pointer or resource handle.
// Dedicated affinity is a stable worker index for this service's entire lifetime.
// Coordinator affinity is rejected for blocking calls. Reentry into graph drive,
// registration, shutdown or resource APIs from native callbacks is forbidden;
// the only cross-thread callback entry points are complete and acknowledge_cancel.
struct DeltaHostContract
{
 DeltaHostObservation observation;
 bool reentrant;
 ulong conflict_domain;
 DeltaHostAffinity affinity;
 uint worker;
 bool blocking;
 DeltaHostCallbacks callbacks;
 DeltaHostLifetime lifetime;
}
struct DeltaHostResourceToken { ulong high; ulong low; ulong generation; usz slot; }
struct DeltaHostValue
{
 DeltaHostValueKind kind;
 mitos::TypeId type_id;
 long integer;
 bool boolean;
 mitos::TypeId represented_type;
 // Strings are bytes; buffers are immutable packed native-endian I64/Bool/Unit
 // arrays, each element occupies eight bytes, stride=8, alignment=8.
 char[] bytes;
 mitos::TypeId element_type;
 usz count;
 usz stride;
 usz alignment;
 DeltaHostResourceToken resource;
}
struct DeltaHostCall
{
 uint abi_major;
 uint abi_minor;
 DeltaNetRequestToken token;
 mitos::EffectId effect;
 mitos::OperationId operation;
 ulong source_order;
 ulong effect_epoch;
 DeltaHostValue[] arguments;
 DeltaHostValue result;
 String diagnostic;
 DeltaHostService* service;
}
alias DeltaHostHandler = fn DeltaHostDisposition(DeltaHostCall* call, void* context);
alias DeltaHostRetain = fn bool(void* context);
alias DeltaHostRelease = fn void(void* context);
struct DeltaHostBinding
{
 bool occupied;
 usz dense_handle;
 mitos::SymbolKey key;
 mitos::EffectId effect;
 mitos::OperationId operation;
 usz arity;
 DeltaHostHandler handler;
 DeltaHostContract contract;
 void* context;
 DeltaHostRelease release;
}
enum DeltaHostJobState : char { HOST_JOB_FREE, HOST_JOB_QUEUED, HOST_JOB_RUNNING, HOST_JOB_RETAINED, HOST_JOB_COMPLETE }
struct DeltaHostJob
{
 DeltaHostJobState state;
 DeltaNetExternalRequest request;
 DeltaHostBinding* binding;
 DeltaHostCall call;
 DeltaHostValue[DELTA_HOST_MAX_ARGUMENTS] arguments;
 bool cancelled;
 bool completion_recorded;
 bool failed;
 usz bytes;
}
struct DeltaHostWorker { DeltaHostService* service; Thread thread; usz index; }
struct DeltaHostResource
{
 DeltaHostResourceToken token;
 mitos::TypeId type_id;
 void* context;
 DeltaHostRelease release;
 usz leases;
 bool active;
}
struct DeltaHostCounters
{
 ulong submitted;
 ulong started;
 ulong completed;
 ulong retired;
 ulong cancelled;
 ulong rejected_completions;
 ulong overlapping_calls;
 usz inflight;
 usz peak_inflight;
 usz retained;
 usz owned_bytes;
 usz peak_owned_bytes;
}
// Address-stable and execution-owned, not a copyable runtime manager. Registration
// and graph-facing APIs are coordinator-only, before first drive. Bindings retain
// their library/context once at enrollment and release after all calls retire.
struct DeltaHostService
{
 DeltaNetRuntime* runtime;
 ulong program_identity;
 ulong effect_epoch;
 ulong identity_high;
 ulong identity_low;
 Mutex mutex;
 ConditionVariable available;
 ConditionVariable completed;
 DeltaHostBinding[] bindings;
 DeltaHostJob[] jobs;
 DeltaHostWorker[] workers;
 DeltaHostResource[DELTA_HOST_MAX_RESOURCES] resources;
 usz created;
 DeltaHostCounters counters;
 bool initialized;
 bool started;
 bool stopping;
}

fn bool delta_host_dense_operation(mitos::DeltaProgram* program, usz dense,
 mitos::DeltaOperationDescriptor** result)
{
 if (!program || !program.runtime_identity || dense >= program.effects.operations.len) { return false; }
 mitos::DeltaOperationDescriptor* op = &program.effects.operations[dense];
 if (op.id != (mitos::OperationId)(dense + 1) || !op.effect || !op.name.len
  || op.parameter_patterns.len != op.parameter_types.len
  || !mitos::symbol_key_is_canonical(&op.key)
  || op.key.kind != mitos::SymbolKind.SYMBOL_EFFECT_OPERATION
  || op.key.name != op.name || op.key.arity != op.parameter_types.len) { return false; }
 foreach (&effect : program.effects.effects)
 {
  if (effect.id != op.effect) { continue; }
  if (!mitos::symbol_key_is_canonical(&effect.key)
   || effect.key.kind != mitos::SymbolKind.SYMBOL_EFFECT
   || !mitos::source_linkage_matches(effect.name, &effect.key)
   || effect.key.arity != effect.parameters.len
   || !mitos::source_module_is_known(&effect.key.owner, &program.module_key, program.source_modules)
   || !mitos::module_key_equal(&op.key.owner, &effect.key.owner)) { return false; }
  foreach (id : effect.operations) { if (id == op.id) { *result = op; return true; } }
 }
 return false;
}

fn DeltaHostBinding* delta_host_binding(DeltaHostService* service, usz dense)
{
 if (!service || !service.initialized || service.program_identity != service.runtime.program.runtime_identity
  || service.effect_epoch != service.runtime.program.effects.epoch) { return null; }
 foreach (&binding : service.bindings)
 {
  if (!binding.occupied || binding.dense_handle != dense) { continue; }
  mitos::DeltaOperationDescriptor* op;
  if (!delta_host_dense_operation(service.runtime.program, dense, &op)
   || op.id != binding.operation || op.effect != binding.effect || op.parameter_types.len != binding.arity
   || !mitos::symbol_key_equal(&op.key, &binding.key)) { return null; }
  return binding;
 }
 return null;
}

fn bool DeltaHostService.register_handler(&self, usz dense, DeltaHostHandler handler,
 DeltaHostContract contract = {}, void* context = null,
 DeltaHostRetain retain = null, DeltaHostRelease release = null,
 uint abi_major = DELTA_HOST_ABI_MAJOR, uint abi_minor = DELTA_HOST_ABI_MINOR)
{
 if (!self.initialized || self.started || self.stopping || !handler
  || abi_major != DELTA_HOST_ABI_MAJOR || abi_minor != DELTA_HOST_ABI_MINOR
  || (!!retain != !!release)
  || contract.affinity == HOST_DEDICATED_WORKER && contract.worker >= self.workers.len
  || contract.affinity == HOST_COORDINATOR && contract.blocking
  || contract.callbacks == HOST_COMPLETION_CALLBACK && contract.lifetime != HOST_RETAINED_COMPLETION
  || contract.observation == HOST_PURE && contract.callbacks != HOST_NO_CALLBACKS) { return false; }
 mitos::DeltaOperationDescriptor* op;
 if (!delta_host_dense_operation(self.runtime.program, dense, &op)
  || op.host_kind != mitos::DeltaEffectHostKind.DELTA_EFFECT_EXTERNAL
  || op.parameter_types.len > DELTA_HOST_MAX_ARGUMENTS
  || op.ordered && contract.observation != HOST_ORDERED) { return false; }
 DeltaHostBinding* destination = delta_host_binding(self, dense);
 if (!destination) { foreach (&entry : self.bindings) { if (!entry.occupied) { destination = entry; break; } } }
 if (!destination || retain && !retain(context)) { return false; }
 if (destination.occupied)
 {
  if (destination.release) { destination.release(destination.context); }
  destination.key.deinit(mem);
 }
 *destination = { .occupied = true, .dense_handle = dense, .key = mitos::clone_symbol_key(&op.key, mem),
  .effect = op.effect, .operation = op.id, .arity = op.parameter_types.len,
  .handler = handler, .contract = contract, .context = context, .release = release };
 return true;
}

fn bool delta_host_token_equal(DeltaNetRequestToken a, DeltaNetRequestToken b)
{ return a.sequence == b.sequence && a.high && a.low && !((a.high ^ b.high) | (a.low ^ b.low)); }

fn bool delta_host_copy_bytes(DeltaHostService* service, DeltaHostJob* job, char[] source, char[]* target)
{
 if (source.len > DELTA_HOST_MAX_VALUE_BYTES || source.len > DELTA_HOST_MAX_BYTES - service.counters.owned_bytes) { return false; }
 char[]? allocation = alloc::new_array_try(mem, char, source.len);
 if (catch allocation) { return false; }
 *target = allocation;
 (*target)[..] = source[..];
 job.bytes += (usz)source.len;
 service.counters.owned_bytes += (usz)source.len;
 if (service.counters.owned_bytes > service.counters.peak_owned_bytes) { service.counters.peak_owned_bytes = service.counters.owned_bytes; }
 return true;
}

fn bool delta_host_scalar_type(mitos::TypeId type)
{ return type == mitos::TYPE_ID_I64 || type == mitos::TYPE_ID_BOOL || type == mitos::TYPE_ID_UNIT; }

fn bool delta_host_value_valid(DeltaHostService* service, DeltaHostValue* value)
{
 switch (value.kind)
 {
 case HOST_I64: return value.type_id == mitos::TYPE_ID_I64;
 case HOST_BOOL: return value.type_id == mitos::TYPE_ID_BOOL;
 case HOST_UNIT: return value.type_id == mitos::TYPE_ID_UNIT;
 case HOST_TYPE: return value.represented_type != mitos::TYPE_ID_INVALID;
 case HOST_STRING: return value.type_id == mitos::TYPE_ID_STRING && value.bytes.len <= DELTA_HOST_MAX_VALUE_BYTES;
 case HOST_BUFFER:
  if (!delta_host_scalar_type(value.element_type) || value.stride != 8 || value.alignment != 8
   || value.count > DELTA_HOST_MAX_VALUE_BYTES / 8 || value.bytes.len != (sz)value.count * 8) { return false; }
  for (usz i = 0; i < value.count; i++)
  {
   long element;
   ((char*)&element)[:8] = value.bytes[i * 8:8];
   if (value.element_type == mitos::TYPE_ID_BOOL && element != 0 && element != 1
    || value.element_type == mitos::TYPE_ID_UNIT && element != 0) { return false; }
  }
  return true;
 case HOST_RESOURCE:
  if (value.resource.slot >= DELTA_HOST_MAX_RESOURCES) { return false; }
  DeltaHostResource* resource = &service.resources[value.resource.slot];
  return resource.active && resource.type_id == value.type_id && resource.token.generation == value.resource.generation
   && !((resource.token.high ^ value.resource.high) | (resource.token.low ^ value.resource.low));
 }
 return false;
}

fn bool delta_host_result_copy(DeltaHostService* service, DeltaHostJob* job, DeltaHostValue value, String diagnostic)
{
 if (diagnostic.len > 65536 || !diagnostic.len && !delta_host_value_valid(service, &value)) { return false; }
 job.failed = diagnostic.len != 0;
 if (diagnostic.len)
 {
  char[] bytes;
  if (!delta_host_copy_bytes(service, job, (char[])diagnostic, &bytes)) { return false; }
  job.call.diagnostic = (String)bytes;
 }
 else
 {
  job.call.result = value;
  job.call.result.bytes = {};
  if (value.kind == HOST_STRING || value.kind == HOST_BUFFER)
  { if (!delta_host_copy_bytes(service, job, value.bytes, &job.call.result.bytes)) { return false; } }
  if (value.kind == HOST_RESOURCE) { service.resources[value.resource.slot].leases++; }
 }
 job.completion_recorded = true;
 return true;
}

// Thread-safe. The service's address must remain alive until all retained work
// has acknowledged retirement. Tokens authenticate execution, generation, epoch
// and operation identity through the immutable request record. Replay never wins.
fn bool DeltaHostService.complete(&self, DeltaNetRequestToken token, DeltaHostValue value, String diagnostic = "")
{
 if (!self.initialized) { return false; }
 self.mutex.lock();
 defer self.mutex.unlock();
 foreach (&job : self.jobs)
 {
  if ((job.state != HOST_JOB_RUNNING && job.state != HOST_JOB_RETAINED)
   || !delta_host_token_equal(job.request.token, token)) { continue; }
  if (job.cancelled || job.completion_recorded || job.binding.contract.callbacks != HOST_COMPLETION_CALLBACK
   || job.request.effect_epoch != self.effect_epoch) { break; }
  if (!delta_host_result_copy(self, job, value, diagnostic)) { break; }
  if (job.state == HOST_JOB_RETAINED) { job.state = HOST_JOB_COMPLETE; self.counters.retained--; }
  self.completed.broadcast();
  return true;
 }
 self.counters.rejected_completions++;
 return false;
}

fn bool DeltaHostService.acknowledge_cancel(&self, DeltaNetRequestToken token)
{
 if (!self.initialized) { return false; }
 self.mutex.lock();
 defer self.mutex.unlock();
 foreach (&job : self.jobs)
 {
  if (!delta_host_token_equal(job.request.token, token) || !job.cancelled || job.completion_recorded
   || (job.state != HOST_JOB_RUNNING && job.state != HOST_JOB_RETAINED)) { continue; }
  job.completion_recorded = true;
  if (job.state == HOST_JOB_RETAINED) { job.state = HOST_JOB_COMPLETE; self.counters.retained--; }
  self.completed.broadcast();
  return true;
 }
 self.counters.rejected_completions++;
 return false;
}

fn bool DeltaHostService.cancel(&self, DeltaNetRequestToken token)
{
 if (!self.initialized) { return false; }
 self.mutex.lock();
 defer self.mutex.unlock();
 foreach (&job : self.jobs)
 {
  if (job.state == HOST_JOB_FREE || job.cancelled || !delta_host_token_equal(job.request.token, token)) { continue; }
  job.cancelled = true;
  self.counters.cancelled++;
  if (job.state == HOST_JOB_QUEUED) { job.state = HOST_JOB_COMPLETE; }
  self.available.broadcast();
  return true;
 }
 return false;
}

fn bool delta_host_conflicts(DeltaHostBinding* a, DeltaHostBinding* b)
{
 if (a.contract.observation == HOST_ORDERED || b.contract.observation == HOST_ORDERED) { return true; }
 if (a == b && !a.contract.reentrant) { return true; }
 if (a.contract.conflict_domain && a.contract.conflict_domain == b.contract.conflict_domain) { return true; }
 // Unknown mutable/global domains are conservatively exclusive.
 return a.contract.observation != HOST_PURE && !a.contract.conflict_domain
  || b.contract.observation != HOST_PURE && !b.contract.conflict_domain;
}

fn DeltaHostJob* delta_host_next_job(DeltaHostService* service, usz worker, bool coordinator = false)
{
 DeltaHostJob* selected;
 foreach (&job : service.jobs)
 {
  if (job.state != HOST_JOB_QUEUED) { continue; }
  DeltaHostContract contract = job.binding.contract;
  if ((contract.affinity == HOST_COORDINATOR) != coordinator
   || contract.affinity == HOST_DEDICATED_WORKER && contract.worker != worker) { continue; }
  bool conflict;
  foreach (&other : service.jobs)
  {
   if (other == job || other.state == HOST_JOB_FREE) { continue; }
   if (!delta_host_conflicts(job.binding, other.binding)) { continue; }
   if (other.state == HOST_JOB_RUNNING || other.state == HOST_JOB_RETAINED
    || other.request.token.sequence < job.request.token.sequence) { conflict = true; break; }
  }
  if (!conflict && (!selected || job.request.token.sequence < selected.request.token.sequence)) { selected = job; }
 }
 return selected;
}

fn void delta_host_invoke(DeltaHostService* service, DeltaHostJob* job)
{
 job.state = HOST_JOB_RUNNING;
 service.counters.started++;
 service.counters.inflight++;
 if (service.counters.inflight > service.counters.peak_inflight) { service.counters.peak_inflight = service.counters.inflight; }
 if (service.counters.inflight > 1) { service.counters.overlapping_calls++; }
 service.mutex.unlock();
 // A private call view prevents callback writes from corrupting service records.
 DeltaHostCall call = job.call;
 DeltaHostDisposition disposition = job.binding.handler(&call, job.binding.context);
 service.mutex.lock();
 service.counters.inflight--;
 if (disposition == DELTA_HOST_SUSPEND && job.binding.contract.lifetime == HOST_RETAINED_COMPLETION
  && job.binding.contract.callbacks == HOST_COMPLETION_CALLBACK && !job.completion_recorded)
 {
  job.state = HOST_JOB_RETAINED;
  service.counters.retained++;
 }
 else
 {
  if (!job.cancelled && !job.completion_recorded)
  {
   String diagnostic = disposition == DELTA_HOST_FAIL ? call.diagnostic : "";
   if (disposition == DELTA_HOST_FAIL && !diagnostic.len) { diagnostic = "Native handler failed"; }
   if (disposition != DELTA_HOST_READY && disposition != DELTA_HOST_FAIL) { diagnostic = "Native handler violated its lifetime contract"; }
   if (!delta_host_result_copy(service, job, call.result, diagnostic))
   {
    job.failed = true;
    job.completion_recorded = true;
    job.call.diagnostic = "";
   }
  }
  job.state = HOST_JOB_COMPLETE;
 }
 service.counters.completed++;
 service.completed.broadcast();
 service.available.broadcast();
}

fn int delta_host_worker(void* context)
{
 DeltaHostWorker* worker = (DeltaHostWorker*)context;
 DeltaHostService* service = worker.service;
 service.mutex.lock();
 for (;;)
 {
  if (service.stopping) { service.mutex.unlock(); return 0; }
  DeltaHostJob* job = delta_host_next_job(service, worker.index);
  if (!job) { service.available.wait(&service.mutex); continue; }
  delta_host_invoke(service, job);
 }
}

fn DeltaHostDisposition delta_host_console(DeltaHostCall* call, void* context)
{
 (void)context;
 io::printn((String)call.arguments[0].bytes);
 call.result = { .kind = HOST_UNIT, .type_id = mitos::TYPE_ID_UNIT };
 return DELTA_HOST_READY;
}

fn bool DeltaHostService.init(&self, DeltaNetRuntime* runtime, uint workers = 4)
{
 *self = { .runtime = runtime };
 if (!runtime || !runtime.program || !workers || workers > DELTA_HOST_MAX_WORKERS) { return false; }
 ulong[2] secret;
 if (!mitos::fill_secure_entropy(((char*)&secret)[:ulong[2]::size]) || !secret[0] || !secret[1]) { return false; }
 self.identity_high = secret[0]; self.identity_low = secret[1];
 self.program_identity = runtime.program.runtime_identity;
 self.effect_epoch = runtime.program.effects.epoch;
 if (catch self.mutex.init()) { return false; }
 if (catch self.available.init()) { self.mutex.destroy(); return false; }
 if (catch self.completed.init()) { self.available.destroy(); self.mutex.destroy(); return false; }
 self.initialized = true;
 self.bindings = alloc::new_array(mem, DeltaHostBinding, (sz)DELTA_HOST_MAX_BINDINGS);
 self.jobs = alloc::new_array(mem, DeltaHostJob, (sz)DELTA_NET_REQUEST_LIMIT);
 self.workers = alloc::new_array(mem, DeltaHostWorker, (sz)workers);
 runtime.host = self;
 // Console is enrolled with precisely the same ordered binding/call lifecycle.
 foreach (&op : runtime.image.operations)
 {
  if (op.kind == NET_PERFORM && op.target < runtime.program.effects.operations.len
   && delta_net_console_operation(runtime, op) && !delta_host_binding(self, op.target))
  {
   if (!self.register_handler(op.target, &delta_host_console,
    { .observation = HOST_ORDERED, .affinity = HOST_COORDINATOR })) { return false; }
  }
 }
 return true;
}

fn bool DeltaHostService.start(&self)
{
 if (!self.initialized || self.stopping) { return false; }
 if (self.started) { return true; }
 self.started = true;
 foreach (index, &worker : self.workers)
 {
  worker.service = self; worker.index = (usz)index;
  if (catch worker.thread.create(&delta_host_worker, worker, { .stack_size = 256 * 1024 }))
  { self.stopping = true; self.available.broadcast(); return false; }
  self.created++;
 }
 return true;
}

fn bool delta_host_argument(DeltaHostService* service, DeltaHostJob* job, NetRef reference, DeltaHostValue* value)
{
 DeltaNetRuntime* runtime = service.runtime;
 Net* net = runtime.net;
 reference = delta_net_unwrap(net, reference);
 if (!net.nodes.contains_ref(reference)) { return false; }
 Node* node = net.nodes.get_ref(reference);
 PracticalAgent* p = &node.agent.practical;
 *value = { .type_id = (mitos::TypeId)p.type_id };
 switch (node.type)
 {
 case I64_AGENT:
  if (!delta_host_scalar_type(value.type_id)) { return false; }
  value.kind = value.type_id == mitos::TYPE_ID_BOOL ? HOST_BOOL : value.type_id == mitos::TYPE_ID_UNIT ? HOST_UNIT : HOST_I64;
  value.integer = p.payload; value.boolean = p.payload != 0;
  return value.type_id != mitos::TYPE_ID_BOOL || p.payload == 0 || p.payload == 1;
 case TYPE_VALUE_AGENT:
  value.kind = HOST_TYPE; value.represented_type = (mitos::TypeId)p.payload;
  return mitos::type_id_is_valid(&runtime.program.types, value.represented_type);
 case STRING_AGENT:
  value.kind = HOST_STRING;
  char[] bytes;
  if (!delta_net_string_bytes(runtime, reference, &bytes)) { return false; }
  defer alloc::free(runtime.allocator, bytes);
  return delta_host_copy_bytes(service, job, bytes, &value.bytes);
 case ARRAY_AGENT:
  mitos::TypeDescriptor* type = mitos::type_descriptor(&runtime.program.types, value.type_id);
  if (!type || type.constructor != mitos::TYPE_ID_ARRAY || type.arguments.len != 1
   || !delta_host_scalar_type(type.arguments[0]) || p.auxiliaries.len > DELTA_HOST_MAX_VALUE_BYTES / 8) { return false; }
  value.kind = HOST_BUFFER; value.element_type = type.arguments[0];
  value.count = (usz)p.auxiliaries.len; value.stride = 8; value.alignment = 8;
  char[] bytes = alloc::new_array(mem, char, (sz)value.count * 8);
  defer alloc::free(mem, bytes);
  foreach (index, port : p.auxiliaries)
  {
   NetRef element = delta_net_unwrap(net, delta_net_value_at(net, port));
   if (!net.nodes.contains_ref(element) || net.nodes.get_ref(element).type != I64_AGENT
    || net.nodes.get_ref(element).agent.practical.type_id != (uint)value.element_type) { return false; }
   long scalar = net.nodes.get_ref(element).agent.practical.payload;
   bytes[(usz)index * 8:8] = ((char*)&scalar)[:8];
  }
  if (!delta_host_copy_bytes(service, job, bytes, &value.bytes)) { return false; }
  return delta_host_value_valid(service, value);
 case NET_CELL_AGENT:
  DeltaNetAuthority* authority = delta_net_authority(runtime, reference);
  if (!authority || authority.kind != NET_AUTH_RESOURCE || authority.state != NET_AUTH_LIVE
   || authority.resource_slot >= DELTA_HOST_MAX_RESOURCES) { return false; }
  DeltaHostResource* resource = &service.resources[authority.resource_slot];
  if (!resource.active || resource.type_id != value.type_id) { return false; }
  value.kind = HOST_RESOURCE; value.resource = resource.token; resource.leases++;
  return true;
 default: return false;
 }
}

fn bool delta_host_prepare(DeltaNetRuntime* runtime, NetRef reference)
{
 if (!runtime.host || !runtime.net.nodes.contains_ref(reference)) { return false; }
 PracticalAgent* p = &runtime.net.nodes.get_ref(reference).agent.practical;
 if (p.descriptor >= runtime.image.operations.len) { return false; }
 DeltaNetOperation* op = &runtime.image.operations[p.descriptor];
 if (op.kind != NET_PERFORM || p.auxiliaries.len != (sz)op.arity + 2) { return false; }
 DeltaHostBinding* binding = delta_host_binding(runtime.host, op.target);
 if (!binding || binding.contract.observation != HOST_PURE || !binding.contract.reentrant
  || binding.contract.affinity != HOST_ANY_WORKER || binding.contract.callbacks != HOST_NO_CALLBACKS
  || binding.contract.lifetime != HOST_BORROWED_CALL) { return false; }
 NetRef scope = delta_net_value_at(runtime.net, p.auxiliaries[op.arity + 1]);
 if (!runtime.net.nodes.contains_ref(scope) || runtime.net.nodes.get_ref(scope).type != I64_AGENT
  || runtime.net.nodes.get_ref(scope).agent.practical.type_id != (uint)mitos::TYPE_ID_UNIT) { return false; }
 foreach (port : p.auxiliaries)
 {
  usz remaining = DELTA_NET_MAX_READ_NODES;
  if (!delta_net_ready(runtime.net, delta_net_value_at(runtime.net, port), &remaining)) { return false; }
 }
 return true;
}

fn void delta_host_release_resource(DeltaHostService* service, usz slot)
{
 if (!service || slot >= DELTA_HOST_MAX_RESOURCES) { return; }
 DeltaHostResource* resource = &service.resources[slot];
 if (!resource.active || !resource.leases) { return; }
 resource.leases--;
 if (!resource.leases)
 {
  resource.active = false;
  if (resource.release) { resource.release(resource.context); }
 }
}

// Coordinator-only affine resource enrollment. The owner lease is transferred to
// a graph node using resource_value, or explicitly released using release_resource.
fn bool DeltaHostService.register_resource(&self, mitos::TypeId type_id, void* context,
 DeltaHostRetain retain, DeltaHostRelease release, DeltaHostResourceToken* token)
{
 if (!self.initialized || !token || !retain || !release
  || !mitos::type_id_is_valid(&self.runtime.program.types, type_id)) { return false; }
 foreach (index, &resource : self.resources)
 {
  if (resource.active || resource.token.generation == ulong::max) { continue; }
  if (!retain(context)) { return false; }
  ulong generation = resource.token.generation + 1;
  *resource = { .token = { .high = self.identity_high, .low = self.identity_low,
   .generation = generation, .slot = (usz)index }, .type_id = type_id, .context = context,
   .release = release, .leases = 1, .active = true };
  *token = resource.token;
  return true;
 }
 return false;
}

fn bool DeltaHostService.release_resource(&self, DeltaHostResourceToken token)
{
 DeltaHostValue value = { .kind = HOST_RESOURCE, .resource = token };
 if (token.slot >= DELTA_HOST_MAX_RESOURCES) { return false; }
 value.type_id = self.resources[token.slot].type_id;
 if (!delta_host_value_valid(self, &value)) { return false; }
 delta_host_release_resource(self, token.slot);
 return true;
}

fn void* DeltaHostService.resource_context(&self, DeltaHostResourceToken token)
{
 self.mutex.lock();
 defer self.mutex.unlock();
 if (token.slot >= DELTA_HOST_MAX_RESOURCES) { return null; }
 DeltaHostValue value = { .kind = HOST_RESOURCE, .resource = token, .type_id = self.resources[token.slot].type_id };
 return delta_host_value_valid(self, &value) ? self.resources[token.slot].context : null;
}

fn NetRef delta_host_result_node(DeltaHostService* service, DeltaHostValue* value)
{
 DeltaNetRuntime* runtime = service.runtime;
 if (!delta_host_value_valid(service, value)) { return INVALID_NET_REF; }
 NetRef node;
 switch (value.kind)
 {
 case HOST_I64: return delta_net_new_agent(runtime, I64_AGENT, 0, (uint)value.type_id, value.integer);
 case HOST_BOOL: return delta_net_new_agent(runtime, I64_AGENT, 0, (uint)value.type_id, value.boolean ? 1 : 0);
 case HOST_UNIT: return delta_net_new_agent(runtime, I64_AGENT, 0, (uint)value.type_id);
 case HOST_TYPE:
  if (!mitos::type_id_is_valid(&runtime.program.types, value.represented_type)) { return INVALID_NET_REF; }
  mitos::TypeId type;
  if (!mitos::intern_type_value_type(&runtime.program.types, value.represented_type, &type)) { return INVALID_NET_REF; }
  return delta_net_new_agent(runtime, TYPE_VALUE_AGENT, 0, (uint)type, (long)value.represented_type);
 case HOST_STRING:
  node = delta_net_new_agent(runtime, STRING_AGENT, 0, (uint)value.type_id);
  if (node == INVALID_NET_REF) { return node; }
  PracticalAgent* p = &runtime.net.nodes.get_ref(node).agent.practical;
  p.text = ((String)value.bytes).copy(mem); p.owns_text = true;
  net_account_node_payload_allocate(runtime.net, runtime.net.nodes.get_ref(node), (usz)value.bytes.len);
  return node;
 case HOST_BUFFER:
  mitos::TypeDescriptor* type = mitos::type_descriptor(&runtime.program.types, value.type_id);
  if (!type || type.constructor != mitos::TYPE_ID_ARRAY || type.arguments.len != 1 || type.arguments[0] != value.element_type) { return INVALID_NET_REF; }
  DeltaNetStage stage;
  if (!stage.init(runtime, value.count + 1) || !runtime.net.wires.try_reserve(value.count)) { return INVALID_NET_REF; }
  defer stage.deinit();
  node = stage.keep(delta_net_new_agent(runtime, ARRAY_AGENT, value.count, (uint)value.type_id));
  if (node == INVALID_NET_REF) { return node; }
  for (usz i = 0; i < value.count; i++)
  {
   long scalar; ((char*)&scalar)[:8] = value.bytes[i * 8:8];
   NetRef element = stage.keep(delta_net_new_agent(runtime, I64_AGENT, 0, (uint)value.element_type, scalar));
   if (element == INVALID_NET_REF) { return element; }
   connect(runtime.net, delta_net_principal(runtime.net, element), runtime.net.nodes.get_ref(node).agent.practical.auxiliaries[i]);
  }
  stage.committed = true;
  return node;
 case HOST_RESOURCE:
  node = delta_net_new_agent(runtime, NET_CELL_AGENT, 0, (uint)value.type_id);
  if (node == INVALID_NET_REF) { return node; }
  if (!delta_net_authorize(runtime, node, { .kind = NET_AUTH_RESOURCE, .state = NET_AUTH_LIVE,
   .result_type = value.type_id, .resource_slot = value.resource.slot }))
  { destroy_node(runtime.net, node); return INVALID_NET_REF; }
  service.resources[value.resource.slot].leases++;
  return node;
 }
 return INVALID_NET_REF;
}

fn NetRef DeltaHostService.resource_value(&self, DeltaHostResourceToken token)
{
 if (token.slot >= DELTA_HOST_MAX_RESOURCES) { return INVALID_NET_REF; }
 DeltaHostValue value = { .kind = HOST_RESOURCE, .resource = token, .type_id = self.resources[token.slot].type_id };
 NetRef node = delta_host_result_node(self, &value);
 if (node != INVALID_NET_REF) { delta_host_release_resource(self, token.slot); }
 return node;
}

fn void delta_host_retire(DeltaHostService* service, DeltaHostJob* job)
{
 foreach (&argument : job.arguments[:job.request.arity])
 {
  alloc::free(mem, argument.bytes);
  if (argument.kind == HOST_RESOURCE) { delta_host_release_resource(service, argument.resource.slot); }
 }
 alloc::free(mem, job.call.result.bytes);
 if (job.completion_recorded && !job.failed && job.call.result.kind == HOST_RESOURCE)
 { delta_host_release_resource(service, job.call.result.resource.slot); }
 alloc::free(mem, job.call.diagnostic);
 service.counters.owned_bytes -= job.bytes;
 service.counters.retired++;
 *job = {};
}

// Quiescent coordinator boundary: snapshot arguments before waking native workers;
// native threads never receive a NetRef or touch graph arenas/type registries.
fn bool DeltaHostService.pump(&self)
{
 if (!self.initialized || self.stopping) { return false; }
 self.mutex.lock();
 defer self.mutex.unlock();
 bool progress;
 for (;;)
 {
  DeltaHostJob* oldest;
  foreach (&job : self.jobs)
  { if (job.state != HOST_JOB_FREE && (!oldest || job.request.token.sequence < oldest.request.token.sequence)) { oldest = job; } }
  if (!oldest || oldest.state != HOST_JOB_COMPLETE) { break; }
  DeltaNetExternalRequest* request = delta_net_request_find(self.runtime, oldest.request.token, true);
  if (request && !oldest.cancelled && !self.runtime.failed)
  {
   if (oldest.failed) { delta_net_fail(self.runtime,
    oldest.call.diagnostic.len ? oldest.call.diagnostic : "Native result violates the supported ABI or resource bound", oldest.request.span); }
   else
   {
    NetRef value = delta_host_result_node(self, &oldest.call.result);
    if (value == INVALID_NET_REF) { delta_net_fail(self.runtime, "Native result has an unsupported graph representation", oldest.request.span); }
    else
    {
     request.submitted = false;
     if (!delta_net_request_resume(self.runtime, oldest.request.token, value))
     { delta_net_fail(self.runtime, "Native completion has stale authority or an invalid result contract", oldest.request.span); }
    }
   }
  }
  request = delta_net_request_find(self.runtime, oldest.request.token, true);
  if (request) { *request = {}; self.runtime.effects.request_count--; }
  delta_host_retire(self, oldest);
  progress = true;
 }
 if (!self.runtime.failed)
 {
  ulong cursor;
  DeltaNetExternalRequest request;
  while (delta_net_request_peek(self.runtime, &request, cursor))
  {
   cursor = request.token.sequence;
   if (request.submitted) { continue; }
   DeltaHostBinding* binding = delta_host_binding(self, (usz)request.operation - 1);
   if (!binding) { continue; } // Unbound requests are the explicit embedding API.
   DeltaHostJob* job;
   foreach (&candidate : self.jobs) { if (candidate.state == HOST_JOB_FREE) { job = candidate; break; } }
   if (!job) { break; }
   *job = { .request = request, .binding = binding, .state = HOST_JOB_QUEUED };
   job.call = { .abi_major = DELTA_HOST_ABI_MAJOR, .abi_minor = DELTA_HOST_ABI_MINOR,
    .token = request.token, .effect = request.effect, .operation = request.operation,
    .source_order = request.source_order, .effect_epoch = request.effect_epoch,
    .service = self, .arguments = job.arguments[:request.arity] };
   bool valid = request.arity <= DELTA_HOST_MAX_ARGUMENTS && request.arity == binding.arity;
   for (usz i = 0; valid && i < request.arity; i++)
   { valid = delta_host_argument(self, job, delta_net_request_argument(self.runtime, request.token, i), &job.arguments[i]); }
   if (!valid)
   {
    job.failed = true; job.completion_recorded = true; job.state = HOST_JOB_COMPLETE;
   }
   delta_net_request_find(self.runtime, request.token).submitted = true;
   self.counters.submitted++;
   progress = true;
  }
 }
 DeltaHostJob* synchronous = delta_host_next_job(self, 0, true);
 if (synchronous) { delta_host_invoke(self, synchronous); progress = true; }
 self.available.broadcast();
 return progress;
}

fn bool DeltaHostService.has_work(&self)
{
 if (!self.initialized) { return false; }
 self.mutex.lock();
 defer self.mutex.unlock();
 foreach (&job : self.jobs) { if (job.state != HOST_JOB_FREE) { return true; } }
 return false;
}

fn DeltaHostCounters DeltaHostService.snapshot(&self)
{
 if (!self.initialized) { return self.counters; }
 self.mutex.lock(); defer self.mutex.unlock();
 return self.counters;
}

// Joins native calls already executing. Async work is NOT forcibly stopped:
// false means retained work still owns this service/arguments/library contexts.
// Caller must keep the execution alive, obtain acknowledge_cancel, and retry.
fn bool DeltaHostService.shutdown(&self)
{
 if (!self.initialized) { return true; }
 self.mutex.lock();
 self.stopping = true;
 foreach (&job : self.jobs)
 {
  if (job.state == HOST_JOB_FREE) { continue; }
  if (!job.cancelled) { job.cancelled = true; self.counters.cancelled++; }
  if (job.state == HOST_JOB_QUEUED) { job.state = HOST_JOB_COMPLETE; }
 }
 self.available.broadcast();
 self.mutex.unlock();
 for (usz i = 0; i < self.created; i++) { (void)self.workers[i].thread.join(); }
 self.created = 0;
 self.mutex.lock();
 bool retained;
 foreach (&job : self.jobs)
 {
  if (job.state == HOST_JOB_RETAINED || job.state == HOST_JOB_RUNNING) { retained = true; continue; }
  if (job.state != HOST_JOB_FREE) { delta_host_retire(self, job); }
 }
 self.mutex.unlock();
 if (retained) { return false; }
 foreach (&resource : self.resources)
 {
  if (!resource.active) { continue; }
  resource.active = false;
  if (resource.release) { resource.release(resource.context); }
 }
 foreach (&binding : self.bindings)
 {
  if (!binding.occupied) { continue; }
  if (binding.release) { binding.release(binding.context); }
  binding.key.deinit(mem);
 }
 alloc::free(mem, self.bindings); alloc::free(mem, self.jobs); alloc::free(mem, self.workers);
 self.available.destroy(); self.completed.destroy(); self.mutex.destroy();
 self.runtime.host = null;
 self.initialized = false;
 return true;
}
