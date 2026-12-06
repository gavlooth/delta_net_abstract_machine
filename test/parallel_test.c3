module mito;
import std::io;
import std::os::env;
import std::collections::list;
import std::time::clock;

// The most agents a test runs: MITO_CORES of scripts/capped.sh, which is at
// most half of this machine's cores, and at least 2.
fn uint test_agents()
{
	String? cores = env::tget_var("MITO_CORES");
	if (catch cores) return 2;
	uint? count = cores.to_uint();
	if (catch count) return 2;
	return max(count, 2u);
}

// Limits of every reduction on several agents in the tests: interactions are
// given per call, cells are TEST_MAX_CELLS, and wall time is this many seconds.
const double TEST_MAX_SECONDS = 20.0;

// The wall-time limit of tests whose reductions are long (the one-agent parity
// test, whose terms may be slow to the interaction limit, and loops of 100 000
// turns): longer, and longer still with the thread sanitizer, which runs the
// locked path about ten times slower.
const double LONG_RUN_MAX_SECONDS = env::THREAD_SANITIZER ??? 10 * 60.0 : 60.0;

// The nets of these tests reserve room for this many cells, twice
// TEST_MAX_CELLS, so that the words and visit tables beside them stay small.
const uint TEST_RESERVED_CELLS = 2 * TEST_MAX_CELLS;

// What is left in a net after its reduction, besides the normal form.
struct LeftOver
{
	uint live_nodes;
	uint arrays_in_use;
}

// Reduces `term` on the agents of `workers`, or on this thread alone when
// `workers` is null, and returns the term read back (`readback_result`: the
// normal form, or the call that ended the run), or null when a limit
// stopped the reduction. Either way every wire must be mutual and the stored
// arrays' counts must equal the references in the net. `left_over` gets the
// live nodes and stored arrays left. The agents stop after `max_seconds`.
fn Term* reduce_together(Allocator allocator, Term* term, Reduction* reduction, ulong max_interactions, Workers* workers,
	Definitions* definitions = null, LeftOver* left_over = null, Jit* jit = null, double max_seconds = TEST_MAX_SECONDS)
{
	Net net;
	net.init(TEST_RESERVED_CELLS);
	defer net.free();
	net.definitions = definitions;
	encode(&net, term);
	uint agents = workers ? (uint)workers.agents.len : 1;
	if (workers)
	{
		workers.max_seconds = max_seconds;
		*reduction = normalize_together(&net, workers, max_interactions, TEST_MAX_CELLS, jit);
	}
	else
	{
		*reduction = normalize(&net, max_interactions, TEST_MAX_CELLS, jit);
	}
	String source = term.to_string(tmem);
	assert(net.every_wire_is_mutual(), "%d agents left a one-sided wire reducing %s", agents, source);
	assert(net.stored_array_references_match(), "%d agents left wrong stored array counts reducing %s", agents, source);
	assert(net.free_lists_match_their_counts(), "%d agents left wrong free list counts reducing %s", agents, source);
	if (left_over) *left_over = { net.live_node_count(), net.arrays.arrays_in_use };
	if (reduction.outcome != NORMAL_FORM && reduction.outcome != ENDED_AT_A_CALL) return null;
	Term* result = readback_result(allocator, &net, reduction);
	assert(result != null, "%d agents left a net that is not canonical reducing %s", agents, source);
	return result;
}

// A random term of `contents` for `seed`, with its program when it has calls,
// and its normal form by substitution, or null when it has none within the limits.
struct DrawnTerm
{
	Term* term;
	Term* normal_form;
	ulong beta_steps;
}

fn DrawnTerm draw_term(uint seed, Contents contents, Definitions* definitions)
{
	List{Term*} bodies;
	bodies.init(tmem);
	RandomTerms random = { .allocator = tmem, .state = seed, .contents = contents };
	if (contents == CALLS) random.program(definitions, &bodies);
	Term* term = random.term(4 + random.below(22), 0);
	ReferenceReduction reference = reduce_by_substitution(tmem, term, 400, 100_000, definitions, bodies.array_view());
	return { term, reference.normal_form, reference.beta_steps };
}

