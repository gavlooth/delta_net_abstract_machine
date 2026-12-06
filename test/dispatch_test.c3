module mito;
import std::io;
import std::collections::list;

fn void methods_are_selected_by_the_most_specific_argument_types() @test
{
	Definitions definitions;
	definitions.init();
	defer definitions.free();
	add_test_types(&definitions);
	assert(definitions.is_subtype(CIRCLE_TYPE, SHAPE_TYPE) && definitions.is_subtype(CIRCLE_TYPE, ROUND_TYPE));
	assert(definitions.is_subtype(I64_TYPE, ANY_TYPE) && definitions.is_subtype(SHAPE_TYPE, SHAPE_TYPE));
	assert(!definitions.is_subtype(SQUARE_TYPE, ROUND_TYPE) && !definitions.is_subtype(ANY_TYPE, I64_TYPE));
	assert(!definitions.is_subtype(200, ANY_TYPE), "A type the table does not have is a subtype of nothing");
	@pool()
	{
		Term* body = parse_term(tmem, `λa.λb.a`);
		uint f = definitions.add_function("f", 2);
		uint any_any = definitions.add_method(f, { ANY_TYPE, ANY_TYPE }, body);
		assert(definitions.functions[f].selecting_arguments == 2, "An all-Any method does not make calls non-strict");
		uint shape_any = definitions.add_method(f, { SHAPE_TYPE, ANY_TYPE }, body);
		uint any_square = definitions.add_method(f, { ANY_TYPE, SQUARE_TYPE }, body);
		uint selected;
		assert(definitions.select_method(f, { CIRCLE_TYPE, I64_TYPE }, &selected) && selected == shape_any);
		assert(definitions.select_method(f, { I64_TYPE, SQUARE_TYPE }, &selected) && selected == any_square);
		assert(definitions.select_method(f, { I64_TYPE, I64_TYPE }, &selected) && selected == any_any);
		assert(!definitions.select_method(f, { SQUARE_TYPE, SQUARE_TYPE }, &selected), "Neither method is more specific");
		uint shape_square = definitions.add_method(f, { SHAPE_TYPE, SQUARE_TYPE }, body);
		assert(definitions.select_method(f, { SQUARE_TYPE, SQUARE_TYPE }, &selected) && selected == shape_square);
		assert(definitions.add_method(f, { ANY_TYPE, ANY_TYPE }, parse_term(tmem, `λa.λb.b`)) == any_any,
			"A method with the same parameter types replaces the old one");
		assert(definitions.methods.len() == 4);

		uint g = definitions.add_function("g", 1);
		definitions.add_method(g, { I64_TYPE }, parse_term(tmem, `λn.n`));
		assert(!definitions.select_method(g, { BOOL_TYPE }, &selected), "No method accepts a Bool");
		assert(!definitions.select_method(g, { I64_TYPE, I64_TYPE }, &selected), "g takes one argument");
	};
}

// The generic functions the known terms below call, by index:
//   0 area(Shape) is 1 and area(Circle) is 3 r²
//   1 combine(I64, Any) is 1 and combine(Any, I64) is 2: combine(I64, I64) is ambiguous
//   2 apply_to_five(Function) applies its argument to 5
//   3 square(I64)
//   4 twice_doubled(I64), whose body shares a function
//   5 pick(I64, Bool, Function) gives the function the number, or ten times it
//   6 add_seven(I64), whose body reads a stored array
fn void add_known_functions(Definitions* definitions) @private
{
	add_test_types(definitions);
	@pool()
	{
		uint area = definitions.add_function("area", 1);
		definitions.add_method(area, { SHAPE_TYPE }, parse_term(tmem, `λs.1`));
		definitions.add_method(area, { CIRCLE_TYPE }, parse_term(tmem, `λs.[s (λr.(* 3 (* r r)))]`));
		uint combine = definitions.add_function("combine", 2);
		definitions.add_method(combine, { I64_TYPE, ANY_TYPE }, parse_term(tmem, `λa.λb.1`));
		definitions.add_method(combine, { ANY_TYPE, I64_TYPE }, parse_term(tmem, `λa.λb.2`));
		uint apply_to_five = definitions.add_function("apply_to_five", 1);
		definitions.add_method(apply_to_five, { FUNCTION_TYPE }, parse_term(tmem, `λf.f 5`));
		uint square = definitions.add_function("square", 1);
		definitions.add_method(square, { I64_TYPE }, parse_term(tmem, `λn.(* n n)`));
		uint twice_doubled = definitions.add_function("twice_doubled", 1);
		definitions.add_method(twice_doubled, { I64_TYPE }, parse_term(tmem, `λn.(λg.g (g n)) (λm.(* m 2))`));
		uint pick = definitions.add_function("pick", 3);
		definitions.add_method(pick, { I64_TYPE, BOOL_TYPE, FUNCTION_TYPE }, parse_term(tmem, `λa.λb.λf.f [b a (* a 10)]`));
		uint add_seven = definitions.add_function("add_seven", 1);
		definitions.add_method(add_seven, { I64_TYPE }, parse_term(tmem, `λn.(+ n (@ #[5 6 7] 2))`));
	};
}

