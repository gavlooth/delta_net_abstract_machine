module mito;

// Sums the `element_count` numbers 0, 1, .. of an array by reading them one by
// one in a tail-recursive loop, sum_from(a of Array, i of I64, s of I64), and
// returns how often rules ran; `cells_used` gets the most cells the net held.
fn ulong sum_array_by_index(uint element_count, uint* cells_used) @private
{
	Definitions definitions;
	definitions.init();
	defer definitions.free();
	ulong rules;
	@pool()
	{
		definitions.add_method(definitions.add_function("sum_from", 3), { ARRAY_TYPE, I64_TYPE, I64_TYPE },
			parse_term(tmem, `λa.λi.λs.[(< i (# a)) s <0 a (+ i 1) (+ s (@ a i))>]`));
		DString source;
		source.init(tmem);
		source.append("<0 #[");
		for (uint element = 0; element < element_count; element++) source.appendf(" %d", element);
		source.append("] 0 0>");
		Net net;
		net.init();
		defer net.free();
		net.definitions = &definitions;
		encode(&net, parse_term(tmem, source.str_view()));
		Reduction reduction = normalize(&net, 100 * (ulong)element_count + 10_000, TEST_MAX_CELLS);
		assert(reduction.outcome == NORMAL_FORM, "The sum of %d elements did not finish", element_count);
		String expected = string::tformat("%d", (ulong)element_count * ((ulong)element_count - 1) / 2);
		assert(readback(tmem, &net).to_string(tmem) == expected, "The sum of %d elements is wrong", element_count);
		*cells_used = net.used;
		rules = reduction.total();
	};
	return rules;
}

// With the numbers in the store, each turn of the loop reads one element and
// copies one reference, so ten times the elements take about ten times the rules,
// in a net of the same size.
fn void reading_every_element_takes_rules_in_proportion_to_the_length() @test
{
	uint small_cells;
	uint large_cells;
	ulong small = sum_array_by_index(200, &small_cells);
	ulong large = sum_array_by_index(2000, &large_cells);
	assert(large >= 9 * small && large <= 11 * small, "200 elements took %d rules, 2000 took %d", small, large);
	assert(small_cells == large_cells, "The net held %d cells for 200 elements and %d for 2000", small_cells, large_cells);
}

// An array written with numbers only goes into the store as it is encoded, with
// no construction node, so it can have more than 65535 elements.
fn void stored_arrays_can_be_longer_than_a_node() @test
{
	@pool()
	{
		Term*[] elements = alloc::new_array(tmem, Term*, 70_000);
		foreach (uint index, &element : elements) *element = number_term(tmem, index);
		Term* array = array_term(tmem, ANY_TYPE, false, false, elements);
		Reduction reduction;
		Term* length = reduce_on_net(tmem, length_term(tmem, array), &reduction, 1000);
		assert(length != null && length.kind == NUMBER && length.number == 70_000);
		Term* last = reduce_on_net(tmem, at_term(tmem, array, number_term(tmem, 69_999)), &reduction, 1000);
		assert(last != null && last.kind == NUMBER && last.number == 69_999);
	};
}

// Reduces `source` to `expected` and returns how often each rule ran.
fn Reduction reduce_to(String source, String expected) @private
{
	Reduction reduction;
	@pool()
	{
		Term* normal_form = reduce_on_net(tmem, parse_term(tmem, source), &reduction, 1_000_000);
		assert(normal_form != null && normal_form.to_string(tmem) == expected, "%s did not reduce to %s", source, expected);
	};
	return reduction;
}

fn ulong Reduction.times(&self, Rule rule) => self.applied[rule.ordinal];

