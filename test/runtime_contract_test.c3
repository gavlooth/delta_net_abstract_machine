module delta_net_abstract_machine::runtime_contract_test;

import delta_net_abstract_machine;
import delta_net_abstract_machine::mitos;
import delta_net_abstract_machine::mitos_jit;
import delta_net_abstract_machine::mitos_storage;
import libc;
import std::io;
import std::atomic::types;
import std::thread;

struct SuspendHostContext
{
	mitos::EffectId effect;
	mitos::OperationId operation;
	usz argument_count;
	bool expects_i64;
	long expected_i64;
	usz calls;
 DeltaNetRequestToken token;
 usz retains;
 usz releases;
}

fn bool retain_suspend_context(void* context)
{
 SuspendHostContext* state = (SuspendHostContext*)context;
 state.retains++;
 return true;
}

fn void release_suspend_context(void* context)
{
 SuspendHostContext* state = (SuspendHostContext*)context;
 state.releases++;
}


// Callbacks run on native workers; report failures to the main-thread drive assertions.
fn DeltaHostDisposition reject_test_host_call(DeltaHostCall* call, String diagnostic)
{
	if (call != null) call.diagnostic = diagnostic;
	return DELTA_HOST_FAIL;
}

fn DeltaHostDisposition suspend_host(DeltaHostCall* call, void* context)
{
	if (call == null || context == null)
	{
		return reject_test_host_call(call, "suspend_host received a null call or context");
	}
	SuspendHostContext* expected = (SuspendHostContext*)context;
	if (call.abi_major != delta_net_abstract_machine::DELTA_HOST_ABI_MAJOR
		|| call.abi_minor != delta_net_abstract_machine::DELTA_HOST_ABI_MINOR
		|| call.effect != expected.effect
		|| call.operation != expected.operation
		|| call.arguments.len != expected.argument_count)
	{
		return reject_test_host_call(call, "suspend_host received an unexpected call signature");
	}
	if (expected.expects_i64)
	{
		if (call.arguments.len != 1
			|| call.arguments[0].kind != HOST_I64
			|| call.arguments[0].type_id != mitos::TYPE_ID_I64
			|| call.arguments[0].integer != expected.expected_i64)
		{
			return reject_test_host_call(call, "suspend_host received an unexpected I64 argument");
		}
	}
	expected.token = call.token;
	expected.calls++;
	return DELTA_HOST_SUSPEND;
}


struct ReadyHostContext
{
	mitos::EffectId effect;
	mitos::OperationId operation;
	long expected_argument;
	long result;
	usz calls;
}


fn DeltaHostDisposition ready_host(DeltaHostCall* call, void* context)
{
	if (call == null || context == null)
	{
		return reject_test_host_call(call, "ready_host received a null call or context");
	}
	ReadyHostContext* expected = (ReadyHostContext*)context;
	if (call.effect != expected.effect
		|| call.operation != expected.operation
		|| call.arguments.len != 1
		|| call.arguments[0].kind != HOST_I64
		|| call.arguments[0].type_id != mitos::TYPE_ID_I64
		|| call.arguments[0].integer != expected.expected_argument)
	{
		return reject_test_host_call(call, "ready_host received an unexpected signature or I64 argument");
	}
	expected.calls++;
	call.result = {
		.kind = HOST_I64,
		.type_id = mitos::TYPE_ID_I64,
		.integer = expected.result,
	};
	return DELTA_HOST_READY;
}

struct HostResultContext
{
	DeltaHostValue result;
	usz calls;
}

fn DeltaHostDisposition return_configured_host_value(
	DeltaHostCall* call,
	void* context
)
{
	if (call == null || context == null)
	{
		return reject_test_host_call(call, "return_configured_host_value received a null call or context");
	}
	HostResultContext* configured = (HostResultContext*)context;
	configured.calls++;
	call.result = configured.result;
	return DELTA_HOST_READY;
}

struct DeltaSourceOrderContext
{
	usz calls;
	ulong source_order;
	ulong[2] source_orders;
	long result;
}


fn DeltaHostDisposition record_delta_source_order(
	DeltaHostCall* call,
	void* context
)
{
	if (call == null || context == null)
	{
		return reject_test_host_call(call, "record_delta_source_order received a null call or context");
	}
	if (call.arguments.len != 0)
	{
		return reject_test_host_call(call, "record_delta_source_order received unexpected arguments");
	}
	DeltaSourceOrderContext* state = (DeltaSourceOrderContext*)context;
	if (state.calls >= state.source_orders.len)
	{
		return reject_test_host_call(call, "record_delta_source_order received too many calls");
	}
	state.source_orders[state.calls] = call.source_order;
	state.calls++;
	state.source_order = call.source_order;
	call.result = {
		.kind = HOST_I64,
		.type_id = mitos::TYPE_ID_I64,
		.integer = state.result,
	};
	return DELTA_HOST_READY;
}


struct ReplayHostContext
{
	long[4] arguments;
	usz calls;
}


fn DeltaHostDisposition record_replay_host_call(
	DeltaHostCall* call,
	void* context
)
{
	if (call == null || context == null)
	{
		return reject_test_host_call(call, "record_replay_host_call received a null call or context");
	}
	if (call.arguments.len != 1
		|| call.arguments[0].kind != HOST_I64
		|| call.arguments[0].type_id != mitos::TYPE_ID_I64)
	{
		return reject_test_host_call(call, "record_replay_host_call received an unexpected argument type");
	}
	ReplayHostContext* state = (ReplayHostContext*)context;
	if (state.calls >= state.arguments.len)
	{
		return reject_test_host_call(call, "record_replay_host_call received too many calls");
	}
	long argument = call.arguments[0].integer;
	state.arguments[state.calls++] = argument;
	call.result = {
		.kind = HOST_I64,
		.type_id = mitos::TYPE_ID_I64,
		.integer = argument,
	};
	return DELTA_HOST_READY;
}


struct AdversarialHostContext
{
	uint mode;
	usz calls;
}


fn DeltaHostDisposition adversarial_host_call(
	DeltaHostCall* call,
	void* context
)
{
	if (call == null || context == null)
	{
		return reject_test_host_call(call, "adversarial_host_call received a null call or context");
	}
	if (call.arguments.len != 1
		|| call.arguments[0].kind != HOST_STRING
		|| call.arguments[0].type_id != mitos::TYPE_ID_STRING
		|| (String)call.arguments[0].bytes != "payload")
	{
		return reject_test_host_call(call, "adversarial_host_call received an unexpected String argument");
	}
	AdversarialHostContext* state = (AdversarialHostContext*)context;
	state.calls++;
	if (state.mode == 0)
	{
		call.arguments[0].kind = HOST_STRING;
		call.arguments[0].bytes = ((char*)1)[0..1];
		call.result = {
			.kind = HOST_I64,
			.type_id = mitos::TYPE_ID_I64,
			.integer = 42,
		};
		return DELTA_HOST_READY;
	}
	call.diagnostic = state.mode == 1
		? (String)((char*)null)[0..1]
		: (String)((char*)1)[0..(64 * 1024 + 1)];
	return DELTA_HOST_FAIL;
}


fn ulong test_u64_le(char[] bytes, usz offset)
{
	assert(offset <= bytes.len && bytes.len - offset >= 8);
	ulong value = 0;
	for (usz index = 0; index < 8; index++)
	{
		value |= (ulong)bytes[offset + index] << (uint)(index * 8);
	}
	return value;
}


fn void test_write_u32_le(char[] bytes, usz offset, uint value)
{
	assert(offset <= bytes.len && bytes.len - offset >= 4);
	for (usz index = 0; index < 4; index++)
	{
		bytes[offset + index] = (char)((value >> (uint)(index * 8)) & 0xff);
	}
}


fn void test_write_u64_le(char[] bytes, usz offset, ulong value)
{
	assert(offset <= bytes.len && bytes.len - offset >= 8);
	for (usz index = 0; index < 8; index++)
	{
		bytes[offset + index] =
			(char)((value >> (uint)(index * 8)) & 0xff);
	}
}


fn bool test_u32_le_equals(char[] bytes, usz offset, uint value)
{
	if (offset > bytes.len || bytes.len - offset < 4) { return false; }
	for (usz index = 0; index < 4; index++)
	{
		if (bytes[offset + index]
			!= (char)((value >> (uint)(index * 8)) & 0xff))
		{
			return false;
		}
	}
	return true;
}


fn void require_suspension(mitos::DeltaProgram* program)
{
	program.feature_manifest.required |= mitos::DELTA_FEATURE_SUSPENSION;
	program.feature_manifest.optional &= ~mitos::DELTA_FEATURE_SUSPENSION;
}
fn String unique_aot_test_path(char[] buffer, String role)
{
	ulong identity = mitos::new_runtime_identity();
	assert(identity != 0);
	return (String)io::bprintf(
		buffer, "/tmp/mitos-runtime-contract-%s-%d.aot", role, (long)identity
	)!!;
}

fn void reserve_aot_test_path(String path)
{
	CFile reserved = libc::fopen(path.zstr_tcopy(), "wx");
	assert(reserved != null);
	assert(libc::fclose(reserved) == 0);
}

fn void assert_compiled_net_result(mitos::DeltaProgram* metadata,
 DeltaExecutableImage* image, String expected)
{
 int[3] workers = { 1, 0, 4 };
 foreach (count : workers)
 {
  for (usz mode = 0; mode < 2; mode++)
  {
   DeltaNetExecution execution;
   assert(execution.init(metadata, image, mem));
   defer execution.deinit();
   execution.config.workers = (uint)count;
   mitos_jit::NetNativeContext native;
   if (mode)
   {
    assert(native.init(&execution.runtime, mem));
    execution.config.leaf = &mitos_jit::delta_net_native_rewrite;
    execution.config.trusted_leaf = &mitos_jit::delta_net_native_rewrite;
    execution.config.prepare_leaf = &mitos_jit::delta_net_native_prepare;
    execution.config.trusted_prepare = &mitos_jit::delta_net_native_prepare;
    execution.config.leaf_context = &native;
   }
   defer { if (mode) native.deinit(); }
   assert(execution.drive() == DELTA_REDUCTION_DONE);
   assert(execution.formatted == expected);
  }
 }
}

fn void assert_net_and_native_result(String source, String expected)
{
 MitosParseResult parsed = mitos::parse_program(source, mem);
 defer parsed.deinit();
 assert(parsed.ok());
 DeltaProgramBuildResult lowered = mitos::lower_delta_program(&parsed.program, mem);
 defer lowered.deinit();
 assert(lowered.ok());
 DeltaNetCompileResult compiled = delta_net_abstract_machine::compile_delta_nets(&lowered.program, &parsed.program, mem);
 defer compiled.deinit();
 assert(compiled.ok());
 assert_compiled_net_result(&lowered.program, &compiled.image, expected);
}

fn void assert_net_and_native_failure(String source)
{
 MitosParseResult parsed = mitos::parse_program(source, mem);
 defer parsed.deinit();
 assert(parsed.ok());
 DeltaProgramBuildResult lowered = mitos::lower_delta_program(&parsed.program, mem);
 defer lowered.deinit();
 assert(lowered.ok());
 DeltaNetCompileResult compiled = delta_net_abstract_machine::compile_delta_nets(&lowered.program, &parsed.program, mem);
 defer compiled.deinit();
 assert(compiled.ok());
 for (usz mode = 0; mode < 2; mode++)
 {
  DeltaNetExecution execution;
  assert(execution.init(&lowered.program, &compiled.image, mem));
  defer execution.deinit();
  execution.config.workers = 2;
  mitos_jit::NetNativeContext native;
  if (mode)
  {
   assert(native.init(&execution.runtime, mem));
   execution.config.leaf = &mitos_jit::delta_net_native_rewrite;
   execution.config.trusted_leaf = &mitos_jit::delta_net_native_rewrite;
   execution.config.prepare_leaf = &mitos_jit::delta_net_native_prepare;
   execution.config.trusted_prepare = &mitos_jit::delta_net_native_prepare;
   execution.config.leaf_context = &native;
  }
  defer { if (mode) native.deinit(); }
  assert(execution.drive() == DELTA_REDUCTION_RULE_ERROR);
  assert(execution.runtime.failed);
  assert(execution.runtime.diagnostic.message.len > 0);
 }
}

fn void assert_net_failure(String source, int workers = 2)
{
 MitosParseResult parsed = mitos::parse_program(source, mem);
 defer parsed.deinit();
 assert(parsed.ok());
 DeltaProgramBuildResult lowered = mitos::lower_delta_program(&parsed.program, mem);
 defer lowered.deinit();
 assert(lowered.ok());
 DeltaNetCompileResult compiled = delta_net_abstract_machine::compile_delta_nets(&lowered.program, &parsed.program, mem);
 defer compiled.deinit();
 assert(compiled.ok());
 DeltaNetExecution execution;
 assert(execution.init(&lowered.program, &compiled.image, mem));
 defer execution.deinit();
 execution.config.workers = (uint)workers;
 assert(execution.drive() == DELTA_REDUCTION_RULE_ERROR);
 assert(execution.runtime.failed);
 assert(execution.runtime.diagnostic.message.len > 0);
}


fn void canonical_identity_and_effect_rows_are_structural() @test
{
	ModuleKey owner = mitos::default_module_key(mem);
	defer owner.deinit(mem);
	SymbolKey first = mitos::symbol_key(&owner, SYMBOL_GENERIC, "apply", 1, "", mem);
	defer first.deinit(mem);
	SymbolKey second = mitos::clone_symbol_key(&first, mem);
	defer second.deinit(mem);
	assert(mitos::symbol_key_equal(&first, &second));

	EffectId[4] unordered = { (EffectId)3, (EffectId)1, (EffectId)3, (EffectId)2 };
	SymbolKey tail = mitos::symbol_key(&owner, SYMBOL_EFFECT_ROW_TAIL, "E", 0, "", mem);
	defer tail.deinit(mem);
	ResolvedEffectRow row = mitos::normalize_effect_row(unordered[..], &tail, mem);
	defer row.deinit(mem);
	assert(row.required.len == 3);
	assert(row.required[0] == (EffectId)1
		&& row.required[1] == (EffectId)2
		&& row.required[2] == (EffectId)3);
	assert(row.has_tail && mitos::symbol_key_equal(&row.tail, &tail));
	assert(mitos::resolved_effect_row_is_canonical(&row));
	SymbolKey other_tail = mitos::symbol_key(
		&owner, SYMBOL_EFFECT_ROW_TAIL, "F", 0, "", mem
	);
	defer other_tail.deinit(mem);
	EffectId[] no_effects = { };
	ResolvedEffectRow other_row = mitos::normalize_effect_row(no_effects, &other_tail, mem);
	defer other_row.deinit(mem);
	assert(!mitos::resolved_effect_row_satisfies(&row, &other_row));
	SymbolKey wrong_kind = mitos::symbol_key(
		&owner, SYMBOL_GENERIC, "E", 0, "", mem
	);
	defer wrong_kind.deinit(mem);
	ResolvedEffectRow invalid_tail = mitos::normalize_effect_row(
		no_effects, &wrong_kind, mem
	);
	defer invalid_tail.deinit(mem);
	assert(!mitos::resolved_effect_row_is_canonical(&invalid_tail));

	EffectId[1] state_effect = { (EffectId)1 };
	EffectId[1] io_effect = { (EffectId)2 };
	ResolvedEffectRow state_row = mitos::normalize_effect_row(
		state_effect[..], &tail, mem
	);
	defer state_row.deinit(mem);
	ResolvedEffectRow io_row = mitos::normalize_effect_row(
		io_effect[..], &tail, mem
	);
	defer io_row.deinit(mem);
	ResolvedEffectRow identical_state_row = mitos::normalize_effect_row(
		state_effect[..], &tail, mem
	);
	defer identical_state_row.deinit(mem);
	assert(!mitos::resolved_effect_row_satisfies(&state_row, &io_row));
	assert(mitos::resolved_effect_row_satisfies(
		&state_row, &identical_state_row
	));
}


fn void invalid_function_effect_row_tail_rejects_before_interning() @test
{
	MitosParseResult parsed = mitos::parse_program(
		"main():\n  1\nend\n", mem
	);
	defer parsed.deinit();
	assert(parsed.ok());
	TypeRegistryBuildResult types =
		mitos::build_type_registry(&parsed.program, mem);
	defer types.deinit();
	assert(types.ok());
	EffectRegistryBuildResult effects = mitos::build_effect_registry(
		&parsed.program, &types.registry, mem
	);
	defer effects.deinit();
	assert(effects.ok());

	ModuleKey owner = mitos::default_module_key(mem);
	defer owner.deinit(mem);
	SymbolKey wrong_tail = mitos::symbol_key(
		&owner, SYMBOL_GENERIC, "Tail", 0, "", mem
	);
	defer wrong_tail.deinit(mem);
	ResolvedEffectRow invalid = {
		.has_tail = true,
		.tail = wrong_tail,
	};
	mitos::TypeId[] parameters = { };
	mitos::TypeId result = mitos::TYPE_ID_INVALID;
	usz descriptor_count = (usz)types.registry.descriptors.len();
	ulong epoch = types.registry.epoch;
	mitos::MitosDiagnostic diagnostic;
	assert(!mitos::intern_function_type(
		&types.registry,
		&effects.registry,
		parameters,
		mitos::TYPE_ID_I64,
		&invalid,
		&result,
		&diagnostic
	));
	defer diagnostic.deinit();
	assert(diagnostic.message
		== "function signature contains a noncanonical effect-row tail");
	assert(result == mitos::TYPE_ID_INVALID);
	assert((usz)types.registry.descriptors.len() == descriptor_count);
	assert(types.registry.epoch == epoch);
}

fn LayoutDescriptor test_layout(ModuleKey* owner, String name, CopyPolicy policy)
{
	SymbolKey key = mitos::symbol_key(owner, SYMBOL_TYPE, name, 0, "", mem);
	return {
		.kind = LAYOUT_SEQUENCE,
		.copy_policy = policy,
		.sized = false,
		.size = 0,
		.alignment = 8,
		.stride = 0,
		.stable_key = key,
	};
}

fn bool quota_accepts_second_layout(
	usz quota,
	LayoutDescriptor* seed,
	LayoutDescriptor* candidate
)
{
	StorageRuntime runtime;
	runtime.init(mem, 2, 8, quota);
	defer runtime.free();
	if (runtime.control_coordinate == 0) return false;
	if (mitos_storage::register_layout(
		&runtime, (TypeId)1, seed
	).error != STORAGE_OK) return false;
	return mitos_storage::register_layout(
		&runtime, (TypeId)2, candidate
	).error == STORAGE_OK;
}

fn void storage_views_freeze_and_copy_policies_are_generation_safe() @test
{
	StorageRuntime runtime;
	runtime.init(mem, 16, 32, 1024 * 1024);
	defer runtime.free();
	ModuleKey owner = mitos::core_module_key(mem);
	defer owner.deinit(mem);

	LayoutDescriptor shared_layout = test_layout(&owner, "SharedWords", COPY_SHARED_IMMUTABLE);
	defer shared_layout.deinit(mem);
	LayoutHandleResult shared_registered = mitos_storage::register_layout(&runtime, (TypeId)1, &shared_layout);
	assert(shared_registered.error == STORAGE_OK);
	char[16] shared_bytes;
	foreach (index, &byte : shared_bytes) *byte = (char)index;
	StorageHandleResult shared = mitos_storage::allocate_shared_bytes(
		&runtime, shared_registered.handle, shared_bytes[..], 8, 8, 8
	);
	assert(shared.error == STORAGE_OK);
	StorageHandleResult shared_copy = mitos_storage::replicate(&runtime, shared.handle);
	assert(shared_copy.error == STORAGE_OK && shared_copy.handle != shared.handle);
	StorageMetadata shared_metadata;
	assert(mitos_storage::storage_metadata(
		&runtime, shared.handle, &shared_metadata
	) == STORAGE_OK);
	assert(shared_metadata.owner_count == 2);
	assert(mitos_storage::release(&runtime, shared.handle) == STORAGE_OK);
	assert(mitos_storage::storage_metadata(
		&runtime, shared.handle, null
	) == STORAGE_INVALID_HANDLE);
	assert(mitos_storage::storage_metadata(
		&runtime, shared_copy.handle, &shared_metadata
	) == STORAGE_OK);
	assert(shared_metadata.owner_count == 1);
	assert(mitos_storage::release(&runtime, shared_copy.handle) == STORAGE_OK);

	LayoutDescriptor affine_layout = test_layout(&owner, "AffineWords", COPY_AFFINE);
	defer affine_layout.deinit(mem);
	LayoutHandleResult affine_registered = mitos_storage::register_layout(&runtime, (TypeId)2, &affine_layout);
	assert(affine_registered.error == STORAGE_OK);
	StorageHandleResult affine = mitos_storage::allocate_affine_bytes(
		&runtime, affine_registered.handle, 16, 8, 8, 8
	);
	assert(affine.error == STORAGE_OK);
	assert(mitos_storage::replicate(&runtime, affine.handle).error == STORAGE_POLICY_VIOLATION);
	StorageViewResult affine_view = mitos_storage::view(&runtime, affine.handle, 0, 2, 8, 8);
	assert(affine_view.error == STORAGE_OK);
	char[8] word;
	foreach (&byte : word) *byte = 0;
	word[0] = 42;
	assert(mitos_storage::store(&runtime, &affine_view.view, 1, word[..]) == STORAGE_OK);
	char[8] loaded;
	assert(mitos_storage::load(&runtime, &affine_view.view, 1, loaded[..]) == STORAGE_OK);
	assert(loaded[0] == 42);
	assert(mitos_storage::freeze(&runtime, affine.handle).error == STORAGE_BUSY);
	assert(mitos_storage::close_view(&runtime, &affine_view.view) == STORAGE_OK);
	assert(mitos_storage::load(
		&runtime, &affine_view.view, 1, loaded[..]
	) == STORAGE_STALE_VIEW);
	StorageHandleResult frozen = mitos_storage::freeze(&runtime, affine.handle);
	assert(frozen.error == STORAGE_OK);
	assert(mitos_storage::replicate(
		&runtime, affine.handle
	).error == STORAGE_INVALID_HANDLE);
	StorageHandleResult frozen_copy = mitos_storage::replicate(&runtime, frozen.handle);
	assert(frozen_copy.error == STORAGE_OK);
	assert(mitos_storage::release(&runtime, frozen.handle) == STORAGE_OK);
	assert(mitos_storage::release(&runtime, frozen_copy.handle) == STORAGE_OK);
	StorageRuntime isolated;
	isolated.init(mem, 16, 32, 1024 * 1024);
	defer isolated.free();
	LayoutDescriptor isolated_layout = test_layout(
		&owner, "IsolatedWords", COPY_SHARED_IMMUTABLE
	);
	defer isolated_layout.deinit(mem);
	LayoutHandleResult isolated_registered = mitos_storage::register_layout(
		&isolated, (TypeId)1, &isolated_layout
	);
	assert(isolated_registered.error == STORAGE_OK);
	StorageHandleResult isolated_storage = mitos_storage::allocate_shared_bytes(
		&isolated, isolated_registered.handle, shared_bytes[..], 8, 8, 8
	);
	assert(isolated_storage.error == STORAGE_OK);
	assert(mitos_storage::allocate_shared_bytes(
		&runtime, isolated_registered.handle, shared_bytes[..], 8, 8, 8
	).error == STORAGE_INVALID_LAYOUT);
	assert(mitos_storage::storage_metadata(
		&runtime, isolated_storage.handle, null
	) == STORAGE_INVALID_HANDLE);
	assert(mitos_storage::release(&isolated, isolated_storage.handle) == STORAGE_OK);
}


