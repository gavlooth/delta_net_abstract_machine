module mito;
import std::io;
import std::os::env;
import std::time::clock;

// Workloads reduced by one thread, by 2 agents and by test_agents() agents;
// every run must end in the same normal form. With MITO_SPEED set, the
// workloads are larger and a table of wall times and rule counts is printed:
//   MITO_SPEED=1 MITO_CORES=<half> scripts/capped.sh c3c test -O3 --test-filter workloads --test-show-output

// The generic functions of the workloads, at these indexes.
const uint FIB = 0;            // fib(n): two calls per call, added
const uint SUM_TO = 1;         // n + (n - 1) + .. + 0, not a tail call
const uint COUNT_DOWN = 2;     // a tail call
const uint SUM_FROM = 3;       // sum_from(a, i, s): the elements of `a` from `i` on, added to `s`
const uint DROP_FUNCTION = 4;  // a tail call through an argument it never uses
const uint DROP_RESULTS = 5;   // a tail call through results it never uses
const uint LOOP = 6;           // loop(n) calls loop(n + 1) and never ends

fn void add_workload_functions(Definitions* definitions)
{
	add_test_types(definitions);
	@pool()
	{
		definitions.add_method(definitions.add_function("fib", 1), { I64_TYPE },
			parse_term(tmem, `λn.[(< n 2) (+ <0 (- n 1)> <0 (- n 2)>) n]`));
		definitions.add_method(definitions.add_function("sum_to", 1), { I64_TYPE },
			parse_term(tmem, `λn.[(= n 0) (+ n <1 (- n 1)>) 0]`));
		definitions.add_method(definitions.add_function("count_down", 1), { I64_TYPE },
			parse_term(tmem, `λn.[(= n 0) <2 (- n 1)> 0]`));
		definitions.add_method(definitions.add_function("sum_from", 3), { ARRAY_TYPE, I64_TYPE, I64_TYPE },
			parse_term(tmem, `λa.λi.λs.[(< i (# a)) s <3 a (+ i 1) (+ s (@ a i))>]`));
		definitions.add_method(definitions.add_function("drop_function", 1), { I64_TYPE },
			parse_term(tmem, `λn.[(= n 0) ((λu.<4 (- n 1)>) (λz.{12:0 z n})) 0]`));
		definitions.add_method(definitions.add_function("drop_results", 1), { I64_TYPE },
			parse_term(tmem, `λn.[(= n 0) ((λa.λb.λc.<5 (- n 1)>) ((λy.y) n) (+ n 1) <2 n>) 0]`));
		definitions.add_method(definitions.add_function("loop", 1), { I64_TYPE }, parse_term(tmem, `λn.<6 (+ n 1)>`));
	};
}

struct Workload
{
	String name;
	String source;
}

// The workloads at `size`: 0 for the tests, 1 for measuring.
fn Workload[] workloads(uint size)
{
	bool large = size > 0;
	uint loop_turns = large ? 1_000_000 : 20_000;
	uint elements = large ? 20_000 : 2_000;
	uint fib = large ? 25 : 15;
	uint two_fibs = large ? 24 : 14;
	uint mapped_fib = large ? 21 : 11;
	DString array;
	array.init(tmem);
	array.append("#[");
	for (uint element = 0; element < elements; element++) array.appendf(" %d", element);
	array.append("]");
	DString mapped;
	mapped.init(tmem);
	mapped.append("#[");
	for (uint element = 0; element < 16; element++) mapped.appendf(" <0 %d>", mapped_fib);
	mapped.append("]");
	Workload[9] list = {
		{ "count_down loop", string::tformat("<2 %d>", loop_turns) },
		{ "loop dropping a function", string::tformat("<4 %d>", loop_turns) },
		{ "loop dropping results", string::tformat("<5 %d>", loop_turns / 2) },
		{ "loop through a function value", string::tformat("(λf.f f %d) (λself.λk.[(= k 0) (self self (- k 1)) 0])", loop_turns) },
		{ "array sum by index", string::tformat("<3 %s 0 0>", array.str_view()) },
		{ "sum_to, not a tail call", string::tformat("<1 %d>", elements) },
		{ "fib", string::tformat("<0 %d>", fib) },
		{ "two independent fibs, added", string::tformat("(+ <0 %d> <0 %d>)", two_fibs, two_fibs) },
		{ "fib mapped over 16 elements", mapped.str_view() },
	};
	Workload[] copy = alloc::new_array(tmem, Workload, list.len);
	copy[..] = list[..];
	return copy;
}

