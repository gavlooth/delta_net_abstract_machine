module mito;
import std::io;
import std::io::file;
import std::io::path;

// Console and Files performed by the run loop (src/outside.c3): what a
// program writes and reads, in source order, on one thread and on agents.

const String TEST_FILES = "build/test-files";

// What a run wrote on Console, and its value as `mito` prints it, or the
// report of why it stopped.
struct OutsideRun
{
	String output;
	String value;
	Outcome outcome;
	ulong performed;
	ulong rules;       // the rules of every reduction of the run
}

fn bool OutsideRun.agrees_with(&self, OutsideRun other) => self.output == other.output && self.value == other.value
	&& self.outcome == other.outcome && self.performed == other.performed;

fn String OutsideRun.describe(&self) => string::tformat("%s, output `%s`, value `%s`, %d performed", self.outcome, self.output,
	self.value, self.performed);

// Reduces `net`, a net of `program`, with `workers` (one thread when null),
// performing Console and Files with `input` as what Console reads.
fn OutsideRun run_net_outside(Program* program, Net* net, Workers* workers, String input, ulong max_interactions,
	uint max_cells = TEST_MAX_CELLS) @private
{
	ByteWriter output;
	output.init(mem);
	defer (void)output.destroy();
	ByteReader reader;
	reader.init(input);
	OutsideWorld world = { .output = &output, .input = &reader };
	defer world.free();
	if (workers) workers.max_seconds = TEST_MAX_SECONDS;
	Reduction reduction = program.reduce_with_the_outside_world(net, &world, max_interactions, max_cells, null, workers);
	assert(net.every_wire_is_mutual(), "the run left a one-sided wire");
	assert(net.stored_array_references_match(), "the run left wrong stored array counts");
	assert(net.free_lists_match_their_counts(), "the run left wrong free list counts");
	OutsideRun run = { .output = output.str_view().tcopy(), .outcome = reduction.outcome, .performed = world.performed,
		.rules = reduction.total() };
	if (world.stopped.len() > 0)
	{
		run.value = world.stopped.str_view().tcopy();
	}
	else if (reduction.outcome == NORMAL_FORM || reduction.outcome == ENDED_AT_A_CALL)
	{
		Term* result = readback_result(tmem, net, &reduction);
		assert(result != null, "the run left a net that is not canonical");
		run.value = value_text(program, result);
	}
	return run;
}

// Translates `source` and runs main() as `run_net_outside` does.
fn OutsideRun run_outside(String source, Workers* workers, String input = "",
	ulong max_interactions = LANGUAGE_TEST_MAX_INTERACTIONS) @private
{
	Program program;
	defer program.free();
	if (catch program.translate(tmem, source)) unreachable("%s\ndid not translate: %s", source, program.error.describe(tmem));
	Net net;
	net.init(TEST_RESERVED_CELLS);
	defer net.free();
	net.definitions = &program.definitions;
	encode(&net, program.call_without_arguments(tmem, "main"));
	return run_net_outside(&program, &net, workers, input, max_interactions);
}

// `source` writes `output` and gives `value`, on one thread and on `workers`.
fn void expect_outside(Workers* workers, String source, String input, String output, String value) @private
{
	@pool()
	{
		OutsideRun alone = run_outside(source, null, input);
		assert(alone.output == output && alone.value == value, "%s\nwrote `%s` and gave `%s`, expected `%s` and `%s`", source,
			alone.output, alone.value, output, value);
		OutsideRun together = run_outside(source, workers, input);
		assert(together.agrees_with(alone), "%s\non %d agents: %s; on one thread: %s", source, workers.agents.len,
			together.describe(), alone.describe());
	};
}