// One run through the locked code of several agents with a single agent
// applies the same rules, as often, and ends in the same net, as one thread
// does. The walker is kept from working alone, which would be the one-thread
// code itself.
fn void one_agent_on_the_parallel_path_applies_the_same_rules_as_one_thread() @test
{
	Workers workers;
	workers.init(1);
	defer workers.free();
	workers.always_shared = true;
	uint compared = 0;
	uint stopped_by_time = 0;
	uint seeds = seeds_per_family(6000);
	for (uint seed = 1; seed <= seeds; seed++)
	{
		switch (compare_one_agent_with_one_thread(seed, &workers))
		{
			case NORMAL_FORMS_AGREE: compared++;
			case AGENT_STOPPED_BY_TIME: stopped_by_time++;
			case RULES_AGREE: break;
		}
	}
	io::printfn("one agent: %d of %d terms reached the same normal form with the same rules; %d stopped by the agents' time limit, not compared",
		compared, seeds, stopped_by_time);
	assert(compared > seeds * 2 / 3, "Only %d terms reached a normal form", compared);
}

enum ParityResult @private
{
	NORMAL_FORMS_AGREE,     // same rules, as often, and the same normal form
	RULES_AGREE,            // same rules up to another limit, or the size limit on both
	AGENT_STOPPED_BY_TIME,  // the agent's run met its time limit where one thread met the interaction limit
}

fn ParityResult compare_one_agent_with_one_thread(uint seed, Workers* workers) @private
{
	@pool()
	{
		Definitions definitions;
		definitions.init();
		defer definitions.free();
		DrawnTerm drawn = draw_term(seed, Contents::from_ordinal(seed % Contents::values.len), &definitions);
		Reduction alone;
		Term* expected = reduce_together(tmem, drawn.term, &alone, 20_000, null, &definitions);
		Reduction together;
		Term* got = reduce_together(tmem, drawn.term, &together, 20_000, workers, &definitions, max_seconds: LONG_RUN_MAX_SECONDS);
		String source = drawn.term.to_string(tmem);
		// One thread has no time limit; the agents have one, so a slow term may
		// stop them first. Such a seed is counted, not compared.
		if (together.outcome == TIME_LIMIT && alone.outcome == INTERACTION_LIMIT) return AGENT_STOPPED_BY_TIME;
		assert(together.outcome == alone.outcome, "seed %d: %s: outcomes differ", seed, source);
		// Agents take cells in stretches of 1024, so the size limit stops them
		// at another rule than one thread; up to any other end the rules agree.
		if (alone.outcome == SIZE_LIMIT) return RULES_AGREE;
		foreach (rule : Rule::values)
		{
			assert(together.applied[rule.ordinal] == alone.applied[rule.ordinal], "seed %d: %s: %s ran %d times on one agent, %d on one thread",
				seed, source, rule, together.applied[rule.ordinal], alone.applied[rule.ordinal]);
		}
		if (expected == null) return RULES_AGREE;
		assert(got != null && got.equals(expected), "seed %d: %s: normal forms differ", seed, source);
		return NORMAL_FORMS_AGREE;
	};
}

// How the reductions on several agents of one family of random terms went.
struct TogetherCounts
{
	uint compared;          // terms with a normal form by substitution
	uint runs;              // reductions on several agents, all of which matched it
	ulong rules_alone;      // rules one thread applied to those terms, once per run
	ulong rules_together;   // rules the agents applied in those runs
	ulong more_betas;       // runs that took more beta reductions than normal order
	ulong tasks_run;        // tasks that workers took
	ulong tasks_run_while_waiting; // tasks that agents ran while their walk waited for another
	ulong rules_by_workers;
	uint terms_with_updates;  // compared terms that hold an update
	ulong[UPDATE_RULES.len] update_rules;  // applied in the runs on several agents, each of UPDATE_RULES
}

