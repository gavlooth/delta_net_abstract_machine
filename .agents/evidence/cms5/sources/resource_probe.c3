module cms5_resource_probe;

import delta_net_abstract_machine;
import delta_net_abstract_machine::mitos;
import delta_net_abstract_machine::mitos_jit;
import std::io;
import std::io::file;
import libc;

struct LiveSnapshot
{
	usz nodes;
	usz ports;
	usz wires;
	usz nat_inputs;
	usz functions;
	usz demands;
	usz branches;
	usz assertions;
	usz continuations;
	usz authority_live;
	usz authority_used;
	usz authority_released;
	usz aliases;
	usz host_inflight;
	usz host_retained;
	usz host_owned_bytes;
}

fn void snapshot_max(LiveSnapshot* peak, LiveSnapshot current)
{
	if (current.nodes > peak.nodes) peak.nodes = current.nodes;
	if (current.ports > peak.ports) peak.ports = current.ports;
	if (current.wires > peak.wires) peak.wires = current.wires;
	if (current.nat_inputs > peak.nat_inputs) peak.nat_inputs = current.nat_inputs;
	if (current.functions > peak.functions) peak.functions = current.functions;
	if (current.demands > peak.demands) peak.demands = current.demands;
	if (current.branches > peak.branches) peak.branches = current.branches;
	if (current.assertions > peak.assertions) peak.assertions = current.assertions;
	if (current.continuations > peak.continuations) peak.continuations = current.continuations;
	if (current.authority_live > peak.authority_live) peak.authority_live = current.authority_live;
	if (current.authority_used > peak.authority_used) peak.authority_used = current.authority_used;
	if (current.authority_released > peak.authority_released) peak.authority_released = current.authority_released;
	if (current.aliases > peak.aliases) peak.aliases = current.aliases;
	if (current.host_inflight > peak.host_inflight) peak.host_inflight = current.host_inflight;
	if (current.host_retained > peak.host_retained) peak.host_retained = current.host_retained;
	if (current.host_owned_bytes > peak.host_owned_bytes) peak.host_owned_bytes = current.host_owned_bytes;
}

fn LiveSnapshot take_snapshot(DeltaNetExecution* execution)
{
	LiveSnapshot result = {
		.nodes = execution.net.nodes.live_count,
		.ports = execution.net.ports.live_count,
		.wires = execution.net.wires.live_count,
	};
	for (SlotId id = 0; id < execution.net.nodes.next_id; id++)
	{
		if (!execution.net.nodes.contains_id(id)) continue;
		Node* node = execution.net.nodes.get_ref_id(id);
		if (node.type == CONSTRUCTOR_AGENT) result.nat_inputs++;
		if (node.type == NET_FUNCTION_AGENT)
		{
			result.functions++;
			if (node.agent.practical.descriptor == execution.runtime.image.continuation_signature)
			{ result.continuations++; }
		}
		if (node.type == NET_DEMAND_AGENT) result.demands++;
		if (node.type == NET_BRANCH_AGENT) result.branches++;
		if (node.type == NET_OPERATION_AGENT
			&& node.agent.practical.descriptor == execution.runtime.image.result_assertion)
		{ result.assertions++; }
	}
	if (execution.runtime.effects)
	{
		result.aliases = execution.runtime.effects.alias_count;
		foreach (&authority : execution.runtime.effects.authorities[:execution.runtime.effects.used])
		{
			switch (authority.state)
			{
				case NET_AUTH_LIVE: result.authority_live++;
				case NET_AUTH_USED: result.authority_used++;
				case NET_AUTH_RELEASED: result.authority_released++;
			}
		}
	}
	result.host_inflight = execution.host.counters.inflight;
	result.host_retained = execution.host.counters.retained;
	result.host_owned_bytes = execution.host.counters.owned_bytes.load();
	return result;
}

