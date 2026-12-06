module mito;

// The functions of the prelude, each in a program run on one thread and on
// several agents, and a program translated without the prelude.

fn void the_prelude_functions_give_their_values() @test
{
	Workers workers;
	workers.init(language_test_agents());
	defer workers.free();

	expect_program(&workers, "main(): (min(2, 7), min(7, 2), min(-3, -3)) end", "(2, 2, -3)", 10_000);
	expect_program(&workers, "main(): (max(2, 7), max(7, 2), max(-3, -3)) end", "(7, 7, -3)", 10_000);
	expect_program(&workers, "main(): (abs(-5), abs(5), abs(0)) end", "(5, 5, 0)", 10_000);
	// sum starts from the first element, so it adds F64s as well as I64s.
	expect_program(&workers, "main(): (min(2.5, -1.5), max(2.5, -1.5), abs(-2.5), abs(-0.0), abs(3.0), sum(Array(0.5 0.25)), sum(toList(Array(1.5 2.5))), sum(Array(F64))) end",
		"(-1.5, 2.5, 2.5, 0.0, 3.0, 0.75, 4.0, 0)", 10_000);
	expect_program(&workers, "main(): (valueOr(Some(4), 9), valueOr(None, 9)) end", "(4, 9)", 10_000);
	expect_program(&workers, "main(): Array(Some(1) None) end", "Array(Option, Some(1) None)");

	String numbers = "numbers := Array(3 -1 4 1 5)\n  list := toList(numbers)\n";
	expect_program(&workers, string::tformat("main():\n  %s  list\nend", numbers),
		"Link(3, Link(-1, Link(4, Link(1, Link(5, Empty)))))", 100_000);
	expect_program(&workers, "main(): (toList(Array(I64)), sum(Array(I64)), sum(Empty)) end", "(Empty, 0, 0)", 100_000);
	expect_program(&workers, string::tformat("main():\n  %s  (sum(numbers), sum(list))\nend", numbers), "(12, 12)", 100_000);
	expect_program(&workers, string::tformat("main():\n  %s  (fold(numbers, 0, do(a, b): a * 10 + b end), fold(list, 0, do(a, b): a * 10 + b end))\nend", numbers),
		"(29415, 29415)", 100_000);
	expect_program(&workers, string::tformat("main():\n  %s  (count(numbers, do(x): x > 2 end), count(list, do(x): x < 0 end))\nend", numbers),
		"(3, 1)", 100_000);
	expect_program(&workers, string::tformat("main():\n  %s  (any(numbers, do(x): x < 0 end), any(list, do(x): x > 5 end), any(Array(I64), do(x): True end), any(Empty, do(x): True end))\nend", numbers),
		"(True, False, False, False)", 100_000);
	expect_program(&workers, string::tformat("main():\n  %s  (all(numbers, do(x): x < 6 end), all(list, do(x): x > 0 end), all(Array(I64), do(x): False end), all(Empty, do(x): False end))\nend", numbers),
		"(True, False, True, True)", 100_000);
	expect_program(&workers, string::tformat("main():\n  %s  (map(list, do(x): x * 10 end), map(Empty, do(x): x end))\nend", numbers),
		"(Link(30, Link(-10, Link(40, Link(10, Link(50, Empty))))), Empty)", 100_000);
	expect_program(&workers, string::tformat("main():\n  %s  filter(list, do(x): x > 1 end)\nend", numbers),
		"Link(3, Link(4, Link(5, Empty)))", 100_000);
	expect_program(&workers, string::tformat("main():\n  %s  (forEach(numbers, do(x): x end), forEach(list, do(x): x end), forEach(Empty, do(x): x end))\nend", numbers),
		"(5, 5, 0)", 100_000);

	// forEach is for what f performs: a handler adds up what it is given.
	String totals = `
effect Total: add(amount) end
main():
  numbers := Array(3 -1 4 1 5)
  handle forEach(numbers, do(x): Total.add(x * x) end) with total := 0:
    Total.add(amount): resumeWithState(0, total + amount)
    return(taken): (taken, total)
  end
end
`;
	expect_program(&workers, totals, "(5, 52)");
	expect_program(&workers, string::tformat("main():\n  %s  handle forEach(list, do(x): Total.add(x) end) with total := 0:\n    Total.add(amount): resumeWithState(0, total + amount)\n    return(taken): (taken, total)\n  end\nend\neffect Total: add(amount) end", numbers),
		"(5, 12)");
	expect_program(&workers, "main(): (append(toList(Array(1 2)), toList(Array(3))), append(Empty, Empty)) end",
		"(Link(1, Link(2, Link(3, Empty))), Empty)", 10_000);
}

