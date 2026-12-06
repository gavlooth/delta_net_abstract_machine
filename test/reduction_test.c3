module mito;
import std::io;
import std::collections::list;

// Tests run with a small net: 2^20 cells is 8 MiB.
const uint TEST_MAX_CELLS = 1 << 20;

// Reduces `term` on the net machine and returns the term read back from the
// normal net, or null when a limit stopped the reduction. Either way the stored
// arrays' reference counts must equal the references in the net.
fn Term* reduce_on_net(Allocator allocator, Term* term, Reduction* reduction, ulong max_interactions,
	Definitions* definitions = null)
{
	Net net;
	net.init();
	defer net.free();
	net.definitions = definitions;
	encode(&net, term);
	assert(net.every_wire_is_mutual(), "Encoding left a one-sided wire");
	*reduction = normalize(&net, max_interactions, TEST_MAX_CELLS);
	assert(net.stored_array_references_match(), "Reducing %s left wrong stored array counts", term.to_string(tmem));
	assert(net.free_lists_match_their_counts(), "Reducing %s left wrong free list counts", term.to_string(tmem));
	if (reduction.outcome != NORMAL_FORM) return null;
	assert(net.every_wire_is_mutual(), "Reducing %s left a one-sided wire", term.to_string(tmem));
	Term* normal_form = readback(allocator, &net);
	assert(normal_form != null, "The reduced net is not canonical");
	return normal_form;
}

fn void expect_normal_form(String source, String expected, Definitions* definitions = null) @private
{
	@pool()
	{
		Term* term = parse_term(tmem, source);
		assert(term != null, "Could not parse %s", source);
		Reduction reduction;
		Term* normal_form = reduce_on_net(tmem, term, &reduction, 1_000_000, definitions);
		assert(normal_form != null, "%s did not reach a normal form", source);
		String printed = normal_form.to_string(tmem);
		assert(printed == expected, "%s reduced to %s, expected %s", source, printed, expected);
	};
}

fn void encoding_then_reading_back_gives_the_same_term() @test
{
	String[] sources = {
		`λx.x`, `λx.λy.x`, `λx.λy.y`, `λx.x x`, `λf.λx.f (f (f x))`, `λx.λy.λz.x z (y z)`,
		`f (λx.g x x) y`, `λx.y`, `(λx.x) (λx.x)`, `λf.(λx.f (x x)) (λx.f (x x))`,
		`λx.(λy.x y) (λz.z x x)`, `λa.λb.λc.a (λd.b d a) c`,
		`λx.{10:0 x {2:1}}`, `λx.<1 x (λy.<0 y>) 3>`, `λx.[(< x 1) <2 x> {12:0 x x}]`,
		`λx.#[1: x 2]`, `λx.#[x (λy.y)]`, `#[3:]`, `λx.(@ #[x x] (# x))`, `λx.(! x 1 #[x])`, `λx.(! #[x 2] (# x) x)`,
	};
	foreach (source : sources)
	{
		@pool()
		{
			Term* term = parse_term(tmem, source);
			Net net;
			net.init();
			defer net.free();
			encode(&net, term);
			assert(net.every_wire_is_mutual());
			Term* back = readback(tmem, &net);
			assert(back != null && back.equals(term), "%s read back as something else", source);
		};
	}
}

fn void parser_binds_variables_and_folds_applications_to_the_left() @test
{
	@pool()
	{
		Term* term = parse_term(tmem, `λx.λy.x y z (\x.x)`);
		assert(term.to_string(tmem) == "λa.λb.a b z (λc.c)");
		Term* shadowed = parse_term(tmem, `λx.λx.x`);
		assert(shadowed.body.body.kind == BOUND_VARIABLE && shadowed.body.body.index == 0);
		assert(parse_term(tmem, `a b c`).function.function.name == "a");
	};
}

fn void known_terms_reduce_to_their_normal_forms() @test
{
	expect_normal_form(`(λx.x) y`, "y");
	expect_normal_form(`(λx.λy.x) a b`, "a");
	expect_normal_form(`(λx.x x) (λy.y)`, "λa.a");
	// Erasure: the discarded argument has no normal form and must not be reduced.
	expect_normal_form(`(λx.λy.y) ((λx.x x) (λx.x x))`, "λa.a");
	// Church numerals: 2^2, 2^3, 3 * 3 via composition, 2 + 3.
	expect_normal_form(`(λf.λx.f (f x)) (λf.λx.f (f x))`, "λa.λb.a (a (a (a b)))");
	expect_normal_form(`(λn.n (λf.λx.f (f x))) (λf.λx.f (f (f x)))`, "λa.λb.a (a (a (a (a (a (a (a b)))))))");
	expect_normal_form(`(λm.λn.λf.m (n f)) (λf.λx.f (f (f x))) (λf.λx.f (f (f x)))`,
		"λa.λb.a (a (a (a (a (a (a (a (a b))))))))");
	expect_normal_form(`(λm.λn.λf.λx.m f (n f x)) (λf.λx.f (f x)) (λf.λx.f (f (f x)))`, "λa.λb.a (a (a (a (a b))))");
	// Free variables stay, shared or not.
	expect_normal_form(`(λx.x x) y`, "y y");
	expect_normal_form(`(λx.f x x) (g y)`, "f (g y) (g y)");
	expect_normal_form(`(λx.λy.x y x) (λz.z) w`, "w (λa.a)");
	// The predecessor of 3 with pairs, which exercises erasure and sharing together.
	expect_normal_form(
		`(λn.λf.λx.n (λg.λh.h (g f)) (λu.x) (λu.u)) (λf.λx.f (f (f x)))`,
		"λa.λb.a (a b)");
}

fn void term_without_normal_form_stops_at_the_interaction_limit() @test
{
	@pool()
	{
		Reduction reduction;
		assert(reduce_on_net(tmem, parse_term(tmem, `(λx.x x) (λx.x x)`), &reduction, 10_000) == null);
		assert(reduce_on_net(tmem, parse_term(tmem, `λf.(λx.f (x x)) (λx.f (x x))`), &reduction, 10_000) == null);
	};
}

fn void expect_rule_counts(String source, String expected, Rule rule, ulong times, Rule other, ulong at_least) @private
{
	@pool()
	{
		Reduction reduction;
		Term* normal_form = reduce_on_net(tmem, parse_term(tmem, source), &reduction, 1_000_000);
		assert(normal_form != null && normal_form.to_string(tmem) == expected, "%s did not reduce to %s", source, expected);
		assert(reduction.applied[rule.ordinal] == times, "%s: %s ran %d times", source, rule, reduction.applied[rule.ordinal]);
		assert(reduction.applied[other.ordinal] >= at_least, "%s: %s ran %d times", source, other, reduction.applied[other.ordinal]);
	};
}

// A dropped subnet is erased during the reduction without being reduced, even
// one that has no normal form; a shared one only when every user has dropped it.
fn void dropped_subnets_are_erased_without_being_reduced() @test
{
	expect_rule_counts(`(λx.7) ((λx.x x) (λx.x x))`, "7", FAN_ANNIHILATION, 1, RESULT_ERASURE, 1);
	expect_rule_counts(`(λx.(+ ((λu.1) x) ((λu.2) x))) ((λz.z z) (λz.z z))`, "3", FAN_ANNIHILATION, 3, REPLICATOR_DECAY, 1);
	expect_rule_counts(`(λx.(+ ((λu.1) x) x)) (+ 2 3)`, "6", ARITHMETIC, 2, REPLICATOR_DECAY, 1);
	expect_rule_counts(`(λx.λy.y) (λz.(+ z ((λw.w w) (λw.w w))))`, "λa.a", FAN_ANNIHILATION, 1, ERASURE, 1);
}

// What a random term is made of besides abstractions and applications.
enum Contents { ONLY_LAMBDA, NUMBERS, NUMBERS_AND_CONSTRUCTORS, CALLS, ARRAYS, F64_NUMBERS, TEXTS }

// The types the tests declare, after the eight every Definitions starts with.
const TypeIndex SHAPE_TYPE = 8;   // abstract
const TypeIndex ROUND_TYPE = 9;   // abstract, a Shape
const TypeIndex CIRCLE_TYPE = 10; // a Round, with one constructor
const TypeIndex SQUARE_TYPE = 11; // a Shape, with two constructors
const TypeIndex PAIR_TYPE = 12;   // one constructor
const TypeIndex LIST_TYPE = 13;   // two constructors: the empty list, tag 0, and a head before a list, tag 1

fn void add_test_types(Definitions* definitions)
{
	TypeIndex[] added = {
		definitions.add_abstract_type("Shape"),
		definitions.add_abstract_type("Round", SHAPE_TYPE),
		definitions.add_type("Circle", 1, ROUND_TYPE),
		definitions.add_type("Square", 2, SHAPE_TYPE),
		definitions.add_type("Pair", 1),
		definitions.add_type("List", 2),
	};
	foreach (index, type : added) assert(type == SHAPE_TYPE + index, "The test types are not at their indexes");
}

// The instances random programs add after the test types: Box takes a
// parameter, and `Box of Circle` is a `Box of Shape`; arrays of Numbers, of
// I64s and of Shapes dispatch as those instances of Array. Duo takes two
// parameters: `Duo of (Shape, Any)` and `Duo of (Any, Number)` are named,
// their meet `Duo of (Shape, Number)` is added for them, and `Duo of (Circle,
// I64)` is a subtype of all three; arrays of Duos whose first argument is a
// Shape are an instance of Array too.
const TypeIndex BOX_TYPE = 14;             // one constructor; takes a parameter
const TypeIndex BOX_OF_SHAPE_TYPE = 15;
const TypeIndex BOX_OF_CIRCLE_TYPE = 16;   // a Box of Shape
const TypeIndex ARRAY_OF_NUMBER_TYPE = 17;
const TypeIndex ARRAY_OF_I64_TYPE = 18;    // an Array of Number
const TypeIndex ARRAY_OF_SHAPE_TYPE = 19;
const TypeIndex DUO_TYPE = 20;             // one constructor; takes two parameters
const TypeIndex DUO_OF_SHAPE_ANY_TYPE = 21;
const TypeIndex DUO_OF_ANY_NUMBER_TYPE = 22;
const TypeIndex DUO_OF_CIRCLE_I64_TYPE = 23;
const TypeIndex ARRAY_OF_DUO_OF_SHAPE_ANY_TYPE = 24;
const TypeIndex DUO_OF_SHAPE_NUMBER_TYPE = 25;  // the meet of Duo of (Shape, Any) and Duo of (Any, Number)

fn void add_test_instances(Definitions* definitions)
{
	TypeIndex[] added = {
		definitions.add_type("Box", 1, ANY_TYPE, 1),
		definitions.add_instance(BOX_TYPE, { SHAPE_TYPE }),
		definitions.add_instance(BOX_TYPE, { CIRCLE_TYPE }),
		definitions.add_instance(ARRAY_TYPE, { NUMBER_TYPE }),
		definitions.add_instance(ARRAY_TYPE, { I64_TYPE }),
		definitions.add_instance(ARRAY_TYPE, { SHAPE_TYPE }),
		definitions.add_type("Duo", 1, ANY_TYPE, 2),
		definitions.add_instance(DUO_TYPE, { SHAPE_TYPE, ANY_TYPE }),
		definitions.add_instance(DUO_TYPE, { ANY_TYPE, NUMBER_TYPE }),
		definitions.add_instance(DUO_TYPE, { CIRCLE_TYPE, I64_TYPE }),
		definitions.add_instance(ARRAY_TYPE, { DUO_OF_SHAPE_ANY_TYPE }),
	};
	foreach (index, type : added) assert(type == BOX_TYPE + index, "The test instances are not at their indexes");
	assert(definitions.add_meets_of_instances() && definitions.types.len() == DUO_OF_SHAPE_NUMBER_TYPE + 1
		&& definitions.text_of(definitions.types[DUO_OF_SHAPE_NUMBER_TYPE].name) == "Duo of (Shape, Number)",
		"The meet of the test instances is not added");
}