fn void calls_select_their_method_by_argument_types() @test
{
	Definitions definitions;
	definitions.init();
	defer definitions.free();
	add_known_functions(&definitions);
	expect_normal_form(`<0 {10:0 2}>`, "12", &definitions);
	expect_normal_form(`<0 {11:1 4}>`, "1", &definitions);
	// An argument is reduced until its type shows.
	expect_normal_form(`<0 ((λx.x) {10:0 3})>`, "27", &definitions);
	expect_normal_form(`<1 1 {2:0}>`, "1", &definitions);
	expect_normal_form(`<1 (< 1 2) 1>`, "2", &definitions);
	expect_normal_form(`<2 (λx.(+ x 1))>`, "6", &definitions);
	expect_normal_form(`<3 <3 2>>`, "16", &definitions);
	expect_normal_form(`<4 3>`, "12", &definitions);
	expect_normal_form(`<5 2 (< 1 2) (λx.(+ x 1))>`, "21", &definitions);
	expect_normal_form(`<5 2 (= 1 2) (λx.(+ x 1))>`, "3", &definitions);
	// A shared call, and calls inside a shared abstraction.
	expect_normal_form(`(λx.(+ x x)) <0 {10:0 2}>`, "24", &definitions);
	expect_normal_form(`(λf.(+ (f 1) (f 2))) (λn.<3 n>)`, "5", &definitions);
	expect_normal_form(`(λf.(+ (f 1) (f 2))) (λn.<3 (+ n 1)>)`, "13", &definitions);
	expect_normal_form(`(λf.<5 1 (< 0 1) f>) (λx.<3 x>)`, "100", &definitions);
	// No method, no most specific method, or an argument that is not a value:
	// the call stays, with its arguments reduced.
	expect_normal_form(`<0 7>`, "<0 7>", &definitions);
	expect_normal_form(`<1 1 1>`, "<1 1 1>", &definitions);
	expect_normal_form(`<1 x ((λy.y) 1)>`, "<1 x 1>", &definitions);
	expect_normal_form(`<1 1 x>`, "<1 1 x>", &definitions);
	expect_normal_form(`<5 2 {2:1} y>`, "<5 2 {2:1} y>", &definitions);
	// A call not needed is not reduced.
	expect_normal_form(`(λx.7) <0 ((λx.x x) (λx.x x))>`, "7", &definitions);

	@pool()
	{
		uint both_numbers = definitions.add_method(1, { I64_TYPE, I64_TYPE }, parse_term(tmem, `λa.λb.3`));
		expect_normal_form(`<1 1 1>`, "3", &definitions);
		assert(definitions.add_method(1, { I64_TYPE, I64_TYPE }, parse_term(tmem, `λa.λb.4`)) == both_numbers);
		expect_normal_form(`<1 1 1>`, "4", &definitions);
	};
}

// Number is the abstract parent of I64 and F64, as in DESIGN.md's
// describe(x of Number): a method for Number takes both, and a method for I64
// or F64 is more specific than it.
fn void a_method_for_number_takes_i64_and_f64() @test
{
	Definitions definitions;
	definitions.init();
	defer definitions.free();
	assert(definitions.is_subtype(I64_TYPE, NUMBER_TYPE) && definitions.is_subtype(F64_TYPE, NUMBER_TYPE));
	assert(!definitions.is_subtype(BOOL_TYPE, NUMBER_TYPE) && !definitions.is_subtype(NUMBER_TYPE, I64_TYPE));
	assert(definitions.types[NUMBER_TYPE].is_abstract && definitions.text_of(definitions.types[NUMBER_TYPE].name) == "Number");
	assert(type_is_subtype(null, I64_TYPE, NUMBER_TYPE) && type_is_subtype(null, F64_TYPE, NUMBER_TYPE));
	assert(!type_is_subtype(null, TEXT_TYPE, NUMBER_TYPE));
	assert(common_type(null, I64_TYPE, F64_TYPE) == NUMBER_TYPE && common_type(&definitions, F64_TYPE, I64_TYPE) == NUMBER_TYPE);
	assert(common_type(null, I64_TYPE, BOOL_TYPE) == ANY_TYPE);
	@pool()
	{
		uint describe = definitions.add_function("describe", 1);
		definitions.add_method(describe, { ANY_TYPE }, parse_term(tmem, `λx.0`));
		definitions.add_method(describe, { NUMBER_TYPE }, parse_term(tmem, `λx.1`));
		uint only_number = definitions.add_function("only_number", 1);
		definitions.add_method(only_number, { NUMBER_TYPE }, parse_term(tmem, `λx.($ "number " x)`));
		uint add = definitions.add_function("add", 2);
		definitions.add_method(add, { NUMBER_TYPE, NUMBER_TYPE }, parse_term(tmem, `λa.λb.0`));
		definitions.add_method(add, { I64_TYPE, I64_TYPE }, parse_term(tmem, `λa.λb.(+ a b)`));
		definitions.add_method(add, { F64_TYPE, NUMBER_TYPE }, parse_term(tmem, `λa.λb.1.5`));
	};
	expect_normal_form(`<0 2>`, "1", &definitions);
	expect_normal_form(`<0 2.5>`, "1", &definitions);
	expect_normal_form(`<0 "a">`, "0", &definitions);
	expect_normal_form(`<0 (+ 1 2)>`, "1", &definitions);
	expect_normal_form(`<1 3>`, `"number 3"`, &definitions);
	expect_normal_form(`<1 0.5>`, `"number 0.5"`, &definitions);
	expect_normal_form(`<1 {2:1}>`, "<1 {2:1}>", &definitions);
	expect_normal_form(`<2 2 3>`, "5", &definitions);
	expect_normal_form(`<2 2.0 3>`, "1.5", &definitions);
	expect_normal_form(`<2 2 3.0>`, "0", &definitions);
	@pool()
	{
		uint describe = 0;
		definitions.add_method(describe, { I64_TYPE }, parse_term(tmem, `λx.2`));
		definitions.add_method(describe, { F64_TYPE }, parse_term(tmem, `λx.3`));
	};
	expect_normal_form(`<0 2>`, "2", &definitions);
	expect_normal_form(`<0 2.5>`, "3", &definitions);
	expect_normal_form(`(λd.(+ (d 4) (d 4.0))) (λx.<0 x>)`, "5", &definitions);
}

// Applies `loop`, a term that takes a count, to 1,000 and to 100,000 and checks
// that both reach 0 and that the net held as many cells at most in both runs.
// Cells are never given back to the end of the array, so `net.used` is the most
// the net ever held.
fn void expect_loop_in_constant_space(String loop) @private
{
	Definitions definitions;
	definitions.init();
	defer definitions.free();
	add_loop_functions(&definitions);
	uint[2] cells_used;
	long[2] counts = { 1000, 100_000 };
	foreach (index, count : counts)
	{
		@pool()
		{
			Net net;
			net.init();
			defer net.free();
			net.definitions = &definitions;
			encode(&net, application(tmem, parse_term(tmem, loop), number_term(tmem, count)));
			Reduction reduction = normalize(&net, 100 * (ulong)count, TEST_MAX_CELLS);
			assert(reduction.outcome == NORMAL_FORM, "%s did not finish %d turns", loop, count);
			assert(readback(tmem, &net).to_string(tmem) == "0");
			cells_used[index] = net.used;
		};
	}
	assert(cells_used[0] == cells_used[1], "%s: the net grew from %d to %d cells", loop, cells_used[0], cells_used[1]);
}

