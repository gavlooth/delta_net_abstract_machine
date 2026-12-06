module mito;
import std::io;
import std::collections::list;

// Effects as values, written by hand in the test notation before the
// translation makes them. A computation that may perform gives a value of the
// type Computation: Done(value), or Performed(request, continuation), where the
// request is a constructor of the effect's type. A continuation is a
// constructor too, of a type of its own that holds the values it needs, and the
// generic function `continue(continuation, value)` has one method per
// continuation type. A deep handler is a generic function over a Computation.
//
// Continuations as abstractions do not work: in `λx.count(n - 1)` the body does
// not need x, so the machine reduces it before the handler applies the
// abstraction, the rest of the loop unfolds inside it, and every turn copies
// what has unfolded (100 turns took 22,733 rules and 21,616 cells, 200 turns
// 85,433 rules and 83,116 cells). A constructor is not reduced into until a
// method takes it.
//
// Measured on one thread with constructors: a turn of (a) takes 39 rules, of
// which 2 more method selections than a turn without effects, which takes 9;
// the net has 122 cells in use after 1,000 turns and after 100,000. (b) takes
// 186 rules, (c) 23, its continuation untouched.
//
// Types after the built-in ones; the terms write the type at BUILT_IN_TYPE_COUNT
// + k as `Tk`, which `with_types` replaces by its index:
//   T0 Computation: Done(value) tag 0, Performed(request, continuation) tag 1
//   T1 Tick: tick(n)            T2 Choice: choose()         T3 Fail: fail(code)
//   T4 Pair: Pair(left, right)
//   T5 AfterTick(n): count(n - 1)
//   T6 AfterFirstChoice(): y := choose(), then 10 x + y
//   T7 AfterSecondChoice(x): 10 x + y
//   T8 AfterFail(): a long loop, plus the value
// Generic functions by index:
//   0 count(I64): performs tick(n) n times, then gives 0
//   1 handle_ticks(Computation): resumes every tick with its number; gives the result
//   2 continue(continuation, Any): the rest of the computation, given the value
//   3 choices(Any): x := choose(), y := choose(), then 10 x + y
//   4 handle_choices(Computation): resumes every choose twice, with 1 and with 2, and pairs the results
//   5 failing(I64): fail(code), then a long loop plus the value
//   6 handle_failures(Computation): gives 100 times the code of a fail, and drops its continuation
//   7 loop(I64): the loop of count without effects
const TypeIndex COMPUTATION_TYPE = BUILT_IN_TYPE_COUNT;

// `text` with every `Tk` replaced by the index BUILT_IN_TYPE_COUNT + k.
fn String with_types(String text) @private
{
	DString out;
	out.init(tmem);
	for (usz at = 0; at < text.len; at++)
	{
		if (text[at] != 'T' || at + 1 >= text.len || !text[at + 1].is_digit())
		{
			out.append_char(text[at]);
			continue;
		}
		uint offset;
		while (at + 1 < text.len && text[at + 1].is_digit()) offset = offset * 10 + (text[++at] - '0');
		out.appendf("%d", BUILT_IN_TYPE_COUNT + offset);
	}
	return out.str_view();
}

struct KnownMethod @private
{
	uint function;
	TypeIndex[2] types;
	String body;
}

