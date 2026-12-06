module mito;
import std::io;
import std::io::file;
import std::time::clock;

const String RUN_FILE_USAGE = `usage: mito <program.mito> [--agents N] [--no-prelude] [--no-ffi] [--stats]
       mito <program.mitoimg> [--agents N] [--no-ffi] [--stats]

Translates the program, or loads its image (see mito build), reduces main()
on the machine and prints its value. With --agents N (1 to 64), N agents reduce
it together. With --no-prelude, the program is translated without the prelude.
With --no-ffi, foreign library and host calls are denied (raising ForeignError).
With --stats, prints reduction rule counts, timing, and stored-array copies on stderr.`;

// The command line `mito program.mito [--agents N] [--no-prelude] [--no-ffi] [--stats]` or
// `mito program.mitoimg [--agents N] [--no-ffi] [--stats]`.
fn int run_file_command(String[] args)
{
	String path;
	uint agents = 1;
	bool with_prelude = true;
	bool show_stats = false;
	bool no_ffi = false;
	// Every turn takes at least one argument, so the loop ends.
	for (usz at = 0; at < args.len; at++)
	{
		if (path.len == 0 && (args[at].ends_with(".mito") || args[at].ends_with(".mitoimg")))
		{
			path = args[at];
			continue;
		}
		if (args[at] == "--no-prelude")
		{
			with_prelude = false;
			continue;
		}
		if (args[at] == "--no-ffi")
		{
			no_ffi = true;
			continue;
		}
		if (args[at] == "--stats")
		{
			show_stats = true;
			continue;
		}
		if (args[at] != "--agents" || at + 1 >= args.len)
		{
			io::eprintn(RUN_FILE_USAGE);
			return 2;
		}
		uint? count = args[++at].to_uint();
		if (catch count)
		{
			io::eprintn(RUN_FILE_USAGE);
			return 2;
		}
		if (count < 1 || count > MAX_AGENTS)
		{
			io::eprintfn("--agents takes 1 to %d", MAX_AGENTS);
			return 2;
		}
		agents = count;
	}
	if (path.len == 0)
	{
		io::eprintn(RUN_FILE_USAGE);
		return 2;
	}
	bool image = path.ends_with(".mitoimg");
	if (image && !with_prelude)
	{
		io::eprintn(RUN_FILE_USAGE);
		return 2;
	}
	if (image) return run_image(path, agents, show_stats, no_ffi);
	return run_file(path, agents, with_prelude, show_stats, no_ffi);
}

// Translates the program in the file at `path`, reduces `main()` with `agents`
// agents and prints its value on stdout. Returns 0, or 1 when the result is
// not a value or a limit stopped the reduction, or 2 when the program cannot be
// read or translated.
fn int run_file(String path, uint agents, bool with_prelude = true, bool show_stats = false, bool no_ffi = false)
{
	@pool()
	{
		Program program;
		defer program.free();
		if (catch program.translate_file(tmem, path, with_prelude))
		{
			io::eprintn(program.error.describe(tmem));
			return 2;
		}
		Term* main_call = program.call_without_arguments(tmem, "main");
		if (!main_call)
		{
			io::eprintfn("%s: the program has no method `main()`", path);
			return 2;
		}
		Net net;
		net.init();
		defer net.free();
		net.definitions = &program.definitions;
		encode(&net, main_call);
		return run_net(path, &program, &net, agents, show_stats, no_ffi);
	};
}

// Loads the image at `path`, with the program's names in it, reduces the call of
// `main()` it holds and prints the value, as run_file does. Returns 2 when the
// image cannot be loaded, with the reason.
fn int run_image(String path, uint agents, bool show_stats = false, bool no_ffi = false)
{
	@pool()
	{
		Program program;
		program.init(tmem);
		defer program.free();
		Net net;
		if (catch problem = load_program_image(&program, &net, path))
		{
			io::eprintfn("%s: %s", path, image_problem(problem));
			return 2;
		}
		defer net.free();
		return run_net(path, &program, &net, agents, show_stats, no_ffi);
	};
}