// An array of numbers or of constructors without fields is stored: reading it is
// one rule with no erasure. Other arrays stay nodes.
fn void stored_arrays_are_read_in_one_rule_without_erasure() @test
{
	Reduction element = reduce_to(`(@ #[0 1 2 3 4 5 6 7 8 9] 7)`, "7");
	assert(element.times(STORED_ELEMENT) == 1 && element.times(ELEMENT_TAKEN) == 0 && element.times(ERASURE) == 0);
	Reduction length = reduce_to(`(# #[0 1 2 3 4 5 6 7 8 9])`, "10");
	assert(length.times(STORED_LENGTH) == 1 && length.times(ERASURE) == 0);
	// Elements that need reducing end in the store when they all turn out plain.
	Reduction computed = reduce_to(`(@ #[(+ 1 2) (* 2 3)] 1)`, "6");
	assert(computed.times(ARRAY_STORED) == 1 && computed.times(STORED_ELEMENT) == 1);
	Reduction bools = reduce_to(`(@ #[(< 1 2) (= 1 2)] 1)`, "{2:0}");
	assert(bools.times(ARRAY_STORED) == 1 && bools.times(STORED_ELEMENT) == 1);
	// Elements of different kinds, or that are not plain, keep the array a node.
	Reduction mixed = reduce_to(`(@ #[1 (< 1 2)] 0)`, "1");
	assert(mixed.times(ARRAY_CONSTRUCTED) == 1 && mixed.times(ELEMENT_TAKEN) == 1 && mixed.times(ERASURE) == 1);
	Reduction fields = reduce_to(`(@ #[{12:0 0} {12:0 1} {12:0 2}] 1)`, "{12:0 1}");
	assert(fields.times(ELEMENT_TAKEN) == 1 && fields.times(ERASURE) >= 2);
	expect_normal_form(`#[1 (λx.x)]`, "#[0: 1 (λa.a)]");
	// An array of stored arrays is a node; taking an inner array leaves the other
	// one a reference fewer.
	Reduction nested = reduce_to(`(@ (@ #[#[1 2] #[3]] 0) 1)`, "2");
	assert(nested.times(ELEMENT_TAKEN) == 1 && nested.times(STORED_ELEMENT) == 1 && nested.times(STORED_ARRAY_ERASURE) == 1);
}

// A shared stored array is one reference per user; each reads it without
// using it up for the others.
fn void shared_stored_arrays_are_copied_as_references() @test
{
	Reduction shared = reduce_to(`(λa.(+ (@ a 0) (@ a 2))) #[5 6 7]`, "12");
	assert(shared.times(STORED_ARRAY_COPY) == 1 && shared.times(STORED_ELEMENT) == 2 && shared.times(ERASURE) == 0);
	reduce_to(`(λa.(+ (@ a 1) (@ a 1))) #[5 6 7]`, "12");
	reduce_to(`(λa.(+ (# a) (@ a 1))) #[(+ 1 1) 6 7]`, "9");
	reduce_to(`(λa.(λb.a) a) #[5 6]`, "#[7: 5 6]");
}

// Reduces `source` and checks how many stored arrays are left in use.
fn void expect_arrays_in_use(String source, uint arrays_in_use) @private
{
	@pool()
	{
		Net net;
		net.init();
		defer net.free();
		encode(&net, parse_term(tmem, source));
		assert(normalize(&net, 1_000_000, TEST_MAX_CELLS).outcome == NORMAL_FORM);
		assert(net.stored_array_references_match(), "%s left wrong stored array counts", source);
		assert(net.arrays.arrays_in_use == arrays_in_use, "%s left %d stored arrays", source, net.arrays.arrays_in_use);
	};
}