struct RandomTerms @private
{
	Allocator allocator;
	ulong state;
	Contents contents;
	Definitions* definitions;  // CALLS: the generic functions calls are made to
	uint callable_functions;   // calls go to the functions at indexes below this
	uint functions_that_end_the_run;  // CALLS: functions 0 to this less one end the run (see `RandomTerms.program`)
	uint shares_in_a_body_and_outside; // drawn by `shared_in_a_body_and_outside`
	uint functions_shared_in_a_body_and_outside; // of those, N a function whose copies share a stuck body
	bool closed;               // no free variables, as in a method's body
}

fn uint RandomTerms.below(&self, uint limit)
{
	self.state = self.state * 6364136223846793005 + 1442695040888963407;
	return (uint)((self.state >> 33) % limit);
}

// `count` terms that share `size` between them.
fn Term*[] RandomTerms.terms(&self, uint count, uint size, uint binders)
{
	Term*[] terms = alloc::new_array(self.allocator, Term*, count);
	foreach (&term : terms) *term = self.term(max((uint)1, size / max((uint)1, count)), binders);
	return terms;
}

fn Term* RandomTerms.term(&self, uint size, uint binders)
{
	if (size <= 1)
	{
		if (self.contents != ONLY_LAMBDA && self.below(3) == 0) return self.number_or_text();
		if (binders > 0 && (self.closed || self.below(8) != 0)) return bound_variable(self.allocator, self.below(binders));
		String[] names = { "p", "q" };
		return free_variable(self.allocator, names[self.below(2)]);
	}
	if (self.functions_that_end_the_run > 0 && size >= 4 && self.below(5) == 0) return self.shared_in_a_body_and_outside(size, binders);
	if (self.below(5) < 2) return abstraction(self.allocator, self.term(size - 1, binders + 1));
	if (self.contents != ONLY_LAMBDA && self.contents != NUMBERS && self.contents != F64_NUMBERS && self.contents != TEXTS
		&& self.below(3) == 0)
	{
		if (self.below(2) == 0) return self.constructor(size, binders);
		Term* inspected = self.term(1 + self.below(size - 1), binders);
		return match_term(self.allocator, inspected, self.terms(1 + self.below(3), size - 1, binders));
	}
	if (self.contents == CALLS && self.callable_functions > 0 && self.below(3) == 0)
	{
		return self.below(3) == 0 ? self.shared_call(size, binders) : self.call(size, binders);
	}
	if (self.contents == ARRAYS && self.below(2) == 0) return self.array_use(size, binders);
	if (self.contents == TEXTS && self.below(3) == 0) return self.text_use(size, binders);
	uint left_size = 1 + self.below(size - 1);
	Term* left = self.term(left_size, binders);
	Term* right = self.term(size - left_size, binders);
	if (self.contents != ONLY_LAMBDA && self.below(3) == 0)
	{
		return operation_term(self.allocator, Operation::from_ordinal(self.below(Operation::values.len)), left, right);
	}
	return application(self.allocator, left, right);
}

// A small I64; with F64s, half of the numbers are F64s drawn so that some
// operations overflow, divide by zero or meet an infinity, a NaN or a zero of
// either sign. With texts, half of the values drawn are texts, and a quarter
// each I64s and F64s. With calls and arrays, a quarter of the numbers are
// F64s, so that methods for Number and arrays of both kinds of number occur.
fn Term* RandomTerms.number_or_text(&self)
{
	if (self.contents == TEXTS && self.below(2) == 0) return self.text();
	uint draws_per_f64 = 0;
	if (self.contents == F64_NUMBERS || self.contents == TEXTS) draws_per_f64 = 2;
	if (self.contents == CALLS || self.contents == ARRAYS) draws_per_f64 = 4;
	if (draws_per_f64 == 0 || self.below(draws_per_f64) < draws_per_f64 - 1) return number_term(self.allocator, (long)self.below(7) - 3);
	double[12] drawn = { 0.0, -0.0, 0.5, -1.5, 2.0, 3.0, 0.1, 1e308, -1e308, 1e-310, 0.0, 0.0 };
	uint which = self.below(drawn.len + 2);
	if (which == drawn.len) return f64_term(self.allocator, bitcast(0x7FF0_0000_0000_0000UL, double));
	if (which == drawn.len + 1) return f64_term(self.allocator, bitcast(0x7FF8_0000_0000_0000UL, double));
	return f64_term(self.allocator, drawn[which]);
}

// A text with characters of one to four UTF-8 bytes, characters the notation
// escapes, the empty text, and texts that begin others, so that comparisons
// meet equal texts, prefixes and every byte length.
fn Term* RandomTerms.text(&self)
{
	String[10] drawn = { "", "a", "ab", "b", "é", "éa", "日本", "🙂x", "a\"\\\n\t\r", "Zé🙂" };
	return text_term(self.allocator, drawn[self.below(drawn.len)]);
}

// A join of up to three parts, mostly texts and numbers; the length of a join
// or of any term; or a join used twice through a variable:
// (λt.{12:0 (# t) (< t text)}) join, with the Pair type.
fn Term* RandomTerms.text_use(&self, uint size, uint binders)
{
	switch (self.below(3))
	{
		case 0:
			Term* measured = self.below(2) == 0 ? self.join(max((uint)1, size - 1), binders) : self.term(max((uint)1, size - 1), binders);
			return length_term(self.allocator, measured);
		case 1:
			return self.join(size, binders);
		default:
			Term*[] uses = alloc::new_array(self.allocator, Term*, 2);
			uses[0] = length_term(self.allocator, bound_variable(self.allocator, 0));
			Operation comparison = self.below(2) == 0 ? Operation.EQUAL : Operation.LESS;
			uses[1] = operation_term(self.allocator, comparison, bound_variable(self.allocator, 0), self.text());
			Term* user = abstraction(self.allocator, constructor_term(self.allocator, PAIR_TYPE, 0, uses));
			return application(self.allocator, user, self.join(size, binders));
	}
}

// A join of up to three parts, each a text or a number three times in four,
// otherwise any term.
fn Term* RandomTerms.join(&self, uint size, uint binders)
{
	uint part_count = self.below(4);
	uint part_size = max((uint)1, (size - 1) / max((uint)1, part_count));
	Term*[] parts = alloc::new_array(self.allocator, Term*, part_count);
	foreach (&part : parts) *part = self.below(4) == 0 ? self.term(part_size, binders) : self.number_or_text();
	return text_join_term(self.allocator, parts);
}

// A constructor of Bool, Circle, Square or Pair with a tag its type has, and
// in programs with calls also of Box, `Box of Shape`, `Box of Circle`, Duo and
// its four instances.
fn Term* RandomTerms.constructor(&self, uint size, uint binders)
{
	TypeIndex[12] constructed = { BOOL_TYPE, CIRCLE_TYPE, SQUARE_TYPE, PAIR_TYPE, BOX_TYPE, BOX_OF_SHAPE_TYPE, BOX_OF_CIRCLE_TYPE,
		DUO_TYPE, DUO_OF_SHAPE_ANY_TYPE, DUO_OF_ANY_NUMBER_TYPE, DUO_OF_CIRCLE_I64_TYPE, DUO_OF_SHAPE_NUMBER_TYPE };
	TypeIndex type = constructed[self.below(self.contents == CALLS ? constructed.len : 4)];
	ushort tag = type == BOOL_TYPE || type == SQUARE_TYPE ? (ushort)self.below(2) : 0;
	uint field_count = type == BOOL_TYPE ? 0 : self.below(3);
	return constructor_term(self.allocator, type, tag, self.terms(field_count, max((uint)1, size - 1), binders));
}

// A call whose arguments are often values outright, so that methods get selected.
fn Term* RandomTerms.call(&self, uint size, uint binders)
{
	uint function = self.below(self.callable_functions);
	uint arity = self.definitions.functions[function].arity;
	uint argument_size = max((uint)1, (size - 1) / arity);
	Term*[] arguments = alloc::new_array(self.allocator, Term*, arity);
	foreach (&argument : arguments)
	{
		*argument = self.below(2) == 0 ? self.value(argument_size, binders) : self.term(argument_size, binders);
	}
	return call_term(self.allocator, function, arguments);
}

// (λf.{12:0 (f a) (f b)}) (λx.<g .. x ..>): an abstraction holding a call whose
// argument is the abstraction's own variable, used twice, so that a replicator
// copies the call before the call has its arguments.
fn Term* RandomTerms.shared_call(&self, uint size, uint binders)
{
	uint function = self.below(self.callable_functions);
	uint arity = self.definitions.functions[function].arity;
	uint part_size = max((uint)1, size / 4);
	Term*[] arguments = alloc::new_array(self.allocator, Term*, arity);
	uint variable_at = self.below(arity);
	foreach (index, &argument : arguments)
	{
		*argument = index == variable_at ? bound_variable(self.allocator, 0) : self.value(part_size, binders + 1);
	}
	Term* copied = abstraction(self.allocator, call_term(self.allocator, function, arguments));
	Term*[] uses = alloc::new_array(self.allocator, Term*, 2);
	foreach (&use : uses) *use = application(self.allocator, bound_variable(self.allocator, 0), self.value(part_size, binders + 1));
	Term* user = abstraction(self.allocator, constructor_term(self.allocator, PAIR_TYPE, 0, uses));
	return application(self.allocator, user, copied);
}

// (λa.U) N, where U, a Pair or an array of two or three uses of N, uses it at
// least once in the body of an abstraction nobody applies and at least once
// outside every body, in an order drawn at random. The walk then meets the
// shared N first in a body or first outside, and a call that ends the run in
// it ends the run only where it is reached outside. Half of the time U ends
// with a call that ends the run of its own, which ends it only when no call in
// N reached outside comes first. N is a call of a function that ends the run,
// such a call that its arguments make only once applied, a Pair holding such
// a call, a function whose body applies its variable and stays stuck,
// λx.x [n v x], whose copies share that body, or any term. A use applies N
// to the variable of its own abstraction, or outside every body to a value,
// often a call that ends the run or a Pair holding one: applied after a use in
// a body went through the shared body, that argument comes below it.
fn Term* RandomTerms.shared_in_a_body_and_outside(&self, uint size, uint binders)
{
	self.shares_in_a_body_and_outside++;
	uint part_size = max((uint)1, size / 3);
	bool shares_a_function = false;
	Term* shared;
	switch (self.below(5))
	{
		case 0:
			shared = self.call_that_ends_the_run(part_size, binders);
		case 1:
			Term* call = self.call_that_ends_the_run(part_size, binders + 1);
			call.arguments[self.below((uint)call.arguments.len)] = bound_variable(self.allocator, 0);
			shared = application(self.allocator, abstraction(self.allocator, call), self.value(part_size, binders));
		case 2:
			shared = self.pair_holding_a_call_that_ends_the_run(part_size, binders);
		case 3:
			self.functions_shared_in_a_body_and_outside++;
			shares_a_function = true;
			Term*[] arms = alloc::new_array(self.allocator, Term*, 2);
			arms[0] = self.value(part_size, binders + 1);
			arms[1] = bound_variable(self.allocator, 0);
			Term* stuck = match_term(self.allocator, number_term(self.allocator, (long)self.below(5) - 1), arms);
			shared = abstraction(self.allocator, application(self.allocator, bound_variable(self.allocator, 0), stuck));
		default:
			shared = self.term(part_size, binders);
	}
	uint use_count = 2 + self.below(2);
	uint in_a_body_at = self.below(use_count);
	uint outside_at = (in_a_body_at + 1 + self.below(use_count - 1)) % use_count;
	uint call_count = self.below(2);
	Term*[] uses = alloc::new_array(self.allocator, Term*, (usz)use_count + call_count);
	if (call_count > 0) uses[use_count] = self.call_that_ends_the_run(part_size, binders + 1);
	foreach (index, &use : uses[:use_count])
	{
		bool in_a_body = index == in_a_body_at || (index != outside_at && self.below(2) == 0);
		// The shared variable is 0 here and 1 in the body of a use's abstraction.
		// A shared function is applied three times in four.
		switch (shares_a_function && self.below(4) > 0 ? 1 : self.below(3))
		{
			case 0:
				*use = bound_variable(self.allocator, in_a_body ? 1 : 0);
			case 1:
				Term* argument;
				switch (in_a_body ? 0 : self.below(4))
				{
					case 0: argument = in_a_body ? bound_variable(self.allocator, 0) : self.value(part_size, binders + 1);
					case 1: argument = self.call_that_ends_the_run(part_size, binders + 1);
					case 2: argument = self.pair_holding_a_call_that_ends_the_run(part_size, binders + 1);
					default: argument = self.value(part_size, binders + 1);
				}
				*use = application(self.allocator, bound_variable(self.allocator, in_a_body ? 1 : 0), argument);
			default:
				Term*[] fields = alloc::new_array(self.allocator, Term*, 1);
				fields[0] = bound_variable(self.allocator, in_a_body ? 1 : 0);
				*use = constructor_term(self.allocator, PAIR_TYPE, 0, fields);
		}
		if (in_a_body) *use = abstraction(self.allocator, *use);
	}
	Term* user = self.below(2) == 0 ? constructor_term(self.allocator, PAIR_TYPE, 0, uses) : array_term(self.allocator, ANY_TYPE, false, false, uses);
	return application(self.allocator, abstraction(self.allocator, user), shared);
}