fn void add_hand_written_effects(Allocator allocator, Definitions* definitions, List{Term*}* bodies) @private
{
	TypeIndex[] added = {
		definitions.add_type("Computation", 2),
		definitions.add_type("Tick", 1),
		definitions.add_type("Choice", 1),
		definitions.add_type("Fail", 1),
		definitions.add_type("Pair", 1),
		definitions.add_type("AfterTick", 1),
		definitions.add_type("AfterFirstChoice", 1),
		definitions.add_type("AfterSecondChoice", 1),
		definitions.add_type("AfterFail", 1),
	};
	foreach (index, type : added) assert(type == COMPUTATION_TYPE + index, "The effect test types are not at their indexes");
	String[*] names = { "count", "handle_ticks", "continue", "choices", "handle_choices", "failing", "handle_failures", "loop" };
	uint[*] arities = { 1, 1, 2, 1, 1, 1, 1, 1 };
	foreach (index, name : names)
	{
		assert(definitions.add_function(name, arities[index]) == index, "The effect test functions are not at their indexes");
	}
	KnownMethod[*] methods = {
		{ 0, { I64_TYPE, 0 }, `λn.[(= n 0) {T0:1 {T1:0 n} {T5:0 n}} {T0:0 0}]` },
		{ 1, { COMPUTATION_TYPE, 0 }, `λm.[m (λv.v) (λr.λk.[r (λn.<1 <2 k n>>)])]` },
		{ 2, { COMPUTATION_TYPE + 5, ANY_TYPE }, `λk.λx.[k (λn.<0 (- n 1)>)]` },
		{ 2, { COMPUTATION_TYPE + 6, ANY_TYPE }, `λk.λx.{T0:1 {T2:0} {T7:0 x}}` },
		{ 2, { COMPUTATION_TYPE + 7, ANY_TYPE }, `λk.λy.[k (λx.{T0:0 (+ (* x 10) y)})]` },
		{ 2, { COMPUTATION_TYPE + 8, ANY_TYPE }, `λk.λx.{T0:0 (+ <7 1000000> x)}` },
		{ 3, { ANY_TYPE, 0 }, `λu.{T0:1 {T2:0} {T6:0}}` },
		{ 4, { COMPUTATION_TYPE, 0 }, `λm.[m (λv.v) (λr.λk.{T4:0 <4 <2 k 1>> <4 <2 k 2>>})]` },
		{ 5, { I64_TYPE, 0 }, `λc.{T0:1 {T3:0 c} {T8:0}}` },
		{ 6, { COMPUTATION_TYPE, 0 }, `λm.[m (λv.v) (λr.λk.[r (λc.(* c 100))])]` },
		{ 7, { I64_TYPE, 0 }, `λn.[(= n 0) <7 (- n 1)> 0]` },
	};
	foreach (method : methods)
	{
		Term* body = parse_term(allocator, with_types(method.body));
		definitions.add_method(method.function, method.types[:arities[method.function]], body);
		bodies.push(body);
	}
}

// The term on one thread, and on `workers`; both must give `expected`, and the
// substitution reducer too when `reference_steps` is not 0. Returns the rules
// applied on one thread.
fn ulong expect_hand_written(Workers* workers, Definitions* definitions, Term*[] bodies, String source, String expected,
	ulong reference_steps) @private
{
	ulong rules;
	@pool()
	{
		Term* term = parse_term(tmem, source);
		Reduction reduction;
		Term* alone = reduce_together(tmem, term, &reduction, 100_000_000, null, definitions);
		assert(alone != null, "%s stopped on one thread: %s", source, reduction.outcome);
		assert(alone.to_string(tmem) == expected, "%s gave %s, expected %s", source, alone.to_string(tmem), expected);
		rules = reduction.total();
		Term* together = reduce_together(tmem, term, &reduction, 100_000_000, workers, definitions);
		assert(together != null && together.equals(alone), "%s gave %s on %d agents", source,
			together ? together.to_string(tmem) : "nothing", workers.agents.len);
		if (reference_steps == 0) return rules;
		ReferenceReduction reference = reduce_by_substitution(tmem, term, reference_steps, 5_000_000, definitions, bodies);
		assert(reference.normal_form != null && reference.normal_form.equals(alone), "%s gave %s by substitution", source,
			reference.normal_form ? reference.normal_form.to_string(tmem) : "nothing");
	};
	return rules;
}

// The cells in use after reducing `source` on one thread.
fn uint cells_after(Definitions* definitions, String source, ulong max_interactions) @private
{
	uint used;
	@pool()
	{
		Net net;
		net.init(TEST_RESERVED_CELLS);
		defer net.free();
		net.definitions = definitions;
		encode(&net, parse_term(tmem, source));
		Reduction reduction = normalize(&net, max_interactions, TEST_MAX_CELLS);
		assert(reduction.outcome == NORMAL_FORM, "%s stopped: %s", source, reduction.outcome);
		used = net.used;
	};
	return used;
}