// The substitution reducer's normal form of the term of `seed`, then one
// thread's reduction, then `repetitions` reductions on every Workers of
// `workers_list`, the first without and the others with random pauses that
// change how the agents interleave; the last run of each also finishes with
// the compiled rules of `jit`. Every run must end in the same normal form,
// with as many live nodes and stored arrays left as one thread leaves.
fn void compare_together(uint seed, Contents contents, Workers*[] workers_list, uint repetitions, Jit* jit,
	TogetherCounts* counts) @private
{
	@pool()
	{
		Definitions definitions;
		definitions.init();
		defer definitions.free();
		DrawnTerm drawn = draw_term(seed, contents, &definitions);
		if (!drawn.normal_form) return;
		Reduction alone;
		LeftOver alone_left;
		Term* expected = reduce_together(tmem, drawn.term, &alone, 20_000, null, &definitions, &alone_left);
		String source = drawn.term.to_string(tmem);
		assert(expected != null && expected.equals(drawn.normal_form), "seed %d: %s: one thread disagrees", seed, source);
		counts.compared++;
		if (holds_kind(drawn.term, UPDATE)) counts.terms_with_updates++;
		foreach (workers : workers_list)
		{
			for (uint repetition = 0; repetition < repetitions; repetition++)
			{
				workers.jitter = repetition == 0 ? 0 : 3;
				workers.jitter_seed = (ulong)seed * 7919 + repetition;
				Reduction together;
				LeftOver left;
				Jit* compiled = repetition + 1 == repetitions ? jit : null;
				Term* got = reduce_together(tmem, drawn.term, &together, 4 * alone.total() + 10_000, workers, &definitions,
					&left, compiled);
				uint agents = (uint)workers.agents.len;
				assert(got != null, "seed %d, %d agents, run %d: %s stopped: %s", seed, agents, repetition, source, together.outcome);
				assert(got.equals(drawn.normal_form), "seed %d, %d agents, run %d: %s reduced to %s, expected %s", seed,
					agents, repetition, source, got.to_string(tmem), drawn.normal_form.to_string(tmem));
				assert(left.live_nodes == alone_left.live_nodes && left.arrays_in_use == alone_left.arrays_in_use,
					"seed %d, %d agents, run %d: %s left %d nodes and %d stored arrays, one thread %d and %d", seed, agents,
					repetition, source, left.live_nodes, left.arrays_in_use, alone_left.live_nodes, alone_left.arrays_in_use);
				counts.runs++;
				counts.rules_alone += alone.total();
				counts.rules_together += together.total();
				if (together.applied[Rule.FAN_ANNIHILATION.ordinal] > drawn.beta_steps) counts.more_betas++;
				foreach (rule_index, rule : UPDATE_RULES) counts.update_rules[rule_index] += together.applied[rule.ordinal];
			}
		}
	};
}

fn void report_together(String family, TogetherCounts counts)
{
	io::printfn("%s: %d terms, %d runs agreed, rules on several agents / one thread = %.4f, runs with more betas than normal order: %d, tasks taken by workers: %d, run while waiting: %d, rules by workers: %d",
		family, counts.compared, counts.runs, (double)counts.rules_together / (double)max(counts.rules_alone, 1ul),
		counts.more_betas, counts.tasks_run, counts.tasks_run_while_waiting, counts.rules_by_workers);
	if (counts.terms_with_updates > 0)
	{
		io::printfn("  %d terms hold an update; on several agents: %s", counts.terms_with_updates, describe_update_rules(counts.update_rules[..]));
	}
}

// Seeds per family in the comparisons below; each is reduced by one thread and
// several times on several agents. MITO_SEEDS sets fewer, and MITO_FIRST_SEED
// where they start (default 1, counted from 10 001 in the interleavings test),
// so that a slow build such as the thread sanitizer's can cover every seed in
// several processes.
fn uint seeds_per_family(uint seeds)
{
	String? set = env::tget_var("MITO_SEEDS");
	if (catch set) return seeds;
	uint? count = set.to_uint();
	if (catch count) return seeds;
	return min(count, seeds);
}

fn uint first_seed()
{
	String? set = env::tget_var("MITO_FIRST_SEED");
	if (catch set) return 1;
	uint? first = set.to_uint();
	if (catch first) return 1;
	return max(first, 1u);
}