// Storage is given back when no reference is left, and used again.
fn void stored_arrays_are_given_back() @test
{
	expect_arrays_in_use(`(# #[1 2 3])`, 0);
	expect_arrays_in_use(`(λa.(+ (@ a 0) (# a))) #[(+ 1 2) 4]`, 0);
	expect_arrays_in_use(`(λa.7) #[1 2]`, 0);
	expect_arrays_in_use(`(@ #[7: 20 22] 2)`, 1);
	expect_arrays_in_use(`{12:0 #[1 2] #[3]}`, 2);
	expect_arrays_in_use(`(λa.{12:0 a a}) #[1 2]`, 1);
	expect_arrays_in_use(`#[1.5 2.5]`, 1);
	expect_arrays_in_use(`(λa.(+ (@ a 0) (@ a 1))) #[1.5 (+ 1.0 1.0)]`, 0);

	// A loop that makes and reads a new stored array every turn keeps one block
	// of words and one entry.
	Definitions definitions;
	definitions.init();
	defer definitions.free();
	@pool()
	{
		definitions.add_method(definitions.add_function("count_down", 1), { I64_TYPE },
			parse_term(tmem, `λn.[(= n 0) <0 (- (@ #[n n] 1) 1)> 0]`));
		uint[2] words;
		uint[2] entries;
		long[2] counts = { 100, 10_000 };
		foreach (index, count : counts)
		{
			Net net;
			net.init();
			defer net.free();
			net.definitions = &definitions;
			Term*[] arguments = { number_term(tmem, count) };
			encode(&net, call_term(tmem, 0, arguments));
			assert(normalize(&net, 100 * (ulong)count, TEST_MAX_CELLS).outcome == NORMAL_FORM);
			assert(net.stored_array_references_match() && net.arrays.arrays_in_use == 0);
			words[index] = net.arrays.word_count;
			entries[index] = net.arrays.array_count;
		}
		assert(words[0] == words[1] && entries[0] == entries[1], "The store grew from %d to %d words", words[0], words[1]);
	};
}

fn void arrays_are_constructed_and_read() @test
{
	expect_normal_form(`#[20 22]`, "#[7: 20 22]");
	expect_normal_form(`(# #[20 22])`, "2");
	expect_normal_form(`(@ #[7: 20 22] 1)`, "22");
	expect_normal_form(`(@ #[20 22] 0)`, "20");
	expect_normal_form(`(@ #[1 2] (+ 0 1))`, "2");
	expect_normal_form(`#[7:]`, "#[7:]");
	expect_normal_form(`(# #[7:])`, "0");
	// Elements are reduced until their type shows, and no further.
	expect_normal_form(`#[((λx.x) 3) (< 1 2)]`, "#[0: 3 {2:1}]");
	expect_normal_form(`(@ #[(λx.x) (λx.x x)] 0)`, "λa.a");
	expect_normal_form(`(# #[{12:0 ((λx.x x) (λx.x x))}])`, "1");
	// Arrays of arrays.
	expect_normal_form(`#[#[1] #[7:]]`, "#[4: #[7: 1] #[7:]]");
	expect_normal_form(`(@ (@ #[#[1 2] #[3]] 0) 1)`, "2");
}

// A node array's element is taken by one rule whatever its length; the other
// elements are erased.
fn void an_element_is_taken_in_one_step() @test
{
	expect_rule_counts(`(@ #[{12:0 0} {12:0 1} {12:0 2} {12:0 3}] 2)`, "{12:0 2}", ELEMENT_TAKEN, 1, ERASURE, 3);
	expect_rule_counts(`(# #[{12:0 0} {12:0 1} {12:0 2} {12:0 3}])`, "4", ARRAY_LENGTH, 1, ERASURE, 4);
}

// A shared array is copied by replicators; an element taken from it may be
// shared too.
fn void shared_arrays_are_read_by_each_user() @test
{
	expect_normal_form(`(λa.(+ (@ a 0) (# a))) #[(+ 1 2) 4]`, "5");
	expect_normal_form(`(λa.(+ (@ a 0) (@ a 0))) #[(+ 1 2)]`, "6");
	expect_normal_form(`(λe.(+ e e)) (@ #[5 6] 1)`, "12");
	expect_normal_form(`(λf.(+ (f 0) (f 1))) (λi.(@ #[10 20] i))`, "30");
	expect_normal_form(`(λa.[(@ a 0) (λf.f 1) 2]) #[{12:0 (λx.x)} {12:0 2}]`, "1");
}