fn void programs_print_read_lines_and_read_and_write_files() @test
{
	Workers workers;
	workers.init(language_test_agents());
	defer workers.free();
	(void)path::mkdir(TEST_FILES, true);
	String say = "say(x):\n  done := Console.print(x)\n  x\nend\n";
	expect_outside(&workers, "main(): Console.print(\"hello\") end", "", "hello\n", "hello");
	// Any value is written as a result is; the answer is the text written.
	expect_outside(&workers, "main(): (Console.print(42), Console.print(Some(\"a\\tb\")), Console.print(\"a\\tb\")) end", "",
		"42\nSome(\"a\\tb\")\na\tb\n", "(\"42\", \"Some(\\\"a\\\\tb\\\")\", \"a\\tb\")");
	expect_outside(&workers, string::tformat("%smain(): length(say(\"one\")) + length(say(\"three\")) end", say), "",
		"one\nthree\n", "8");
	// Lines read until the end of the input, which gives None; a last line without its line end is a line.
	String reading = `
readAll(lines):
  match Console.readLine():
    Some(line): readAll(Link(line, lines))
    None: lines
  end
end
main(): readAll(Empty) end
`;
	expect_outside(&workers, reading, "first\nsecond\r\nlast", "", "Link(\"last\", Link(\"second\", Link(\"first\", Empty)))");
	expect_outside(&workers, reading, "", "", "Empty");
	expect_outside(&workers, "main(): (Console.readLine(), Console.readLine()) end", "\n", "", "(Some(\"\"), None)");
	// A file written, then read; writing gives the text written.
	expect_outside(&workers, string::tformat(`
main():
  written := Files.write("%s/out.txt", text("x = ", 42))
  (written, Files.read("%s/out.txt"))
end
`, TEST_FILES, TEST_FILES), "", "", "(\"x = 42\", \"x = 42\")");
	// A failure of the outside world is FileError, performed where Files was.
	String missing = string::tformat("%s/missing.txt", TEST_FILES);
	(void)file::delete(missing);
	expect_outside(&workers, string::tformat("main(): Files.read(\"%s\") end", missing), "", "",
		string::tformat("line 1, column 9: the file \"%s\" cannot be read (no such file): FileError.cannotRead was performed, and no handler takes it", missing));
	expect_outside(&workers, string::tformat(`
main():
  handle Files.read("%s"):
    FileError.cannotRead(path, reason): text("no ", path, ": ", reason)
  end
end
`, missing), "", "", string::tformat("no %s: no such file", missing));
	expect_outside(&workers, string::tformat(`
main():
  handle length(Files.read("%s")) + length(Files.read("%s")):
    FileError.cannotRead(path, reason): resume("four")
  end
end
`, missing, TEST_FILES), "", "", "8");
	expect_outside(&workers, string::tformat("main(): Files.write(\"%s\", 1) end", TEST_FILES), "", "",
		string::tformat("line 1, column 9: the file \"%s\" cannot be written (it is a directory): FileError.cannotWrite was performed, and no handler takes it", TEST_FILES));
	expect_outside(&workers, "main(): Files.read(7) end", "", "",
		"line 1, column 9: the file 7 cannot be read (the path is not a text): FileError.cannotRead was performed, and no handler takes it");
	// A value that is not one stops the run where it is written.
	@pool()
	{
		OutsideRun stopped = run_outside("main(): Console.print(1 / 0) end", null);
		assert(stopped.output == "" && stopped.value.contains("by zero"), "printing 1 / 0: %s", stopped.describe());
	};
	// A handler of the program takes Console as any operation: nothing is
	// written. Its return arm is outside it, so a line read there comes from the input.
	expect_outside(&workers, string::tformat(`
%s
main():
  handle (say("a"), Console.readLine(), say("b")) with log := "":
    Console.print(line): resumeWithState(line, text(log, line, ";"))
    Console.readLine(): resume(Some("typed"))
    return(value): (value, log, Console.readLine())
  end
end
`, say), "given\n", "", "((\"a\", Some(\"typed\"), \"b\"), \"a;b;\", Some(\"given\"))");
	// Operations of the program's own effects, and those of Console with --no-prelude, are not performed.
	@pool()
	{
		Program program;
		defer program.free();
		if (catch program.translate(tmem, "effect Console: print(x) end\nmain(): Console.print(\"x\") end", false))
		{
			unreachable("%s", program.error.describe(tmem));
		}
		Net net;
		net.init(TEST_RESERVED_CELLS);
		defer net.free();
		net.definitions = &program.definitions;
		encode(&net, program.call_without_arguments(tmem, "main"));
		OutsideRun run = run_net_outside(&program, &net, null, "", 100_000);
		assert(run.output == "" && run.value == "line 2, column 9: Console.print(\"x\") was performed, and no handler takes it",
			"without the prelude: %s", run.describe());
	};
	expect_outside(&workers, "effect Console: print(x) end\nmain(): Console.print(\"x\") end", "", "",
		"line 2, column 9: Console.print(\"x\") was performed, and no handler takes it");
}

