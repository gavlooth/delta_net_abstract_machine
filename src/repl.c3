module mito;
import std::io;
import std::time::clock;
import std::collections::list;

// An interactive session: `name = term` defines, a term is reduced and printed.
// The compiled rules of jit.c3 are kept for the whole session, so shapes learned
// while reducing one term are already machine code for the next.

const String REPL_HELP = `  name = term    define a name; later terms and definitions may use it
  term           reduce to normal form and print it
  :defs          list the definitions
  :jit on|off    use compiled rules or only the general ones
  :limit N       stop a reduction after N interactions
  :help  :quit
Terms: λx.body or \x.body, application by juxtaposition, parentheses.`;

// A reduction in the REPL stops at 128 MiB of net or 10 million interactions unless :limit says otherwise.
const uint REPL_MAX_CELLS = 1 << 24;
const ulong REPL_MAX_INTERACTIONS = 10_000_000;

struct Definition { String name; Term* term; }

struct Repl @private
{
	List{Definition} definitions;
	Jit jit;
	bool jit_is_available;
	bool use_jit;
	ulong max_interactions;
}

fn int run_repl()
{
	Repl repl = { .max_interactions = REPL_MAX_INTERACTIONS };
	repl.definitions.init(mem);
	defer
	{
		foreach (definition : repl.definitions) free((void*)definition.name.ptr);
		repl.definitions.free();
		if (repl.jit_is_available) repl.jit.free();
	}
	repl.jit_is_available = repl.jit.init();
	repl.use_jit = repl.jit_is_available;
	io::printfn("Δ-Nets. `name = term` defines, a term reduces, :help lists the commands.%s",
		repl.jit_is_available ? "" : " MIR is not available: general rules only.");
	bool running = true;
	while (running)
	{
		io::print("Δ> ");
		(void)io::stdout().flush();
		@pool()
		{
			String? line = io::treadline();
			if (catch line)
			{
				io::printn();
				running = false;
			}
			else
			{
				running = repl.handle(line.trim());
			}
		};
	}
	return 0;
}

// Returns false when the session should end.
fn bool Repl.handle(&self, String line)
{
	if (line.len == 0) return true;
	if (line[0] == ':') return self.command(line);
	if (try equals = line.index_of_char('='))
	{
		String name = line[:equals].trim();
		// Only treat `name = term` as a definition when the left side is a valid
		// identifier; terms like `(= 1 2)` or `"a=b"` must fall through to parse_term.
		if (is_name(name))
		{
			Term* term = parse_term(mem, line[equals + 1..].trim());
			if (term) self.definitions.push({ name.copy(mem), term });
			return true;
		}
	}
	Term* term = parse_term(tmem, line);
	if (term) self.reduce(term);
	return true;
}

fn bool is_name(String text) @private
{
	if (text.len == 0 || text[0].is_digit()) return false;
	foreach (character : text)
	{
		if (!character.is_alnum() && character != '_') return false;
	}
	return true;
}

fn bool Repl.command(&self, String line)
{
	List{String} words;
	words.init(tmem);
	foreach (part : line.tsplit(" "))
	{
		String trimmed = part.trim();
		if (trimmed.len > 0) words.push(trimmed);
	}
	if (words.len() == 0) return true;
	switch (words[0])
	{
		case ":quit":
		case ":q":
			return false;
		case ":defs":
			foreach (definition : self.definitions) io::printfn("  %s = %s", definition.name, definition.term.to_string(tmem));
		case ":jit":
			if (words.len() == 2 && words[1] == "on")
			{
				if (self.jit_is_available) { self.use_jit = true; } else { io::printn("  MIR is not available"); }
			}
			else if (words.len() == 2 && words[1] == "off")
			{
				self.use_jit = false;
			}
			else if (words.len() != 1)
			{
				io::printn("  usage: :jit on|off");
				return true;
			}
			io::printfn("  compiled rules %s, %d shapes compiled", self.use_jit ? "on" : "off", self.jit.compiled_shapes);
		case ":limit":
			if (words.len() == 2)
			{
				ulong? limit = words[1].to_ulong();
				if (catch limit)
				{
					io::printfn("  `%s` is not a valid interaction limit", words[1]);
					return true;
				}
				self.max_interactions = limit;
			}
			else if (words.len() != 1)
			{
				io::printn("  usage: :limit N");
				return true;
			}
			io::printfn("  a reduction stops after %d interactions", self.max_interactions);
		default:
			io::printn(REPL_HELP);
	}
	return true;
}

// A definition is a let: `term` with the definitions it uses becomes
// (λname.term) definition, the latest definition innermost, so the machine
// shares a definition among its uses like any other argument.
fn void Repl.reduce(&self, Term* term)
{
	for (sz at = self.definitions.len(); at > 0; at--)
	{
		Definition definition = self.definitions[at - 1];
		if (!term.has_free_variable(definition.name)) continue;
		term = application(tmem, abstract_over(tmem, definition.name, term), definition.term);
	}
	Net net;
	net.init();
	defer net.free();
	encode(&net, term);
	Clock started = clock::now();
	Reduction reduction = normalize(&net, self.max_interactions, REPL_MAX_CELLS, self.use_jit ? &self.jit : null);
	double elapsed_ms = started.to_now().to_sec() * 1000.0;
	switch (reduction.outcome)
	{
		case NORMAL_FORM:
			Term* normal_form = readback(tmem, &net);
			io::printn(normal_form ? normal_form.to_string(tmem) : "the reduced net is not canonical");
		case INTERACTION_LIMIT:
			io::printfn("no normal form within %d interactions (:limit N changes that)", self.max_interactions);
		case SIZE_LIMIT:
			io::printfn("stopped: the net would grow past %d cells, or a replicator past 65535 auxiliary ports", REPL_MAX_CELLS);
		case TIME_LIMIT:
			io::printn("stopped: the time limit was reached");
		case ENDED_AT_A_CALL:
			unreachable("a term without definitions has no call that ends the run");
	}
	io::printfn("  %d interactions, %d of them beta reductions, %.3f ms", reduction.total(),
		reduction.applied[Rule.FAN_ANNIHILATION.ordinal], elapsed_ms);
	// An update copies a stored array only when another reference to it is alive.
	ulong copies = reduction.applied[Rule.STORED_ARRAY_COPIED_FOR_UPDATE.ordinal];
	if (copies > 0) io::printfn("  %d stored arrays copied to be updated, since another reference to each was kept", copies);
}