fn void effects_written_by_hand_run_on_the_machine() @test
{
	Definitions definitions;
	definitions.init();
	defer definitions.free();
	Workers workers;
	workers.init(min(test_agents(), 4u));
	defer workers.free();
	@pool()
	{
		List{Term*} bodies;
		bodies.init(tmem);
		add_hand_written_effects(tmem, &definitions, &bodies);
		Term*[] known = bodies.array_view();

		// (a) A handler that resumes once, around a loop that performs each turn:
		// a net of constant size, and a few times the rules of a turn without effects.
		expect_hand_written(&workers, &definitions, known, "<1 <0 100>>", "0", 100_000);
		ulong with_effects = expect_hand_written(&workers, &definitions, known, "<1 <0 100000>>", "0", 0);
		ulong without = expect_hand_written(&workers, &definitions, known, "<7 100000>", "0", 0);
		uint small = cells_after(&definitions, "<1 <0 1000>>", 1_000_000);
		uint large = cells_after(&definitions, "<1 <0 100000>>", 100_000_000);
		assert(small == large, "the net grew from %d to %d cells", small, large);
		assert(with_effects <= 10 * without, "a turn with a perform takes %d rules, one without %d",
			with_effects / 100_000, without / 100_000);

		// (b) A handler that resumes twice: both choices, both times.
		expect_hand_written(&workers, &definitions, known, "<4 <3 0>>", with_types("{T4:0 {T4:0 11 12} {T4:0 21 22}}"), 10_000);

		// (c) A failure that is not resumed: its continuation, a long loop, is dropped unreduced.
		ulong dropped = expect_hand_written(&workers, &definitions, known, "<6 <5 7>>", "700", 10_000);
		assert(dropped < 100, "the dropped continuation took %d rules", dropped);
	};
}