// Loops written as tail calls, by index:
//   0 count_down(n of I64): 0 when n is 0, count_down(n - 1) otherwise
//   1 drop_function(n of I64): the same, through an abstraction applied to a
//     function it never uses
//   2 drop_results(n of I64): the same, through an abstraction applied to an
//     application, an operation and a call whose results it never uses
//   3 double(m of I64)
fn void add_loop_functions(Definitions* definitions) @private
{
	@pool()
	{
		definitions.add_method(definitions.add_function("count_down", 1), { I64_TYPE },
			parse_term(tmem, `λn.[(= n 0) <0 (- n 1)> 0]`));
		definitions.add_method(definitions.add_function("drop_function", 1), { I64_TYPE },
			parse_term(tmem, `λn.[(= n 0) ((λu.<1 (- n 1)>) (λz.{12:0 z n})) 0]`));
		definitions.add_method(definitions.add_function("drop_results", 1), { I64_TYPE },
			parse_term(tmem, `λn.[(= n 0) ((λa.λb.λc.<2 (- n 1)>) ((λy.y) n) (+ n 1) <3 n>) 0]`));
		definitions.add_method(definitions.add_function("double", 1), { I64_TYPE }, parse_term(tmem, `λm.(* m 2)`));
	};
}

fn void tail_call_loop_runs_in_a_net_of_constant_size() @test
{
	expect_loop_in_constant_space(`λn.<0 n>`);
}

fn void loop_that_drops_an_unused_function_argument_runs_in_a_net_of_constant_size() @test
{
	expect_loop_in_constant_space(`λn.<1 n>`);
}

fn void loop_that_drops_unused_results_runs_in_a_net_of_constant_size() @test
{
	expect_loop_in_constant_space(`λn.<2 n>`);
}

// The function value applies itself; no generic function takes part. The arm
// `0` it never takes is shared between the copies of the function every turn.
fn void loop_through_a_function_value_runs_in_a_net_of_constant_size() @test
{
	expect_loop_in_constant_space(`λn.(λf.f f n) (λself.λk.[(= k 0) (self self (- k 1)) 0])`);
}

// Reduces `source`, a term with `%d` for the turns, at 1 000 and at 100 000
// turns on one thread with `definitions`: both give `expected`, use as many
// cells, and take rules in proportion to the turns.
fn void expect_turns_in_constant_space(Definitions* definitions, String source, String expected) @private
{
	uint[2] cells_used;
	ulong[2] rules;
	long[2] turns = { 1000, 100_000 };
	foreach (index, count : turns)
	{
		@pool()
		{
			Net net;
			net.init();
			defer net.free();
			net.definitions = definitions;
			encode(&net, parse_term(tmem, string::tformat(source, count)));
			Reduction reduction = normalize(&net, 1000 * (ulong)count, TEST_MAX_CELLS);
			assert(reduction.outcome == NORMAL_FORM, "%s at %d turns stopped: %s", source, count, reduction.outcome);
			String got = readback(tmem, &net).to_string(tmem);
			assert(got == expected, "%s at %d turns gave %s", source, count, got);
			cells_used[index] = net.used;
			rules[index] = reduction.total();
		};
	}
	assert(cells_used[0] == cells_used[1], "%s: the net grew from %d to %d cells", source, cells_used[0], cells_used[1]);
	assert(rules[1] <= 101 * rules[0], "%s: %d rules for 1 000 turns, %d for 100 000", source, rules[0], rules[1]);
}

// The translation of `loop(0): 0 end  loop(n): f := do(t): loop(n - 1) end
// f(0) end`, where loop(0) is a method for a literal: an abstraction whose
// body does not use its parameter is applied to 0. The walk reduces the call
// in its body before the application; the replicator that shares n passes the
// abstraction, and the copy that goes into the body stays unpaired, since the
// copy that goes to the unused variable meets its eraser at once. The level
// shifts left on the result each turn then merge.
fn void a_loop_through_an_abstraction_that_drops_its_parameter_runs_in_a_net_of_constant_size() @test
{
	foreach (call : (String[]){ "<0 (- a 1)>", "<0 (+ (- a 1) b)>" })
	{
		Definitions definitions;
		definitions.init();
		defer definitions.free();
		definitions.add_function("loop", 1);
		definitions.add_function("is_i64", 1);
		@pool()
		{
			definitions.add_method(0, { ANY_TYPE }, parse_term(tmem, string::tformat(
				"λa.[<1 a> ((λb.b 0) (λb.%s)) [(= a 0) ((λb.b 0) (λb.%s)) 0]]", call, call)));
			definitions.add_method(1, { I64_TYPE }, parse_term(tmem, `λa.{2:1}`));
			definitions.add_method(1, { ANY_TYPE }, parse_term(tmem, `λa.{2:0}`));
		};
		expect_turns_in_constant_space(&definitions, "<0 %d>", "0");
	}
}

// The translation of `loop(0, q): 0 end  loop(n, q): match q: Link(h, rest):
// loop(n - 1, Link(n, rest))  Empty: 1 end end` with q a List: the arm takes
// the fields of a list and passes the tail on unread. The level shifts the arm
// puts on the tail each turn merge as soon as they face each other.
fn void a_loop_that_passes_on_the_tail_of_a_list_runs_in_a_net_of_constant_size() @test
{
	Definitions definitions;
	definitions.init();
	defer definitions.free();
	assert(definitions.add_type("List", 2) == BUILT_IN_TYPE_COUNT);
	definitions.add_function("loop", 2);
	definitions.add_function("is_i64", 1);
	definitions.add_function("as_list", 1);
	@pool()
	{
		definitions.add_method(0, { ANY_TYPE, ANY_TYPE }, parse_term(tmem,
			`λa.λb.[<1 a> ((λc.[c (λd.λe.<0 (- a 1) {8:0 a e}>) 1]) <2 b>) [(= a 0) ((λc.[c (λd.λe.<0 (- a 1) {8:0 a e}>) 1]) <2 b>) 0]]`));
		definitions.add_method(1, { I64_TYPE }, parse_term(tmem, `λa.{2:1}`));
		definitions.add_method(1, { ANY_TYPE }, parse_term(tmem, `λa.{2:0}`));
		definitions.add_method(2, { BUILT_IN_TYPE_COUNT }, parse_term(tmem, `λa.a`));
	};
	expect_turns_in_constant_space(&definitions, "<0 %d {8:0 0 {8:1}}>", "0");
}