// Errors stay in the net unreduced, with what can be reduced around them reduced.
fn void wrong_array_uses_stay_in_the_net() @test
{
	expect_normal_form(`(# #[7: 20 (< 1 2)])`, "(# #[7: 20 {2:1}])");
	expect_normal_form(`(# #[x 1])`, "(# #[x 1])");
	expect_normal_form(`(@ #[7: 20 22] 2)`, "(@ #[7: 20 22] 2)");
	expect_normal_form(`(@ #[7: 20 22] -1)`, "(@ #[7: 20 22] -1)");
	expect_normal_form(`(@ #[7: 20] (< 1 2))`, "(@ #[7: 20] {2:1})");
	expect_normal_form(`(# 5)`, "(# 5)");
	expect_normal_form(`(@ 5 0)`, "(@ 5 0)");
}

// The element type of an array without one is the most specific type its
// elements share; an array's own type, for dispatch, is Array.
fn void array_element_types_and_dispatch() @test
{
	Definitions definitions;
	definitions.init();
	defer definitions.free();
	add_test_types(&definitions);
	@pool()
	{
		uint describe = definitions.add_function("describe", 1);
		definitions.add_method(describe, { ARRAY_TYPE }, parse_term(tmem, `λa.(# a)`));
		definitions.add_method(describe, { I64_TYPE }, parse_term(tmem, `λn.n`));
	};
	expect_normal_form(`#[{10:0 1} {11:0}]`, "#[8: {10:0 1} {11:0}]", &definitions);
	expect_normal_form(`#[{10:0 1} {10:0 2}]`, "#[10: {10:0 1} {10:0 2}]", &definitions);
	expect_normal_form(`#[8: {10:0 1} {11:0}]`, "#[8: {10:0 1} {11:0}]", &definitions);
	expect_normal_form(`(# #[9: {10:0 1} {11:0}])`, "(# #[9: {10:0 1} {11:0}])", &definitions);
	expect_normal_form(`<0 #[1 2 3]>`, "3", &definitions);
	expect_normal_form(`<0 4>`, "4", &definitions);
	expect_normal_form(`<0 #[7: 1 x]>`, "<0 #[7: 1 x]>", &definitions);
	// I64s and F64s share Number. Such an array is a node array: a stored
	// array's words are read by one element kind for the whole array.
	expect_normal_form(`#[1 1.5]`, "#[1: 1 1.5]", &definitions);
	expect_normal_form(`#[(+ 1 2) (* 0.5 3.0)]`, "#[1: 3 1.5]");
	expect_rule_counts(`(@ #[(+ 1 2) (* 0.5 3.0)] 1)`, "1.5", ELEMENT_TAKEN, 1, ARRAY_CONSTRUCTED, 1);
	// Numbers of one type in an array typed Number are stored.
	expect_normal_form(`#[1: 1 2]`, "#[1: 1 2]");
	expect_rule_counts(`(@ #[1: (+ 1 2) 5] 0)`, "3", ARRAY_STORED, 1, STORED_ELEMENT, 1);
	expect_normal_form(`(# #[1: 1 (< 1 2)])`, "(# #[1: 1 {2:1}])");
}

