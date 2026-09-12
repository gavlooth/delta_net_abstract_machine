module delta_net_abstract_machine;

import delta_net_abstract_machine::mitos;
import delta_net_abstract_machine::mitos_storage;
import std::thread;
import std::io;
import std::core::mem::allocators;
import std::atomic::types;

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
// registration or shutdown from native callbacks is forbidden. Thread-safe
// callback APIs are complete, acknowledge_cancel and the resource lease APIs;
// resource_value and graph drive remain coordinator-only.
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
 // Explicit adapter declaration for a newly created opaque result. The result's
 // concrete language TypeId must already be enrolled in the type snapshot.
 bool resource_result;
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
 DeltaHostCall invocation;
 DeltaHostValue[DELTA_HOST_MAX_ARGUMENTS] visible_arguments;
 // Completion views never authorize frees or lease release. Zero means no lease;
 // otherwise the resource owner records its slot plus one, independent of kind.
 char[] owned_completion_bytes;
 usz owned_completion_resource;
 bool cancelled;
 bool blocked_by_external;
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
 bool owner_live;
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
Atomic{ulong} owned_bytes;
Atomic{ulong} peak_owned_bytes;
}
struct DeltaHostType { mitos::TypeId constructor; mitos::TypeId element; }
// Address-stable and execution-owned, not a copyable runtime manager. Registration
// and graph-facing APIs are coordinator-only, before first drive. Bindings retain
// their library/context once at enrollment and release after all calls retire.
struct DeltaHostService
{
 DeltaHostService* owner;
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
 DeltaHostType[] boundary_types;
 usz type_count;
 usz created;
 usz binding_bytes;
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

fn mitos::TypeCompatibilityResult delta_host_operation_valid(
	DeltaNetRuntime* runtime, DeltaNetOperation* op
)
{
	if (!runtime || !op) return mitos::TypeCompatibilityResult.TYPE_INVALID_METADATA;
	mitos::DeltaOperationDescriptor* declared;
	if (op.kind != NET_PERFORM || op.arity > DELTA_HOST_MAX_ARGUMENTS
		|| op.parameters.len != op.arity || !delta_host_dense_operation(runtime.program, op.target, &declared)
		|| declared.parameter_types.len != op.arity) return mitos::TypeCompatibilityResult.TYPE_INVALID_METADATA;
	mitos::DeltaEffectDescriptor* effect;
	foreach (&candidate : runtime.program.effects.effects)
	{ if (candidate.id == declared.effect) { effect = candidate; break; } }
	if (!effect || effect.parameters.len > DELTA_HOST_MAX_ARGUMENTS) return mitos::TypeCompatibilityResult.TYPE_INVALID_METADATA;
	mitos::TypePatternBinding[DELTA_HOST_MAX_ARGUMENTS] bindings;
	usz count = 0;
	if (effect.parameters.len || op.effect != declared.effect)
	{
		mitos::DeltaEffectInstanceDescriptor* instance;
		foreach (&candidate : runtime.program.effects.instances)
		{ if (candidate.id == op.effect) { instance = candidate; break; } }
		if (!instance || instance.constructor != declared.effect || instance.arguments.len != effect.parameters.len
			|| !mitos::symbol_key_is_canonical(&instance.key)
			|| instance.key.kind != mitos::SymbolKind.SYMBOL_EFFECT
			|| instance.key.name != effect.key.name || instance.key.arity != effect.key.arity
			|| !mitos::module_key_equal(&instance.key.owner, &effect.key.owner)) return mitos::TypeCompatibilityResult.TYPE_INVALID_METADATA;
		foreach (index, name : effect.parameters)
		{ bindings[count++] = { .variable = name, .type_id = instance.arguments[index] }; }
	}
	mitos::TypeCompatibilityBudget compatibility_budget =
		mitos::type_compatibility_budget(
			&runtime.program.types,
			runtime.execution ? &delta_net_reserve_execution_workspace : null,
			runtime.execution ? &delta_net_release_execution_workspace : null,
			runtime.execution
		);
	foreach (index, &pattern : declared.parameter_types)
	{
		mitos::TypeCompatibilityResult matched = mitos::match_type_pattern(
			&runtime.program.types, pattern, op.parameters[index], bindings[..], &count,
			&compatibility_budget
		);
		if (matched != mitos::TypeCompatibilityResult.TYPE_COMPATIBLE) return matched;
	}
	return mitos::match_type_pattern(
		&runtime.program.types, &declared.result_type, op.type_id, bindings[..], &count,
		&compatibility_budget
	);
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
 if (!self.initialized || self.owner != self || self.started || self.stopping || !handler
  || abi_major != DELTA_HOST_ABI_MAJOR || abi_minor != DELTA_HOST_ABI_MINOR
  || (!!retain != !!release)
  || (uint)contract.observation > (uint)DeltaHostObservation.HOST_UNORDERED
  || (uint)contract.affinity > (uint)DeltaHostAffinity.HOST_COORDINATOR
  || (uint)contract.callbacks > (uint)DeltaHostCallbacks.HOST_COMPLETION_CALLBACK
  || (uint)contract.lifetime > (uint)DeltaHostLifetime.HOST_RETAINED_COMPLETION
  || contract.affinity == HOST_DEDICATED_WORKER && contract.worker >= self.workers.len
  || contract.affinity == HOST_COORDINATOR && contract.blocking
  || contract.callbacks == HOST_COMPLETION_CALLBACK && contract.lifetime != HOST_RETAINED_COMPLETION
  || contract.observation == HOST_PURE && contract.callbacks != HOST_NO_CALLBACKS) { return false; }
 mitos::DeltaOperationDescriptor* op;
 if (!delta_host_dense_operation(self.runtime.program, dense, &op)
  || op.host_kind != mitos::DeltaEffectHostKind.DELTA_EFFECT_EXTERNAL
  || op.parameter_types.len > DELTA_HOST_MAX_ARGUMENTS) { return false; }
 // External descriptors carry conservative source ordering. Only an explicit
 // binding contract may relax it; operation names never authorize speculation.
 DeltaHostBinding* destination = delta_host_binding(self, dense);
 if (!destination) { foreach (&entry : self.bindings) { if (!entry.occupied) { destination = entry; break; } } }
 usz bytes;
 String[3] key_parts = { op.key.owner.canonical, op.key.name, op.key.canonical_signature };
 foreach (text : key_parts)
 {
  if (text.len > DELTA_HOST_MAX_BYTES - bytes) { return false; }
  bytes += (usz)text.len;
 }
 usz previous;
 if (destination && destination.occupied)
 { previous = (usz)(destination.key.owner.canonical.len + destination.key.name.len + destination.key.canonical_signature.len); }
 if (bytes > DELTA_HOST_MAX_BYTES - (self.binding_bytes - previous)) { return false; }
 if (!destination) { return false; }
 // Initial Console enrollment is included by initialize_metadata_budget().
 // Later enrollment must debit the published authority before retaining a
 // context or allocating its key; registration is forbidden after start.
 DeltaNetExecution* execution = self.runtime.execution;
 bool account = execution && execution.metadata_budget_initialized.load();
 usz extra = bytes > previous ? bytes - previous : 0;
 if (account && extra && !execution.try_charge_metadata(extra)) { return false; }
 if (retain && !retain(context))
 {
  if (account && extra) execution.release_metadata_charge(extra);
  return false;
 }
 if (destination.occupied)
 {
  if (destination.release) { destination.release(destination.context); }
  destination.key.deinit(mem);
 }
 self.binding_bytes = self.binding_bytes - previous + bytes;
 *destination = { .occupied = true, .dense_handle = dense, .key = mitos::clone_symbol_key(&op.key, mem),
  .effect = op.effect, .operation = op.id, .arity = op.parameter_types.len,
  .handler = handler, .contract = contract, .context = context, .release = release };
 if (account)
 {
  // Convert the reservation into static host ownership without refunding
  // live key bytes. Replaced keys have already been freed above.
  if (extra) { execution.metadata_dynamic_bytes.sub((ulong)extra); }
  else if (previous > bytes)
  { execution.metadata_available_bytes.add((ulong)(previous - bytes)); }
 }
 return true;
}
fn usz DeltaHostService.retained_static_bytes_unlocked(&self)
{
 if (!self.initialized || self.owner != self) { return 0; }
 return (usz)DeltaHostService::size + (usz)self.bindings.len * (usz)DeltaHostBinding::size
  + (usz)self.jobs.len * (usz)DeltaHostJob::size
  + (usz)self.workers.len * ((usz)DeltaHostWorker::size + 256 * 1024)
  + (usz)self.boundary_types.len * (usz)DeltaHostType::size
  + self.binding_bytes;
}

fn usz DeltaHostService.retained_bytes_unlocked(&self)
{
 return self.retained_static_bytes_unlocked() + (usz)self.counters.owned_bytes.load();
}

fn usz DeltaHostService.retained_bytes(&self)
{
 if (!self.initialized || self.owner != self) { return 0; }
 self.mutex.lock(); defer self.mutex.unlock();
 return self.retained_bytes_unlocked();
}

fn bool delta_host_token_equal(DeltaNetRequestToken a, DeltaNetRequestToken b)
{ return a.sequence == b.sequence && a.high && a.low && !((a.high ^ b.high) | (a.low ^ b.low)); }

fn bool delta_host_allocate_bytes(DeltaHostService* service, DeltaHostJob* job, usz length, char[]* target)
{
 ulong owned = service.counters.owned_bytes.load();
 if (length > DELTA_HOST_MAX_VALUE_BYTES || (ulong)length > (ulong)DELTA_HOST_MAX_BYTES - owned) { return false; }
 if (!length) { *target = {}; return true; }
 if (!service.runtime || !service.runtime.execution
  || !service.runtime.execution.try_charge_native_metadata(length)) { return false; }
 // Workers can allocate these snapshots; the coordinator retires them.
 // A thread-local default allocator cannot own storage crossing that boundary.
 char[]? allocation = alloc::new_array_try(&allocators::LIBC_ALLOCATOR, char, (sz)length);
 if (catch allocation)
 {
  service.runtime.execution.release_metadata_charge(length);
  return false;
 }
 *target = allocation;
 job.bytes += length;
 service.counters.owned_bytes.add((ulong)length);
 ulong next = service.counters.owned_bytes.load();
 ulong observed = next;
ulong peak = service.counters.peak_owned_bytes.load();
 while (observed > peak && !service.counters.peak_owned_bytes.compare_exchange(&peak, observed)) {}
 return true;
}

fn bool delta_host_copy_bytes(DeltaHostService* service, DeltaHostJob* job, char[] source, char[]* target)
{
 if (source.len && !source.ptr || !delta_host_allocate_bytes(service, job, (usz)source.len, target)) { return false; }
 if (source.len) { (*target)[..] = source[..]; }
 return true;
}

fn bool delta_host_scalar_type(mitos::TypeId type)
{ return type == mitos::TYPE_ID_I64 || type == mitos::TYPE_ID_BOOL || type == mitos::TYPE_ID_UNIT; }

// Called only at a joined graph boundary under the service mutex. Native result
// validation reads this compact immutable snapshot, never a mutating registry.
fn bool delta_host_refresh_types(DeltaHostService* service)
{
 mitos::TypeRegistry* registry = &service.runtime.program.types;
 if (registry.descriptors.len() > service.boundary_types.len) { return false; }
 while (service.type_count < (usz)registry.descriptors.len())
 {
  mitos::TypeDescriptor* type = &registry.descriptors[(sz)service.type_count];
  service.boundary_types[service.type_count++] = {
   .constructor = type.constructor,
   .element = type.arguments.len == 1 ? type.arguments[0] : mitos::TYPE_ID_INVALID };
 }
 return true;
}

fn bool delta_host_supported_result(DeltaHostService* service, mitos::TypeId type)
{
 if (!type || (usz)type > service.type_count) { return false; }
 if (type == mitos::TYPE_ID_ANY || type == mitos::TYPE_ID_TYPE || type == mitos::TYPE_ID_STRING
  || delta_host_scalar_type(type)) { return true; }
 DeltaHostType shape = service.boundary_types[(usz)type - 1];
 if (shape.constructor == mitos::TYPE_ID_TYPE && shape.element) { return true; }
 if (shape.constructor == mitos::TYPE_ID_ARRAY && delta_host_scalar_type(shape.element)) { return true; }
 foreach (&resource : service.resources) { if (resource.active && resource.type_id == type) { return true; } }
 return false;
}

fn bool delta_host_value_valid(DeltaHostService* service, DeltaHostValue* value)
{
 if (!value.type_id || (usz)value.type_id > service.type_count) { return false; }
 if ((uint)value.kind > (uint)DeltaHostValueKind.HOST_RESOURCE) { return false; }
 DeltaHostType shape = service.boundary_types[(usz)value.type_id - 1];
 switch (value.kind)
 {
 case HOST_I64: return value.type_id == mitos::TYPE_ID_I64;
 case HOST_BOOL: return value.type_id == mitos::TYPE_ID_BOOL;
 case HOST_UNIT: return value.type_id == mitos::TYPE_ID_UNIT;
 case HOST_TYPE: return value.represented_type && (usz)value.represented_type <= service.type_count
  && shape.constructor == mitos::TYPE_ID_TYPE && shape.element == value.represented_type;
 case HOST_STRING: return value.type_id == mitos::TYPE_ID_STRING
  && (!value.bytes.len || value.bytes.ptr) && value.bytes.len <= DELTA_HOST_MAX_VALUE_BYTES;
 case HOST_BUFFER:
  if (shape.constructor != mitos::TYPE_ID_ARRAY || shape.element != value.element_type
   || !delta_host_scalar_type(value.element_type) || value.stride != 8 || value.alignment != 8
   || value.count > DELTA_HOST_MAX_VALUE_BYTES / 8 || value.bytes.len != (sz)value.count * 8
   || value.bytes.len && !value.bytes.ptr) { return false; }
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
}

fn bool delta_host_result_copy(DeltaHostService* service, DeltaHostJob* job, DeltaHostValue value, String diagnostic)
{
 if (diagnostic.len > 65536 || diagnostic.len && !diagnostic.ptr
  || !diagnostic.len && !delta_host_value_valid(service, &value)) { return false; }
 if (!diagnostic.len && value.type_id != job.request.result_type
  && job.request.result_type != mitos::TYPE_ID_ANY
  && !(job.request.result_type == mitos::TYPE_ID_TYPE && value.kind == HOST_TYPE)) { return false; }
 char[] bytes;
 if (diagnostic.len)
 {
  if (!delta_host_copy_bytes(service, job, (char[])diagnostic, &bytes)) { return false; }
  job.call.diagnostic = (String)bytes;
 }
 else
 {
  if ((value.kind == HOST_STRING || value.kind == HOST_BUFFER)
   && !delta_host_copy_bytes(service, job, value.bytes, &bytes)) { return false; }
  value.bytes = bytes;
  if (value.kind == HOST_RESOURCE)
  {
   DeltaHostResource* resource = &service.resources[value.resource.slot];
   if (resource.owner_live) { resource.owner_live = false; }
   else { resource.leases++; }
   job.owned_completion_resource = value.resource.slot + 1;
  }
  job.call.result = value;
 }
 job.owned_completion_bytes = bytes;
 job.failed = diagnostic.len != 0;
 job.completion_recorded = true;
 return true;
}

// Thread-safe. The service's address must remain alive until all retained work
// has acknowledged retirement. Tokens authenticate execution, generation, epoch
// and operation identity through the immutable request record. Replay never wins.
fn bool DeltaHostService.complete(&self, DeltaNetRequestToken token, DeltaHostValue value, String diagnostic = "")
{
 if (!self.initialized || self.owner != self) { return false; }
 self.mutex.lock();
 defer self.mutex.unlock();
 if (self.program_identity != self.runtime.program.runtime_identity
  || self.effect_epoch != self.runtime.program.effects.epoch)
 { self.counters.rejected_completions++; return false; }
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
 if (!self.initialized || self.owner != self) { return false; }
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
 if (!self.initialized || self.owner != self) { return false; }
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
  if (job.state != HOST_JOB_QUEUED || job.blocked_by_external) { continue; }
  DeltaHostContract contract = job.binding.contract;
  if ((contract.affinity == HOST_COORDINATOR) != coordinator
   || contract.affinity == HOST_DEDICATED_WORKER && contract.worker != worker) { continue; }
  bool conflict;
  foreach (&other : service.jobs)
  {
   if (other == job || other.state == HOST_JOB_FREE) { continue; }
   bool resource_conflict;
   foreach (argument : job.call.arguments)
   {
    if (argument.kind != HOST_RESOURCE) { continue; }
    foreach (operand : other.call.arguments)
    {
     if (operand.kind == HOST_RESOURCE && argument.resource.slot == operand.resource.slot
      && argument.resource.generation == operand.resource.generation) { resource_conflict = true; break; }
    }
   }
   if (!resource_conflict && !delta_host_conflicts(job.binding, other.binding)) { continue; }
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
 // Mutable ABI metadata lives separately from private allocation ownership, and
 // remains address-stable through a permitted asynchronous completion.
 job.visible_arguments[:job.request.arity] = job.arguments[:job.request.arity];
 job.invocation = job.call;
 job.invocation.arguments = job.visible_arguments[:job.request.arity];
 DeltaHostDisposition disposition = job.binding.handler(&job.invocation, job.binding.context);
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
   String diagnostic = disposition == DELTA_HOST_FAIL ? job.invocation.diagnostic : "";
   if (disposition == DELTA_HOST_FAIL && !diagnostic.len) { diagnostic = "Native handler failed"; }
   if (disposition != DELTA_HOST_READY && disposition != DELTA_HOST_FAIL) { diagnostic = "Native handler violated its lifetime contract"; }
   if (!delta_host_result_copy(service, job, job.invocation.result, diagnostic))
   {
    job.failed = true;
    job.completion_recorded = true;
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
 if (self.owner == self && self.initialized) { return false; }
 *self = { .runtime = runtime, .owner = self };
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
 self.boundary_types = alloc::new_array(mem, DeltaHostType, (sz)mitos::MITOS_DEFAULT_MAX_TYPES);
 if (!delta_host_refresh_types(self)) { return false; }
 runtime.host = self;
 // Console is enrolled with precisely the same ordered binding/call lifecycle.
 foreach (&op : runtime.image.operations)
 {
  if (op.kind == NET_PERFORM && op.target < runtime.program.effects.operations.len
   && delta_net_console_operation(runtime, op) && !delta_host_binding(self, op.target))
  {
   if (!self.register_handler(op.target, &delta_host_console,
    { .observation = HOST_ORDERED, .affinity = HOST_DEDICATED_WORKER, .worker = 0, .blocking = true })) { return false; }
  }
 }
 return true;
}

fn bool DeltaHostService.start(&self)
{
 if (!self.initialized || self.owner != self || self.stopping) { return false; }
 self.mutex.lock();
 defer self.mutex.unlock();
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
  if (p.storage == mitos_storage::INVALID_STORAGE_HANDLE)
  { return delta_host_copy_bytes(service, job, (char[])p.text, &value.bytes); }
  mitos_storage::StorageMetadata metadata;
  if (mitos_storage::storage_metadata(&net.storage, p.storage, &metadata) != mitos_storage::StorageError.STORAGE_OK
   || metadata.copy_policy != mitos::CopyPolicy.COPY_SHARED_IMMUTABLE) { return false; }
  usz length;
  if (mitos_storage::byte_length(&net.storage, p.storage, &length) != mitos_storage::StorageError.STORAGE_OK
   || !delta_host_allocate_bytes(service, job, length, &value.bytes)) { return false; }
  return mitos_storage::copy_all(&net.storage, p.storage, value.bytes) == mitos_storage::StorageError.STORAGE_OK;
 case ARRAY_AGENT:
  mitos::TypeDescriptor* type = mitos::type_descriptor(&runtime.program.types, value.type_id);
  if (!type || type.constructor != mitos::TYPE_ID_ARRAY || type.arguments.len != 1
   || !delta_host_scalar_type(type.arguments[0]) || p.auxiliaries.len > DELTA_HOST_MAX_VALUE_BYTES / 8) { return false; }
  value.kind = HOST_BUFFER; value.element_type = type.arguments[0];
  value.count = (usz)p.auxiliaries.len; value.stride = 8; value.alignment = 8;
  if (!delta_host_allocate_bytes(service, job, value.count * 8, &value.bytes)) { return false; }
  foreach (index, port : p.auxiliaries)
  {
   NetRef element = delta_net_unwrap(net, delta_net_value_at(net, port));
   if (!net.nodes.contains_ref(element) || net.nodes.get_ref(element).type != I64_AGENT
    || net.nodes.get_ref(element).agent.practical.type_id != (uint)value.element_type) { return false; }
   long scalar = net.nodes.get_ref(element).agent.practical.payload;
   value.bytes[(usz)index * 8:8] = ((char*)&scalar)[:8];
  }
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

fn bool delta_host_prepare(DeltaNetRuntime* runtime, NetRef reference, bool allow_pending = false)
{
 if (!runtime.host || !runtime.net.nodes.contains_ref(reference)) { return false; }
 PracticalAgent* p = &runtime.net.nodes.get_ref(reference).agent.practical;
 if (p.descriptor >= runtime.image.operations.len) { return false; }
 DeltaNetOperation* op = &runtime.image.operations[p.descriptor];
 if (op.kind != NET_PERFORM || p.auxiliaries.len != (sz)op.arity + 2) { return false; }
 mitos::TypeCompatibilityResult operation_valid = delta_host_operation_valid(runtime, op);
 if (operation_valid != mitos::TypeCompatibilityResult.TYPE_COMPATIBLE)
 {
  if (operation_valid == mitos::TypeCompatibilityResult.TYPE_RESOURCE_EXHAUSTED
   || operation_valid == mitos::TypeCompatibilityResult.TYPE_INVALID_METADATA)
  { delta_net_fail(runtime, "Native operation type metadata is unavailable", op.span); }
  return false;
 }
 DeltaHostBinding* binding = delta_host_binding(runtime.host, (usz)op.target);
 if (!binding) { return false; }
 if (binding.contract.observation != HOST_PURE || !binding.contract.reentrant
  || binding.contract.affinity != HOST_ANY_WORKER || binding.contract.callbacks != HOST_NO_CALLBACKS
  || binding.contract.lifetime != HOST_BORROWED_CALL) { return false; }
 if (allow_pending)
 {
  // The effect rule demands every input before validating or dispatching.
  // Let the frontier discover those dependencies, never an unresolved call.
  foreach (port : p.auxiliaries)
  {
   DeltaNetReadiness readiness = delta_net_ready(runtime, delta_net_value_at(runtime.net, port));
   if (readiness != DELTA_NET_READY)
   {
    if (readiness == DELTA_NET_INVALID || readiness == DELTA_NET_RESOURCE_EXHAUSTED)
    { delta_net_fail(runtime, readiness == DELTA_NET_INVALID ? "Invalid Delta value graph" : "Delta value traversal metadata exhausted"); }
    return true;
   }
  }
 }
 NetRef scope = delta_net_value_at(runtime.net, p.auxiliaries[op.arity + 1]);
 if (!runtime.net.nodes.contains_ref(scope) || runtime.net.nodes.get_ref(scope).type != I64_AGENT
  || runtime.net.nodes.get_ref(scope).agent.practical.type_id != (uint)mitos::TYPE_ID_UNIT) { return false; }
 if (op.parameters.len != op.arity || op.internal) { return false; }
 for (usz index = 0; index < op.arity; index++)
 {
  NetRef argument = delta_net_value_at(runtime.net, p.auxiliaries[index]);
  if (!runtime.net.nodes.contains_ref(argument)) { return false; }
  Node* value = runtime.net.nodes.get_ref(argument);
  if (value.type != I64_AGENT && value.type != STRING_AGENT && value.type != TYPE_VALUE_AGENT
   && value.type != ARRAY_AGENT) { return false; }
  if ((mitos::TypeId)value.agent.practical.type_id != op.parameters[index]) { return false; }
 }
 foreach (port : p.auxiliaries)
 {
  DeltaNetReadiness readiness = delta_net_ready(runtime, delta_net_value_at(runtime.net, port));
  if (readiness != DELTA_NET_READY)
  {
   if (readiness == DELTA_NET_INVALID || readiness == DELTA_NET_RESOURCE_EXHAUSTED)
   { delta_net_fail(runtime, readiness == DELTA_NET_INVALID ? "Invalid Delta value graph" : "Delta value traversal metadata exhausted"); }
   return false;
  }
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

// Thread-safe affine resource enrollment for an already-known type. Native code
// may enroll a newly created handle; READY/complete transfers its owner lease.
// Other owners transfer with resource_value or release with release_resource.
fn bool DeltaHostService.register_resource(&self, mitos::TypeId type_id, void* context,
 DeltaHostRetain retain, DeltaHostRelease release, DeltaHostResourceToken* token)
{
 if (!self.initialized || self.owner != self || !token || !retain || !release || !type_id) { return false; }
 self.mutex.lock();
 defer self.mutex.unlock();
 if ((usz)type_id > self.type_count) { return false; }
 foreach (index, &resource : self.resources)
 {
  if (resource.active || resource.token.generation == ulong::max) { continue; }
  ulong[2] secret;
  if (!mitos::fill_secure_entropy(((char*)&secret)[:ulong[2]::size]) || !secret[0] || !secret[1]) { return false; }
  if (!retain(context)) { return false; }
  ulong generation = resource.token.generation + 1;
  *resource = { .token = { .high = secret[0], .low = secret[1],
   .generation = generation, .slot = (usz)index }, .type_id = type_id, .context = context,
   .release = release, .leases = 1, .active = true, .owner_live = true };
  *token = resource.token;
  return true;
 }
 return false;
}

fn bool DeltaHostService.release_resource(&self, DeltaHostResourceToken token)
{
 if (!self.initialized || self.owner != self) { return false; }
 self.mutex.lock();
 defer self.mutex.unlock();
 DeltaHostValue value = { .kind = HOST_RESOURCE, .resource = token };
 if (token.slot >= DELTA_HOST_MAX_RESOURCES) { return false; }
 value.type_id = self.resources[token.slot].type_id;
 if (!delta_host_value_valid(self, &value) || !self.resources[token.slot].owner_live) { return false; }
 self.resources[token.slot].owner_live = false;
 delta_host_release_resource(self, token.slot);
 return true;
}

fn void* DeltaHostService.resource_context(&self, DeltaHostResourceToken token)
{
 if (!self.initialized || self.owner != self) { return null; }
 self.mutex.lock();
 defer self.mutex.unlock();
 if (token.slot >= DELTA_HOST_MAX_RESOURCES) { return null; }
 DeltaHostValue value = { .kind = HOST_RESOURCE, .resource = token, .type_id = self.resources[token.slot].type_id };
 return delta_host_value_valid(self, &value) ? self.resources[token.slot].context : null;
}

fn NetRef delta_host_scalar_result(
	DeltaNetRuntime* runtime, AgentType kind, usz arity, uint type_id = 0,
	long payload = 0, usz descriptor = 0
)
{
	DeltaNetStage stage;
	NetRef result;
	{
		if (!stage.init(runtime, 1)) { return INVALID_NET_REF; }
		defer stage.deinit();
		DeltaLeafResult budget = {
			.nodes = 1, .ports = arity + 1, .wires = 0, .payload_bytes = 0
		};
		if (!stage.precharge_leaf(budget)) { return INVALID_NET_REF; }
		result = stage.keep(delta_net_new_agent(
			runtime, kind, arity, type_id, payload, descriptor, &stage));
		if (result == INVALID_NET_REF) { return result; }
		stage.committed = true;
	}
	return stage.cleanup_ok ? result : INVALID_NET_REF;
}

fn NetRef delta_host_result_node(DeltaHostService* service, DeltaHostValue* value)
{
 DeltaNetRuntime* runtime = service.runtime;
 if (!delta_host_value_valid(service, value)) { return INVALID_NET_REF; }
 NetRef node;
 switch (value.kind)
 {
 case HOST_I64: return delta_host_scalar_result(runtime, I64_AGENT, 0, (uint)value.type_id, value.integer);
 case HOST_BOOL: return delta_host_scalar_result(runtime, I64_AGENT, 0, (uint)value.type_id, value.boolean ? 1 : 0);
 case HOST_UNIT: return delta_host_scalar_result(runtime, I64_AGENT, 0, (uint)value.type_id);
 case HOST_TYPE:
  if (!mitos::type_id_is_valid(&runtime.program.types, value.represented_type)) { return INVALID_NET_REF; }
  mitos::TypeId type;
  if (!mitos::intern_type_value_type(&runtime.program.types, value.represented_type, &type)
   || value.type_id != type) { return INVALID_NET_REF; }
  return delta_host_scalar_result(runtime, TYPE_VALUE_AGENT, 0, (uint)type, (long)value.represented_type);
 case HOST_STRING:
  DeltaNetStage string_stage;
  {
   if (!string_stage.init(runtime, 1)) { return INVALID_NET_REF; }
   defer string_stage.deinit();
   DeltaLeafResult string_budget = {
    .nodes = 1, .ports = 1, .wires = 0, .payload_bytes = (usz)value.bytes.len
   };
   if (!string_stage.precharge_leaf(string_budget))
   { return INVALID_NET_REF; }
   node = string_stage.keep(delta_net_new_agent(
    runtime, STRING_AGENT, 0, (uint)value.type_id, 0, 0, &string_stage));
   if (node == INVALID_NET_REF) { return node; }
   char[]? allocation = alloc::new_array_try(mem, char, value.bytes.len);
   if (catch allocation)
   {
    delta_net_fail(runtime, "Could not allocate native String result");
    return INVALID_NET_REF;
   }
   char[] bytes = allocation;
   bytes[..] = value.bytes[..];
   PracticalAgent* p = &runtime.net.nodes.get_ref(node).agent.practical;
   net_mutation_touch_node(runtime.net, node);
   p.text = (String)bytes; p.owns_text = true;
   net_account_node_payload_allocate(runtime.net, runtime.net.nodes.get_ref(node), (usz)bytes.len);
   string_stage.committed = true;
  }
  return string_stage.cleanup_ok ? node : INVALID_NET_REF;
 case HOST_BUFFER:
  mitos::TypeDescriptor* type = mitos::type_descriptor(&runtime.program.types, value.type_id);
  if (!type || type.constructor != mitos::TYPE_ID_ARRAY || type.arguments.len != 1 || type.arguments[0] != value.element_type) { return INVALID_NET_REF; }
  if (value.count > (usz::max - 1) / 2
   || value.count > usz::max / (usz)NetRef::size) { return INVALID_NET_REF; }
  DeltaNetStage stage;
  {
   if (!stage.init(runtime, value.count + 1)) { return INVALID_NET_REF; }
   defer stage.deinit();
   // The native payload stays packed eight-byte scalars; the graph owns
   // one NetRef per array auxiliary, not one native scalar per element.
   DeltaLeafResult buffer_budget = {
    .nodes = value.count + 1, .ports = value.count * 2 + 1,
    .wires = value.count, .payload_bytes = value.count * (usz)NetRef::size
   };
   if (!stage.precharge_leaf(buffer_budget)) { return INVALID_NET_REF; }
   if (!delta_net_stage_precharge_growth(&stage, buffer_budget.nodes, 0, 0)
    || !runtime.net.nodes.try_reserve(buffer_budget.nodes)
    || !runtime.net.ports.try_reserve(buffer_budget.ports)
    || !runtime.net.wires.try_reserve(buffer_budget.wires)) { return INVALID_NET_REF; }
   node = stage.keep(delta_net_new_agent(
    runtime, ARRAY_AGENT, value.count, (uint)value.type_id, 0, 0, &stage));
   if (node == INVALID_NET_REF) { return node; }
   for (usz i = 0; i < value.count; i++)
   {
    long scalar; ((char*)&scalar)[:8] = value.bytes[i * 8:8];
    NetRef element = stage.keep(delta_net_new_agent(
     runtime, I64_AGENT, 0, (uint)value.element_type, scalar, 0, &stage));
    if (element == INVALID_NET_REF) { return element; }
    connect(runtime.net, delta_net_principal(runtime.net, element), runtime.net.nodes.get_ref(node).agent.practical.auxiliaries[i]);
   }
   stage.committed = true;
  }
  return stage.cleanup_ok ? node : INVALID_NET_REF;
 case HOST_RESOURCE:
  DeltaNetStage resource_stage;
  {
   if (!resource_stage.init(runtime, 1)) { return INVALID_NET_REF; }
   defer resource_stage.deinit();
   DeltaLeafResult resource_budget = {
    .nodes = 1, .ports = 1, .wires = 0, .payload_bytes = 0
   };
   if (!resource_stage.precharge_leaf(resource_budget))
   { return INVALID_NET_REF; }
   node = resource_stage.keep(delta_net_new_agent(
    runtime, NET_CELL_AGENT, 0, (uint)value.type_id, 0, 0, &resource_stage));
   if (node == INVALID_NET_REF) { return node; }
   if (!delta_net_authorize(runtime, node, { .kind = NET_AUTH_RESOURCE, .state = NET_AUTH_LIVE,
    .result_type = value.type_id, .resource_slot = value.resource.slot }))
   {
    return INVALID_NET_REF;
   }
   service.resources[value.resource.slot].leases++;
   resource_stage.committed = true;
  }
  return resource_stage.cleanup_ok ? node : INVALID_NET_REF;
 }
}

fn NetRef DeltaHostService.resource_value(&self, DeltaHostResourceToken token)
{
 if (!self.initialized || self.owner != self || token.slot >= DELTA_HOST_MAX_RESOURCES) { return INVALID_NET_REF; }
 self.mutex.lock();
 defer self.mutex.unlock();
if (!self.resources[token.slot].owner_live) { return INVALID_NET_REF; }
DeltaHostValue value = { .kind = HOST_RESOURCE, .resource = token, .type_id = self.resources[token.slot].type_id };
NetRef node = delta_host_result_node(self, &value);
if (node != INVALID_NET_REF)
{ self.resources[token.slot].owner_live = false; delta_host_release_resource(self, token.slot); }
return node;
}

fn void delta_host_retire(DeltaHostService* service, DeltaHostJob* job)
{
 foreach (&argument : job.call.arguments)
 {
  alloc::free(&allocators::LIBC_ALLOCATOR, argument.bytes);
  if (argument.kind == HOST_RESOURCE) { delta_host_release_resource(service, argument.resource.slot); }
 }
 alloc::free(&allocators::LIBC_ALLOCATOR, job.owned_completion_bytes);
 if (job.owned_completion_resource)
 { delta_host_release_resource(service, job.owned_completion_resource - 1); }
 service.counters.owned_bytes.sub((ulong)job.bytes);
 service.runtime.execution.release_metadata_charge(job.bytes);
service.counters.retired++;
 *job = {};
}

// Quiescent coordinator boundary: snapshot arguments before waking native workers;
// native threads never receive a NetRef or touch graph arenas/type registries.
fn bool DeltaHostService.pump(&self)
{
 if (!self.initialized || self.owner != self || self.stopping) { return false; }
 self.mutex.lock();
 defer self.mutex.unlock();
 if (!delta_host_refresh_types(self))
 { delta_net_fail(self.runtime, "Native boundary type snapshot exceeds its limit"); return false; }
 foreach (&request : self.runtime.effects.requests)
 {
  if (!request.active || self.runtime.net.nodes.contains_ref(request.operation_node)) { continue; }
  request.cancelled = true;
  if (!request.submitted) { *request = {}; self.runtime.effects.request_count--; continue; }
  foreach (&job : self.jobs)
  {
   if (job.state == HOST_JOB_FREE || !delta_host_token_equal(job.request.token, request.token)) { continue; }
   if (!job.cancelled) { job.cancelled = true; self.counters.cancelled++; }
   if (job.state == HOST_JOB_QUEUED) { job.state = HOST_JOB_COMPLETE; }
  }
 }
 bool progress;
 for (;;)
 {
  DeltaHostJob* oldest;
  foreach (&job : self.jobs)
  { if (job.state != HOST_JOB_FREE && (!oldest || job.request.token.sequence < oldest.request.token.sequence)) { oldest = job; } }
  if (!oldest || oldest.state != HOST_JOB_COMPLETE) { break; }
  bool earlier_external;
  foreach (&pending : self.runtime.effects.requests)
  { if (pending.active && pending.token.sequence < oldest.request.token.sequence) { earlier_external = true; break; } }
  if (earlier_external && !self.runtime.failed) { break; }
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
    .service = self };
   bool valid = request.arity <= DELTA_HOST_MAX_ARGUMENTS && request.arity == binding.arity;
   PracticalAgent* operation = &self.runtime.net.nodes.get_ref(request.operation_node).agent.practical;
   mitos::TypeCompatibilityResult operation_valid = delta_host_operation_valid(
    self.runtime, &self.runtime.image.operations[operation.descriptor]
   );
   if (operation_valid != mitos::TypeCompatibilityResult.TYPE_COMPATIBLE
    && (operation_valid == mitos::TypeCompatibilityResult.TYPE_RESOURCE_EXHAUSTED
     || operation_valid == mitos::TypeCompatibilityResult.TYPE_INVALID_METADATA))
   { delta_net_fail(self.runtime, "Native operation type metadata is unavailable", request.span); }
   valid = valid && operation_valid == mitos::TypeCompatibilityResult.TYPE_COMPATIBLE
    && (delta_host_supported_result(self, request.result_type) || binding.contract.resource_result);
   if (valid) { job.call.arguments = job.arguments[:request.arity]; }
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
 foreach (&job : self.jobs)
 {
  if (job.state != HOST_JOB_QUEUED) { continue; }
  if (self.runtime.failed)
  { job.cancelled = true; job.state = HOST_JOB_COMPLETE; self.counters.cancelled++; continue; }
  job.blocked_by_external = false;
  if (job.binding.contract.observation != HOST_PURE)
  {
   foreach (&pending : self.runtime.effects.requests)
   {
    if (pending.active && !pending.submitted && pending.token.sequence < job.request.token.sequence)
    { job.blocked_by_external = true; break; }
   }
  }
 }
 DeltaHostJob* synchronous = delta_host_next_job(self, 0, true);
 if (!self.runtime.failed && synchronous) { delta_host_invoke(self, synchronous); progress = true; }
 self.available.broadcast();
 return progress;
}

fn bool DeltaHostService.has_work(&self)
{
 if (!self.initialized || self.owner != self) { return false; }
 self.mutex.lock();
 defer self.mutex.unlock();
 foreach (&job : self.jobs) { if (job.state != HOST_JOB_FREE) { return true; } }
 return false;
}

fn DeltaHostCounters DeltaHostService.snapshot(&self)
{
 if (self.owner != self) { return {}; }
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
 if (self.owner != self) { return false; }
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
 alloc::free(mem, self.boundary_types);
 self.available.destroy(); self.completed.destroy(); self.mutex.destroy();
 self.runtime.host = null;
 self.initialized = false;
 return true;
}