fn void print_snapshot(String label, LiveSnapshot value)
{
	io::printfn(
		"%s nodes=%d ports=%d wires=%d completed_nat_input_nodes=%d functions=%d demands=%d branches=%d assertions=%d continuations=%d authority_live=%d authority_used=%d authority_released=%d aliases=%d host_inflight=%d host_retained=%d host_owned_bytes=%d",
		label, (long)value.nodes, (long)value.ports, (long)value.wires,
		(long)value.nat_inputs,
		(long)value.functions, (long)value.demands, (long)value.branches,
		(long)value.assertions, (long)value.continuations,
		(long)value.authority_live, (long)value.authority_used,
		(long)value.authority_released, (long)value.aliases,
		(long)value.host_inflight, (long)value.host_retained,
		(long)value.host_owned_bytes
	);
}

fn bool load_shader(String path, uint[]* allocation, uint[]* words)
{
	long? size_result = file::get_size(path);
	if (catch size_result) return false;
	long size = size_result;
	if (size < 20 || size > 64 * 1024 * 1024 || size % 4) return false;
	uint[]? allocated = alloc::new_array_try(mem, uint, (usz)size / 4 + 1);
	if (catch allocated) return false;
	*allocation = allocated;
	char[]? loaded = file::load_buffer(path, ((char*)(*allocation).ptr)[:(usz)(*allocation).len * 4]);
	if (catch loaded) return false;
	char[] bytes = loaded;
	if (bytes.len != (usz)size || (*allocation)[0] != 0x07230203) return false;
	*words = (*allocation)[:(usz)size / 4];
	return true;
}


fn int run_cell(String source_path, String backend, String kernels, String expected, bool trace)
{
	mitos::MitosParseResult parsed = mitos::load_source_program(source_path, mem);
	defer parsed.deinit();
	if (!parsed.ok())
	{
		foreach (&diagnostic : parsed.diagnostics)
		{ io::eprintfn("parse: %s", diagnostic.message); }
		return 10;
	}
	mitos::DeltaProgramBuildResult lowered = mitos::lower_delta_program(&parsed.program, mem);
	defer lowered.deinit();
	if (!lowered.ok())
	{
		foreach (&diagnostic : lowered.diagnostics)
		{ io::eprintfn("lower: %s", diagnostic.message); }
		return 11;
	}
	DeltaNetCompileResult compiled = delta_net_abstract_machine::compile_delta_nets(&lowered.program, &parsed.program, mem);
	defer compiled.deinit();
	if (!compiled.ok())
	{
		foreach (&diagnostic : compiled.diagnostics)
		{ io::eprintfn("compile: %s", diagnostic.message); }
		return 12;
	}

	uint workers = backend == "serial" ? 1 : backend == "vulkan" ? 1 : 4;
	bool native_mode = backend == "jit";
	bool vulkan_mode = backend == "vulkan";
	if (backend != "serial" && backend != "cpu4" && !native_mode && !vulkan_mode) return 2;
	uint[] shader_allocation = {};
	defer { if (shader_allocation.len) alloc::free(mem, shader_allocation); }
	uint[] shader_words = {};
	if (vulkan_mode && !load_shader(kernels, &shader_allocation, &shader_words)) return 13;

	DeltaNetExecution execution;
	defer execution.deinit();
	if (!execution.init(&lowered.program, &compiled.image, mem, workers)) return 14;
	execution.config.workers = workers;
	if (vulkan_mode && !execution.init_vulkan(shader_words)) return 15;
	mitos_jit::NetNativeContext native;
	defer { if (native.runtime) native.deinit(); }
	if (native_mode)
	{
		if (!native.init(&execution.runtime, mem)) return 16;
		execution.config.leaf = &mitos_jit::delta_net_native_rewrite;
		execution.config.trusted_leaf = &mitos_jit::delta_net_native_rewrite;
		execution.config.prepare_leaf = &mitos_jit::delta_net_native_prepare;
		execution.config.trusted_prepare = &mitos_jit::delta_net_native_prepare;
		execution.config.leaf_context = &native;
	}

	LiveSnapshot initial = take_snapshot(&execution);
	LiveSnapshot component_maxima = initial;
	DeltaReductionStatus status;
	if (trace)
	{
		for (usz observations = 0; observations < 2_000_000; observations++)
		{
			execution.config.max_steps = execution.steps + 1;
			status = execution.drive();
			snapshot_max(&component_maxima, take_snapshot(&execution));
			if (status == DELTA_REDUCTION_DONE) break;
			if (status != DELTA_REDUCTION_STEP_LIMIT)
			{
				io::eprintfn("status=%d diagnostic=%s", (long)status,
					execution.runtime.diagnostic.message.len ? execution.runtime.diagnostic.message : execution.reduction.diagnostic);
				return 17;
			}
		}
	}
	else
	{
		status = execution.drive();
	}
	LiveSnapshot final = take_snapshot(&execution);
	bool device_authority_retired = vulkan_mode && !execution.runtime.effects.used
		&& execution.runtime.effects.ordered_commits == 2;
	io::printfn("observation_mode=%s", trace ? "per-step-quiescent-trace" : "normal-uninterrupted-drive");
	print_snapshot("initial", initial);
	if (trace) print_snapshot("trace_component_maxima_not_simultaneous_snapshot", component_maxima);
	print_snapshot("final", final);
	io::printfn(
		"result=%s status=%d steps=%d cell_commits=%d device_authority_retired=%s host_submitted=%d host_completed=%d host_retired=%d host_cancelled=%d host_rejected=%d kernel_dispatches_current_field=%d device_steps=%d",
		execution.formatted, (long)status, (long)execution.steps,
		(long)execution.runtime.effects.ordered_commits, device_authority_retired,
		(long)execution.host.counters.submitted, (long)execution.host.counters.completed,
		(long)execution.host.counters.retired, (long)execution.host.counters.cancelled,
		(long)execution.host.counters.rejected_completions,
		(long)execution.vulkan.kernel_dispatches, (long)execution.vulkan.device_steps
	);
	if (status != DELTA_REDUCTION_DONE || execution.formatted != expected)
	{
		io::eprintfn("cell_status=%d reduction=%s runtime=%s",
			(long)status, execution.reduction.diagnostic,
			execution.runtime.diagnostic.message);
		return 18;
	}
	if (trace && component_maxima.authority_live != 1) return 19;
	if (final.authority_live || final.aliases
		|| final.authority_released != (usz)(device_authority_retired ? 0 : 1)
		|| execution.runtime.effects.ordered_commits != 2) return 19;
	return 0;
}

