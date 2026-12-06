module mito;
import std::io;

// Mito programs translated and run on the machine, on one thread and on
// several agents, and where the substitution reducer can follow them, checked
// against it too.

const ulong LANGUAGE_TEST_MAX_INTERACTIONS = 200_000_000;

// The agents of the parallel runs: as many as MITO_CORES gives, from 2 to 4.
fn uint language_test_agents() @private => min(test_agents(), 4u);

// The value printed, the error of an operation no handler took (the run
// ended at a call of `unhandled operation`, as `readback_result` reads it),
// or the report of a run that stopped without a value, as `mito` prints them.
fn String value_text(Program* program, Term* result) @private
{
	DString printed;
	printed.init(tmem);
	if (program.report_ending_call(&printed, result)) return printed.str_view();
	if (program.print_result(&printed, result, true)) return printed.str_view();
	DString report;
	report.init(tmem);
	if (program.report_stopped(&report, result)) return report.str_view();
	return string::tformat("not a value: %s", result.to_string(tmem));
}

// Translates `source` and reduces main() on one thread and on `workers`; both
// must give a value printed as `expected`. With `reference_steps`, the
// substitution reducer must reach the same normal form within that many beta steps.
fn void expect_program(Workers* workers, String source, String expected, ulong reference_steps = 0) @private
{
	expect_program_from(workers, source, "", expected, reference_steps);
}

// `expect_program` for the program in the file at `path`.
fn void expect_program_file(Workers* workers, String path, String expected, ulong reference_steps = 0) @private
{
	expect_program_from(workers, "", path, expected, reference_steps);
}

fn void expect_program_from(Workers* workers, String source, String path, String expected, ulong reference_steps) @private
{
	@pool()
	{
		String label = path.len > 0 ? path : source;
		Program program;
		defer program.free();
		if (catch (path.len > 0 ? program.translate_file(tmem, path) : program.translate(tmem, source)))
		{
			unreachable("%s\ndid not translate: %s", label, program.error.describe(tmem));
		}
		Term* main_call = program.call_without_arguments(tmem, "main");
		assert(main_call != null, "%s has no main()", label);
		Reduction reduction;
		Term* alone = reduce_together(tmem, main_call, &reduction, LANGUAGE_TEST_MAX_INTERACTIONS, null, &program.definitions);
		assert(alone != null, "%s\nstopped on one thread: %s", label, reduction.outcome);
		String printed = value_text(&program, alone);
		assert(printed == expected, "%s\ngave %s, expected %s", label, printed, expected);
		Term* together = reduce_together(tmem, main_call, &reduction, LANGUAGE_TEST_MAX_INTERACTIONS, workers, &program.definitions);
		assert(together != null, "%s\nstopped on %d agents: %s", label, workers.agents.len, reduction.outcome);
		assert(together.equals(alone), "%s\ngave %s on %d agents and %s on one thread", label, together.to_string(tmem),
			workers.agents.len, alone.to_string(tmem));
		if (reference_steps == 0) return;
		ReferenceReduction reference = reduce_by_substitution(tmem, main_call, reference_steps, 5_000_000,
			&program.definitions, program.method_bodies.array_view());
		Term* reference_result = reference.ending_call ? reference.ending_call : reference.normal_form;
		assert(reference_result != null, "%s\nthe substitution reducer gave up", label);
		assert(reference_result.equals(alone), "%s\ngave %s by substitution and %s on the machine", label,
			reference_result.to_string(tmem), alone.to_string(tmem));
	};
}

// The translation refuses `source` at `line` and `column` with a message that contains `words`.
fn void expect_translation_error(String source, uint line, uint column, String words) @private
{
	expect_error_in(source, "", "", line, column, words);
}

// The translation of the file at `path` fails in the file `failing` at `line` and `column`.
fn void expect_file_error(String path, String failing, uint line, uint column, String words) @private
{
	expect_error_in("", path, failing, line, column, words);
}

fn void expect_error_in(String source, String path, String failing, uint line, uint column, String words) @private
{
	@pool()
	{
		String label = path.len > 0 ? path : source;
		Program program;
		defer program.free();
		bool failed = !@ok(path.len > 0 ? program.translate_file(tmem, path) : program.translate(tmem, source));
		assert(failed, "%s translated, though it should not", label);
		SourceError error = program.error;
		assert(error.path == failing && error.line == line && error.column == column && error.message.contains(words),
			"%s: got %s, expected %s, line %d, column %d and `%s`", label, error.describe(tmem), failing, line, column, words);
	};
}

fn void the_language_programs_give_their_values() @test
{
	Workers workers;
	workers.init(language_test_agents());
	defer workers.free();

	// fact with one method per case. fact(0) counts as a method for I64; when
	// its arm fails, the method for Any runs.
	String fact = "fact(0): 1 end\nfact(n): n * fact(n - 1) end\n";
	expect_program(&workers, string::tformat("%smain(): fact(10) end", fact), "3628800", 100_000);
	expect_program(&workers, string::tformat("%smain(): fact(20) end", fact), "2432902008176640000");

	String fib = `
fib(n of I64):
  match n:
    0: 0
    1: 1
    _: fib(n - 1) + fib(n - 2)
  end
end
`;
	expect_program(&workers, string::tformat("%smain(): fib(12) end", fib), "144", 1_000_000);
	expect_program(&workers, string::tformat("%smain(): fib(20) end", fib), "6765");

	// classify as DESIGN.md writes it.
	expect_program(&workers, `
classify(age):
  match age:
    < 13: "child"
    < 20: "teen"
    _: "adult"
  end
end
main(): Array(classify(5) classify(13) classify(19) classify(20) classify(70)) end
`, `Array(Text, "child" "teen" "teen" "adult" "adult")`, 10_000);
	// describe exactly as DESIGN.md writes it. Under rule 1 a literal counts as
	// its type, so describe(0) runs the method for I64 and gives "zero".
	expect_program(&workers, `
describe(0): "zero" end
describe(n of I64) when n < 0: "negative integer" end
describe(n of I64): "positive integer" end
describe(x of Number): "some other number" end
describe(_): "not a number" end
main(): Array(describe(0) describe(-3) describe(7) describe(2.5) describe("0") describe(True)) end
`, `Array(Text, "zero" "negative integer" "positive integer" "some other number" "not a number" "not a number")`,
		10_000);
	// Number is the parent of I64 and F64: arrays of both, parameters of either.
	expect_program(&workers, `
half(x of Number): x / 2 end
half(x of F64): x / 2.0 end
kind(x of Number): "number" end
kind(_): "other" end
main(): (Array(1 2.5), Array(Number, 1 2), half(9), half(3.0), kind(1), kind(1.5), kind("1")) end
`, `(Array(Number, 1 2.5), Array(Number, 1 2), 4, 1.5, "number", "number", "other")`, 10_000);

	// Dispatch on a hierarchy: the most specific method runs; a constructor
	// pattern counts as its type and takes the fields apart.
	expect_program(&workers, `
abstract Shape
abstract Round is Shape
type Circle is Round: radius end
type Ellipse is Round: wide narrow end
type Square is Shape: side end
type Rectangle is Shape: width height end

area(Circle(r)): 3 * r * r end
area(Ellipse(a, b)): 3 * a * b end
area(Square(s)): s * s end
area(Rectangle(w, h)): w * h end

kind(x of Round): 1 end
kind(x of Shape): 2 end
kind(_): 3 end

total(a, b): area(a) + area(b) end

main(): Array(area(Circle(2)) area(Ellipse(2, 3)) area(Square(3)) area(Rectangle(2, 5))
  kind(Circle(1)) kind(Square(1)) kind(7) kind(True) total(Square(2), Circle(1))) end
`, "Array(I64, 12 18 9 10 1 2 3 3 7)", 10_000);

	String sum = `
sum_from(items of Array, index of I64, total of I64):
  match index < length(items):
    True: sum_from(items, index + 1, total + at(items, index))
    False: total
  end
end
`;
	expect_program(&workers, string::tformat("%smain(): sum_from(Array(I64, 1 2 3 4 5 -6 70), 0, 0) end", sum), "79", 10_000);
	DString elements;
	elements.init(tmem);
	for (uint element = 1; element <= 2000; element++) elements.appendf(" %d", element);
	expect_program(&workers, string::tformat("%smain(): sum_from(Array(I64,%s), 0, 0) end", sum, elements.str_view()), "2001000");

	// Function values: passed, returned with what they capture, and applied.
	expect_program(&workers, `
twice(f, x): f(f(x)) end
double(n): n * 2 end
compose(f, g): do(x): f(g(x)) end end
main():
  add := do(a): do(b): a + b end end
  add_three := add(3)
  Array(twice(add_three, 10) twice(double, 5) compose(double, add_three)(1) (do(x, y): x - y end)(9, 4)
    twice(do(n): n * n end, 3))
end
`, "Array(I64, 16 20 8 5 81)", 10_000);
}