fn void effects_and_handlers_run_on_the_machine() @test
{
	Workers workers;
	workers.init(language_test_agents());
	defer workers.free();
	// Found by the random programs: the element type of an Array in code that performs is not an operand.
	expect_program(&workers, "effect Ask: get() end\nmain(): handle at(Array(I64, (Ask.get()) 2), 0):\n Ask.get(): resume(7)\n end end",
		"7", 10_000);
	// A handler that does not resume drops the rest; one that resumes twice runs it twice.
	expect_program(&workers, `
effect Abort: abort(code) end
main():
  handle Abort.abort(7) + 1:
    Abort.abort(code): code * 6
    return(value): value
  end
end
`, "42", 100_000);
	expect_program(&workers, `
effect Choice:
  multi choose()
end
main():
  handle Choice.choose() * 10 + Choice.choose():
    Choice.choose(): (resume(1), resume(2))
  end
end
`, "((11, 12), (21, 22))", 100_000);
	// A handler with a state; resume keeps the state.
	expect_program(&workers, `
effect State:
  get()
  put(value)
end
update():
  ignored := State.put(5)
  State.get() + 1
end
main():
  handle update() with state := 1:
    State.get(): resume(state)
    State.put(value): resumeWithState(0, value)
    return(value): (value, state)
  end
end
`, "(6, 5)", 100_000);
	// The operations of the arguments of a call, the elements of an array and
	// the parts of a tuple reach the handler in source order, though the
	// machine reduces them side by side; when the first does not come back,
	// the operations of the second are not performed.
	String logging = `
effect Log: log(x) end
effect Abort: abort() end
work(name):
  a := Log.log(text(name, "1"))
  b := Log.log(text(name, "2"))
  name
end
stop(): Abort.abort() end
pair(x, y): text(x, y) end
`;
	expect_program(&workers, string::tformat(`%s
main():
  handle (pair(work("a"), work("b")), Array(work("c") work("d")), (work("e"), work("f"))) with log := "":
    Log.log(x): resumeWithState(0, text(log, x, " "))
    return(value): (value, log)
  end
end
`, logging), `(("ab", Array(Text, "c" "d"), ("e", "f")), "a1 a2 b1 b2 c1 c2 d1 d2 e1 e2 f1 f2 ")`, 1_000_000);
	expect_program(&workers, string::tformat(`%s
main():
  handle pair(work("a"), pair(stop(), work("b"))) with log := "":
    Log.log(x): resumeWithState(0, text(log, x, " "))
    Abort.abort(): ("stopped", log)
    return(value): (value, log)
  end
end
`, logging), `("stopped", "a1 a2 ")`, 1_000_000);
	// Nested handlers: the innermost with an arm takes the operation; others pass it on.
	expect_program(&workers, `
effect Ask: ask() end
effect Log: log(n) end
inner():
  x := Ask.ask()
  y := Log.log(x)
  x + y
end
main():
  handle handle inner():
      Ask.ask(): resume(20)
    end:
    Log.log(n): resume(n + 1)
  end
end
`, "41", 100_000);
	expect_program(&workers, `
effect Ask: ask() end
main():
  handle (handle Ask.ask(): Ask.ask(): resume(1) end) + Ask.ask():
    Ask.ask(): resume(100)
  end
end
`, "101", 100_000);
	// Function values that perform.
	expect_program(&workers, `
effect Ask: ask() end
apply(f, x): f(x) end
main():
  handle apply(do(n): n + Ask.ask() end, 1) + apply(do(n): n * 2 end, 5):
    Ask.ask(): resume(10)
  end
end
`, "21", 100_000);
	// Performing in `and`, in match arms, in a tuple taken apart and in a chain.
	expect_program(&workers, `
effect Ask: ask() end
add(a, b): a + b end
both(x): x > 0 and Ask.ask() > 0 end
pick(x):
  match x:
    0: Ask.ask()
    _: x
  end
end
pair():
  (a, b) := (Ask.ask(), 2)
  a + b
end
chained():
  chain 3:
    add(Ask.ask())
  end
end
main():
  handle (both(1), both(0), pick(0), pick(7), pair(), chained()):
    Ask.ask(): resume(5)
  end
end
`, "(True, False, 5, 7, 7, 8)", 100_000);
	// An operation no handler takes, NoMatch and TypeError, unhandled and handled.
	expect_program(&workers, "effect Reader: read() end\nmain(): Reader.read() + 1 end",
		"line 2, column 9: Reader.read() was performed, and no handler takes it", 10_000);
	expect_program(&workers, "f(0): 1 end\nmain(): f(3) end", "line 1, column 1: no arm of f(I64) takes (3)", 10_000);
	expect_program(&workers, "enum E: A B end\nf(A): 1 end\nmain(): f(B) end",
		"line 2, column 1: no arm of f(E) takes (B)", 10_000);
	expect_program(&workers, "g(x): match x: < 3: 1 end end\nmain(): g(5) end",
		"line 1, column 7: no arm of this match takes (5)", 10_000);
	expect_program(&workers, `
f(0): 1 end
main():
  handle f(0) + f(3):
    NoMatch.noMatch(arguments): resume(length(arguments) * 10)
  end
end
`, "11", 10_000);
	expect_program(&workers, "f(x) of I64: x end\nmain(): f(True) end",
		"line 1, column 1: the result of f must be a value of type I64, and is True", 10_000);
	expect_program(&workers, "type P: x of I64 end\nmain(): P(True) end",
		"line 2, column 9: the field x of P must be a value of type I64, and is True", 10_000);
	expect_program(&workers, `
type P: x of I64 end
checked(x) of I64: x end
main():
  handle (P(True), checked(False), P(3), checked(4)):
    TypeError.typeError(value): resume(0)
  end
end
`, "(P(0), 0, P(3), 4)", 10_000);

	expect_translation_error("f(): resume(1) end", 1, 6, "operation's arm");
	expect_translation_error("effect E: e() end\nf(): handle 1: E.e(): 1\n return(v): resume(v) end end", 3, 13, "not in the return arm");
	expect_translation_error("f(): Nope.x() end", 1, 6, "unknown effect `Nope`");
	expect_translation_error("effect E: e(a) end\nf(): E.e() end", 2, 6, "takes 1 argument");
	expect_translation_error("effect E: e() end\nf(): E.x() end", 2, 6, "has no operation `x`");
	expect_translation_error("effect E: e() end\nf(x) when E.e(): 1 end\nf(_): 2 end", 2, 11, "a guard cannot perform");
	expect_translation_error("effect E: e() end\ntype V: a end\n(a of V) + (b of V): E.e() end", 3, 1, "methods of operators are pure");
	expect_translation_error("effect E: e() end\neffect E: f() end", 2, 1, "already defined");
}

fn String counting_source(long count) @private
{
	return string::tformat(`
effect Tick: tick(n) end
count(0): 0 end
count(n):
  x := Tick.tick(n)
  count(n - 1)
end
main():
  handle count(%d) with total := 0:
    Tick.tick(n): resumeWithState(0, total + n)
    return(v): total
  end
end`, count);
}