fn void storage_quota_and_recycled_runtime_aliases_fail_closed() @test
{
	ModuleKey owner = mitos::core_module_key(mem);
	defer owner.deinit(mem);
	LayoutDescriptor layout = test_layout(&owner, "QuotaWords", COPY_SHARED_IMMUTABLE);
	defer layout.deinit(mem);
	char[16] bytes;
	foreach (&byte : bytes) *byte = 0;

	StorageRuntime runtime;
	runtime.init(mem, 8, 3, 1024 * 1024);
	StorageRuntime stale_runtime = runtime;
	LayoutHandleResult registered = mitos_storage::register_layout(
		&runtime, (TypeId)1, &layout
	);
	assert(registered.error == STORAGE_OK);
	StorageHandleResult original = mitos_storage::allocate_shared_bytes(
		&runtime, registered.handle, bytes[..], 8, 8, 8
	);
	assert(original.error == STORAGE_OK);
	StorageHandleResult replica = mitos_storage::replicate(&runtime, original.handle);
	assert(replica.error == STORAGE_OK);
	assert(mitos_storage::replicate(
		&runtime, original.handle
	).error == STORAGE_LIMIT);
	assert(mitos_storage::view(
		&runtime, original.handle, 0, 2, 8, 8
	).error == STORAGE_LIMIT);
	assert(mitos_storage::release(&runtime, replica.handle) == STORAGE_OK);
	StorageViewResult view = mitos_storage::view(
		&runtime, original.handle, 0, 2, 8, 8
	);
	assert(view.error == STORAGE_OK);
	assert(mitos_storage::close_view(&runtime, &view.view) == STORAGE_OK);
	assert(mitos_storage::release(&runtime, original.handle) == STORAGE_OK);
	runtime.free();

	StorageRuntime recycled;
	recycled.init(mem, 8, 3, 1024 * 1024);
	defer recycled.free();
	assert(recycled.control_coordinate != 0 && recycled.identity != 0);
	assert(recycled.control_coordinate != stale_runtime.control_coordinate);
	assert((recycled.control_coordinate & 4_095UL)
		== (stale_runtime.control_coordinate & 4_095UL));
	assert(mitos_storage::register_layout(
		&stale_runtime, (TypeId)1, &layout
	).error == STORAGE_NOT_INITIALIZED);
	StorageRuntime forged_generation = recycled;
	forged_generation.control_coordinate = stale_runtime.control_coordinate;
	assert(mitos_storage::register_layout(
		&forged_generation, (TypeId)1, &layout
	).error == STORAGE_NOT_INITIALIZED);
	StorageRuntime forged_identity = recycled;
	forged_identity.identity = recycled.identity == 1 ? 2 : 1;
	assert(mitos_storage::register_layout(
		&forged_identity, (TypeId)1, &layout
	).error == STORAGE_NOT_INITIALIZED);
	forged_generation.free();
	forged_identity.free();
	stale_runtime.free();
	assert(stale_runtime.control_coordinate == 0 && stale_runtime.identity == 0);
	LayoutHandleResult after_stale_free = mitos_storage::register_layout(
		&recycled, (TypeId)1, &layout
	);
	assert(after_stale_free.error == STORAGE_OK);
}

fn void external_effect_suspension_is_affine_and_runtime_local() @test
{
	String source = `effect IO:
  wait() of I64
end

main():
  IO.wait()
end
`;
	MitosParseResult parsed = mitos::parse_program(source, mem);
	defer parsed.deinit();
	assert(parsed.ok());
	DeltaProgramBuildResult lowered = mitos::lower_delta_program(&parsed.program, mem);
	defer lowered.deinit();
	assert(lowered.ok());
	require_suspension(&lowered.program);
	assert(lowered.program.effects.operations.len == 1);
	SuspendHostContext expected_call = {
		.effect = lowered.program.effects.operations[0].effect,
		.operation = lowered.program.effects.operations[0].id,
		.argument_count = 0,
	};

 DeltaNetCompileResult compiled = delta_net_abstract_machine::compile_delta_nets(&lowered.program, &parsed.program, mem);
 defer compiled.deinit();
 assert(compiled.ok());
 DeltaNetExecution execution;
 assert(execution.init(&lowered.program, &compiled.image, mem));
 defer execution.deinit();
 DeltaHostContract contract = { .callbacks = HOST_COMPLETION_CALLBACK, .lifetime = HOST_RETAINED_COMPLETION };
 assert(!execution.host.register_handler(0, &suspend_host, contract, &expected_call, null, null,
  delta_net_abstract_machine::DELTA_HOST_ABI_MAJOR + 1, delta_net_abstract_machine::DELTA_HOST_ABI_MINOR));
 assert(!execution.host.register_handler(0, &suspend_host, contract, &expected_call, null, null,
  delta_net_abstract_machine::DELTA_HOST_ABI_MAJOR, delta_net_abstract_machine::DELTA_HOST_ABI_MINOR + 1));
 assert(!execution.host.register_handler(1, &suspend_host, contract, &expected_call));
 assert(execution.host.register_handler(0, &suspend_host, contract, &expected_call));
 assert(execution.drive() == DELTA_REDUCTION_BLOCKED);
 assert(expected_call.calls == 1);
 DeltaNetRequestToken token = expected_call.token;
 DeltaHostValue value = { .kind = HOST_I64, .type_id = mitos::TYPE_ID_I64, .integer = 42 };
 DeltaHostValue malformed = { .kind = HOST_BOOL, .type_id = mitos::TYPE_ID_I64, .boolean = true };
 assert(!execution.host.complete(token, malformed));
 DeltaNetRequestToken forged = token;
 forged.low ^= 1;
 assert(!execution.host.complete(forged, value));
 assert(!execution.host.cancel(forged));
 DeltaNetExecution isolated;
 assert(isolated.init(&lowered.program, &compiled.image, mem));
 defer isolated.deinit();
 assert(!isolated.host.complete(token, value));
 assert(!isolated.host.cancel(token));
 assert(execution.host.complete(token, value));
 assert(!execution.host.complete(token, value));
 assert(execution.drive() == DELTA_REDUCTION_DONE);
 assert(execution.formatted == "42");
 assert(expected_call.calls == 1);
 assert(!execution.host.cancel(token));
 assert(!execution.host.complete(token, value));

 SuspendHostContext cancelled = { .effect = expected_call.effect, .operation = expected_call.operation };
 DeltaNetExecution cancellable;
 assert(cancellable.init(&lowered.program, &compiled.image, mem));
 assert(cancellable.host.register_handler(0, &suspend_host, contract, &cancelled,
  &retain_suspend_context, &release_suspend_context));
 assert(cancellable.drive() == DELTA_REDUCTION_BLOCKED);
 assert(cancelled.calls == 1 && cancelled.retains == 1 && cancelled.releases == 0);
 assert(cancellable.host.cancel(cancelled.token));
 assert(!cancellable.host.cancel(cancelled.token));
 assert(!cancellable.host.complete(cancelled.token, value));
 assert(!cancellable.deinit());
 assert(cancelled.releases == 0);
 assert(cancellable.host.acknowledge_cancel(cancelled.token));
 assert(!cancellable.host.acknowledge_cancel(cancelled.token));
 assert(cancellable.deinit());
 assert(cancelled.releases == 1);
}

fn void registry_index_handles_recover_from_forgery_and_recycling() @test
{
	String source = `type Box:
  value of I64
end
effect Reader:
  read() of I64
end
main():
  0
end
`;
	MitosParseResult parsed = mitos::parse_program(source, mem);
	defer parsed.deinit();
	assert(parsed.ok());
	TypeRegistryBuildResult types = mitos::build_type_registry(&parsed.program, mem);
	defer types.deinit();
	assert(types.ok());
	assert(mitos::find_type(&types.registry, "Box") != mitos::TYPE_ID_INVALID);

	TypeRegistryIndexHandle stale_type = types.registry.runtime_indexes;
	types.registry.runtime_indexes.slot = 4_097;
	assert(mitos::find_type(&types.registry, "Box") != mitos::TYPE_ID_INVALID);
	TypeRegistryIndexHandle recycled_type = types.registry.runtime_indexes;
	assert(recycled_type.slot == stale_type.slot);
	assert(recycled_type.generation != stale_type.generation);
	types.registry.runtime_indexes.generation =
		recycled_type.generation == 1 ? 2 : 1;
	assert(mitos::find_type(&types.registry, "Box") != mitos::TYPE_ID_INVALID);
	types.registry.runtime_indexes.identity =
		types.registry.runtime_indexes.identity == 1 ? 2 : 1;
	assert(mitos::find_type(&types.registry, "Box") != mitos::TYPE_ID_INVALID);
	types.registry.runtime_indexes = stale_type;
	assert(mitos::find_type(&types.registry, "Box") != mitos::TYPE_ID_INVALID);
	assert(types.registry.runtime_indexes.generation != stale_type.generation);

	TypeRegistryBuildResult other_types = mitos::build_type_registry(
		&parsed.program, mem
	);
	defer other_types.deinit();
	assert(other_types.ok());
	types.registry.runtime_indexes = other_types.registry.runtime_indexes;
	assert(mitos::find_type(&types.registry, "Box") != mitos::TYPE_ID_INVALID);
	assert(mitos::find_type(
		&other_types.registry, "Box"
	) != mitos::TYPE_ID_INVALID);

	EffectRegistryBuildResult effects = mitos::build_effect_registry(
		&parsed.program, &types.registry, mem
	);
	defer effects.deinit();
	assert(effects.ok());
	assert(mitos::find_effect(&effects.registry, "Reader") != mitos::EFFECT_ID_INVALID);
	EffectRegistryIndexHandle stale_effect = effects.registry.index_state;
	effects.registry.index_state.slot = 4_097;
	assert(mitos::find_effect(
		&effects.registry, "Reader"
	) != mitos::EFFECT_ID_INVALID);
	EffectRegistryIndexHandle recycled_effect = effects.registry.index_state;
	assert(recycled_effect.slot == stale_effect.slot);
	assert(recycled_effect.generation != stale_effect.generation);
	effects.registry.index_state.generation =
		recycled_effect.generation == 1 ? 2 : 1;
	assert(mitos::find_effect(
		&effects.registry, "Reader"
	) != mitos::EFFECT_ID_INVALID);
	effects.registry.index_state.identity =
		effects.registry.index_state.identity == 1 ? 2 : 1;
	assert(mitos::find_effect(
		&effects.registry, "Reader"
	) != mitos::EFFECT_ID_INVALID);
	effects.registry.index_state = stale_effect;
	assert(mitos::find_effect(
		&effects.registry, "Reader"
	) != mitos::EFFECT_ID_INVALID);
	assert(effects.registry.index_state.generation != stale_effect.generation);
	EffectRegistryBuildResult other_effects = mitos::build_effect_registry(
		&parsed.program, &other_types.registry, mem
	);
	defer other_effects.deinit();
	assert(other_effects.ok());
	effects.registry.index_state = other_effects.registry.index_state;
	assert(mitos::find_effect(
		&effects.registry, "Reader"
	) != mitos::EFFECT_ID_INVALID);
	assert(mitos::find_effect(
		&other_effects.registry, "Reader"
	) != mitos::EFFECT_ID_INVALID);
}


fn void suspended_first_argument_is_borrowed_and_released() @test
{
	String source = `effect IO:
  wait(value of I64) of I64
end
main():
  IO.wait(41)
end
`;
	MitosParseResult parsed = mitos::parse_program(source, mem);
	defer parsed.deinit();
	assert(parsed.ok());
	DeltaProgramBuildResult lowered = mitos::lower_delta_program(&parsed.program, mem);
	defer lowered.deinit();
	assert(lowered.ok());
	require_suspension(&lowered.program);
	assert(lowered.program.effects.operations.len == 1);
	SuspendHostContext expected = {
		.effect = lowered.program.effects.operations[0].effect,
		.operation = lowered.program.effects.operations[0].id,
		.argument_count = 1,
		.expects_i64 = true,
		.expected_i64 = 41,
	};
 DeltaNetCompileResult compiled = delta_net_abstract_machine::compile_delta_nets(&lowered.program, &parsed.program, mem);
 defer compiled.deinit();
 assert(compiled.ok());
 DeltaNetExecution execution;
 assert(execution.init(&lowered.program, &compiled.image, mem));
 assert(execution.host.register_handler(0, &suspend_host,
  { .callbacks = HOST_COMPLETION_CALLBACK, .lifetime = HOST_RETAINED_COMPLETION }, &expected));
 assert(execution.drive() == DELTA_REDUCTION_BLOCKED);
 assert(expected.calls == 1);
 assert(execution.host.cancel(expected.token));
 assert(execution.host.acknowledge_cancel(expected.token));
 assert(execution.deinit());
}

fn void recursive_generic_layouts_terminate_as_unsized() @test
{
	String source = `type Self of T:
  next of Self of T
end
type Left of T:
  right of Right of T
end
type Right of T:
  left of Left of T
end
main():
  1
end
`;
	MitosParseResult parsed = mitos::parse_program(source, mem);
	defer parsed.deinit();
	assert(parsed.ok());
	TypeRegistryBuildResult types = mitos::build_type_registry(&parsed.program, mem);
	defer types.deinit();
	assert(types.ok());
	String[2] names = { "Self", "Left" };
	mitos::TypeId[1] arguments = { mitos::TYPE_ID_I64 };
	foreach (name : names)
	{
		mitos::TypeId constructor = mitos::find_type(&types.registry, name);
		assert(constructor != mitos::TYPE_ID_INVALID);
		mitos::TypeId instance = mitos::TYPE_ID_INVALID;
		assert(mitos::intern_type(
			&types.registry, constructor, arguments[..], &instance
		));
		mitos::TypeDescriptor* descriptor = mitos::type_descriptor(
			&types.registry, instance
		);
		assert(descriptor != null);
		assert(descriptor.layout.kind == mitos::LayoutKind.LAYOUT_UNSIZED);
		assert(!descriptor.layout.sized);
		assert(descriptor.layout.size == 0);
		assert(descriptor.layout.alignment == 1);
		mitos::TypeId repeated = mitos::TYPE_ID_INVALID;
		assert(mitos::intern_type(
			&types.registry, constructor, arguments[..], &repeated
		));
		assert(repeated == instance);
	}
}

fn void repeated_effect_calls_charge_only_unique_reverse_edges() @test
{
	String[2] sources = {
		`effect Reader:
  read() of I64
end
leaf():
  Reader.read()
end
repeat():
  first := leaf()
  second := leaf()
  third := leaf()
  first + second + third
end
main():
  handle repeat():
    Reader.read(): resume(1)
    return(value of I64): value
  end
end
`,
		`effect Reader:
  read() of I64
end
leaf1():
  Reader.read()
end
leaf2():
  Reader.read()
end
leaf3():
  Reader.read()
end
repeat():
  first := leaf1()
  second := leaf2()
  third := leaf3()
  first + second + third
end
main():
  handle repeat():
    Reader.read(): resume(1)
    return(value of I64): value
  end
end
`,
	};
	usz[2] steps;
	foreach (index, source : sources)
	{
		MitosParseResult parsed = mitos::parse_program(source, mem);
		assert(parsed.ok());
		TypeRegistryBuildResult types =
			mitos::build_type_registry(&parsed.program, mem);
		assert(types.ok());
		EffectRegistryBuildResult effects = mitos::build_effect_registry(
			&parsed.program, &types.registry, mem
		);
		assert(effects.ok());
		EffectAnalysis analysis = mitos::infer_effect_rows(
			&parsed.program, &effects.registry, &types.registry, mem
		);
		assert(analysis.ok());
		steps[index] = analysis.inference_steps;
		analysis.deinit();
		effects.deinit();
		types.deinit();
		parsed.deinit();
	}
	assert(steps[0] < steps[1]);

	foreach (index, source : sources)
	{
		MitosParseResult parsed = mitos::parse_program(source, mem);
		assert(parsed.ok());
		TypeRegistryBuildResult types =
			mitos::build_type_registry(&parsed.program, mem);
		assert(types.ok());
		EffectRegistryBuildResult effects = mitos::build_effect_registry(
			&parsed.program, &types.registry, mem
		);
		assert(effects.ok());
		EffectAnalysis bounded = mitos::infer_effect_rows(
			&parsed.program, &effects.registry, &types.registry, mem, steps[0]
		);
		assert(bounded.ok() == (index == 0));
		if (index)
		{
			assert(bounded.diagnostics.len == 1);
			assert(bounded.diagnostics[0].message
				== "effect-row inference exceeded its bounded graph-work budget");
		}
		bounded.deinit();
		effects.deinit();
		types.deinit();
		parsed.deinit();
	}
}

fn void unused_and_ready_console_programs_execute() @test
{
	String[2] sources = {
		`effect Console:
  print(value of String) of Unit
end
main():
  42
end
`,
		`effect Console:
  print(value of String) of Unit
end
main():
  Console.print("")
end
`,
	};
	foreach (index, source : sources)
	{
		assert_net_and_native_result(source, index ? "()" : "42");
	}
}


fn void bound_effectful_closure_preserves_lexical_handler() @test
{
	String source = `effect Reader:
  read() of I64
end

main():
  f := do() of I64 effect Reader:
    Reader.read()
  end
  handle f():
    Reader.read(): resume(42)
    return(value of I64): value
  end
end
`;
	assert_net_and_native_result(source, "42");
}

fn void returned_and_stored_effectful_closures_preserve_handlers() @test
{
	String[2] programs = {
		`effect Reader:
  read() of I64
end
make():
  do() of I64 effect Reader:
    Reader.read()
  end
end
main():
  f := make()
  handle f():
    Reader.read(): resume(42)
    return(value of I64): value
  end
end
`,
		`effect Reader:
  read() of I64
end
enum Holder:
  Holder(value)
end
main():
  holder := Holder(do() of I64 effect Reader:
    Reader.read()
  end)
  match holder:
    Holder(f):
      handle f():
        Reader.read(): resume(42)
        return(value of I64): value
      end
  end
end
`
	};
	foreach (source : programs) assert_net_and_native_result(source, "42");
}

fn void dynamic_effectful_closures_preserve_selected_handler() @test
{
	String source = `enum Choice:
  A
  B
end
effect Pick:
  choose() of Choice
end
effect Reader:
  read() of I64
end
main():
  choice := handle Pick.choose():
    Pick.choose(): resume(A())
    return(value of Choice): value
  end
  f := match choice:
    A:
      do() of I64 effect Reader:
        Reader.read()
      end
    B:
      do() of I64 effect Reader:
        Reader.read() + 1
      end
  end
  handle f():
    Reader.read(): resume(42)
    return(value of I64): value
  end
end
`;
	assert_net_and_native_result(source, "42");
}
fn void same_lambda_preserves_distinct_captures() @test
{
	String source = `enum Choice:
  A
  B
end
effect Pick:
  choose() of Choice
end
effect Reader:
  read() of I64
end
make(offset of I64):
  do() of I64 effect Reader:
    Reader.read() + offset
  end
end
main():
  choice := handle Pick.choose():
    Pick.choose(): resume(A())
    return(value of Choice): value
  end
  f := match choice:
    A: make(0)
    B: make(1)
  end
  handle f():
    Reader.read(): resume(42)
    return(value of I64): value
  end
end
`;
	assert_net_and_native_result(source, "42");
}

fn void returned_lazy_closure_preserves_captured_value() @test
{
	String source = `make(value of I64):
  do() of I64:
    value
  end
end
main():
  f := make(42)
  f()
end
`;
	assert_net_and_native_result(source, "42");
}


fn void alternate_match_arm_lazy_closure_preserves_selected_value() @test
{
	String source = `enum Choice:
  A
  B
end
main():
  f := match B():
    A:
      do() of I64:
        41
      end
    B:
      do() of I64:
        42
      end
  end
  f()
end
`;
	assert_net_and_native_result(source, "42");
}


fn void handler_request_closures_preserve_dynamic_provenance() @test
{
	String singleton = `effect Reader:
  read() of I64
end
effect Relay:
  invoke(f of Function) of I64
end
main():
  handle handle Relay.invoke(do() of I64 effect Reader:
    Reader.read()
  end):
    Relay.invoke(g of Function): g()
    return(value of I64): value
  end:
    Reader.read(): resume(42)
    return(value of I64): value
  end
end
`;
	String distinct = `enum Choice:
  A
  B
end
effect Pick:
  choose() of Choice
end
effect Reader:
  read() of I64
end
effect Relay:
  invoke(f of Function) of I64
end
main():
  choice := handle Pick.choose():
    Pick.choose(): resume(A())
    return(value of Choice): value
  end
  handle handle Relay.invoke(match choice:
    A:
      do() of I64 effect Reader:
        Reader.read()
      end
    B:
      do() of I64 effect Reader:
        Reader.read() + 1
      end
  end):
    Relay.invoke(g of Function): g()
    return(value of I64): value
  end:
    Reader.read(): resume(42)
    return(value of I64): value
  end
end
`;
	String[2] sources = { singleton, distinct };
	foreach (source : sources) assert_net_and_native_result(source, "42");
}


fn void obsolete_surface_spellings_fail_closed() @test
{
	String[4] sources = {
		"main() of I64 does Console:\n  1\nend\n",
		"multi effect Choice:\n  choose() of I64\nend\nmain():\n  1\nend\n",
		"enum Choice:\n  None\nend\nmain():\n  None\nend\n",
		"effect State of S:\n  get() of S\nend\nmain() of I64 effect State of I64:\n  handle State.get() with state := 1:\n    State.get(): resume(state, state)\n    return(value of I64): value\n  end\nend\n",
	};
	foreach (source : sources)
	{
		MitosParseResult parsed = mitos::parse_program(source, mem);
		assert(!parsed.ok());
		parsed.deinit();
	}
}

fn void effect_multiplicity_is_operation_local() @test
{
	String one_shot = `effect Mixed:
  one() of I64
  multi many() of I64
end
main() of I64 effect Mixed:
  handle Mixed.one():
    Mixed.one(): resume(1) + resume(2)
    Mixed.many(): resume(3)
    return(value of I64): value
  end
end
`;
	MitosParseResult parsed = mitos::parse_program(one_shot, mem);
	assert(parsed.ok());
	DeltaProgramBuildResult lowered =
		mitos::lower_delta_program(&parsed.program, mem);
	assert(!lowered.ok());
	assert(lowered.diagnostics.len == 1);
	assert(lowered.diagnostics[0].message
		== "one-shot effect continuation is resumed more than once");
	lowered.deinit();
	parsed.deinit();

	assert_net_and_native_result(
		`effect Mixed:
  one() of I64
  multi many() of I64
end
main() of I64 effect Mixed:
  handle Mixed.many():
    Mixed.one(): resume(1)
    Mixed.many(): resume(1) + resume(2)
    return(value of I64): value
  end
end
`,
		"3"
	);
}

