module mito;
import std::io;
import libc;

// ---- C Embedding API (`include/mito.h`)
//
// Exposes Mito to C, C++, Rust, Python, and other hosts via stable C-ABI
// functions exported from the Mito binary/library.

fn char* dup_c_string(String s) @private
{
	char* out = (char*)libc::malloc(s.len + 1);
	if (out == null) return null;
	if (s.len > 0) libc::memcpy(out, s.ptr, s.len);
	out[s.len] = 0;
	return out;
}

fn void mito_c_register_host(ZString effect_name, ZString op_name, MitoCHostCallback callback, void* user_data) @export("mito_register_host")
{
	if (!effect_name || !op_name) return;
	register_global_c_host(effect_name.str_view(), op_name.str_view(), callback, user_data);
}

fn void mito_c_unregister_host(ZString effect_name, ZString op_name) @export("mito_unregister_host")
{
	if (!effect_name || !op_name) return;
	unregister_global_c_host(effect_name.str_view(), op_name.str_view());
}

fn void mito_c_free_string(char* s) @export("mito_free_string")
{
	if (s != null) libc::free(s);
}

fn char* eval_program_to_c_string(Program* program, bool allow_ffi, uint agents, CInt* status_out) @private
{
	Term* main_call = program.call_without_arguments(tmem, "main");
	if (!main_call)
	{
		if (status_out) *status_out = 2;
		return dup_c_string("the program has no method `main()`");
	}
	Net net;
	net.init();
	defer net.free();
	net.definitions = &program.definitions;
	encode(&net, main_call);

	Jit jit;
	bool use_jit = jit.init();
	defer if (use_jit) jit.free();

	DString sink;
	sink.init(tmem);
	OutsideWorld world = { .output = &sink, .input = io::stdin() };
	world.foreign.disabled = !allow_ffi;
	defer world.free();

	Reduction reduction;
	if (agents > 1)
	{
		Workers workers;
		workers.init(agents);
		defer workers.free();
		reduction = program.reduce_with_the_outside_world(&net, &world, ulong::max, DEFAULT_MAX_CELLS, use_jit ? &jit : null, &workers);
	}
	else
	{
		reduction = program.reduce_with_the_outside_world(&net, &world, ulong::max, DEFAULT_MAX_CELLS, use_jit ? &jit : null);
	}
	if (world.stopped.len() > 0)
	{
		if (status_out) *status_out = 1;
		return dup_c_string(world.stopped.str_view());
	}
	if (reduction.outcome == ENDED_AT_A_CALL)
	{
		Term* call = readback_ending_call(tmem, &net, reduction.ending_call);
		DString report;
		report.init(tmem);
		if (status_out) *status_out = 1;
		if (call && program.report_ending_call(&report, call)) return dup_c_string(report.str_view());
		return dup_c_string("the run ended at a call that cannot be read");
	}
	if (reduction.outcome != NORMAL_FORM)
	{
		if (status_out) *status_out = 1;
		return dup_c_string(string::tformat("stopped before the end: %s", reduction.outcome));
	}
	Term* result = readback(tmem, &net);
	if (!result)
	{
		if (status_out) *status_out = 1;
		return dup_c_string("the reduced net is not canonical");
	}
	DString printed;
	printed.init(tmem);
	if (!program.print_result(&printed, result, true))
	{
		DString report;
		report.init(tmem);
		if (status_out) *status_out = 1;
		if (program.report_stopped(&report, result)) return dup_c_string(report.str_view());
		return dup_c_string(string::tformat("the result is not a value: %s", result.to_string(tmem)));
	}
	if (status_out) *status_out = 0;
	return dup_c_string(printed.str_view());
}

fn char* mito_c_eval_source(ZString source, CInt with_prelude, CInt allow_ffi, CInt* status_out) @export("mito_eval_source")
{
	if (!source)
	{
		if (status_out) *status_out = 2;
		return dup_c_string("source is null");
	}
	@pool()
	{
		Program program;
		defer program.free();
		if (catch program.translate(tmem, source.str_view(), with_prelude != 0))
		{
			if (status_out) *status_out = 2;
			return dup_c_string(program.error.describe(tmem));
		}
		return eval_program_to_c_string(&program, allow_ffi != 0, 1, status_out);
	};
}

fn char* mito_c_run_file(ZString path, CInt with_prelude, CInt allow_ffi, CInt agents, CInt* status_out) @export("mito_run_file")
{
	if (!path)
	{
		if (status_out) *status_out = 2;
		return dup_c_string("path is null");
	}
	uint agent_count = agents < 1 ? 1 : (agents > (CInt)MAX_AGENTS ? MAX_AGENTS : (uint)agents);
	@pool()
	{
		Program program;
		defer program.free();
		if (catch program.translate_file(tmem, path.str_view(), with_prelude != 0))
		{
			if (status_out) *status_out = 2;
			return dup_c_string(program.error.describe(tmem));
		}
		return eval_program_to_c_string(&program, allow_ffi != 0, agent_count, status_out);
	};
}