// On one thread the cells in use stay the same; on several agents the live
// nodes do, while the cells freed by one agent and not yet taken by another
// make the array of cells grow.
fn void a_handler_around_a_loop_that_performs_runs_in_a_net_of_constant_size() @test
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
			Program program;
			defer program.free();
			if (catch program.translate(tmem, counting_source(count))) unreachable("%s", program.error.describe(tmem));
			Net net;
			net.init(TEST_RESERVED_CELLS);
			defer net.free();
			net.definitions = &program.definitions;
			encode(&net, program.call_without_arguments(tmem, "main"));
			Reduction reduction = normalize(&net, 100 * (ulong)count, TEST_MAX_CELLS);
			assert(reduction.outcome == NORMAL_FORM, "count(%d) stopped: %s", count, reduction.outcome);
			assert(value_text(&program, readback(tmem, &net)) == string::tformat("%d", count * (count + 1) / 2));
			cells_used[index] = net.used;
		};
	}
	assert(cells_used[0] == cells_used[1], "the net grew from %d to %d cells", cells_used[0], cells_used[1]);
	expect_program(&workers, counting_source(1000), "500500");
	@pool()
	{
		Program program;
		defer program.free();
		if (catch program.translate(tmem, counting_source(100_000))) unreachable("%s", program.error.describe(tmem));
		uint[2] live;
		ulong[2] limits = { 100_000, 400_000 };
		foreach (index, limit : limits)
		{
			Net net;
			net.init(TEST_RESERVED_CELLS);
			defer net.free();
			net.definitions = &program.definitions;
			encode(&net, program.call_without_arguments(tmem, "main"));
			workers.max_seconds = TEST_MAX_SECONDS;
			Reduction reduction = normalize_together(&net, &workers, limit, TEST_MAX_CELLS, null);
			assert(reduction.outcome == INTERACTION_LIMIT, "the loop stopped: %s", reduction.outcome);
			live[index] = net.live_node_count();
		}
		assert(live[0] < 100 && live[1] < 100, "%d and %d nodes are live on %d agents", live[0], live[1], workers.agents.len);
	};
}

// The rules of main() of `source` on one thread, whose value must be `expected`.
fn ulong rules_of_main(String source, String expected) @private
{
	ulong rules;
	@pool()
	{
		Program program;
		defer program.free();
		if (catch program.translate(tmem, source)) unreachable("%s", program.error.describe(tmem));
		Reduction reduction;
		Term* result = reduce_together(tmem, program.call_without_arguments(tmem, "main"), &reduction,
			LANGUAGE_TEST_MAX_INTERACTIONS, null, &program.definitions);
		assert(result != null, "%s\nstopped: %s", source, reduction.outcome);
		assert(value_text(&program, result) == expected, "%s\ngave %s, expected %s", source, value_text(&program, result), expected);
		rules = reduction.total();
	};
	return rules;
}

// An operation performed under calls that wait for their result costs as
// many rules at any depth: each waiting call wraps the operation's
// continuation once, and `continue first` turns those wrappings to the right
// as it reaches them, so that a later operation does not pass them again
// (effects.c3). Without the turn, a turn of the first loop took 16 rules more
// for every call that waits. The loops perform under a handler with a state,
// beside a second computation, and under a handler that resumes twice; they
// give the same values on 2 and more agents and by substitution.
fn void an_operation_under_waiting_calls_costs_as_much_at_any_depth() @test
{
	Workers two;
	two.init(2);
	defer two.free();
	Workers many;
	many.init(language_test_agents());
	defer many.free();
	String[*] loops = {
		"effect Counter: put(value) end\ncount(0): 0 end\ncount(n):\n  x := Counter.put(n)\n  1 + count(n - 1)\nend\n"
		"main():\n  handle count(%d) with state := 0:\n    Counter.put(value): resumeWithState(value, value)\n  end\nend",
		"effect Counter: put(value) end\nnothing(): Counter.put(0) end\nadd(a, b): a + b end\ncount(0): 0 end\n"
		"count(n):\n  x := Counter.put(n)\n  add(count(n - 1), nothing()) + 1\nend\n"
		"main():\n  handle count(%d) with state := 0:\n    Counter.put(value): resumeWithState(value, value)\n  end\nend",
		"effect Choice: multi choose() end\neffect Abort: abort() end\npick(0, b): b end\npick(a, b): a end\n"
		"count(0): 0 end\ncount(n):\n  x := Choice.choose()\n  match x:\n    True: 1 + count(n - 1)\n    _: Abort.abort()\n  end\nend\n"
		"main():\n  handle count(%d):\n    Choice.choose(): pick(resume(False), resume(True))\n    Abort.abort(): 0\n  end\nend",
	};
	foreach (loop : loops)
	{
		long[3] counts = { 250, 500, 1000 };
		ulong[3] rules;
		foreach (index, count : counts) rules[index] = rules_of_main(string::tformat(loop, count), string::tformat("%d", count));
		ulong first = (rules[1] - rules[0]) / 250;
		ulong second = (rules[2] - rules[1]) / 500;
		assert(first == second, "%s\na turn takes %d rules from 250 to 500 calls deep and %d from 500 to 1,000", loop, first, second);
		expect_program(&two, string::tformat(loop, 20), "20", 1_000_000);
		expect_program(&many, string::tformat(loop, 300), "300");
	}
}