struct ForeignContext
{
	mitos::TypeId handle_type;
	DeltaHostResourceToken resource;
	DeltaNetRequestToken finish_token;
	DeltaNetRequestToken signal_token;
	usz retains;
	usz releases;
	usz create_calls;
	usz finish_calls;
	usz signal_calls;
	bool registration_active;
	bool registration_owner_live;
	usz registration_internal_leases;
}

fn bool foreign_retain(void* context)
{
	ForeignContext* state = (ForeignContext*)context;
	state.retains++;
	return true;
}

fn void foreign_release(void* context)
{
	ForeignContext* state = (ForeignContext*)context;
	state.releases++;
}

fn bool resource_token_equal(DeltaHostResourceToken left, DeltaHostResourceToken right)
{
	return left.high == right.high && left.low == right.low
		&& left.generation == right.generation && left.slot == right.slot;
}

fn DeltaHostDisposition foreign_create(DeltaHostCall* call, void* context)
{
	if (!call || !context || call.arguments.len) return DELTA_HOST_FAIL;
	ForeignContext* state = (ForeignContext*)context;
	state.create_calls++;
	if (!call.service.register_resource(
		state.handle_type, state, &foreign_retain, &foreign_release, &state.resource))
	{
		call.diagnostic = "resource registration failed";
		return DELTA_HOST_FAIL;
	}
	DeltaHostResource registered = call.service.resources[state.resource.slot];
	state.registration_active = registered.active;
	state.registration_owner_live = registered.owner_live;
	state.registration_internal_leases = registered.leases;
	call.result = {
		.kind = HOST_RESOURCE,
		.type_id = state.handle_type,
		.resource = state.resource,
	};
	return DELTA_HOST_READY;
}