fn void parser_identity_and_expression_bounds_fail_closed() @test
{
	String[2] duplicate_sources = {
		`same(left of T, right of T) of T:
  left
end
same(left of U, right of U) of U:
  left
end
main():
  1
end
`,
		`same(value):
  value
end
same(value of Any):
  value
end
main():
  1
end
`,
	};
	foreach (source : duplicate_sources)
	{
		MitosParseResult duplicate = mitos::parse_program(source, mem);
		assert(!duplicate.ok());
		assert(duplicate.diagnostics.len == 1);
		assert(duplicate.diagnostics[0].message == "duplicate method signature");
		duplicate.deinit();
	}

	DString source;
	source.init(mem);
	defer source.free();
	source.append_string("main():\n  ");
	for (usz depth = 0; depth < 257; depth++) source.append_char('-');
	source.append_string("1\nend\n");
	MitosParseResult bounded = mitos::parse_program(source.str_view(), mem);
	defer bounded.deinit();
	assert(!bounded.ok());
	assert(bounded.diagnostics.len == 1);
	assert(bounded.diagnostics[0].message
		== "expression nesting exceeds the maximum depth of 256");
}

fn void duplicate_nominal_type_names_are_rejected_across_arity() @test
{
	String duplicate_source = `type Foo
type Foo of T:
  value of T
end
main():
  1
end
`;
	MitosParseResult duplicate = mitos::parse_program(duplicate_source, mem);
	if (!duplicate.ok())
	{
		assert(duplicate.diagnostics.len == 1);
		assert(duplicate.diagnostics[0].message
			== "duplicate type declaration");
	}
	else
	{
		TypeRegistryBuildResult rejected =
			mitos::build_type_registry(&duplicate.program, mem);
		assert(!rejected.ok());
		assert(rejected.diagnostics.len == 1);
		assert(rejected.diagnostics[0].message
			== "duplicate nominal type name");
		rejected.deinit();
	}
	duplicate.deinit();

	MitosParseResult builtin = mitos::parse_program(
		"type I64\nmain():\n  1\nend\n", mem
	);
	assert(builtin.ok());
	TypeRegistryBuildResult compatible =
		mitos::build_type_registry(&builtin.program, mem);
	assert(compatible.ok());
	assert(mitos::find_type(&compatible.registry, "I64")
		== mitos::TYPE_ID_I64);
	compatible.deinit();
	builtin.deinit();
}

fn void reserved_spread_is_rejected() @test
{
	MitosParseResult reserved = mitos::parse_program(
		"type Spread\nmain():\n  1\nend\n", mem
	);
	defer reserved.deinit();
	assert(reserved.ok());
	DeltaProgramBuildResult rejected = mitos::lower_delta_program(&reserved.program, mem);
	defer rejected.deinit();
	assert(!rejected.ok());
	assert(rejected.diagnostics.len == 1);
}

fn void aot_round_trips_effects_and_rejects_malformed_records_and_spans() @test
{
	char[160] artifact_buffer;
	char[160] invalid_buffer;
	char[160] fixture_buffer;
	String artifact_path = unique_aot_test_path(artifact_buffer[..], "roundtrip");
	String invalid_path = unique_aot_test_path(invalid_buffer[..], "invalid");
	String fixture_path = unique_aot_test_path(fixture_buffer[..], "fixture");
	assert(artifact_path != invalid_path && artifact_path != fixture_path
		&& invalid_path != fixture_path);
	reserve_aot_test_path(artifact_path);
	reserve_aot_test_path(invalid_path);
	reserve_aot_test_path(fixture_path);
	defer (void)libc::remove(artifact_path.zstr_tcopy());
	defer (void)libc::remove(invalid_path.zstr_tcopy());
	defer (void)libc::remove(fixture_path.zstr_tcopy());
	String source = `effect Reader:
  read() of I64
end
main():
  handle Reader.read():
    Reader.read(): resume(42)
    return(value of I64): value
  end
end
`;
	MitosParseResult parsed = mitos::parse_program(source, mem);
	defer parsed.deinit();
	assert(parsed.ok());
	DeltaProgramBuildResult lowered = mitos::lower_delta_program(&parsed.program, mem);
	defer lowered.deinit();
	assert(lowered.ok());
	DeltaNetCompileResult compiled = delta_net_abstract_machine::compile_delta_nets(
		&lowered.program, &parsed.program, mem
	);
	defer compiled.deinit();
	assert(compiled.ok());
	lowered.program.image.deinit(lowered.program.allocator);
	lowered.program.entry = mitos::DELTA_NODE_INVALID;
	MitosAotResult written = delta_net_abstract_machine::write_mitos_aot(
		&lowered.program, &compiled.image, artifact_path, mem
	);
	defer written.free();
	assert(written.status == MitosAotStatus.COMPLETE);
	char[] emitted = file::load(mem, artifact_path)!!;
	defer alloc::free(mem, emitted);
	usz manifest_offset = 28;
	ulong manifest_payload_u64 = test_u64_le(emitted, manifest_offset + 8);
	assert(manifest_payload_u64 <= (ulong)usz::max);
	usz manifest_size = 16 + (usz)manifest_payload_u64;
	assert(manifest_size <= emitted.len - manifest_offset);
	usz module_offset = manifest_offset + manifest_size;
	assert(module_offset <= emitted.len && emitted.len - module_offset >= 16);
	ulong module_payload_u64 = test_u64_le(emitted, module_offset + 8);
	assert(module_payload_u64 <= (ulong)usz::max);
	usz module_size = 16 + (usz)module_payload_u64;
	assert(module_size <= emitted.len - module_offset);
	char[] misordered = alloc::new_array(mem, char, (sz)emitted.len);
	defer alloc::free(mem, misordered);
	for (usz index = 0; index < manifest_offset; index++)
	{
		misordered[index] = emitted[index];
	}
	for (usz index = 0; index < module_size; index++)
	{
		misordered[manifest_offset + index] = emitted[module_offset + index];
	}
	for (usz index = 0; index < manifest_size; index++)
	{
		misordered[manifest_offset + module_size + index] =
			emitted[manifest_offset + index];
	}
	usz suffix_offset = module_offset + module_size;
	for (usz index = suffix_offset; index < emitted.len; index++)
	{
		misordered[index] = emitted[index];
	}
	file::save(fixture_path, misordered)!!;
	MitosAotResult fixed_fixture = delta_net_abstract_machine::execute_mitos_aot(
		fixture_path, mem
	);
	defer fixed_fixture.free();
	assert(fixed_fixture.status == MitosAotStatus.ERROR);
	MitosAotResult executed = delta_net_abstract_machine::execute_mitos_aot(
		artifact_path, mem
	);
	defer executed.free();
	assert(executed.status == MitosAotStatus.COMPLETE);
	assert(executed.result == "42");

	usz source_record = 0;
	usz source_record_size = 0;
	usz spans_payload = 0;
	usz executable_record = 0;
	usz executable_size = 0;
	usz record_offset = 28;
	while (record_offset < emitted.len)
	{
		assert(emitted.len - record_offset >= 16);
		ulong payload_size = test_u64_le(emitted, record_offset + 8);
		assert(payload_size <= (ulong)(emitted.len - record_offset - 16));
		if (test_u32_le_equals(
			emitted, record_offset, (uint)mitos::DELTA_RECORD_SOURCE_MODULES
		))
		{
			source_record = record_offset;
			source_record_size = 16 + (usz)payload_size;
		}
		if (test_u32_le_equals(
			emitted, record_offset, (uint)mitos::DELTA_RECORD_SPANS
		))
		{
			spans_payload = record_offset + 16;
		}
		if (test_u32_le_equals(
			emitted, record_offset, (uint)mitos::DELTA_RECORD_EXECUTABLE_NET
		))
		{
			executable_record = record_offset;
			executable_size = (usz)payload_size;
		}
		record_offset += 16 + (usz)payload_size;
	}
	assert(executable_record != 0 && executable_size != 0);
	char[] missing_graph = alloc::clone_slice(mem, emitted[:executable_record]);
	defer alloc::free(mem, missing_graph);
	test_write_u64_le(missing_graph, 20, (ulong)missing_graph.len);
	file::save(fixture_path, missing_graph)!!;
	MitosAotResult missing_executable =
		delta_net_abstract_machine::execute_mitos_aot(fixture_path, mem);
	assert(missing_executable.status == MitosAotStatus.ERROR);
	missing_executable.free();

	usz image_budget = delta_net_abstract_machine::MITOS_AOT_MAX_DECODE_BYTES;
	AotWriter image_sizing;
	image_sizing.init(mem, &image_budget, true);
	defer image_sizing.deinit();
	delta_net_abstract_machine::aot_write_executable_net_image(&image_sizing, &compiled.image);
	assert(!image_sizing.failed);
	usz too_small = delta_net_abstract_machine::MITOS_AOT_MAX_DECODE_BYTES - image_budget - 1;
	TrackingAllocator decode_tracker;
	decode_tracker.init(mem);
	AotReader bounded = {
		.allocator = &decode_tracker,
		.bytes = emitted[executable_record + 16:executable_size],
		.decode_budget = &too_small,
	};
	DeltaExecutableImage rejected_image =
		delta_net_abstract_machine::aot_read_executable_net_image(&bounded, &lowered.program);
	assert(bounded.failed);
	rejected_image.deinit();
	assert(!decode_tracker.has_leaks());
	decode_tracker.free();

	foreach (index, byte : emitted)
	{
		misordered[(usz)index] = byte;
	}
	test_write_u32_le(misordered, 8, mitos::DELTA_AOT_CONTAINER_MAJOR - 1);
	file::save(fixture_path, misordered)!!;
	MitosAotResult obsolete_container =
		delta_net_abstract_machine::execute_mitos_aot(fixture_path, mem);
	assert(obsolete_container.status == MitosAotStatus.ERROR);
	obsolete_container.free();
	test_write_u32_le(misordered, 8, mitos::DELTA_AOT_CONTAINER_MAJOR);

	test_write_u32_le(misordered, manifest_offset + 16, mitos::DELTA_PROGRAM_SCHEMA_MAJOR - 1);
	file::save(fixture_path, misordered)!!;
	MitosAotResult obsolete_schema =
		delta_net_abstract_machine::execute_mitos_aot(fixture_path, mem);
	assert(obsolete_schema.status == MitosAotStatus.ERROR);
	obsolete_schema.free();
	test_write_u32_le(misordered, manifest_offset + 16, mitos::DELTA_PROGRAM_SCHEMA_MAJOR);

	test_write_u32_le(misordered, spans_payload + 4 + 48, 1);
	file::save(fixture_path, misordered)!!;
	MitosAotResult unknown_source =
		delta_net_abstract_machine::execute_mitos_aot(fixture_path, mem);
	assert(unknown_source.status == MitosAotStatus.ERROR);
	unknown_source.free();

	char[] missing_sources = alloc::new_array(
		mem, char, (sz)(emitted.len - source_record_size)
	);
	defer alloc::free(mem, missing_sources);
	for (usz index = 0; index < missing_sources.len; index++)
	{
		missing_sources[index] = emitted[
			index < source_record ? index : index + source_record_size
		];
	}
	test_write_u64_le(missing_sources, 20, (ulong)missing_sources.len);
	file::save(fixture_path, missing_sources)!!;
	MitosAotResult missing_source_record =
		delta_net_abstract_machine::execute_mitos_aot(fixture_path, mem);
	assert(missing_source_record.status == MitosAotStatus.ERROR);
	missing_source_record.free();

	mitos::MitosSpan original = lowered.program.spans[0];
	lowered.program.spans[0].start.offset = -1;
	MitosAotResult invalid = delta_net_abstract_machine::write_mitos_aot(
		&lowered.program, &compiled.image, invalid_path, mem
	);
	defer invalid.free();
	lowered.program.spans[0] = original;
	assert(invalid.status == MitosAotStatus.ERROR);
}
fn void aot_effectful_closure_result_obeys_the_callers_allocator() @test
{
	char[160] artifact_buffer;
	String artifact_path = unique_aot_test_path(artifact_buffer[..], "allocator");
	reserve_aot_test_path(artifact_path);
	defer (void)libc::remove(artifact_path.zstr_tcopy());
	String source = `enum Choice:
  A
  B
end
effect Pick:
  choose() of Choice
end
effect Reader:
  read() of I64
end
main():
  choice := handle Pick.choose():
    Pick.choose(): resume(A())
    return(value of Choice): value
  end
  f := match choice:
    A:
      do() of I64 effect Reader:
        Reader.read()
      end
    B:
      do() of I64 effect Reader:
        Reader.read() + 1
      end
  end
  handle f():
    Reader.read(): resume(42)
    return(value of I64): value
  end
end
`;
	MitosParseResult parsed = mitos::parse_program(source, mem);
	defer parsed.deinit();
	assert(parsed.ok());
	DeltaProgramBuildResult lowered = mitos::lower_delta_program(&parsed.program, mem);
	defer lowered.deinit();
	assert(lowered.ok());
	DeltaNetCompileResult compiled = delta_net_abstract_machine::compile_delta_nets(
		&lowered.program, &parsed.program, mem
	);
	defer compiled.deinit();
	assert(compiled.ok());
	MitosAotResult written = delta_net_abstract_machine::write_mitos_aot(
		&lowered.program, &compiled.image, artifact_path, mem
	);
	defer written.free();
	assert(written.status == MitosAotStatus.COMPLETE);

	TrackingAllocator tracker;
	tracker.init(mem);
	MitosAotResult executed = delta_net_abstract_machine::execute_mitos_aot(
		artifact_path, &tracker
	);
	assert(executed.status == MitosAotStatus.COMPLETE);
	assert(executed.result == "42");
	executed.free();
	assert(tracker.allocation_count() == 0);
	assert(!tracker.has_leaks());
	tracker.free();
}


fn void aot_strings_with_and_without_effectful_closures_use_canonical_rendering() @test
{
	char[160] effect_buffer;
	char[160] plain_buffer;
	String effect_path = unique_aot_test_path(
		effect_buffer[..], "string-effects"
	);
	String plain_path = unique_aot_test_path(plain_buffer[..], "string-plain");
	reserve_aot_test_path(effect_path);
	reserve_aot_test_path(plain_path);
	defer (void)libc::remove(effect_path.zstr_tcopy());
	defer (void)libc::remove(plain_path.zstr_tcopy());
	String[2] sources = {
		`enum Choice:
  A
  B
end
effect Pick:
  choose() of Choice
end
effect Reader:
  read() of I64
end
main():
  choice := handle Pick.choose():
    Pick.choose(): resume(A())
    return(value of Choice): value
  end
  f := match choice:
    A:
      do() of I64 effect Reader:
        Reader.read()
      end
    B:
      do() of I64 effect Reader:
        Reader.read() + 1
      end
  end
  ignored := handle f():
    Reader.read(): resume(42)
    return(value of I64): value
  end
  "quote:\" slash:\\ line:\n carriage:\r tab:\t"
end
`,
		`main():
  "quote:\" slash:\\ line:\n carriage:\r tab:\t"
end
`,
	};
	String[2] paths = { effect_path, plain_path };
	String expected = `"quote:\" slash:\\ line:\n carriage:\r tab:\t"`;
	foreach (index, source : sources)
	{
		MitosParseResult parsed = mitos::parse_program(source, mem);
		assert(parsed.ok());
		DeltaProgramBuildResult lowered = mitos::lower_delta_program(
			&parsed.program, mem
		);
		assert(lowered.ok());
		DeltaNetCompileResult compiled = delta_net_abstract_machine::compile_delta_nets(
			&lowered.program, &parsed.program, mem
		);
		defer compiled.deinit();
		assert(compiled.ok());
		MitosAotResult written = delta_net_abstract_machine::write_mitos_aot(
			&lowered.program, &compiled.image, paths[index], mem
		);
		assert(written.status == MitosAotStatus.COMPLETE);
		written.free();
		MitosAotResult executed = delta_net_abstract_machine::execute_mitos_aot(
			paths[index], mem
		);
		assert(executed.status == MitosAotStatus.COMPLETE);
		assert(executed.result == expected);
		executed.free();
		lowered.deinit();
		parsed.deinit();
	}
}


fn void canonical_rendering_escapes_every_control_byte() @test
{
	MitosParseResult parsed = mitos::parse_program("main():\n  \"aaaa\"\nend\n", mem);
	defer parsed.deinit();
	assert(parsed.ok());
	DeltaProgramBuildResult lowered = mitos::lower_delta_program(&parsed.program, mem);
	defer lowered.deinit();
	assert(lowered.ok());
	mitos::DeltaNode* string_node = null;
	foreach (&node : lowered.program.image.nodes)
		if (node.kind == mitos::DeltaNodeKind.DELTA_STRING && node.string_value.len == 4)
		{
			string_node = node;
			break;
		}
	assert(string_node != null);
	char* bytes = string_node.string_value.ptr;
	bytes[0] = (char)0;
	bytes[1] = (char)0x01;
	bytes[2] = (char)0x1f;
	bytes[3] = (char)0x7f;
	DeltaNetCompileResult compiled = delta_net_abstract_machine::compile_delta_nets(&lowered.program, &parsed.program, mem);
	defer compiled.deinit();
	assert(compiled.ok());
	assert_compiled_net_result(&lowered.program, &compiled.image, "\"\\x00\\x01\\x1f\\x7f\"");
}

fn void type_formatting_enforces_the_exact_one_mibibyte_limit() @test
{
	DString name;
	name.init(mem);
	defer name.free();
	for (usz index = 0; index < mitos::MITOS_MAX_TYPE_FORMAT_BYTES; index++)
	{
		name.append_char('x');
	}
	mitos::TypeExpr named = {
		.kind = mitos::TypeExprKind.TYPE_EXPR_NAMED,
		.name = name.str_view(),
	};
	String exact = mitos::format_type_expr(&named, mem);
	assert(exact.len == mitos::MITOS_MAX_TYPE_FORMAT_BYTES);
	alloc::free(mem, exact);
	name.append_char('x');
	named.name = name.str_view();
	String oversized = mitos::format_type_expr(&named, mem);
	assert(oversized == "<type expression exceeds formatting limit>");
	alloc::free(mem, oversized);

	DString child_name;
	child_name.init(mem);
	defer child_name.free();
	for (
		usz index = 0;
		index < mitos::MITOS_MAX_TYPE_FORMAT_BYTES - 5;
		index++
	) child_name.append_char('x');
	mitos::TypeExpr child = {
		.kind = mitos::TypeExprKind.TYPE_EXPR_NAMED,
		.name = child_name.str_view(),
	};
	mitos::TypeArgument[1] arguments = { { .value = &child } };
	mitos::TypeExpr application = {
		.kind = mitos::TypeExprKind.TYPE_EXPR_APPLICATION,
		.name = "P",
		.arguments = arguments[..],
	};
	String nested_exact = mitos::format_type_expr(&application, mem);
	assert(nested_exact.len == mitos::MITOS_MAX_TYPE_FORMAT_BYTES);
	alloc::free(mem, nested_exact);
	child_name.append_char('x');
	child.name = child_name.str_view();
	String nested_oversized = mitos::format_type_expr(&application, mem);
	assert(nested_oversized
		== "<type expression exceeds formatting limit>");
	alloc::free(mem, nested_oversized);
}

fn void storage_total_quota_and_capability_authenticators_fail_closed() @test
{
	DString oversized_name;
	oversized_name.init(mem);
	defer oversized_name.free();
	for (usz index = 0; index < 16 * 1024; index++) oversized_name.append_char('x');
	ModuleKey owner = mitos::core_module_key(mem);
	defer owner.deinit(mem);
	LayoutDescriptor oversized = test_layout(
		&owner, oversized_name.str_view(), COPY_SHARED_IMMUTABLE
	);
	defer oversized.deinit(mem);
	StorageRuntime tiny;
	tiny.init(mem, 2, 8, 8 * 1024);
	defer tiny.free();
	assert(tiny.control_coordinate != 0);
	usz before;
	assert(mitos_storage::retained_bytes(&tiny, &before) == STORAGE_OK);
	assert(before <= 8 * 1024);
	assert(mitos_storage::register_layout(
		&tiny, (TypeId)1, &oversized
	).error == STORAGE_LIMIT);
	usz after;
	assert(mitos_storage::retained_bytes(&tiny, &after) == STORAGE_OK);
	assert(after == before);

	LayoutDescriptor quota_seed = test_layout(
		&owner, "QuotaSeed", COPY_SHARED_IMMUTABLE
	);
	defer quota_seed.deinit(mem);
	LayoutDescriptor quota_boundary = test_layout(
		&owner, "QuotaBoundary", COPY_SHARED_IMMUTABLE
	);
	defer quota_boundary.deinit(mem);
	LayoutDescriptor quota_shorter = test_layout(
		&owner, "QuotaBoundar", COPY_SHARED_IMMUTABLE
	);
	defer quota_shorter.deinit(mem);
	usz boundary_low = 1;
	usz boundary_high = 1024 * 1024;
	while (boundary_low < boundary_high)
	{
		usz middle = boundary_low + (boundary_high - boundary_low) / 2;
		if (quota_accepts_second_layout(
			middle, &quota_seed, &quota_boundary
		))
		{
			boundary_high = middle;
		}
		else
		{
			boundary_low = middle + 1;
		}
	}
	usz boundary_threshold = boundary_low;
	assert(boundary_threshold > 1);
	assert(quota_accepts_second_layout(
		boundary_threshold, &quota_seed, &quota_boundary
	));
	assert(!quota_accepts_second_layout(
		boundary_threshold - 1, &quota_seed, &quota_boundary
	));

	usz shorter_low = 1;
	usz shorter_high = 1024 * 1024;
	while (shorter_low < shorter_high)
	{
		usz middle = shorter_low + (shorter_high - shorter_low) / 2;
		if (quota_accepts_second_layout(
			middle, &quota_seed, &quota_shorter
		))
		{
			shorter_high = middle;
		}
		else
		{
			shorter_low = middle + 1;
		}
	}
	usz shorter_threshold = shorter_low;
	assert(shorter_threshold + 1 == boundary_threshold);
	assert(quota_accepts_second_layout(
		shorter_threshold, &quota_seed, &quota_shorter
	));
	assert(!quota_accepts_second_layout(
		shorter_threshold - 1, &quota_seed, &quota_shorter
	));

	StorageRuntime quota_strict;
	quota_strict.init(mem, 2, 8, boundary_threshold - 1);
	defer quota_strict.free();
	assert(mitos_storage::register_layout(
		&quota_strict, (TypeId)1, &quota_seed
	).error == STORAGE_OK);
	assert(mitos_storage::register_layout(
		&quota_strict, (TypeId)2, &quota_boundary
	).error == STORAGE_LIMIT);
	assert(mitos_storage::register_layout(
		&quota_strict, (TypeId)2, &quota_shorter
	).error == STORAGE_OK);

	StorageRuntime runtime;
	runtime.init(mem, 2, 8, 1024 * 1024);
	defer runtime.free();
	LayoutDescriptor layout = test_layout(&owner, "AuthenticatedWords", COPY_AFFINE);
	defer layout.deinit(mem);
	LayoutHandleResult registered = mitos_storage::register_layout(
		&runtime, (TypeId)1, &layout
	);
	assert(registered.error == STORAGE_OK);
	StorageHandleResult storage = mitos_storage::allocate_affine_bytes(
		&runtime, registered.handle, 8, 8, 8, 8
	);
	assert(storage.error == STORAGE_OK);
	StorageHandle forged_owner = storage.handle;
	forged_owner.authentication_high ^= 1;
	assert(mitos_storage::storage_metadata(
		&runtime, forged_owner, null
	) == STORAGE_INVALID_HANDLE);
	assert(mitos_storage::view(
		&runtime, forged_owner, 0, 1, 8, 8
	).error == STORAGE_INVALID_HANDLE);
	assert(mitos_storage::replicate(
		&runtime, forged_owner
	).error == STORAGE_INVALID_HANDLE);

	StorageViewResult view = mitos_storage::view(
		&runtime, storage.handle, 0, 1, 8, 8
	);
	assert(view.error == STORAGE_OK);
	StorageView forged_view = view.view;
	forged_view.authentication_low ^= 1;
	char[8] word;
	foreach (&byte : word) *byte = 0;
	assert(mitos_storage::load(
		&runtime, &forged_view, 0, word[..]
	) == STORAGE_STALE_VIEW);
	assert(mitos_storage::store(
		&runtime, &forged_view, 0, word[..]
	) == STORAGE_STALE_VIEW);
	assert(mitos_storage::close_view(
		&runtime, &forged_view
	) == STORAGE_STALE_VIEW);
	assert(mitos_storage::store(&runtime, &view.view, 0, word[..]) == STORAGE_OK);
	assert(mitos_storage::close_view(&runtime, &view.view) == STORAGE_OK);
	assert(mitos_storage::release(&runtime, storage.handle) == STORAGE_OK);
}