// An update of a stored array that no other node refers to writes the word
// where the array is; with another reference alive it writes a copy, and the
// other holder never sees the change.
fn void an_update_copies_a_stored_array_exactly_when_it_is_shared() @test
{
	Reduction alone = reduce_to(`(! #[1 2 3] 0 9)`, "#[7: 9 2 3]");
	assert(alone.times(STORED_ELEMENT_WRITTEN) == 1 && alone.times(STORED_ARRAY_COPIED_FOR_UPDATE) == 0);
	assert(alone.times(UPDATE_OPERAND) == 2 && alone.total() == 3, "an update took %d rules", alone.total());
	Reduction shared = reduce_to(`(λa.{12:0 (! a 0 9) a}) #[1 2 3]`, "{12:0 #[7: 9 2 3] #[7: 1 2 3]}");
	assert(shared.times(STORED_ARRAY_COPIED_FOR_UPDATE) == 1 && shared.times(STORED_ELEMENT_WRITTEN) == 0);
	Reduction read_after = reduce_to(`(λa.{12:0 (! a 0 9) (@ a 0)}) #[1 2 3]`, "{12:0 #[7: 9 2 3] 1}");
	assert(read_after.times(STORED_ARRAY_COPIED_FOR_UPDATE) == 1);
	// The value, taken before the array, uses up the other reference first.
	Reduction used_up = reduce_to(`(λa.(! a 0 (# a))) #[1 2 3]`, "#[7: 3 2 3]");
	assert(used_up.times(STORED_ARRAY_COPIED_FOR_UPDATE) == 0 && used_up.times(STORED_ELEMENT_WRITTEN) == 1);
	// An update of an update writes the same words again.
	Reduction twice = reduce_to(`(! (! #[1 2 3] 0 7) 2 8)`, "#[7: 7 2 8]");
	assert(twice.times(STORED_ELEMENT_WRITTEN) == 2 && twice.times(STORED_ARRAY_COPIED_FOR_UPDATE) == 0);
	// Two users that both update: the first copies, the second then holds the only reference.
	Reduction both = reduce_to(`(λa.{12:0 (! a 0 7) (! a 1 8)}) #[1 2 3]`, "{12:0 #[7: 7 2 3] #[7: 1 8 3]}");
	assert(both.times(STORED_ARRAY_COPIED_FOR_UPDATE) == 1 && both.times(STORED_ELEMENT_WRITTEN) == 1);
	// An update in a function body copied before it has its operands: each copy updates.
	Reduction copied = reduce_to(`(λf.{12:0 (f 1) (f 2)}) (λx.(! #[0 0] 0 x))`, "{12:0 #[7: 1 0] #[7: 2 0]}");
	assert(copied.times(STORED_ARRAY_COPIED_FOR_UPDATE) == 1 && copied.times(STORED_ELEMENT_WRITTEN) == 1);
	expect_arrays_in_use(`(λa.{12:0 (! a 0 9) a}) #[1 2 3]`, 2);
	expect_arrays_in_use(`(λa.(# (! a 0 9))) #[1 2 3]`, 0);
	expect_arrays_in_use(`(λa.(@ (! a 0 9) 1)) #[1 2 3]`, 0);
}

// An update of an array node relinks one element and erases the one it
// replaces, in one rule whatever the length.
fn void an_update_of_an_array_node_replaces_one_element() @test
{
	expect_rule_counts(`(! #[{12:0 0} {12:0 1} {12:0 2}] 1 {12:0 7})`, "#[12: {12:0 0} {12:0 7} {12:0 2}]", ELEMENT_REPLACED, 1,
		ERASURE, 1);
	expect_normal_form(`(λa.{12:0 (! a 0 5) a}) #[{12:0 1} 2]`, "{12:0 #[0: 5 2] #[0: {12:0 1} 2]}");
	expect_normal_form(`(! #[(λx.x) 2] 0 3)`, "#[0: 3 2]");
	expect_normal_form(`(@ (! #[{12:0 1} 2] 0 (+ 1 2)) 0)`, "3");
}

// The element type of the result is the most specific type the array's
// element type and the value's type share. A value that is not a plain value
// of a stored array's element kind makes the array a node array.
fn void an_update_with_a_value_of_another_type_widens_the_element_type() @test
{
	expect_rule_counts(`(! #[1 2] 0 2.5)`, "#[1: 2.5 2]", STORED_ARRAY_TO_NODES, 1, UPDATE_OPERAND, 2);
	expect_normal_form(`(! #[1 2] 1 {2:1})`, "#[0: 1 {2:1}]");
	expect_normal_form(`(! #[1 2] 1 #[3])`, "#[0: 1 #[7: 3]]");
	expect_normal_form(`(! #[1 2] 0 "a")`, "#[0: \"a\" 2]");
	expect_normal_form(`(! #[1.5 2.5] 0 7)`, "#[1: 7 2.5]");
	// Constructors without fields of two types stay stored, as an array of both would be.
	expect_rule_counts(`(! #[{2:0} {2:1}] 0 {11:1})`, "#[0: {11:1} {2:1}]", STORED_ELEMENT_WRITTEN, 1, UPDATE_OPERAND, 2);
	// The element type stays as wide as it was.
	expect_normal_form(`(! #[1 2.5] 1 3)`, "#[1: 1 3]");
}