// `with(array, index, value)` gives the array with one element changed; the
// array another name holds stays as it was. A loop that fills an array changes
// it where it is, one turn at a time. `with` is a function name beside the
// `with` of a handler's state.
fn void arrays_are_updated_with_with() @test
{
	Workers workers;
	workers.init(language_test_agents());
	defer workers.free();
	expect_program(&workers, "main(): with(Array(1 2 3), 1, 20) end", "Array(I64, 1 20 3)", 1_000);
	expect_program(&workers, "main():\n  a := Array(1 2 3)\n  b := with(a, 0, 9)\n  (a, b, at(b, 0) + at(a, 0))\nend",
		"(Array(I64, 1 2 3), Array(I64, 9 2 3), 10)", 1_000);
	expect_program(&workers, `
squares(items of Array, index of I64):
  match index < length(items):
    True: squares(with(items, index, index * index), index + 1)
    False: items
  end
end
main(): squares(Array(0 0 0 0 0 0), 0) end
`, "Array(I64, 0 1 4 9 16 25)", 10_000);
	expect_program(&workers, "main(): (with(Array(1 2), 0, 2.5), with(Array(1 2), 1, \"two\")) end",
		"(Array(Number, 2.5 2), Array(Any, 1 \"two\"))", 1_000);
	expect_program(&workers, "apply(f, a, i, v): f(a, i, v) end\nmain(): apply(with, Array(True False), 1, True) end",
		"Array(Bool, True True)", 1_000);
	expect_program(&workers, `
effect State: get() end
main():
  handle with(Array(1 2), 0, State.get()) with state := 7:
    State.get(): resume(state)
  end
end
`, "Array(I64, 7 2)");
	expect_translation_error("main(): with(Array(1 2), 0) end", 1, 9, "`with` takes 3 arguments");
	expect_translation_error("with(a, i, v): a end", 1, 1, "built in");
}

fn void texts_are_values() @test
{
	Workers workers;
	workers.init(language_test_agents());
	defer workers.free();
	// A text that is the whole result prints as its characters; inside a value, as it is written.
	expect_program(&workers, `main(): "tab\there" end`, "tab\there", 1_000);
	expect_program(&workers, `main(): ("a\"b\\c\n", "") end`, `("a\"b\\c\n", "")`, 1_000);
	// text(...) joins texts and numbers; length counts characters; = and < compare.
	expect_program(&workers, `main(): (text("x=", 3, ", y=", -1.5), text(), text(7), length("héllo"), length(""), "abc" = "abc",
  "abc" < "abd", "b" < "a", "é" > "z") end`, `("x=3, y=-1.5", "", "7", 5, 0, True, True, False, True)`, 10_000);
	// text(...) writes an F64 as a printed result does.
	expect_program(&workers, `main(): text(100.0, " ", 1000000.0, " ", 0.0025, " ", 10000000000000000.0) end`,
		"100.0 1000000.0 0.0025 1e16", 1_000);
	// Text literals in method heads count as Text (rule 1); in arms they compare after a type test.
	expect_program(&workers, `
greet("bob"): "hi bob" end
greet(name of Text): text("hello ", name) end
greet(_): "who?" end
answer(word):
  match word:
    "yes" or "y": 1
    "no": 0
    < "m": 2
    in "m" to "p": 3
    _: 4
  end
end
main(): (greet("bob"), greet("ann"), greet(3), Array(I64, answer("y") answer("no") answer("apple") answer("nut") answer("zebra")
  answer(5))) end
`, `("hi bob", "hello ann", "who?", Array(I64, 1 0 2 3 4 4))`, 100_000);
	// Texts in arrays, tuples, constructors and typed fields.
	expect_program(&workers, `
type Person: name of Text age of I64 end
label(Person(name, age)): text(name, " (", age, ")") end
main(): (Array("a" "b"), Array(Text), ("x", 1), Person("ann", 31), label(Person("bob", 27))) end
`, `(Array(Text, "a" "b"), Array(Text), ("x", 1), Person("ann", 31), "bob (27)")`, 10_000);
	// Operators with methods keep the built-in methods of = and < for texts.
	expect_program(&workers, `
enum Color: Red Green end
(a of Color) < (b of Color): a = Red and b = Green end
(a of Color) = (b of Color): match (a, b): (Red, Red) or (Green, Green): True  _: False end end
less(a, b): a < b end
main(): (less(Red, Green), less("a", "b"), less(2.0, 1.0), less(1, 2)) end
`, "(True, True, False, True)", 10_000);
	// Errors carry texts as they are written.
	expect_program(&workers, "effect Fail: fail(message) end\nmain(): Fail.fail(text(\"bad \", 3)) + 1 end",
		`line 2, column 9: Fail.fail("bad 3") was performed, and no handler takes it`);
	expect_program(&workers, "f(\"a\"): 1 end\nmain(): f(\"b\") end", `line 1, column 1: no arm of f(Text) takes ("b")`);
	expect_program(&workers, "f(x) of Text: x end\nmain(): f(1) end", "line 1, column 1: the result of f must be a value of type Text, and is 1");
	// A join whose parts perform: they are performed in order, then joined.
	expect_program(&workers, `
effect Ask: name() end
main():
  handle text("hi ", Ask.name(), " and ", Ask.name()):
    Ask.name(): resume("ann")
    return(value): value
  end
end
`, "hi ann and ann", 10_000);
	// A Bool in a join stays unreduced, as the machine joins only texts and numbers; the run reports it.
	expect_program(&workers, `main(): text("a", True) end`,
		"line 1, column 9: `text` joins texts and numbers, and was given True (Bool)");
}

// count_down(100000) runs in a net of the same size as count_down(1000): the
// tail call keeps no space, the type test of its literal arm included.
fn void a_tail_call_loop_of_a_program_runs_in_a_net_of_constant_size() @test
{
	Workers workers;
	workers.init(language_test_agents());
	defer workers.free();
	uint[2] cells_used;
	long[2] counts = { 1000, 100_000 };
	foreach (index, count : counts)
	{
		@pool()
		{
			String source = string::tformat("count_down(0): 0 end\ncount_down(n): count_down(n - 1) end\n"
				"main(): count_down(%d) end", count);
			Program program;
			defer program.free();
			if (catch program.translate(tmem, source)) unreachable("%s", program.error.describe(tmem));
			Net net;
			net.init(TEST_RESERVED_CELLS);
			defer net.free();
			net.definitions = &program.definitions;
			encode(&net, program.call_without_arguments(tmem, "main"));
			Reduction reduction = normalize(&net, 100 * (ulong)count, TEST_MAX_CELLS);
			assert(reduction.outcome == NORMAL_FORM, "count_down(%d) stopped: %s", count, reduction.outcome);
			assert(readback(tmem, &net).to_string(tmem) == "0");
			cells_used[index] = net.used;
			expect_program(&workers, source, "0");
		};
	}
	assert(cells_used[0] == cells_used[1], "the net grew from %d to %d cells", cells_used[0], cells_used[1]);
}

fn void arms_guards_and_the_next_method_run_in_the_order_of_the_design() @test
{
	Workers workers;
	workers.init(language_test_agents());
	defer workers.free();

	// A literal counts as its type, and its value is an arm: pick(0) runs the
	// method for I64 and takes its first arm.
	expect_program(&workers, `
pick(0): 0 end
pick(n of I64): 1 end
pick(_): 2 end
main(): Array(pick(0) pick(5) pick(True)) end
`, "Array(I64, 0 1 2)", 10_000);

	// A literal of each type counts as that type: 1.5 as F64, "a" as Text,
	// True as Bool. Each method's value is an arm, and a subject of another
	// type falls to the next method.
	expect_program(&workers, `
tag(1.5): "one and a half" end
tag(x of F64): "other F64" end
tag("a"): "letter a" end
tag(_): "other" end
main(): Array(tag(1.5) tag(2.5) tag("a") tag("b") tag(True)) end
`, `Array(Text, "one and a half" "other F64" "letter a" "other" "other")`, 10_000);

	expect_program(&workers, `
flag(True): 1 end
flag(_): 0 end
main(): Array(flag(True) flag(False)) end
`, "Array(I64, 1 0)", 10_000);

	// When every arm of the most specific method fails, the next one runs.
	expect_program(&workers, `
abstract Shape
type Circle is Shape: radius end
type Square is Shape: side end
size(Circle(r)) when r > 10: 100 end
size(Circle(r)) when r > 5: 50 end
size(s of Shape): 1 end
size(_): 0 end
main(): Array(size(Circle(20)) size(Circle(7)) size(Circle(2)) size(Square(9)) size(4)) end
`, "Array(I64, 100 50 1 1 0)", 10_000);

	expect_program(&workers, `
sign(n of I64) when n < 0: -1 end
sign(n of I64) when n = 0: 0 end
sign(n of I64): 1 end
kind(0): 1 end
kind(True): 2 end
kind(_): 3 end
main(): Array(sign(-5) sign(0) sign(8) kind(0) kind(True) kind(5) kind(False) kind(do(x): x end)) end
`, "Array(I64, -1 0 1 1 2 3 3 3)", 10_000);
}

