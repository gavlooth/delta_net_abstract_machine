module mito;
import std::io::file;
import std::io::path;

// Runs that end without a value: the report says which call or operation the
// result waits for, in words, with its place in the source when the
// translation can tell it.

// Each program, with the report its run gives.
struct StoppedRun @private
{
	String source;
	String report;
}

const StoppedRun[*] STOPPED_RUNS @private = {
	// A call no method takes: the function, the argument types, the methods there are.
	{ "area(x of I64): x * x end\narea(x of F64): x * x end\nmain(): area(\"wide\") end",
		"line 3, column 9: no method of `area` takes (\"wide\" (Text)); its methods are area(I64) (line 1, column 1) "
		"and area(F64) (line 2, column 1)" },
	// An ambiguous call: the candidates, with their places.
	{ "pick(x of I64, y): 1 end\npick(x, y of I64): 2 end\npick(x of Text, y): 3 end\nmain(): pick(3, 4) end",
		"line 4, column 9: the call of `pick` with (3 (I64), 4 (I64)) is ambiguous: pick(I64, Any) (line 1, column 1) "
		"and pick(Any, I64) (line 2, column 1) take these arguments, and none of them is more specific than the others" },
	// Division and remainder by zero.
	{ "half(n): 10 / n end\nmain(): half(0) end", "line 1, column 13: division by zero: 10 / 0" },
	{ "main(): 7 mod (3 - 3) end", "line 1, column 11: the remainder of a division by zero: 7 mod 0" },
	// I64 overflow, of a written operation and of the negation of the least I64.
	{ "square(n): n * n end\nmain(): square(4000000000) end",
		"line 1, column 14: the result of 4000000000 * 4000000000 does not fit in an I64" },
	// The negation of an operand of unknown type is a call of `negate`; the
	// prelude's `abs` negates an I64 too, so both places are given.
	{ "least(n): n - 1 end\nmain(): -least(-9223372036854775807) end",
		"the negation of -9223372036854775808 (I64) does not fit in an I64 (at prelude: line 39, column 12 or line 2, column 9)" },
	// F64 overflow.
	{ "main(): 1.0e300 * 1.0e300 end", "line 1, column 17: the result of 1e300 (F64) * 1e300 (F64) is too large for an F64" },
	// Operations on mixed or wrong types: the operator as written, and both types.
	{ "main(): 1 + 2.5 end", "line 1, column 11: `+` takes two numbers of one type, and was given 1 (I64) and 2.5 (F64)" },
	{ "main(): \"a\" > 1 end",
		"line 1, column 13: `>` takes two numbers of one type or two texts, and was given \"a\" (Text) and 1 (I64)" },
	{ "main(): 5.0 mod 2.0 end", "line 1, column 13: `mod` takes two I64s, and was given 5.0 (F64) and 2.0 (F64)" },
	{ "neg(x): -x end\nmain(): neg(\"a\") end",
		"line 1, column 9: minus before one operand takes a number, and was given \"a\" (Text)" },
	// An index outside an array; `at` and `length` on what is not an array.
	{ "main(): at(Array(1 2 3), 5) end", "line 1, column 9: the index 5 is outside the array, whose length is 3" },
	// `at` in a function whose operands are not written: the prelude's `at`s could have made it too.
	{ "last(items): at(items, length(items)) end\nmain(): last(Array(\"a\" \"b\")) end",
		"the index 2 is outside the array, whose length is 2" },
	{ "main(): at(7, 0) end", "line 1, column 9: `at` takes an array, and was given 7 (I64)" },
	{ "main(): length(True) end", "line 1, column 9: `length` takes an array or a text, and was given True (Bool)" },
	// `with` stops where `at` does, with its own name.
	{ "main(): with(Array(1 2 3), 5, 0) end", "line 1, column 9: the index 5 is outside the array, whose length is 3" },
	{ "main(): with(7, 0, 1) end", "line 1, column 9: `with` takes an array, and was given 7 (I64)" },
	{ "main(): with(Array(1 2), 1.5, 1) end", "line 1, column 9: `with` takes an index that is an I64, and was given 1.5 (F64)" },
	// A function value given too many arguments, and a value that is not a function.
	{ "main():\n  add1 := do(x): x + 1 end\n  add1(1, 2)\nend",
		"line 3, column 3: a function value was given more arguments than it has parameters: its result, 2 (I64), "
		"was given (2 (I64))" },
	{ "main():\n  five := 5\n  five(1)\nend", "line 3, column 3: 5 (I64) is not a function, and was given (1 (I64))" },
	// A value that must be a Bool.
	{ "main(): not 3 end", "line 1, column 9: a value of type Bool is needed here, and this is 3 (I64)" },
	// The first node the result waits for, inside a value.
	{ "divide(a, b): a / b end\nmain(): (1, Some(divide(4, 0))) end",
		"line 1, column 17: division by zero: 4 / 0" },
	// A node that may come from a few places lists them.
	{ "f(a, b): a / b end\ng(a, b): b / a end\nmain(): (f(1, 2), g(0, 3)) end",
		"division by zero: 3 / 0 (at line 1, column 12 or line 2, column 12)" },
	// NoMatch and TypeError in code of the strict form: the words of an unhandled operation.
	{ "f(0): 1 end\nmain(): (f(0), f(3)) end", "line 1, column 1: no arm of f(I64) takes (3)" },
	{ "f(x) of I64: x end\nmain(): Some(f(True)) end",
		"line 1, column 1: the result of f must be a value of type I64, and is True" },
	// A value of a type of two parameters that no method takes: its instance, and the method's.
	{ "type Pair of (A, B): first of A second of B end\nkind(p of Pair of (I64, Text)): 1 end\nmain(): kind(Pair(\"a\", 1)) end",
		"line 3, column 9: no method of `kind` takes (Pair(\"a\", 1) (Pair)); its method is kind(Pair of (I64, Text)) (line 2, column 1)" },
};