// A replicator copied into the body of an abstraction whose variable is unused
// stays unpaired, and then merges. On agents, the eraser of the variable may
// still wait in front of a copy of the abstraction when another agent copies
// that copy again (`variable_is_erased`); before that was counted, seed 1415's
// term of the numbers family (the first below) ended with one more replicator
// than one thread in about 2 runs in 100. The others copy the abstraction
// through two or three levels of sharing, or make its variable unused only by
// a later rule. On 2 and several agents, with and without random pauses, every
// run ends in one thread's normal form with as many live nodes.
fn void copies_of_an_abstraction_with_an_unused_variable_leave_as_many_nodes_on_agents_as_on_one_thread() @test
{
	String[7] sources = {
		`(λa.(* ((λb.b) a a) a) 2) (/ (λa.λb.λc.λd.(+ a b)) (- p ((λa.a) (λa.q))))`,
		`(λa.(* ((λb.b) a a) a) 2) ((λe.(/ e (- p e))) ((λa.a) (λa.q)))`,
		`(λa.(* ((λb.b) a a) a) 2) ((λe.(/ (λa.λb.e) (- e e))) ((λf.(- f f)) ((λa.a) (λa.q))))`,
		`(λa.(* ((λb.b) a a) a) 2) ((λe.(/ e (- e (λa.λb.e)))) ((λf.(- f (- p f))) ((λa.a) (λa.q))))`,
		`(λa.(* ((λb.b) a a) a) 2) (/ (λa.λb.λc.λd.(+ a b)) (- p ((λa.a) (λa.((λz.q) a)))))`,
		`(λa.(* ((λb.b) a a) a) 2) ((λe.(/ e (- p e))) ((λa.a) (λa.((λz.q) a))))`,
		`(λa.(* ((λb.b) a a) a) 2) ((λe.(/ e (- p e))) ((λa.a) (λa.((λz.λy.q) a a))))`,
	};
	Workers two;
	two.init(2);
	defer two.free();
	two.publish_after_rules = 0;
	Workers many;
	many.init(test_agents());
	defer many.free();
	many.publish_after_rules = 0;
	Workers*[2] both = { &two, &many };
	Clock started = clock::now();
	uint runs = 0;
	foreach (source : sources)
	{
		@pool()
		{
			Term* term = parse_term(tmem, source);
			Reduction alone;
			LeftOver alone_left;
			Term* expected = reduce_together(tmem, term, &alone, 1_000_000, null, null, &alone_left);
			assert(expected != null, "%s: one thread gave no normal form", source);
			foreach (workers : both)
			{
				// At most 200 runs with and 200 without pauses, and at most 120 seconds for the whole test.
				for (uint run = 0; run < 400 && started.to_now().to_sec() < 120; run++)
				{
					workers.jitter = run % 2 == 0 ? 0 : 3;
					workers.jitter_seed = (ulong)run * 7919 + 1415;
					Reduction together;
					LeftOver left;
					Term* got = reduce_together(tmem, term, &together, 4 * alone.total() + 10_000, workers, null, &left);
					assert(got != null && got.equals(expected), "%s, %d agents, run %d: another result", source, workers.agents.len, run);
					assert(left.live_nodes == alone_left.live_nodes, "%s, %d agents, run %d: %d live nodes, one thread %d", source,
						workers.agents.len, run, left.live_nodes, alone_left.live_nodes);
					runs++;
				}
			}
		};
	}
	io::printfn("copies of abstractions with unused variables: %d terms, %d runs on 2 and %d agents, as many live nodes as one thread",
		sources.len, runs, many.agents.len);
	assert(runs >= sources.len * 2 * 400, "Only %d runs within the time limit", runs);
}

fn void random_terms_reduce_alike_on_several_agents() @test
{
	// Two agents publish every task as it is made, as many as possible for
	// workers to take; the others publish theirs once the walk has not got to
	// them for a while (Workers.publish_after_rules), as reductions do.
	Workers two;
	two.init(2);
	defer two.free();
	two.publish_after_rules = 0;
	Workers many;
	many.init(test_agents());
	defer many.free();
	Jit jit;
	assert(jit.init(1), "MIR could not be set up");
	defer jit.free();
	Workers*[2] both = { &two, &many };
	Contents[7] families = { ONLY_LAMBDA, NUMBERS, NUMBERS_AND_CONSTRUCTORS, CALLS, ARRAYS, F64_NUMBERS, TEXTS };
	String[7] names = { "lambda", "numbers", "constructors", "programs", "arrays", "f64 numbers", "texts" };
	uint seeds = seeds_per_family(4000);
	uint first = first_seed();
	foreach (index, contents : families)
	{
		TogetherCounts counts;
		foreach (workers : both)
		{
			workers.tasks_run = 0;
			workers.tasks_run_while_waiting = 0;
			workers.rules_by_workers = 0;
		}
		for (uint seed = first; seed < first + seeds; seed++) compare_together(seed, contents, both[..], 3, &jit, &counts);
		foreach (workers : both)
		{
			counts.tasks_run += workers.tasks_run;
			counts.tasks_run_while_waiting += workers.tasks_run_while_waiting;
			counts.rules_by_workers += workers.rules_by_workers;
		}
		report_together(names[index], counts);
		assert(counts.compared > seeds / 2, "Only %d terms had a normal form", counts.compared);
		// Pure lambda terms have no operands for workers to take; few seeds may give few tasks.
		if (contents != ONLY_LAMBDA && seeds >= 1000) assert(counts.tasks_run > 100 && counts.rules_by_workers > 100, "Workers took part too little");
	}
}