fn DeltaHostDisposition foreign_finish(DeltaHostCall* call, void* context)
{
	if (!call || !context || call.arguments.len != 1
		|| call.arguments[0].kind != HOST_RESOURCE)
	{
		if (call) call.diagnostic = "finish received an invalid resource";
		return DELTA_HOST_FAIL;
	}
	ForeignContext* state = (ForeignContext*)context;
	if (call.arguments[0].type_id != state.handle_type
		|| !resource_token_equal(call.arguments[0].resource, state.resource))
	{
		call.diagnostic = "finish received unauthenticated resource authority";
		return DELTA_HOST_FAIL;
	}
	state.finish_calls++;
	state.finish_token = call.token;
	return DELTA_HOST_SUSPEND;
}

fn DeltaHostDisposition foreign_signal(DeltaHostCall* call, void* context)
{
	if (!call || !context || call.arguments.len)
	{
		if (call) call.diagnostic = "signal received unexpected arguments";
		return DELTA_HOST_FAIL;
	}
	ForeignContext* state = (ForeignContext*)context;
	state.signal_calls++;
	state.signal_token = call.token;
	return DELTA_HOST_SUSPEND;
}

fn bool find_foreign_operations(mitos::DeltaProgram* program, usz* create, usz* finish, usz* signal)
{
	bool found_create;
	bool found_finish;
	bool found_signal;
	foreach (index, &operation : program.effects.operations)
	{
		if (operation.name == "create" && !found_create)
		{
			*create = (usz)index;
			found_create = true;
		}
		else if (operation.name == "finish" && !found_finish)
		{
			*finish = (usz)index;
			found_finish = true;
		}
		else if (signal && operation.name == "signal" && !found_signal)
		{
			*signal = (usz)index;
			found_signal = true;
		}
	}
	return found_create && found_finish && (found_signal || !signal);
}

fn void attach_native(
	DeltaNetExecution* execution,
	mitos_jit::NetNativeContext* native
)
{
	execution.config.leaf = &mitos_jit::delta_net_native_rewrite;
	execution.config.trusted_leaf = &mitos_jit::delta_net_native_rewrite;
	execution.config.prepare_leaf = &mitos_jit::delta_net_native_prepare;
	execution.config.trusted_prepare = &mitos_jit::delta_net_native_prepare;
	execution.config.leaf_context = native;
}

fn void require_retained_completion(mitos::DeltaProgram* program)
{
	program.feature_manifest.required |= mitos::DELTA_FEATURE_SUSPENSION;
	program.feature_manifest.optional &= ~mitos::DELTA_FEATURE_SUSPENSION;
}
fn void print_parse_diagnostics(mitos::MitosParseResult* parsed)
{
	foreach (&diagnostic : parsed.diagnostics)
	{ io::eprintfn("parse: %s", diagnostic.message); }
}

fn void print_lower_diagnostics(mitos::DeltaProgramBuildResult* lowered)
{
	foreach (&diagnostic : lowered.diagnostics)
	{ io::eprintfn("lower: %s", diagnostic.message); }
}