// A handler pays only for the operations that can reach it: a loop handled by
// a handler of the program's own effect takes as many rules with the prelude,
// whose operations come after the program's, as without it.
fn void a_handler_pays_nothing_for_the_operations_of_the_prelude() @test
{
	String loop = "effect Out: print(t) end\ncount(0): 0 end\ncount(n):\n  x := Out.print(text(\"line \", n))\n  count(n - 1)\nend\n"
		"main():\n  handle count(%d):\n    Out.print(t): resume(t)\n  end\nend";
	ulong[2] per_turn;
	foreach (index, with_prelude : (bool[2]){ false, true })
	{
		ulong[2] rules;
		foreach (turns, count : (long[2]){ 1000, 2000 })
		{
			@pool()
			{
				Program program;
				defer program.free();
				if (catch program.translate(tmem, string::tformat(loop, count), with_prelude)) unreachable("%s", program.error.describe(tmem));
				Net net;
				net.init(TEST_RESERVED_CELLS);
				defer net.free();
				net.definitions = &program.definitions;
				encode(&net, program.call_without_arguments(tmem, "main"));
				Reduction reduction = normalize(&net, LANGUAGE_TEST_MAX_INTERACTIONS, TEST_MAX_CELLS);
				assert(reduction.outcome == NORMAL_FORM, "the loop stopped: %s", reduction.outcome);
				rules[turns] = reduction.total();
			};
		}
		per_turn[index] = (rules[1] - rules[0]) / 1000;
	}
	assert(per_turn[0] == per_turn[1] && per_turn[1] <= 48, "a handled turn takes %d rules without the prelude and %d with it",
		per_turn[0], per_turn[1]);
}

// examples/lines.mito numbers its input, writes it to a file and reads the
// file back, from source and from its image; `mito check` finds nothing in it
// and finds the misused operations of Console and Files.
fn void the_example_reads_writes_and_checks() @test
{
	Workers workers;
	workers.init(language_test_agents());
	defer workers.free();
	@pool()
	{
		defer (void)file::delete("build/lines.txt");
		Program program;
		defer program.free();
		if (catch program.translate_file(tmem, "examples/lines.mito")) unreachable("%s", program.error.describe(tmem));
		foreach (agents : (Workers*[2]){ null, &workers })
		{
			Net net;
			net.init(TEST_RESERVED_CELLS);
			defer net.free();
			net.definitions = &program.definitions;
			encode(&net, program.call_without_arguments(tmem, "main"));
			OutsideRun run = run_net_outside(&program, &net, agents, "one\ntwo\n", LANGUAGE_TEST_MAX_INTERACTIONS);
			assert(run.output == "1: one\n2: two\n" && run.value == "2 lines; build/lines.txt has 8 characters",
				"examples/lines.mito: %s", run.describe());
		}
		expect_check("examples/lines.mito", {});
		expect_check(checked_file("misused_outside.mito",
			"main():\n  a := Console.print()\n  b := Files.open(\"x\")\n  Console.readLine(1)\nend\n"), {
			"line 2, column 8: `Console.print` takes 1 argument, and this gives 0",
		});
	};
}