// Loads the image embedded inside a standalone executable and runs it, honoring
// `--agents N`, `--no-ffi`, and `--stats`.
fn int run_embedded_image(String exe_path, ulong offset, ulong length, String[] args)
{
	uint agents = 1;
	bool show_stats = false;
	bool no_ffi = false;
	for (usz at = 0; at < args.len; at++)
	{
		if (args[at] == "--stats")
		{
			show_stats = true;
			continue;
		}
		if (args[at] == "--no-ffi")
		{
			no_ffi = true;
			continue;
		}
		if (args[at] == "--agents" && at + 1 < args.len)
		{
			uint? count = args[++at].to_uint();
			if (catch count)
			{
				io::eprintfn("--agents takes 1 to %d", MAX_AGENTS);
				return 2;
			}
			if (count < 1 || count > MAX_AGENTS)
			{
				io::eprintfn("--agents takes 1 to %d", MAX_AGENTS);
				return 2;
			}
			agents = count;
			continue;
		}
		io::eprintfn("unknown option: %s", args[at]);
		return 2;
	}
	@pool()
	{
		Program program;
		program.init(tmem);
		defer program.free();
		Net net;
		if (catch problem = load_program_image_at_offset(&program, &net, exe_path, offset, length))
		{
			io::eprintfn("%s: %s", exe_path, image_problem(problem));
			return 2;
		}
		defer net.free();
		return run_net(exe_path, &program, &net, agents, show_stats, no_ffi);
	};
}

// Reduces `net` with `agents` agents, performing the operations of Console
// and Files no handler takes on this thread (outside.c3), and prints its value
// on stdout, or the operation no handler took on stderr. Returns 0, or 1 when
// the result is not a value or a limit stopped the reduction.
fn int run_net(String path, Program* program, Net* net, uint agents, bool show_stats = false, bool no_ffi = false)
{
	Jit jit;
	bool use_jit = jit.init();
	defer if (use_jit) jit.free();
	OutsideWorld world = the_terminal();
	world.foreign.disabled = no_ffi;
	defer world.free();
	Clock started = clock::now();
	Reduction reduction;
	if (agents > 1)
	{
		Workers workers;
		workers.init(agents);
		defer workers.free();
		reduction = program.reduce_with_the_outside_world(net, &world, ulong::max, DEFAULT_MAX_CELLS, use_jit ? &jit : null, &workers);
	}
	else
	{
		reduction = program.reduce_with_the_outside_world(net, &world, ulong::max, DEFAULT_MAX_CELLS, use_jit ? &jit : null);
	}
	double elapsed_ms = started.to_now().to_sec() * 1000.0;
	defer if (show_stats)
	{
		foreach (rule : Rule::values)
		{
			if (reduction.applied[rule.ordinal]) io::eprintfn("%-30s %d", rule, reduction.applied[rule.ordinal]);
		}
		io::eprintfn("total %-24s %d", "interactions", reduction.total());
		ulong copies = reduction.applied[Rule.STORED_ARRAY_COPIED_FOR_UPDATE.ordinal];
		if (copies > 0) io::eprintfn("stored arrays copied for update: %d", copies);
		io::eprintfn("normalize %.3f ms (cells %d)", elapsed_ms, net.used);
	}
	if (world.stopped.len() > 0)
	{
		io::eprintn(world.stopped.str_view());
		return 1;
	}
	if (reduction.outcome == ENDED_AT_A_CALL)
	{
		Term* call = readback_ending_call(tmem, net, reduction.ending_call);
		DString report;
		report.init(tmem);
		if (!call || !program.report_ending_call(&report, call))
		{
			io::eprintfn("%s: the run ended at a call that cannot be read", path);
			return 1;
		}
		io::eprintn(report.str_view());
		return 1;
	}
	if (reduction.outcome != NORMAL_FORM)
	{
		switch (reduction.outcome)
		{
			case INTERACTION_LIMIT:
				io::eprintfn("%s: stopped: the interaction limit was reached", path);
			case SIZE_LIMIT:
				io::eprintfn("%s: stopped: the net would grow past %d cells", path, DEFAULT_MAX_CELLS);
			case TIME_LIMIT:
				io::eprintfn("%s: stopped: the time limit was reached", path);
			default:
				io::eprintfn("%s: stopped before the end: %s", path, reduction.outcome);
		}
		return 1;
	}
	Term* result = readback(tmem, net);
	if (!result)
	{
		io::eprintfn("%s: the reduced net is not canonical", path);
		return 1;
	}
	DString printed;
	printed.init(tmem);
	if (!program.print_result(&printed, result, true))
	{
		DString report;
		report.init(tmem);
		if (program.report_stopped(&report, result))
		{
			io::eprintn(report.str_view());
			return 1;
		}
		io::eprintfn("%s: the result is not a value: %s", path, result.to_string(tmem));
		return 1;
	}
	io::printn(printed.str_view());
	return 0;
}