fn void host_dispatch_routes_the_second_effect_operation() @test
{
	String source = `effect IO:
  ignored(value of I64) of I64
  selected(value of I64) of I64
end
main():
  IO.selected(41)
end
`;
	MitosParseResult parsed = mitos::parse_program(source, mem);
	defer parsed.deinit();
	assert(parsed.ok());
	DeltaProgramBuildResult lowered = mitos::lower_delta_program(&parsed.program, mem);
	defer lowered.deinit();
	assert(lowered.ok());
	assert(lowered.program.effects.operations.len == 2);
	assert(lowered.program.effects.operations[0].id
		!= lowered.program.effects.operations[1].id);
	ReadyHostContext ignored = {
		.effect = lowered.program.effects.operations[0].effect,
		.operation = lowered.program.effects.operations[0].id,
		.expected_argument = -1,
		.result = -1,
	};
	ReadyHostContext selected = {
		.effect = lowered.program.effects.operations[1].effect,
		.operation = lowered.program.effects.operations[1].id,
		.expected_argument = 41,
		.result = 42,
	};
 DeltaNetCompileResult compiled = delta_net_abstract_machine::compile_delta_nets(&lowered.program, &parsed.program, mem);
 defer compiled.deinit();
 assert(compiled.ok());
 DeltaNetExecution execution;
 assert(execution.init(&lowered.program, &compiled.image, mem));
 defer execution.deinit();
 assert(execution.host.register_handler(0, &ready_host, {}, &ignored));
 assert(execution.host.register_handler(1, &ready_host, {}, &selected));
 assert(execution.drive() == DELTA_REDUCTION_DONE);
 assert(execution.formatted == "42");
 assert(ignored.calls == 0);
 assert(selected.calls == 1);
}


fn void unused_external_operation_does_not_require_a_host_binding() @test
{
	String source = `effect IO:
  unused() of I64
end
main():
  42
end
`;
	assert_net_and_native_result(source, "42");
}


fn void unsupported_aggregate_host_argument_is_rejected_before_callback() @test
{
	String source = `type Box:
  value of I64
end
effect IO:
  inspect(value of Box) of I64
end
main():
  IO.inspect(Box(41))
end
`;
	MitosParseResult parsed = mitos::parse_program(source, mem);
	defer parsed.deinit();
	assert(parsed.ok());
	DeltaProgramBuildResult lowered = mitos::lower_delta_program(
		&parsed.program, mem
	);
	defer lowered.deinit();
	assert(lowered.ok());
 DeltaNetCompileResult compiled = delta_net_abstract_machine::compile_delta_nets(&lowered.program, &parsed.program, mem);
 defer compiled.deinit();
 assert(compiled.ok());
 HostResultContext context = { .result = { .kind = HOST_I64, .type_id = mitos::TYPE_ID_I64, .integer = 42 } };
 DeltaNetExecution execution;
 assert(execution.init(&lowered.program, &compiled.image, mem));
 defer execution.deinit();
 assert(execution.host.register_handler(0, &return_configured_host_value, {}, &context));
 assert(execution.drive() == DELTA_REDUCTION_RULE_ERROR);
 assert(context.calls == 0);
}


fn void effectful_parallel_lowering_exercises_registry_growth() @test
{
	String source = `effect Reader:
  read() of I64
end
main():
  handle parallel:
    left := Reader.read()
    right := Reader.read()
    left + right
  end:
    Reader.read(): resume(21)
    return(value of I64): value
  end
end
`;
	assert_net_and_native_result(source, "42");
}

fn void parallel_host_source_order_is_stable_across_executions() @test
{
	String source = `effect IO:
  ready() of I64
end
main():
  parallel:
    left := IO.ready()
    right := IO.ready()
    left + right
  end
end
`;
	MitosParseResult parsed = mitos::parse_program(source, mem);
	defer parsed.deinit();
	assert(parsed.ok());
	DeltaProgramBuildResult lowered = mitos::lower_delta_program(
		&parsed.program, mem
	);
	defer lowered.deinit();
	assert(lowered.ok());
 DeltaNetCompileResult compiled = delta_net_abstract_machine::compile_delta_nets(&lowered.program, &parsed.program, mem);
 defer compiled.deinit();
 assert(compiled.ok());
 ulong[2] first_orders;
 for (usz repetition = 0; repetition < 16; repetition++)
 {
  DeltaSourceOrderContext context = { .result = 21 };
  DeltaNetExecution execution;
  assert(execution.init(&lowered.program, &compiled.image, mem));
  defer execution.deinit();
  execution.config.workers = 4;
  assert(execution.host.register_handler(0, &record_delta_source_order, {}, &context));
  assert(execution.drive() == DELTA_REDUCTION_DONE);
  assert(execution.formatted == "42");
  assert(context.calls == 2);
  assert(context.source_orders[0] < context.source_orders[1]);
  if (!repetition) { first_orders = context.source_orders; }
  else { foreach (index, order : context.source_orders) assert(order == first_orders[index]); }
 }
}


fn void repeated_multiworker_named_closure_and_effect_execution_is_stable() @test
{
	String[2] sources = {
		`make():
  do():
    42
  end
end

main():
  parallel:
    f := make()
    x := 0
    f()
  end
end
`,
		`effect Reader:
  read() of I64
end

ask():
  Reader.read()
end

main():
  handle parallel:
    value of I64 := ask()
    zero := 0
    value
  end:
    Reader.read(): resume(41)
    return(value of I64): value
  end
end
`,
	};
	String[2] expected = { "42", "41" };
	foreach (source_index, source : sources)
	{
		for (usz repetition = 0; repetition < 8; repetition++)
  { assert_net_and_native_result(source, expected[source_index]); }
	}
}


fn void handler_produced_closures_lower_and_escaped_resume_is_rejected() @test
{
	String[2] valid_sources = {
		`effect Reader:
  read() of I64
end

effect Make:
  get() of Function
end

main():
  f := handle Make.get():
    Make.get():
      do() of I64 effect Reader:
        Reader.read()
      end
    return(value of Function): value
  end
  handle f():
    Reader.read(): resume(42)
    return(value of I64): value
  end
end
`,
		`effect Reader:
  read() of I64
end

effect Make:
  get() of Function
end

main():
  f := handle Make.get():
    Make.get():
      resume(do() of I64 effect Reader:
        Reader.read()
      end)
    return(value of Function): value
  end
  handle f():
    Reader.read(): resume(42)
    return(value of I64): value
  end
end
`,
	};
	foreach (source : valid_sources)
	{
		assert_net_and_native_result(source, "42");
	}

	String escaped_source = `effect Reader:
  read() of I64
end

main():
  handle Reader.read():
    Reader.read():
      do() of I64:
        resume(1)
      end
    return(value of I64): value
  end
end
`;
	MitosParseResult escaped = mitos::parse_program(escaped_source, mem);
	defer escaped.deinit();
	assert(escaped.ok());
	DeltaProgramBuildResult rejected = mitos::lower_delta_program(
		&escaped.program, mem
	);
	defer rejected.deinit();
	assert(!rejected.ok());
	assert(rejected.diagnostics.len == 1);
	assert(rejected.diagnostics[0].message
		== "resume cannot escape its operation handler clause through a lambda");
}


fn void aot_graph_and_metadata_mutations_fail_closed() @test
{
	char[160] artifact_buffer;
	char[160] writer_buffer;
	char[160] forged_buffer;
	String artifact_path = unique_aot_test_path(artifact_buffer[..], "match-valid");
	String writer_path = unique_aot_test_path(writer_buffer[..], "match-writer");
	String forged_path = unique_aot_test_path(forged_buffer[..], "match-forged");
	assert(artifact_path != writer_path && artifact_path != forged_path
		&& writer_path != forged_path);
	reserve_aot_test_path(artifact_path);
	reserve_aot_test_path(writer_path);
	reserve_aot_test_path(forged_path);
	defer (void)libc::remove(artifact_path.zstr_tcopy());
	defer (void)libc::remove(writer_path.zstr_tcopy());
	defer (void)libc::remove(forged_path.zstr_tcopy());
	String source = `enum Choice:
  Pair(left of I64, rght of I64)
  Empty
end
enum Other:
  Foreign(left of I64, rght of I64)
end
type Box of T:
  value of T
end
classify(value of Box of T) of I64:
  0
end
main():
  identity := do(value of I64) of I64:
    value
  end
  ignored := identity(0)
  generic := classify(Box(0))
  match Pair(1, 2):
    Pair(left, rght): left + rght
    _: 0
  end
end
`;
	MitosParseResult parsed = mitos::parse_program(source, mem);
	defer parsed.deinit();
	assert(parsed.ok());
	DeltaProgramBuildResult lowered = mitos::lower_delta_program(&parsed.program, mem);
	defer lowered.deinit();
	assert(lowered.ok());
	DeltaNetCompileResult compiled = delta_net_abstract_machine::compile_delta_nets(
		&lowered.program, &parsed.program, mem
	);
	defer compiled.deinit();
	assert(compiled.ok());
	MitosAotResult valid = delta_net_abstract_machine::write_mitos_aot(
		&lowered.program, &compiled.image, artifact_path, mem
	);
	defer valid.free();
	assert(valid.status == MitosAotStatus.COMPLETE);
	assert(valid.diagnostic.len == 0);
	char[] emitted = file::load(mem, artifact_path)!!;
	defer alloc::free(mem, emitted);
	assert(emitted.len >= 20);
	MitosAotResult canonical = delta_net_abstract_machine::execute_mitos_aot(
		artifact_path, mem
	);
	defer canonical.free();
	assert(canonical.status == MitosAotStatus.COMPLETE);
	assert(canonical.result == "3");

	DeltaNetOperation* match_operation = null;
	foreach (&operation : compiled.image.operations)
		if (operation.kind == NET_MATCH) match_operation = operation;
	assert(match_operation != null);
	uint original_branch_constructor = match_operation.constructors[0];
	usz foreign_constructor = lowered.program.constructors.len;
	foreach (constructor_index, &constructor : lowered.program.constructors)
	{
		if (constructor.name == "Foreign")
		{
			foreign_constructor = (usz)constructor_index;
			break;
		}
	}
	assert(foreign_constructor < lowered.program.constructors.len);
	assert((usz)original_branch_constructor < lowered.program.constructors.len);
	mitos::DeltaConstructorDescriptor* pair_constructor =
		&lowered.program.constructors[(usz)original_branch_constructor];
	mitos::DeltaConstructorDescriptor* other_constructor =
		&lowered.program.constructors[foreign_constructor];
	mitos::SymbolKey original_other_constructor_key = other_constructor.key;
	other_constructor.key = mitos::clone_symbol_key(
		&pair_constructor.key, lowered.program.allocator
	);
	MitosAotResult duplicate_constructor_identity =
		delta_net_abstract_machine::write_mitos_aot(
			&lowered.program, &compiled.image, writer_path, mem
		);
	other_constructor.key.deinit(lowered.program.allocator);
	other_constructor.key = original_other_constructor_key;
	defer duplicate_constructor_identity.free();
	assert(duplicate_constructor_identity.status == MitosAotStatus.ERROR);
	mitos::TypePattern* inactive_type_pattern = null;
	foreach (&constructor : lowered.program.constructors)
	{
		foreach (&pattern : constructor.field_patterns)
		{
			if (pattern.kind == mitos::TypePatternKind.TYPE_PATTERN_EXACT
				|| pattern.kind
					== mitos::TypePatternKind.TYPE_PATTERN_APPLICATION)
			{
				inactive_type_pattern = pattern;
				break;
			}
		}
		if (inactive_type_pattern) break;
	}
	assert(inactive_type_pattern != null);
	String original_type_pattern_variable = inactive_type_pattern.variable;
	inactive_type_pattern.variable = "inactive".copy(lowered.program.allocator);
	MitosAotResult inactive_type_write =
		delta_net_abstract_machine::write_mitos_aot(
			&lowered.program, &compiled.image, writer_path, mem
		);
	alloc::free(lowered.program.allocator, inactive_type_pattern.variable);
	inactive_type_pattern.variable = original_type_pattern_variable;
	defer inactive_type_write.free();
	assert(inactive_type_write.status == MitosAotStatus.ERROR);

	mitos::MethodTypePattern* inactive_method_pattern = null;
	foreach (&root : compiled.image.signatures)
	{
		foreach (&pattern : root.parameters)
		{
			if (pattern.kind
				== mitos::MethodTypePatternKind.METHOD_PATTERN_APPLICATION)
			{
				inactive_method_pattern = pattern;
				break;
			}
		}
		if (inactive_method_pattern) break;
	}
	assert(inactive_method_pattern != null);
	String original_method_pattern_name = inactive_method_pattern.name;
	inactive_method_pattern.name = "inactive".copy(lowered.program.allocator);
	MitosAotResult inactive_method_write =
		delta_net_abstract_machine::write_mitos_aot(
			&lowered.program, &compiled.image, writer_path, mem
		);
	alloc::free(lowered.program.allocator, inactive_method_pattern.name);
	inactive_method_pattern.name = original_method_pattern_name;
	defer inactive_method_write.free();
	assert(inactive_method_write.status == MitosAotStatus.ERROR);
	mitos::TypeDescriptor* choice_type = null;
	mitos::TypeDescriptor* other_type = null;
	mitos::TypeDescriptor* box_type = null;
	foreach (&descriptor : lowered.program.types.descriptors)
	{
		if (descriptor.name == "Choice") choice_type = descriptor;
		if (descriptor.name == "Other") other_type = descriptor;
		if (descriptor.name == "Box"
			&& descriptor.kind
				== mitos::TypeDescriptorKind.TYPE_DESCRIPTOR_CONCRETE)
		{
			box_type = descriptor;
		}
	}
	assert(choice_type != null && other_type != null && box_type != null);
	CopyPolicy original_copy_policy = choice_type.layout.copy_policy;
	choice_type.layout.copy_policy = original_copy_policy == COPY_TRIVIAL
		? COPY_AFFINE : COPY_TRIVIAL;
	MitosAotResult forged_copy_policy =
		delta_net_abstract_machine::write_mitos_aot(
			&lowered.program, &compiled.image, writer_path, mem
		);
	choice_type.layout.copy_policy = original_copy_policy;
	assert(forged_copy_policy.status == MitosAotStatus.ERROR);
	forged_copy_policy.free();

	usz original_alignment = choice_type.layout.alignment;
	choice_type.layout.alignment = original_alignment == 1 ? 2 : 1;
	MitosAotResult forged_alignment =
		delta_net_abstract_machine::write_mitos_aot(
			&lowered.program, &compiled.image, writer_path, mem
		);
	choice_type.layout.alignment = original_alignment;
	assert(forged_alignment.status == MitosAotStatus.ERROR);
	forged_alignment.free();
	assert(choice_type.key.arity == 0 && box_type.key.arity == 1);
	String original_box_name = box_type.name;
	String original_box_key_name = box_type.key.name;
	String original_box_layout_name = box_type.layout.stable_key.name;
	box_type.name = choice_type.name.copy(lowered.program.allocator);
	box_type.key.name = choice_type.name.copy(lowered.program.allocator);
	box_type.layout.stable_key.name =
		choice_type.name.copy(lowered.program.allocator);
	MitosAotResult duplicate_type_name_write =
		delta_net_abstract_machine::write_mitos_aot(
			&lowered.program, &compiled.image, writer_path, mem
		);
	alloc::free(lowered.program.allocator, box_type.name);
	alloc::free(lowered.program.allocator, box_type.key.name);
	alloc::free(
		lowered.program.allocator, box_type.layout.stable_key.name
	);
	box_type.name = original_box_name;
	box_type.key.name = original_box_key_name;
	box_type.layout.stable_key.name = original_box_layout_name;
	assert(duplicate_type_name_write.status
		== MitosAotStatus.ERROR);
	duplicate_type_name_write.free();
	String original_other_name = other_type.name;
	mitos::SymbolKey original_other_key = other_type.key;
	mitos::SymbolKey original_other_stable_key = other_type.layout.stable_key;
	other_type.name = choice_type.name.copy(lowered.program.allocator);
	other_type.key = mitos::clone_symbol_key(
		&choice_type.key, lowered.program.allocator
	);
	other_type.layout.stable_key = mitos::clone_symbol_key(
		&choice_type.layout.stable_key, lowered.program.allocator
	);
	MitosAotResult duplicate_type_key_write =
		delta_net_abstract_machine::write_mitos_aot(
			&lowered.program, &compiled.image, writer_path, mem
		);
	alloc::free(lowered.program.allocator, other_type.name);
	other_type.key.deinit(lowered.program.allocator);
	other_type.layout.stable_key.deinit(lowered.program.allocator);
	other_type.name = original_other_name;
	other_type.key = original_other_key;
	other_type.layout.stable_key = original_other_stable_key;
	defer duplicate_type_key_write.free();
	assert(duplicate_type_key_write.status == MitosAotStatus.ERROR);
	mitos::TypeDescriptor* cyclic_function = null;
	foreach (&descriptor : lowered.program.types.descriptors)
	{
		if (descriptor.kind
			== mitos::TypeDescriptorKind.TYPE_DESCRIPTOR_FUNCTION_INSTANCE)
		{
			cyclic_function = descriptor;
			break;
		}
	}
	assert(cyclic_function != null);
	mitos::TypeId original_result = cyclic_function.function_result;
	cyclic_function.function_result = cyclic_function.id;
	MitosAotResult cyclic_write =
		delta_net_abstract_machine::write_mitos_aot(
			&lowered.program, &compiled.image, writer_path, mem
		);
	cyclic_function.function_result = original_result;
	defer cyclic_write.free();
	assert(cyclic_write.status == MitosAotStatus.ERROR);

	// The envelope encoder deliberately bypasses semantic publication checks so
	// this fixture exercises the loader's independent fail-closed validation.
	uint original_arity = match_operation.branch_arities[0];
	match_operation.branch_arities[0] = original_arity + 1;
	MitosAotResult bad_shape = delta_net_abstract_machine::write_mitos_aot(
		&lowered.program, &compiled.image, writer_path, mem
	);
	assert(bad_shape.status == MitosAotStatus.ERROR);
	bad_shape.free();
	usz budget = delta_net_abstract_machine::MITOS_AOT_MAX_DECODE_BYTES;
	AotWriter forged;
	forged.init(mem, &budget);
	defer forged.deinit();
	delta_net_abstract_machine::aot_serialize_image(&forged, &lowered.program, &compiled.image, mem);
	match_operation.branch_arities[0] = original_arity;
	assert(!forged.failed);
	file::save(forged_path, forged.bytes.array_view())!!;
	TrackingAllocator tracker;
	tracker.init(mem);
	MitosAotResult rejected = delta_net_abstract_machine::execute_mitos_aot(forged_path, &tracker);
	assert(rejected.status == MitosAotStatus.ERROR);
	rejected.free();
	assert(!tracker.has_leaks());
	tracker.free();
}


fn void aot_executable_topology_and_join_mutations_preserve_published_output() @test
{
	char[160] artifact_buffer;
	String artifact_path = unique_aot_test_path(
		artifact_buffer[..], "routing-writer"
	);
	reserve_aot_test_path(artifact_path);
	defer (void)libc::remove(artifact_path.zstr_tcopy());
	String source = `worker() of I64:
  1
end
main():
  parallel:
    left := worker()
    right := 2
    left + right
  end
end
`;
	MitosParseResult parsed = mitos::parse_program(source, mem);
	defer parsed.deinit();
	assert(parsed.ok());
	DeltaProgramBuildResult lowered = mitos::lower_delta_program(
		&parsed.program, mem
	);
	defer lowered.deinit();
	assert(lowered.ok());
	DeltaNetCompileResult compiled = delta_net_abstract_machine::compile_delta_nets(
		&lowered.program, &parsed.program, mem
	);
	defer compiled.deinit();
	assert(compiled.ok());
	MitosAotResult canonical = delta_net_abstract_machine::write_mitos_aot(
		&lowered.program, &compiled.image, artifact_path, mem
	);
	defer canonical.free();
	assert(canonical.status == MitosAotStatus.COMPLETE);

	Net* graph = &compiled.image.entry;
	Port* boundary = graph.ports.get_ref(graph.interfaces.get_ref(compiled.image.root).port);
	Wire* wire = graph.wires.get_ref(boundary.wire_id);
	NetRef original_endpoint = wire.b;
	wire.b = wire.a;
	MitosAotResult invalid_topology = delta_net_abstract_machine::write_mitos_aot(
		&lowered.program, &compiled.image, artifact_path, mem
	);
	wire.b = original_endpoint;
	assert(invalid_topology.status == MitosAotStatus.ERROR);
	invalid_topology.free();

	DeltaNetOperation* join = null;
	foreach (&operation : compiled.image.operations)
		if (operation.kind == NET_JOIN) join = operation;
	assert(join != null);
	uint original_target = join.target;
	join.target = compiled.image.return_call;
	MitosAotResult invalid_join = delta_net_abstract_machine::write_mitos_aot(
		&lowered.program, &compiled.image, artifact_path, mem
	);
	join.target = original_target;
	assert(invalid_join.status == MitosAotStatus.ERROR);
	invalid_join.free();

	MitosAotResult preserved = delta_net_abstract_machine::execute_mitos_aot(artifact_path, mem);
	defer preserved.free();
	assert(preserved.status == MitosAotStatus.COMPLETE);
	assert(preserved.result == "3");
}


fn void static_match_effectful_closure_preserves_handler() @test
{
	String source = `enum Choice:
  A
  B
end
effect Reader:
  read() of I64
end
main():
  choice := A()
  f := match choice:
    A:
      do() of I64 effect Reader:
        Reader.read()
      end
    B:
      do() of I64 effect Reader:
        Reader.read() + 1
      end
  end
  handle f():
    Reader.read(): resume(42)
    return(value of I64): value
  end
end
`;
	assert_net_and_native_result(source, "42");
}


