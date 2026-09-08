module delta_net_abstract_machine;

import delta_net_abstract_machine::mitos;
import delta_net_abstract_machine::mitos_jit;
import std::core::main_stub;
import std::io;
import std::io::file;

const usz MAX_SOURCE_BYTES = 16 * 1024 * 1024;
const usz MAX_THREADS = 256;
const String CLI_USAGE = `usage:
  mitos run FILE [--threads N]
  mitos jit FILE
  mitos vulkan FILE KERNELS
  mitos check FILE
  mitos eval SOURCE
  mitos repl
  mitos aot FILE OUTPUT
  mitos aot-run ARTIFACT`;

const usz TERMINAL_DIAGNOSTIC_FIELD_MAX_BYTES = 4096;
const String TERMINAL_DIAGNOSTIC_HEX = "0123456789abcdef";

fn void terminal_eprint_field(String field)
{
	usz escaped_bytes = 0;
	usz segment_start = 0;
	foreach (index, character : field)
	{
		bool escape = (usz)character < 0x20 || (usz)character >= 0x7f;
		usz encoded_bytes = escape ? 4 : 1;
		if (encoded_bytes > TERMINAL_DIAGNOSTIC_FIELD_MAX_BYTES - escaped_bytes)
		{
			if (segment_start < (usz)index)
			{
				io::eprint(field[segment_start:(usz)index - segment_start]);
			}
			io::eprint("...");
			return;
		}
		escaped_bytes += encoded_bytes;
		if (!escape) continue;
		if (segment_start < (usz)index)
		{
			io::eprint(field[segment_start:(usz)index - segment_start]);
		}
		usz byte = (usz)character;
		char[4] escaped = {
			'\\', 'x',
			TERMINAL_DIAGNOSTIC_HEX[byte >> 4],
			TERMINAL_DIAGNOSTIC_HEX[byte & 0x0f],
		};
		io::eprint((String)escaped[..]);
		segment_start = (usz)index + 1;
	}
	if (segment_start < field.len)
	{
		io::eprint(field[segment_start:field.len - segment_start]);
	}
}

enum CliMode : char
{
	CLI_RUN,
	CLI_JIT,
	CLI_CHECK,
	CLI_AOT,
 CLI_VULKAN,
}

fn int usage()
{
	io::eprintn(CLI_USAGE);
	return 2;
}

fn bool parse_thread_count(String text, usz* result)
{
	if (!text.len) return false;
	usz value = 0;
	foreach (character : text)
	{
		if (character < '0' || character > '9') return false;
		usz digit = (usz)(character - '0');
		if (value > (MAX_THREADS - digit) / 10) return false;
		value = value * 10 + digit;
	}
	if (!value || value > MAX_THREADS) return false;
	*result = value;
	return true;
}

fn void print_diagnostic(
	String source_name,
	String message,
	MitosSpan span = { },
	String[] source_names = {}
)
{
	usz row = span.start.row > 0 ? (usz)span.start.row : 1;
	usz column = span.start.column > 0 ? (usz)span.start.column : 1;
	String origin = span.source_id && span.source_id <= source_names.len
		? source_names[span.source_id - 1] : source_name;
	terminal_eprint_field(origin);
	io::eprintf(":%d:%d: ", (long)row, (long)column);
	terminal_eprint_field(message);
	io::eprintn("");
}


fn void print_diagnostics(String source_name, MitosDiagnostic[] diagnostics, String[] source_names = {})
{
	foreach (&diagnostic : diagnostics)
	{
		print_diagnostic(source_name, diagnostic.message, diagnostic.span, source_names);
	}
}