// Two green threads, each a loop that yields every turn: a step is Done(value)
// or Yielded(resume), and resume is an abstraction whose body, the rest of the
// loop, does not use its parameter. The waiting thread's resume sits in an
// argument while the other runs, and the walk reduces inside it. One thread
// alone is the same loop without the switching.
//   0 thread(n): Yielded(λv.thread(n - 1)) until n is 0, then Done(0)
//   1 run(step, waiting): Done(x) finishes the waiting thread, Yielded(r) runs
//     the waiting one and leaves r waiting
//   2 finish(waiting, x), 3 drain(step): run one thread to its end
fn void green_threads_that_yield_run_in_a_net_of_constant_size() @test
{
	Definitions definitions;
	definitions.init();
	defer definitions.free();
	assert(definitions.add_type("Step", 2) == BUILT_IN_TYPE_COUNT);
	definitions.add_function("thread", 1);
	definitions.add_function("run", 2);
	definitions.add_function("finish", 2);
	definitions.add_function("drain", 1);
	@pool()
	{
		definitions.add_method(0, { I64_TYPE }, parse_term(tmem, `λn.[(= n 0) {8:1 (λv.<0 (- n 1)>)} {8:0 0}]`));
		definitions.add_method(1, { BUILT_IN_TYPE_COUNT, ANY_TYPE }, parse_term(tmem, `λs.λw.[s (λx.<2 w x>) (λr.<1 (w 0) r>)]`));
		definitions.add_method(2, { ANY_TYPE, ANY_TYPE }, parse_term(tmem, `λw.λx.<3 (w 0)>`));
		definitions.add_method(3, { BUILT_IN_TYPE_COUNT }, parse_term(tmem, `λs.[s (λx.x) (λr.<3 (r 0)>)]`));
	};
	expect_turns_in_constant_space(&definitions, "<3 <0 %d>>", "0");
	expect_turns_in_constant_space(&definitions, "(λn.<1 <0 n> (λv.<0 n>)>) %d", "0");
}

// A list built by a generic function, mapped and folded by others that take
// it apart with a match and recurse on the tail. Every step takes the same
// rules whatever the list's length: no replicators pile up on the tail. Summed
// with an accumulator, the net also stays the same size.
fn void folding_a_list_takes_rules_in_proportion_to_its_length() @test
{
	Definitions definitions;
	definitions.init();
	defer definitions.free();
	add_test_types(&definitions);
	@pool()
	{
		uint build = definitions.add_function("build", 1);       // 0
		definitions.add_method(build, { I64_TYPE }, parse_term(tmem, `λn.[(= n 0) {13:1 n <0 (- n 1)>} {13:0}]`));
		uint map = definitions.add_function("map_double", 1);    // 1
		definitions.add_method(map, { LIST_TYPE }, parse_term(tmem, `λl.[l {13:0} (λh.λt.{13:1 (* h 2) <1 t>})]`));
		uint sum = definitions.add_function("sum", 1);           // 2
		definitions.add_method(sum, { LIST_TYPE }, parse_term(tmem, `λl.[l 0 (λh.λt.(+ h <2 t>))]`));
		uint sum_with = definitions.add_function("sum_with", 2); // 3
		definitions.add_method(sum_with, { LIST_TYPE, I64_TYPE }, parse_term(tmem, `λl.λs.[l s (λh.λt.<3 t (+ s h)>)]`));
	};
	String[2] sources = { "<2 <1 <0 %d>>>", "<3 <1 <0 %d>> 0>" };
	foreach (index, source : sources)
	{
		ulong[3] rules;
		uint[3] cells;
		uint[3] lengths = { 1000, 2000, 4000 };
		foreach (at, length : lengths)
		{
			@pool()
			{
				Net net;
				net.init();
				defer net.free();
				net.definitions = &definitions;
				encode(&net, parse_term(tmem, string::tformat(source, length)));
				Reduction reduction = normalize(&net, 10_000_000, TEST_MAX_CELLS);
				assert(reduction.outcome == NORMAL_FORM);
				assert(readback(tmem, &net).to_string(tmem) == string::tformat("%d", (long)length * ((long)length + 1)));
				rules[at] = reduction.total();
				cells[at] = net.used;
			};
		}
		assert(rules[2] - rules[1] == 2 * (rules[1] - rules[0]), "%s: %d, %d and %d rules for %d, %d and %d elements",
			source, rules[0], rules[1], rules[2], lengths[0], lengths[1], lengths[2]);
		if (index == 1) assert(cells[0] == cells[2], "%s: the net grew from %d to %d cells", source, cells[0], cells[2]);
	}
}

macro void push_every_entry(from, to) @private
{
	foreach (entry : from) to.push(entry);
}

// Copies the store's entries and words byte for byte into the empty store `to`.
fn void copy_store_bytes(ArrayStore* from, ArrayStore* to) @private
{
	assert(to.array_count == 0, "The copy goes to an empty store");
	if (from.array_count == 0) return;
	to.add(ANY_TYPE, NUMBER, 0);  // reserves the store's address ranges
	to.arrays[:from.array_count] = from.entries()[..];
	to.words[:from.word_count] = from.all_words()[..];
	to.array_count = from.array_count;
	to.word_count = from.word_count;
	to.first_free_array = from.first_free_array;
	to.first_free_block = from.first_free_block;
	to.arrays_in_use = from.arrays_in_use;
}