fn void nested_symbol_and_effectful_function_type_keys_are_stable() @test
{
	String ordered = `enum Noise:
  N
end
enum Target of T:
  Same
end
effect Other:
  skip() of I64
end
effect TargetEffect of T:
  op() of I64
end
main():
  0
end
`;
	String reordered = `effect TargetEffect of T:
  op() of I64
end
enum Target of T:
  Same
end
effect Other:
  skip() of I64
end
enum Noise:
  N
end
main():
  0
end
`;
	String unparameterized = `enum Target:
  Same
end
effect TargetEffect:
  op() of I64
end
main():
  0
end
`;
	MitosParseResult first = mitos::parse_program(ordered, mem);
	defer first.deinit();
	MitosParseResult second = mitos::parse_program(reordered, mem);
	defer second.deinit();
	MitosParseResult plain = mitos::parse_program(unparameterized, mem);
	defer plain.deinit();
	assert(first.ok() && second.ok() && plain.ok());
	assert(mitos::symbol_key_equal(
		&first.program.enums[1].variants[0].key,
		&second.program.enums[0].variants[0].key
	));
	assert(mitos::symbol_key_equal(
		&first.program.effects[1].operations[0].key,
		&second.program.effects[0].operations[0].key
	));
	assert(!mitos::symbol_key_equal(
		&first.program.enums[1].variants[0].key,
		&plain.program.enums[0].variants[0].key
	));
	assert(!mitos::symbol_key_equal(
		&first.program.effects[1].operations[0].key,
		&plain.program.effects[0].operations[0].key
	));

	String effect_order_one = `effect Noise:
  ignored() of I64
end
effect Reader:
  read() of I64
end
main():
  f := do() of I64 effect Reader:
    Reader.read()
  end
  handle f():
    Reader.read(): resume(42)
    return(value of I64): value
  end
end
`;
	String effect_order_two = `effect Reader:
  read() of I64
end
effect Noise:
  ignored() of I64
end
main():
  f := do() of I64 effect Reader:
    Reader.read()
  end
  handle f():
    Reader.read(): resume(42)
    return(value of I64): value
  end
end
`;
	MitosParseResult parsed_one = mitos::parse_program(effect_order_one, mem);
	defer parsed_one.deinit();
	MitosParseResult parsed_two = mitos::parse_program(effect_order_two, mem);
	defer parsed_two.deinit();
	assert(parsed_one.ok() && parsed_two.ok());
	DeltaProgramBuildResult lowered_one = mitos::lower_delta_program(
		&parsed_one.program, mem
	);
	defer lowered_one.deinit();
	DeltaProgramBuildResult lowered_two = mitos::lower_delta_program(
		&parsed_two.program, mem
	);
	defer lowered_two.deinit();
	assert(lowered_one.ok() && lowered_two.ok());
	mitos::TypeDescriptor* function_one = null;
	mitos::TypeDescriptor* function_two = null;
	foreach (&descriptor : lowered_one.program.types.descriptors)
	{
		if (descriptor.kind
			== mitos::TypeDescriptorKind.TYPE_DESCRIPTOR_FUNCTION_INSTANCE
			&& descriptor.function_effects.required.len == 1
			&& descriptor.function_result == mitos::TYPE_ID_I64)
		{
			function_one = descriptor;
			break;
		}
	}
	foreach (&descriptor : lowered_two.program.types.descriptors)
	{
		if (descriptor.kind
			== mitos::TypeDescriptorKind.TYPE_DESCRIPTOR_FUNCTION_INSTANCE
			&& descriptor.function_effects.required.len == 1
			&& descriptor.function_result == mitos::TYPE_ID_I64)
		{
			function_two = descriptor;
			break;
		}
	}
	assert(function_one != null && function_two != null);
	assert(mitos::symbol_key_equal(&function_one.key, &function_two.key));
}


fn void nested_multishot_handler_tracks_distinct_closure_environments() @test
{
	String source = `effect Choice:
  multi choose() of I64
end
effect Reader:
  read() of I64
end
make():
  selected := Choice.choose()
  do() of I64 effect Reader:
    Reader.read() + selected
  end
end
main():
  f := handle make():
    Choice.choose(): spread(resume(0), resume(1))
    return(value of Function): value
  end
  handle f():
    Reader.read(): resume(40)
    return(value of Spread of I64): value
  end
end
`;
	assert_net_and_native_result(source, "spread(40, 41)");

	String singleton_source = `effect Choice:
  multi choose() of I64
end
effect Reader:
  read() of I64
end
make():
  selected := Choice.choose()
  do() of I64 effect Reader:
    Reader.read() + selected
  end
end
main():
  handle make():
    Choice.choose(): resume(0)
    return(value of Function): value
  end
end
`;
	MitosParseResult singleton = mitos::parse_program(singleton_source, mem);
	defer singleton.deinit();
	assert(singleton.ok());
	DeltaProgramBuildResult singleton_lowered = mitos::lower_delta_program(
		&singleton.program, mem
	);
	defer singleton_lowered.deinit();
	assert(singleton_lowered.ok());
	assert(!(singleton_lowered.program.feature_manifest.required
		& mitos::DELTA_FEATURE_DYNAMIC_EFFECT_CLOSURES));

	String mixed_path_source = `enum Route:
  A
  B
end
effect Choice:
  multi choose() of I64
end
effect Reader:
  read() of I64
end
main():
  handle match spread(A(), B()):
    A:
      selected := Choice.choose()
      do() of I64 effect Reader:
        Reader.read() + selected
      end
    B:
      do() of I64 effect Reader:
        Reader.read() + 10
      end
  end:
    Choice.choose(): resume(0)
    return(value of Spread of Function): value
  end
end
`;
	MitosParseResult mixed_path = mitos::parse_program(mixed_path_source, mem);
	defer mixed_path.deinit();
	assert(mixed_path.ok());
	DeltaProgramBuildResult mixed_path_lowered = mitos::lower_delta_program(
		&mixed_path.program, mem
	);
	defer mixed_path_lowered.deinit();
	assert(mixed_path_lowered.ok());
	assert(mixed_path_lowered.program.feature_manifest.required
		& mitos::DELTA_FEATURE_DYNAMIC_EFFECT_CLOSURES);
}


fn void multishot_continuations_preserve_handler_and_host_work_per_branch() @test
{
	String source = `effect Console:
  work(value of I64) of I64
end
effect Choice:
  multi choose() of I64
end
effect Inner:
  multi work(value of I64) of I64
end
choose_work():
  first := Choice.choose()
  second := Choice.choose()
  Inner.work(first * 10 + second)
end
main():
  handle choose_work():
    Choice.choose(): spread(resume(1), resume(2))
    Inner.work(value): resume(Console.work(value))
    return(value of I64): value
  end
end
`;
	MitosParseResult parsed = mitos::parse_program(source, mem);
	defer parsed.deinit();
	assert(parsed.ok());
	DeltaProgramBuildResult lowered = mitos::lower_delta_program(
		&parsed.program, mem
	);
	defer lowered.deinit();
	assert(lowered.ok());
	ReplayHostContext host = { };
 DeltaNetCompileResult compiled = delta_net_abstract_machine::compile_delta_nets(&lowered.program, &parsed.program, mem);
 defer compiled.deinit();
 assert(compiled.ok());
 DeltaNetExecution execution;
 assert(execution.init(&lowered.program, &compiled.image, mem));
 defer execution.deinit();
 assert(execution.host.register_handler(0, &record_replay_host_call, {}, &host));
 assert(execution.drive() == DELTA_REDUCTION_DONE);
 assert(execution.formatted == "spread(11, 22)");
 assert(host.calls == 4);
 long[4] expected = { 11, 12, 21, 22 };
 foreach (index, argument : host.arguments) assert(argument == expected[index]);
}


fn void recursive_parallel_execution_obeys_graph_step_budget() @test
{
	String source = `loop() of I64:
  parallel:
    value of I64 := loop()
    zero := 0
    value
  end
end
main():
  loop()
end
`;
 MitosParseResult parsed = mitos::parse_program(source, mem);
 defer parsed.deinit();
 assert(parsed.ok());
 DeltaProgramBuildResult lowered = mitos::lower_delta_program(&parsed.program, mem);
 defer lowered.deinit();
 assert(lowered.ok());
 DeltaNetCompileResult compiled = delta_net_abstract_machine::compile_delta_nets(&lowered.program, &parsed.program, mem);
 defer compiled.deinit();
 assert(compiled.ok());
 DeltaNetExecution execution;
 assert(execution.init(&lowered.program, &compiled.image, mem));
 defer execution.deinit();
 execution.config.max_steps = 128;
 assert(execution.drive() == DELTA_REDUCTION_STEP_LIMIT);
}


fn void parallel_snapshots_preserve_closure_and_aggregate_alias_identity() @test
{
	assert_net_and_native_result(
		`enum Holder:
  Holder(value)
end
enum Result:
  Result(closure_same, aggregate_same)
end
make(offset of I64):
  do() of I64:
    offset
  end
end
main():
  f := make(42)
  closure_alias := f
  holder := Holder(f)
  aggregate_alias := holder
  parallel:
    closure_same := f = closure_alias
    aggregate_same := holder = aggregate_alias
    Result(closure_same, aggregate_same)
  end
end
`,
		"Result(True, True)"
	);
}


fn void nested_handlers_preserve_outer_resume_scope() @test
{
	String[2] sources = {
		`effect Outer:
  get() of I64
end

effect Inner:
  ping() of I64
end

main():
  handle Outer.get():
    Outer.get():
      handle resume(42):
        Inner.ping(): resume(99)
        return(value of I64): value
      end
    return(value of I64): value
  end
end
`,
		`effect Outer:
  get() of I64
end

effect Inner:
  ping() of I64
end

main():
  handle Outer.get():
    Outer.get():
      handle 1:
        Inner.ping(): resume(99)
        return(value of I64): resume(value + 41)
      end
    return(value of I64): value
  end
end
`,
	};
	foreach (source : sources)
	{
		assert_net_and_native_result(source, "42");
	}
}


fn void incompatible_standard_host_is_unbound_and_aggregate_suspension_is_cancellable() @test
{
	String console_source = `effect Console:
  print(value of String) of I64
end
main():
  Console.print("must-not-print")
end
`;
 MitosParseResult console_parsed = mitos::parse_program(console_source, mem);
 defer console_parsed.deinit();
 assert(console_parsed.ok());
 DeltaProgramBuildResult console_lowered = mitos::lower_delta_program(&console_parsed.program, mem);
 defer console_lowered.deinit();
 assert(console_lowered.ok());
 DeltaNetCompileResult console_compiled = delta_net_abstract_machine::compile_delta_nets(&console_lowered.program, &console_parsed.program, mem);
 defer console_compiled.deinit();
 assert(console_compiled.ok());
 DeltaNetExecution console_execution;
 assert(console_execution.init(&console_lowered.program, &console_compiled.image, mem));
 defer console_execution.deinit();
 assert(console_execution.drive() == DELTA_REDUCTION_BLOCKED);
 DeltaNetExternalRequest request;
 assert(delta_net_abstract_machine::delta_net_request_peek(&console_execution.runtime, &request));
 assert(request.result_type == mitos::TYPE_ID_I64);
 assert(console_execution.host.snapshot().started == 0);

	String suspended_source = `type Box:
  value of I64
end
effect IO:
  wait() of Box
end
main():
  IO.wait()
end
`;
	MitosParseResult suspended_parsed = mitos::parse_program(
		suspended_source, mem
	);
	assert(suspended_parsed.ok());
	DeltaProgramBuildResult suspended_lowered = mitos::lower_delta_program(
		&suspended_parsed.program, mem
	);
	assert(suspended_lowered.ok());
	require_suspension(&suspended_lowered.program);
 DeltaNetCompileResult suspended_compiled = delta_net_abstract_machine::compile_delta_nets(&suspended_lowered.program, &suspended_parsed.program, mem);
 assert(suspended_compiled.ok());
 DeltaNetExecution execution;
 assert(execution.init(&suspended_lowered.program, &suspended_compiled.image, mem));
 assert(execution.drive() == DELTA_REDUCTION_BLOCKED);
 assert(delta_net_abstract_machine::delta_net_request_peek(&execution.runtime, &request));
 assert(request.result_type == mitos::find_type(&execution.metadata.types, "Box"));
 assert(execution.host.snapshot().started == 0);
 assert(delta_net_abstract_machine::delta_net_request_cancel(&execution.runtime, request.token));
 assert(!delta_net_abstract_machine::delta_net_request_cancel(&execution.runtime, request.token));
 assert(execution.deinit());
 suspended_compiled.deinit();
 suspended_lowered.deinit();
 suspended_parsed.deinit();
}


fn void captured_effectful_parallel_closure_preserves_host_source_order() @test
{
	String captured_source = `effect Reader:
  read() of I64
end

make(offset of I64):
  do() of I64 effect Reader:
    Reader.read() + offset
  end
end

main():
  handle parallel:
    f := make(1)
    zero := 0
    f()
  end:
    Reader.read(): resume(41)
    return(value of I64): value
  end
end
`;
	assert_net_and_native_result(captured_source, "42");

	String ordered_source = `effect IO:
  ready() of I64
end
emit() of I64:
  IO.ready()
end
main():
  emit()
end
`;
	MitosParseResult ordered_parsed = mitos::parse_program(
		ordered_source, mem
	);
	defer ordered_parsed.deinit();
	assert(ordered_parsed.ok());
	DeltaProgramBuildResult ordered_lowered = mitos::lower_delta_program(
		&ordered_parsed.program, mem
	);
	defer ordered_lowered.deinit();
	assert(ordered_lowered.ok());
 DeltaNetCompileResult compiled = delta_net_abstract_machine::compile_delta_nets(&ordered_lowered.program, &ordered_parsed.program, mem);
 defer compiled.deinit();
 assert(compiled.ok());
 for (usz mode = 0; mode < 2; mode++)
 {
  DeltaSourceOrderContext host = { .result = 42 };
  DeltaNetExecution execution;
  assert(execution.init(&ordered_lowered.program, &compiled.image, mem));
  defer execution.deinit();
  mitos_jit::NetNativeContext native;
  if (mode)
  {
   assert(native.init(&execution.runtime, mem));
   execution.config.leaf = &mitos_jit::delta_net_native_rewrite;
   execution.config.trusted_leaf = &mitos_jit::delta_net_native_rewrite;
   execution.config.prepare_leaf = &mitos_jit::delta_net_native_prepare;
   execution.config.trusted_prepare = &mitos_jit::delta_net_native_prepare;
   execution.config.leaf_context = &native;
  }
  defer { if (mode) native.deinit(); }
  assert(execution.host.register_handler(0, &record_delta_source_order, {}, &host));
  assert(execution.drive() == DELTA_REDUCTION_DONE);
  assert(execution.formatted == "42");
  assert(host.calls == 1);
 }
}

fn void net_execution_preserves_nominal_widening_for_outer_dispatch() @test
{
	assert_net_and_native_result(
		`abstract Animal
type Dog is Animal
widen(value of Dog) of Animal:
  value
end
classify(value of Animal) of I64:
  0
end
classify(value of Dog) of I64:
  1
end
main():
  classify(widen(Dog()))
end
`,
		"1"
	);
}

fn void recursive_generic_with_captured_closure_is_bounded_and_executes() @test
{
	assert_net_and_native_result(
		`enum Nat:
  Zero
  Next(rest of Nat)
end
walk(value of Nat, f of Function) of I64:
  match value:
    Zero: f()
    Next(rest): walk(rest, f)
  end
end
main():
  captured := 42
  f := do() of I64:
    captured
  end
  walk(Next(Next(Next(Next(Next(Next(Next(Next(
    Next(Next(Next(Next(Next(Next(Next(Next(Zero())))))))))))))))), f)
end
`,
		"42"
	);
}

fn void effectful_known_closure_lifts_over_spread() @test
{
	assert_net_and_native_result(
		`effect Reader:
  read() of I64
end
main():
  f := do(value of I64) of I64 effect Reader:
    Reader.read() + value
  end
  handle f(spread(1, 2)):
    Reader.read(): resume(40)
    return(value of Spread of I64): value
  end
end
`,
		"spread(41, 42)"
	);
}

fn void lambda_and_aggregate_type_assertions_reject_invalid_values() @test
{
	String[2] sources = {
		`main():
  f := do(value) of I64:
    value
  end
  f("wrong")
end
`,
		`main():
  assertType(spread(1, 2), I64)
end
`,
	};
	foreach (source : sources)
		assert_net_and_native_failure(source);
}

fn void integer_remainder_and_ordered_comparisons_preserve_signed_semantics() @test
{
	String[5] sources = {
		`main():
  (-9223372036854775807 - 1) % -1
end
`,
		`main():
  -2 < -1
end
`,
		`main():
  -1 <= -1
end
`,
		`main():
  0 > -1
end
`,
		`main():
  0 >= 0
end
`,
	};
	String[5] expected = { "0", "True", "True", "True", "True" };
	foreach (index, source : sources)
	{
		assert_net_and_native_result(source, expected[index]);
	}
	assert_net_and_native_failure(
		`main():
  "left" < "right"
end
`
	);
}

fn void parametric_nominal_parent_preserves_instance_arguments() @test
{
	String source = `abstract Parent of T
type Child of T is Parent of T:
  value of T
end
classify(value of Parent of I64) of I64:
  1
end
classify(value of Any) of I64:
  0
end
main():
  classify(Child(42))
end
`;
	MitosParseResult parsed = mitos::parse_program(source, mem);
	assert(parsed.ok());
	TypeRegistryBuildResult types =
		mitos::build_type_registry(&parsed.program, mem);
	assert(types.ok());
	mitos::TypeId parent = mitos::find_type(&types.registry, "Parent");
	mitos::TypeId child = mitos::find_type(&types.registry, "Child");
	assert(parent != mitos::TYPE_ID_INVALID
		&& child != mitos::TYPE_ID_INVALID);
	mitos::TypeId[1] i64_arguments = { mitos::TYPE_ID_I64 };
	mitos::TypeId[1] bool_arguments = { mitos::TYPE_ID_BOOL };
	mitos::TypeId parent_i64 = mitos::TYPE_ID_INVALID;
	mitos::TypeId parent_bool = mitos::TYPE_ID_INVALID;
	mitos::TypeId child_i64 = mitos::TYPE_ID_INVALID;
	assert(mitos::intern_type(

		&types.registry, parent, i64_arguments[..], &parent_i64
	));
	assert(mitos::intern_type(
		&types.registry, parent, bool_arguments[..], &parent_bool
	));
	assert(mitos::intern_type(
		&types.registry, child, i64_arguments[..], &child_i64
	));
	mitos::TypeCompatibilityBudget compatibility_budget =
		mitos::type_compatibility_budget(&types.registry);
	assert(mitos::type_is_subtype(
		&types.registry, child_i64, parent_i64, &compatibility_budget
	) == mitos::TypeCompatibilityResult.TYPE_COMPATIBLE);
	compatibility_budget = mitos::type_compatibility_budget(&types.registry);
	assert(mitos::type_is_subtype(
		&types.registry, child_i64, parent_bool, &compatibility_budget
	) == mitos::TypeCompatibilityResult.TYPE_MISMATCH);
	types.deinit();
	parsed.deinit();
	assert_net_and_native_result(source, "1");
}
fn void aot_rejects_forged_lambda_function_metadata() @test
{
	char[160] path_buffer;
	String path = unique_aot_test_path(path_buffer[..], "lambda-metadata");
	reserve_aot_test_path(path);
	defer (void)libc::remove(path.zstr_tcopy());
	String source = `main():
  f := do(value of I64) of I64:
    value
  end
  f(42)
end
`;
	MitosParseResult parsed = mitos::parse_program(source, mem);
	assert(parsed.ok());
	DeltaProgramBuildResult lowered =
		mitos::lower_delta_program(&parsed.program, mem);
	assert(lowered.ok());
	DeltaNetCompileResult compiled = delta_net_abstract_machine::compile_delta_nets(&lowered.program, &parsed.program, mem);
	defer compiled.deinit();
	assert(compiled.ok());
	MitosAotResult canonical = delta_net_abstract_machine::write_mitos_aot(
		&lowered.program, &compiled.image, path, mem
	);
	assert(canonical.status == MitosAotStatus.COMPLETE);
	canonical.free();

 DeltaNetSignature* lambda = null;
 foreach (&signature : compiled.image.signatures)
  if (!signature.internal && signature.parameters.len == 1) { lambda = signature; break; }
 assert(lambda != null);
 mitos::TypeId runtime_type = lambda.runtime_type;
 assert(runtime_type != mitos::TYPE_ID_I64);
 lambda.runtime_type = mitos::TYPE_ID_I64;
	MitosAotResult rejected = delta_net_abstract_machine::write_mitos_aot(
		&lowered.program, &compiled.image, path, mem
	);
	lambda.runtime_type = runtime_type;
	assert(rejected.status == MitosAotStatus.ERROR);
	rejected.free();
	lowered.deinit();
	parsed.deinit();
}


fn void aot_rejects_nominal_hierarchy_coherence_mutations() @test
{
	char[160] path_buffer;
	String path = unique_aot_test_path(path_buffer[..], "coherence-writer");
	reserve_aot_test_path(path);
	defer (void)libc::remove(path.zstr_tcopy());
	String source = `abstract Animal
abstract Mammal is Animal
type Dog is Mammal
pair(left of I64, right of I64) of I64:
  left + right
end
main():
  value := 1
  f := do(argument of I64) of I64:
    argument
  end
  parallel:
    left := f(value)
    right := pair(1, 2)
    left + right
  end
end
`;
	MitosParseResult parsed = mitos::parse_program(source, mem);
	assert(parsed.ok());
	DeltaProgramBuildResult lowered =
		mitos::lower_delta_program(&parsed.program, mem);
	assert(lowered.ok());
	DeltaNetCompileResult compiled = delta_net_abstract_machine::compile_delta_nets(&lowered.program, &parsed.program, mem);
	defer compiled.deinit();
	assert(compiled.ok());
	MitosAotResult canonical = delta_net_abstract_machine::write_mitos_aot(
		&lowered.program, &compiled.image, path, mem
	);
	assert(canonical.status == MitosAotStatus.COMPLETE);
	canonical.free();


	mitos::TypeDescriptor* animal = null;
	mitos::TypeDescriptor* mammal = null;
	mitos::TypeDescriptor* dog = null;
	foreach (&descriptor : lowered.program.types.descriptors)
	{
		if (descriptor.name == "Animal") animal = descriptor;
		if (descriptor.name == "Mammal") mammal = descriptor;
		if (descriptor.name == "Dog") dog = descriptor;
	}
	assert(animal != null && mammal != null && dog != null);
	mitos::TypeId dog_parent = dog.nominal_parent;
	dog.nominal_parent = mitos::TYPE_ID_I64;
	MitosAotResult concrete_parent =
		delta_net_abstract_machine::write_mitos_aot(
			&lowered.program, &compiled.image, path, mem
		);
	dog.nominal_parent = dog_parent;
	assert(concrete_parent.status == MitosAotStatus.ERROR);
	concrete_parent.free();
	mitos::TypeId animal_parent = animal.nominal_parent;
	animal.nominal_parent = mammal.id;
	MitosAotResult hierarchy_cycle =
		delta_net_abstract_machine::write_mitos_aot(
			&lowered.program, &compiled.image, path, mem
		);
	animal.nominal_parent = animal_parent;
	assert(hierarchy_cycle.status == MitosAotStatus.ERROR);
	hierarchy_cycle.free();

	lowered.deinit();
	parsed.deinit();
}

