module mito;

// The session behind `mito` and `mito --repl`, fed line by line. Every output
// must start with the expected text; an empty expectation means the session
// waits for more lines of the entry.

fn void expect_session(Workers* workers, String[] lines, String[] expected, bool with_prelude = true) @private
{
	assert(lines.len == expected.len, "one expected output per line");
	Session session;
	session.init(workers, with_prelude);
	defer session.free();
	foreach (index, line : lines)
	{
		@pool()
		{
			String output = session.enter(tmem, line);
			bool matches = expected[index].len == 0 ? output.len == 0 : output.starts_with(expected[index]);
			assert(matches, "after `%s`, the session said `%s`, expected `%s`", line, output, expected[index]);
		};
	}
}

fn void a_session_keeps_definitions_and_reduces_expressions() @test
{
	String[*] lines = {
		"fact(0): 1 end fact(n): n * fact(n - 1) end",
		"fact(0): 1 end",
		"fact(10)",
		"fact(0): 2 end",
		"fact(3)",
		"fib(n of I64):",
		"  match n:",
		"    0: 0",
		"    1: 1",
		"    _: fib(n - 1) + fib(n - 2)",
		"  end",
		"end",
		"fib(15)",
		"g(0): 1 end",
		"g(5)",
		"handle g(5): NoMatch.noMatch(values): length(values) end",
		"nope(1)",
		"f(: 1 end",
		"h(x): y end",
		"h(1)",
		"a(): 1 end b(): zz end",
		"a()",
		"x := 5",
		"x + 1",
		"type Point: x y end",
		"Point(1, 2)",
		"type Point: x y z end",
		"Point(1, 2, 3)",
		"Point(1, 2) + 1",
		"two(): 2 end three(): 3 end",
		"two() + three()",
		"pending(",
		":cancel",
		"import \"test/modules/geometry.mito\" as geo",
		"geo.area(geo.Circle(2))",
		"geo.area(x of I64): 0 end",
		"(Point(1, 2, 3) matches Point(1, _, _)) and not False",
		"Point(1, 2, 3) + 1",
		"module m",
		":defs",
	};
	String[*] expected = {
		"defined a method of fact\ndefined a method of fact",
		"replaced a method of fact",
		"3628800",
		"replaced a method of fact",
		"12",
		"", "", "", "", "", "",
		"defined a method of fib",
		"610",
		"defined a method of g",
		"the definition `g(0): 1 end`: line 1, column 1: no arm of g(I64) takes (5)",
		"1",
		"line 1, column 1: unknown function `nope`",
		"line 1, column 3: expected a pattern",
		"line 1, column 7: unknown name `y`",
		"line 1, column 1: unknown function `h`",
		"line 1, column 17: unknown name `zz`",
		"line 1, column 1: unknown function `a`",
		"",
		"6",
		"defined Point",
		"Point(1, 2)",
		"replaced Point",
		"Point(1, 2, 3)",
		"line 1, column 1: `Point` has 3 fields, and this call gives 2",
		"defined a method of two\ndefined a method of three",
		"5",
		"",
		"cancelled",
		"defined the module geo",
		"12",
		"line 1, column 1: a method added to `geo.area` takes a parameter of a type this file declares",
		"True",
		"`+` takes two numbers of one type, and was given Point(1, 2, 3) (Point) and 1 (I64)",
		"line 1, column 1: a session has no `module` line",
		"fact(0): 2 end\nfact(n): n * fact(n - 1) end\nfib(n of I64):",
	};
	expect_session(null, &lines, &expected);
	Workers workers;
	workers.init(language_test_agents());
	defer workers.free();
	expect_session(&workers, &lines, &expected);
}

fn void a_session_sees_the_prelude_unless_told_not_to() @test
{
	String[*] lines = { "sum(Array(1 2 3))", "min(a, b): 0 end", "(min(4, 5), min(\"a\", \"b\"))", ":defs", "text(\"a\\t\", 1)" };
	String[*] expected = { "6", "defined a method of min", "(4, 0)", "min(a, b): 0 end", "\"a\\t1\"" };
	expect_session(null, &lines, &expected);
	String[*] without = { "sum(Array(1 2 3))", "Some(1)" };
	String[*] refused = { "line 1, column 1: unknown function `sum`", "line 1, column 1: unknown constructor `Some`" };
	expect_session(null, &without, &refused, false);
}

fn void a_session_keeps_types_of_several_parameters_and_their_instances() @test
{
	String[*] lines = {
		"type Pair of (A, B): first of A second of B end",
		"kind(p of Pair of (I64, Text)): 1 end kind(p): 2 end",
		"(kind(Pair(1, \"a\")), kind(Pair(\"a\", 1)))",
		"kind(p of Pair of (Number, B)): 3 end",
		"(kind(Pair(1, \"a\")), kind(Pair(1.5, 1)), kind(Pair(\"a\", 1)))",
	};
	String[*] expected = {
		"defined Pair",
		"defined a method of kind\ndefined a method of kind",
		"(1, 2)",
		"defined a method of kind",
		"(1, 3, 2)",
	};
	expect_session(null, &lines, &expected);
}

// Regression tests for Phase 2 session fixes (UX-05, UX-06, UX-10):
// - renaming a parameter or changing the result type replaces the kept method
// - `:reset` clears definitions; `:limit` caps interactions
fn void session_redefinition_reset_and_limit() @test
{
	String[*] lines = {
		"f(x of I64): x + 1 end",
		"f(y of I64): y + 2 end",
		"f(5)",
		"f(z of I64) of I64: z + 3 end",
		"f(5)",
		":limit 50",
		"spin(n): spin(n + 1) end",
		"spin(0)",
		":reset",
		"f(5)",
	};
	String[*] expected = {
		"defined a method of f",
		"replaced a method of f",
		"7",
		"replaced a method of f",
		"8",
		"a reduction stops after 50 interactions",
		"defined a method of spin",
		"stopped: no value within 50 interactions",
		"cleared definitions",
		"line 1, column 1: unknown function `f`",
	};
	expect_session(null, &lines, &expected);
}