// A call of a function that ends the run, its arguments values.
fn Term* RandomTerms.call_that_ends_the_run(&self, uint size, uint binders)
{
	uint function = self.below(self.functions_that_end_the_run);
	uint arity = self.definitions.functions[function].arity;
	Term*[] arguments = alloc::new_array(self.allocator, Term*, arity);
	foreach (&argument : arguments) *argument = self.value(max((uint)1, (size - 1) / arity), binders);
	return call_term(self.allocator, function, arguments);
}

fn Term* RandomTerms.pair_holding_a_call_that_ends_the_run(&self, uint size, uint binders)
{
	Term*[] fields = alloc::new_array(self.allocator, Term*, 1);
	fields[0] = self.call_that_ends_the_run(size, binders);
	return constructor_term(self.allocator, PAIR_TYPE, 0, fields);
}

// A term whose weak head normal form is a value: a number, a constructor, a
// comparison of two numbers, an abstraction, and with calls or arrays an array
// when there is size left for one, so that the nesting ends.
fn Term* RandomTerms.value(&self, uint size, uint binders)
{
	switch (self.below((self.contents == CALLS || self.contents == ARRAYS) && size > 1 ? 5 : 4))
	{
		case 0:
			return self.number_or_text();
		case 1:
			return self.constructor(size, binders);
		case 2:
			Operation comparison = self.below(2) == 0 ? Operation.EQUAL : Operation.LESS;
			return operation_term(self.allocator, comparison,
				number_term(self.allocator, self.below(3)), number_term(self.allocator, self.below(3)));
		case 3:
			return abstraction(self.allocator, self.term(size, binders + 1));
		default:
			return self.array(size, binders);
	}
}

// An array of up to three elements, and at least `least`, mostly values. Half
// of the arrays have an element type, drawn so that some elements do not fit
// it; in programs with calls it may be an instance.
fn Term* RandomTerms.array(&self, uint size, uint binders, uint least = 0)
{
	TypeIndex[12] element_types = { ANY_TYPE, I64_TYPE, BOOL_TYPE, FUNCTION_TYPE, ARRAY_TYPE, SHAPE_TYPE, CIRCLE_TYPE, NUMBER_TYPE,
		ARRAY_OF_I64_TYPE, BOX_OF_SHAPE_TYPE, DUO_OF_SHAPE_ANY_TYPE, DUO_OF_SHAPE_NUMBER_TYPE };
	bool element_type_given = self.below(2) == 0;
	uint element_type_count = self.contents == CALLS ? element_types.len : 8;
	TypeIndex element_type = element_type_given ? element_types[self.below(element_type_count)] : ANY_TYPE;
	uint element_count = least + self.below(4 - least);
	if (!element_type_given && element_count == 0) element_count = 1;
	uint element_size = max((uint)1, (size - 1) / max((uint)1, element_count));
	Term*[] elements = alloc::new_array(self.allocator, Term*, element_count);
	foreach (&element : elements)
	{
		*element = self.below(4) == 0 ? self.term(element_size, binders) : self.value(element_size, binders);
	}
	return array_term(self.allocator, element_type, element_type_given, element_type_given && element_count == 0, elements);
}

// An array, its length, an element at an index from -1 to 3, an array used
// twice through a variable: (λa.{12:0 (@ a i) (# a)}) array, with the Pair
// type, or an update (`RandomTerms.update_use`).
fn Term* RandomTerms.array_use(&self, uint size, uint binders)
{
	Term* array = self.below(3) == 0 ? self.term(max((uint)1, size - 1), binders) : self.array(size, binders);
	Term* position = self.position(size, binders);
	switch (self.below(6))
	{
		case 0:
			return array;
		case 1:
			return length_term(self.allocator, array);
		case 2:
			return at_term(self.allocator, array, position);
		case 3:
			Term*[] uses = alloc::new_array(self.allocator, Term*, 2);
			uses[0] = at_term(self.allocator, bound_variable(self.allocator, 0), number_term(self.allocator, (long)self.below(5) - 1));
			uses[1] = length_term(self.allocator, bound_variable(self.allocator, 0));
			Term* user = abstraction(self.allocator, constructor_term(self.allocator, PAIR_TYPE, 0, uses));
			return application(self.allocator, user, self.array(size, binders));
		default:
			return self.update_use(array, size, binders);
	}
}

// An index: a number from -1 to 3, so that some are outside the array, or
// one time in four any term.
fn Term* RandomTerms.position(&self, uint size, uint binders)
{
	if (self.below(4) == 0) return self.term(max((uint)1, size / 2), binders);
	return number_term(self.allocator, (long)self.below(5) - 1);
}

// An index for an update: 0 or 1 four times in six; once -1 or 3, outside an
// array of up to three elements; once any term.
fn Term* RandomTerms.update_position(&self, uint size, uint binders)
{
	switch (self.below(6))
	{
		case 0: return self.term(max((uint)1, size / 2), binders);
		case 1: return number_term(self.allocator, self.below(2) == 0 ? -1 : 3);
		default: return number_term(self.allocator, self.below(2));
	}
}

// An array for an update: `array`, an array drawn for any use; an array of
// one to three elements; or, half of the time, two or three numbers or Bools,
// which go to the store, so that updates write words where they are.
fn Term* RandomTerms.updated_array(&self, Term* array, uint size, uint binders)
{
	switch (self.below(4))
	{
		case 0:
			return array;
		case 1:
			return self.array(size, binders, 1);
		default:
			Term*[] elements = alloc::new_array(self.allocator, Term*, (sz)2 + self.below(2));
			bool bools = self.below(4) == 0;
			foreach (&element : elements) *element = bools ? bool_term(self.allocator, self.below(2) == 0) : self.number_or_text();
			return array_term(self.allocator, ANY_TYPE, false, false, elements);
	}
}

// A value for an update: a number twice in six, an I64 or an F64, of which
// one does not fit a stored array of the other, which then becomes a node
// array; a Bool, which does not fit a stored array of numbers either; any
// value twice; any term.
fn Term* RandomTerms.update_value(&self, uint size, uint binders)
{
	switch (self.below(6))
	{
		case 0:
		case 1: return self.number_or_text();
		case 2: return bool_term(self.allocator, self.below(2) == 0);
		case 3: return self.term(size, binders);
		default: return self.value(size, binders);
	}
}

// An update (! array i v) of `array` or another array (`updated_array`):
// alone; of an update; of an array used twice through a variable, so that its
// first user changes a copy, (λa.{12:0 (! a i v) a}), with a read or with a
// second update in place of the second `a`, in either order; or in the body
// of an abstraction applied twice, (λf.{12:0 (f v) (f w)}) (λx.(! array i x)),
// whose copies update copies of the same array, or (λx.(! x i v)) applied to
// two arrays.
fn Term* RandomTerms.update_use(&self, Term* array, uint size, uint binders)
{
	Allocator allocator = self.allocator;
	uint part = max((uint)1, size / 3);
	switch (self.below(4))
	{
		case 0:
			return update_term(allocator, self.updated_array(array, size, binders), self.update_position(size, binders),
				self.update_value(part, binders));
		case 1:
			Term* first = update_term(allocator, self.updated_array(array, size, binders), self.update_position(size, binders),
				self.update_value(part, binders));
			return update_term(allocator, first, self.update_position(size, binders), self.update_value(part, binders));
		case 2:
			Term*[] uses = alloc::new_array(allocator, Term*, 2);
			Term* variable = bound_variable(allocator, 0);
			uses[0] = update_term(allocator, variable, self.update_position(part, binders + 1), self.update_value(part, binders + 1));
			switch (self.below(3))
			{
				case 0: uses[1] = variable;
				case 1: uses[1] = at_term(allocator, variable, number_term(allocator, (long)self.below(4)));
				default:
					uses[1] = update_term(allocator, variable, self.update_position(part, binders + 1), self.update_value(part, binders + 1));
			}
			if (self.below(2) == 0) @swap(uses[0], uses[1]);
			Term* user = abstraction(allocator, constructor_term(allocator, PAIR_TYPE, 0, uses));
			return application(allocator, user, self.updated_array(array, size, binders));
		default:
			Term*[] uses = alloc::new_array(allocator, Term*, 2);
			Term* changed;
			if (self.below(2) == 0)
			{
				Term* updated = self.updated_array(self.array(part, binders + 1), part, binders + 1);
				changed = abstraction(allocator, update_term(allocator, updated, self.update_position(part, binders + 1),
					bound_variable(allocator, 0)));
				foreach (&use : uses) *use = application(allocator, bound_variable(allocator, 0), self.update_value(part, binders + 1));
			}
			else
			{
				changed = abstraction(allocator, update_term(allocator, bound_variable(allocator, 0), self.update_position(part, binders + 1),
					self.update_value(part, binders + 1)));
				foreach (&use : uses)
				{
					*use = application(allocator, bound_variable(allocator, 0),
						self.updated_array(self.array(part, binders + 1), part, binders + 1));
				}
			}
			Term* user = abstraction(allocator, constructor_term(allocator, PAIR_TYPE, 0, uses));
			return application(allocator, user, changed);
	}
}

// A closed body for a method with `arity` arguments of the function at
// `function`. It calls only functions at lower indexes, so that every chain of
// calls ends.
fn Term* RandomTerms.method_body(&self, uint arity, uint function, uint size)
{
	uint callable_functions = self.callable_functions;
	self.closed = true;
	self.callable_functions = function;
	Term* body = self.term(size, arity);
	for (uint binder = 0; binder < arity; binder++) body = abstraction(self.allocator, body);
	self.closed = false;
	self.callable_functions = callable_functions;
	return body;
}