fn int run_delta(String source_name, DeltaProgram* program, DeltaExecutableImage* image,
 usz threads, bool specialize = false, uint[] vulkan_shader = {})
{
 DeltaNetExecution execution;
 defer execution.deinit();
 if (!execution.init(program, image, mem)
  || (vulkan_shader.len && !execution.init_vulkan(vulkan_shader)))
 {
  print_diagnostic(source_name, execution.runtime.diagnostic.message.len
   ? execution.runtime.diagnostic.message : "executable net initialization failed",
   execution.runtime.diagnostic.span, program.source_names);
  return 1;
 }
 execution.config.workers = (uint)threads;
 mitos_jit::NetNativeContext native;
 defer native.deinit();
 if (specialize)
 {
  if (!native.init(&execution.runtime, mem))
  {
   print_diagnostic(source_name, native.diagnostic);
   return 1;
  }
  execution.config.leaf = &mitos_jit::delta_net_native_rewrite;
  execution.config.trusted_leaf = &mitos_jit::delta_net_native_rewrite;
  execution.config.prepare_leaf = &mitos_jit::delta_net_native_prepare;
  execution.config.trusted_prepare = &mitos_jit::delta_net_native_prepare;
  execution.config.leaf_context = &native;
 }
 DeltaReductionStatus status = execution.drive();
 if (status != DELTA_REDUCTION_DONE)
 {
  DeltaNetExternalRequest request;
  if (delta_net_request_peek(&execution.runtime, &request))
  {
   MitosSpan span = request.span && request.span <= program.spans.len
    ? program.spans[request.span - 1] : (MitosSpan){};
   bool cancelled = delta_net_request_cancel(&execution.runtime, request.token);
   print_diagnostic(source_name, cancelled
    ? "unhandled external graph request was cancelled"
    : "external graph request could not be cancelled", span, program.source_names);
  }
  else
  {
   print_diagnostic(source_name, execution.runtime.diagnostic.message.len
    ? execution.runtime.diagnostic.message : execution.reduction.diagnostic,
    execution.runtime.diagnostic.span, program.source_names);
  }
  return 1;
 }
 io::printn(execution.formatted);
 return 0;
}


fn int write_aot_program(String source_name, DeltaProgram* program, DeltaExecutableImage* image, String output)
{
 MitosAotResult artifact = write_mitos_aot(program, image, output, mem);
	defer artifact.free();
 if (artifact.status != COMPLETE)
	{
		String message = artifact.diagnostic.len ? artifact.diagnostic : "DeltaProgram AOT serialization failed without a diagnostic";
		print_diagnostic(source_name, message, artifact.diagnostic_span, program.source_names);
		return 1;
	}
	return 0;
}

fn int process_source(
	CliMode mode,
	String source_name,
	String source,
	usz threads = 0,
	String output = ""
)
{
	mitos::ModuleKey source_module = mitos::default_module_key(mem);
	defer source_module.deinit(mem);
	MitosParseResult parsed = mitos::parse_program(source, mem, &source_module);
	defer parsed.deinit();
	return process_parsed_source(mode, source_name, &parsed, threads, output);
}

fn int process_parsed_source(
	CliMode mode,
	String source_name,
	MitosParseResult* parsed,
	usz threads = 0,
 String output = "",
 uint[] vulkan_shader = {}
)
{
	if (!parsed.ok())
	{
		print_diagnostics(source_name, parsed.diagnostics, parsed.program.source_names);
		return 1;
	}
	DeltaProgramBuildResult lowered = mitos::lower_delta_program(&parsed.program, mem);
	defer lowered.deinit();
	if (!lowered.ok())
	{
		print_diagnostics(source_name, lowered.diagnostics, parsed.program.source_names);
		return 1;
	}
 if (mode == CLI_CHECK) { return 0; }
 DeltaNetCompileResult compiled = compile_delta_nets(&lowered.program, &parsed.program, mem);
 defer compiled.deinit();
 if (!compiled.ok())
 {
  print_diagnostics(source_name, compiled.diagnostics, parsed.program.source_names);
  return 1;
 }
	switch (mode)
	{
  case CLI_RUN:
  case CLI_JIT:
  case CLI_VULKAN: return run_delta(source_name, &lowered.program, &compiled.image,
   threads, mode == CLI_JIT, vulkan_shader);
  case CLI_AOT: return write_aot_program(source_name, &lowered.program, &compiled.image, output);
		default: return 1;
	}
}