// The net, its array store and the tables hold indexes and offsets, never
// addresses, so a byte for byte copy at other addresses reduces as the original
// would have. The term reads a stored array two ways, joins and measures a
// text, and calls a method whose body holds a stored array.
fn void net_and_definitions_work_after_a_byte_copy_to_other_addresses() @test
{
	Definitions original_definitions;
	original_definitions.init();
	add_known_functions(&original_definitions);
	Definitions copied_definitions;
	copied_definitions.init();
	copied_definitions.text.clear();
	copied_definitions.types.clear();
	push_every_entry(original_definitions.text, &copied_definitions.text);
	push_every_entry(original_definitions.types, &copied_definitions.types);
	push_every_entry(original_definitions.functions, &copied_definitions.functions);
	push_every_entry(original_definitions.methods, &copied_definitions.methods);
	push_every_entry(original_definitions.parameter_types, &copied_definitions.parameter_types);
	push_every_entry(original_definitions.body_cells, &copied_definitions.body_cells);
	copy_store_bytes(&original_definitions.arrays, &copied_definitions.arrays);
	defer copied_definitions.free();

	Net copied_net;
	copied_net.init();
	defer copied_net.free();
	@pool()
	{
		Net original_net;
		original_net.init();
		original_net.definitions = &original_definitions;
		encode(&original_net, parse_term(tmem, `(+ (# ($ "aé" 12))
			(+ ((λa.(+ (@ a 0) (# a))) #[5 6 7 8]) (+ <6 1> ((λx.(+ x x)) <0 {10:0 2}>))))`));
		for (uint cell = 0; cell < original_net.used; cell++) copied_net.cells[cell] = original_net.cells[cell];
		copied_net.used = original_net.used;
		copied_net.first_free_node_by_cell_count[..] = original_net.first_free_node_by_cell_count[..];
		copied_net.free_node_counts[..] = original_net.free_node_counts[..];
		copy_store_bytes(&original_net.arrays, &copied_net.arrays);
		original_net.free();
		original_definitions.free();

		copied_net.definitions = &copied_definitions;
		assert(normalize(&copied_net, 1_000_000, TEST_MAX_CELLS).outcome == NORMAL_FORM);
		assert(readback(tmem, &copied_net).to_string(tmem) == "45");
		assert(copied_net.stored_array_references_match() && copied_net.arrays.arrays_in_use == 0);
	};
}

// Calls of `first` pass the second argument unreduced, even after unrelated
// functions and a more specific method are added. With the same all-Any
// signature but the default calling convention, a call must wait for both.
fn void a_call_passes_on_the_arguments_that_do_not_select_its_method() @test
{
	Definitions definitions;
	definitions.init();
	defer definitions.free();
	Workers workers;
	workers.init(test_agents());
	defer workers.free();
	@pool()
	{
		Term* first_body = parse_term(tmem, `λa.λb.a`);
		Term*[8] bodies = { first_body, parse_term(tmem, `λn.<1 n>`),
			parse_term(tmem, `λn.[(< n 2) (+ <2 (- n 1)> <2 (- n 2)>) n]`),
			parse_term(tmem, `λa.λb.(+ a b)`), parse_term(tmem, `λa.λb.λc.c`),
			first_body, first_body, parse_term(tmem, `λa.λb.42`) };
		uint first = definitions.add_function("first", 2, 1);
		definitions.add_method(first, { ANY_TYPE, ANY_TYPE }, bodies[0]);
		definitions.add_method(definitions.add_function("loop", 1), { ANY_TYPE }, bodies[1]);
		definitions.add_method(definitions.add_function("fib", 1), { I64_TYPE }, bodies[2]);
		definitions.add_method(definitions.add_function("add_after", 2, 1), { I64_TYPE, ANY_TYPE }, bodies[3]);
		definitions.add_method(definitions.add_function("last", 3, 1), { ANY_TYPE, ANY_TYPE, ANY_TYPE }, bodies[4]);
		definitions.add_method(definitions.add_function("strict", 2), { ANY_TYPE, ANY_TYPE }, bodies[5]);
		definitions.add_method(definitions.add_function("strict_zero", 2, 0), { ANY_TYPE, ANY_TYPE }, bodies[6]);
		definitions.add_method(first, { BOOL_TYPE, ANY_TYPE }, bodies[7]);

		String[6] sources = { "<0 1 <1 0>>", "<0 <2 18> <1 0>>", "<3 <2 18> <2 20>>",
			"<0 <0 7 <1 1>> (+ <1 2> 1)>", "<4 0 <1 0> (+ 2 7)>", "<0 {2:1} <1 0>>" };
		String[6] values = { "1", "2584", "9349", "7", "9", "42" };
		foreach (index, source : sources)
		{
			Term* term = parse_term(tmem, source);
			Reduction alone;
			Term* got = reduce_together(tmem, term, &alone, 10_000_000, null, &definitions);
			assert(got != null && got.to_string(tmem) == values[index], "%s gave %s on one thread", source,
				got ? got.to_string(tmem) : "nothing");
			ulong tasks = workers.tasks_made;
			Reduction together;
			got = reduce_together(tmem, term, &together, 10_000_000, &workers, &definitions);
			assert(got != null && got.to_string(tmem) == values[index], "%s gave %s on %d agents", source,
				got ? got.to_string(tmem) : "nothing", workers.agents.len);
			io::printfn("%s: %d rules on one thread, %d on %d agents, %d tasks", source, alone.total(), together.total(),
				workers.agents.len, workers.tasks_made - tasks);
			ReferenceReduction reference = reduce_by_substitution(tmem, term, 1_000_000, 10_000_000, &definitions, &bodies);
			assert(reference.normal_form != null && reference.normal_form.to_string(tmem) == values[index],
				"%s: substitution gave %s", source, reference.normal_form ? reference.normal_form.to_string(tmem) : "nothing");
		}
		foreach (source : (String[]){ "<0 <1 0> 1>", "<5 1 <1 0>>", "<6 1 <1 0>>" })
		{
			Term* term = parse_term(tmem, source);
			foreach (pool : (Workers*[]){ null, &workers })
			{
				Reduction reduction;
				Term* got = reduce_together(tmem, term, &reduction, 10_000, pool, &definitions);
				assert(got == null && reduction.outcome == INTERACTION_LIMIT, "%s did not wait for the loop", source);
			}
			ReferenceReduction reference = reduce_by_substitution(tmem, term, 100, 10_000, &definitions, &bodies);
			assert(!reference.normal_form && reference.beta_steps == 100, "%s did not wait for the loop in substitution", source);
		}
	};
}