// Fills `definitions` with the test types and two or three generic functions of
// one or two arguments, each with two to five methods whose parameter types are
// drawn at random, so that methods differ only by parameter types and some
// calls find no method. A method of two arguments often takes the parameter
// types of the one before in the other order, so that some calls find no most
// specific method. A method drawn twice with the same parameter types replaces
// the first. `bodies` gets each method's body at the method's index.
// With `functions_that_end_the_run`, that many functions without methods that
// end the run come first, of one or two arguments, half of those of two
// selecting by the first only; every method body may call them, and terms
// often share a subterm in the body of an abstraction nobody applies and
// outside every body (`shared_in_a_body_and_outside`).
fn void RandomTerms.program(&self, Definitions* definitions, List{Term*}* bodies, uint functions_that_end_the_run = 0)
{
	add_test_types(definitions);
	add_test_instances(definitions);
	self.definitions = definitions;
	self.functions_that_end_the_run = functions_that_end_the_run;
	TypeIndex[27] parameter_choices = {
		ANY_TYPE, ANY_TYPE, ANY_TYPE, I64_TYPE, BOOL_TYPE, FUNCTION_TYPE, ARRAY_TYPE,
		SHAPE_TYPE, ROUND_TYPE, CIRCLE_TYPE, SQUARE_TYPE, PAIR_TYPE, NUMBER_TYPE, NUMBER_TYPE, F64_TYPE,
		BOX_TYPE, BOX_OF_SHAPE_TYPE, BOX_OF_CIRCLE_TYPE, ARRAY_OF_NUMBER_TYPE, ARRAY_OF_I64_TYPE, ARRAY_OF_SHAPE_TYPE,
		DUO_TYPE, DUO_OF_SHAPE_ANY_TYPE, DUO_OF_ANY_NUMBER_TYPE, DUO_OF_CIRCLE_I64_TYPE, DUO_OF_SHAPE_NUMBER_TYPE,
		ARRAY_OF_DUO_OF_SHAPE_ANY_TYPE
	};
	for (uint index = 0; index < functions_that_end_the_run; index++)
	{
		uint arity = 1 + self.below(2);
		definitions.add_function("stop", arity, arity == 2 && self.below(2) == 0 ? 1 : arity, ends_the_run: true);
	}
	uint function_count = functions_that_end_the_run + 2 + self.below(2);
	for (uint function = functions_that_end_the_run; function < function_count; function++)
	{
		uint arity = 1 + self.below(2);
		// A third of the two-argument functions select their method by the first
		// argument only; their second parameter is Any in every method.
		uint selecting = arity == 2 && self.below(3) == 0 ? 1 : arity;
		definitions.add_function("f", arity, selecting);
		uint method_count = 2 + self.below(4);
		TypeIndex[2] parameters;
		// Half of the methods of two selecting arguments have a type
		// variable written twice: as both whole types, as the first argument of
		// the first's instance and the second's whole type, or as the second
		// argument of the first's instance and the first of the second's.
		ushort[][3] variable_choices = { { 2, 0, 0, 1, 0 }, { 2, 0, 1, 0, 1, 0 }, { 2, 0, 1, 1, 1, 1, 0 } };
		for (uint added = 0; added < method_count; added++)
		{
			if (arity == 2 && selecting == 2 && added > 0 && self.below(2) == 0)
			{
				@swap(parameters[0], parameters[1]);
			}
			else
			{
				for (uint index = 0; index < arity; index++)
				{
					parameters[index] = index < selecting ? parameter_choices[self.below(parameter_choices.len)] : ANY_TYPE;
				}
			}
			Term* body = self.method_body(arity, function, 1 + self.below(8));
			ushort[] variables = arity == 2 && selecting == 2 && self.below(2) == 0 ? variable_choices[self.below(3)] : {};
			uint method = definitions.add_method(function, parameters[:arity], body, variables);
			if (method == bodies.len())
			{
				bodies.push(body);
			}
			else
			{
				(*bodies)[method] = body;
			}
		}
	}
	self.callable_functions = function_count;
}

struct DifferentialCounts
{
	uint compared;              // terms substitution normalized and the machine matched
	uint shared_work;           // of those, terms the machine reduced with fewer beta reductions
	ulong methods_selected;     // by the reference, summed over the compared terms
	ulong arguments_passed_on;  // by the reference: arguments after the selecting ones, given to a body unreduced
	ulong instance_methods_selected;  // by the reference: methods with an instance such as `Box of Shape` as a parameter type
	ulong variable_methods_selected;  // by the reference: methods with a type variable written twice
	ulong refused_by_variables;       // by the reference: methods whose types took the arguments and whose variables did not
	ulong calls_without_method;
	ulong ambiguous_calls;
	ulong call_replications;    // by the machine: replicators that copied a call
	ulong erasures;             // by the machine: ERASURE, RESULT_ERASURE and REPLICATOR_DECAY, in that order
	ulong result_erasures;
	ulong replicator_decays;
	ulong arrays_constructed;   // by the machine
	ulong arrays_read;          // by the machine: lengths and elements taken
	ulong array_copies;         // by the machine: replicators that copied an array or a node that reads one
	ulong arrays_stored;        // by the machine: constructions that ended in the store
	ulong stored_reads;         // lengths and elements read from stored arrays
	ulong stored_copies;        // replicators that copied a reference to a stored array
	ulong stored_erasures;      // erasers that met a reference to a stored array
	ulong f64_normal_forms;     // compared terms whose normal form holds an F64
	ulong texts_joined;         // by the machine
	ulong text_reads;           // by the machine: lengths and comparisons of texts
	ulong text_normal_forms;    // compared terms whose normal form holds a text
	uint terms_with_updates;    // compared terms that hold an update
	uint stuck_updates;         // of those, normal forms that keep an update no rule takes
	ulong[UPDATE_RULES.len] update_rules;  // by the machine, each of UPDATE_RULES
}

// The rules of updates, in the order the tests report them.
const Rule[*] UPDATE_RULES = { UPDATE_OPERAND, ELEMENT_REPLACED, STORED_ELEMENT_WRITTEN, STORED_ARRAY_COPIED_FOR_UPDATE,
	STORED_ARRAY_TO_NODES };

fn String describe_update_rules(ulong[] counts)
{
	DString out;
	out.init(tmem);
	foreach (index, rule : UPDATE_RULES) out.appendf("%s%s %d", index == 0 ? "" : ", ", rule, counts[index]);
	return out.str_view();
}

// Erasers were applied during the reduction, not only by the final erasure.
fn void DifferentialCounts.expect_early_erasure(&self)
{
	assert(self.erasures > 1000, "Only %d erasures during the reduction", self.erasures);
	assert(self.result_erasures > 1000, "Only %d unused results were erased", self.result_erasures);
	assert(self.replicator_decays > 500, "Only %d replicators dropped erased ports", self.replicator_decays);
}

fn bool holds_kind(Term* term, TermKind kind)
{
	if (term.kind == kind) return true;
	switch (term.kind)
	{
		case ABSTRACTION: return holds_kind(term.body, kind);
		case APPLICATION: return holds_kind(term.function, kind) || holds_kind(term.argument, kind);
		case OPERATION: return holds_kind(term.left, kind) || holds_kind(term.right, kind);
		case LENGTH: return holds_kind(term.array, kind);
		case AT: return holds_kind(term.array, kind) || holds_kind(term.position, kind);
		case UPDATE: return holds_kind(term.array, kind) || holds_kind(term.position, kind) || holds_kind(term.value, kind);
		case CONSTRUCTOR: return any_holds_kind(term.fields, kind);
		case MATCH: return holds_kind(term.inspected, kind) || any_holds_kind(term.arms, kind);
		case CALL: return any_holds_kind(term.arguments, kind);
		case ARRAY: return any_holds_kind(term.elements, kind);
		case TEXT_JOIN: return any_holds_kind(term.parts, kind);
		default: return false;
	}
}

fn bool any_holds_kind(Term*[] terms, TermKind kind)
{
	foreach (term : terms) if (holds_kind(term, kind)) return true;
	return false;
}

// The machine must agree with plain substitution on every term that substitution
// can normalize, and must never use more beta reductions than normal order does.
fn void random_terms_reduce_as_substitution_does() @test
{
	DifferentialCounts counts;
	for (uint seed = 1; seed <= 4000; seed++) compare_with_substitution(seed, ONLY_LAMBDA, &counts);
	assert(counts.compared > 2000, "Only %d random terms had a normal form", counts.compared);
	assert(counts.shared_work > 0, "No random term exercised sharing");
	counts.expect_early_erasure();
}

fn void random_terms_with_numbers_reduce_as_substitution_does() @test
{
	DifferentialCounts counts;
	for (uint seed = 1; seed <= 6000; seed++) compare_with_substitution(seed, NUMBERS, &counts);
	assert(counts.compared > 3000, "Only %d random terms had a normal form", counts.compared);
	assert(counts.shared_work > 0, "No random term exercised sharing");
	counts.expect_early_erasure();
}

fn void random_terms_with_constructors_reduce_as_substitution_does() @test
{
	DifferentialCounts counts;
	for (uint seed = 1; seed <= 8000; seed++) compare_with_substitution(seed, NUMBERS_AND_CONSTRUCTORS, &counts);
	assert(counts.compared > 4000, "Only %d random terms had a normal form", counts.compared);
	assert(counts.shared_work > 0, "No random term exercised sharing");
	counts.expect_early_erasure();
}

// Each seed draws its own program: types with abstract parents and generic
// functions with several methods.
fn void random_programs_with_methods_reduce_as_substitution_does() @test
{
	DifferentialCounts counts;
	for (uint seed = 1; seed <= 8000; seed++) compare_with_substitution(seed, CALLS, &counts);
	assert(counts.compared > 6000, "Only %d random terms had a normal form", counts.compared);
	assert(counts.shared_work > 0, "No random term exercised sharing");
	assert(counts.methods_selected > 2000, "Only %d methods were selected", counts.methods_selected);
	assert(counts.arguments_passed_on > 300, "Only %d arguments went to a method unreduced", counts.arguments_passed_on);
	assert(counts.instance_methods_selected > 100, "Only %d methods for instances were selected", counts.instance_methods_selected);
	io::printfn("programs: %d compared, %d methods selected, %d for instances, %d arguments passed on unreduced", counts.compared,
		counts.methods_selected, counts.instance_methods_selected, counts.arguments_passed_on);
	io::printfn("programs: %d methods with type variables selected, %d refused by them", counts.variable_methods_selected,
		counts.refused_by_variables);
	// 8000 seeds select 99 methods with type variables and refuse 76 by them; half of that shows the paths are taken.
	assert(counts.variable_methods_selected > 50, "Only %d methods with type variables were selected", counts.variable_methods_selected);
	assert(counts.refused_by_variables > 35, "Only %d methods were refused by their type variables", counts.refused_by_variables);
	assert(counts.calls_without_method > 1000, "Only %d calls found no method", counts.calls_without_method);
	// 8000 seeds give 17 calls without a most specific method since half of the two-argument methods have type
	// variables, which often make one of two swapped methods the more specific; half of that shows the path is taken.
	assert(counts.ambiguous_calls > 8, "Only %d calls found no most specific method", counts.ambiguous_calls);
	assert(counts.call_replications > 1000, "Only %d calls were copied", counts.call_replications);
	counts.expect_early_erasure();
}

fn void random_terms_with_arrays_reduce_as_substitution_does() @test
{
	DifferentialCounts counts;
	for (uint seed = 1; seed <= 8000; seed++) compare_with_substitution(seed, ARRAYS, &counts);
	assert(counts.compared > 6000, "Only %d random terms had a normal form", counts.compared);
	assert(counts.shared_work > 0, "No random term exercised sharing");
	assert(counts.arrays_constructed > 1000, "Only %d arrays were constructed", counts.arrays_constructed);
	assert(counts.arrays_read > 1000, "Only %d arrays were read", counts.arrays_read);
	assert(counts.array_copies > 500, "Only %d arrays were copied", counts.array_copies);
	assert(counts.arrays_stored > 300, "Only %d constructions ended in the store", counts.arrays_stored);
	assert(counts.stored_reads > 500, "Only %d stored arrays were read", counts.stored_reads);
	assert(counts.stored_copies > 400, "Only %d stored arrays were copied", counts.stored_copies);
	assert(counts.stored_erasures > 100, "Only %d stored arrays were erased", counts.stored_erasures);
	io::printfn("arrays: %d compared, %d holding an update, %d normal forms keeping one; %s", counts.compared,
		counts.terms_with_updates, counts.stuck_updates, describe_update_rules(counts.update_rules[..]));
	// 8000 seeds give 3286 terms with an update, 2249 normal forms keeping one, and 1132 elements replaced,
	// 283 words written in place, 131 copies and 779 stored arrays made nodes; half of each shows the paths are taken.
	assert(counts.terms_with_updates > 1600 && counts.stuck_updates > 1100, "Only %d terms held an update, %d kept one",
		counts.terms_with_updates, counts.stuck_updates);
	ulong[UPDATE_RULES.len] least = { 4400, 560, 140, 65, 390 };
	foreach (index, rule : UPDATE_RULES)
	{
		assert(counts.update_rules[index] > least[index], "Only %d of %s", counts.update_rules[index], rule);
	}
	counts.expect_early_erasure();
}

