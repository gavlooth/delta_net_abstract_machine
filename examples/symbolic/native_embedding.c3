module symbolic_native_embedding;

import delta_net_abstract_machine;
import delta_net_abstract_machine::mitos;
import delta_net_abstract_machine::mitos_jit;
import std::io::file;

extern fn long symbolic_embedding_llabs(long value) @cname("llabs");

fn delta_net_abstract_machine::DeltaHostDisposition symbolic_embedding_fail(
	delta_net_abstract_machine::DeltaHostCall* call,
	String diagnostic
)
{
	if (call) { call.diagnostic = diagnostic; }
	return delta_net_abstract_machine::DeltaHostDisposition.DELTA_HOST_FAIL;
}

fn void symbolic_embedding_print_diagnostic(
	String fallback,
	String message,
	mitos::MitosSpan span = {},
	String[] source_names = {}
)
{
	usz row = span.start.row > 0 ? (usz)span.start.row : 1;
	usz column = span.start.column > 0 ? (usz)span.start.column : 1;
	String origin = span.source_id && span.source_id <= source_names.len
		? source_names[span.source_id - 1] : fallback;
	io::eprintfn("%s:%d:%d: %s", origin, (long)row, (long)column, message);
}

fn delta_net_abstract_machine::DeltaHostDisposition symbolic_embedding_abs(
	delta_net_abstract_machine::DeltaHostCall* call,
	void* context
)
{
	(void)context;
	if (!call
		|| call.abi_major != delta_net_abstract_machine::DELTA_HOST_ABI_MAJOR
		|| call.abi_minor != delta_net_abstract_machine::DELTA_HOST_ABI_MINOR
		|| call.arguments.len != 1
		|| call.arguments[0].kind != delta_net_abstract_machine::DeltaHostValueKind.HOST_I64
		|| call.arguments[0].type_id != mitos::TYPE_ID_I64)
	{
		return symbolic_embedding_fail(call, "IO.abs received an unsupported ABI argument");
	}
	long value = call.arguments[0].integer;
	// libc llabs is undefined for the signed minimum. Reject before the call.
	if (value == long::min)
	{
		return symbolic_embedding_fail(call,
			"IO.abs rejects I64 minimum before libc llabs");
	}
	call.result = {
		.kind = delta_net_abstract_machine::DeltaHostValueKind.HOST_I64,
		.type_id = mitos::TYPE_ID_I64,
		.integer = symbolic_embedding_llabs(value),
	};
	return delta_net_abstract_machine::DeltaHostDisposition.DELTA_HOST_READY;
}

fn bool symbolic_embedding_exact_i64(mitos::TypePattern* pattern)
{
	return pattern
		&& pattern.kind == mitos::TypePatternKind.TYPE_PATTERN_EXACT
		&& !pattern.variable.len
		&& pattern.constructor == mitos::TYPE_ID_I64
		&& !pattern.arguments.len;
}

fn bool symbolic_embedding_find_abs(
	mitos::DeltaProgram* program,
	usz* dense
)
{
	if (!program || !dense || program.effects.operations.len != 1) { return false; }
	mitos::ModuleKey expected_native_owner = { .canonical = "mitos:source:symbolic_native" };
	bool found;
	foreach (index, &operation : program.effects.operations)
	{
		if (operation.name != "abs") { continue; }
		if (found
			|| operation.parameter_types.len != 1
			|| !symbolic_embedding_exact_i64(&operation.parameter_types[0])
			|| !symbolic_embedding_exact_i64(&operation.result_type)
			|| operation.host_kind != mitos::DeltaEffectHostKind.DELTA_EFFECT_EXTERNAL)
		{
			return false;
		}
		mitos::DeltaEffectDescriptor* effect;
		foreach (&candidate : program.effects.effects)
		{
			if (candidate.id == operation.effect) { effect = candidate; break; }
		}
		if (!effect
			|| !mitos::symbol_key_is_canonical(&effect.key)
			|| effect.key.kind != mitos::SymbolKind.SYMBOL_EFFECT
			|| effect.key.name != "IO"
			|| effect.parameters.len != 0
			|| effect.key.arity != 0
			|| effect.key.canonical_signature.len
			|| !mitos::module_key_equal(&effect.key.owner, &expected_native_owner)
			|| !mitos::source_module_is_known(
				&effect.key.owner, &program.module_key, program.source_modules)
			|| mitos::module_key_equal(&effect.key.owner, &program.module_key)
			|| !mitos::module_key_equal(&operation.key.owner, &effect.key.owner)
			|| !mitos::symbol_key_is_canonical(&operation.key)
			|| operation.key.kind != mitos::SymbolKind.SYMBOL_EFFECT_OPERATION
			|| operation.key.name != "abs"
			|| operation.key.arity != operation.parameter_types.len
			|| effect.operations.len != 1
			|| effect.operations[0] != operation.id)
		{
			return false;
		}
		*dense = (usz)index;
		found = true;
	}
	return found;
}