// An update with an index outside the array, of what is not an array, or of a
// text stays in the net, as `at` does, with what can be reduced around it reduced.
fn void wrong_updates_stay_in_the_net() @test
{
	expect_normal_form(`(! #[7: 20 22] 2 1)`, "(! #[7: 20 22] 2 1)");
	expect_normal_form(`(! #[7: 20 22] -1 1)`, "(! #[7: 20 22] -1 1)");
	expect_normal_form(`(! #[7:] 0 1)`, "(! #[7:] 0 1)");
	expect_normal_form(`(! 5 0 1)`, "(! 5 0 1)");
	expect_normal_form(`(! "ab" 0 1)`, "(! \"ab\" 0 1)");
	expect_normal_form(`(! #[1 2] 1.0 3)`, "(! #[7: 1 2] 1.0 3)");
	expect_normal_form(`(! #[1 2] 0 x)`, "(! #[7: 1 2] 0 x)");
	expect_normal_form(`(! #[1 2] x (+ 1 2))`, "(! #[7: 1 2] x 3)");
	expect_normal_form(`(! #[1 2] (+ 0 1) (* 2 3))`, "#[7: 1 6]");
	expect_arrays_in_use(`(! #[7: 20 22] 2 1)`, 1);
}

// A replicator that copies an update after it took its index and its value
// leaves them behind replicators; the update keeps what it needs of them, so
// it changes the array as soon as it meets it, before the walk would reduce
// elements that the update drops. Normal order takes three beta reductions here.
fn void an_update_copied_after_taking_its_operands_does_not_wait_for_them() @test
{
	@pool()
	{
		Reduction reduction;
		Term* normal_form = reduce_on_net(tmem, parse_term(tmem,
			`λa.(λb.{12:0 (b #[0: (λc.(λd.1 d) -1)]) (b #[0: (λc.c) (λc.c)])}) (λb.(! b 0 -2))`), &reduction, 10_000);
		assert(normal_form.to_string(tmem) == "λa.{12:0 #[0: -2] #[0: -2 (λb.b)]}", "got %s", normal_form.to_string(tmem));
		assert(reduction.times(FAN_ANNIHILATION) == 3, "%d beta reductions", reduction.times(FAN_ANNIHILATION));
	};
}

// A literal array in a method body is put into the net as a copy for each
// call, so an update of it, in place, never changes the body: called twice,
// each call starts from the array as written.
fn void an_update_of_a_literal_in_a_method_body_leaves_the_body_as_written() @test
{
	Definitions definitions;
	definitions.init();
	defer definitions.free();
	@pool()
	{
		definitions.add_method(definitions.add_function("set_first", 1), { I64_TYPE }, parse_term(tmem, `λn.(! #[1 2 3] 0 n)`));
		Reduction reduction;
		Term* both = reduce_on_net(tmem, parse_term(tmem, `{12:0 <0 5> <0 6>}`), &reduction, 10_000, &definitions);
		assert(both.to_string(tmem) == "{12:0 #[7: 5 2 3] #[7: 6 2 3]}", "got %s", both.to_string(tmem));
		assert(reduction.times(STORED_ELEMENT_WRITTEN) == 2 && reduction.times(STORED_ARRAY_COPIED_FOR_UPDATE) == 0);
		Term* again = reduce_on_net(tmem, parse_term(tmem, `<0 7>`), &reduction, 10_000, &definitions);
		assert(again.to_string(tmem) == "#[7: 7 2 3]", "got %s", again.to_string(tmem));
		uint bodies_arrays = 0;
		foreach (uint array, entry : definitions.arrays.entries())
		{
			if (entry.references == 0) continue;
			bodies_arrays++;
			assert(entry.length == 3 && *definitions.arrays.word(array, 0) == 1 && *definitions.arrays.word(array, 1) == 2
				&& *definitions.arrays.word(array, 2) == 3, "the body's array changed");
		}
		assert(bodies_arrays == 1);
	};
}