fn void code_that_performs_nothing_keeps_its_translation() @test
{
	@pool()
	{
		Program program;
		defer program.free();
		String source = `
double(n of I64): n * 2 end
effect E: e() end
main(): handle E.e(): E.e(): resume(double(4)) end end
`;
		if (catch program.translate(tmem, source, false)) unreachable("%s", program.error.describe(tmem));
		String printed = program.method_bodies[0].to_string(tmem);
		assert(printed == "λa.(* a 2)", "double is %s", printed);
	};
}

// A computation that decides the outcome first is not kept waiting for one
// written after it that never ends: its handler's result, or the report of a
// failure no handler takes, comes back, in a call, an array, a tuple and an
// operator. A first computation whose handler resumes and a long second one
// give the value they gave before.
fn void what_is_written_after_an_abort_is_not_waited_for() @test
{
	Workers workers;
	workers.init(language_test_agents());
	defer workers.free();
	String aborting = `
effect Abort: abort() end
effect Ask: ask() end
forever(0): Ask.ask() end
forever(n): forever(n + 1) end
stop(): Abort.abort() end
h(a, b): a + b end
main():
  handle %s:
    Abort.abort(): 42
    Ask.ask(): resume(1)
  end
end
`;
	String[] written = { "h(stop(), forever(1))", "Array(stop() forever(1))", "(stop(), forever(1))", "stop() + forever(1)" };
	foreach (expression : written) expect_program(&workers, string::tformat(aborting, expression), "42", 100_000);
	String failing = "f(0): 1 end\nloop(0): f(3) end\nloop(n) when n > 0: loop(n + 1) end\nh(a, b): a + b end\nmain(): %s end";
	String[] failing_written = { "h(f(3), loop(1))", "Array(f(3) loop(1))", "(f(3), loop(1))", "f(3) + loop(1)" };
	foreach (expression : failing_written)
	{
		expect_program(&workers, string::tformat(failing, expression), "line 1, column 1: no arm of f(I64) takes (3)", 100_000);
	}
	(void)path::mkdir(TEST_IMAGES, true);
	@pool()
	{
		String source = string::tformat("%s/failing-before-a-loop.mito", TEST_IMAGES);
		if (catch file::save(source, string::tformat(failing, failing_written[0]))) unreachable("%s cannot be written", source);
		assert(run_file(source, 1) == 1, "the run of a failure before a loop ends with status 1");
		assert(run_file(source, language_test_agents()) == 1, "the run of a failure before a loop ends with status 1 on agents");
	};
	String resuming = `
effect Ask: ask() end
effect Log: log(x) end
asked(): Ask.ask() + 1 end
long(0): Log.log(0) end
long(n): long(n - 1) end
h(a, b): a + b end
main():
  handle %s:
    Ask.ask(): resume(5)
    Log.log(x): resume(x + 100)
  end
end
`;
	expect_program(&workers, string::tformat(resuming, "h(asked(), long(20000))"), "106", 5_000_000);
	expect_program(&workers, string::tformat(resuming, "Array(asked() long(20000))"), "Array(I64, 6 100)", 5_000_000);
	expect_program(&workers, string::tformat(resuming, "(asked(), long(20000))"), "(6, 100)", 5_000_000);
	expect_program(&workers, string::tformat(resuming, "asked() + long(20000)"), "106", 5_000_000);
	String finishing = "down(0): 7 end\ndown(n) when n > 0: down(n - 1) end\nh(a, b): a + b end\nmain(): %s end";
	expect_program(&workers, string::tformat(finishing, "h(down(1), down(20000))"), "14", 5_000_000);
	expect_program(&workers, string::tformat(finishing, "Array(down(1) down(20000))"), "Array(I64, 7 7)", 5_000_000);
	expect_program(&workers, string::tformat(finishing, "(down(1), down(20000))"), "(7, 7)", 5_000_000);
	expect_program(&workers, string::tformat(finishing, "down(1) + down(20000)"), "14", 5_000_000);
}