// Numbers drawn half I64 and half F64, so that operations meet numbers of both
// types, infinities, NaNs, zeros of either sign, overflows and divisions by zero.
fn void random_terms_with_f64_reduce_as_substitution_does() @test
{
	DifferentialCounts counts;
	for (uint seed = 1; seed <= 6000; seed++) compare_with_substitution(seed, F64_NUMBERS, &counts);
	assert(counts.compared > 3000, "Only %d random terms had a normal form", counts.compared);
	assert(counts.shared_work > 0, "No random term exercised sharing");
	assert(counts.f64_normal_forms > 300, "Only %d normal forms held an F64", counts.f64_normal_forms);
	counts.expect_early_erasure();
}

// Texts of characters of every UTF-8 length, joined with texts and numbers of
// both types, measured and compared; every reduction checks the counts of the
// stored texts against the references in the net.
fn void random_terms_with_texts_reduce_as_substitution_does() @test
{
	DifferentialCounts counts;
	for (uint seed = 1; seed <= 6000; seed++) compare_with_substitution(seed, TEXTS, &counts);
	assert(counts.compared > 5000, "Only %d random terms had a normal form", counts.compared);
	assert(counts.shared_work > 0, "No random term exercised sharing");
	assert(counts.texts_joined > 2000, "Only %d texts were joined", counts.texts_joined);
	assert(counts.text_reads > 3000, "Only %d texts were measured or compared", counts.text_reads);
	assert(counts.stored_copies > 2000, "Only %d texts were copied", counts.stored_copies);
	assert(counts.stored_erasures > 1000, "Only %d texts were erased", counts.stored_erasures);
	assert(counts.text_normal_forms > 2000, "Only %d normal forms held a text", counts.text_normal_forms);
	io::printfn("texts: %d compared, %d joined, %d measured or compared, %d copied, %d erased, %d normal forms with a text",
		counts.compared, counts.texts_joined, counts.text_reads, counts.stored_copies, counts.stored_erasures,
		counts.text_normal_forms);
	counts.expect_early_erasure();
}

fn void constructors_and_matches_reduce() @test
{
	expect_normal_form(`[{13:1 2 3} (λx.x) (λa.λb.(+ a b))]`, "5");
	expect_normal_form(`[{13:0} 7 8]`, "7");
	expect_normal_form(`(λp.[p (λa.λb.{12:0 b a})]) {12:0 1 2}`, "{12:0 2 1}");
	// A shared list is inspected twice.
	expect_normal_form(`(λl.(+ [l 0 (λh.λt.h)] [l 0 (λh.λt.h)])) {13:1 5 {13:0}}`, "10");
	// The sum of a list, by a function that takes itself as its first argument.
	expect_normal_form(
		`(λs.s s {13:1 1 {13:1 2 {13:1 3 {13:0}}}}) (λs.λl.[l 0 (λh.λt.(+ h (s s t)))])`, "6");
	// A field that is not needed is not reduced.
	expect_normal_form(`[{12:0 ((λx.x x) (λx.x x)) 4} (λa.λb.b)]`, "4");
	// A comparison gives a Bool, which a match takes apart like any constructor.
	expect_normal_form(`[(< 1 2) a b]`, "b");
	expect_normal_form(`[(= 1 2) a b]`, "a");
	// No arm for the tag, and nothing to inspect: the match stays.
	expect_normal_form(`[{11:1} 7]`, "[{11:1} 7]");
	expect_normal_form(`[x 1 2]`, "[x 1 2]");
	expect_normal_form(`[3 1 2]`, "[3 1 2]");
}

fn void numbers_and_operations_reduce() @test
{
	expect_normal_form(`(+ 1 2)`, "3");
	expect_normal_form(`(λx.(* x x)) (+ 2 3)`, "25");
	expect_normal_form(`(λf.λx.f (f (f x))) (λf.λx.f (f x)) (λn.(* n 2)) 1`, "256");
	expect_normal_form(`(< 3 (- 10 -5))`, "{2:1}");
	expect_normal_form(`(= 3 4)`, "{2:0}");
	// No result: the operation stays, and is not reduced where it is not needed.
	expect_normal_form(`(/ 1 0)`, "(/ 1 0)");
	expect_normal_form(`(λx.7) (/ 1 0)`, "7");
	expect_normal_form(`(+ 9223372036854775807 1)`, "(+ 9223372036854775807 1)");
	// A free variable keeps the operation waiting; sharing copies it.
	expect_normal_form(`(λx.(+ x x)) (- y 1)`, "(+ (- y 1) (- y 1))");
	// A number is not a function and an operation does not take one.
	expect_normal_form(`3 4`, "3 4");
	expect_normal_form(`(+ (λx.x) 1)`, "(+ (λa.a) 1)");
}

fn void f64_numbers_reduce() @test
{
	expect_normal_form(`(+ 1.5 2.25)`, "3.75");
	expect_normal_form(`(* 0.1 3.0)`, "0.30000000000000004");
	expect_normal_form(`(λx.(* x x)) (- 0.5 2.0)`, "2.25");
	expect_normal_form(`(- 0.0 0.0)`, "0.0");
	expect_normal_form(`(* -1.5 0.0)`, "-0.0");
	expect_normal_form(`(< 1.5 2.5)`, "{2:1}");
	expect_normal_form(`(< -0.0 0.0)`, "{2:0}");
	expect_normal_form(`(= -0.0 0.0)`, "{2:1}");
	expect_normal_form(`(= +nan.0 +nan.0)`, "{2:0}");
	expect_normal_form(`(< +nan.0 1.0)`, "{2:0}");
	// Division follows IEEE 754; an overflow is an error and stays.
	expect_normal_form(`(/ 1.0 0.0)`, "+inf.0");
	expect_normal_form(`(/ -1.0 0.0)`, "-inf.0");
	expect_normal_form(`(/ 0.0 0.0)`, "+nan.0");
	expect_normal_form(`(* 1e300 1e300)`, "(* 1e+300 1e+300)");
	expect_normal_form(`(+ 1.7976931348623157e308 1.7976931348623157e308)`, "(+ 1.7976931348623157e+308 1.7976931348623157e+308)");
	expect_normal_form(`(+ +inf.0 1.0)`, "+inf.0");
	expect_normal_form(`(- +inf.0 +inf.0)`, "+nan.0");
	// No implicit conversion: an I64 and an F64 have no result together, and
	// F64s have no remainder; an index is an I64.
	expect_normal_form(`(+ 1 1.5)`, "(+ 1 1.5)");
	expect_normal_form(`(< 1.5 2)`, "(< 1.5 2)");
	expect_normal_form(`(% 5.0 2.0)`, "(% 5.0 2.0)");
	expect_normal_form(`(@ #[1 2] 1.0)`, "(@ #[7: 1 2] 1.0)");
	// F64s in arrays, and a method selected for an F64.
	expect_normal_form(`#[1.5 2.5]`, "#[5: 1.5 2.5]");
	expect_normal_form(`(@ #[1.5 (+ 1.0 1.0)] 1)`, "2.0");
	expect_normal_form(`#[1 1.5]`, "#[1: 1 1.5]");
	expect_normal_form(`#[7: 1.5]`, "#[7: 1.5]");
	expect_normal_form(`#[1: 1.5]`, "#[1: 1.5]");
	Definitions definitions;
	definitions.init();
	defer definitions.free();
	@pool()
	{
		uint kind = definitions.add_function("kind", 1);
		definitions.add_method(kind, { I64_TYPE }, parse_term(tmem, `λn.1`));
		definitions.add_method(kind, { F64_TYPE }, parse_term(tmem, `λn.2`));
		definitions.add_method(kind, { ANY_TYPE }, parse_term(tmem, `λn.0`));
	};
	expect_normal_form(`<0 2.5>`, "2", &definitions);
	expect_normal_form(`<0 (+ 2 3)>`, "1", &definitions);
	expect_normal_form(`<0 (λx.x)>`, "0", &definitions);
}

// Every F64, printed in the test notation and read again, is the same F64,
// as a term and through a net.
fn void f64_numbers_print_and_read_back_unchanged() @test
{
	ulong state = 7;
	for (uint drawn = 0; drawn < 3000; drawn++)
	{
		@pool()
		{
			state = state * 6364136223846793005 + 1442695040888963407;
			ulong[8] special = {
				0, 1ul << 63, 0x7FF0_0000_0000_0000, 0xFFF0_0000_0000_0000, 0x7FF8_0000_0000_0001, 1, 0x7FEF_FFFF_FFFF_FFFF,
				0x3FB9_9999_9999_999A,
			};
			ulong bits = drawn < special.len ? special[drawn] : state;
			Term* term = f64_term(tmem, bitcast(bits, double));
			String printed = term.to_string(tmem);
			Term* parsed = parse_term(tmem, printed);
			assert(parsed != null && parsed.equals(term), "%x printed as %s did not read back", bits, printed);
			Net net;
			net.init();
			defer net.free();
			encode(&net, term);
			assert(readback(tmem, &net).equals(term), "%x did not read back from a net", bits);
		};
	}
}

fn void compare_with_substitution(uint seed, Contents contents, DifferentialCounts* counts) @private
{
	@pool()
	{
		Definitions definitions;
		definitions.init();
		defer definitions.free();
		List{Term*} bodies;
		bodies.init(tmem);
		RandomTerms random = { .allocator = tmem, .state = seed, .contents = contents };
		if (contents == CALLS) random.program(&definitions, &bodies);
		Term* term = random.term(4 + random.below(22), 0);
		ReferenceReduction reference = reduce_by_substitution(tmem, term, 400, 100_000, &definitions, bodies.array_view());
		if (!reference.normal_form) return;

		Reduction reduction;
		Term* normal_form = reduce_on_net(tmem, term, &reduction, 20_000, &definitions);
		assert(normal_form != null, "seed %d: %s did not reach a normal form", seed, term.to_string(tmem));
		assert(normal_form.equals(reference.normal_form), "seed %d: %s reduced to %s, expected %s", seed,
			term.to_string(tmem), normal_form.to_string(tmem), reference.normal_form.to_string(tmem));
		ulong betas = reduction.applied[Rule.FAN_ANNIHILATION.ordinal];
		assert(betas <= reference.beta_steps, "seed %d: %s took %d beta reductions, normal order takes %d", seed,
			term.to_string(tmem), betas, reference.beta_steps);
		counts.compared++;
		if (betas < reference.beta_steps) counts.shared_work++;
		counts.methods_selected += reference.methods_selected;
		counts.arguments_passed_on += reference.arguments_passed_on;
		counts.instance_methods_selected += reference.instance_methods_selected;
		counts.variable_methods_selected += reference.variable_methods_selected;
		counts.refused_by_variables += reference.refused_by_variables;
		counts.calls_without_method += reference.calls_without_method;
		counts.ambiguous_calls += reference.ambiguous_calls;
		counts.call_replications += reduction.applied[Rule.CALL_REPLICATION.ordinal];
		counts.erasures += reduction.applied[Rule.ERASURE.ordinal];
		counts.result_erasures += reduction.applied[Rule.RESULT_ERASURE.ordinal];
		counts.replicator_decays += reduction.applied[Rule.REPLICATOR_DECAY.ordinal];
		counts.arrays_constructed += reduction.applied[Rule.ARRAY_CONSTRUCTED.ordinal];
		counts.arrays_read += reduction.applied[Rule.ARRAY_LENGTH.ordinal] + reduction.applied[Rule.ELEMENT_TAKEN.ordinal];
		counts.array_copies += reduction.applied[Rule.ARRAY_REPLICATION.ordinal];
		counts.arrays_stored += reduction.applied[Rule.ARRAY_STORED.ordinal];
		counts.stored_reads += reduction.applied[Rule.STORED_LENGTH.ordinal] + reduction.applied[Rule.STORED_ELEMENT.ordinal];
		counts.stored_copies += reduction.applied[Rule.STORED_ARRAY_COPY.ordinal];
		counts.stored_erasures += reduction.applied[Rule.STORED_ARRAY_ERASURE.ordinal];
		if (holds_kind(normal_form, F64)) counts.f64_normal_forms++;
		if (holds_kind(normal_form, TEXT)) counts.text_normal_forms++;
		counts.texts_joined += reduction.applied[Rule.TEXT_JOINED.ordinal];
		counts.text_reads += reduction.applied[Rule.TEXT_LENGTH.ordinal] + reduction.applied[Rule.TEXT_COMPARISON.ordinal];
		if (holds_kind(term, UPDATE)) counts.terms_with_updates++;
		if (holds_kind(normal_form, UPDATE)) counts.stuck_updates++;
		foreach (index, rule : UPDATE_RULES) counts.update_rules[index] += reduction.applied[rule.ordinal];
	};
}

