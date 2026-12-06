module mito;
import std::io;
import std::io::file;
import std::os::env;

// Which functions take the performing form, and why (Program.performing).

struct PerformingCensus @private
{
	uint programs;
	uint functions;            // of the programs, not the prelude
	uint performing;
	uint[5] by_reason;         // by PerformReason
	uint only_failures;        // may perform NoMatch or TypeError and nothing else
	uint function_values;      // programs whose function values perform
	uint handling_failures;    // programs with a handler that names NoMatch or TypeError
}

// Whether the generic function at `function` of Definitions has a method written in the prelude.
fn bool is_prelude_function(Program* program, uint function) @private
{
	for (uint at = program.definitions.functions[function].last_method; at != 0; at = program.definitions.earlier_method(at))
	{
		uint method = at - 1;
		if ((sz)method < program.method_places.len() && program.method_places[method].path == PRELUDE_PATH) return true;
	}
	return false;
}

fn PerformingOwner* performing_owner(Program* program, uint owner) @private
{
	foreach (&each : program.performing)
	{
		if (each.owner == owner) return each;
	}
	return null;
}

fn void PerformingCensus.add(&self, Program* program, String source, DString* details = null)
{
	self.programs++;
	if (source.contains("NoMatch.") || source.contains("TypeError.")) self.handling_failures++;
	PerformingOwner* values = performing_owner(program, FUNCTION_VALUES_OWNER);
	if (values) self.function_values++;
	if (values && details)
	{
		details.append("  function values:");
		foreach (operation : values.operations) details.appendf(" op%d", operation);
		details.append("\n");
	}
	foreach (function : program.functions)
	{
		bool prelude = is_prelude_function(program, function.function);
		PerformingOwner* found = performing_owner(program, function.function);
		if (prelude)
		{
			if (!found || !details) continue;
			details.appendf("  prelude %s/%d:", function.name, function.arity);
			for (uint reason = 0; reason < 5; reason++)
			{
				if (found.reasons & (1u << reason)) details.appendf(" %s", PerformReason::from_ordinal(reason));
			}
			foreach (operation : found.operations) details.appendf(" op%d", operation);
			details.append("\n");
			continue;
		}
		self.functions++;
		if (!found) continue;
		self.performing++;
		if (details) details.appendf("  %s/%d:", function.name, function.arity);
		for (uint reason = 0; reason < 5; reason++)
		{
			if (!(found.reasons & (1u << reason))) continue;
			self.by_reason[reason]++;
			if (details) details.appendf(" %s", PerformReason::from_ordinal(reason));
		}
		bool failures = true;
		foreach (operation : found.operations)
		{
			failures = failures && operation <= TYPE_ERROR_OPERATION;
			if (details) details.appendf(" op%d", operation);
		}
		if (details) details.append("\n");
		if (failures) self.only_failures++;
	}
}

fn void PerformingCensus.print(&self, DString* out, String label)
{
	out.appendf("%-16s programs %4d functions %5d performing %5d | declared %4d no-match %4d type-error %4d "
		"function-value %4d calls %4d | only NoMatch/TypeError %4d | function values perform in %d, failures handled in %d\n",
		label, self.programs, self.functions, self.performing, self.by_reason[0], self.by_reason[1], self.by_reason[2],
		self.by_reason[3], self.by_reason[4], self.only_failures, self.function_values, self.handling_failures);
}

fn void census_of(PerformingCensus* census, String source, DString* details = null) @private
{
	@pool()
	{
		Program program;
		defer program.free();
		if (catch program.translate(tmem, source)) return;
		census.add(&program, source, details);
	};
}

// With MITO_CENSUS set, writes build/census.txt: for the test programs, the
// tutorial's examples and the random programs, how many functions perform
// and why. It takes minutes, for the random programs.
fn void the_census_of_performing_functions() @test
{
	if (!@ok(env::get_var(tmem, "MITO_CENSUS"))) return;
	DString out;
	out.init(mem);
	defer out.free();
	PerformingCensus programs;
	foreach (name : TEST_PROGRAMS)
	{
		@pool()
		{
			char[]? read = file::load(tmem, string::tformat("test/programs/%s.mito", name));
			if (catch read) unreachable("%s cannot be read", name);
			PerformingCensus one;
			DString details;
			details.init(tmem);
			census_of(&one, (String)read, &details);
			one.print(&out, name);
			out.append(details.str_view());
			census_of(&programs, (String)read);
		};
	}
	programs.print(&out, "test programs");
	PerformingCensus tutorial;
	@pool()
	{
		char[]? read = file::load(tmem, "docs/TUTORIAL.md");
		if (catch read) unreachable("the tutorial cannot be read");
		foreach (example : tutorial_examples((String)read)) census_of(&tutorial, example.program);
	};
	tutorial.print(&out, "tutorial");
	PerformingCensus random;
	for (ulong seed = 0; seed < RANDOM_PROGRAM_SEEDS; seed++) census_of(&random, generated_program(seed));
	random.print(&out, "random programs");
	if (catch file::save("build/census.txt", out.str_view())) unreachable("build/census.txt cannot be written");
}