// Whether `term` calls the generic function at `function`.
fn bool term_calls(Term* term, uint function) @private
{
	switch (term.kind)
	{
		case CALL:
			if (term.function_index == function) return true;
			foreach (argument : term.arguments) if (term_calls(argument, function)) return true;
			return false;
		case ABSTRACTION:
			return term_calls(term.body, function);
		case APPLICATION:
			return term_calls(term.function, function) || term_calls(term.argument, function);
		case OPERATION:
			return term_calls(term.left, function) || term_calls(term.right, function);
		case CONSTRUCTOR:
			foreach (field : term.fields) if (term_calls(field, function)) return true;
			return false;
		case MATCH:
			if (term_calls(term.inspected, function)) return true;
			foreach (arm : term.arms) if (term_calls(arm, function)) return true;
			return false;
		case ARRAY:
			foreach (element : term.elements) if (term_calls(element, function)) return true;
			return false;
		case LENGTH:
			return term_calls(term.array, function);
		case AT:
			return term_calls(term.array, function) || term_calls(term.position, function);
		case UPDATE:
			return term_calls(term.array, function) || term_calls(term.position, function) || term_calls(term.value, function);
		case TEXT_JOIN:
			foreach (part : term.parts) if (term_calls(part, function)) return true;
			return false;
		default:
			return false;
	}
}

// Code that may perform only NoMatch and TypeError, in a program where no
// handler takes them, gives values, not computations (the strict form): a
// failure stops the run with the report an unhandled NoMatch or TypeError
// gives, in source order, and a value that may fail is never dropped.
fn void code_that_may_only_fail_gives_values() @test
{
	Workers workers;
	workers.init(language_test_agents());
	defer workers.free();
	// The first failure in source order, whatever the order of the result. A
	// literal in a method head counts as its type, so `f(0)` is a method for I64.
	expect_program(&workers, "f(0): 1 end\ng(0): 2 end\nmain():\n  x := f(3)\n  y := g(4)\n  (y, x)\nend",
		"line 1, column 1: no arm of f(I64) takes (3)", 10_000);
	expect_program(&workers, "f(0): 1 end\ng(0): 2 end\nh(a, b): b end\nmain(): h(g(4), f(3)) end",
		"line 2, column 1: no arm of g(I64) takes (4)", 10_000);
	expect_program(&workers, "f(0): 1 end\ng(0): 2 end\nmain(): (Some(f(3)), g(4)) end",
		"line 1, column 1: no arm of f(I64) takes (3)", 10_000);
	// A failing value that is not used still fails.
	expect_program(&workers, "f(0): 1 end\nmain():\n  unused := f(3)\n  5\nend", "line 1, column 1: no arm of f(I64) takes (3)", 10_000);
	expect_program(&workers, "f(0): 1 end\nfirst(a, b): a end\nmain(): first(5, f(3)) end",
		"line 1, column 1: no arm of f(I64) takes (3)", 10_000);
	// A division by zero written before a failure stops nothing: the walk goes
	// past it, and the run ends at the failure, as in the performing form.
	expect_program(&workers, "f(0): 1 end\nh(a, b): b end\nmain(): h(10 / 0, f(3)) end",
		"line 1, column 1: no arm of f(I64) takes (3)", 10_000);
	// TypeError, and a failure inside a function value.
	expect_program(&workers, "f(x) of I64: x end\nmain(): (1, f(True)) end",
		"line 1, column 1: the result of f must be a value of type I64, and is True", 10_000);
	expect_program(&workers, "f(0): 1 end\napply(g, x): g(x) end\nmain(): apply(do(n): f(n) end, 7) end",
		"line 1, column 1: no arm of f(I64) takes (7)", 10_000);
	// Values that do not fail come out as before.
	expect_program(&workers, "f(0): 1 end\nf(n): n * f(n - 1) end\nmain(): (f(5), Some(f(3)), Array(f(2) f(1))) end",
		"(120, Some(6), Array(I64, 2 1))", 100_000);
	// Merge sort's functions may only fail: they no longer go through bind.
	@pool()
	{
		Program program;
		defer program.free();
		if (catch program.translate_file(tmem, "test/programs/merge_sort.mito")) unreachable("%s", program.error.describe(tmem));
		foreach (function : program.functions)
		{
			if (function.name != "sort" && function.name != "merge") continue;
			for (uint at = program.definitions.functions[function.function].last_method; at != 0; at = program.definitions.earlier_method(at))
			{
				assert(!term_calls(program.method_bodies[(sz)at - 1], program.bind_function), "%s still goes through bind", function.name);
			}
		}
	};
	// A program that handles NoMatch keeps the performing form, and its handler takes it.
	expect_program(&workers, "f(0): 1 end\nmain():\n  handle (f(0), f(3)):\n    NoMatch.noMatch(arguments): resume(9)\n  end\nend",
		"(1, 9)", 10_000);
}