// The same comparison with ten runs per term on test_agents() agents, nine of
// them with random pauses, each run with its own seed for the pauses, for the
// families that give workers operands to take. The walker works alone whenever
// no task is active, so these runs also switch back and forth often.
fn void random_terms_reduce_alike_in_many_interleavings() @test
{
	Workers many;
	many.init(test_agents());
	defer many.free();
	many.switch_eagerly = true;
	many.publish_after_rules = 0;
	Workers*[1] just_many = { &many };
	Contents[6] families = { NUMBERS, NUMBERS_AND_CONSTRUCTORS, CALLS, ARRAYS, F64_NUMBERS, TEXTS };
	String[6] names = { "numbers, 10 runs", "constructors, 10 runs", "programs, 10 runs", "arrays, 10 runs", "f64 numbers, 10 runs",
		"texts, 10 runs" };
	uint seeds = seeds_per_family(1000);
	uint first = 10_000 + first_seed();
	foreach (index, contents : families)
	{
		TogetherCounts counts;
		many.tasks_run = 0;
		many.tasks_run_while_waiting = 0;
		many.rules_by_workers = 0;
		ulong switches = many.switches;
		for (uint seed = first; seed < first + seeds; seed++) compare_together(seed, contents, just_many[..], 10, null, &counts);
		counts.tasks_run = many.tasks_run;
		counts.tasks_run_while_waiting = many.tasks_run_while_waiting;
		counts.rules_by_workers = many.rules_by_workers;
		report_together(names[index], counts);
		io::printfn("  the walker gave the net to the agents %d times", many.switches - switches);
		if (seeds >= 1000) assert(counts.tasks_run > 100, "Workers took part too little");
	}
}

// Within one reduction the walker makes a task, waits for it, works alone once
// no task is active, and makes a task again, many times: every turn of a loop
// adds two calls of fib as a task. Ten runs per loop length, nine with random
// pauses, each checked against the substitution reducer.
fn void the_walker_switches_between_working_alone_and_sharing_the_net() @test
{
	Workers many;
	many.init(test_agents());
	defer many.free();
	many.switch_eagerly = true;
	Definitions definitions;
	definitions.init();
	defer definitions.free();
	@pool()
	{
		List{Term*} bodies;
		bodies.init(tmem);
		Term* fib = parse_term(tmem, `λn.[(< n 2) (+ <0 (- n 1)> <0 (- n 2)>) n]`);
		definitions.add_method(definitions.add_function("fib", 1), { I64_TYPE }, fib);
		bodies.push(fib);
		Term* turns = parse_term(tmem, `λn.λs.[(= n 0) <1 (- n 1) (+ s (+ <0 6> <0 5>))> s]`);
		definitions.add_method(definitions.add_function("turns", 2), { I64_TYPE, I64_TYPE }, turns);
		bodies.push(turns);
		uint[3] lengths = { 1, 7, 40 };
		foreach (length : lengths)
		{
			Term* term = parse_term(tmem, string::tformat("<1 %d 0>", length));
			ReferenceReduction reference = reduce_by_substitution(tmem, term, 100_000, 10_000_000, &definitions, bodies.array_view());
			assert(reference.normal_form != null && reference.normal_form.to_string(tmem) == string::tformat("%d", 13 * length));
			ulong switches = many.switches;
			for (uint repetition = 0; repetition < 10; repetition++)
			{
				many.jitter = repetition == 0 ? 0 : 3;
				many.jitter_seed = (ulong)length * 7919 + repetition;
				Reduction reduction;
				Term* got = reduce_together(tmem, term, &reduction, 10_000_000, &many, &definitions);
				assert(got != null && got.equals(reference.normal_form), "%d turns, run %d: %s", length, repetition,
					got ? got.to_string(tmem) : "stopped");
			}
			io::printfn("%d turns: the walker gave the net to the agents %d times in 10 runs", length, many.switches - switches);
			assert(many.switches - switches >= 10 * (ulong)length, "%d turns: the walker gave the net back only %d times in 10 runs",
				length, many.switches - switches);
		}
	};
}