// Reduces `term` with and without compiled rules and checks that both runs
// apply every rule equally often and end in the same term. Returns how often
// each rule ran.
fn Reduction compare_compiled_with_general(Jit* jit, Term* term, Definitions* definitions = null) @private
{
	Net general;
	general.init();
	defer general.free();
	general.definitions = definitions;
	encode(&general, term);
	Reduction expected = normalize(&general, 20_000, TEST_MAX_CELLS);

	Net compiled;
	compiled.init();
	defer compiled.free();
	compiled.definitions = definitions;
	encode(&compiled, term);
	Reduction reduction = normalize(&compiled, 20_000, TEST_MAX_CELLS, jit);
	assert(general.free_lists_match_their_counts() && compiled.free_lists_match_their_counts(), "%s: wrong free list counts",
		term.to_string(tmem));
	assert(general.stored_array_references_match() && compiled.stored_array_references_match(),
		"%s: wrong stored array counts", term.to_string(tmem));

	String source = term.to_string(tmem);
	assert(reduction.outcome == expected.outcome, "%s: outcomes differ", source);
	foreach (rule : Rule::values)
	{
		assert(reduction.applied[rule.ordinal] == expected.applied[rule.ordinal],
			"%s: %s ran %d times compiled, %d times general", source, rule,
			reduction.applied[rule.ordinal], expected.applied[rule.ordinal]);
	}
	if (expected.outcome != NORMAL_FORM) return expected;
	assert(compiled.every_wire_is_mutual(), "%s: compiled rules left a one-sided wire", source);
	Term* normal_form = readback(tmem, &compiled);
	assert(normal_form != null && normal_form.equals(readback(tmem, &general)), "%s: normal forms differ", source);
	return expected;
}

fn void compiled_rules_reduce_exactly_as_the_general_rules() @test
{
	Jit jit;
	// Compile after the first interaction, so that small terms run compiled rules.
	assert(jit.init(1), "MIR could not be set up");
	defer jit.free();
	// The seed decides what the term is made of; a term with calls gets its own
	// program. 1250 seeds per kind of contents.
	ulong methods_selected = 0;
	ulong call_replications = 0;
	ulong arrays_read = 0;
	ulong texts_read = 0;
	ulong[UPDATE_RULES.len] update_rules;
	for (uint seed = 1; seed <= 1250 * Contents::values.len; seed++)
	{
		@pool()
		{
			Definitions definitions;
			definitions.init();
			defer definitions.free();
			List{Term*} bodies;
			bodies.init(tmem);
			RandomTerms random = { .allocator = tmem, .state = seed, .contents = Contents::from_ordinal(seed % Contents::values.len) };
			if (random.contents == CALLS) random.program(&definitions, &bodies);
			Reduction reduction = compare_compiled_with_general(&jit, random.term(4 + random.below(22), 0), &definitions);
			methods_selected += reduction.applied[Rule.METHOD_SELECTION.ordinal];
			call_replications += reduction.applied[Rule.CALL_REPLICATION.ordinal];
			arrays_read += reduction.applied[Rule.ARRAY_LENGTH.ordinal] + reduction.applied[Rule.ELEMENT_TAKEN.ordinal]
				+ reduction.applied[Rule.STORED_LENGTH.ordinal] + reduction.applied[Rule.STORED_ELEMENT.ordinal];
			texts_read += reduction.applied[Rule.TEXT_LENGTH.ordinal] + reduction.applied[Rule.TEXT_COMPARISON.ordinal];
			foreach (index, rule : UPDATE_RULES) update_rules[index] += reduction.applied[rule.ordinal];
		};
	}
	String[] sources = {
		`(λf.λx.f (f (f (f (f (f (f (f (f (f x)))))))))) (λf.λx.f (f x))`,
		`(λf.λx.f (f (f (f (f (f (f x))))))) (λf.λx.f (f x)) (λn.λf.λx.n (λg.λh.h (g f)) (λu.x) (λu.u)) (λf.λx.f (f (f x)))`,
		`(λm.λn.λf.m (n f)) (λf.λx.f (f (f x))) (λf.λx.f (f (f (f x))))`,
	};
	foreach (source : sources)
	{
		@pool() { compare_compiled_with_general(&jit, parse_term(tmem, source)); };
	}
	assert(jit.compiled_shapes >= 4, "Only %d shapes were compiled", jit.compiled_shapes);
	assert(methods_selected > 400, "Only %d methods were selected", methods_selected);
	assert(call_replications > 200, "Only %d calls were copied", call_replications);
	io::printfn("compiled rules: %d arrays read, %s", arrays_read, describe_update_rules(update_rules[..]));
	// A third of the uses of arrays drawn are updates, which change an array in place of reading it.
	ulong arrays_changed = update_rules[1] + update_rules[2] + update_rules[3] + update_rules[4];
	assert(arrays_read + arrays_changed > 400, "Only %d arrays were read and %d changed", arrays_read, arrays_changed);
	assert(texts_read > 300, "Only %d texts were measured or compared", texts_read);
}

// How a run ended: its normal form or the call that ended it, read back; null
// when a limit stopped it.
struct RunEnd
{
	Outcome outcome;
	Term* reached;
	ulong rules;
}

// Reduces `term` on the agents of `workers`, or on this thread when `workers`
// is null, and reads back where it ended. Either way every wire must be mutual
// and the counts of stored arrays and free lists must match.
fn RunEnd run_to_its_end(Allocator allocator, Term* term, Definitions* definitions, Workers* workers, ulong max_interactions)
{
	Net net;
	net.init(TEST_RESERVED_CELLS);
	defer net.free();
	net.definitions = definitions;
	encode(&net, term);
	if (workers) workers.max_seconds = TEST_MAX_SECONDS;
	Reduction reduction = normalize(&net, max_interactions, TEST_MAX_CELLS, null, workers);
	String source = term.to_string(tmem);
	assert(net.every_wire_is_mutual(), "%s left a one-sided wire", source);
	assert(net.stored_array_references_match(), "%s left wrong stored array counts", source);
	assert(net.free_lists_match_their_counts(), "%s left wrong free list counts", source);
	RunEnd end = { .outcome = reduction.outcome, .rules = reduction.total() };
	switch (reduction.outcome)
	{
		case NORMAL_FORM:
			end.reached = readback(allocator, &net);
			assert(end.reached != null, "%s: the reduced net is not canonical", source);
		case ENDED_AT_A_CALL:
			end.reached = readback_ending_call(allocator, &net, reduction.ending_call);
			assert(end.reached != null && end.reached.kind == CALL, "%s: the call that ended the run cannot be read", source);
		default:
			break;
	}
	return end;
}

// Where substitution ends `term`: ENDED_AT_A_CALL with the call, NORMAL_FORM
// with the normal form, or null when it gives up.
fn RunEnd run_by_substitution(Term* term, Definitions* definitions, Term*[] bodies)
{
	ReferenceReduction reference = reduce_by_substitution(tmem, term, 400, 100_000, definitions, bodies);
	if (reference.ending_call) return { .outcome = ENDED_AT_A_CALL, .reached = reference.ending_call };
	return { .outcome = NORMAL_FORM, .reached = reference.normal_form };
}

fn bool RunEnd.agrees_with(&self, RunEnd other) => self.outcome == other.outcome && self.reached && other.reached
	&& self.reached.equals(other.reached);

fn String RunEnd.describe(&self) => string::tformat("%s %s", self.outcome, self.reached ? self.reached.to_string(tmem) : "nothing");

// Functions 0 `stop` (one argument) and 2 `halt` (two) end the run; 1 `loop`
// never ends; 3 `first` selects by its first argument and gives it, 4 `both`
// selects by both and gives the first; 5 `next` calls stop with n + 1; 6
// `stop_in_a_pair` selects by its first argument and gives a Pair of a
// function and a call of stop. The method bodies are in `tmem`: the caller
// keeps them after this returns.
fn Term*[] add_functions_that_end_the_run(Definitions* definitions)
{
	add_test_types(definitions);
	definitions.add_function("stop", 1, ends_the_run: true);
	uint loop = definitions.add_function("loop", 1);
	definitions.add_function("halt", 2, ends_the_run: true);
	uint first = definitions.add_function("first", 2, 1);
	uint both = definitions.add_function("both", 2);
	uint next = definitions.add_function("next", 1);
	uint stop_in_a_pair = definitions.add_function("stop_in_a_pair", 2, 1);
	String[5] written = { `λn.<1 n>`, `λa.λb.a`, `λa.λb.a`, `λn.<0 (+ n 1)>`, `λa.λb.{12:0 (λc.λd.b) <0 (λc.1)>}` };
	Term*[] bodies = alloc::new_array(tmem, Term*, written.len);
	foreach (index, source : written) bodies[index] = parse_term(tmem, source);
	definitions.add_method(loop, { ANY_TYPE }, bodies[0]);
	definitions.add_method(first, { ANY_TYPE, ANY_TYPE }, bodies[1]);
	definitions.add_method(both, { ANY_TYPE, ANY_TYPE }, bodies[2]);
	definitions.add_method(next, { I64_TYPE }, bodies[3]);
	definitions.add_method(stop_in_a_pair, { ANY_TYPE, ANY_TYPE }, bodies[4]);
	return bodies;
}