fn int symbolic_embedding_run(String source, String backend, String kernels = "")
{
	mitos::MitosParseResult parsed = mitos::load_source_program(source, mem);
	defer parsed.deinit();
	if (!parsed.ok())
	{
		foreach (&diagnostic : parsed.diagnostics)
		{
			symbolic_embedding_print_diagnostic(
				source, diagnostic.message, diagnostic.span, parsed.program.source_names);
		}
		return 1;
	}
	mitos::DeltaProgramBuildResult lowered = mitos::lower_delta_program(&parsed.program, mem);
	defer lowered.deinit();
	if (!lowered.ok())
	{
		foreach (&diagnostic : lowered.diagnostics)
		{
			symbolic_embedding_print_diagnostic(
				source, diagnostic.message, diagnostic.span, parsed.program.source_names);
		}
		return 1;
	}
	usz abs_dense;
	if (!symbolic_embedding_find_abs(&lowered.program, &abs_dense))
	{
		io::eprintfn("%s: source does not declare exactly one compatible IO.abs operation", source);
		return 1;
	}
	DeltaNetCompileResult compiled = delta_net_abstract_machine::compile_delta_nets(
		&lowered.program, &parsed.program, mem
	);
	defer compiled.deinit();
	if (!compiled.ok())
	{
		foreach (&diagnostic : compiled.diagnostics)
		{
			symbolic_embedding_print_diagnostic(
				source, diagnostic.message, diagnostic.span, parsed.program.source_names);
		}
		return 1;
	}
	uint workers = 0;
	bool specialize = false;
	bool use_vulkan = false;
	if (backend == "serial") { workers = 1; }
	else if (backend == "cpu") { workers = 4; }
	else if (backend == "jit") { workers = 4; specialize = true; }
	else if (backend == "vulkan") { workers = 1; use_vulkan = true; }
	else
	{
		io::eprintfn("unsupported backend '%s' (choose serial, cpu, jit, or vulkan)", backend);
		return 2;
	}
	uint[] shader_allocation = {};
	defer { if (shader_allocation.len) alloc::free(mem, shader_allocation); }
	uint[] shader_words = {};
	if (use_vulkan)
	{
		if (!kernels.len)
		{
			io::eprintfn("vulkan backend requires a SPIR-V KERNELS path");
			return 2;
		}
		long? size_result = file::get_size(kernels);
		if (catch size_result)
		{
			io::eprintfn("%s: unable to inspect Vulkan kernel module", kernels);
			return 1;
		}
		long size = size_result;
		if (size < 20 || size > 64 * 1024 * 1024 || size % 4)
		{
			io::eprintfn("%s: Vulkan kernel module must contain 20 bytes to 64 MiB of aligned SPIR-V", kernels);
			return 1;
		}
		uint[]? allocation = alloc::new_array_try(mem, uint, (usz)size / 4 + 1);
		if (catch allocation)
		{
			io::eprintfn("%s: unable to allocate bounded Vulkan kernel module", kernels);
			return 1;
		}
		shader_allocation = allocation;
		uint[] words = shader_allocation;
		char[]? loaded = file::load_buffer(kernels,
			((char*)words.ptr)[:(usz)words.len * 4]);
		if (catch loaded)
		{
			io::eprintfn("%s: unable to read bounded Vulkan kernel module", kernels);
			return 1;
		}
		char[] bytes = loaded;
		if (bytes.len != (usz)size || words[0] != 0x07230203)
		{
			io::eprintfn("%s: Vulkan kernel module changed while loading or is not SPIR-V", kernels);
			return 1;
		}
		shader_words = words[:(usz)size / 4];
	}
	DeltaNetExecution execution;
	defer execution.deinit();
	if (!execution.init(&lowered.program, &compiled.image, mem, workers))
	{
		symbolic_embedding_print_diagnostic(
			source, execution.runtime.diagnostic.message.len
				? execution.runtime.diagnostic.message : "executable net initialization failed",
			execution.runtime.diagnostic.span, lowered.program.source_names);
		return 1;
	}
	if (use_vulkan && !execution.init_vulkan(shader_words))
	{
		symbolic_embedding_print_diagnostic(
			source, execution.runtime.diagnostic.message.len
				? execution.runtime.diagnostic.message : "Vulkan initialization failed",
			execution.runtime.diagnostic.span, lowered.program.source_names);
		return 1;
	}
	execution.config.workers = workers;
	mitos_jit::NetNativeContext native;
	defer native.deinit();
	if (specialize)
	{
		if (!native.init(&execution.runtime, mem))
		{
			symbolic_embedding_print_diagnostic(source, native.diagnostic);
			return 1;
		}
		execution.config.leaf = &mitos_jit::delta_net_native_rewrite;
		execution.config.trusted_leaf = &mitos_jit::delta_net_native_rewrite;
		execution.config.prepare_leaf = &mitos_jit::delta_net_native_prepare;
		execution.config.trusted_prepare = &mitos_jit::delta_net_native_prepare;
		execution.config.leaf_context = &native;
	}
	delta_net_abstract_machine::DeltaHostContract contract = {
		.observation = delta_net_abstract_machine::DeltaHostObservation.HOST_PURE,
		.reentrant = true,
		.affinity = delta_net_abstract_machine::DeltaHostAffinity.HOST_ANY_WORKER,
		.blocking = false,
		.callbacks = delta_net_abstract_machine::DeltaHostCallbacks.HOST_NO_CALLBACKS,
		.lifetime = delta_net_abstract_machine::DeltaHostLifetime.HOST_BORROWED_CALL,
		.resource_result = false,
	};
	if (!execution.host.register_handler(abs_dense, &symbolic_embedding_abs, contract))
	{
		io::eprintfn("%s: unable to register validated IO.abs operation", source);
		return 1;
	}
	delta_net_abstract_machine::DeltaReductionStatus status = execution.drive();
	if (status != delta_net_abstract_machine::DeltaReductionStatus.DELTA_REDUCTION_DONE)
	{
		String diagnostic = execution.runtime.diagnostic.message.len
			? execution.runtime.diagnostic.message : execution.reduction.diagnostic;
		symbolic_embedding_print_diagnostic(
			source, diagnostic.len ? diagnostic : "executable net did not finish",
			execution.runtime.diagnostic.span, lowered.program.source_names);
		return 1;
	}
	io::printn(execution.formatted);
	return 0;
}

fn int main(String[] args)
{
	if (args.len < 2 || args.len > 4)
	{
		io::eprintn("usage: native_embedding SOURCE [serial|cpu|jit|vulkan [KERNELS]]");
		return 2;
	}
	String backend = args.len >= 3 ? args[2] : "serial";
	String kernels = args.len == 4 ? args[3] : "";
	if ((backend == "vulkan" && args.len != 4)
		|| (backend != "vulkan" && args.len == 4))
	{
		io::eprintn("usage: native_embedding SOURCE [serial|cpu|jit|vulkan [KERNELS]]");
		return 2;
	}
	return symbolic_embedding_run(args[1], backend, kernels);
}