// Terms whose normal form one thread reaches although a discarded part has
// none: the walker never waits for work nobody needs, so several agents reach
// it too. Some discarded parts are inside operands that workers take.
fn void discarded_parts_without_normal_form_do_not_keep_several_agents_from_finishing() @test
{
	Definitions definitions;
	definitions.init();
	defer definitions.free();
	add_workload_functions(&definitions);
	Workers many;
	many.init(test_agents());
	defer many.free();
	String omega = `((λx.x x) (λx.x x))`;
	String[] sources = {
		string::tformat("(λx.7) %s", omega),
		string::tformat("(+ 1 ((λx.3) %s))", omega),
		string::tformat("(+ ((λx.3) %s) ((λy.4) <6 0>))", omega),
		string::tformat("<2 ((λx.50) %s)>", omega),
		string::tformat("[(< 1 2) %s 5]", omega),
		string::tformat("(+ <0 12> [(< 1 2) <6 0> <0 11>])"),
		string::tformat("#[<0 10> ((λx.λy.y) <6 1> 4) ((λx.<0 9>) %s)]", omega),
		string::tformat("(λf.(+ (f 1) (f 2))) (λn.(* n ((λd.10) <6 n>)))"),
	};
	String[] expected = { "7", "4", "7", "0", "5", "233", "#[7: 55 4 34]", "30" };
	foreach (index, source : sources)
	{
		@pool()
		{
			for (uint repetition = 0; repetition < 20; repetition++)
			{
				many.jitter = repetition == 0 ? 0 : 3;
				many.jitter_seed = repetition;
				Reduction reduction;
				Term* got = reduce_together(tmem, parse_term(tmem, source), &reduction, 10_000_000, &many, &definitions);
				assert(got != null, "%s stopped: %s", source, reduction.outcome);
				assert(got.to_string(tmem) == expected[index], "%s reduced to %s", source, got.to_string(tmem));
			}
		};
	}
}