// Operations written in the arguments of a call, the elements of an array,
// the parts of a tuple, the operands of an operator, the parts of a text and
// the subjects of a match, and computations side by side, are performed in
// the order they are written, on one thread and on 2 and several agents with
// random pauses; what is written after an abort is never performed; a
// computation that never ends, written after a print, does not keep the print
// from being written.
fn void operations_are_performed_in_source_order_on_any_number_of_agents() @test
{
	Workers two;
	two.init(2);
	defer two.free();
	two.publish_after_rules = 0;
	Workers many;
	many.init(test_agents());
	defer many.free();
	many.switch_eagerly = true;
	many.publish_after_rules = 0;
	Workers*[2] both = { &two, &many };
	String functions = `
say(x):
  done := Console.print(x)
  x
end
slow(0, x): say(x) end
slow(n, x): slow(n - 1, x) end
walk(0, name): 0 end
walk(n, name):
  done := Console.print(text(name, n))
  walk(n - 1, name) + 1
end
h(a, b, c): (a, b, c) end
effect Abort: abort() end
stop(): Abort.abort() end
forever(n): forever(n + 1) end
`;
	String[3][*] in_order = {
		{ `h(slow(300, "a"), slow(200, "b"), slow(100, "c"))`, "a\nb\nc\n", `("a", "b", "c")` },
		{ `Array(slow(300, "a") slow(200, "b") slow(100, "c"))`, "a\nb\nc\n", `Array(Text, "a" "b" "c")` },
		{ `(slow(300, "a"), slow(200, "b"), slow(100, "c"))`, "a\nb\nc\n", `("a", "b", "c")` },
		{ `slow(300, 1) + slow(100, 2) * slow(50, 3)`, "1\n2\n3\n", "7" },
		{ `text(slow(300, "a"), slow(100, "b"))`, "a\nb\n", "ab" },
		{ "match (slow(300, 1), slow(100, 2)):\n    (x, y): x - y\n  end", "1\n2\n", "-1" },
		{ `h(walk(3, "x"), walk(3, "y"), walk(2, "z"))`, "x3\nx2\nx1\ny3\ny2\ny1\nz2\nz1\n", "(3, 3, 2)" },
		{ "first := slow(100, \"a\")\n  second := slow(300, \"b\")\n  text(first, second)", "a\nb\n", "ab" },
		{ `handle h(slow(200, "a"), stop(), say("never")): Abort.abort(): "stopped" end`, "a\n", "stopped" },
		{ `handle Array(stop() say("never")): Abort.abort(): "stopped" end`, "", "stopped" },
		{ `handle (stop(), say("never")): Abort.abort(): "stopped" end`, "", "stopped" },
		{ `handle say("never") + stop() + say("never"): Abort.abort(): "stopped" end`, "never\n", "stopped" },
		{ `h(slow(100, "a"), Abort.abort(), say("never"))`, "a\n",
			"line 18, column 21: Abort.abort() was performed, and no handler takes it" },
	};
	uint programs = 0;
	uint runs = 0;
	foreach (written : in_order)
	{
		@pool()
		{
			String source = string::tformat("%smain():\n  %s\nend\n", functions, written[0]);
			OutsideRun alone = run_outside(source, null);
			assert(alone.output == written[1] && alone.value == written[2], "%s\nwrote `%s` and gave `%s`, expected `%s` and `%s`",
				written[0], alone.output, alone.value, written[1], written[2]);
			foreach (index, workers : both)
			{
				for (uint repetition = 0; repetition < 10; repetition++)
				{
					workers.jitter = repetition == 0 ? 0 : 3;
					workers.jitter_seed = (ulong)programs * 7919 + repetition;
					OutsideRun got = run_outside(source, workers);
					assert(got.agrees_with(alone), "%s, %d agents, run %d: %s; one thread: %s", written[0], workers.agents.len, repetition,
						got.describe(), alone.describe());
					runs++;
				}
			}
			programs++;
		};
	}
	// A computation that never ends, written after a print: the print is written; the run stops at its limit.
	String[*] never_ending = {
		`h(say("first"), forever(0), 0)`,
		`Array(say("first") forever(0))`,
		`(say("first"), forever(0))`,
		`length(say("first")) + forever(0)`,
		"x := say(\"first\")\n  forever(0)",
		`h(say("first"), slow(100, "second"), forever(0))`,
	};
	foreach (index, expression : never_ending)
	{
		@pool()
		{
			String source = string::tformat("%smain():\n  %s\nend\n", functions, expression);
			String expected = index == never_ending.len - 1 ? "first\nsecond\n" : "first\n";
			OutsideRun alone = run_outside(source, null, "", 200_000);
			assert(alone.output == expected && alone.outcome == INTERACTION_LIMIT, "%s: %s", expression, alone.describe());
			foreach (workers : both)
			{
				for (uint repetition = 0; repetition < 10; repetition++)
				{
					workers.jitter = repetition == 0 ? 0 : 3;
					workers.jitter_seed = (ulong)programs * 7919 + repetition;
					OutsideRun got = run_outside(source, workers, "", 200_000);
					assert(got.output == expected && got.outcome != NORMAL_FORM, "%s, %d agents, run %d: %s", expression,
						workers.agents.len, repetition, got.describe());
					runs++;
				}
			}
			programs++;
		};
	}
	io::printfn("operations in source order: %d programs, %d runs on 2 and %d agents with random pauses, all as on one thread",
		programs, runs, many.agents.len);
}