fn void resolved_effect_patterns_override_redundant_signature_text() @test
{
	char[160] path_buffer;
	String path = unique_aot_test_path(path_buffer[..], "signature-writer");
	reserve_aot_test_path(path);
	defer (void)libc::remove(path.zstr_tcopy());
	String source = `effect Console:
  print(value of String) of Unit
end
main():
  Console.print("x")
end
`;
	MitosParseResult parsed = mitos::parse_program(source, mem);
	assert(parsed.ok());
	DeltaProgramBuildResult lowered =
		mitos::lower_delta_program(&parsed.program, mem);
	assert(lowered.ok());
	DeltaNetCompileResult compiled = delta_net_abstract_machine::compile_delta_nets(&lowered.program, &parsed.program, mem);
	defer compiled.deinit();
	assert(compiled.ok());
	assert(lowered.program.effects.operations.len == 1);
	mitos::DeltaOperationDescriptor* operation =
		&lowered.program.effects.operations[0];
	assert(operation.parameter_patterns.len == 1);
	String parameter_text = operation.parameter_patterns[0];
	operation.parameter_patterns[0] =
		"Bool".copy(lowered.program.allocator);
	MitosAotResult parameter_rejected =
		delta_net_abstract_machine::write_mitos_aot(
			&lowered.program, &compiled.image, path, mem
		);
	assert(parameter_rejected.status == MitosAotStatus.ERROR);
	parameter_rejected.free();
	alloc::free(
		lowered.program.allocator, operation.parameter_patterns[0]
	);
	operation.parameter_patterns[0] = parameter_text;

	String result_text = operation.result_pattern;
	operation.result_pattern = "Bool".copy(lowered.program.allocator);
	MitosAotResult result_rejected =
		delta_net_abstract_machine::write_mitos_aot(
			&lowered.program, &compiled.image, path, mem
		);
	assert(result_rejected.status == MitosAotStatus.ERROR);
	result_rejected.free();

	alloc::free(lowered.program.allocator, operation.result_pattern);
	operation.parameter_patterns[0] = parameter_text;
	operation.result_pattern = result_text;
	lowered.deinit();
	parsed.deinit();
}

fn void host_cleanup_ignores_mutated_argument_metadata_and_failure_diagnostics_stay_bounded() @test
{
	String source = `effect IO:
  act(value of String) of I64
end
main():
  IO.act("payload")
end
`;
	MitosParseResult parsed = mitos::parse_program(source, mem);
	defer parsed.deinit();
	assert(parsed.ok());
	DeltaProgramBuildResult lowered = mitos::lower_delta_program(
		&parsed.program, mem
	);
	defer lowered.deinit();
	assert(lowered.ok());
	for (usz mode = 0; mode < 3; mode++)
	{
		AdversarialHostContext context = { .mode = (uint)mode };
  DeltaNetCompileResult compiled = delta_net_abstract_machine::compile_delta_nets(&lowered.program, &parsed.program, mem);
  defer compiled.deinit();
  assert(compiled.ok());
  DeltaNetExecution execution;
  assert(execution.init(&lowered.program, &compiled.image, mem));
  defer execution.deinit();
  assert(execution.host.register_handler(0, &adversarial_host_call, {}, &context));
  DeltaReductionStatus status = execution.drive();
		if (!mode)
		{
			assert(status == DELTA_REDUCTION_DONE);
			assert(execution.formatted == "42");
		}
		else
		{
			assert(status == DELTA_REDUCTION_RULE_ERROR);
			assert(execution.runtime.diagnostic.message.len > 0);
		}
		assert(context.calls == 1);
	}
}


fn void ready_string_and_type_results_validate_the_full_host_shape() @test
{
	String string_source = `effect IO:
  text() of String
end
main():
  IO.text()
end
`;
	MitosParseResult string_parsed =
		mitos::parse_program(string_source, mem);
	assert(string_parsed.ok());
	DeltaProgramBuildResult string_lowered =
		mitos::lower_delta_program(&string_parsed.program, mem);
	assert(string_lowered.ok());
	String malformed_string = (String)((char*)null)[0..1];
	DeltaHostValue[6] string_results = {
		{
			.kind = HOST_STRING,
			.type_id = mitos::TYPE_ID_STRING,
			.bytes = {},
		},
		{
			.kind = HOST_STRING,
			.type_id = mitos::TYPE_ID_STRING,
			.bytes = (char[])malformed_string,
		},
		{
			.kind = HOST_STRING,
			.type_id = mitos::TYPE_ID_INVALID,
			.bytes = {},
		},
		{
			.kind = HOST_I64,
			.type_id = mitos::TYPE_ID_STRING,
		},
  {
   .kind = HOST_BUFFER,
   .type_id = mitos::TYPE_ID_STRING,
  },
  {
   .kind = HOST_RESOURCE,
		},
	};
	foreach (index, result : string_results)
	{
		HostResultContext context = { .result = result };
  DeltaNetCompileResult compiled = delta_net_abstract_machine::compile_delta_nets(&string_lowered.program, &string_parsed.program, mem);
  defer compiled.deinit();
  assert(compiled.ok());
  DeltaNetExecution execution;
  assert(execution.init(&string_lowered.program, &compiled.image, mem));
  defer execution.deinit();
  assert(execution.host.register_handler(0, &return_configured_host_value, {}, &context));
  DeltaReductionStatus status = execution.drive();
		if (!index)
		{
			assert(status == DELTA_REDUCTION_DONE);
			assert(execution.formatted == "\"\"");
		}
		else
		{
			assert(status == DELTA_REDUCTION_RULE_ERROR);
			assert(execution.runtime.diagnostic.message.len > 0);
		}
		assert(context.calls == 1);
	}
	string_lowered.deinit();
	string_parsed.deinit();

	String type_source = `effect IO:
  reflected(marker of Type of Bool) of Type of I64
end
main():
  IO.reflected(typeOf(1 = 1))
end
`;
	MitosParseResult type_parsed = mitos::parse_program(type_source, mem);
	assert(type_parsed.ok());
	DeltaProgramBuildResult type_lowered =
		mitos::lower_delta_program(&type_parsed.program, mem);
	assert(type_lowered.ok());
	mitos::TypeId type_i64 = mitos::TYPE_ID_INVALID;
	mitos::TypeId type_bool = mitos::TYPE_ID_INVALID;
	foreach (&descriptor : type_lowered.program.types.descriptors)
	{
		if (descriptor.name != "Type" || descriptor.arguments.len != 1)
		{
			continue;
		}
		if (descriptor.arguments[0] == mitos::TYPE_ID_I64)
		{
			type_i64 = descriptor.id;
		}
		if (descriptor.arguments[0] == mitos::TYPE_ID_BOOL)
		{
			type_bool = descriptor.id;
		}
	}
	assert(type_i64 != mitos::TYPE_ID_INVALID);
	assert(type_bool != mitos::TYPE_ID_INVALID);
	DeltaHostValue[6] type_results = {
		{
			.kind = HOST_TYPE,
			.type_id = type_i64,
			.represented_type = mitos::TYPE_ID_I64,
		},
		{
			.kind = HOST_TYPE,
			.type_id = type_i64,
			.represented_type = mitos::TYPE_ID_INVALID,
		},
		{
			.kind = HOST_TYPE,
			.type_id = type_i64,
			.represented_type = (mitos::TypeId)0x7fff,
		},
		{
			.kind = HOST_TYPE,
			.type_id = mitos::TYPE_ID_INVALID,
			.represented_type = mitos::TYPE_ID_I64,
		},
		{
			.kind = HOST_TYPE,
			.type_id = mitos::TYPE_ID_I64,
			.represented_type = mitos::TYPE_ID_I64,
		},
		{
			.kind = HOST_TYPE,
			.type_id = type_bool,
			.represented_type = mitos::TYPE_ID_I64,
		},
	};
	foreach (index, result : type_results)
	{
		HostResultContext context = { .result = result };
  DeltaNetCompileResult compiled = delta_net_abstract_machine::compile_delta_nets(&type_lowered.program, &type_parsed.program, mem);
  defer compiled.deinit();
  assert(compiled.ok());
  DeltaNetExecution execution;
  assert(execution.init(&type_lowered.program, &compiled.image, mem));
  defer execution.deinit();
  assert(execution.host.register_handler(0, &return_configured_host_value, {}, &context));
  DeltaReductionStatus status = execution.drive();
		if (!index)
		{
			assert(status == DELTA_REDUCTION_DONE);
			assert(execution.formatted == "Type of I64");
		}
		else
		{
			assert(status == DELTA_REDUCTION_RULE_ERROR);
			assert(execution.runtime.diagnostic.message.len > 0);
		}
		assert(context.calls == 1);
	}
	type_lowered.deinit();
	type_parsed.deinit();
}

fn void parametric_nominal_parents_require_identity_forwarding() @test
{
	String[3] invalid_sources = {
		`abstract Wrapper of T
abstract Parent of T
type Child of T is Parent of Wrapper of T:
  value of T
end
main():
  1
end
`,
		`abstract Parent of T
type Child of T is Parent:
  value of T
end
main():
  1
end
`,
		`abstract Parent of (Left, Right)
type Child of (Left, Right) is Parent of (Right, Left):
  left of Left
  right of Right
end
main():
  1
end
`,
	};
	String[3] diagnostics = {
		"parametric nominal supertype arguments must forward child parameters in positional order",
		"parametric nominal supertype requires its declared 'of' arguments",
		"parametric nominal supertype arguments must forward child parameters in positional order",
	};
	foreach (index, source : invalid_sources)
	{
		MitosParseResult parsed = mitos::parse_program(source, mem);
		assert(parsed.ok());
		TypeRegistryBuildResult rejected =
			mitos::build_type_registry(&parsed.program, mem);
		assert(!rejected.ok());
		assert(rejected.diagnostics.len == 1);
		assert(rejected.diagnostics[0].message == diagnostics[index]);
		rejected.deinit();
		parsed.deinit();
	}

	MitosParseResult identity = mitos::parse_program(
		`abstract Parent of (Left, Right)
type Child of (Left, Right) is Parent of (Left, Right):
  left of Left
  right of Right
end
main():
  Child(1, True)
end
`,
		mem
	);
	assert(identity.ok());
	TypeRegistryBuildResult accepted =
		mitos::build_type_registry(&identity.program, mem);
	assert(accepted.ok());
	mitos::TypeId parent = mitos::find_type(&accepted.registry, "Parent");
	mitos::TypeId child = mitos::find_type(&accepted.registry, "Child");
	assert(parent != mitos::TYPE_ID_INVALID
		&& child != mitos::TYPE_ID_INVALID);
	mitos::TypeDescriptor* child_descriptor =
		mitos::type_descriptor(&accepted.registry, child);
	assert(child_descriptor != null);
	assert(child_descriptor.nominal_parent == parent);
	accepted.deinit();
	identity.deinit();
}


fn void declaration_binders_and_constructor_namespaces_are_unique() @test
{
	String[2] sources = {
		`effect State of (T, T):
  get() of T
end
main():
  1
end
`,
		`enum Token:
  Collision
end
type Collision
main():
  1
end
`,
	};
	String[2] diagnostics = {
		"duplicate effect type parameter",
		"concrete type constructor name collides with an enum variant",
	};
	foreach (index, source : sources)
	{
		MitosParseResult rejected = mitos::parse_program(source, mem);
		assert(!rejected.ok());
		assert(rejected.diagnostics.len == 1);
		assert(rejected.diagnostics[0].message == diagnostics[index]);
		rejected.deinit();
	}
}


fn void inapplicable_more_specific_method_cannot_replace_selected_candidate() @test
{
	assert_net_and_native_result(
		`sameTypePriority(left of T, right of T) of I64:
  1
end
sameTypePriority(left of Any, right of Any) of I64:
  2
end
main():
  arrayOf(I64, sameTypePriority(1, "x"), sameTypePriority(1, 2))
end
`,
		"[2, 1]"
	);
}

fn void application_overloads_and_generic_type_values_execute() @test
{
	assert_net_and_native_result(
		`abstract Parent of T
type Child of T is Parent of T:
  value of T
end
classify(value of Parent of I64) of I64:
  1
end
classify(value of Child of I64) of I64:
  2
end
main():
  classify(Child(42))
end
`,
		"2"
	);
	assert_net_and_native_failure(
		`abstract Parent of T
type Child of T is Parent of T:
  value of T
end
classify(value of Parent of I64) of I64:
  1
end
classify(value of Child of T) of I64:
  2
end
main():
  classify(Child(42))
end
`
	);
	assert_net_and_native_result(
		`reflect(value of T) of Type of T:
  T
end
main():
  reflect(42)
end
`,
		"Type of I64"
	);
}


fn void mutually_exclusive_one_shot_match_arms_may_each_resume() @test
{
	assert_net_and_native_result(
		`enum Choice:
  A
  B
end
effect Reader:
  read(choice of Choice) of I64
end
main():
  handle Reader.read(A()):
    Reader.read(choice):
      match choice:
        A: resume(41)
        B: resume(42)
      end
    return(value of I64): value
  end
end
`,
		"41"
	);
}


fn void aot_identifiers_fail_closed() @test
{
	char[160] artifact_buffer;
	char[160] forged_buffer;
	String artifact_path =
		unique_aot_test_path(artifact_buffer[..], "identifier-valid");
	String forged_path =
		unique_aot_test_path(forged_buffer[..], "identifier-forged");
	reserve_aot_test_path(artifact_path);
	reserve_aot_test_path(forged_path);
	defer (void)libc::remove(artifact_path.zstr_tcopy());
	defer (void)libc::remove(forged_path.zstr_tcopy());
	String unique_parameter = "hostileFieldName";
	String source = `type Payload:
  hostileFieldName of I64
end
identity(value of T) of T:
  value
end
main():
  identity(Payload(42))
end
`;
	MitosParseResult parsed = mitos::parse_program(source, mem);
	assert(parsed.ok());
	DeltaProgramBuildResult lowered =
		mitos::lower_delta_program(&parsed.program, mem);
	assert(lowered.ok());
	DeltaNetCompileResult compiled = delta_net_abstract_machine::compile_delta_nets(&lowered.program, &parsed.program, mem);
	defer compiled.deinit();
	assert(compiled.ok());
	MitosAotResult written = delta_net_abstract_machine::write_mitos_aot(
		&lowered.program, &compiled.image, artifact_path, mem
	);
	assert(written.status == MitosAotStatus.COMPLETE);
	written.free();
	MitosAotResult canonical =
		delta_net_abstract_machine::execute_mitos_aot(artifact_path, mem);
	assert(canonical.status == MitosAotStatus.COMPLETE);
	assert(canonical.result == "Payload(42)");
	canonical.free();
	char[] emitted = file::load(mem, artifact_path)!!;
	assert(emitted.len >= unique_parameter.len + 4);
	char[] forged = alloc::new_array(mem, char, (sz)emitted.len);

	usz identifier_matches = 0;
	for (usz offset = 0;
		offset <= emitted.len - unique_parameter.len - 4;
		offset++)
	{
		if (!test_u32_le_equals(
				emitted, offset, (uint)unique_parameter.len
			)
			|| (String)emitted[
				(offset + 4)..(offset + 3 + unique_parameter.len)
			] != unique_parameter)
		{
			continue;
		}
		identifier_matches++;
		foreach (index, byte : emitted)
		{
			forged[(usz)index] = byte;
		}
		forged[offset + 4] = '\n';
		file::save(forged_path, forged)!!;
		MitosAotResult control =
			delta_net_abstract_machine::execute_mitos_aot(forged_path, mem);
		assert(control.status == MitosAotStatus.ERROR);
		control.free();
		forged[offset + 4] = (char)0x80;
		file::save(forged_path, forged)!!;
		MitosAotResult non_ascii =
			delta_net_abstract_machine::execute_mitos_aot(forged_path, mem);
		assert(non_ascii.status == MitosAotStatus.ERROR);
		non_ascii.free();
	}
	assert(identifier_matches > 0);


	alloc::free(mem, forged);
	alloc::free(mem, emitted);
	lowered.deinit();
	parsed.deinit();
}


fn void assert_test_spans_equal(
	mitos::MitosSpan left,
	mitos::MitosSpan right
)
{
	assert(left.start.offset == right.start.offset);
	assert(left.start.row == right.start.row);
	assert(left.start.column == right.start.column);
	assert(left.end.offset == right.end.offset);
	assert(left.end.row == right.end.row);
	assert(left.end.column == right.end.column);
}


fn void net_and_aot_failures_preserve_nontrivial_source_spans() @test
{
	char[160] artifact_buffer;
	String artifact_path =
		unique_aot_test_path(artifact_buffer[..], "failure-span");
	reserve_aot_test_path(artifact_path);
	defer (void)libc::remove(artifact_path.zstr_tcopy());
	String source = `main():
  ignored := 0
  assertType("wrong", I64)
end
`;
	MitosParseResult parsed = mitos::parse_program(source, mem);
	assert(parsed.ok());
	DeltaProgramBuildResult lowered =
		mitos::lower_delta_program(&parsed.program, mem);
	assert(lowered.ok());
	DeltaNetCompileResult compiled = delta_net_abstract_machine::compile_delta_nets(&lowered.program, &parsed.program, mem);
	defer compiled.deinit();
	assert(compiled.ok());

 mitos::MitosSpan expected;
 bool found = false;
 foreach (&node : lowered.program.image.nodes)
  if (node.kind == mitos::DeltaNodeKind.DELTA_TYPE_ASSERT)
  { expected = lowered.program.spans[node.span - 1]; found = true; break; }
 assert(found);
 assert(expected.start.row == 3 && expected.start.column == 3);
 assert(expected.start.offset != expected.start.row);
 for (usz mode = 0; mode < 2; mode++)
 {
  DeltaNetExecution execution;
  assert(execution.init(&lowered.program, &compiled.image, mem));
  defer execution.deinit();
  mitos_jit::NetNativeContext native;
  if (mode)
  {
   assert(native.init(&execution.runtime, mem));
   execution.config.leaf = &mitos_jit::delta_net_native_rewrite;
   execution.config.trusted_leaf = &mitos_jit::delta_net_native_rewrite;
   execution.config.prepare_leaf = &mitos_jit::delta_net_native_prepare;
   execution.config.trusted_prepare = &mitos_jit::delta_net_native_prepare;
   execution.config.leaf_context = &native;
  }
  defer { if (mode) native.deinit(); }
  assert(execution.drive() == DELTA_REDUCTION_RULE_ERROR);
  assert_test_spans_equal(execution.runtime.diagnostic.span, expected);
 }

	MitosAotResult written = delta_net_abstract_machine::write_mitos_aot(
		&lowered.program, &compiled.image, artifact_path, mem
	);
	assert(written.status == MitosAotStatus.COMPLETE);
	written.free();
	MitosAotResult persisted =
		delta_net_abstract_machine::execute_mitos_aot(artifact_path, mem);
	assert(persisted.status == MitosAotStatus.ERROR);
	assert_test_spans_equal(persisted.diagnostic_span, expected);

	persisted.free();
	lowered.deinit();
	parsed.deinit();
}


fn void repeated_builtin_registry_and_lowering_preserve_declaration_identity() @test
{
	MitosParseResult parsed = mitos::parse_program(
		"type I64\nmain():\n  1\nend\n", mem
	);
	defer parsed.deinit();
	assert(parsed.ok());
	assert(parsed.program.types.len == 1);
	mitos::SymbolKey original = mitos::clone_symbol_key(
		&parsed.program.types[0].key, mem
	);
	defer original.deinit(mem);

	for (usz iteration = 0; iteration < 2; iteration++)
	{
		TypeRegistryBuildResult types =
			mitos::build_type_registry(&parsed.program, mem);
		assert(types.ok());
		assert(mitos::find_type(&types.registry, "I64")
			== mitos::TYPE_ID_I64);
		assert(mitos::symbol_key_equal(
			&parsed.program.types[0].key, &original
		));
		types.deinit();

		DeltaProgramBuildResult lowered =
			mitos::lower_delta_program(&parsed.program, mem);
		assert(lowered.ok());
		assert(mitos::symbol_key_equal(
			&parsed.program.types[0].key, &original
		));
		lowered.deinit();
	}
}


fn void lexical_factories_and_patterns_preserve_closure_provenance() @test
{
	String[4] sources = {
		`enum Token:
  Box(value of I64)
end
main():
  Box := do(value of I64) of I64:
    value + 1
  end
  typeOf := do(value of I64) of I64:
    value + 2
  end
  Box(19) + typeOf(20)
end
`,
		`effect Reader:
  read() of I64
end
main():
  make := do(offset of I64):
    do() of I64 effect Reader:
      Reader.read() + offset
    end
  end
  f := make(1)
  handle f():
    Reader.read(): resume(41)
    return(value of I64): value
  end
end
`,
		`enum Box:
  Box(value)
end
factory(value of T):
  Box(do() of T:
    value
  end)
end
main():
  match factory(42):
    Box(f): f()
  end
end
`,
		`enum Token:
  Box(value)
  Other(value)
end
effect Reader:
  read() of I64
end
main():
  Box := do(f of Function) of Token:
    Other(f)
  end
  token := Box(do() of I64 effect Reader:
    Reader.read()
  end)
  match token:
    Other(f):
      handle f():
        Reader.read(): resume(42)
        return(value of I64): value
      end
    Box(f): 0
  end
end
`,
	};
	foreach (source : sources) assert_net_and_native_result(source, "42");
}


fn void unreachable_effectful_callsite_does_not_pollute_pure_higher_order_call() @test
{
	assert_net_and_native_result(
		`effect Reader:
  read() of I64
end
apply(f of Function) of I64:
  f()
end
pure() of I64:
  apply(do() of I64:
    42
  end)
end
impure() of I64:
  apply(do() of I64 effect Reader:
    Reader.read()
  end)
end
main():
  pure()
end
`,
		"42"
	);
}


fn void closure_producers_reach_handler_completeness() @test
{
	String[4] sources = {
		`effect Reader:
  read() of I64
end
invoke(f of Function) of I64:
  handle f():
    return(value of I64): value
  end
end
main():
  f := do() of I64 effect Reader:
    Reader.read()
  end
  invoke(f)
end
`,
		`effect Reader:
  read() of I64
end
make():
  do() of I64 effect Reader:
    Reader.read()
  end
end
invoke(f of Function) of I64:
  handle f():
    return(value of I64): value
  end
end
main():
  invoke(make())
end
`,
		`effect Reader:
  read() of I64
end
invoke(f of Function) of I64:
  handle f():
    return(value of I64): value
  end
end
main():
  first := do() of I64 effect Reader:
    Reader.read()
  end
  second := do() of I64 effect Reader:
    Reader.read() + 1
  end
  invoke(spread(first, second))
end
`,
		`effect Reader:
  read() of I64
end
make():
  parallel:
    f := do() of I64:
      leaf()
    end
    zero := 0
    f
  end
end
invoke(f of Function) of I64:
  handle f():
    return(value of I64): value
  end
end
main():
  invoke(make())
end
leaf() of I64:
  Reader.read()
end
`,
	};
	foreach (source : sources)
	{
		MitosParseResult parsed = mitos::parse_program(source, mem);
		assert(parsed.ok());
		DeltaProgramBuildResult rejected =
			mitos::lower_delta_program(&parsed.program, mem);
		assert(!rejected.ok());
		bool missing = false;
		foreach (&diagnostic : rejected.diagnostics)
		{
			if (diagnostic.message == "handler is missing an operation clause")
			{
				missing = true;
			}
		}
		assert(missing);
		rejected.deinit();
		parsed.deinit();
	}
}


fn void handler_parameter_annotations_are_validated() @test
{
	String[2] sources = {
		`effect Reader:
  read(value of I64) of I64
end
main():
  handle Reader.read(1):
    Reader.read(value of String): resume(42)
    return(value of I64): value
  end
end
`,
		`effect Reader:
  read(value of I64) of I64
end
main():
  handle Reader.read(1):
    Reader.read(value of MissingType): resume(42)
    return(value of I64): value
  end
end
`,
	};
	String[2] expected = {
		"type assertion failed: expected String, received I64",
		"unknown nominal type",
	};
	foreach (index, source : sources)
	{
		MitosParseResult parsed = mitos::parse_program(source, mem);
		assert(parsed.ok());
		DeltaProgramBuildResult rejected =
			mitos::lower_delta_program(&parsed.program, mem);
		assert(!rejected.ok());
		bool found = false;
		foreach (&diagnostic : rejected.diagnostics)
		{
			if (diagnostic.message == expected[index]) found = true;
		}
		assert(found);
		rejected.deinit();
		parsed.deinit();
	}
}