fn void patterns_take_values_apart() @test
{
	Workers workers;
	workers.init(language_test_agents());
	defer workers.free();
	String types = `
enum Option: Some(value) None end
enum List: Empty Link(head, tail) end
`;
	expect_program(&workers, string::tformat(`%s
length_of(Empty): 0 end
length_of(Link(_, tail)): 1 + length_of(tail) end

sum_options(Empty): 0 end
sum_options(Link(Some(x), rest)): x + sum_options(rest) end
sum_options(Link(None, rest)): sum_options(rest) end

unwrap(option, fallback):
  match option:
    Some(v): v
    None: fallback
  end
end

main():
  xs := Link(Some(1), Link(None, Link(Some(5), Empty)))
  Array(length_of(xs) sum_options(xs) unwrap(Some(4), 0) unwrap(None, 7))
end
`, types), "Array(I64, 3 6 4 7)", 100_000);

	expect_program(&workers, string::tformat(`%s
first(Link(h, _)): Some(h) end
first(Empty): None end
main(): Array(first(Link(Link(1, Empty), Empty)) first(Empty)) end
`, types), "Array(Option, Some(Link(1, Empty)) None)", 10_000);

	expect_program(&workers, `
digit(d):
  match d:
    in 0 to 9 as x: x
    _: -1
  end
end
both(a, b):
  match (a, b):
    (0, 0): 0
    (0, _) or (_, 0): 1
    (x, y) when x = y: 2
    _: 3
  end
end
bound(n):
  match n:
    <= 0: 0
    >= 100: 100
    > 50: 51
    = 7: 70
    _: n
  end
end
main(): Array(digit(0) digit(9) digit(10) digit(-1) both(0, 0) both(3, 0) both(0, 3) both(4, 4) both(1, 2)
  bound(-5) bound(0) bound(100) bound(77) bound(7) bound(42)) end
`, "Array(I64, 0 9 -1 -1 0 1 1 2 3 0 0 100 51 70 42)", 10_000);
}

fn void tuples_are_values() @test
{
	Workers workers;
	workers.init(language_test_agents());
	defer workers.free();
	// Arguments, results, method parameters, bindings, a match on one tuple,
	// tuples in arrays and one type per size.
	expect_program(&workers, `
swap((a, b)): (b, a) end
sum((a, b)): a + b end
size((_, _)): 2 end
size((_, _, _)): 3 end
size(_): 0 end
classify(t):
  match t:
    (0, _): 0
    (_, 0): 1
    _: 2
  end
end
main():
  (x, y) := swap((1, 2))
  p := (x, y)
  (a, (b, _)) := (10, (20, 30))
  Array(x y sum(p) size((1, 2, 3)) size(p) size(5) classify((0, 5)) classify((5, 0)) classify((1, 1))
    classify(3) a b sum(at(Array((1, 2) (3, 4)), 1)))
end
`, "Array(I64, 2 1 3 3 2 0 0 1 2 2 10 20 7)", 10_000);

	expect_program(&workers, "main(): (3, (4, True), Array((1, 2) (3, 4))) end",
		"(3, (4, True), Array(Tuple2, (1, 2) (3, 4)))", 10_000);

	expect_program(&workers, "f(p):\n (0, y) := p\n y\nend\nmain(): f((1, 2)) end",
		"line 2, column 2: no arm of this binding takes ((1, 2))", 10_000);
	expect_translation_error("f(p):\n (y, y) := p\n y\nend", 2, 6, "named twice");
}

fn void ranges_are_values() @test
{
	Workers workers;
	workers.init(language_test_agents());
	defer workers.free();
	expect_program(&workers, `
inside(d, r):
  match d:
    in r: 1
    _: 0
  end
end
main():
  r := 1 to 9
  Array(inside(5, r) inside(10, r) inside(1, 1 to 1) inside(3, 0 + 4 to 2 * 5) inside(0, r) inside(9, r))
end
`, "Array(I64, 1 0 1 0 0 1)", 10_000);

	expect_program(&workers, `
main():
  r := 1 to 9
  Array(Bool, (7 matches in r) (12 matches in r) (3 matches in 1 to 4))
end
`, "Array(Bool, True False True)", 10_000);

	expect_program(&workers, "main(): (1 to 9, Array((1 to 2) (3 to 4)), 2 * 3 to 10 - 1) end",
		"(1 to 9, Array(Range, (1 to 2) (3 to 4)), 6 to 9)", 10_000);
}

fn void modules_import_export_and_extend_each_other() @test
{
	Workers workers;
	workers.init(language_test_agents());
	defer workers.free();
	// Qualified calls, constructors and patterns; a method added to an imported
	// function for a type of the importing file; imports relative to the file.
	expect_program_file(&workers, "test/modules/uses_geometry.mito", "Array(I64, 12 9 10 1 0 9 0 1)", 10_000);
	// A file imported by two others is loaded once, so their types are the same.
	expect_program_file(&workers, "test/modules/diamond.mito", "5", 10_000);
	// Source not read from a file imports relative to the working directory.
	expect_program(&workers, "import \"test/modules/geometry.mito\" as geo\nmain(): geo.area(geo.unit()) end", "1", 10_000);

	String geometry = "import \"test/modules/geometry.mito\" as geo\n";
	expect_file_error("test/modules/cycle_main.mito", "test/modules/cycle_b.mito", 2, 1,
		"import cycle: test/modules/cycle_a.mito imports test/modules/cycle_b.mito, which imports test/modules/cycle_a.mito");
	expect_translation_error(string::tformat("%smain(): geo.secret(1) end", geometry), 2, 9,
		"`secret` is not exported by test/modules/geometry.mito");
	expect_translation_error(string::tformat("%smain(): geo.Hidden(1) end", geometry), 2, 9, "`Hidden` is not exported");
	expect_translation_error(string::tformat("%sf(geo.Hidden(v)): v end", geometry), 2, 3, "`Hidden` is not exported");
	expect_translation_error("main(): nope.f() end", 1, 9, "unknown module `nope`");
	expect_translation_error(string::tformat("%sf(geo): geo.area(geo) end", geometry), 2, 9, "hides the imported module");
	expect_translation_error(string::tformat("%sgeo.area(x of I64): 0 end", geometry), 2, 1,
		"takes a parameter of a type this file declares");
	expect_translation_error(string::tformat("%stype T: a end\ngeo.secret(T(a)): 0 end", geometry), 3, 1, "`secret` is not exported");
	expect_translation_error(string::tformat("%stype T: a end\nexport geo.area(T(a)): 0 end", geometry), 3, 8,
		"the module that declares the function exports it");
	expect_translation_error(string::tformat("%sgeo(x): x end", geometry), 1, 1, "names both an imported module and a function");
	expect_translation_error("export f(1): 1 end\nf(x): 2 end", 2, 1, "all exported, or none");
	expect_translation_error("import \"test/modules/nowhere.mito\" as n\nmain(): 1 end", 1, 8,
		"there is no file test/modules/nowhere.mito");
	expect_file_error("test/modules/missing_file.mito", "test/modules/missing_file.mito", 0, 0, "cannot be read");
	expect_error_in("import \"test/modules/no_header.mito\" as n\nmain(): 1 end", "", "test/modules/no_header.mito", 1, 1,
		"begins with `module name`");
	expect_error_in(string::tformat("%simport \"test/modules/twin.mito\" as twin\nmain(): 1 end", geometry), "",
		"test/modules/twin.mito", 1, 1, "already the name of test/modules/geometry.mito");
	// Methods of different modules that overlap and are not comparable, as in Mitos 1.
	expect_file_error("test/modules/overlap_main.mito", "test/modules/overlap_main.mito", 6, 1,
		"the methods describe(Circle, Any) (test/modules/overlap_circle.mito: line 5, column 1) and describe(Any, Square) "
		"(test/modules/overlap_main.mito: line 6, column 1) are of different modules and both take arguments of types "
		"(Circle, Square), and neither is more specific");
}