// A loop that prints once a turn runs in a net of constant size, on one
// thread; on agents its live nodes stay few.
fn void a_loop_that_prints_runs_in_a_net_of_constant_size() @test
{
	Workers workers;
	workers.init(language_test_agents());
	defer workers.free();
	String printing = "count(0): 0 end\ncount(n):\n  x := Console.print(text(\"line \", n))\n  count(n - 1)\nend\nmain(): count(%d) end";
	uint[2] cells_used;
	foreach (index, count : (long[2]){ 1000, 10_000 })
	{
		@pool()
		{
			Program program;
			defer program.free();
			if (catch program.translate(tmem, string::tformat(printing, count))) unreachable("%s", program.error.describe(tmem));
			foreach (agents : (Workers*[2]){ null, &workers })
			{
				Net net;
				net.init(TEST_RESERVED_CELLS);
				defer net.free();
				net.definitions = &program.definitions;
				encode(&net, program.call_without_arguments(tmem, "main"));
				OutsideRun run = run_net_outside(&program, &net, agents, "", LANGUAGE_TEST_MAX_INTERACTIONS);
				assert(run.outcome == NORMAL_FORM && run.performed == (ulong)count && run.value == "0", "count(%d): %s", count,
					run.describe());
				assert(run.output.ends_with("line 2\nline 1\n"), "count(%d) wrote the wrong lines", count);
				if (!agents) cells_used[index] = net.used;
				if (agents) assert(net.live_node_count() < 100, "%d nodes are live on agents", net.live_node_count());
			}
		};
	}
	assert(cells_used[0] == cells_used[1], "the net grew from %d to %d cells", cells_used[0], cells_used[1]);
}

// An operation that the run command performs under calls that wait for their
// result costs as many rules at any depth (see
// `an_operation_under_waiting_calls_costs_as_much_at_any_depth`), for
// Console.print and for Files.read, whose continuation checks the answer; the
// runs write and give the same on 2 and more agents as on one thread.
fn void an_operation_the_run_command_performs_under_waiting_calls_costs_as_much_at_any_depth() @test
{
	Workers two;
	two.init(2);
	defer two.free();
	Workers many;
	many.init(language_test_agents());
	defer many.free();
	(void)path::mkdir("build/test-files", true);
	String sample_file = "build/test-files/depth_read.txt";
	file::save(sample_file, "sample\n")!!;
	defer (void)file::delete(sample_file);
	String[*] loops = {
		"count(0): 0 end\ncount(n):\n  x := Console.print(n)\n  1 + count(n - 1)\nend\nmain(): count(%d) end",
		"count(0): 0 end\ncount(n):\n  x := Files.read(\"build/test-files/depth_read.txt\")\n  1 + count(n - 1)\nend\nmain(): count(%d) end",
	};
	foreach (loop : loops)
	{
		long[3] counts = { 250, 500, 1000 };
		ulong[3] rules;
		foreach (index, count : counts)
		{
			@pool()
			{
				OutsideRun alone = run_outside(string::tformat(loop, count), null);
				assert(alone.outcome == NORMAL_FORM && alone.performed == (ulong)count && alone.value == string::tformat("%d", count),
					"%s\ncount(%d): %s", loop, count, alone.describe());
				rules[index] = alone.rules;
				if (count == 250)
				{
					foreach (agents : (Workers*[2]){ &two, &many })
					{
						OutsideRun together = run_outside(string::tformat(loop, count), agents);
						assert(together.agrees_with(alone), "%s\non %d agents: %s; on one thread: %s", loop, agents.agents.len,
							together.describe(), alone.describe());
					}
				}
			};
		}
		ulong first = (rules[1] - rules[0]) / 250;
		ulong second = (rules[2] - rules[1]) / 500;
		assert(first == second, "%s\na turn takes %d rules from 250 to 500 calls deep and %d from 500 to 1,000", loop, first, second);
	}
}