fn int run_foreign_tail(String source_path, String backend, String kernels, bool trace)
{
	mitos::MitosParseResult parsed = mitos::load_source_program(source_path, mem);
	defer parsed.deinit();
	if (!parsed.ok()) { print_parse_diagnostics(&parsed); return 30; }
	mitos::DeltaProgramBuildResult lowered = mitos::lower_delta_program(&parsed.program, mem);
	defer lowered.deinit();
	if (!lowered.ok()) { print_lower_diagnostics(&lowered); return 31; }
	require_retained_completion(&lowered.program);
	DeltaNetCompileResult compiled = delta_net_abstract_machine::compile_delta_nets(&lowered.program, &parsed.program, mem);
	defer compiled.deinit();
	if (!compiled.ok()) return 32;
	usz create;
	usz finish;
	if (!find_foreign_operations(&lowered.program, &create, &finish, null)) return 33;

	uint workers = backend == "serial" ? 1 : backend == "vulkan" ? 1 : 4;
	bool native_mode = backend == "jit";
	bool vulkan_mode = backend == "vulkan";
	if (backend != "serial" && backend != "cpu4" && !native_mode && !vulkan_mode) return 2;
	uint[] shader_allocation = {};
	defer { if (shader_allocation.len) alloc::free(mem, shader_allocation); }
	uint[] shader_words = {};
	if (vulkan_mode && !load_shader(kernels, &shader_allocation, &shader_words)) return 34;

	DeltaNetExecution execution;
	defer execution.deinit();
	if (!execution.init(&lowered.program, &compiled.image, mem, workers)) return 35;
	execution.config.workers = workers;
	if (vulkan_mode && !execution.init_vulkan(shader_words)) return 36;
	mitos_jit::NetNativeContext native;
	defer native.deinit();
	if (native_mode)
	{
		if (!native.init(&execution.runtime, mem)) return 37;
		attach_native(&execution, &native);
	}
	ForeignContext context = {
		.handle_type = mitos::find_type(&lowered.program.types, "Handle"),
	};
	if (!context.handle_type) return 38;
	DeltaHostContract create_contract = {
		.observation = HOST_ORDERED,
		.affinity = HOST_ANY_WORKER,
		.resource_result = true,
	};
	DeltaHostContract finish_contract = {
		.observation = HOST_ORDERED,
		.affinity = HOST_ANY_WORKER,
		.callbacks = HOST_COMPLETION_CALLBACK,
		.lifetime = HOST_RETAINED_COMPLETION,
	};
	if (!execution.host.register_handler(create, &foreign_create, create_contract, &context)
		|| !execution.host.register_handler(finish, &foreign_finish, finish_contract, &context))
		{ return 39; }
	LiveSnapshot initial = take_snapshot(&execution);
	LiveSnapshot component_maxima = initial;
	DeltaReductionStatus status;
	if (trace)
	{
		for (usz observations = 0; observations < 2_000_000; observations++)
		{
			execution.config.max_steps = execution.steps + 1;
			status = execution.drive();
			snapshot_max(&component_maxima, take_snapshot(&execution));
			if (status == DELTA_REDUCTION_BLOCKED) break;
			if (status != DELTA_REDUCTION_STEP_LIMIT)
			{
				io::eprintfn("trace_status=%d reduction=%s runtime=%s",
					(long)status, execution.reduction.diagnostic,
					execution.runtime.diagnostic.message);
				return 40;
			}
		}
	}
	else
	{
		status = execution.drive();
	}
	io::printfn(
		"host_boundary status=%d create_calls=%d finish_calls=%d registration_retain_callbacks=%d releases=%d registration_active=%s registration_owner_live=%s registration_internal_leases=%d diagnostic=%s",
		(long)status, (long)context.create_calls, (long)context.finish_calls,
		(long)context.retains, (long)context.releases,
		context.registration_active, context.registration_owner_live,
		(long)context.registration_internal_leases,
		execution.runtime.diagnostic.message
	);
	if (status != DELTA_REDUCTION_BLOCKED || context.create_calls != 1
		|| context.finish_calls != 1 || context.retains != 1 || context.releases
		|| !context.registration_active || !context.registration_owner_live
		|| context.registration_internal_leases != 1)
		{ return 41; }
	DeltaHostResource suspended_resource =
		execution.host.resources[context.resource.slot];
	LiveSnapshot suspended = take_snapshot(&execution);
	DeltaHostValue value = { .kind = HOST_I64, .type_id = mitos::TYPE_ID_I64, .integer = 42 };
	DeltaNetRequestToken forged = context.finish_token;
	forged.low ^= 1;
	if (execution.host.complete(forged, value)
		|| !execution.host.complete(context.finish_token, value)
		|| execution.host.complete(context.finish_token, value))
		{ return 42; }
	if (trace)
	{
		for (usz observations = 0; observations < 2_000_000; observations++)
		{
			execution.config.max_steps = execution.steps + 1;
			status = execution.drive();
			snapshot_max(&component_maxima, take_snapshot(&execution));
			if (status == DELTA_REDUCTION_DONE) break;
			if (status != DELTA_REDUCTION_STEP_LIMIT) return 42;
		}
	}
	else
	{
		status = execution.drive();
	}
	LiveSnapshot final = take_snapshot(&execution);
	DeltaHostResource final_resource =
		execution.host.resources[context.resource.slot];
	if (trace) snapshot_max(&component_maxima, final);
	io::printfn("observation_mode=%s", trace ? "per-step-quiescent-trace" : "normal-uninterrupted-drive-to-host-boundary");
	print_snapshot("initial", initial);
	if (trace) print_snapshot("trace_component_maxima_not_simultaneous_snapshot", component_maxima);
	print_snapshot("suspended", suspended);
	print_snapshot("final", final);
	io::printfn(
		"result=%s status=%d steps=%d registration_owner_retain_callbacks=%d registration_active=%s registration_owner_live=%s registration_internal_leases=%d final_release_callbacks=%d suspended_resource_active=%s suspended_owner_live=%s suspended_internal_leases=%d final_resource_active=%s final_owner_live=%s final_internal_leases=%d host_submitted=%d host_completed=%d host_retired=%d host_cancelled=%d host_rejected=%d kernel_dispatches_current_field=%d device_steps=%d",
		execution.formatted, (long)status, (long)execution.steps,
		(long)context.retains, context.registration_active,
		context.registration_owner_live, (long)context.registration_internal_leases,
		(long)context.releases,
		suspended_resource.active, suspended_resource.owner_live,
		(long)suspended_resource.leases,
		final_resource.active, final_resource.owner_live,
		(long)final_resource.leases,
		(long)execution.host.counters.submitted, (long)execution.host.counters.completed,
		(long)execution.host.counters.retired, (long)execution.host.counters.cancelled,
		(long)execution.host.counters.rejected_completions,
		(long)execution.vulkan.kernel_dispatches, (long)execution.vulkan.device_steps
	);
	if (status != DELTA_REDUCTION_DONE || execution.formatted != "42"
		|| context.retains != 1 || context.releases != 1
		|| !suspended_resource.active || suspended_resource.owner_live
		|| !suspended_resource.leases
		|| final_resource.active || final_resource.owner_live || final_resource.leases
		|| final.authority_live || final.aliases || final.host_inflight
		|| final.host_retained || final.host_owned_bytes
		|| execution.host.counters.submitted != execution.host.counters.retired)
		{ return 43; }
	return 0;
}