// A loop through a function that selects its method by its first argument
// passes the second on unreduced every turn, and runs in a net of constant size.
fn void a_loop_that_passes_an_argument_on_unreduced_runs_in_a_net_of_constant_size() @test
{
	Definitions definitions;
	definitions.init();
	defer definitions.free();
	@pool()
	{
		uint loop = definitions.add_function("loop", 2, 1);
		definitions.add_method(loop, { I64_TYPE, ANY_TYPE }, parse_term(tmem, `λn.λx.[(= n 0) <0 (- n 1) x> x]`));
	};
	expect_turns_in_constant_space(&definitions, "<0 %d {12:0 1 2}>", "{12:0 1 2}");
	expect_turns_in_constant_space(&definitions, "<0 %d (+ 1 2)>", "3");
}

// Instances of types that take a parameter: `Option of I64` and `Option of
// Text` are subtypes of Option, `Option of I64` of `Option of Number` too, and
// arrays dispatch on the instance of Array their element type has. A call of
// `some` makes a value of the instance its argument's type has, as the
// translation of `Some(x)` does when the type of x is not known.
fn void calls_select_methods_by_the_instance_a_value_has() @test
{
	Definitions definitions;
	definitions.init();
	defer definitions.free();
	add_test_types(&definitions);
	Workers workers;
	workers.init(test_agents());
	defer workers.free();
	TypeIndex option = definitions.add_type("Option", 2, ANY_TYPE, 1);
	TypeIndex option_of_number = definitions.add_instance(option, { NUMBER_TYPE });
	TypeIndex option_of_i64 = definitions.add_instance(option, { I64_TYPE });
	TypeIndex option_of_text = definitions.add_instance(option, { TEXT_TYPE });
	TypeIndex array_of_number = definitions.add_instance(ARRAY_TYPE, { NUMBER_TYPE });
	TypeIndex array_of_i64 = definitions.add_instance(ARRAY_TYPE, { I64_TYPE });
	assert(option == 14 && option_of_number == 15 && option_of_i64 == 16 && option_of_text == 17);
	assert(array_of_number == 18 && array_of_i64 == 19);
	assert(definitions.add_instance(option, { I64_TYPE }) == option_of_i64, "An instance is added once");
	assert(definitions.add_instance(option, { ANY_TYPE }) == option, "An instance whose argument is Any is the type itself");
	assert(definitions.text_of(definitions.types[option_of_i64].name) == "Option of I64");
	assert(definitions.is_subtype(option_of_i64, option_of_number) && definitions.is_subtype(option_of_i64, option));
	assert(!definitions.is_subtype(option_of_text, option_of_number) && !definitions.is_subtype(option, option_of_i64));
	assert(common_type(&definitions, option_of_i64, option_of_text) == option);
	assert(definitions.types[option_of_text].constructor_count == 2);
	assert(array_type_of(&definitions, I64_TYPE) == array_of_i64 && array_type_of(&definitions, F64_TYPE) == array_of_number);
	assert(array_type_of(&definitions, TEXT_TYPE) == ARRAY_TYPE && array_type_of(&definitions, array_of_i64) == ARRAY_TYPE);
	assert(definitions.is_subtype(array_of_i64, ARRAY_TYPE) && definitions.is_subtype(array_of_i64, array_of_number));
	@pool()
	{
		List{Term*} bodies;
		bodies.init(tmem);
		uint kind = definitions.add_function("kind", 1);
		TypeIndex[7] kind_parameters = { option_of_i64, option_of_text, option, option_of_number, array_of_i64, array_of_number,
			ARRAY_TYPE };
		foreach (index, parameter : kind_parameters)
		{
			Term* body = parse_term(tmem, string::tformat("λx.%d", index + 1));
			definitions.add_method(kind, { parameter }, body);
			bodies.push(body);
		}
		uint some = definitions.add_function("some", 1);
		TypeIndex[4] argument_types = { I64_TYPE, NUMBER_TYPE, TEXT_TYPE, ANY_TYPE };
		TypeIndex[4] instances = { option_of_i64, option_of_number, option_of_text, option };
		foreach (index, argument_type : argument_types)
		{
			Term* body = parse_term(tmem, string::tformat("λv.{%d:0 v}", instances[index]));
			definitions.add_method(some, { argument_type }, body);
			bodies.push(body);
		}
		String[16] sources = {
			`<0 <1 (+ 2 3)>>`, `<0 <1 "a">>`, `<0 {14:1}>`, `<0 <1 1.5>>`, `<0 <1 (λx.x)>>`, `<0 {16:0 "not checked"}>`,
			`<0 #[1 2]>`, `<0 #[1 2.5]>`, `<0 #[7: 1]>`, `<0 #[1:]>`, `<0 #[3:]>`, `<0 #[{2:1}]>`, `<0 #[#[1]]>`,
			`(λo.(+ <0 o> <0 o>)) <1 7>`, `(λf.(+ (f 1) (f "a"))) (λx.<0 <1 x>>)`, `(λf.(+ (f 1) (f 2.0))) (λx.<0 #[x]>)`,
		};
		String[16] values = { "1", "2", "3", "4", "3", "1", "5", "6", "5", "6", "7", "7", "7", "2", "3", "11" };
		foreach (index, source : sources)
		{
			Term* term = parse_term(tmem, source);
			foreach (pool : (Workers*[]){ null, &workers })
			{
				Reduction reduction;
				Term* got = reduce_together(tmem, term, &reduction, 1_000_000, pool, &definitions);
				assert(got != null && got.to_string(tmem) == values[index], "%s gave %s on %d agents", source,
					got ? got.to_string(tmem) : "nothing", pool ? pool.agents.len : 1);
			}
			ReferenceReduction reference = reduce_by_substitution(tmem, term, 1_000_000, 10_000_000, &definitions, bodies.array_view());
			assert(reference.normal_form != null && reference.normal_form.to_string(tmem) == values[index],
				"%s: substitution gave %s", source, reference.normal_form ? reference.normal_form.to_string(tmem) : "nothing");
		}
	};
}