// An update writes a stored array where it is only when its reference is the
// only one. Here other agents sum a shared array while one agent rewrites it
// 640 times, after a wait of a few to a few thousand rules; the first rewrite
// copies the array when a sum still holds it, and writes it in place when both
// sums have dropped it meanwhile. Every run, on 2 and on several agents with
// random pauses, gives what one thread gives: no sum ever sees a rewritten
// element.
fn void updates_on_agents_never_change_an_array_another_agent_reads() @test
{
	Definitions definitions;
	definitions.init();
	defer definitions.free();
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
	@pool()
	{
		definitions.add_method(definitions.add_function("sum_from", 3), { ARRAY_TYPE, I64_TYPE, I64_TYPE },
			parse_term(tmem, `λa.λi.λs.[(< i (# a)) s <0 a (+ i 1) (+ s (@ a i))>]`));
		definitions.add_method(definitions.add_function("rewrite", 2), { ARRAY_TYPE, I64_TYPE },
			parse_term(tmem, `λa.λn.[(= n 0) <1 (! a (% n 64) (+ n 1000)) (- n 1)> a]`));
		definitions.add_method(definitions.add_function("three", 3), { ANY_TYPE, ANY_TYPE, ANY_TYPE },
			parse_term(tmem, `λx.λy.λz.{12:0 x {12:0 y z}}`));
		definitions.add_method(definitions.add_function("wait", 2), { I64_TYPE, I64_TYPE },
			parse_term(tmem, `λn.λk.[(= k 0) <3 n (- k 1)> n]`));
		DString array;
		array.init(tmem);
		DString rewritten;
		rewritten.init(tmem);
		array.append("#[");
		rewritten.append("#[7: 1064");
		for (uint element = 0; element < 64; element++) array.appendf(" %d", element);
		for (uint element = 1; element < 64; element++) rewritten.appendf(" %d", 1000 + element);
		array.append("]");
		rewritten.append("]");
		String[2] orders = { "(λa.<2 <0 a 0 0> <1 a <3 640 %d>> <0 a 0 0>>) %s", "(λa.<2 <1 a <3 640 %d>> <0 a 0 0> <0 a 0 0>>) %s" };
		String[2] expected = {
			string::tformat("{12:0 2016 {12:0 %s 2016}}", rewritten.str_view()),
			string::tformat("{12:0 %s {12:0 2016 2016}}", rewritten.str_view()),
		};
		uint[5] waits = { 0, 30, 100, 300, 1000 };
		uint runs = 0;
		uint copied = 0;
		foreach (index, order : orders)
		{
			foreach (wait : waits)
			{
				Term* term = parse_term(tmem, string::format(tmem, order, wait, array.str_view()));
				Reduction alone;
				Term* reached = reduce_together(tmem, term, &alone, 1_000_000, null, &definitions);
				assert(reached != null && reached.to_string(tmem) == expected[index], "one thread gave %s",
					reached ? reached.to_string(tmem) : "nothing");
				foreach (workers : both)
				{
					for (uint repetition = 0; repetition < 10; repetition++)
					{
						workers.jitter = repetition == 0 ? 0 : 3;
						workers.jitter_seed = (ulong)wait * 7919 + repetition;
						Reduction together;
						Term* got = reduce_together(tmem, term, &together, 4 * alone.total() + 10_000, workers, &definitions);
						assert(got != null && got.to_string(tmem) == expected[index], "%d agents, wait %d, run %d of order %d: %s",
							workers.agents.len, wait, repetition, index, got ? got.to_string(tmem) : "stopped");
						ulong copies = together.applied[Rule.STORED_ARRAY_COPIED_FOR_UPDATE.ordinal];
						ulong written = together.applied[Rule.STORED_ELEMENT_WRITTEN.ordinal];
						assert(copies <= 1 && copies + written == 640, "%d copies and %d words written in place", copies, written);
						copied += (uint)copies;
						runs++;
					}
				}
			}
		}
		// Without a wait the sums still hold the array; after the longest, they have dropped it.
		assert(copied > 0 && copied < runs, "%d of %d runs copied the array first", copied, runs);
		io::printfn("updates on agents: %d runs on 2 and %d agents agreed with one thread; %d copied the array first, %d wrote it in place",
			runs, many.agents.len, copied, runs - copied);
	};
}

// A term without normal form, whose operands both loop, stops at each limit
// with every agent stopped and a consistent net.
fn void several_agents_stop_at_the_interaction_and_time_limits() @test
{
	Definitions definitions;
	definitions.init();
	defer definitions.free();
	add_workload_functions(&definitions);
	Workers many;
	many.init(test_agents());
	defer many.free();
	@pool()
	{
		Term* term = parse_term(tmem, `(+ <6 0> (* <6 1> <6 2>))`);
		Reduction reduction;
		assert(reduce_together(tmem, term, &reduction, 200_000, &many, &definitions) == null);
		assert(reduction.outcome == INTERACTION_LIMIT, "Stopped by %s", reduction.outcome);
		assert(reduction.total() <= 200_000 + BUDGET_BATCH * many.agents.len, "%d rules ran", reduction.total());
		Net net;
		net.init(TEST_RESERVED_CELLS);
		defer net.free();
		net.definitions = &definitions;
		encode(&net, term);
		many.max_seconds = 0.3;
		reduction = normalize_together(&net, &many, ulong::max, TEST_MAX_CELLS, null);
		assert(reduction.outcome == TIME_LIMIT, "Stopped by %s", reduction.outcome);
		assert(net.every_wire_is_mutual() && net.stored_array_references_match());
	};
}