fn void operators_get_methods() @test
{
	Workers workers;
	workers.init(language_test_agents());
	defer workers.free();
	String vector = `
type Vector: x y end
(Vector(ax, ay)) + (Vector(bx, by)): Vector(ax + bx, ay + by) end
(Vector(ax, ay)) * (k of I64): Vector(ax * k, ay * k) end
-(Vector(x, y)): Vector(-x, -y) end
(a of Vector) - (b of Vector): a + -b end
total(a, b, c): a + b + c end
`;
	expect_program(&workers, string::tformat(`%s
main(): Array(Vector, (Vector(1, 2) + Vector(3, 4)) (Vector(1, 2) * 3) (-Vector(1, 2)) (Vector(5, 5) - Vector(1, 2))
  total(Vector(1, 0), Vector(0, 1), Vector(2, 2))) end
`, vector), "Array(Vector, Vector(4, 6) Vector(3, 6) Vector(-1, -2) Vector(4, 3) Vector(3, 3))", 10_000);
	// Numbers still use the operation, through the built-in method when an operand may be something else.
	expect_program(&workers, string::tformat(`%s
main(): Array(I64, total(1, 2, 3) (7 - 10) (-5) (2 * 3 mod 4)) end
`, vector), "Array(I64, 6 -3 -5 2)", 10_000);
	expect_program(&workers, string::tformat("%s\nmain(): (total(1.5, 2.5, 3.0), -total(1.5, 0.0, 0.0)) end", vector), "(7.0, -1.5)", 10_000);

	expect_program(&workers, `
enum Color: Red Green Blue end
rank(Red): 0 end
rank(Green): 1 end
rank(Blue): 2 end
(a of Color) = (b of Color): rank(a) = rank(b) end
(a of Color) < (b of Color): rank(a) < rank(b) end
main(): Array(Bool, (Red = Red) (Red = Blue) (Green < Blue) (Blue < Red) (Blue > Red) (Red <= Red) (Blue >= Green)
  (2 + 3 = 5) (1 < 2) (match Green: = Green: True  _: False end) (Blue matches > Green)) end
`, "Array(Bool, True False True False True True True True True True True)", 10_000);

	// An operator without methods is the operation node; with methods, a use
	// whose operands are known numbers still is, and any other use is a call.
	@pool()
	{
		Program program;
		defer program.free();
		String source = `
type Vector: x y end
(Vector(ax, ay)) + (Vector(bx, by)): Vector(ax + bx, ay + by) end
inc(n of I64): n + 1 end
add(a, b): a + b end
less(a, b): a < b end
`;
		if (catch program.translate(tmem, source, false)) unreachable("%s", program.error.describe(tmem));
		// Methods 1 and 2 are the built-in ones of + for I64 and for F64.
		String[4] expected = { "λa.λb.(+ a b)", "λa.(+ a 1)", "λa.λb.<0 a b>", "λa.λb.(< a b)" };
		foreach (index, body : expected)
		{
			sz method = index == 0 ? 1 : index + 2;
			String printed = program.method_bodies[method].to_string(tmem);
			assert(printed == body, "method %d is %s, expected %s", method, printed, body);
		}
	};
	expect_translation_error("(a of I64) + (b of I64): 1 end", 1, 1, "is built in");
	expect_translation_error("-(n of I64): 1 end", 1, 1, "is built in");
	expect_translation_error("(a of F64) * (b of F64): 1 end", 1, 1, "the method of `*` for (F64, F64) is built in");
}

fn void f64_numbers_are_values() @test
{
	Workers workers;
	workers.init(language_test_agents());
	defer workers.free();
	// Literals with a fraction, an exponent or both; arithmetic and comparisons on two F64s.
	expect_program(&workers, "main(): (1.5 + 2.25, 7.0 / 2.0, 7 / 2, 2.5e-3, 1e6, 1.5e-7, 1e16, 0.1 + 0.2, 3.0 * -4.0, 1.0 < 2.0, 1.5 = 1.5) end",
		"(3.75, 3.5, 3, 0.0025, 1000000.0, 1.5e-7, 1e16, 0.30000000000000004, -12.0, True, True)", 10_000);
	// Division by zero follows IEEE 754; infinities and NaN have no literal and print as a join writes them.
	expect_program(&workers, "main(): (1.0 / 0.0, -1.0 / 0.0, 0.0 / 0.0, (0.0 / 0.0) = (0.0 / 0.0)) end", "(inf, -inf, nan, False)", 10_000);
	// Minus before a value of unknown type picks the operation by the kind of number.
	expect_program(&workers, "neg(x): -x end\nmain(): (neg(2.5), neg(3), neg(0.0), -(1.5)) end", "(-2.5, -3, -0.0, -1.5)", 10_000);
	// Literal patterns, `of F64`, comparisons and ranges. A literal in a method's head
	// counts as its type (rule 1), so sign(0.0) runs the first method for F64, whose arm
	// 0.0 matches; a comparison or a range with F64 ends matches only F64s.
	expect_program(&workers, `
sign(0.0): 0 end
sign(x of F64) when x < 0.0: -1 end
sign(x of F64): 1 end
sign(_): 99 end
band(x):
  match x:
    in 0.0 to 0.5: 1
    < 0.0: 2
    1.5 or 2.5: 3
    _: 4
  end
end
main(): Array(I64, sign(0.0) sign(-2.5) sign(4.0) sign(4) band(0.25) band(-1.0) band(2.5) band(9.0) band(1)) end
`, "Array(I64, 0 -1 1 99 1 2 3 4 4)", 100_000);
	// F64s in arrays, tuples, constructors and typed fields.
	expect_program(&workers, `
type Point: x of F64 y of F64 end
norm2(Point(x, y)): x * x + y * y end
main(): (Array(1.5 -2.5), Array(F64, 1.0), (1.5, 2), Point(3.0, 4.0), norm2(Point(3.0, 4.0)), 1.0 to 2.5) end
`, "(Array(F64, 1.5 -2.5), Array(F64, 1.0), (1.5, 2), Point(3.0, 4.0), 25.0, 1.0 to 2.5)", 10_000);
	// A field of type F64 given an I64 performs a TypeError; nothing converts implicitly.
	expect_program(&workers, "type Point: x of F64 y of F64 end\nmain(): Point(1, 2.0) end",
		"line 2, column 9: the field x of Point must be a value of type F64, and is 1");
	// An I64 with an F64 stays an unreduced operation; the run reports it.
	expect_program(&workers, "main(): 1 + 2.0 end",
		"line 1, column 11: `+` takes two numbers of one type, and was given 1 (I64) and 2.0 (F64)");
	// Operator methods: the built-in ones for F64 come beside those for I64.
	expect_program(&workers, `
type Money: cents end
(Money(a)) + (Money(b)): Money(a + b) end
total(a, b): a + b end
main(): (total(Money(1), Money(2)), total(1.5, 2.0), total(1, 2), -total(0.5, 0.25)) end
`, "(Money(3), 3.5, 3, -0.75)", 10_000);
}

fn void matches_tests_a_value_and_names_its_parts_for_the_rest_of_the_guard() @test
{
	Workers workers;
	workers.init(language_test_agents());
	defer workers.free();
	expect_program(&workers, `
enum Option: Some(value) None end
big(o) when o matches Some(v) and v > 10: 1 end
big(_): 0 end
pick(a, b):
  match:
    a matches Some(x) and x > 0: 1
    b matches Some(_) or None: 2
    _: 3
  end
end
main(): Array(big(Some(20)) big(Some(5)) big(None) big(7) pick(Some(1), 5) pick(Some(-1), None) pick(None, 5)) end
`, "Array(I64, 1 0 0 0 1 2 3)", 10_000);

	expect_program(&workers, `
enum Option: Some(value) None end
main(): Array(Bool, (Some(3) matches Some(_)) (None matches Some(_)) (5 matches in 1 to 9) (not (7 matches 0 or 1))
  (Some(2) matches Some(n) and n = 2) (Some(Some(4)) matches Some(Some(k)) and k > 3 and k < 5)) end
`, "Array(Bool, True False True True True True)", 10_000);

	// The names are for the rest of the guard only, not for the body.
	expect_translation_error("enum Option: Some(value) None end\nf(o) when o matches Some(v): v end", 2, 30, "unknown name `v`");
}

fn void constructors_take_their_fields_by_name() @test
{
	Workers workers;
	workers.init(language_test_agents());
	defer workers.free();
	expect_program(&workers, `
type Point: x y end
enum Shape: Circle(radius) Rect(width, height) end
area(Circle(r)): 3 * r * r end
area(Rect(w, h)): w * h end
px(Point(x, _)): x end
py(Point(_, y)): y end
main(): Array(px(Point(y := 4, x := 3)) py(Point(1, y := 2)) area(Rect(height := 5, width := 2))
  area(Circle(radius := 1)) px(Point(x := 7, y := 0))) end
`, "Array(I64, 3 2 10 3 7)", 10_000);

	expect_translation_error("type P: a b end\nf(): P(a := 1) end", 2, 6, "needs its field `b`");
	expect_translation_error("type P: a b end\nf(): P(a := 1, c := 2, b := 3) end", 2, 16, "has no field `c`");
	expect_translation_error("type P: a b end\nf(): P(a := 1, a := 2) end", 2, 16, "given twice");
	expect_translation_error("type P: a b end\nf(): P(1, a := 2) end", 2, 11, "given twice");
	expect_translation_error("type P: a b end\nf(): P(1, 2, 3, a := 2) end", 2, 6, "gives 3 by position");
	expect_translation_error("type P: a b end\nf(): P(a := 1, 2) end", 2, 16, "comes after a named one");
	expect_translation_error("g(a): a end\nf(): g(a := 1) end", 2, 8, "only by constructors");
	expect_translation_error("type P: a a end", 1, 11, "named twice");
}