fn int run_adverse(String source_path, bool cancel_first)
{
	mitos::MitosParseResult parsed = mitos::load_source_program(source_path, mem);
	defer parsed.deinit();
	if (!parsed.ok()) { print_parse_diagnostics(&parsed); return 50; }
	mitos::DeltaProgramBuildResult lowered = mitos::lower_delta_program(&parsed.program, mem);
	defer lowered.deinit();
	if (!lowered.ok()) { print_lower_diagnostics(&lowered); return 51; }
	require_retained_completion(&lowered.program);
	DeltaNetCompileResult compiled = delta_net_abstract_machine::compile_delta_nets(
		&lowered.program, &parsed.program, mem
	);
	defer compiled.deinit();
	if (!compiled.ok()) return 52;
	usz create;
	usz finish;
	if (!find_foreign_operations(&lowered.program, &create, &finish, null)) return 53;
	DeltaNetExecution execution;
	if (!execution.init(&lowered.program, &compiled.image, mem, 4)) return 54;
	ForeignContext context = {
		.handle_type = mitos::find_type(&lowered.program.types, "Handle"),
	};
	DeltaHostContract create_contract = {
		.observation = HOST_ORDERED,
		.affinity = HOST_ANY_WORKER,
		.resource_result = true,
	};
	DeltaHostContract finish_contract = {
		.observation = HOST_ORDERED,
		.affinity = HOST_ANY_WORKER,
		.callbacks = HOST_COMPLETION_CALLBACK,
		.lifetime = HOST_RETAINED_COMPLETION,
	};
	if (!execution.host.register_handler(create, &foreign_create, create_contract, &context)
		|| !execution.host.register_handler(finish, &foreign_finish, finish_contract, &context))
		{ return 55; }
	DeltaReductionStatus status = execution.drive();
	DeltaHostResource suspended_resource =
		execution.host.resources[context.resource.slot];
	if (status != DELTA_REDUCTION_BLOCKED || context.create_calls != 1
		|| context.finish_calls != 1 || context.retains != 1 || context.releases
		|| !suspended_resource.active || suspended_resource.owner_live
		|| !suspended_resource.leases)
		{ return 56; }
	DeltaHostValue value = {
		.kind = HOST_I64,
		.type_id = mitos::TYPE_ID_I64,
		.integer = 42,
	};
	if (!cancel_first)
	{
		if (!execution.host.complete(context.finish_token, value)
			|| !execution.host.cancel(context.finish_token)
			|| execution.host.complete(context.finish_token, value))
			{ return 57; }
		ulong submitted_before_shutdown = execution.host.counters.submitted;
		ulong retired_before_shutdown = execution.host.counters.retired;
		usz retained_before_shutdown = execution.host.counters.retained;
		if (retained_before_shutdown || submitted_before_shutdown != 2
			|| retired_before_shutdown != 1)
			{ return 58; }
		if (!execution.deinit() || context.releases != 1) return 59;
		io::printfn(
			"adverse=completion-recorded-then-cancel-before-pump request_order=%d cancellation_won_at_shutdown=True duplicate_completion_rejected=True retained_before_shutdown=%d submitted_before_shutdown=%d retired_before_shutdown=%d registration_retains=%d final_releases=%d",
			(long)context.finish_token.sequence,
			(long)retained_before_shutdown,
			(long)submitted_before_shutdown,
			(long)retired_before_shutdown,
			(long)context.retains, (long)context.releases
		);
		return 0;
	}
	if (!execution.host.cancel(context.finish_token)
		|| execution.host.cancel(context.finish_token)
		|| execution.host.complete(context.finish_token, value))
		{ return 60; }
	if (execution.deinit() || context.releases) return 61;
	if (!execution.host.acknowledge_cancel(context.finish_token)
		|| execution.host.acknowledge_cancel(context.finish_token))
		{ return 62; }
	if (!execution.deinit() || context.releases != 1) return 63;
	io::printfn(
		"adverse=cancel-before-completion request_order=%d duplicate_cancel_rejected=True completion_after_cancel_rejected=True deinit_before_ack_blocked=True registration_retains=%d final_releases=%d",
		(long)context.finish_token.sequence,
		(long)context.retains, (long)context.releases
	);
	return 0;
}