fn void net_matches_concrete_parameterized_effect_instances() @test
{
	assert_net_and_native_result(
		`effect Echo of T:
  echo(value of T) of T
end
main() effect Echo of I64:
  handle Echo.echo(1):
    Echo.echo(value of I64): resume(value + 41)
    return(value of I64): value
  end
end
`,
		"42"
	);
}


fn void aot_container_nested_decode_and_typed_metadata_fail_closed() @test
{
	char[160] artifact_buffer;
	char[160] writer_buffer;
	char[160] forged_buffer;
	String artifact_path = unique_aot_test_path(
		artifact_buffer[..], "typed-mutations-valid"
	);
	String writer_path = unique_aot_test_path(
		writer_buffer[..], "typed-mutations-writer"
	);
	String forged_path = unique_aot_test_path(
		forged_buffer[..], "typed-mutations-forged"
	);
	reserve_aot_test_path(artifact_path);
	reserve_aot_test_path(writer_path);
	reserve_aot_test_path(forged_path);
	defer (void)libc::remove(artifact_path.zstr_tcopy());
	defer (void)libc::remove(writer_path.zstr_tcopy());
	defer (void)libc::remove(forged_path.zstr_tcopy());

	String source = `type InnerDecode of T:
  value of T
end
type OuterDecode of T:
  value of T
end
effect Reader:
  read() of I64
end
ask() of I64:
  Reader.read()
end
combine(value of OuterDecode of InnerDecode of I64, spare of I64) of I64:
  spare + 1
end
main():
  ignored := handle ask():
    Reader.read(): resume(0)
    return(value of I64): value
  end
  combine(OuterDecode(InnerDecode(1)), 41)
end
`;
	MitosParseResult parsed = mitos::parse_program(source, mem);
	defer parsed.deinit();
	assert(parsed.ok());
	DeltaProgramBuildResult lowered =
		mitos::lower_delta_program(&parsed.program, mem);
	defer lowered.deinit();
	assert(lowered.ok());
	DeltaNetCompileResult compiled = delta_net_abstract_machine::compile_delta_nets(&lowered.program, &parsed.program, mem);
	defer compiled.deinit();
	assert(compiled.ok());
	MitosAotResult written = delta_net_abstract_machine::write_mitos_aot(
		&lowered.program, &compiled.image, artifact_path, mem
	);
	assert(written.status == MitosAotStatus.COMPLETE);
	written.free();
	MitosAotResult valid = delta_net_abstract_machine::execute_mitos_aot(
		artifact_path, mem
	);
	assert(valid.status == MitosAotStatus.COMPLETE);
	assert(valid.result == "42");
	valid.free();

	char[] emitted = file::load(mem, artifact_path)!!;
	defer alloc::free(mem, emitted);
	char[] forged = alloc::new_array(mem, char, (sz)emitted.len);
	defer alloc::free(mem, forged);
	foreach (index, byte : emitted) forged[(usz)index] = byte;
	test_write_u32_le(forged, 12, 1);
	file::save(forged_path, forged)!!;
	MitosAotResult future_minor =
		delta_net_abstract_machine::execute_mitos_aot(forged_path, mem);
	assert(future_minor.status == MitosAotStatus.ERROR);
	future_minor.free();

	usz types_record = 0;
	usz types_payload = 0;
	usz types_length = 0;
	usz record_offset = 28;
	while (record_offset <= emitted.len && emitted.len - record_offset >= 16)
	{
		ulong payload_u64 = test_u64_le(emitted, record_offset + 8);
		assert(payload_u64 <= (ulong)usz::max);
		usz payload_length = (usz)payload_u64;
		assert(payload_length <= emitted.len - record_offset - 16);
		if (test_u32_le_equals(
			emitted, record_offset, (uint)mitos::DELTA_RECORD_TYPES
		))
		{
			types_record = record_offset;
			types_payload = record_offset + 16;
			types_length = payload_length;
			break;
		}
		record_offset += 16 + payload_length;
	}
	assert(types_record != 0 && types_payload != 0 && types_length > 1);
	usz removed_byte = types_payload + types_length - 1;
	assert(removed_byte < emitted.len);
	char[] partial_bytes = alloc::new_array(
		mem, char, (sz)(emitted.len - 1)
	);
	defer alloc::free(mem, partial_bytes);
	for (usz index = 0; index < removed_byte; index++)
	{
		partial_bytes[index] = emitted[index];
	}
	for (usz index = removed_byte; index < partial_bytes.len; index++)
	{
		partial_bytes[index] = emitted[index + 1];
	}
	test_write_u64_le(partial_bytes, 20, (ulong)partial_bytes.len);
	test_write_u64_le(
		partial_bytes, types_record + 8, (ulong)(types_length - 1)
	);
	file::save(forged_path, partial_bytes)!!;
	TrackingAllocator tracker;
	tracker.init(mem);
	MitosAotResult partial =
		delta_net_abstract_machine::execute_mitos_aot(forged_path, &tracker);
	assert(partial.status == MitosAotStatus.ERROR);
	partial.free();
	assert(tracker.allocation_count() == 0);
	assert(!tracker.has_leaks());
	tracker.free();

	assert(lowered.program.primitives.len > 0);
	mitos::DeltaPrimitiveDescriptor* primitive =
		&lowered.program.primitives[0];
	assert(primitive.name == "add");
	assert(primitive.parameters.len == 2);
	mitos::TypeId original_parameter = primitive.parameters[0];
	primitive.parameters[0] = mitos::TYPE_ID_BOOL;
	MitosAotResult primitive_type =
		delta_net_abstract_machine::write_mitos_aot(
			&lowered.program, &compiled.image, writer_path, mem
		);
	primitive.parameters[0] = original_parameter;
	assert(primitive_type.status == MitosAotStatus.ERROR);
	primitive_type.free();

 DeltaNetSignature* effectful = null;
 foreach (&signature : compiled.image.signatures)
  if (!signature.internal && signature.effects.required.len) { effectful = signature; break; }
 assert(effectful != null);
 mitos::EffectId original_effect = effectful.effects.required[0];
 effectful.effects.required[0] = (mitos::EffectId)0x7fffffff;
 MitosAotResult forged_effect = delta_net_abstract_machine::write_mitos_aot(&lowered.program, &compiled.image, writer_path, mem);
 effectful.effects.required[0] = original_effect;
 assert(forged_effect.status == MitosAotStatus.ERROR);
 forged_effect.free();
}


fn void aot_roundtrips_static_apply_provenance() @test
{
	char[160] factory_buffer;
	char[160] parameter_buffer;
	String factory_path = unique_aot_test_path(
		factory_buffer[..], "apply-factory"
	);
	String parameter_path = unique_aot_test_path(
		parameter_buffer[..], "apply-parameter"
	);
	reserve_aot_test_path(factory_path);
	reserve_aot_test_path(parameter_path);
	defer (void)libc::remove(factory_path.zstr_tcopy());
	defer (void)libc::remove(parameter_path.zstr_tcopy());
	String[2] sources = {
		`effect Reader:
  read() of I64
end
make():
  do() of I64 effect Reader:
    Reader.read()
  end
end
main():
  f := make()
  handle f():
    Reader.read(): resume(42)
    return(value of I64): value
  end
end
`,
		`effect Reader:
  read() of I64
end
run(f of Function) of I64:
  f()
end
main():
  handle run(do() of I64 effect Reader:
    Reader.read()
  end):
    Reader.read(): resume(42)
    return(value of I64): value
  end
end
`,
	};
	String[2] paths = { factory_path, parameter_path };
	foreach (source_index, source : sources)
	{
		MitosParseResult parsed = mitos::parse_program(source, mem);
		assert(parsed.ok());
		DeltaProgramBuildResult lowered =
			mitos::lower_delta_program(&parsed.program, mem);
		assert(lowered.ok());
		assert(!(lowered.program.feature_manifest.required
			& mitos::DELTA_FEATURE_DYNAMIC_EFFECT_CLOSURES));
		DeltaNetCompileResult compiled = delta_net_abstract_machine::compile_delta_nets(&lowered.program, &parsed.program, mem);
		defer compiled.deinit();
		assert(compiled.ok());
		MitosAotResult written =
			delta_net_abstract_machine::write_mitos_aot(
				&lowered.program, &compiled.image, paths[source_index], mem
			);
		assert(written.status == MitosAotStatus.COMPLETE);
		written.free();
		MitosAotResult executed =
			delta_net_abstract_machine::execute_mitos_aot(
				paths[source_index], mem
			);
		assert(executed.status == MitosAotStatus.COMPLETE);
		assert(executed.result == "42");
		executed.free();

		lowered.deinit();
		parsed.deinit();
	}
}


fn void aot_effect_operation_limit_is_symmetric_and_fail_closed() @test
{
	char[160] path_buffer;
	String path = unique_aot_test_path(
		path_buffer[..], "effect-operation-limit"
	);
	reserve_aot_test_path(path);
	defer (void)libc::remove(path.zstr_tcopy());

	DString source;
	source.init(mem);
	defer source.free();
	source.append_string("effect Many:\n");
	usz operation_limit = (usz)mitos::MITOS_MAX_EFFECT_OPERATIONS;
	for (usz index = 0; index < operation_limit; index++)
	{
		char[64] operation;
		source.append_string((String)io::bprintf(
			&operation, "  op%d() of I64\n", (long)index
		)!!);
	}
	source.append_string("end\nmain():\n  42\nend\n");

	MitosParseResult parsed = mitos::parse_program(source.str_view(), mem);
	assert(parsed.ok());
	DeltaProgramBuildResult lowered =
		mitos::lower_delta_program(&parsed.program, mem);
	assert(lowered.ok());
	assert(lowered.program.effects.effects.len == 1);
	mitos::DeltaEffectDescriptor* effect =
		&lowered.program.effects.effects[0];
	assert(effect.operations.len == operation_limit);
	DeltaNetCompileResult compiled = delta_net_abstract_machine::compile_delta_nets(&lowered.program, &parsed.program, mem);
	defer compiled.deinit();
	assert(compiled.ok());

	MitosAotResult written = delta_net_abstract_machine::write_mitos_aot(
		&lowered.program, &compiled.image, path, mem
	);
	assert(written.status == MitosAotStatus.COMPLETE);
	written.free();
	MitosAotResult boundary = delta_net_abstract_machine::execute_mitos_aot(
		path, mem
	);
	assert(boundary.status == MitosAotStatus.COMPLETE);
	assert(boundary.result == "42");
	boundary.free();
	char[] canonical = file::load(mem, path)!!;
	defer alloc::free(mem, canonical);

	mitos::OperationId[] original_operations = effect.operations;
	mitos::OperationId[] oversized = alloc::new_array(
		mem, mitos::OperationId, (sz)(operation_limit + 1)
	);
	defer alloc::free(mem, oversized);
	foreach (index, &operation : oversized)
	{
		*operation = original_operations[
			(usz)index < operation_limit ? (usz)index : operation_limit - 1
		];
	}
	effect.operations = oversized;
	MitosAotResult rejected = delta_net_abstract_machine::write_mitos_aot(
		&lowered.program, &compiled.image, path, mem
	);
	effect.operations = original_operations;
	assert(rejected.status == MitosAotStatus.ERROR);
	rejected.free();

	char[] retained = file::load(mem, path)!!;
	defer alloc::free(mem, retained);
	assert(retained.len == canonical.len);
	foreach (index, byte : retained) assert(byte == canonical[index]);
	lowered.deinit();
	parsed.deinit();
}


fn void immutable_state_handlers_are_lexical_and_branch_local() @test
{
	assert_net_and_native_result(
		`type StateResult:
  result of I64
  state of I64
end
type Unit
effect State of S:
  get() of S
  put(value of S) of Unit
end
update() of I64 effect State of I64:
  ignored := State.put(5)
  State.get() + 1
end
main() of StateResult effect State of I64:
  handle update() with state := 1:
    State.get(): resumeWithState(state, state)
    State.put(value of I64): resumeWithState(Unit(), value)
    return(value of I64): StateResult(value, state)
  end
end
`,
		"StateResult(6, 5)"
	);
	assert_net_and_native_result(
		`effect State of S:
  get() of S
end
inner() of I64 effect State of I64:
  handle State.get() with inner_state := 1:
    State.get(): resumeWithState(inner_state, inner_state)
    return(value of I64): value + inner_state
  end
end
main() of I64 effect State of I64:
  handle inner() with outer_state := 10:
    State.get(): resumeWithState(outer_state, outer_state)
    return(value of I64): value + outer_state
  end
end
`,
		"12"
	);
	assert_net_and_native_result(
		`effect State of S:
  multi get() of S
end
main() of I64 effect State of I64:
  handle State.get() with state := 1:
    State.get(): resumeWithState(state, state + 1) + resumeWithState(state, state + 10)
    return(value of I64): value + state
  end
end
`,
		"15"
	);
	assert_net_and_native_result(
		`effect Branch:
  multi choose() of I64
end
main() of Array of I64 effect Branch:
  gather(handle Branch.choose() with state := 1:
    Branch.choose(): spread(resumeWithState(10, state + 1), resumeWithState(20, state + 10))
    return(value of I64): value + state
  end)
end
`,
		"[12, 31]"
	);
	assert_net_and_native_result(
		`effect State of S:
  get() of S
end
main() of I64 effect State of I64:
  handle State.get() + 100 with state := 1:
    State.get(): state + 1
    return(value of I64): value + state
  end
end
`,
		"2"
	);
	assert_net_and_native_result(
		`effect Tick:
  tick() of I64
end
main() of I64:
  state := 7
  handle state with state := 1:
    Tick.tick(): resumeWithState(state, state)
    return(value of I64): value + state
  end
end
`,
		"8"
	);
	assert_net_and_native_result(
		`effect Outer:
  multi go() of I64
end
effect Inner:
  ping() of I64
end
main() of I64 effect Outer:
  handle Outer.go():
    Outer.go():
      handle 1 with state := 0:
        Inner.ping(): resumeWithState(state, state)
        return(value of I64): resume(value) + resume(value + 1)
      end
    return(value of I64): value
  end
end
`,
		"3"
	);
}

fn void affine_cells_freeze_and_reject_implicit_replication() @test
{
	String success = `effect Cells of T:
  create(initial of T) of Cell of T
  read(cell of Cell of T) of T
  write(cell of Cell of T, value of T) of Unit
  freeze(cell of Cell of T) of T
end
main() of I64 effect Cells of I64:
  cell := Cells.create(1)
  ignored := Cells.write(cell, 42)
  observed := Cells.read(cell)
  Cells.freeze(cell) + observed
end
`;
	assert_net_and_native_result(
		success,
		"84"
	);
	assert_net_and_native_result(
		`effect Cells of T:
  create(initial of T) of Cell of T
  read(cell of Cell of T) of T
  write(cell of Cell of T, value of T) of Unit
  freeze(cell of Cell of T) of T
end
finish(cell of Cell of I64) of I64 effect Cells of I64:
  Cells.freeze(cell)
end
main() of I64 effect Cells of I64:
  cell := Cells.create(42)
  finish(cell)
end
`,
		"42"
	);
	String discarded_branch = `enum Nat:
  Zero
  Next(rest of Nat)
end
effect Cells of T:
  create(initial of T) of Cell of T
  read(cell of Cell of T) of T
  write(cell of Cell of T, value of T) of Unit
  freeze(cell of Cell of T) of T
end
finish(depth of Nat, cell of Cell of I64) of I64 effect Cells of I64:
  match depth:
    Zero: Cells.freeze(cell)
    Next(rest): finish(rest, cell)
  end
end
main() of I64 effect Cells of I64:
  cell := Cells.create(42)
  finish(Next(Next(Zero())), cell)
end
`;
	MitosParseResult discarded_parsed = mitos::parse_program(discarded_branch, mem);
	defer discarded_parsed.deinit();
	assert(discarded_parsed.ok());
	DeltaProgramBuildResult discarded_lowered =
		mitos::lower_delta_program(&discarded_parsed.program, mem);
	defer discarded_lowered.deinit();
	assert(discarded_lowered.ok());
	DeltaNetCompileResult discarded_compiled =
		delta_net_abstract_machine::compile_delta_nets(
			&discarded_lowered.program, &discarded_parsed.program, mem);
	defer discarded_compiled.deinit();
	assert(discarded_compiled.ok());
	DeltaNetExecution discarded_execution;
	assert(discarded_execution.init(
		&discarded_lowered.program, &discarded_compiled.image, mem, 1));
	defer discarded_execution.deinit();
	assert(discarded_execution.drive() == DELTA_REDUCTION_DONE);
	assert(discarded_execution.formatted == "42");
	assert(discarded_execution.runtime.effects.alias_count == 0);
	foreach (&authority : discarded_execution.runtime.effects.authorities[
		:discarded_execution.runtime.effects.used])
	{
		assert(authority.state == NET_AUTH_RELEASED);
		assert(authority.aliases == 0);
	}
	assert_net_and_native_result(
		`effect Cells of T:
  create(initial of T) of Cell of T
  read(cell of Cell of T) of T
  write(cell of Cell of T, value of T) of Unit
  freeze(cell of Cell of T) of T
end
make(value of I64) of I64 effect Cells of I64:
  cell := Cells.create(value)
  Cells.freeze(cell)
end
main() of I64 effect Cells of I64:
  parallel:
    left := make(20)
    right := make(22)
    left + right
  end
end
`,
		"42"
	);

	assert_net_failure(
		`effect Cells of T:
  create(initial of T) of Cell of T
  read(cell of Cell of T) of T
  write(cell of Cell of T, value of T) of Unit
  freeze(cell of Cell of T) of T
end
type Wrapper:
  cell of Cell of I64
end
main() of I64 effect Cells of I64:
  cell := Cells.create(1)
  wrapped := Wrapper(cell)
  0
end
`
	);
	assert_net_failure(
		`effect Cells of T:
  create(initial of T) of Cell of T
  read(cell of Cell of T) of T
  write(cell of Cell of T, value of T) of Unit
  freeze(cell of Cell of T) of T
end
main() of I64 effect Cells of I64:
  cell := Cells.create(1)
  choices := spread(cell, cell)
  0
end
`
	);
	assert_net_failure(
		`effect Cells of T:
  create(initial of T) of Cell of T
  read(cell of Cell of T) of T
  write(cell of Cell of T, value of T) of Unit
  freeze(cell of Cell of T) of T
end
effect Choice:
  multi choose() of I64
end
main() of I64 effect (Cells of I64, Choice):
  cell := Cells.create(40)
  handle Choice.choose() with state := 0:
    Choice.choose(): resumeWithState(1, state) + resumeWithState(2, state)
    return(value of I64): Cells.freeze(cell) + value
  end
end
`
	);
	assert_net_failure(
		`effect Cells of T:
  create(initial of T) of Cell of T
  read(cell of Cell of T) of T
  write(cell of Cell of T, value of T) of Unit
  freeze(cell of Cell of T) of T
end
effect Supply:
  multi cell() of Cell of I64
end
use() of I64 effect Supply:
  ignored := Supply.cell()
  0
end
main() of I64 effect Cells of I64:
  handle use():
    Supply.cell():
      cell := Cells.create(42)
      resume(cell) + resume(cell)
    return(value of I64): value
  end
end
`
	);

	String frozen = `effect Cells of T:
  create(initial of T) of Cell of T
  read(cell of Cell of T) of T
  write(cell of Cell of T, value of T) of Unit
  freeze(cell of Cell of T) of T
end
main() of I64 effect Cells of I64:
  cell := Cells.create(1)
  frozen := Cells.freeze(cell)
  Cells.read(cell)
end
`;
	assert_net_and_native_failure(frozen);

	String shared = `effect Cells of T:
  create(initial of T) of Cell of T
  read(cell of Cell of T) of T
  write(cell of Cell of T, value of T) of Unit
  freeze(cell of Cell of T) of T
end
main() of I64 effect Cells of I64:
  cell := Cells.create(21)
  parallel:
    left := Cells.read(cell)
    right := Cells.read(cell)
    left + right
  end
end
`;
	assert_net_and_native_failure(shared);

	MitosParseResult malformed = mitos::parse_program(
		`effect Cells of T:
  create(initial of T) of T
end
main() of I64 effect Cells of I64:
  Cells.create(1)
end
`,
		mem
	);
	assert(malformed.ok());
	DeltaProgramBuildResult malformed_lowered =
		mitos::lower_delta_program(&malformed.program, mem);
	assert(!malformed_lowered.ok());
	assert(malformed_lowered.diagnostics.len == 1);
	assert(malformed_lowered.diagnostics[0].message
		== "main has an unhandled declared effect");
	malformed_lowered.deinit();
	malformed.deinit();
}


fn void state_and_cells_round_trip_aot() @test
{
	String[2] sources = {
		`effect State of S:
  get() of S
end
main() of I64 effect State of I64:
  handle State.get() with state := 20:
    State.get(): resumeWithState(state, state + 1)
    return(value of I64): value + state
  end
end
`,
		`effect Cells of T:
  create(initial of T) of Cell of T
  read(cell of Cell of T) of T
  write(cell of Cell of T, value of T) of Unit
  freeze(cell of Cell of T) of T
end
main() of I64 effect Cells of I64:
  cell := Cells.create(42)
  Cells.freeze(cell)
end
`,
	};
	String[2] expected = { "41", "42" };
	foreach (index, source : sources)
	{
		char[160] artifact_buffer;
		String artifact = unique_aot_test_path(
			artifact_buffer[..], index ? "phase4-cell" : "phase4-state"
		);
		defer (void)libc::remove(artifact.zstr_tcopy());
		MitosParseResult parsed = mitos::parse_program(source, mem);
		assert(parsed.ok());
		DeltaProgramBuildResult lowered =
			mitos::lower_delta_program(&parsed.program, mem);
		assert(lowered.ok());
		DeltaNetCompileResult compiled = delta_net_abstract_machine::compile_delta_nets(&lowered.program, &parsed.program, mem);
		defer compiled.deinit();
		assert(compiled.ok());
		MitosAotResult written =
			delta_net_abstract_machine::write_mitos_aot(
				&lowered.program, &compiled.image, artifact, mem
			);
		assert(written.status == MitosAotStatus.COMPLETE);
		written.free();
		MitosAotResult executed =
			delta_net_abstract_machine::execute_mitos_aot(artifact, mem);
		assert(executed.status == MitosAotStatus.COMPLETE);
		assert(executed.result == expected[index]);
		executed.free();
  if (!index)
  {
   DeltaNetOperation* handler = null;
   foreach (&operation : compiled.image.operations)
    if (operation.kind == NET_HANDLE && operation.stateful) { handler = operation; break; }
   assert(handler != null);
   uint arity = handler.arity;
   handler.arity = 0;
   MitosAotResult malformed = delta_net_abstract_machine::write_mitos_aot(&lowered.program, &compiled.image, artifact, mem);
   handler.arity = arity;
   assert(malformed.status == MitosAotStatus.ERROR);
   malformed.free();
   MitosAotResult retained = delta_net_abstract_machine::execute_mitos_aot(artifact, mem);
   assert(retained.status == MitosAotStatus.COMPLETE);
   assert(retained.result == expected[index]);
   retained.free();
  }
		lowered.deinit();
		parsed.deinit();
	}
}