fn void logic_blocks_and_chains_translate() @test
{
	Workers workers;
	workers.init(language_test_agents());
	defer workers.free();
	// `and` and `or` leave the right side alone when the left decides: forever() never ends.
	expect_program(&workers, `
forever(n): forever(n + 1) end
truth(a, b):
  match:
    a and not b: 1
    a or b: 2
    _: 3
  end
end
main(): Array(Bool, (False and forever(0)) (True or forever(0)) (not False) (3 <= 3) (4 >= 5) (2 > 1)
  (truth(True, False) = 1) (truth(False, True) = 2) (truth(False, False) = 3)) end
`, "Array(Bool, False True True True False True True True True)", 10_000);

	expect_program(&workers, `
inc(x): x + 1 end
scale(x, by): x * by end
main():
  start := 5
  shifted := start - 1
  value := chain shifted:
    inc
    scale(10)
    inc
  end
  value mod 7 + 17 / 5
end
`, "5", 10_000);
}

fn void ergonomics_block_statements_evaluate_discarded_expressions() @test
{
	Workers workers;
	workers.init(language_test_agents());
	defer workers.free();
	expect_program(&workers, `main():
  1 + 2
  kept := 40
  _ := kept / 2
  kept + 2
end`, "42", 10_000);
	expect_program(&workers, "main():\n  1 / 0\n  _ := 2 / 0\n  42\nend",
		"line 2, column 5: division by zero: 1 / 0");
	expect_program(&workers, "main():\n  _ := 2 / 0\n  1 / 0\n  42\nend",
		"line 2, column 10: division by zero: 2 / 0");
	expect_outside(&workers, "main():\n  Console.print(\"before\")\n  _ := 1 / 0\n  Console.print(\"too late\")\n  42\nend",
		"", "before\n", "line 3, column 10: division by zero: 1 / 0");
}

fn void ergonomics_piecewise_tries_conditions_and_binds_the_selected_arm() @test
{
	Workers workers;
	workers.init(language_test_agents());
	defer workers.free();
	expect_program(&workers, `
choose(a, b, option):
  (a = 1 or b = 2: "boolean" or option matches Some(n) and n > 0: text("some ", n) or "fallback")
end
pick(option, n): (option matches Some(n): n or n) end
forever(n): forever(n + 1) end
main():
  (choose(1, 0, None), choose(0, 2, None), choose(0, 0, Some(3)), choose(0, 0, Some(-2)),
    pick(Some(8), 99), pick(None, 99), (1 < 2: (False or True) or False),
    (2 < 1: False or False or True), (2 < 1: 1 / 0 or 3), (2 > 1: 4 or forever(0)))
end
`, `("boolean", "boolean", "some 3", "fallback", 8, 99, True, True, 3, 4)`, 100_000);
}

fn void ergonomics_chain_passes_values_to_fields_constructors_and_arguments() @test
{
	Workers workers;
	workers.init(language_test_agents());
	defer workers.free();
	expect_program(&workers, `
type Inventory: stock end
type Parcel: left right end
tag(prefix, value): text(prefix, value) end
main():
  inventory := chain Map("pens" 4):
    Inventory
  end
  pens := chain inventory: .stock, find("pens"), valueOr(0) end
  label := chain pens: Parcel(_, _ + 1), .right, tag("count=", _ * 2) end
  named := chain pens: Parcel(left := 1, right := _), .right end
  nested := chain 3: tag("outside ", chain _ + 1: tag("inside ", _ + 1) end) end
  (pens, label, named, nested, chain pens: Some end)
end
`, `(4, "count=10", 4, "outside inside 5", Some(4))`, 100_000);
}

fn void ergonomics_effects_follow_statement_chain_and_piecewise_order() @test
{
	Workers workers;
	workers.init(language_test_agents());
	defer workers.free();
	expect_outside(&workers, `
mark(value):
  Console.print(value)
  value
end
passes(label, answer):
  Console.print(label)
  answer
end
join(a, b, c): text(a, b, c) end
main():
  cell := Cells.create(0)
  Console.print("begin")
  _ := Cells.write(cell, 2)
  Cells.write(cell, 3)
  joined := chain mark("seed"):
    join(mark("prefix"), _, _)
    Console.print
  end
  value := chain Cells.read(cell): Cells.write(cell, _ + 1), Some end
  chosen := (passes("first condition", False): mark("unexpected")
    or value matches Some(n) and passes("second condition", n > 3): mark(text("hit ", n))
    or passes("late condition", True): mark("also unexpected")
    or mark("miss"))
  (2 < 1: Console.print("unexpected") or Console.print("fallback"))
  _ := Console.print("end")
  (joined, chosen, Cells.read(cell))
end
`, "", "begin\nseed\nprefix\nprefixseedseed\nfirst condition\nsecond condition\nhit 4\nfallback\nend\n",
		`("prefixseedseed", "hit 4", 4)`);
}

fn void translated_bodies_have_the_expected_terms() @test
{
	@pool()
	{
		Program program;
		defer program.free();
		String source = `
double(n of I64): n * 2 end
is_zero(n of I64): match n: 0: True _: False end end
square_next(x of I64):
  y := x + 1
  y * y
end
answer(): 42 end
both(a of I64, b): match (a, b): (0, y): y _: 1 end end
`;
		if (catch program.translate(tmem, source, false)) unreachable("%s", program.error.describe(tmem));
		// The match on (a, b) tests the subjects one by one and builds no tuple.
		String[5] expected = { "λa.(* a 2)", "λa.[(= a 0) {2:0} {2:1}]", "λa.(λb.(* b b)) (+ a 1)", "λa.42",
			"λa.λb.[(= a 0) 1 b]" };
		foreach (index, body : expected)
		{
			String printed = program.method_bodies[index].to_string(tmem);
			assert(printed == body, "method %d is %s, expected %s", index, printed, body);
		}
	};
}

// A type that takes a parameter: a method for `Box of I64` takes only boxes of
// I64s, one for `Box` or `Box of T` every box; `Box of I64` is a `Box of
// Number`; a value whose argument is not known (`None`) is of the type itself;
// arrays dispatch on their element type.
fn void types_take_a_parameter() @test
{
	Workers workers;
	workers.init(language_test_agents());
	defer workers.free();
	expect_program(&workers, `
type Box of T: value of T end
describe(b of Box of I64): "a box of a whole number" end
describe(b of Box of Text): "a box of text" end
describe(b of Box of T): "some other box" end
twice(n): n + n end
main(): Array(Text, describe(Box(5)) describe(Box(twice(4))) describe(Box("a")) describe(Box(1.5)) describe(Box(Box(1)))) end
`, `Array(Text, "a box of a whole number" "a box of a whole number" "a box of text" "some other box" "some other box")`, 10_000);

	expect_program(&workers, `
size(o of Option of I64): 1 end
size(o of Option of Text): 2 end
size(o of Option): 3 end
kind(o of Option of Number): 4 end
kind(o of Option of I64): 5 end
kind(_): 6 end
depth(o of Option of Option of I64): 2 end
depth(o of Option of I64): 1 end
depth(_): 0 end
main(): Array(size(Some(3)) size(Some("x")) size(None) size(Some(1.5)) size(Some(Some(1)))
  kind(Some(2)) kind(Some(2.5)) kind(Some("a")) kind(None)
  depth(Some(Some(3))) depth(Some(3)) depth(Some(Some("a"))) depth(None)) end
`, "Array(I64, 1 2 3 3 3 5 4 6 6 2 1 0 0)", 10_000);

	expect_program(&workers, `
kind(a of Array of I64): 1 end
kind(a of Array of Number): 2 end
kind(a of Array): 3 end
main(): Array(kind(Array(1 2)) kind(Array(1.5)) kind(Array(1 2.5)) kind(Array("a")) kind(Array(I64))) end
`, "Array(I64, 1 2 2 3 1)", 10_000);

	// A list of I64s, made by a method whose result is not known to the
	// translation, and a field checked against an instance.
	expect_program(&workers, `
type Holder: inner of Option of I64 end
total(l of List of I64): sum(l) end
total(l of List of F64): 0 end
total(Empty): 0 end
upTo(0, list): list end
upTo(n, list): upTo(n - 1, Link(n, list)) end
get(Holder(Some(v))): v end
main(): (total(upTo(4, Empty)), total(Link(1.5, Empty)), total(Empty), get(Holder(Some(7)))) end
`, "(10, 0, 0, 7)", 100_000);
	expect_program(&workers, "type Holder: inner of Option of I64 end\nmain(): Holder(Some(\"a\")) end",
		`line 2, column 9: the field inner of Holder must be a value of type Option of I64, and is Some("a")`);
	// `measure`, not `size`: the prelude's size has a method for Map, which the report would list too.
	expect_program(&workers, "measure(o of Option of I64): 1 end\nmain(): measure(Some(True)) end",
		"line 2, column 9: no method of `measure` takes (Some(True) (Option)); its method is measure(Option of I64) (line 1, column 1)");

	expect_translation_error("f(x of I64 of Text): x end", 1, 5, "`I64` takes no parameter");
	expect_translation_error("type Box of I64: v end", 1, 13, "one capital letter");
	expect_translation_error("abstract A\ntype Box of A: v end", 2, 13, "is a type");
	expect_translation_error("type Box of Tt: v end", 1, 13, "one capital letter");
	expect_translation_error("f(x of Option of Qq): x end", 1, 15, "unknown type `Qq`");
}

