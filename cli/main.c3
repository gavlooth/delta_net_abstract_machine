module mito;
import std::io;
import std::time::clock;

const String MITO_VERSION = "mito 0.1.0";

const String USAGE = `usage: mito [--repl] [--agents N] [--no-prelude]   start a Mito session
       mito <program.mito> [--agents N] [--no-prelude] [--no-ffi] [--stats]  run a Mito program
       mito build <program.mito> -o <output> [--executable] [--no-prelude]  write an image or standalone executable
       mito bindgen <header.h> --library <lib> --as <Name> [-o <out.mito>]  generate FFI bindings from a C header
       mito format <program.mito> [--write|--check]  format a Mito file or check its layout
       mito check <program.mito> [--no-prelude]    translate without running and print every error found
       mito <program.mitoimg> [--agents N] [--no-ffi] [--stats]  run a program's image
       mito --term-repl                            start the kernel's REPL in its test notation
       mito '<term>' [max-interactions] [--generic]
       mito --help | --version

With a term: reduces it to normal form with the Δ-Nets machine and prints the
result on stdout, and on stderr how often each rule ran and how long it took.
--generic keeps the rules that are compiled at run time off.
Example term: (λx.x x) (λy.y)`;

fn int main(String[] args)
{
	String self_exe = self_executable_path(args.len > 0 ? args[0] : "");
	ulong embedded_offset = 0;
	ulong embedded_length = 0;
	if (find_embedded_image(self_exe, &embedded_offset, &embedded_length))
	{
		return run_embedded_image(self_exe, embedded_offset, embedded_length, args.len > 1 ? args[1..] : {});
	}
	if (args.len == 2 && (args[1] == "--help" || args[1] == "-h"))
	{
		io::printn(USAGE);
		return 0;
	}
	if (args.len == 2 && (args[1] == "--version" || args[1] == "-V"))
	{
		io::printn(MITO_VERSION);
		return 0;
	}
	if (args.len == 2 && args[1] == "--term-repl") return run_repl();
	if (args.len >= 2 && args[1] == "build") return build_command(args[2..], args.len > 0 ? args[0] : "");
	if (args.len >= 2 && args[1] == "bindgen") return bindgen_command(args[2..]);
	if (args.len >= 2 && args[1] == "format") return format_command(args[2..]);
	if (args.len >= 2 && args[1] == "check") return check_command(args[2..]);

	// Session mode: no arguments, or only session flags (--repl, --no-prelude, --agents N) in any order.
	bool all_session_flags = true;
	bool session_prelude = true;
	uint session_agents = 1;
	for (usz i = 1; i < args.len; i++)
	{
		if (args[i] == "--repl") continue;
		if (args[i] == "--no-prelude") { session_prelude = false; continue; }
		if (args[i] == "--agents" && i + 1 < args.len)
		{
			uint? count = args[++i].to_uint();
			if (catch count) { io::eprintn(USAGE); return 2; }
			if (count < 1 || count > MAX_AGENTS) { io::eprintfn("--agents takes 1 to %d", MAX_AGENTS); return 2; }
			session_agents = count;
			continue;
		}
		all_session_flags = false;
		break;
	}
	if (all_session_flags) return run_session(session_prelude, session_agents);

	// File or image mode: accept <file.mito|file.mitoimg> anywhere among flags.
	foreach (arg : args[1..])
	{
		if (arg.ends_with(".mito") || arg.ends_with(".mitoimg")) return run_file_command(args[1..]);
	}

	// Kernel term mode: accept --generic in any position.
	bool generic = false;
	String[2] positionals;
	usz positional = 0;
	for (usz i = 1; i < args.len; i++)
	{
		if (args[i] == "--generic")
		{
			generic = true;
			continue;
		}
		if (args[i].starts_with("--") || positional >= 2)
		{
			io::eprintn(USAGE);
			return 2;
		}
		positionals[positional++] = args[i];
	}
	if (positional < 1)
	{
		io::eprintn(USAGE);
		return 2;
	}
	ulong max_interactions = ulong::max;
	if (positional == 2)
	{
		ulong? parsed = positionals[1].to_ulong();
		if (catch parsed)
		{
			io::eprintn(USAGE);
			return 2;
		}
		max_interactions = parsed;
	}
	Jit jit;
	bool use_jit = !generic && jit.init();
	defer if (use_jit) jit.free();
	@pool()
	{
		Term* term = parse_term(tmem, positionals[0]);
		if (!term) return 2;

		Net net;
		net.init();
		defer net.free();
		encode(&net, term);
		Clock started = clock::now();
		Reduction reduction = normalize(&net, max_interactions, DEFAULT_MAX_CELLS, use_jit ? &jit : null);
		double elapsed_ms = started.to_now().to_sec() * 1000.0;
		switch (reduction.outcome)
		{
			case NORMAL_FORM:
				break;
			case INTERACTION_LIMIT:
				io::eprintfn("no normal form within %d interactions", max_interactions);
				return 1;
			case SIZE_LIMIT:
				io::eprintfn("stopped: the net would grow past %d cells, or a replicator past 65535 auxiliary ports",
					DEFAULT_MAX_CELLS);
				return 1;
			case TIME_LIMIT:
				io::eprintn("stopped: the time limit was reached");
				return 1;
			case ENDED_AT_A_CALL:
				unreachable("a term without definitions has no call that ends the run");
		}
		Term* normal_form = readback(tmem, &net);
		if (!normal_form)
		{
			io::eprintn("the reduced net is not canonical");
			return 1;
		}
		io::printn(normal_form.to_string(tmem));
		foreach (rule : Rule::values)
		{
			if (reduction.applied[rule.ordinal]) io::eprintfn("%-24s %d", rule, reduction.applied[rule.ordinal]);
		}
		io::eprintfn("normalize %.3f ms", elapsed_ms);
		if (use_jit) io::eprintfn("compiled shapes %d", jit.compiled_shapes);
		return 0;
	};
}