// A loop that updates an array that nothing else holds writes each word in
// place: one rule per update besides taking the operands, no copy, and a net
// and a store of one size whatever the number of turns.
fn void a_loop_of_updates_runs_in_a_net_of_one_size() @test
{
	Definitions definitions;
	definitions.init();
	defer definitions.free();
	@pool()
	{
		definitions.add_method(definitions.add_function("fill", 2), { ARRAY_TYPE, I64_TYPE },
			parse_term(tmem, `λa.λn.[(= n 0) <0 (! a (% n 100) n) (- n 1)> a]`));
		DString array;
		array.init(tmem);
		DString expected;
		expected.init(tmem);
		array.append("#[");
		expected.append("#[7: 100");
		for (uint element = 0; element < 100; element++) array.appendf(" %d", element);
		for (uint element = 1; element < 100; element++) expected.appendf(" %d", element);
		array.append("]");
		expected.append("]");
		uint[2] cells;
		uint[2] words;
		long[2] turns = { 1_000, 20_000 };
		foreach (index, count : turns)
		{
			Net net;
			net.init();
			defer net.free();
			net.definitions = &definitions;
			encode(&net, parse_term(tmem, string::tformat("<0 %s %d>", array.str_view(), count)));
			Reduction reduction = normalize(&net, 100 * (ulong)count, TEST_MAX_CELLS);
			assert(reduction.outcome == NORMAL_FORM && readback(tmem, &net).to_string(tmem) == expected.str_view());
			assert(reduction.times(STORED_ELEMENT_WRITTEN) == (ulong)count && reduction.times(STORED_ARRAY_COPIED_FOR_UPDATE) == 0);
			assert(net.stored_array_references_match());
			cells[index] = net.used;
			words[index] = net.arrays.word_count;
		}
		assert(cells[0] == cells[1] && words[0] == words[1], "%d and %d turns used %d and %d cells, %d and %d words", turns[0], turns[1],
			cells[0], cells[1], words[0], words[1]);
	};
}

// A stored array may be longer than 65535 elements, the most ports a node of
// another kind has; an update that puts in a value the store cannot hold
// makes an array node of all of them. At 65,535, 65,536 and 65,537 elements
// the machine gives what substitution gives, on one thread and on agents:
// the array itself, an element read from it, and a copy kept by another user.
fn void updates_of_stored_arrays_longer_than_a_node_agree_with_substitution() @test
{
	Workers two;
	two.init(2);
	defer two.free();
	Workers many;
	many.init(test_agents());
	defer many.free();
	Workers*[3] runs = { null, &two, &many };
	uint[3] lengths = { 65_535, 65_536, 65_537 };
	foreach (length : lengths)
	{
		@pool()
		{
			Term*[] elements = alloc::new_array(tmem, Term*, length);
			foreach (uint index, &element : elements) *element = number_term(tmem, index);
			Term* array = array_term(tmem, ANY_TYPE, false, false, elements);
			Term* last = number_term(tmem, (long)length - 1);
			Term* changed = update_term(tmem, array, last, bool_term(tmem, true));
			Term*[] uses = alloc::new_array(tmem, Term*, 2);
			uses[0] = update_term(tmem, bound_variable(tmem, 0), number_term(tmem, 0), f64_term(tmem, 0.5));
			uses[1] = at_term(tmem, bound_variable(tmem, 0), last);
			Term*[3] terms = {
				changed,
				at_term(tmem, changed, last),
				application(tmem, abstraction(tmem, constructor_term(tmem, PAIR_TYPE, 0, uses)), array),
			};
			foreach (index, term : terms)
			{
				ReferenceReduction reference = reduce_by_substitution(tmem, term, 10, 1_000_000);
				assert(reference.normal_form != null, "%d elements, term %d: substitution gave up", length, index);
				foreach (workers : runs)
				{
					Reduction reduction;
					Term* got = reduce_together(tmem, term, &reduction, 100_000, workers, null);
					assert(got != null && got.equals(reference.normal_form), "%d elements, term %d, %d agents: another result", length,
						index, workers ? workers.agents.len : 1);
					assert(reduction.applied[Rule.STORED_ARRAY_TO_NODES.ordinal] == 1, "%d elements, term %d: no array node made", length, index);
				}
			}
		};
	}
}