// Types of several parameters: an instance is a subtype of another of its
// type when each argument is; a type variable stands for Any at its place; a
// parameter that no field of a constructor has is Any in the value's
// instance (`Ok(1)` is a `Result of (I64, E)`); a value made without its
// instance finds it where a method asks.
fn void types_take_several_parameters() @test
{
	Workers workers;
	workers.init(language_test_agents());
	defer workers.free();
	String declarations = `
type Pair of (A, B): first of A second of B end
enum Result of (T, E): Ok(value of T) Error(reason of E) end
`;
	expect_program(&workers, string::tformat(`%s
kind(p of Pair of (I64, Text)): 1 end
kind(p of Pair of (Number, Text)): 2 end
kind(p of Pair of (I64, B)): 3 end
kind(p of Pair of (A, B)): 4 end
describe(r of Result of (I64, E)): 5 end
describe(r of Result of (T, Text)): 6 end
describe(r of Result of (T, E)): 7 end
combine(a of Pair of (I64, B), b of Pair of (A, Text)): 8 end
combine(a of Pair of (A, Text), b of Pair of (I64, B)): 9 end
combine(a, b): 10 end
classify(x):
  match x:
    _ of Pair of (I64, Text): 11
    _ of Pair of (A, Text): 12
    _: 13
  end
end
twice(n): n + n end
main(): Array(kind(Pair(1, "a")) kind(Pair(1.5, "a")) kind(Pair(1, 2)) kind(Pair("x", "y")) kind(Pair(twice(2), "lazy"))
  kind(Pair(Pair(1, "a"), 3)) describe(Ok(1)) describe(Error("bad")) describe(Ok("a")) describe(Error(3))
  combine(Pair(1, 2), Pair("x", "y")) combine(Pair("x", "y"), Pair(1, 2)) combine(1, 2)
  classify(Pair(twice(1), "a")) classify(Pair(True, "a")) classify(Pair(1, 2))) end
`, declarations), "Array(I64, 1 2 3 4 1 4 5 6 7 7 8 9 10 11 12 13)", 10_000);
	expect_program(&workers, string::tformat("%s\nf(p of Pair of (I64, Text)): p end\nmain(): Array(f(Pair(1, \"a\")) Pair(2, \"b\")) end",
		declarations), `Array(Pair of (I64, Text), Pair(1, "a") Pair(2, "b"))`, 10_000);
	expect_translation_error("type Pair of (A, A): x end", 1, 18, "the parameter `A` is written twice");
	expect_translation_error("type Pair of (A, B): x end\nf(p of Pair of I64): p end", 2, 5, "`Pair` takes 2 parameters, not 1");
	expect_translation_error("type Box of T: x end\nf(p of Box of (I64, Text)): p end", 2, 5, "`Box` takes 1 parameter, not 2");
}

// A type variable written twice in a method's head means one type: as whole
// types, the arguments are of one type exactly; inside an instance, the
// instance's argument, which a value made without its instance finds where the
// method asks; a whole type beside it must be of it. A method with a
// variable is more specific than one without, and one for two I64s more
// specific than one for two of any one type.
fn void a_type_variable_written_twice_means_one_type() @test
{
	Workers workers;
	workers.init(language_test_agents());
	defer workers.free();
	expect_program(&workers, `
type Pair of (A, B): first of A second of B end
type Box of T: value of T end
kind(p of Pair of (I64, Text)): 0 end
kind(p of Pair of (Text, Text)): 0 end
kind(b of Box of I64): 0 end
kind(b of Box of Text): 0 end
same(a of T, b of T): 1 end
same(a, b): 2 end
same(a of I64, b of I64): 3 end
first(p of Pair of (T, U), q of Pair of (T, V)): 4 end
first(p, q): 5 end
holds(b of Box of T, x of T): 6 end
holds(b, x): 7 end
twice(n): n + n end
identity(x of T) of T: x end
main(): Array(same(1, 2) same(1, 2.5) same("a", "b") same(Some(1), Some("a")) same(1, Some(1))
  first(Pair(1, "a"), Pair(2, "b")) first(Pair(1, "a"), Pair("x", "y")) first(Pair(1.5, "a"), Pair(1, "b"))
  first(Pair(twice(1), "a"), Pair("x", "y"))
  holds(Box(1), 2) holds(Box(1), "a") holds(Box(1.5), "a") holds(Box(twice(1)), 5) holds(Box(twice(1)), "x")
  identity(8)) end
`, "Array(I64, 3 2 1 1 2 4 5 4 5 6 7 6 6 7 8)", 10_000);
	// A program that declares no type, where an annotation of a parameter is the tree's node 0.
	expect_program(&workers, "same(a of T, b of T): 1 end\nsame(a, b): 2 end\nmain(): (same(1, 2), same(1, \"two\")) end",
		"(1, 2)", 10_000);
}

fn void programs_that_need_what_the_machine_lacks_are_refused() @test
{
	expect_translation_error("f(_): 1 end\nf(x) when x < 0: 2 end", 2, 1, "never runs");
	expect_translation_error("f(x): match x: _: 1\n 0: 2 end end", 2, 2, "never runs");
	expect_translation_error("f(): Array() end", 1, 6, "element type");
	expect_translation_error("g(a): a end\nf(): g(1 2) end", 2, 8, "only by Array");
	expect_translation_error("f(): Array(I64, 1, 2) end", 1, 6, "one list");
}

fn void mistakes_in_programs_are_refused_with_their_position() @test
{
	expect_translation_error("f(): y end", 1, 6, "unknown name `y`");
	expect_translation_error("f(): g(1) end", 1, 6, "unknown function `g`");
	expect_translation_error("g(a): a end\nf(): g(1, 2) end", 2, 6, "take 1");
	expect_translation_error("type P: a b end\nf(): P(1) end", 2, 6, "has 2 fields");
	expect_translation_error("type P: a b end\nf(P(x)): x end", 2, 3, "has 2 fields");
	expect_translation_error("f(Q(x)): x end", 1, 3, "unknown constructor `Q`");
	expect_translation_error("f(x of Qq): x end", 1, 5, "unknown type `Qq`");
	expect_translation_error("type A: x end\ntype B is A", 2, 8, "not abstract");
	expect_translation_error("type B is A\nabstract A", 1, 8, "defined above");
	expect_translation_error("abstract A\nabstract A", 2, 1, "already defined");
	expect_translation_error("enum E: A B end\nenum F: B end", 2, 9, "already defined");
	expect_translation_error("f(x, x): 1 end", 1, 6, "named twice");
	expect_translation_error("f(x): match x: 0 or y: 1 _: 2 end end", 1, 16, "both sides of `or`");
	expect_translation_error("length(x): 1 end", 1, 1, "built in");
	expect_translation_error("g(): 1 end\nf(): g end", 2, 6, "write `g()`");
}