// The results Mitos 1's documents and tests give for gather (mitos_syntax.md,
// "Deterministic spreads"; test/executable_net_test.c3), as Lists.
fn void spread_and_gather_give_every_result_depth_first() @test
{
	Workers workers;
	workers.init(language_test_agents());
	defer workers.free();
	expect_program(&workers, "main(): gather: spread(spread(1, 2), spread(3, 4)) end end",
		"Link(1, Link(2, Link(3, Link(4, Empty))))", 1_000_000);
	expect_program(&workers, "main(): gather: spread(1, 2) + 40 end end", "Link(41, Link(42, Empty))", 1_000_000);
	expect_program(&workers, "type Pair: left right end\nmain():\n  gather:\n    shared := spread(1, 2)\n    Pair(shared, shared + 10)\n  end\nend",
		"Link(Pair(1, 11), Link(Pair(2, 12), Empty))", 1_000_000);
	expect_program(&workers, "main():\n  gather:\n    shared := spread(1, 2)\n    shared + shared\n  end\nend", "Link(2, Link(4, Empty))", 1_000_000);
	expect_program(&workers, "main():\n  gather:\n    left := spread(1, 2)\n    right := spread(10, 20)\n    left + right\n  end\nend",
		"Link(11, Link(21, Link(12, Link(22, Empty))))", 1_000_000);
	expect_program(&workers, "main(): (gather: spread(7) end, gather: 5 end) end", "(Link(7, Empty), Link(5, Empty))", 1_000_000);
	// A spread in a function called inside a gather, in a function value, and taken by a handler of its own.
	expect_program(&workers, `
pick(): spread(1, 2, 3) end
twice(f): (f(), f()) end
main():
  (gather: pick() * 10 end,
   gather: twice(do(): spread("a", "b") end) end,
   handle spread(1, 2):
     Spread.choose(): resume(1)
     return(v): v
   end)
end
`, `(Link(10, Link(20, Link(30, Empty))), Link(("a", "a"), Link(("a", "b"), Link(("b", "a"), Link(("b", "b"), Empty)))), 2)`);
	// Gathers nest; the inner one gives one List per choice of the outer.
	expect_program(&workers, "main(): gather: (spread(1, 2), gather: spread(3, 4) end) end end",
		"Link((1, Link(3, Link(4, Empty))), Link((2, Link(3, Link(4, Empty))), Empty))");
	// The alternatives run in source order, each only when chosen: the log has 1, then 2.
	expect_program(&workers, `
effect Log: log(x) end
main():
  handle (gather: spread(Log.log(1), Log.log(2)) end) with seen := Empty:
    Log.log(x): resumeWithState(x * 10, Link(x, seen))
    return(results): (results, seen)
  end
end
`, "(Link(10, Link(20, Empty)), Link(2, Link(1, Empty)))");
	// A spread in main() outside any gather is refused; one reached through a function is the run's error.
	expect_translation_error("main(): 1 + spread(1, 2) end", 1, 13, "not inside a `gather` block");
	expect_program(&workers, "pick(): spread(1, 2) end\nmain(): pick() end",
		"a spread was reached outside any gather: Spread.choose() was performed, and no handler takes it");
	expect_translation_error("main(): gather: spread() end end", 1, 17, "at least one alternative");
	@pool()
	{
		Program program;
		defer program.free();
		assert(!@ok(program.translate(tmem, "main(): gather: spread(1, 2) end end", false)), "gather was seen without the prelude");
		assert(program.error.message.contains("comes with the prelude"), "got %s", program.error.describe(tmem));
	};
}

const String LOGGED = `
effect Log: log(x) end
logged(work):
  handle work() with seen := Empty:
    Log.log(x): resumeWithState(0, Link(x, seen))
    return(v): (v, seen)
  end
end
`;

fn void green_threads_take_turns_at_every_yield() @test
{
	Workers workers;
	workers.init(language_test_agents());
	defer workers.free();
	// Three threads that yield between their steps run round robin; the log lists the latest first.
	expect_program(&workers, string::tformat(`%s
worker(name):
  a := Log.log(text(name, 1))
  b := Thread.yield()
  c := Log.log(text(name, 2))
  d := Thread.yield()
  Log.log(text(name, 3))
end
main():
  logged(do():
    threads(do():
      a := spawn(do(): worker("a") end)
      b := spawn(do(): worker("b") end)
      c := spawn(do(): worker("c") end)
      "main"
    end)
  end)
end
`, LOGGED), `("main", Link("c3", Link("b3", Link("a3", Link("c2", Link("b2", Link("a2", Link("c1", Link("b1", Link("a1", Empty))))))))))`);
	// A thread that spawns another; main yields too, and its result is the result.
	expect_program(&workers, string::tformat(`%s
second():
  a := Log.log("b1")
  b := Thread.yield()
  Log.log("b2")
end
first():
  a := Log.log("a1")
  b := spawn(do(): second() end)
  c := Thread.yield()
  Log.log("a2")
end
main():
  logged(do():
    threads(do():
      a := spawn(do(): first() end)
      b := Log.log("m1")
      c := Thread.yield()
      d := Log.log("m2")
      40 + 2
    end)
  end)
end
`, LOGGED), `(42, Link("b2", Link("a2", Link("b1", Link("m2", Link("a1", Link("m1", Empty)))))))`);
	// Without spawn, threads(main) is main().
	expect_program(&workers, "main(): threads(do(): Thread.yield() + 1 end) end", "1");
}