// The probe for several type parameters: instances of Duo, which takes two,
// are subtypes of each other when their arguments are, place by place.
// `Duo of (Number, Any)` and `Duo of (Any, Text)` are named, so their meet
// `Duo of (Number, Text)` is added for them; without it a value of two fields
// of types F64 and Text would be of two instances, neither more specific. A
// call of `make` makes a value of the instance its two arguments' types give,
// as `instance of C(...)` does; `both` dispatches on two instances at once.
fn void calls_select_methods_by_the_instances_of_a_type_with_two_parameters() @test
{
	Definitions definitions;
	definitions.init();
	defer definitions.free();
	add_test_types(&definitions);
	Workers workers;
	workers.init(test_agents());
	defer workers.free();
	TypeIndex duo = definitions.add_type("Duo", 1, ANY_TYPE, 2);
	TypeIndex duo_of_number_any = definitions.add_instance(duo, { NUMBER_TYPE, ANY_TYPE });
	TypeIndex duo_of_any_text = definitions.add_instance(duo, { ANY_TYPE, TEXT_TYPE });
	TypeIndex duo_of_i64_text = definitions.add_instance(duo, { I64_TYPE, TEXT_TYPE });
	TypeIndex array_of_duo_of_number_any = definitions.add_instance(ARRAY_TYPE, { duo_of_number_any });
	assert(duo == 14 && duo_of_number_any == 15 && duo_of_any_text == 16 && duo_of_i64_text == 17 && array_of_duo_of_number_any == 18);
	TypeIndex duo_of_number_text;
	assert(!definitions.find_instance(duo, { NUMBER_TYPE, TEXT_TYPE }, &duo_of_number_text));
	assert(definitions.add_meets_of_instances() && definitions.types.len() == 20, "One meet is missing");
	assert(definitions.find_instance(duo, { NUMBER_TYPE, TEXT_TYPE }, &duo_of_number_text) && duo_of_number_text == 19);
	assert(definitions.add_instance(duo, { ANY_TYPE, ANY_TYPE }) == duo, "An instance whose arguments are all Any is the type itself");
	assert(definitions.text_of(definitions.types[duo_of_number_any].name) == "Duo of (Number, Any)");
	assert(definitions.text_of(definitions.types[array_of_duo_of_number_any].name) == "Array of Duo of (Number, Any)");
	assert(definitions.is_subtype(duo_of_i64_text, duo_of_number_text) && definitions.is_subtype(duo_of_number_text, duo_of_number_any));
	assert(definitions.is_subtype(duo_of_number_text, duo_of_any_text) && definitions.is_subtype(duo_of_i64_text, duo));
	assert(!definitions.is_subtype(duo_of_number_any, duo_of_any_text) && !definitions.is_subtype(duo_of_any_text, duo_of_number_any));
	assert(!definitions.is_subtype(duo, duo_of_number_any) && !definitions.is_subtype(duo_of_number_any, duo_of_i64_text));
	assert(common_type(&definitions, duo_of_i64_text, duo_of_any_text) == duo_of_any_text);
	assert(common_type(&definitions, duo_of_number_any, duo_of_any_text) == duo);
	assert(common_type(&definitions, duo_of_i64_text, duo_of_number_text) == duo_of_number_text);
	assert(common_type(&definitions, duo_of_i64_text, CIRCLE_TYPE) == ANY_TYPE);
	assert(array_type_of(&definitions, duo_of_i64_text) == array_of_duo_of_number_any);
	assert(array_type_of(&definitions, duo_of_any_text) == ARRAY_TYPE && array_type_of(&definitions, duo) == ARRAY_TYPE);
	@pool()
	{
		List{Term*} bodies;
		bodies.init(tmem);
		uint kind = definitions.add_function("kind", 1);
		TypeIndex[7] kind_parameters = { duo_of_number_any, duo_of_any_text, duo_of_number_text, duo, duo_of_i64_text,
			array_of_duo_of_number_any, ARRAY_TYPE };
		foreach (index, parameter : kind_parameters)
		{
			Term* body = parse_term(tmem, string::tformat("λx.%d", index + 1));
			definitions.add_method(kind, { parameter }, body);
			bodies.push(body);
		}
		uint make = definitions.add_function("make", 2);
		TypeIndex[2][5] argument_types = { { ANY_TYPE, ANY_TYPE }, { NUMBER_TYPE, ANY_TYPE }, { ANY_TYPE, TEXT_TYPE },
			{ I64_TYPE, TEXT_TYPE }, { NUMBER_TYPE, TEXT_TYPE } };
		TypeIndex[5] instances = { duo, duo_of_number_any, duo_of_any_text, duo_of_i64_text, duo_of_number_text };
		foreach (index, &parameters : argument_types)
		{
			Term* body = parse_term(tmem, string::tformat("λa.λb.{%d:0 a b}", instances[index]));
			definitions.add_method(make, (*parameters)[..], body);
			bodies.push(body);
		}
		uint both = definitions.add_function("both", 2);
		TypeIndex[2][3] both_parameters = { { duo_of_number_any, duo_of_any_text }, { duo_of_any_text, duo_of_number_any }, { duo, duo } };
		foreach (index, &parameters : both_parameters)
		{
			Term* body = parse_term(tmem, string::tformat("λx.λy.%d", index + 1));
			definitions.add_method(both, (*parameters)[..], body);
			bodies.push(body);
		}
		String[13] sources = {
			`<0 <1 (+ 2 3) "a">>`, `<0 <1 1.5 "a">>`, `<0 <1 1.5 2>>`, `<0 <1 "a" "b">>`, `<0 <1 {2:1} {2:0}>>`,
			`<0 {17:0 "not" "checked"}>`, `<0 #[<1 1 "a"> <1 2.5 "b">]>`, `<0 #[<1 1 "a"> <1 "x" "b">]>`,
			`<2 <1 1 "a"> <1 "x" "y">>`, `<2 <1 "x" "y"> <1 1 2>>`, `<2 <1 1 "a"> <1 2 "b">>`,
			`(λf.(+ (f 1 "a") (f 2.5 2))) (λx.λy.<0 <1 x y>>)`, `<0 <1 <0 {17:0 1 "a"}> "t">>`,
		};
		String[13] values = { "5", "3", "1", "2", "4", "5", "6", "7", "1", "2", `<2 {17:0 1 "a"} {17:0 2 "b"}>`, "6", "5" };
		foreach (index, source : sources)
		{
			Term* term = parse_term(tmem, source);
			foreach (pool : (Workers*[]){ null, &workers })
			{
				Reduction reduction;
				Term* got = reduce_together(tmem, term, &reduction, 1_000_000, pool, &definitions);
				assert(got != null && got.to_string(tmem) == values[index], "%s gave %s on %d agents", source,
					got ? got.to_string(tmem) : "nothing", pool ? pool.agents.len : 1);
			}
			ReferenceReduction reference = reduce_by_substitution(tmem, term, 1_000_000, 10_000_000, &definitions, bodies.array_view());
			assert(reference.normal_form != null && reference.normal_form.to_string(tmem) == values[index],
				"%s: substitution gave %s", source, reference.normal_form ? reference.normal_form.to_string(tmem) : "nothing");
		}
	};
}