// Regression tests for Phase 2 frontend and prelude fixes:
// - FE-03: multi-parameter instance meet in match
// - FE-04: linear range_test for many `in` arms (no exponential blowup)
// - FE-05: deferred unreachable arm check in fallback methods and or-patterns
// - FE-06: qualified name in match does not capture local variable; qualified Array rejected
// - FE-09: checked_result preserves known parameter type
// - FE-13: effect / type / constructor name collision checks
// - FE-14: check_spreads allows main(x) and rejects spread in handle / gather(spread)
// - FE-16: in_part reset inside match inside call arguments
// - FE-18: lexer rejects identifier immediately after number (123abc)
// - PRE-02: count works on Array, List, and Map
fn void phase2_frontend_and_prelude_fixes() @test
{
	Workers workers;
	workers.init(language_test_agents());
	defer workers.free();
	// FE-03: meet of Pair of (I64, B) and Pair of (Number, Text)
	expect_program(&workers, `
type Pair of (A, B): first of A second of B end
classify(p of Pair of (I64, B)):
  match p:
    _ of Pair of (Number, Text): 1
    _: 2
  end
end
main(): (classify(Pair(1, "a")), classify(Pair(1, 2))) end
`, "(1, 2)", 10_000);
	// FE-04: 25 range arms translate linearly without exponential blowup
	expect_program(&workers, `
bucket(n of I64):
  match n:
    in 0 to 1: 0
    in 2 to 3: 1
    in 4 to 5: 2
    in 6 to 7: 3
    in 8 to 9: 4
    in 10 to 11: 5
    in 12 to 13: 6
    in 14 to 15: 7
    in 16 to 17: 8
    in 18 to 19: 9
    in 20 to 21: 10
    in 22 to 23: 11
    in 24 to 25: 12
    in 26 to 27: 13
    in 28 to 29: 14
    in 30 to 31: 15
    in 32 to 33: 16
    in 34 to 35: 17
    in 36 to 37: 18
    in 38 to 39: 19
    in 40 to 41: 20
    in 42 to 43: 21
    in 44 to 45: 22
    in 46 to 47: 23
    in 48 to 49: 24
    _: -1
  end
end
main(): (bucket(0), bucket(25), bucket(49), bucket(100)) end
`, "(0, 12, 24, -1)", 10_000);
	// FE-05: unreachable match arm caught even in a fallback method
	expect_translation_error("f(x of I64): 1 end\nf(x): match x:\n  _: 1\n  0: 2\nend end", 4, 3, "never runs");
	// FE-06: qualified Array is not treated as built-in Array
	expect_translation_error("main(): nope.Array(1) end", 1, 9, "unknown module");
	expect_translation_error("main(): nope.Array(1 2) end", 1, 20, "only by Array");
	// FE-09: checked_result knows parameter type (no TypeError)
	expect_program(&workers, "id(x of I64) of I64: x end\nmain(): id(7) end", "7", 10_000);
	// FE-13: effect / type / constructor collisions
	expect_translation_error("effect E: op() end\ntype E: x end", 2, 1, "already defined");
	expect_translation_error("effect E: op() end\nenum B: E end", 2, 9, "already the name of an effect");
	// FE-14: main(x) may use spread, while handle / gather(spread(...)) are rejected
	expect_program(&workers, "main(x): spread(x, x + 1) end\nrun(): gather: main(3) end end\nmain(): run() end",
		"Link(3, Link(4, Empty))", 10_000);
	expect_translation_error("effect E: op() end\nmain(): handle spread(1, 2): E.op(): resume(0) end end", 2, 16, "gather");
	expect_translation_error("main(): gather(spread(1, 2)) end", 1, 16, "gather");
	// FE-16: negative literal pattern inside match inside call argument
	expect_program(&workers, `
id(x): x end
main(): id(match -1: -1: 42 _: 0 end) end
`, "42", 10_000);
	// FE-18: identifier directly after number is a lex error
	expect_translation_error("main(): 123abc end", 1, 12, "number");
	// PRE-02: count on Array, List, and Map
	expect_program(&workers, `
main():
  a := count(Array(1 2 3 4), do(x): x > 2 end)
  l := count(Link(1, Link(2, Link(3, Empty))), do(x): x >= 2 end)
  m := count(Map("a" 1, "b" 2, "c" 3), do(k, v): v > 1 end)
  (a, l, m)
end
`, "(2, 2, 2)", 100_000);
}

// Phase 4 language & standard library tests:
// - typed `do` parameters & result types (`of T` with TypeError)
// - dot syntax (`value.field`, `value.f(args)`, chained `order.items.at(i).name`)
// - Range iteration & prelude utilities (`isEmpty`, `size`, `reverse`, `take`, `drop`, `zip`, `flatMap`)
// - types as values (`I64`, `typeOf(v)`, `Type of T` dispatch)
// - `Array(...)` patterns
// - variadic `rest...` parameters
fn void phase4_language_features() @test
{
	Workers workers;
	workers.init(language_test_agents());
	defer workers.free();
	// Step 4.1: typed `do` parameters and result type
	expect_program(&workers, `
main():
  add := do(a of I64, b of I64) of I64: a + b end
  add(20, 22)
end
`, "42", 10_000);
	expect_program(&workers, "main():\n  f := do(x of I64): x + 1 end\n  f(\"nope\")\nend",
		`line 2, column 11: the parameter x must be a value of type I64, and is "nope"`, 10_000);
	expect_program(&workers, "main():\n  f := do(x) of I64: x end\n  f(\"nope\")\nend",
		`line 2, column 8: the result of the function must be a value of type I64, and is "nope"`, 10_000);
	// Step 4.2: dot syntax (fields, polymorphic fields, receiver-first calls, chains, missing field report)
	expect_program(&workers, `
type Item: name price end
type Order: items end
type Point: x y end
type Vec3: x y z end
getX(v): v.x end
scale(p of Point, k): Point(p.x * k, p.y * k) end
main():
  order := Order(Array(Item("book", 12) Item("pen", 3)))
  p := Point(2, 5)
  v := Vec3(9, 8, 7)
  xs := Array(1 2 3)
  (order.items.at(1).name, order.items.length(), getX(p), getX(v), p.scale(3).y, xs.with(0, 10).sum(), (-7).abs())
end
`, `("pen", 2, 2, 9, 15, 15, 7)`, 100_000);
	expect_program(&workers, "type Point: x y end\ngetX(v): v.x end\nmain(): getX(5) end",
		"line 2, column 10: 5 (I64) has no field `x`", 10_000);
	// Step 4.3: Range and prelude utilities
	expect_program(&workers, `
main():
  r := 1 to 5
  (r.low, r.high, sum(r), count(1 to 10, do(n): n mod 2 = 0 end), any(1 to 5, do(n): n = 4 end),
    all(1 to 5, do(n): n > 0 end), toList(1 to 3),
    isEmpty(Empty), isEmpty(Array(I64)), size(Link(1, Link(2, Empty))), size(Array(1 2 3)),
    reverse(toList(1 to 3)), take(toList(1 to 5), 2), drop(toList(1 to 5), 3),
    zip(toList(1 to 2), toList(10 to 12)),
    flatMap(toList(1 to 2), do(x): Link(x, Link(x * 10, Empty)) end))
end
`, `(1, 5, 15, 5, True, True, Link(1, Link(2, Link(3, Empty))), True, True, 2, 3, Link(3, Link(2, Link(1, Empty))), Link(1, Link(2, Empty)), Link(4, Link(5, Empty)), Link((1, 10), Link((2, 11), Empty)), Link(1, Link(10, Link(2, Link(20, Empty)))))`,
		200_000);
	// Step 4.4a: Types as values & typeOf
	expect_program(&workers, `
type Point: x y end
zeroOf(t of Type of I64): 0 end
zeroOf(t of Type of F64): 0.0 end
zeroOf(t of Type of Text): "" end
zeroOf(t of Type of Point): Point(0, 0) end
main():
  (I64, typeOf(42), typeOf(42) = I64, typeOf(42) = Text,
    zeroOf(I64), zeroOf(typeOf(3.5)), zeroOf(typeOf("hi")), zeroOf(typeOf(Point(1, 2))))
end
`, `(I64, I64, True, False, 0, 0.0, "", Point(0, 0))`, 100_000);
	// Step 4.4b: Array(...) patterns
	expect_program(&workers, `
describe(Array()): "empty" end
describe(Array(x)): text("one:", x) end
describe(Array(a, b)): text("two:", a + b) end
describe(_): "many" end
main():
  (describe(Array(I64)), describe(Array(7)), describe(Array(3 4)), describe(Array(1 2 3)),
    Array(Some(5) 9) matches Array(Some(v), y) and v + y = 14)
end
`, `("empty", "one:7", "two:7", "many", True)`, 100_000);
	// Step 4.4c: Variadic rest... parameters (with fixed-arity priority)
	expect_program(&workers, `
total(first, rest...): first + sum(rest) end
countArgs(xs...): length(xs) end
pick(x): 100 end
pick(x, rest...): x + length(rest) end
main(): (total(10), total(10, 1, 2, 3), countArgs(), countArgs(5, 6), pick(1), pick(1, 2, 3)) end
`, `(10, 16, 0, 2, 100, 3)`, 100_000);
}

// Reduces main() of `source` on one thread in a net of its own; gives the
// reduction, the value read back (or empty) and the cells the net used.
fn Reduction reduce_main_alone(String source, ulong max_interactions, String* value, uint* cells_used) @private
{
	Program program;
	defer program.free();
	if (catch program.translate(tmem, source)) unreachable("%s", program.error.describe(tmem));
	Net net;
	net.init(TEST_RESERVED_CELLS);
	defer net.free();
	net.definitions = &program.definitions;
	encode(&net, program.call_without_arguments(tmem, "main"));
	Reduction reduction = normalize(&net, max_interactions, TEST_MAX_CELLS);
	*value = reduction.outcome == NORMAL_FORM ? readback(tmem, &net).to_string(tmem) : "";
	*cells_used = net.used;
	return reduction;
}