// A function value that is never called does not run its body: a failure in
// it that does not depend on its parameter is not reported, in a tuple, a
// constructor's field or an array of the result. Called, it fails.
fn void a_function_value_that_is_never_called_does_not_fail() @test
{
	Workers workers;
	workers.init(language_test_agents());
	defer workers.free();
	String fails = "f(0): 1 end\nmain(): %s end";
	expect_program(&workers, string::tformat(fails, "(do(n): f(3) end, 1)"), "(a Function, 1)", 10_000);
	expect_program(&workers, string::tformat(fails, "Some(do(n): f(3) end)"), "Some(a Function)", 10_000);
	expect_program(&workers, string::tformat(fails, "Array(do(n): f(3) end)"), "Array(Function, a Function)", 10_000);
	expect_program(&workers, "f(0): 1 end\nmain():\n  g := do(n): f(3) end\n  (g(1), 2)\nend",
		"line 1, column 1: no arm of f(I64) takes (3)", 10_000);
}

// Regression tests for Phase 2 effect/handler edge cases:
// - FE-01: resume inside a function value in strict mode does not double-wrap Done
// - FE-02: handler arm binding a variable named like the handler state does not shadow state
// - FE-07: failing expression under `matches _` still fails in strict mode
// - FE-08: performing `and` with `matches` keeps bound names and short-circuits
// - FE-10: performing `chain` with curried callee
// - FE-11: `Map` literal with performing key/value
fn void phase2_effects_edge_cases() @test
{
	Workers workers;
	workers.init(language_test_agents());
	defer workers.free();
	// FE-01: resume called through a function value in a strict-mode handler
	expect_program(&workers, `
effect Ask: ask() end
f(0): 1 end
main():
  handle (Ask.ask() + f(0)):
    Ask.ask():
      g := do(v): resume(v) end
      g(41)
  end
end
`, "42", 10_000);
	// FE-02: local binding named `s` inside stateful handler arm does not corrupt handler state `s`
	expect_program(&workers, `
effect Step: step() end
main():
  handle (Step.step() + Step.step()) with s := 10:
    return(v): (v, s)
    Step.step():
      s := 99
      resume(s)
  end
end
`, "(198, 10)", 10_000);
	// FE-07: failing operand of `matches _` is not dropped in strict mode
	expect_program(&workers, "f(0): 1 end\nmain(): f(3) matches _ end",
		"line 1, column 1: no arm of f(I64) takes (3)", 10_000);
	// FE-08: performing `and` with `matches` binds pattern variables for later conjuncts
	expect_program(&workers, `
effect Check: check(n) end
test_it(o):
  handle (o matches Some(v) and Check.check(v)):
    Check.check(x): resume(x > 0)
  end
end
main(): (test_it(Some(5)), test_it(Some(0)), test_it(None)) end
`, "(True, False, False)", 10_000);
	// FE-08: performing subject in `matches` followed by `and`
	expect_program(&workers, `
effect Get: get() end
main():
  handle (Get.get() matches Some(v) and v > 0):
    Get.get(): resume(Some(7))
  end
end
`, "True", 10_000);
	// FE-10: curried performing callee in `chain`
	expect_program(&workers, `
effect Ask: ask() end
make_adder(a):
  k := Ask.ask()
  do(x, y): x + y + a + k end
end
main():
  handle (chain 1:
    make_adder(2)(3)
  end):
    Ask.ask(): resume(10)
  end
end
`, "16", 10_000);
	// FE-11: performing key and value inside Map literal
	expect_program(&workers, `
effect Ask: ask(k) end
main():
  m := handle Map(Ask.ask("k") Ask.ask("v")):
    Ask.ask("k"): resume("key")
    Ask.ask("v"): resume(42)
  end
  find(m, "key")
end
`, "Some(42)", 100_000);
}