struct Measured
{
	double seconds;   // the shortest of the runs
	ulong rules;
	String normal_form;
	ulong tasks_made; // in the last run
	ulong switches;   // in the last run: times the walker gave the net to the agents
	ulong helped;     // in the last run: tasks agents ran while their walk waited for another
}

// Reduces `source` `runs` times with `workers`, or with one thread when null.
fn Measured measure(String source, Definitions* definitions, Workers* workers, uint runs, ulong max_interactions)
{
	Measured measured = { .seconds = 1e300 };
	for (uint run = 0; run < runs; run++)
	{
		Net net;
		net.init(TEST_RESERVED_CELLS);
		defer net.free();
		net.definitions = definitions;
		encode(&net, parse_term(tmem, source));
		ulong tasks_made = workers ? workers.tasks_made : 0;
		ulong switches = workers ? workers.switches : 0;
		ulong helped = workers ? workers.tasks_run_while_waiting : 0;
		Clock started = clock::now();
		Reduction reduction;
		if (workers)
		{
			workers.max_seconds = 120;
			reduction = normalize_together(&net, workers, max_interactions, TEST_MAX_CELLS, null);
		}
		else
		{
			reduction = normalize(&net, max_interactions, TEST_MAX_CELLS);
		}
		double seconds = started.to_now().to_sec();
		assert(reduction.outcome == NORMAL_FORM, "%s stopped: %s", source[:min(source.len, 60)], reduction.outcome);
		assert(net.every_wire_is_mutual() && net.stored_array_references_match(), "%s left a wrong net", source[:min(source.len, 60)]);
		measured.seconds = min(measured.seconds, seconds);
		measured.rules = reduction.total();
		measured.normal_form = readback(tmem, &net).to_string(tmem);
		if (workers)
		{
			measured.tasks_made = workers.tasks_made - tasks_made;
			measured.switches = workers.switches - switches;
			measured.helped = workers.tasks_run_while_waiting - helped;
		}
	}
	return measured;
}

fn void workloads_reduce_alike_on_several_agents() @test
{
	bool speed = @ok(env::tget_var("MITO_SPEED"));
	uint runs = speed ? 3 : 1;
	Definitions definitions;
	definitions.init();
	defer definitions.free();
	add_workload_functions(&definitions);
	// One agent kept on the locked path shows what the locks cost.
	Workers one;
	one.init(1);
	defer one.free();
	one.always_shared = true;
	// One agent on its own works alone throughout: what the parallel path costs without locks.
	Workers lone;
	lone.init(1);
	defer lone.free();
	Workers two;
	two.init(2);
	defer two.free();
	Workers many;
	many.init(test_agents());
	defer many.free();
	if (speed)
	{
		io::printfn("\n%-32s %9s %9s %9s %9s %9s %11s %7s %7s %8s %8s %9s %9s", "workload", "1 thread", "1 locked", "1 agent", "2 agents",
			string::tformat("%d agents", many.agents.len), "rules", "2 / 1", string::tformat("%d / 1", many.agents.len),
			"tasks", "switches", "2 helped", string::tformat("%d helped", many.agents.len));
	}
	@pool()
	{
		foreach (workload : workloads(speed ? 1 : 0))
		{
			Measured alone = measure(workload.source, &definitions, null, runs, ulong::max);
			ulong limit = 4 * alone.rules + 100_000;
			Measured with_one = measure(workload.source, &definitions, &one, runs, limit);
			Measured with_lone = measure(workload.source, &definitions, &lone, runs, limit);
			Measured with_two = measure(workload.source, &definitions, &two, runs, limit);
			Measured with_many = measure(workload.source, &definitions, &many, runs, limit);
			assert(with_one.normal_form == alone.normal_form && with_lone.normal_form == alone.normal_form
				&& with_two.normal_form == alone.normal_form && with_many.normal_form == alone.normal_form,
				"%s: the normal forms differ", workload.name);
			assert(with_one.rules == alone.rules && with_lone.rules == alone.rules, "%s: one agent applied %d and %d rules, one thread %d",
				workload.name, with_one.rules, with_lone.rules, alone.rules);
			if (!speed) continue;
			io::printfn("%-32s %9.4f %9.4f %9.4f %9.4f %9.4f %11d %7.4f %7.4f %8d %8d %9d %9d", workload.name, alone.seconds, with_one.seconds,
				with_lone.seconds, with_two.seconds, with_many.seconds, alone.rules, (double)with_two.rules / alone.rules,
				(double)with_many.rules / alone.rules, with_many.tasks_made, with_many.switches, with_two.helped, with_many.helped);
		}
	};
}