// The rules main() of `program`, written with `%d` for the number of turns,
// takes at 1,000 and at 100,000 turns; checks its value there, `values`, and
// that the net keeps one size.
fn ulong[2] rules_at_two_sizes(String program, String[2] values) @private
{
	long[2] counts = { 1000, 100_000 };
	ulong[2] rules;
	uint[2] cells;
	foreach (index, count : counts)
	{
		@pool()
		{
			String source = string::tformat(program, count);
			String value;
			Reduction reduction = reduce_main_alone(source, 1000 * (ulong)count, &value, &cells[index]);
			assert(reduction.outcome == NORMAL_FORM && value == values[index], "%s\nstopped: %s, value %s", source, reduction.outcome, value);
			rules[index] = reduction.total();
		};
	}
	assert(cells[0] == cells[1], "the net grew from %d to %d cells\n%s", cells[0], cells[1], program);
	return rules;
}

// The rules a turn of a loop measured by `rules_at_two_sizes` takes, the same for every turn.
fn ulong rules_per_turn(ulong[2] rules, String what) @private
{
	ulong turns = 100_000 - 1000;
	ulong per_turn = (rules[1] - rules[0]) / turns;
	assert(per_turn * turns == rules[1] - rules[0], "%s: the rules per turn are not constant: %d at 1,000 turns, %d at 100,000",
		what, rules[0], rules[1]);
	return per_turn;
}

// Making a value reduces none of its fields, in any program: a value whose
// parameter field's type the translation does not know is made of the type
// itself, and only a call of a function with a method for an instance (or a
// type test for one) reduces that field, through `instance of Option`. So a
// field that never ends is left alone whether the program names `Option of
// I64` or not, and making `Some(id(n))` takes the same rules in both
// programs. A call of `size`, which has a method for `Option of I64`, costs
// the same rules per call at 1,000 and at 100,000 calls, in a net of
// constant size: for a new value made each turn, for one value made before
// the loop and passed to every call, and for a value whose instance the
// translation knows; each is measured against the same loop where `size` has
// no method for an instance.
fn void making_a_value_reduces_no_field_whatever_instances_the_program_names() @test
{
	String never = "loop(x): loop(x) end\nignore(o of Option): 0 end\n";
	String naming = "size(o of Option of I64): 1 end\n";
	foreach (named : (String[2]){ "", naming })
	{
		@pool()
		{
			String value;
			uint used;
			Reduction reduction = reduce_main_alone(string::tformat("%s%smain(): ignore(Some(loop(1))) end", never, named), 1_000_000,
				&value, &used);
			assert(reduction.outcome == NORMAL_FORM && value == "0", "with `%s` the field is reduced (%s)", named, reduction.outcome);
		};
	}
	@pool()
	{
		String value;
		uint used;
		Reduction asked = reduce_main_alone(string::tformat("%s%smain(): size(Some(loop(1))) end", never, naming), 1_000_000,
			&value, &used);
		assert(asked.outcome == INTERACTION_LIMIT, "a method for `Option of I64` finds the instance of its argument");
	};

	String turn = "id(x): x end\nturn(0, o): valueOr(o, 0) end\nturn(n, o): turn(n - 1, Some(id(n))) end\n%smain(): turn(%%d, None) end";
	ulong[2] without = rules_at_two_sizes(string::tformat(turn, ""), { "1", "1" });
	ulong[2] with = rules_at_two_sizes(string::tformat(turn, naming), { "1", "1" });
	assert(without[0] == with[0] && without[1] == with[1], "naming `Option of I64` changes the rules of making values: %d and %d "
		"without, %d and %d with", without[0], without[1], with[0], with[1]);
	io::printfn("making Some(id(n)): %d rules a turn, with and without `Option of I64` named", rules_per_turn(without, "making"));

	String plain = "size(o of Option): 1 end\n";
	String asking = "size(o of Option of I64): 1 end\nsize(o of Option): 0 end\n";
	String[3] loops = {
		"id(x): x end\n%stally(0, total): total end\ntally(n, total): tally(n - 1, total + size(Some(id(n)))) end\nmain(): tally(%%d, 0) end",
		"id(x): x end\n%stally(0, total, o): total end\ntally(n, total, o): tally(n - 1, total + size(o), o) end\nmain(): tally(%%d, 0, Some(id(7))) end",
		"%stally(0, total, o): total end\ntally(n, total, o): tally(n - 1, total + size(o), o) end\nmain(): tally(%%d, 0, Some(7)) end" };
	String[3] names = { "a new Some(id(n)) each call", "one Some(id(7)) in every call", "one Some(7) in every call" };
	foreach (index, loop : loops)
	{
		ulong base = rules_per_turn(rules_at_two_sizes(string::tformat(loop, plain), { "1000", "100000" }), names[index]);
		ulong asked = rules_per_turn(rules_at_two_sizes(string::tformat(loop, asking), { "1000", "100000" }), names[index]);
		io::printfn("size(...) with %s: %d rules a turn without a method for `Option of I64`, %d with one (%d more)", names[index],
			base, asked, (long)asked - (long)base);
	}
}

// A value made without its instance, `Some(id(1))`, is of the type itself
// until a method or a type test for an instance asks: a type test in a match
// finds it, an array's element type does not, and a run report shows the type
// the argument has.
fn void a_value_made_without_its_instance_is_of_the_type_until_something_asks() @test
{
	Workers workers;
	workers.init(language_test_agents());
	defer workers.free();
	String instances = "id(x): x end\nsize(o of Option of I64): 1 end\n";
	expect_program(&workers, string::tformat("%sf(o): match o: x of Option of I64: 1  _: 2 end end\n"
		"main(): Array(f(Some(id(1))) f(Some(id(\"a\"))) f(Some(3)) f(None)) end", instances), "Array(I64, 1 2 1 2)", 10_000);
	expect_program(&workers, string::tformat("%skind(a of Array of Option of I64): 1 end\nkind(a): 2 end\n"
		"main(): (kind(Array(Some(1))), kind(Array(Some(id(1))))) end", instances), "(1, 2)", 10_000);
	expect_program(&workers, string::tformat("%smain(): (Array(Some(1)), Array(Some(id(1)))) end", instances),
		"(Array(Option of I64, Some(1)), Array(Option, Some(1)))", 10_000);
	expect_program(&workers, string::tformat("%skeep(o of Option of Text): o end\nmain(): keep(Some(id(1))) end", instances),
		"line 4, column 9: no method of `keep` takes (Some(1) (Option of I64)); its method is keep(Option of Text) (line 3, column 1)");
	expect_program(&workers, string::tformat("%sonly(t of Text): t end\nmain(): only(Some(id(1))) end", instances),
		"line 4, column 9: no method of `only` takes (Some(1) (Option)); its method is only(Text) (line 3, column 1)");
}

// A literal in a constructor pattern of a method head: the pattern counts as
// its type, Option, not as an instance; the literal is tested as an arm. A
// method for `Option of I64` is more specific, so Some(0) goes to it; the
// method of the pattern takes only the Options no instance method takes.
fn void a_literal_inside_a_constructor_pattern_counts_as_the_type_not_the_instance() @test
{
	Workers workers;
	workers.init(language_test_agents());
	defer workers.free();
	expect_program(&workers, "f(Some(0)): 1 end\nf(_): 3 end\nmain(): Array(f(Some(0)) f(Some(5)) f(None)) end",
		"Array(I64, 1 3 3)", 10_000);
	expect_program(&workers,
		"f(Some(0)): 1 end\nf(o of Option of I64): 2 end\nf(_): 3 end\nmain(): Array(f(Some(0)) f(Some(5)) f(Some(1.5)) f(None)) end",
		"Array(I64, 2 2 3 3)", 10_000);
}

// A program's method for `Option of I64` extends the prelude's valueOr, whose
// methods are for Option: it is more specific, so it is accepted and taken for
// options of I64; other options and None go to the prelude's methods.
fn void a_method_for_an_instance_extends_a_prelude_function_for_the_type() @test
{
	Workers workers;
	workers.init(language_test_agents());
	defer workers.free();
	expect_program(&workers,
		"valueOr(o of Option of I64, otherwise): 42 end\nmain(): (valueOr(Some(1), 0), valueOr(Some(\"a\"), \"b\"), valueOr(None, 7)) end",
		"(42, \"a\", 7)", 100_000);
}

// In code that may only fail (the strict form), a failure in the parameter
// field of a value ends the run with its report where the field is reduced:
// where a method for an instance asks for it (`size`), and in the normal
// form of the result; a field that does not fail gives the value.
fn void a_failure_in_a_parameter_field_ends_the_run_in_the_strict_form() @test
{
	Workers workers;
	workers.init(language_test_agents());
	defer workers.free();
	String source = "f(0): 1 end\nsize(o of Option of I64): 1 end\nsize(o of Option): 2 end\nmain(): %s end";
	expect_program(&workers, string::tformat(source, "size(Some(f(3)))"), "line 1, column 1: no arm of f(I64) takes (3)", 10_000);
	expect_program(&workers, string::tformat(source, "(Some(f(3)), 5)"), "line 1, column 1: no arm of f(I64) takes (3)", 10_000);
	expect_program(&workers, string::tformat(source, "(size(Some(f(0))), size(Some(\"a\")))"), "(1, 2)", 10_000);
}
