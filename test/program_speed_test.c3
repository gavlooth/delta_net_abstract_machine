module mito;
import std::io;
import std::io::file;
import std::os::env;
import std::time::clock;

// Mito programs reduced by one thread and by 2 and 4 agents. With MITO_SPEED
// set, a table of rules, seconds, tasks and switches is printed:
//   MITO_SPEED=1 MITO_CORES=4 scripts/capped.sh c3c test -O3 --test-filter programs_by_speed --test-show-output

struct SpeedProgram @private
{
	String name;
	String source;
}

// The source of test/programs/`name`.mito, with its main() replaced by `main` when it is not empty.
fn String test_program_source(String name, String main = "") @private
{
	char[]? read = file::load(tmem, string::tformat("test/programs/%s.mito", name));
	if (catch read) unreachable("%s cannot be read", name);
	String source = (String)read;
	if (main.len == 0) return source;
	usz at = (usz)source.index_of("\nmain():")!!;
	return string::tformat("%s\n%s\n", source[:at], main);
}

fn SpeedProgram[] speed_programs() @private
{
	String numbers = `
numbers(0, seed): Empty end
numbers(n, seed): Link(seed mod 1000, numbers(n - 1, (seed * 1103515245 + 12345) mod 2147483648)) end
ordered(Empty): True end
ordered(Link(only, Empty)): True end
ordered(Link(a, Link(b, rest))): a <= b and ordered(Link(b, rest)) end
`;
	SpeedProgram[*] list = {
		{ "queens 6", test_program_source("queens") },
		{ "queens 8", test_program_source("queens").treplace("place(6, 0, Empty)", "place(8, 0, Empty)") },
		{ "merge sort 3000", test_program_source("merge_sort", string::tformat("%s\nmain():\n  sorted := sort(numbers(3000, 42))\n"
			"  (ordered(sorted), sum(sorted))\nend", numbers)) },
		{ "sieve 200", test_program_source("sieve") },
		{ "sieve 2000", test_program_source("sieve").treplace("range(2, 200)", "range(2, 2000)") },
		{ "fib 22", "fib(n):\n  match n < 2:\n    True: n\n    _: fib(n - 1) + fib(n - 2)\n  end\nend\nmain(): fib(22) end\n" },
		// One operation a turn under a handler with a state: rules / 100,000 is the cost of a sequential perform.
		{ "handled loop 100k", counting_source(100_000) },
	};
	SpeedProgram[] copy = alloc::new_array(tmem, SpeedProgram, list.len);
	copy[..] = list[..];
	return copy;
}

// main() of `program` reduced `runs` times with `workers`, or with one thread when null.
fn Measured measure_program(Program* program, Workers* workers, uint runs) @private
{
	Measured measured = { .seconds = 1e300 };
	for (uint run = 0; run < runs; run++)
	{
		Net net;
		net.init(TEST_RESERVED_CELLS);
		defer net.free();
		net.definitions = &program.definitions;
		encode(&net, program.call_without_arguments(tmem, "main"));
		ulong tasks_made = workers ? workers.tasks_made : 0;
		ulong switches = workers ? workers.switches : 0;
		Clock started = clock::now();
		Reduction reduction;
		if (workers)
		{
			workers.max_seconds = 300;
			reduction = normalize_together(&net, workers, ulong::max, PROGRAM_MAX_CELLS, null);
		}
		else
		{
			reduction = normalize(&net, ulong::max, PROGRAM_MAX_CELLS);
		}
		double seconds = started.to_now().to_sec();
		assert(reduction.outcome == NORMAL_FORM, "stopped: %s", reduction.outcome);
		measured.seconds = min(measured.seconds, seconds);
		measured.rules = reduction.total();
		measured.normal_form = value_text(program, readback(tmem, &net));
		if (workers)
		{
			measured.tasks_made = workers.tasks_made - tasks_made;
			measured.switches = workers.switches - switches;
		}
	}
	return measured;
}

fn void programs_by_speed() @test
{
	if (!@ok(env::tget_var("MITO_SPEED"))) return;
	Workers two;
	two.init(2);
	defer two.free();
	Workers four;
	four.init(4);
	defer four.free();
	io::printfn("\n%-18s %11s %9s %9s %9s %7s %7s %7s %7s %9s %9s", "program", "rules", "1 thread", "2 agents", "4 agents",
		"2 / 1", "4 / 1", "speedup", "tasks 4", "switch 4", "value");
	@pool()
	{
		foreach (speed : speed_programs())
		{
			Program program;
			defer program.free();
			if (catch program.translate(tmem, speed.source)) unreachable("%s: %s", speed.name, program.error.describe(tmem));
			Measured alone = measure_program(&program, null, 3);
			Measured with_two = measure_program(&program, &two, 3);
			Measured with_four = measure_program(&program, &four, 3);
			assert(with_two.normal_form == alone.normal_form && with_four.normal_form == alone.normal_form, "%s: the values differ",
				speed.name);
			io::printfn("%-18s %11d %9.4f %9.4f %9.4f %7.4f %7.4f %7.2f %7d %9d %9s", speed.name, alone.rules, alone.seconds,
				with_two.seconds, with_four.seconds, (double)with_two.rules / alone.rules, (double)with_four.rules / alone.rules,
				alone.seconds / with_four.seconds, with_four.tasks_made, with_four.switches,
				alone.normal_form[:min(alone.normal_form.len, 20)]);
		}
	};
}