// The session writes what an expression prints before its value; an image
// built from a program that prints runs as the program does.
fn void the_session_and_images_perform_console_and_files() @test
{
	Workers workers;
	workers.init(language_test_agents());
	defer workers.free();
	@pool()
	{
		ByteWriter output;
		output.init(mem);
		defer (void)output.destroy();
		ByteReader reader;
		reader.init("typed\n");
		Session session;
		session.init(&workers);
		defer session.free();
		session.outside.output = &output;
		session.outside.input = &reader;
		String[*] lines = { "greet(name): Console.print(text(\"hello \", name)) end", "greet(\"ann\")", "Console.readLine()",
			"Console.print(1 / 0)" };
		String[*] expected = { "defined a method of greet", "\"hello ann\"", "Some(\"typed\")", "" };
		foreach (index, line : lines)
		{
			String said = session.enter(tmem, line);
			if (index == 3)
			{
				assert(said.contains("by zero"), "after `%s`, the session said `%s`", line, said);
				continue;
			}
			assert(said == expected[index], "after `%s`, the session said `%s`, expected `%s`", line, said, expected[index]);
		}
		assert(output.str_view() == "hello ann\n", "the session wrote `%s`", output.str_view());
	};
	(void)path::mkdir(TEST_IMAGES, true);
	@pool()
	{
		String source = string::tformat("%s/printing.mito", TEST_IMAGES);
		String image = string::tformat("%s/printing.mitoimg", TEST_IMAGES);
		String program_text = `
count(0): Console.readLine() end
count(n):
  x := Console.print(text("line ", n))
  count(n - 1)
end
main(): count(3) end
`;
		if (catch file::save(source, program_text)) unreachable("%s cannot be written", source);
		Program built;
		defer built.free();
		if (catch built.translate_file(tmem, source)) unreachable("%s", built.error.describe(tmem));
		if (catch built.write_program_image(image)) unreachable("%s", built.error.describe(tmem));
		OutsideRun from_source = run_outside(program_text, null, "last\n");
		foreach (agents : (Workers*[2]){ null, &workers })
		{
			Program program;
			program.init(tmem);
			defer program.free();
			Net net;
			if (catch problem = load_program_image(&program, &net, image)) unreachable("%s: %s", image, image_problem(problem));
			defer net.free();
			OutsideRun from_image = run_net_outside(&program, &net, agents, "last\n", LANGUAGE_TEST_MAX_INTERACTIONS);
			assert(from_image.agrees_with(from_source) && from_image.output == "line 3\nline 2\nline 1\n"
				&& from_image.value == "Some(\"last\")", "from the image: %s; from source: %s", from_image.describe(),
				from_source.describe());
		}
	};
}

// Step 4.5: Cells.create, Cells.read, Cells.write handled by the outside world
// in source order on 1 thread and on multiple agents, plus CellError handling and pure mocking.
fn void cells_create_read_write_and_handle_errors() @test
{
	Workers workers;
	workers.init(language_test_agents());
	defer workers.free();
	String source = `
type Box: v end
main():
  c1 := Cells.create(10)
  c2 := Cells.create(Box("init"))
  a := Cells.read(c1)
  w1 := Cells.write(c1, a + 32)
  w2 := Cells.write(c2, Box("updated"))
  b := Cells.read(c1)
  box := Cells.read(c2)
  bad := handle Cells.read(Cell(99)):
    CellError.invalidCell(_, reason): reason
  end
  mocked := handle Cells.read(c1):
    Cells.read(_): resume(777)
  end
  (a, b, box.v, bad, mocked)
end
`;
	OutsideRun alone = run_outside(source, null);
	assert(alone.outcome == NORMAL_FORM && alone.value == `(10, 42, "updated", "unknown Cell handle", 777)`,
		"cells alone: %s", alone.describe());
	OutsideRun together = run_outside(source, &workers);
	assert(together.agrees_with(alone), "cells on agents: %s vs %s", together.describe(), alone.describe());
}