fn int run_resource_capacity(String source_path)
{
	mitos::MitosParseResult parsed = mitos::load_source_program(source_path, mem);
	defer parsed.deinit();
	if (!parsed.ok()) { print_parse_diagnostics(&parsed); return 80; }
	mitos::DeltaProgramBuildResult lowered = mitos::lower_delta_program(&parsed.program, mem);
	defer lowered.deinit();
	if (!lowered.ok()) { print_lower_diagnostics(&lowered); return 81; }
	DeltaNetCompileResult compiled = delta_net_abstract_machine::compile_delta_nets(&lowered.program, &parsed.program, mem);
	defer compiled.deinit();
	if (!compiled.ok()) return 82;
	DeltaNetExecution execution;
	defer execution.deinit();
	if (!execution.init(&lowered.program, &compiled.image, mem, 1)) return 83;
	ForeignContext context = {
		.handle_type = mitos::find_type(&lowered.program.types, "Handle"),
	};
	if (!context.handle_type) return 84;
	DeltaHostResourceToken[delta_net_abstract_machine::DELTA_HOST_MAX_RESOURCES] tokens;
	foreach (&token : tokens)
	{
		if (!execution.host.register_resource(
			context.handle_type, &context, &foreign_retain, &foreign_release, token))
			{ return 85; }
		if (execution.host.resource_context(*token) != &context) return 86;
	}
	DeltaHostResourceToken rejected;
	if (execution.host.register_resource(
		context.handle_type, &context, &foreign_retain, &foreign_release, &rejected))
		{ return 87; }
	DeltaHostResourceToken forged = tokens[0];
	forged.low ^= 1;
	if (execution.host.resource_context(forged)
		|| execution.host.release_resource(forged))
		{ return 88; }
	foreach (token : tokens)
	{
		if (!execution.host.release_resource(token)
			|| execution.host.release_resource(token))
			{ return 89; }
	}
	io::printfn(
		"resource_capacity accepted=%d rejected_next=True retains=%d releases=%d forged_rejected=True duplicate_release_rejected=True",
		(long)tokens.len, (long)context.retains, (long)context.releases
	);
	return context.retains == delta_net_abstract_machine::DELTA_HOST_MAX_RESOURCES
		&& context.releases == delta_net_abstract_machine::DELTA_HOST_MAX_RESOURCES ? 0 : 90;
}