// A loop that performs an effect each turn, as the translation of
//   count(0): 0 end  count(n): x := Tick.tick(n)  count(n - 1) end
//   main(): handle count(N) with total := 0:
//     Tick.tick(n): resumeWithState(0, total + n)  return(v): total end end
// makes it: the computation is Done(value) or Performed(request, continuation),
// continuations are constructors of types of their own, and the generic
// function `continue` has a method per continuation type. Types and functions
// in this order:
//   8 Computation: Done(value), Performed(level, request, continuation)
//   9 Request (tag 3 is tick), 10 and 11 the continuations after a tick,
//   12 the handler's resumption, 13 the handler
//   0 count(n), 1 continue(continuation, value), 2 is_i64(value),
//   3 handle(handler, state, computation)
fn void add_effect_loop(Definitions* definitions) @private
{
	assert(definitions.add_type("Computation", 2) == 8, "The effect loop's types are not at their indexes");
	definitions.add_type("Request", 4);
	definitions.add_type("AfterTick", 1);
	definitions.add_type("AfterTickToo", 1);
	definitions.add_type("Resumption", 1);
	definitions.add_type("Handler", 1);
	definitions.add_function("count", 1);
	definitions.add_function("continue", 2);
	definitions.add_function("is_i64", 1);
	definitions.add_function("handle", 3);
	@pool()
	{
		definitions.add_method(0, { ANY_TYPE }, parse_term(tmem, `λa.[<2 a> {8:1 5 {9:3 a} {11:0 a}} [(= a 0) {8:1 4 {9:3 a} {10:0 a}} {8:0 0}]]`));
		definitions.add_method(1, { 10, ANY_TYPE }, parse_term(tmem, `λa.λb.[a (λc.<0 (- c 1)>)]`));
		definitions.add_method(1, { 11, ANY_TYPE }, parse_term(tmem, `λa.λb.[a (λc.<0 (- c 1)>)]`));
		definitions.add_method(1, { 12, ANY_TYPE }, parse_term(tmem, `λa.λb.[a (λc.λd.λe.<3 c d <1 e b>>)]`));
		definitions.add_method(2, { I64_TYPE }, parse_term(tmem, `λa.{2:1}`));
		definitions.add_method(2, { ANY_TYPE }, parse_term(tmem, `λa.{2:0}`));
		definitions.add_method(3, { ANY_TYPE, ANY_TYPE, 8 }, parse_term(tmem,
			`λa.λb.λc.[a [c (λd.b) (λd.λe.λf.[e (λg.{8:1 d {9:0 g} {12:0 a b f}}) (λg.{8:1 d {9:1 g} {12:0 a b f}}) {8:1 d {9:2} {12:0 a b f}} (λg.<3 a (+ b g) <1 f 0>>)])]]`));
	};
}

// This effect loop used about 18 000–21 000 cells after 100 000 turns. Allow
// for scheduling variation, but stay below the 56 000 cells even two agents
// used before free nodes moved between agents. Check the whole cell array:
// a 1 000-turn run can use just 2 069 cells if workers hardly participate,
// so its size is not a stable baseline for the longer run.
fn void a_loop_that_performs_an_effect_each_turn_runs_in_a_net_of_constant_size_on_several_agents() @test
{
	Definitions definitions;
	definitions.init();
	defer definitions.free();
	add_effect_loop(&definitions);
	const uint MAX_EFFECT_LOOP_CELLS = 32_000;
	uint[3] agent_counts = { 2, 4, test_agents() };
	foreach (agents : agent_counts)
	{
		Workers workers;
		workers.init(agents);
		defer workers.free();
		workers.publish_after_rules = 0;
		foreach (count : (uint[]){ 1000, 100_000 })
		{
			@pool()
			{
				Net net;
				net.init(TEST_RESERVED_CELLS);
				defer net.free();
				net.definitions = &definitions;
				encode(&net, parse_term(tmem, string::tformat("<3 {13:0} 0 <0 %d>>", count)));
				workers.max_seconds = LONG_RUN_MAX_SECONDS;
				Reduction reduction = normalize_together(&net, &workers, 100 * (ulong)count, TEST_MAX_CELLS, null);
				assert(reduction.outcome == NORMAL_FORM, "%d turns on %d agents stopped: %s", count, agents, reduction.outcome);
				assert(readback(tmem, &net).to_string(tmem) == string::tformat("%d", (long)count * ((long)count + 1) / 2));
				assert(net.free_lists_match_their_counts());
				io::printfn("effect loop on %d agents, %d turns: %d cells used", agents, count, net.used);
				assert(net.used <= MAX_EFFECT_LOOP_CELLS, "%d agents, %d turns: used %d cells, effect loop budget is %d",
					agents, count, net.used, MAX_EFFECT_LOOP_CELLS);
			};
		}
	}
}