// A thread that yields `count` times under threads(), with `others` threads
// spawned before it that yield as often.
fn String yielding_source(long count, uint others) @private
{
	DString spawned;
	spawned.init(tmem);
	for (uint other = 0; other < others; other++) spawned.appendf("    s%d := spawn(do(): loop(%d) end)\n", other, count);
	return string::tformat(`
loop(0): 0 end
loop(n):
  y := Thread.yield()
  loop(n - 1)
end
main(): threads(do():
%s    loop(%d)
  end)
end
`, spawned.str_view(), count);
}

// The cells in use after `source` is reduced on one thread, which must give "0".
fn uint cells_after_yields(String source, long count) @private
{
	uint used;
	@pool()
	{
		Program program;
		defer program.free();
		if (catch program.translate(tmem, source)) unreachable("%s", program.error.describe(tmem));
		Net net;
		net.init(TEST_RESERVED_CELLS);
		defer net.free();
		net.definitions = &program.definitions;
		encode(&net, program.call_without_arguments(tmem, "main"));
		Reduction reduction = normalize(&net, 5000 * (ulong)count, TEST_MAX_CELLS);
		assert(reduction.outcome == NORMAL_FORM, "%d yields stopped: %s", count, reduction.outcome);
		assert(value_text(&program, readback(tmem, &net)) == "0");
		used = net.used;
	};
	return used;
}

// A thread that yields 10,000 times runs in a net of the size it has after
// 1,000, and so do two threads that yield to each other: the machine merges
// the replicators the waiting thread's resume function leaves behind.
fn void a_yielding_thread_runs_in_a_net_of_constant_size() @test
{
	Workers workers;
	workers.init(language_test_agents());
	defer workers.free();
	uint small = cells_after_yields(yielding_source(1000, 0), 1000);
	uint large = cells_after_yields(yielding_source(10_000, 0), 10_000);
	assert(small == large, "the net grew from %d to %d cells", small, large);
	uint two_small = cells_after_yields(yielding_source(1000, 1), 1000);
	uint two_large = cells_after_yields(yielding_source(10_000, 1), 10_000);
	assert(two_small == two_large, "with two threads, the net grew from %d to %d cells", two_small, two_large);
	expect_program(&workers, yielding_source(1000, 0), "0");
	expect_program(&workers, yielding_source(1000, 2), "0");
}

fn void a_program_declaration_extends_the_prelude_function() @test
{
	Workers workers;
	workers.init(language_test_agents());
	defer workers.free();

	expect_program(&workers, "type Money: cents end\nmin(Money(a), Money(b)): Money(min(a, b)) end\nmain(): (min(2, 7), max(2, 7), min(Money(9), Money(4))) end", "(2, 7, Money(4))", 10_000);
	expect_program(&workers, "min(a, b): 100 end\nmain(): (min(2, 7), min(\"a\", \"b\")) end", "(2, 100)", 10_000);
	expect_program(&workers, "enum Option: Some(value) Nothing end\nmain(): Array(Some(1) Nothing) end",
		"Array(Option, Some(1) Nothing)");
	expect_program(&workers, "sum(a, b): a + b end\nmain(): sum(2, 3) end", "5", 10_000);
	// The prelude's sum still calls the prelude's fold; a program's valueOr for a Money is more specific than the prelude's.
	expect_program(&workers, "type Money: cents end\nvalueOr(Some(_), x of Money): x end\nmain(): (sum(Array(1 2)), valueOr(Some(1), Money(2)), valueOr(Some(1), 3), valueOr(None, 4)) end", "(3, Money(2), 1, 4)", 10_000);
}

fn void a_program_method_with_prelude_types_or_an_unordered_overlap_is_refused() @test
{
	@pool()
	{
		String source = "min(a of I64, b of I64): a end\nmain(): min(1, 2) end";
		Program program;
		defer program.free();
		assert(!@ok(program.translate(tmem, source, true)), "a method of I64s was added to the prelude's min");
		assert(program.error.message.contains("takes the same parameter types as a prelude method"),
			"got %s", program.error.describe(tmem));
	};
	@pool()
	{
		String source = "type Money: cents end\nvalueOr(x, y of Money): y end\nmain(): 0 end";
		Program program;
		defer program.free();
		assert(!@ok(program.translate(tmem, source, true)), "an overlapping method without an order was accepted");
		assert(program.error.message.contains("are of different modules"), "got %s", program.error.describe(tmem));
	};
}

fn void a_program_without_the_prelude_does_not_see_it() @test
{
	@pool()
	{
		String source = "main(): sum(Array(1 2)) end";
		Program program;
		defer program.free();
		assert(!@ok(program.translate(tmem, source, false)), "sum was seen without the prelude");
		SourceError error = program.error;
		assert(error.line == 1 && error.column == 9 && error.message.contains("unknown function `sum`"),
			"got %s", error.describe(tmem));
	};
}