fn int write_cell_artifact(String source_path, String artifact_path)
{
	mitos::MitosParseResult parsed = mitos::load_source_program(source_path, mem);
	defer parsed.deinit();
	if (!parsed.ok()) return 70;
	mitos::DeltaProgramBuildResult lowered = mitos::lower_delta_program(&parsed.program, mem);
	defer lowered.deinit();
	if (!lowered.ok()) return 71;
	DeltaNetCompileResult compiled = delta_net_abstract_machine::compile_delta_nets(&lowered.program, &parsed.program, mem);
	defer compiled.deinit();
	if (!compiled.ok()) return 72;
	MitosAotResult written = delta_net_abstract_machine::write_mitos_aot(
		&lowered.program, &compiled.image, artifact_path, mem
	);
	defer written.free();
	return written.status == MitosAotStatus.COMPLETE ? 0 : 73;
}

fn int run_source_free_cell(String source_path, String artifact_path, String expected)
{
	int result = write_cell_artifact(source_path, artifact_path);
	if (result) return result;
	if (libc::remove(source_path.zstr_tcopy())) return 74;
	MitosAotResult executed = delta_net_abstract_machine::execute_mitos_aot(artifact_path, mem);
	defer executed.free();
	io::printfn("source_free_aot status=%d result=%s diagnostic=%s",
		(long)executed.status, executed.result, executed.diagnostic);
	return executed.status == MitosAotStatus.COMPLETE && executed.result == expected ? 0 : 75;
}


fn int main(String[] args)
{
	if (args.len == 6 && (args[1] == "cell-normal" || args[1] == "cell-trace"))
	{ return run_cell(args[2], args[3], args[5], args[4], args[1] == "cell-trace"); }
	if (args.len == 5 && (args[1] == "cell-normal" || args[1] == "cell-trace"))
	{ return run_cell(args[2], args[3], "", args[4], args[1] == "cell-trace"); }
	if (args.len == 5 && (args[1] == "foreign-normal" || args[1] == "foreign-trace"))
	{ return run_foreign_tail(args[2], args[3], args[4], args[1] == "foreign-trace"); }
	if (args.len == 4 && (args[1] == "foreign-normal" || args[1] == "foreign-trace"))
	{ return run_foreign_tail(args[2], args[3], "", args[1] == "foreign-trace"); }
	if (args.len == 4 && args[1] == "adverse")
	{ return run_adverse(args[2], args[3] == "cancel"); }
	if (args.len == 3 && args[1] == "resource-capacity")
	{ return run_resource_capacity(args[2]); }
	if (args.len == 5 && args[1] == "aot-cell")
	{ return run_source_free_cell(args[2], args[3], args[4]); }
	io::eprintn(
		"usage: resource_probe cell-normal|cell-trace SOURCE BACKEND EXPECTED [KERNELS] | foreign-normal|foreign-trace SOURCE BACKEND [KERNELS] | adverse SOURCE complete|cancel | resource-capacity SOURCE | aot-cell DISPOSABLE_SOURCE ARTIFACT EXPECTED"
	);
	return 2;
}