fn int process_file(CliMode mode, String path, usz threads = 0, String output = "")
{
	MitosParseResult parsed = mitos::load_source_program(path, mem);
	defer parsed.deinit();
	return process_parsed_source(mode, path, &parsed, threads, output);
}

fn int process_vulkan_file(String path, String kernels)
{
 long? size_result = file::get_size(kernels);
 if (catch size_result)
 { print_diagnostic(kernels, "unable to inspect Vulkan kernel module"); return 1; }
 long size = size_result;
 if (size < 20 || size > 64 * 1024 * 1024 || size % 4)
 { print_diagnostic(kernels, "Vulkan kernel module must contain 20 bytes to 64 MiB of aligned SPIR-V"); return 1; }
 uint[]? allocation = alloc::new_array_try(mem, uint, (usz)size / 4 + 1);
 if (catch allocation)
 { print_diagnostic(kernels, "unable to allocate bounded Vulkan kernel module"); return 1; }
 uint[] words = allocation;
 defer alloc::free(mem, words);
 char[]? loaded = file::load_buffer(kernels, ((char*)words.ptr)[:(usz)words.len * 4]);
 if (catch loaded)
 { print_diagnostic(kernels, "unable to read bounded Vulkan kernel module"); return 1; }
 char[] bytes = loaded;
 if (bytes.len != (usz)size || words[0] != 0x07230203)
 { print_diagnostic(kernels, "Vulkan kernel module changed while loading or is not SPIR-V"); return 1; }
 MitosParseResult parsed = mitos::load_source_program(path, mem);
 defer parsed.deinit();
 return process_parsed_source(CLI_VULKAN, path, &parsed, 0, "", words[:(usz)size / 4]);
}

fn int eval_expression(String source)
{
	if (source.len > MAX_SOURCE_BYTES - 24)
	{
		io::eprintn("<eval>:1:1: source exceeds the 16 MiB limit");
		return 1;
	}
	DString program;
	program.init(mem);
	defer program.free();
	program.append_string("main():\n  ");
	program.append_string(source);
	program.append_string("\nend\n");
	return process_source(CLI_RUN, "<eval>", program.str_view());
}

fn int run_aot_artifact(String path)
{
	MitosAotResult execution = execute_mitos_aot(path, mem);
	defer execution.free();
 if (execution.status != COMPLETE)
	{
		String message = execution.diagnostic.len ? execution.diagnostic : "AOT execution failed without a diagnostic";
		print_diagnostic(execution.diagnostic_source.len ? execution.diagnostic_source : path,
			message, execution.diagnostic_span);
		return 1;
	}
	io::printn(execution.result);
	return 0;
}

fn int main(String[] args)
{
	if (args.len < 2) return usage();
	String command = args[1];
	if (command == "run")
	{
		if (args.len != 3 && args.len != 5) return usage();
		usz threads = 0;
		if (args.len == 5 && (args[3] != "--threads" || !parse_thread_count(args[4], &threads))) return usage();
		return process_file(CLI_RUN, args[2], threads);
	}
	if (command == "jit")
	{
		if (args.len != 3) return usage();
		return process_file(CLI_JIT, args[2]);
	}
 if (command == "vulkan")
 {
  if (args.len != 4) { return usage(); }
  return process_vulkan_file(args[2], args[3]);
 }
	if (command == "check")
	{
		if (args.len != 3) return usage();
		return process_file(CLI_CHECK, args[2]);
	}
	if (command == "eval")
	{
		if (args.len != 3) return usage();
		return eval_expression(args[2]);
	}
	if (command == "repl")
	{
		if (args.len != 2) return usage();
		return run_mitos_repl();
	}
	if (command == "aot")
	{
		if (args.len != 4) return usage();
		return process_file(CLI_AOT, args[2], 0, args[3]);
	}
	if (command == "aot-run")
	{
		if (args.len != 3) return usage();
		return run_aot_artifact(args[2]);
	}
	return usage();
}