// The walk from the root ends the run at the first call of a function that
// ends the run it reaches with its selecting arguments values, wherever that
// call stands; what is written after it is not reduced, even when it never
// ends. Between two such calls, the one written first ends the run. One
// thread, 2 and several agents with random pauses, and substitution agree.
fn void the_first_call_that_ends_the_run_ends_it_on_one_thread_on_agents_and_by_substitution() @test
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
	String[2][] cases = {
		{ "{12:0 <0 7> <1 0>}", "<0 7>" },              // constructor fields
		{ "<3 <0 7> <1 0>>", "<0 7>" },                 // a call's arguments: selecting, passed on
		{ "<4 <0 7> <1 0>>", "<0 7>" },                 // both selecting; the loop is a task on agents
		{ "<4 1 <0 7>>", "<0 7>" },                     // in a task's operand, reached by the walk
		{ "(+ <0 7> <1 0>)", "<0 7>" },                 // operands
		{ "(+ 1 (* <0 8> <1 0>))", "<0 8>" },
		{ "#[<0 7> <1 0>]", "<0 7>" },                  // array elements
		{ "#[1 2 <0 7> <1 0>]", "<0 7>" },
		{ "[p <0 7> <1 0>]", "<0 7>" },                 // the arms of a match that is stuck
		{ "[{2:1} <1 0> <0 7>]", "<0 7>" },             // the arm taken
		{ "{12:0 <2 1 2> <0 7>}", "<2 1 2>" },          // two calls: the one written first
		{ "{12:0 <0 7> <2 1 2>}", "<0 7>" },
		{ "(+ <2 1 2> <0 7>)", "<2 1 2>" },
		{ "<4 <2 3 4> <0 5>>", "<2 3 4>" },
		{ "#[<0 5> <2 3 4>]", "<0 5>" },
		{ "<0 {12:0 (+ 1 2)}>", "<0 {12:0 3}>" },       // its arguments reach their normal form
		{ "{12:0 <5 3> <1 0>}", "<0 4>" },              // through a method
		{ "(λf.{12:0 (f 1) (f 2)}) (λx.<0 x>)", "<0 1>" }, // a shared body copied
		{ "{12:0 (λx.<0 x>) <0 6>}", "<0 6>" },         // a variable is not a value
		// A shared term reached first in the body of an abstraction nobody
		// applies, where its call does not end the run, then outside every body.
		{ "(λa.{12:0 (λb.a) a <0 8>}) ((λx.<0 x>) 7)", "<0 7>" },
		{ "(λa.<3 (+ [(λb.a) a a] a) <0 (λb.λc.a c)>>) ((λa.{12:0 (a (λb.+nan.0)) (a (< 0 1))}) (λa.<6 {12:0} a>))", "<0 (λa.1)>" },
		// A function whose copies share their body: the walk goes through it in
		// the body of λb, and the application after it puts its argument below
		// that body, which the walk reaches on the application's own path,
		// before the call or the loop written after it.
		{ "(λa.{12:0 (λb.a b) (a <0 9>) <0 -2>}) (λx.x [3 -2 x])", "<0 9>" },
		{ "(λa.{12:0 (λb.a b) (a <0 9>) <1 0>}) (λx.x [3 -2 x])", "<0 9>" },
		{ "(λa.{12:0 (λb.a b) (a {12:0 [0.5 -2 a a] <0 (= 1 2)>}) <0 -2>}) (λa.a [3 -2 a])", "<0 {2:0}>" },
	};
	uint runs = 0;
	foreach (pair : cases)
	{
		@pool()
		{
			Definitions definitions;
			definitions.init();
			defer definitions.free();
			Term*[] bodies = add_functions_that_end_the_run(&definitions);
			Term* term = parse_term(tmem, pair[0]);
			RunEnd expected = run_by_substitution(term, &definitions, bodies);
			assert(expected.outcome == ENDED_AT_A_CALL, "%s: substitution gave %s", pair[0], expected.describe());
			if (pair[1].len > 0) assert(expected.reached.to_string(tmem) == pair[1], "%s: substitution gave %s", pair[0], expected.describe());
			RunEnd alone = run_to_its_end(tmem, term, &definitions, null, 1_000_000);
			assert(alone.agrees_with(expected), "%s: one thread gave %s, substitution %s", pair[0], alone.describe(), expected.describe());
			foreach (workers : both)
			{
				for (uint repetition = 0; repetition < 20; repetition++)
				{
					workers.jitter = repetition == 0 ? 0 : 3;
					workers.jitter_seed = repetition;
					RunEnd got = run_to_its_end(tmem, term, &definitions, workers, 10_000_000);
					assert(got.agrees_with(expected), "%s, %d agents, run %d: %s, expected %s", pair[0], workers.agents.len,
						repetition, got.describe(), expected.describe());
					runs++;
				}
			}
		};
	}
	io::printfn("calls that end the run: %d terms, %d runs on 2 and %d agents agreed", cases.len, runs, many.agents.len);
}

// A call that ends the run in the body of an abstraction nobody applies does
// not end it: the body is not run, the call stays in the normal form as a call
// without a method, its arguments reduced. Applied, the body is run and the
// call ends the run. One thread, 2 and 4 agents, and substitution agree.
fn void a_call_that_ends_the_run_under_an_abstraction_nobody_applies_does_not_end_it() @test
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
	String[3][] cases = {
		{ "{12:0 (λx.<0 7>) 5}", "NORMAL_FORM", "{12:0 (λa.<0 7>) 5}" },
		{ "λx.<0 (+ 1 2)>", "NORMAL_FORM", "λa.<0 3>" },
		{ "λx.{12:0 <0 7> <1 x>}", "NORMAL_FORM", "λa.{12:0 <0 7> <1 a>}" },
		{ "#[(λx.<0 7>) 5]", "NORMAL_FORM", "" },
		{ "(λf.{12:0 (f 1) 5}) (λx.<0 7>)", "ENDED_AT_A_CALL", "<0 7>" },
		{ "{12:0 (λx.<0 7>) <0 6>}", "ENDED_AT_A_CALL", "<0 6>" },
	};
	foreach (triple : cases)
	{
		@pool()
		{
			Definitions definitions;
			definitions.init();
			defer definitions.free();
			Term*[] bodies = add_functions_that_end_the_run(&definitions);
			Term* term = parse_term(tmem, triple[0]);
			RunEnd expected = run_by_substitution(term, &definitions, bodies);
			assert(expected.reached != null && string::tformat("%s", expected.outcome) == triple[1], "%s: substitution gave %s, expected %s",
				triple[0], expected.describe(), triple[1]);
			if (triple[2].len > 0) assert(expected.reached.to_string(tmem) == triple[2], "%s: substitution gave %s", triple[0], expected.describe());
			String described = triple[1];
			RunEnd alone = run_to_its_end(tmem, term, &definitions, null, 1_000_000);
			assert(alone.agrees_with(expected), "%s: one thread gave %s, expected %s", triple[0], alone.describe(), described);
			foreach (workers : both)
			{
				for (uint repetition = 0; repetition < 10; repetition++)
				{
					workers.jitter = repetition == 0 ? 0 : 3;
					workers.jitter_seed = repetition;
					RunEnd got = run_to_its_end(tmem, term, &definitions, workers, 10_000_000);
					assert(got.agrees_with(expected), "%s, %d agents, run %d: %s, expected %s", triple[0], workers.agents.len,
						repetition, got.describe(), described);
				}
			}
		};
	}
}

// Random programs that draw two functions that end the run: every term that
// substitution ends at a call ends at the same call, with the same arguments,
// on one thread and in every run on 2 and several agents with random pauses;
// every other term reaches the same normal form. Most terms share a subterm
// in the body of an abstraction nobody applies and outside every body, which
// the machine's walk meets twice and substitution reduces once per use. A
// term that ends at a call is run again with its calls answered
// (`resume_at_ending_call`, as the run command answers an operation it
// performs) by up to three numbers in turn, and ends alike on one thread, on
// agents and by substitution.
fn void random_programs_with_calls_that_end_the_run_end_alike_on_one_thread_on_agents_and_by_substitution() @test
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
	uint[2] repetitions = { 3, 10 };
	uint seeds = seeds_per_family(3000);
	uint first = 20_000 + first_seed();
	uint ended = 0;
	uint normal = 0;
	uint ended_with_two_functions = 0;
	uint kept_in_a_body = 0;    // normal forms that keep a call that ends the run, its arguments values, in a body nobody applied
	uint sharing = 0;           // terms that share a subterm in a body nobody applied and outside every body
	uint sharing_ended = 0;     // of those, terms that ended at a call
	uint functions_shared = 0;  // of those, terms that share a function whose copies share a stuck body
	uint runs = 0;
	uint answered_terms = 0;    // terms whose runs went on after an answered call
	ulong answers_given = 0;
	uint answered_runs = 0;
	for (uint seed = first; seed < first + seeds; seed++)
	{
		@pool()
		{
			Definitions definitions;
			definitions.init();
			defer definitions.free();
			List{Term*} bodies;
			bodies.init(tmem);
			RandomTerms random = { .allocator = tmem, .state = seed, .contents = CALLS };
			random.program(&definitions, &bodies, 2);
			random.shares_in_a_body_and_outside = 0;
			random.functions_shared_in_a_body_and_outside = 0;
			Term* term = random.term(4 + random.below(22), 0);
			bool shares = random.shares_in_a_body_and_outside > 0;
			bool shares_a_function = random.functions_shared_in_a_body_and_outside > 0;
			RunEnd expected = run_by_substitution(term, &definitions, bodies.array_view());
			if (!expected.reached) continue;
			String source = term.to_string(tmem);
			RunEnd alone = run_to_its_end(tmem, term, &definitions, null, 20_000);
			assert(alone.agrees_with(expected), "seed %d: %s: one thread gave %s, substitution %s", seed, source, alone.describe(),
				expected.describe());
			if (shares) sharing++;
			if (shares && expected.outcome == ENDED_AT_A_CALL) sharing_ended++;
			if (shares_a_function) functions_shared++;
			if (expected.outcome == NORMAL_FORM)
			{
				normal++;
				if (keeps_a_call_that_ends_the_run_in_a_body(expected.reached, false)) kept_in_a_body++;
			}
			else
			{
				ended++;
				if (calls_function(term, 0) && calls_function(term, 1)) ended_with_two_functions++;
			}
			foreach (index, workers : both)
			{
				for (uint repetition = 0; repetition < repetitions[index]; repetition++)
				{
					workers.jitter = repetition == 0 ? 0 : 3;
					workers.jitter_seed = (ulong)seed * 7919 + repetition;
					RunEnd got = run_to_its_end(tmem, term, &definitions, workers, 8 * alone.rules + 20_000);
					assert(got.agrees_with(expected), "seed %d, %d agents, run %d: %s gave %s, expected %s", seed, workers.agents.len,
						repetition, source, got.describe(), expected.describe());
					runs++;
				}
			}
			if (expected.outcome != ENDED_AT_A_CALL) continue;
			Term*[] answers = { number_term(tmem, 100 + (long)(seed % 3)), number_term(tmem, 200), number_term(tmem, 300) };
			ReferenceReduction reference = reduce_by_substitution(tmem, term, 400, 100_000, &definitions, bodies.array_view(), answers[..]);
			RunEnd answered_expected = reference.ending_call ? (RunEnd){ .outcome = ENDED_AT_A_CALL, .reached = reference.ending_call }
				: (RunEnd){ .outcome = NORMAL_FORM, .reached = reference.normal_form };
			if (!answered_expected.reached) continue;
			usz answered;
			RunEnd answered_alone = run_answering(tmem, term, &definitions, null, 200_000, answers[..], &answered);
			assert(answered_alone.agrees_with(answered_expected) && answered == reference.calls_answered,
				"seed %d: %s answered: one thread gave %s after %d answers, substitution %s after %d", seed, source,
				answered_alone.describe(), answered, answered_expected.describe(), reference.calls_answered);
			answered_terms++;
			answers_given += answered;
			foreach (index, workers : both)
			{
				for (uint repetition = 0; repetition < repetitions[index] / 2; repetition++)
				{
					workers.jitter = repetition == 0 ? 0 : 3;
					workers.jitter_seed = (ulong)seed * 7907 + repetition;
					usz answered_on_agents;
					RunEnd got = run_answering(tmem, term, &definitions, workers, 8 * answered_alone.rules + 20_000, answers[..],
						&answered_on_agents);
					assert(got.agrees_with(answered_expected) && answered_on_agents == answered,
						"seed %d, %d agents, run %d: %s answered gave %s, expected %s", seed, workers.agents.len, repetition, source,
						got.describe(), answered_expected.describe());
					answered_runs++;
				}
			}
		};
	}
	io::printfn("random programs with calls that end the run: %d terms ended at a call (%d calling both such functions), %d reached a normal form (%d keeping such a call in a body nobody applied), %d runs on 2 and %d agents agreed",
		ended, ended_with_two_functions, normal, kept_in_a_body, runs, many.agents.len);
	io::printfn("of those, %d terms share a subterm in a body nobody applied and outside every body, %d of them ended at a call, %d share a function whose copies share a stuck body",
		sharing, sharing_ended, functions_shared);
	io::printfn("answered: %d terms, %d answers on one thread, %d runs on 2 and %d agents agreed", answered_terms, answers_given,
		answered_runs, many.agents.len);
	assert(ended > seeds / 10 && normal > seeds / 10, "Only %d terms ended at a call and %d reached a normal form", ended, normal);
	assert(kept_in_a_body > seeds / 100, "Only %d normal forms kept a call that ends the run in a body", kept_in_a_body);
	assert(sharing > seeds / 4, "Only %d terms shared a subterm in a body and outside", sharing);
	assert(functions_shared > seeds / 20, "Only %d terms shared a function whose copies share a stuck body", functions_shared);
	assert(answered_terms > ended / 2 && answers_given > answered_terms, "Only %d of %d terms were answered, with %d answers",
		answered_terms, ended, answers_given);
}