struct IndependentGraphHost
{
 Atomic{uint} ready;
}

fn DeltaHostDisposition await_independent_graph(DeltaHostCall* call, void* context)
{
 IndependentGraphHost* state = context;
 // Bound a regression failure without making latency the asserted contract.
 // Success requires the second callback before this first call can return.
 for (uint i = 0; i < 5000 && !state.ready.load(); i++) { thread::sleep_ms(1)!!; }
 if (!state.ready.load())
 {
  call.diagnostic = "independent graph work stalled behind a pure native call";
  return DELTA_HOST_FAIL;
 }
 call.result = { .kind = HOST_I64, .type_id = mitos::TYPE_ID_I64, .integer = 10 };
 return DELTA_HOST_READY;
}

fn DeltaHostDisposition accept_independent_graph(DeltaHostCall* call, void* context)
{
 IndependentGraphHost* state = context;
 if (call.arguments.len != 1 || call.arguments[0].kind != HOST_I64
  || call.arguments[0].integer != 42)
 { return reject_test_host_call(call, "independent graph operand was not reduced"); }
 state.ready.store(1);
 call.result = { .kind = HOST_I64, .type_id = mitos::TYPE_ID_I64, .integer = 42 };
 return DELTA_HOST_READY;
}

fn DeltaHostDisposition fail_after_independent_graph(DeltaHostCall* call, void* context)
{
 DeltaHostDisposition result = await_independent_graph(call, context);
 if (result != DELTA_HOST_READY) return result;
 return reject_test_host_call(call, "earlier native failure");
}

fn void assert_independent_graph_progress(String source, String expected)
{
 MitosParseResult parsed = mitos::parse_program(source, mem);
 defer parsed.deinit();
 assert(parsed.ok());
 DeltaProgramBuildResult lowered = mitos::lower_delta_program(&parsed.program, mem);
 defer lowered.deinit();
 assert(lowered.ok());
 DeltaNetCompileResult compiled = delta_net_abstract_machine::compile_delta_nets(&lowered.program, &parsed.program, mem);
 defer compiled.deinit();
 assert(compiled.ok());
 IndependentGraphHost state;
 DeltaNetExecution execution;
 assert(execution.init(&lowered.program, &compiled.image, mem));
 defer execution.deinit();
 execution.config.workers = 4;
 assert(execution.host.register_handler(0, &await_independent_graph,
  { .observation = HOST_PURE, .reentrant = true, .blocking = true }, &state));
 assert(execution.host.register_handler(1, &accept_independent_graph,
  { .observation = HOST_PURE, .reentrant = true }, &state));
 assert(execution.drive() == DELTA_REDUCTION_DONE);
 assert(execution.formatted == expected);
}

fn void computed_native_operand_progresses_while_an_independent_pure_call_blocks() @test
{
 assert_independent_graph_progress(`effect IO:
  wait() of I64
  ready(value of I64) of I64
end
double(value of I64) of I64:
  value + value
end
main():
  arrayOf(I64, IO.wait(), IO.ready(double(21)))
end
`, "[10, 42]");
}

fn void recursive_nominal_operand_progresses_while_an_independent_pure_call_blocks() @test
{
 assert_independent_graph_progress(`effect IO:
  wait() of I64
  ready(value of I64) of I64
end
enum Nat:
  Zero
  Next(rest of Nat)
end
value(number of Nat) of I64:
  match number:
    Zero: 40
    Next(rest): 1 + value(rest)
  end
end
main():
  arrayOf(I64, IO.wait(), IO.ready(value(Next(Next(Zero())))))
end
`, "[10, 42]");
}

fn void wide_independent_operands_progress_while_a_pure_native_call_blocks() @test
{
 DString source;
 source.init(mem);
 defer source.free();
 source.append_string("effect IO:\n wait() of I64\n ready(value of I64) of I64\nend\n"
  "double(value of I64) of I64: value + value end\nmain():\n arrayOf(I64, IO.wait()");
 DString expected;
 expected.init(mem);
 defer expected.free();
 expected.append_string("[10");
 for (uint i = 0; i < 40; i++)
 {
  source.append_string(", 0");
  expected.append_string(", 0");
 }
 source.append_string(", IO.ready(double(21)))\nend\n");
 expected.append_string(", 42]");
 assert_independent_graph_progress(source.str_view(), expected.str_view());
}

fn void native_failure_precedes_later_nominal_errors() @test
{
 String[2] computations = {
  "take(Box(dynamic()))",
  "match boxed():\n    Zero: 0\n    Next(rest): 1\n  end",
 };
 foreach (computation : computations)
 {
  char[2048] buffer;
  String source = (String)io::bprintf(buffer[..], `effect IO:
  fail() of I64
  ready(value of I64) of I64
end
enum Nat:
  Zero
  Next(rest of Nat)
end
enum Boxed:
  Box(value of I64)
end
dynamic() of Any: "bad" end
boxed() of Any: Box(0) end
take(value of Boxed) of I64: 0 end
bad() of I64:
  %s
end
main():
  arrayOf(I64, IO.fail(), bad(), IO.ready(42))
end
`, computation)!!;
  MitosParseResult parsed = mitos::parse_program(source, mem);
  defer parsed.deinit();
  assert(parsed.ok());
  DeltaProgramBuildResult lowered = mitos::lower_delta_program(&parsed.program, mem);
  defer lowered.deinit();
  assert(lowered.ok());
  DeltaNetCompileResult compiled = delta_net_abstract_machine::compile_delta_nets(&lowered.program, &parsed.program, mem);
  defer compiled.deinit();
  assert(compiled.ok());
  IndependentGraphHost state;
  DeltaNetExecution execution;
  assert(execution.init(&lowered.program, &compiled.image, mem));
  defer execution.deinit();
  execution.config.workers = 4;
  assert(execution.host.register_handler(0, &fail_after_independent_graph,
   { .observation = HOST_PURE, .reentrant = true, .blocking = true }, &state));
  assert(execution.host.register_handler(1, &accept_independent_graph,
   { .observation = HOST_PURE, .reentrant = true }, &state));
  assert(execution.drive() == DELTA_REDUCTION_RULE_ERROR);
  assert(execution.runtime.diagnostic.message == "earlier native failure");
 }
}

fn void recursive_nominal_dispatch_with_captured_closure_stays_bounded() @test
{
	assert_net_and_native_result(
		`enum Tree:
  Leaf(value of I64)
  Branch(left of Tree, right of Tree)
end
visit(value of I64, project of Function) of I64:
  project(value)
end
visit(tree of Tree, project of Function) of I64:
  match tree:
    Leaf(value): visit(value, project)
    Branch(left, right): visit(left, project) + visit(right, project)
  end
end
main():
  bias := 3
  project := do(value of I64) of I64:
    value + bias
  end
  arrayOf(I64, visit(Branch(Leaf(1), Leaf(1)), project),
    visit(Branch(Leaf(1), Leaf(1)), project))
end
`,
		"[8, 8]"
	);
}

fn void recursive_specialization_retains_callback_effect_requirements() @test
{
	String[2] requirements = { "Reader", "Quiet" };
	foreach (required : requirements)
	{
		char[2048] buffer;
		String source = (String)io::bprintf(buffer[..],
			`effect Reader:
  read() of I64
end
effect Quiet:
  noop() of Unit
end
enum Nat:
  Zero
  Next(rest of Nat)
end
first(value of Nat, f of Function) of I64:
  second(value, do() of I64:
    f()
  end)
end
second(value of Nat, f of Function) of I64:
  match value:
    Zero: f()
    Next(rest): first(rest, do() of I64 effect Reader:
      Reader.read()
    end)
  end
end
run() of I64 effect %s:
  first(Next(Zero()), do() of I64:
    0
  end)
end
main():
  handle run():
    Reader.read(): resume(42)
    return(value of I64): value
  end
end
`, required)!!;
		MitosParseResult parsed = mitos::parse_program(source, mem);
		defer parsed.deinit();
		assert(parsed.ok());
		DeltaProgramBuildResult lowered = mitos::lower_delta_program(&parsed.program, mem);
		defer lowered.deinit();
		// A recursion cutoff must retain the callback's effect dependency,
		// not invent purity. The identical valid contract also excludes a
		// work-budget failure from satisfying the negative assertion.
		assert(lowered.ok() == (required == "Reader"));
		if (required == "Reader") assert_net_and_native_result(source, "42");
	}
}

fn DeltaHostDisposition blocking_text_result(DeltaHostCall* call, void* context)
{
 bool* fail = context;
 if (*fail)
 {
  call.diagnostic = "worker failure";
  return DELTA_HOST_FAIL;
 }
 call.result = { .kind = HOST_STRING, .type_id = mitos::TYPE_ID_STRING,
  .bytes = (char[])"worker payload" };
 return DELTA_HOST_READY;
}

fn void blocking_native_bytes_and_failures_retire_on_the_coordinator() @test
{
 MitosParseResult parsed = mitos::parse_program(`effect IO:
  text() of String
end
main(): IO.text() end
`, mem);
 defer parsed.deinit();
 assert(parsed.ok());
 DeltaProgramBuildResult lowered = mitos::lower_delta_program(&parsed.program, mem);
 defer lowered.deinit();
 assert(lowered.ok());
 DeltaNetCompileResult compiled = delta_net_abstract_machine::compile_delta_nets(&lowered.program, &parsed.program, mem);
 defer compiled.deinit();
 assert(compiled.ok());
 for (uint mode = 0; mode < 2; mode++)
 {
  bool fail = mode != 0;
  DeltaNetExecution execution;
  assert(execution.init(&lowered.program, &compiled.image, mem));
  defer execution.deinit();
  execution.config.workers = 4;
  assert(execution.host.register_handler(0, &blocking_text_result,
   { .observation = HOST_PURE, .reentrant = true, .blocking = true }, &fail));
  DeltaReductionStatus status = execution.drive();
  if (fail)
  {
   assert(status == DELTA_REDUCTION_RULE_ERROR);
   assert(execution.runtime.diagnostic.message == "worker failure");
  }
  else
  {
   assert(status == DELTA_REDUCTION_DONE);
   assert(execution.formatted == "\"worker payload\"");
  }
  assert(execution.host.counters.owned_bytes.load() == 0);
 }
}

struct ClassifierLeaseProbe
{
 DeltaNetRuntime* runtime;
 Net* net;
 NetRef incoming;
 Thread observer;
 Atomic{uint} finished;
 bool attempted;
 bool started;
 bool found;
 bool observed_before_return;
}

fn int classifier_lease_observer(void* context)
{
 ClassifierLeaseProbe* probe = (ClassifierLeaseProbe*)context;
 probe.found = probe.net.ports.contains_ref(probe.incoming);
 probe.finished.store(1);
 return 0;
}

fn DeltaLeafResult classifier_lease_leaf(Net* net, NetRef incoming, bool commit, void* context)
{
 ClassifierLeaseProbe* probe = (ClassifierLeaseProbe*)context;
 return delta_net_abstract_machine::delta_net_rewrite(net, incoming, commit, probe.runtime);
}

fn bool classifier_lease_prepare(Net* net, NetRef incoming, void* context)
{
 ClassifierLeaseProbe* probe = (ClassifierLeaseProbe*)context;
 return delta_net_abstract_machine::delta_net_prepare_leaf(net, incoming, probe.runtime);
}

fn bool classifier_replacement_prepare(Net* net, NetRef incoming, void* context)
{
 ClassifierLeaseProbe* probe = (ClassifierLeaseProbe*)context;
 if (!probe.attempted)
 {
  probe.attempted = true;
  probe.net = net;
  probe.incoming = incoming;
  if (catch probe.observer.create(&classifier_lease_observer, probe, { .stack_size = 64 * 1024 }))
  { return false; }
  probe.started = true;
  for (uint i = 0; i < 5000 && !probe.finished.load(); i++) { thread::sleep_ms(1)!!; }
  probe.observed_before_return = probe.finished.load() != 0;
 }
 return classifier_lease_prepare(net, incoming, context);
}

fn void replaced_preparation_classifier_can_wait_for_external_graph_observation() @test
{
 MitosParseResult parsed = mitos::parse_program(
  "double(value of I64) of I64: value + value end\n"
  "main(): arrayOf(I64, double(21), double(21)) end", mem);
 defer parsed.deinit();
 assert(parsed.ok());
 DeltaProgramBuildResult lowered = mitos::lower_delta_program(&parsed.program, mem);
 defer lowered.deinit();
 assert(lowered.ok());
 DeltaNetCompileResult compiled = delta_net_abstract_machine::compile_delta_nets(&lowered.program, &parsed.program, mem);
 defer compiled.deinit();
 assert(compiled.ok());
 DeltaNetExecution execution;
 assert(execution.init(&lowered.program, &compiled.image, mem));
 defer execution.deinit();
 ClassifierLeaseProbe probe = { .runtime = &execution.runtime };
 defer if (probe.started) { (void)probe.observer.join(); }
 execution.config.workers = 4;
 execution.config.leaf = &classifier_lease_leaf;
 execution.config.trusted_leaf = &classifier_lease_leaf;
 execution.config.leaf_context = &probe;
 execution.config.prepare_leaf = &classifier_lease_prepare;
 execution.config.trusted_prepare = &classifier_lease_prepare;
 // Replacing only the callback must revoke the earlier capability.
 execution.config.prepare_leaf = &classifier_replacement_prepare;
 DeltaReductionStatus status = execution.drive();
 if (probe.started) { (void)probe.observer.join(); probe.started = false; }
 assert(status == DELTA_REDUCTION_DONE);
 assert(execution.formatted == "[42, 42]");
 assert(probe.observed_before_return && probe.found);
}

struct TailSpaceSnapshot
{
 usz node_slots;
 usz demands;
 usz branches;
 usz assertions;
 usz continuations;
}

fn TailSpaceSnapshot tail_space_snapshot(String source, ulong budget, uint workers = 1)
{
 MitosParseResult parsed = mitos::parse_program(source, mem);
 defer parsed.deinit();
 assert(parsed.ok());
 DeltaProgramBuildResult lowered = mitos::lower_delta_program(&parsed.program, mem);
 defer lowered.deinit();
 assert(lowered.ok());
 DeltaNetCompileResult compiled =
  delta_net_abstract_machine::compile_delta_nets(&lowered.program, &parsed.program, mem);
 defer compiled.deinit();
 assert(compiled.ok());
 DeltaNetExecution execution;
 assert(execution.init(&lowered.program, &compiled.image, mem, 1));
 defer execution.deinit();
 execution.config.workers = workers;
 execution.config.max_steps = budget;
 assert(execution.drive() == DELTA_REDUCTION_STEP_LIMIT);
 TailSpaceSnapshot snapshot = { .node_slots = execution.net.nodes.next_id };
 for (SlotId id = 0; id < execution.net.nodes.next_id; id++)
 {
  if (!execution.net.nodes.contains_id(id)) continue;
  Node* node = execution.net.nodes.get_ref_id(id);
  if (node.type == NET_BRANCH_AGENT) snapshot.branches++;
  if (node.type == NET_DEMAND_AGENT) snapshot.demands++;
  if (node.type == NET_OPERATION_AGENT
   && node.agent.practical.descriptor == compiled.image.result_assertion)
  { snapshot.assertions++; }
  if (node.type == NET_FUNCTION_AGENT
   && node.agent.practical.descriptor == compiled.image.continuation_signature)
  { snapshot.continuations++; }
 }
 return snapshot;
}

fn void tail_calls_bound_live_contracts_while_non_tail_work_grows() @test
{
 String direct =
  "loop(value of I64) of I64:\n  loop(value)\nend\n"
  "main() of I64:\n  loop(42)\nend\n";
 String unannotated =
  "loop(value):\n  loop(value)\nend\n"
  "main():\n  loop(42)\nend\n";
 String explicit_any =
  "loop(value of Any) of Any:\n  loop(value)\nend\n"
  "main() of Any:\n  loop(42)\nend\n";
 String same_origin =
  "loop(value of I64) of I64:\n  loop(value)\nend\n"
  "main() of I64:\n  loop(spread(1, 2))\nend\n";
 String alternating =
  "abstract Animal\n"
  "type Dog is Animal\n"
  "call(action of Function) of Any:\n  action(action)\nend\n"
  "left(action of Function) of Animal:\n  call(action)\nend\n"
  "main() of Animal:\n"
  "  left(do(self of Function) of Dog:\n    left(self)\n  end)\nend\n";
 String non_tail =
  "loop(value):\n  loop(value) + 1\nend\n"
  "main():\n  loop(42)\nend\n";
 TailSpaceSnapshot direct_low = tail_space_snapshot(direct, 128);
 TailSpaceSnapshot direct_high = tail_space_snapshot(direct, 1024);
 TailSpaceSnapshot unannotated_low = tail_space_snapshot(unannotated, 128);
 TailSpaceSnapshot unannotated_high = tail_space_snapshot(unannotated, 1024);
 TailSpaceSnapshot explicit_any_low = tail_space_snapshot(explicit_any, 128);
 TailSpaceSnapshot explicit_any_high = tail_space_snapshot(explicit_any, 1024);
 TailSpaceSnapshot same_origin_low = tail_space_snapshot(same_origin, 128);
 TailSpaceSnapshot same_origin_high = tail_space_snapshot(same_origin, 1024);
 TailSpaceSnapshot alternating_low = tail_space_snapshot(alternating, 128);
 TailSpaceSnapshot alternating_high = tail_space_snapshot(alternating, 1024);
 TailSpaceSnapshot non_tail_low = tail_space_snapshot(non_tail, 128);
 TailSpaceSnapshot non_tail_high = tail_space_snapshot(non_tail, 1024);
 assert(direct_high.node_slots <= direct_low.node_slots + 8);
 assert(direct_high.demands <= direct_low.demands + 2
  && direct_high.assertions <= direct_low.assertions + 2
  && direct_high.continuations <= direct_low.continuations + 2);
 assert(unannotated_high.node_slots <= unannotated_low.node_slots + 8);
 assert(unannotated_high.demands <= unannotated_low.demands + 2
  && unannotated_high.assertions <= unannotated_low.assertions + 2
  && unannotated_high.continuations <= unannotated_low.continuations + 2);
 assert(explicit_any_high.node_slots <= explicit_any_low.node_slots + 8);
 assert(explicit_any_high.demands <= explicit_any_low.demands + 2
  && explicit_any_high.assertions <= explicit_any_low.assertions + 2
  && explicit_any_high.continuations <= explicit_any_low.continuations + 2);
 assert(same_origin_high.node_slots <= same_origin_low.node_slots + 8);
 assert(same_origin_high.demands <= same_origin_low.demands + 2
  && same_origin_high.branches <= same_origin_low.branches + 2
  && same_origin_high.assertions <= same_origin_low.assertions + 2
  && same_origin_high.continuations <= same_origin_low.continuations + 2);
 assert(alternating_high.node_slots <= alternating_low.node_slots + 8);
 assert(alternating_high.demands <= alternating_low.demands + 2
  && alternating_high.assertions <= alternating_low.assertions + 2
  && alternating_high.continuations <= alternating_low.continuations + 2);
 assert(non_tail_high.node_slots > non_tail_low.node_slots * 4);
 assert(non_tail_high.demands > non_tail_low.demands * 4);
}

fn void automatic_cpu_tail_calls_compact_prepared_continuation_carriers() @test
{
 String[2] cases = {
  "loop(value of I64) of I64:\n  loop(value)\nend\n"
   "main() of I64:\n  loop(42)\nend\n",
  "loop(value of I64) of I64:\n  loop(value + 0)\nend\n"
   "main() of I64:\n  loop(42)\nend\n",
 };
 foreach (source : cases)
 {
  TailSpaceSnapshot low = tail_space_snapshot(source, 128, 4);
  TailSpaceSnapshot high = tail_space_snapshot(source, 1024, 4);
  assert(high.node_slots <= low.node_slots + 8);
  assert(high.demands <= low.demands + 2
   && high.assertions <= low.assertions + 2
   && high.continuations <= low.continuations + 2);
 }
}

fn void same_origin_tail_calls_preserve_correlation_and_result_failure() @test
{
 assert_net_and_native_result(
  "enum Nat:\n  Zero\n  Next(rest of Nat)\nend\n"
  "walk(depth of Nat, value of I64) of I64:\n"
  "  match depth:\n"
  "    Zero: value\n"
  "    Next(rest): walk(rest, value)\n"
  "  end\n"
  "end\n"
  "main():\n"
  "  shared := spread(1, 2)\n"
  "  gather(walk(Next(Next(Zero())), shared) + shared)\n"
  "end\n",
  "[2, 4]");
 assert_net_and_native_failure(
  "enum Nat:\n  Zero\n  Next(rest of Nat)\nend\n"
  "dynamic(value):\n  value\nend\n"
  "bad(value of I64) of I64:\n  dynamic(\"wrong\")\nend\n"
  "walk(depth of Nat, value of I64) of I64:\n"
  "  match depth:\n"
  "    Zero: bad(value)\n"
  "    Next(rest): walk(rest, value)\n"
  "  end\n"
  "end\n"
  "main():\n"
  "  shared := spread(1, 2)\n"
  "  walk(Next(Next(Zero())), shared)\n"
  "end\n");
}

fn void tail_result_contract_reports_the_deepest_call_boundary() @test
{
 String source =
  "bad(value) of I64:\n  value\nend\n"
  "forward(value) of I64:\n  bad(value)\nend\n"
  "main():\n  forward(\"wrong\")\nend\n";
 MitosParseResult parsed = mitos::parse_program(source, mem);
 defer parsed.deinit();
 assert(parsed.ok());
 DeltaProgramBuildResult lowered = mitos::lower_delta_program(&parsed.program, mem);
 defer lowered.deinit();
 assert(lowered.ok());
 DeltaNetCompileResult compiled =
  delta_net_abstract_machine::compile_delta_nets(&lowered.program, &parsed.program, mem);
 defer compiled.deinit();
 assert(compiled.ok());
 for (usz mode = 0; mode < 2; mode++)
 {
  DeltaNetExecution execution;
  assert(execution.init(&lowered.program, &compiled.image, mem));
  defer execution.deinit();
  mitos_jit::NetNativeContext native;
  if (mode)
  {
   assert(native.init(&execution.runtime, mem));
   execution.config.leaf = &mitos_jit::delta_net_native_rewrite;
   execution.config.trusted_leaf = &mitos_jit::delta_net_native_rewrite;
   execution.config.prepare_leaf = &mitos_jit::delta_net_native_prepare;
   execution.config.trusted_prepare = &mitos_jit::delta_net_native_prepare;
   execution.config.leaf_context = &native;
  }
  defer { if (mode) native.deinit(); }
  assert(execution.drive() == DELTA_REDUCTION_RULE_ERROR);
  assert(execution.runtime.diagnostic.span.start.row == 5);
 }
 char[160] artifact_buffer;
 String artifact_path = unique_aot_test_path(artifact_buffer[..], "tail-result-contract");
 reserve_aot_test_path(artifact_path);
 defer (void)libc::remove(artifact_path.zstr_tcopy());
 MitosAotResult written = delta_net_abstract_machine::write_mitos_aot(
  &lowered.program, &compiled.image, artifact_path, mem);
 assert(written.status == MitosAotStatus.COMPLETE);
 written.free();
 MitosAotResult persisted = delta_net_abstract_machine::execute_mitos_aot(artifact_path, mem);
 assert(persisted.status == MitosAotStatus.ERROR);
 assert(persisted.diagnostic_span.start.row == 5);
 persisted.free();
}