// Type variables written twice in a method's head, checked where the method is
// selected. `same(a of T, b of T)` takes two arguments of one type exactly and
// is more specific than `same(a, b)`; `same(a of I64, b of I64)` is more
// specific than it, as I64 has no subtype. `holds(d of Duo of (T, U), x of T)`
// takes an x of the first argument of d's instance; a Duo whose instance is not
// known leaves T open.
fn void type_variables_written_twice_are_checked_where_the_method_is_selected() @test
{
	Definitions definitions;
	definitions.init();
	defer definitions.free();
	add_test_types(&definitions);
	Workers workers;
	workers.init(test_agents());
	defer workers.free();
	TypeIndex duo = definitions.add_type("Duo", 1, ANY_TYPE, 2);
	TypeIndex duo_of_i64_text = definitions.add_instance(duo, { I64_TYPE, TEXT_TYPE });
	assert(duo == 14 && duo_of_i64_text == 15);
	@pool()
	{
		List{Term*} bodies;
		bodies.init(tmem);
		uint same = definitions.add_function("same", 2);
		uint holds = definitions.add_function("holds", 2);
		TypeIndex[2][5] parameters = { { ANY_TYPE, ANY_TYPE }, { ANY_TYPE, ANY_TYPE }, { I64_TYPE, I64_TYPE }, { duo, ANY_TYPE },
			{ ANY_TYPE, ANY_TYPE } };
		ushort[][5] variables = { { 2, 0, 0, 1, 0 }, {}, {}, { 2, 0, 1, 0, 1, 0 }, {} };
		uint[5] functions = { same, same, same, holds, holds };
		foreach (index, &types : parameters)
		{
			Term* body = parse_term(tmem, string::tformat("λa.λb.%d", index + 1));
			assert(definitions.add_method(functions[index], (*types)[..], body, variables[index]) == index);
			bodies.push(body);
		}
		assert(definitions.add_method(same, { ANY_TYPE, ANY_TYPE }, bodies[0], variables[0]) == 0,
			"A method with the same parameter types and type variables replaces the one there");
		String[9] sources = {
			`<0 1 2>`, `<0 1 2.5>`, `<0 "a" "b">`, `<0 {12:0} {12:0}>`, `<1 {15:0 1 "a"} 5>`, `<1 {15:0 1 "a"} "x">`,
			`<1 {14:0 1 "a"} "x">`, `(λf.(+ (f 1 2) (f 1 2.5))) (λx.λy.<0 x y>)`, `<0 {10:0} {11:0}>`,
		};
		String[9] values = { "3", "2", "1", "1", "4", "5", "4", "5", "2" };
		foreach (index, source : sources)
		{
			Term* term = parse_term(tmem, source);
			foreach (pool : (Workers*[]){ null, &workers })
			{
				Reduction reduction;
				Term* got = reduce_together(tmem, term, &reduction, 1_000_000, pool, &definitions);
				assert(got != null && got.to_string(tmem) == values[index], "%s gave %s on %d agents", source,
					got ? got.to_string(tmem) : "nothing", pool ? pool.agents.len : 1);
			}
			ReferenceReduction reference = reduce_by_substitution(tmem, term, 1_000_000, 10_000_000, &definitions, bodies.array_view());
			assert(reference.normal_form != null && reference.normal_form.to_string(tmem) == values[index],
				"%s: substitution gave %s", source, reference.normal_form ? reference.normal_form.to_string(tmem) : "nothing");
		}
	};
}

// Regression (CORE-01): a type variable that appears inside an instance only enforces
// subtyping against the instance argument, so `f(a of T, b of T, c of Box of T)` accepts
// `(I64, F64, Box of Number)` while `f(a of T, b of T, c of Box)` requires exact equality
// of `a` and `b` and rejects it. Therefore the second is NOT more specific than the first.
fn void instance_bound_type_variable_does_not_imply_exact_type_variable() @test
{
	Definitions definitions;
	definitions.init();
	defer definitions.free();
	add_test_types(&definitions);
	TypeIndex box = definitions.add_type("Box", 1, ANY_TYPE, 1);
	TypeIndex box_of_number = definitions.add_instance(box, { NUMBER_TYPE });
	TypeIndex box_of_i64 = definitions.add_instance(box, { I64_TYPE });
	@pool()
	{
		uint f = definitions.add_function("f", 3);
		Term* body_exact = parse_term(tmem, "λa.λb.λc.1");
		Term* body_instance = parse_term(tmem, "λa.λb.λc.2");
		// Method 0: f(a of T, b of T, c of Box) — T has no instance place (exact equality)
		uint m_exact = definitions.add_method(f, { ANY_TYPE, ANY_TYPE, box }, body_exact, { 2, 0, 0, 1, 0 });
		// Method 1: f(a of T, b of T, c of Box of T) — T has an instance place (subtype bound)
		uint m_instance = definitions.add_method(f, { ANY_TYPE, ANY_TYPE, box }, body_instance, { 3, 0, 0, 1, 0, 2, 1, 0 });
		uint selected;
		// On (I64, F64, Box of Number): only m_instance accepts.
		assert(definitions.select_method(f, { I64_TYPE, F64_TYPE, box_of_number }, &selected) && selected == m_instance,
			"instance-bound method should accept (I64, F64, Box of Number)");
		// On (I64, I64, Box of I64): both accept and neither is more specific (ambiguous).
		assert(!definitions.select_method(f, { I64_TYPE, I64_TYPE, box_of_i64 }, &selected),
			"neither method accepts a subset of the other, so (I64, I64, Box of I64) must be ambiguous");
		assert(m_exact != m_instance);
	};
}