// The program seed 20748 of the family above drew at 503804b, written out,
// and the term reduced from it by hand, with a Pair where the Duo was.
// Functions 0 and 1 end the run; 2 and 3 select by their first argument; 4
// selects by both. Substitution ends at <0 (λa.1)>, the call that the match
// arms `a` reach, in the walk's order before the later `<0 (λb.λc.a c)>`.
// The term seed 21696 drew at e4ff03d calls only the functions that end the
// run; substitution ends at <1 {2:0}>, inside the stuck application of the
// pair's second field, before the third field's <0 -2>.
fn void the_calls_seeds_20748_and_21696_end_at_are_the_first_in_the_walk_order() @test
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
	uint[2] repetitions = { 3, 10 };
	@pool()
	{
		Definitions definitions;
		definitions.init();
		defer definitions.free();
		add_test_types(&definitions);
		add_test_instances(&definitions);
		definitions.add_function("stop", 1, ends_the_run: true);
		definitions.add_function("stop", 1, ends_the_run: true);
		uint[3] functions = { definitions.add_function("f", 2, 1), definitions.add_function("f", 2, 1),
			definitions.add_function("f", 2) };
		String[12] written = { `λa.λb.a`, `λa.λb.{14:0 ((λc.{12:0 (c 2) (c (= 0 0))}) (λc.<1 c>))}`,
			`λa.λb.{14:0 (λc.λd.b) <0 (λc.1)>}`, `λa.λb.(- (λc.{10:0}) a)`, `λa.λb.-1`, `λa.λb.3`, `λa.λb.λc.λd.b`,
			`λa.λb.(λc.{12:0 (c -3) (c 2)}) (λc.<2 c -3>)`, `λa.λb.a b`, `λa.λb.[(/ b a) (λc.{25:0})]`, `λa.λb.λc.c`, `λa.λb.λc.a` };
		TypeIndex[2][12] parameters = { { CIRCLE_TYPE, ANY_TYPE }, { ARRAY_TYPE, ANY_TYPE }, { ANY_TYPE, ANY_TYPE },
			{ ROUND_TYPE, ANY_TYPE }, { I64_TYPE, ANY_TYPE }, { SHAPE_TYPE, ANY_TYPE }, { ANY_TYPE, ANY_TYPE }, { PAIR_TYPE, ANY_TYPE },
			{ BOOL_TYPE, ANY_TYPE }, { F64_TYPE, DUO_OF_SHAPE_ANY_TYPE }, { I64_TYPE, DUO_OF_ANY_NUMBER_TYPE },
			{ DUO_OF_ANY_NUMBER_TYPE, I64_TYPE } };
		uint[12] owners = { 0, 0, 0, 0, 0, 1, 1, 1, 1, 2, 2, 2 };
		List{Term*} bodies;
		bodies.init(tmem);
		foreach (index, source : written)
		{
			Term* body = parse_term(tmem, source);
			assert(definitions.add_method(functions[owners[index]], parameters[index][..], body) == index);
			bodies.push(body);
		}
		String[3] terms = {
			`(λa.<3 (+ [(λb.a) a a] a) <0 (λb.λc.a c)>>) ((λa.{12:0 (a (λb.+nan.0)) (a (< 0 1))}) (λa.<2 {21:0} a>))`,
			`(λa.<3 (+ [(λb.a) a a] a) <0 (λb.λc.a c)>>) ((λa.{12:0 (a (λb.+nan.0)) (a (< 0 1))}) (λa.<2 {12:0} a>))`,
			`(λa.{12:0 (λb.a b) (a {23:0 [0.5 -2 a a] <1 (= 1 2)>}) <0 -2>}) (λa.a [3 -2 a])`,
		};
		String[3] ending_calls = { "<0 (λa.1)>", "<0 (λa.1)>", "<1 {2:0}>" };
		foreach (which, source : terms)
		{
			Term* term = parse_term(tmem, source);
			RunEnd expected = run_by_substitution(term, &definitions, bodies.array_view());
			assert(expected.outcome == ENDED_AT_A_CALL && expected.reached.to_string(tmem) == ending_calls[which],
				"%s: substitution gave %s", source, expected.describe());
			RunEnd alone = run_to_its_end(tmem, term, &definitions, null, 20_000);
			assert(alone.agrees_with(expected), "%s: one thread gave %s, substitution %s", source, alone.describe(), expected.describe());
			foreach (index, workers : both)
			{
				for (uint repetition = 0; repetition < repetitions[index]; repetition++)
				{
					workers.jitter = repetition == 0 ? 0 : 3;
					workers.jitter_seed = (ulong)20748 * 7919 + repetition;
					RunEnd got = run_to_its_end(tmem, term, &definitions, workers, 8 * alone.rules + 20_000);
					assert(got.agrees_with(expected), "%s, %d agents, run %d: gave %s, expected %s", source, workers.agents.len,
						repetition, got.describe(), expected.describe());
				}
			}
		}
	};
}

// `run_to_its_end` that answers each call that ends the run with the next
// of `answers` (`resume_at_ending_call`) and reduces again; `answered` counts
// the answers given. The net stays sound after every answer.
fn RunEnd run_answering(Allocator allocator, Term* term, Definitions* definitions, Workers* workers, ulong max_interactions,
	Term*[] answers, usz* answered)
{
	Net net;
	net.init(TEST_RESERVED_CELLS);
	defer net.free();
	net.definitions = definitions;
	encode(&net, term);
	if (workers) workers.max_seconds = TEST_MAX_SECONDS;
	String source = term.to_string(tmem);
	RunEnd end;
	*answered = 0;
	for (usz turn = 0; turn <= answers.len; turn++)
	{
		Reduction reduction = normalize(&net, max_interactions, TEST_MAX_CELLS, null, workers);
		end.rules += reduction.total();
		end.outcome = reduction.outcome;
		assert(net.every_wire_is_mutual(), "%s left a one-sided wire after %d answers", source, turn);
		assert(net.stored_array_references_match(), "%s left wrong stored array counts after %d answers", source, turn);
		assert(net.free_lists_match_their_counts(), "%s left wrong free list counts after %d answers", source, turn);
		if (reduction.outcome == ENDED_AT_A_CALL && turn < answers.len)
		{
			Reduction erased = resume_at_ending_call(&net, reduction.ending_call, answers[turn]);
			end.rules += erased.total();
			(*answered)++;
			continue;
		}
		if (reduction.outcome == NORMAL_FORM) end.reached = readback(allocator, &net);
		if (reduction.outcome == ENDED_AT_A_CALL) end.reached = readback_ending_call(allocator, &net, reduction.ending_call);
		return end;
	}
	unreachable("the turns end with the answers");
}

// Whether `term` holds, in the body of an abstraction, a call of function 0
// or 1 (the functions that end the run of the random family) whose arguments
// are values.
fn bool keeps_a_call_that_ends_the_run_in_a_body(Term* term, bool in_a_body)
{
	switch (term.kind)
	{
		case ABSTRACTION: return keeps_a_call_that_ends_the_run_in_a_body(term.body, true);
		case APPLICATION: return keeps_a_call_that_ends_the_run_in_a_body(term.function, in_a_body)
			|| keeps_a_call_that_ends_the_run_in_a_body(term.argument, in_a_body);
		case OPERATION: return keeps_a_call_that_ends_the_run_in_a_body(term.left, in_a_body)
			|| keeps_a_call_that_ends_the_run_in_a_body(term.right, in_a_body);
		case LENGTH: return keeps_a_call_that_ends_the_run_in_a_body(term.array, in_a_body);
		case AT: return keeps_a_call_that_ends_the_run_in_a_body(term.array, in_a_body)
			|| keeps_a_call_that_ends_the_run_in_a_body(term.position, in_a_body);
		case UPDATE: return keeps_a_call_that_ends_the_run_in_a_body(term.array, in_a_body)
			|| keeps_a_call_that_ends_the_run_in_a_body(term.position, in_a_body)
			|| keeps_a_call_that_ends_the_run_in_a_body(term.value, in_a_body);
		case CONSTRUCTOR: return any_keeps_a_call_that_ends_the_run_in_a_body(term.fields, in_a_body);
		case MATCH: return keeps_a_call_that_ends_the_run_in_a_body(term.inspected, in_a_body)
			|| any_keeps_a_call_that_ends_the_run_in_a_body(term.arms, in_a_body);
		case ARRAY: return any_keeps_a_call_that_ends_the_run_in_a_body(term.elements, in_a_body);
		case TEXT_JOIN: return any_keeps_a_call_that_ends_the_run_in_a_body(term.parts, in_a_body);
		case CALL:
			if (in_a_body && term.function_index < 2)
			{
				bool values = true;
				foreach (argument : term.arguments)
				{
					switch (argument.kind)
					{
						case NUMBER: case F64: case TEXT: case CONSTRUCTOR: case ABSTRACTION: break;
						case ARRAY: values = values && argument.constructed;
						default: values = false;
					}
				}
				if (values) return true;
			}
			return any_keeps_a_call_that_ends_the_run_in_a_body(term.arguments, in_a_body);
		default: return false;
	}
}

fn bool any_keeps_a_call_that_ends_the_run_in_a_body(Term*[] terms, bool in_a_body)
{
	foreach (term : terms) if (keeps_a_call_that_ends_the_run_in_a_body(term, in_a_body)) return true;
	return false;
}

// Whether `term` holds a call of the function at `function`.
fn bool calls_function(Term* term, uint function)
{
	switch (term.kind)
	{
		case ABSTRACTION: return calls_function(term.body, function);
		case APPLICATION: return calls_function(term.function, function) || calls_function(term.argument, function);
		case OPERATION: return calls_function(term.left, function) || calls_function(term.right, function);
		case LENGTH: return calls_function(term.array, function);
		case AT: return calls_function(term.array, function) || calls_function(term.position, function);
		case UPDATE:
			return calls_function(term.array, function) || calls_function(term.position, function) || calls_function(term.value, function);
		case CONSTRUCTOR: return any_calls_function(term.fields, function);
		case MATCH: return calls_function(term.inspected, function) || any_calls_function(term.arms, function);
		case CALL: return term.function_index == function || any_calls_function(term.arguments, function);
		case ARRAY: return any_calls_function(term.elements, function);
		case TEXT_JOIN: return any_calls_function(term.parts, function);
		default: return false;
	}
}

fn bool any_calls_function(Term*[] terms, uint function)
{
	foreach (term : terms) if (calls_function(term, function)) return true;
	return false;
}