fn void stopped_runs_are_reported_in_words() @test
{
	Workers workers;
	workers.init(language_test_agents());
	defer workers.free();
	foreach (run : STOPPED_RUNS) expect_program(&workers, run.source, run.report);
}

// Where the substitution reducer follows the run, it stops at the same node.
fn void the_substitution_reducer_stops_where_the_machine_does() @test
{
	Workers workers;
	workers.init(language_test_agents());
	defer workers.free();
	expect_program(&workers, STOPPED_RUNS[0].source, STOPPED_RUNS[0].report, 10_000);
	expect_program(&workers, STOPPED_RUNS[1].source, STOPPED_RUNS[1].report, 10_000);
	expect_program(&workers, STOPPED_RUNS[2].source, STOPPED_RUNS[2].report, 10_000);
	expect_program(&workers, STOPPED_RUNS[7].source, STOPPED_RUNS[7].report, 10_000);
}

fn void stopped_runs_are_reported_from_images() @test
{
	Workers workers;
	workers.init(language_test_agents());
	defer workers.free();
	(void)path::mkdir(TEST_IMAGES, true);
	foreach (index, run : STOPPED_RUNS)
	{
		@pool()
		{
			Program program;
			defer program.free();
			if (catch program.translate(tmem, run.source)) unreachable("%s did not translate: %s", run.source, program.error.describe(tmem));
			String image = string::tformat("%s/stopped-%d.mitoimg", TEST_IMAGES, index);
			if (catch program.write_program_image(image)) unreachable("%s", program.error.describe(tmem));
			String alone = image_output(image, null);
			assert(alone == run.report, "%s\ngave %s from its image, expected %s", run.source, alone, run.report);
			String together = image_output(image, &workers);
			assert(together == run.report, "%s\ngave %s from its image on %d agents, expected %s", run.source, together,
				workers.agents.len, run.report);
		};
	}
}

// `mito program.mito` ends with status 1 for a run that stops, from source and from its image.
fn void a_run_that_stops_ends_with_status_one() @test
{
	(void)path::mkdir(TEST_IMAGES, true);
	@pool()
	{
		String source = string::tformat("%s/stopped.mito", TEST_IMAGES);
		if (catch file::save(source, STOPPED_RUNS[2].source)) unreachable("%s cannot be written", source);
		assert(run_file(source, 1) == 1, "the run of a division by zero ends with status 1");
		Program program;
		defer program.free();
		if (catch program.translate_file(tmem, source)) unreachable("%s", program.error.describe(tmem));
		String image = string::tformat("%s/stopped.mitoimg", TEST_IMAGES);
		if (catch program.write_program_image(image)) unreachable("%s", program.error.describe(tmem));
		assert(run_image(image, 1) == 1, "the run of the image of a division by zero ends with status 1");
	};
}

// Regression tests for Phase 2 report fixes (UX-03):
// - repeated type variable letters are shown in method signatures (same(T, T))
// - a variable-operand `at(xs, i)` does not falsely blame a prelude literal site
fn void phase2_report_edge_cases() @test
{
	Workers workers;
	workers.init(language_test_agents());
	defer workers.free();
	expect_program(&workers, "same(a of T, b of T): 1 end\nmain(): same(1, \"a\") end",
		"line 2, column 9: no method of `same` takes (1 (I64), \"a\" (Text)); its method is same(T, T) (line 1, column 1)");
	expect_program(&workers, "pick(xs, i): at(xs, i) end\nmain(): pick(Array(1 2), 5) end",
		"the index 5 is outside the array, whose length is 2");
}
