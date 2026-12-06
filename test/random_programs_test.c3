module mito;
import std::collections::list;
import std::io;

// Random Mito programs as a test of the translator: each seed gives a small
// well-formed program (methods with typed parameters and patterns, guards,
// the forms of match, tuples, arrays, texts, F64s, boxes of `type Box of T`
// and pairs of `type Pair of (A, B)` dispatched on by their instance, some
// made without it as their fields' types are not known,
// function values, bindings,
// and handlers that resume zero, one or two times). It is translated without
// the prelude, reduced on one thread and on several agents, and by the
// substitution reducer when it gets to the end within its limits; all must
// give the same normal form. Its syntax tree printed as source parses to the
// same tree. Calls go only to functions written before, so every program ends.

const uint RANDOM_PROGRAM_SEEDS = 3000;
const ulong RANDOM_PROGRAM_INTERACTIONS = 2_000_000;

enum GeneratedType : char { INTEGER, DECIMAL_NUMBER, WORDS, TRUTH, SHAPE, BOX, PAIR }

const String[*] GENERATED_TYPE_NAMES = { "I64", "F64", "Text", "Bool", "Shape", "Box", "Pair" };

struct GeneratedName @private
{
	String name;
	GeneratedType type;
}

struct GeneratedFunction @private
{
	String name;
	GeneratedType[] parameters;
	bool[] asks_instance;  // by parameter: one of its methods has an instance of Box or of Pair there
}

struct ProgramGenerator @private
{
	ulong state;
	DString* out;
	List{GeneratedName} scope;
	List{GeneratedFunction} functions;
	uint fresh;
	uint indent;
	uint handlers;  // handlers of Ask around the current position
	uint pure;      // inside a guard or a condition of `match:`, which cannot perform
	bool field_unknown;       // the last box or pair made has a field whose type the translation does not know
	uint unknown_boxes_asked; // such boxes given to a function at a position where a method of it has an instance
	uint unknown_pairs_asked; // such pairs given to a function at a position where a method of it has an instance
}

// A guard or a condition of `match:`: a Bool without calls, handlers or
// function values, as those may perform.
fn void ProgramGenerator.condition(&self, uint depth)
{
	self.pure++;
	self.truth(depth);
	self.pure--;
}

fn uint ProgramGenerator.below(&self, uint limit)
{
	// xorshift64*
	self.state ^= self.state >> 12;
	self.state ^= self.state << 25;
	self.state ^= self.state >> 27;
	return (uint)((self.state * 0x2545_F491_4F6C_DD1D) >> 33) % limit;
}

fn bool ProgramGenerator.chance(&self, uint percent) => self.below(100) < percent;

fn void ProgramGenerator.line(&self)
{
	self.out.append_char('\n');
	for (uint level = 0; level < self.indent; level++) self.out.append("  ");
}

fn String ProgramGenerator.fresh_name(&self) => string::tformat("v%d", self.fresh++);

// A name of `type` in scope, or empty.
fn String ProgramGenerator.name_of(&self, GeneratedType type)
{
	List{String} found;
	found.init(tmem);
	foreach (entry : self.scope)
	{
		if (entry.type == type) found.push(entry.name);
	}
	if (found.len() == 0) return "";
	return found[self.below((uint)found.len())];
}

fn void ProgramGenerator.value(&self, GeneratedType type, uint depth)
{
	switch (type)
	{
		case INTEGER: self.integer(depth);
		case DECIMAL_NUMBER: self.decimal(depth);
		case WORDS: self.words(depth);
		case TRUTH: self.truth(depth);
		case SHAPE: self.shape(depth);
		case BOX: self.box(depth);
		case PAIR: self.pair(depth);
	}
}

fn void ProgramGenerator.integer(&self, uint depth)
{
	String name = self.name_of(INTEGER);
	if (depth == 0)
	{
		if (name.len > 0 && self.chance(60))
		{
			self.out.append(name);
			return;
		}
		self.out.appendf("%d", self.below(10));
		return;
	}
	uint choice = self.below(18);
	// What may perform stays out of guards and conditions.
	if (self.pure > 0 && (choice == 3 || (choice >= 11 && choice <= 15))) choice = 17;
	switch (choice)
	{
		case 0:
		case 1:
			self.out.append("(");
			self.integer(depth - 1);
			self.out.append(self.chance(50) ? " + " : self.chance(50) ? " - " : " * ");
			self.integer(depth - 1);
			self.out.append(")");
		case 2:
			self.out.append("(");
			self.integer(depth - 1);
			self.out.appendf(" %s %d)", self.chance(50) ? "mod" : "/", 1 + self.below(4));
		case 3:
			self.call(depth);
		case 4:
			self.out.append("match ");
			self.integer(depth - 1);
			self.out.append(":");
			self.indent++;
			uint arms = 1 + self.below(3);
			for (uint arm = 0; arm < arms; arm++)
			{
				self.line();
				switch (self.below(3))
				{
					case 0: self.out.appendf("%d", self.below(5));
					case 1: self.out.appendf("< %d", self.below(5));
					default: self.out.appendf("in %d to %d", self.below(3), 3 + self.below(3));
				}
				if (self.chance(25))
				{
					self.out.append(" when ");
					self.condition(depth - 1);
				}
				self.out.append(": ");
				self.integer(depth - 1);
			}
			self.line();
			self.out.append("_: ");
			self.integer(depth - 1);
			self.indent--;
			self.line();
			self.out.append("end");
		case 5:
			self.out.append("match:");
			self.indent++;
			self.line();
			self.condition(depth - 1);
			self.out.append(": ");
			self.integer(depth - 1);
			self.line();
			self.out.append("_: ");
			self.integer(depth - 1);
			self.indent--;
			self.line();
			self.out.append("end");
		case 6:
			// A match on two subjects, the tuple arm taken apart.
			self.out.append("match (");
			self.integer(depth - 1);
			self.out.append(", ");
			self.integer(depth - 1);
			self.out.append("):");
			self.indent++;
			self.line();
			String first = self.fresh_name();
			self.out.appendf("(0, %s): %s + 1", first, first);
			self.line();
			String second = self.fresh_name();
			self.out.appendf("(%s, _): %s", second, second);
			self.indent--;
			self.line();
			self.out.append("end");
		case 7:
			self.out.append("length(");
			self.words(depth - 1);
			self.out.append(")");
		case 8:
			self.out.append("at(Array(I64, ");
			for (uint element = 0; element < 3; element++)
			{
				if (element > 0) self.out.append(" ");
				self.out.append("(");
				self.integer(depth - 1);
				self.out.append(")");
			}
			self.out.appendf("), %d)", self.below(3));
		case 9:
			self.out.append("match ");
			self.truth(depth - 1);
			self.out.append(":");
			self.indent++;
			self.line();
			self.out.append("True: ");
			self.integer(depth - 1);
			self.line();
			self.out.append("_: ");
			self.integer(depth - 1);
			self.indent--;
			self.line();
			self.out.append("end");
		case 10:
			self.out.append("match ");
			self.shape(depth - 1);
			self.out.append(":");
			self.indent++;
			self.line();
			String radius = self.fresh_name();
			self.out.appendf("Circle(%s): %s * 3", radius, radius);
			self.line();
			String side = self.fresh_name();
			self.out.appendf("Square(%s): %s + 2", side, side);
			self.indent--;
			self.line();
			self.out.append("end");
		case 11:
			// A function value, applied at once.
			String parameter = self.fresh_name();
			self.out.appendf("(do(%s):", parameter);
			self.scope.push({ parameter, INTEGER });
			self.indent++;
			self.line();
			self.integer(depth - 1);
			self.indent--;
			self.scope.remove_last();
			self.line();
			self.out.append("end)(");
			self.integer(depth - 1);
			self.out.append(")");
		case 12:
		case 13:
			self.handled(depth);
		case 14:
			if (self.handlers > 0)
			{
				self.out.append("Ask.get()");
				return;
			}
			self.integer(depth - 1);
		case 15:
			self.out.append("(");
			self.block(depth - 1);
			self.out.append(")");
		case 16:
			// A box or a pair taken apart by the instance it is of.
			self.out.append("match ");
			bool box = self.chance(50);
			if (box)
			{
				self.box(depth - 1);
			}
			else
			{
				self.pair(depth - 1);
			}
			self.out.append(":");
			self.indent++;
			self.line();
			String inner = self.fresh_name();
			self.out.appendf(box ? "Box(%s of I64): %s + 1" : "Pair(%s of I64, _): %s + 1", inner, inner);
			self.line();
			self.out.append(box ? "_ of Box of Text: 2" : "_ of Pair of (A, Text): 2");
			self.line();
			self.out.append("_: 0");
			self.indent--;
			self.line();
			self.out.append("end");
		default:
			if (name.len > 0)
			{
				self.out.append(name);
				return;
			}
			self.out.appendf("%d", self.below(10));
	}
}

// A block made a value: a function value without parameters, applied.
fn void ProgramGenerator.block(&self, uint depth)
{
	self.out.append("(do():");
	self.indent++;
	sz scope_length = self.scope.len();
	uint bindings = self.below(3);
	for (uint binding = 0; binding < bindings; binding++)
	{
		self.line();
		if (self.chance(30))
		{
			String a = self.fresh_name();
			String b = self.fresh_name();
			self.out.appendf("(%s, %s) := (", a, b);
			self.integer(depth);
			self.out.append(", ");
			self.decimal(depth);
			self.out.append(")");
			self.scope.push({ a, INTEGER });
			self.scope.push({ b, DECIMAL_NUMBER });
			continue;
		}
		String name = self.fresh_name();
		GeneratedType type = GeneratedType::from_ordinal(self.below(GeneratedType::values.len));
		self.out.appendf("%s := ", name);
		self.value(type, depth);
		self.scope.push({ name, type });
	}
	self.line();
	self.integer(depth);
	while (self.scope.len() > scope_length) self.scope.remove_last();
	self.indent--;
	self.line();
	self.out.append("end)()");
}

// A handler of Ask around an expression that may perform Ask.get(), resuming
// zero, one or two times, with a state or without.
fn void ProgramGenerator.handled(&self, uint depth)
{
	bool stateful = self.chance(40);
	self.out.append("handle ");
	self.handlers++;
	self.integer(depth - 1);
	if (self.chance(70))
	{
		self.out.append(" + Ask.get()");
	}
	self.handlers--;
	if (stateful) self.out.appendf(" with s := %d", self.below(5));
	self.out.append(":");
	self.indent++;
	self.line();
	self.out.append("Ask.get(): ");
	switch (self.below(3))
	{
		case 0: self.out.appendf("%d", self.below(10));
		case 1: self.out.appendf(stateful ? "resumeWithState(s, s + %d)" : "resume(%d)", self.below(5));
		default: self.out.appendf(stateful ? "resumeWithState(1, s + 1) + resumeWithState(2, s)" : "resume(1) * 10 + resume(2)");
	}
	if (self.chance(60))
	{
		self.line();
		String result = self.fresh_name();
		self.out.appendf(stateful ? "return(%s): %s + s" : "return(%s): %s + 1", result, result);
	}
	self.indent--;
	self.line();
	self.out.append("end");
}

fn void ProgramGenerator.decimal(&self, uint depth)
{
	String name = self.name_of(DECIMAL_NUMBER);
	if (depth == 0 || self.chance(40))
	{
		if (name.len > 0 && self.chance(50))
		{
			self.out.append(name);
			return;
		}
		static String[*] literals = { "0.5", "1.5", "2.25", "-1.0", "1e2", "0.0" };
		self.out.append(literals[self.below(literals.len)]);
		return;
	}
	self.out.append("(");
	self.decimal(depth - 1);
	switch (self.below(4))
	{
		case 0: self.out.append(" + ");
		case 1: self.out.append(" - ");
		case 2: self.out.append(" * ");
		default:
			self.out.append(" / 2.0)");
			return;
	}
	self.decimal(depth - 1);
	self.out.append(")");
}

fn void ProgramGenerator.words(&self, uint depth)
{
	String name = self.name_of(WORDS);
	if (depth == 0 || self.chance(40))
	{
		if (name.len > 0 && self.chance(50))
		{
			self.out.append(name);
			return;
		}
		static String[*] literals = { `"a"`, `"bc"`, `""`, `"é\t"` };
		self.out.append(literals[self.below(literals.len)]);
		return;
	}
	self.out.append("text(");
	self.words(depth - 1);
	self.out.append(", ");
	if (self.chance(50))
	{
		self.integer(depth - 1);
	}
	else
	{
		self.words(depth - 1);
	}
	self.out.append(")");
}

fn void ProgramGenerator.truth(&self, uint depth)
{
	if (depth == 0)
	{
		self.out.append(self.chance(50) ? "True" : "False");
		return;
	}
	switch (self.below(6))
	{
		case 0:
		case 1:
			self.out.append("(");
			self.integer(depth - 1);
			static String[*] comparisons = { " < ", " = ", " >= ", " > ", " <= " };
			self.out.append(comparisons[self.below(comparisons.len)]);
			self.integer(depth - 1);
			self.out.append(")");
		case 2:
			self.out.append("(");
			self.truth(depth - 1);
			self.out.append(self.chance(50) ? " and " : " or ");
			self.truth(depth - 1);
			self.out.append(")");
		case 3:
			self.out.append("(not ");
			self.truth(depth - 1);
			self.out.append(")");
		case 4:
			self.out.append("(");
			self.words(depth - 1);
			self.out.append(self.chance(50) ? " < " : " = ");
			self.words(depth - 1);
			self.out.append(")");
		default:
			self.out.append("(");
			self.decimal(depth - 1);
			self.out.append(" < ");
			self.decimal(depth - 1);
			self.out.append(")");
	}
}

fn void ProgramGenerator.shape(&self, uint depth)
{
	String name = self.name_of(SHAPE);
	if (name.len > 0 && self.chance(50))
	{
		self.out.append(name);
		return;
	}
	self.out.append(self.chance(50) ? "Circle(" : "Square(");
	self.integer(depth == 0 ? 0 : depth - 1);
	self.out.append(")");
}

// A box of an I64, a text or an F64: a `Box of I64`, `Box of Text` or `Box of
// Number`, the instances the program names. Its field is sometimes given
// through a function value, so that the translation does not know its type
// and makes the box without its instance.
fn void ProgramGenerator.box(&self, uint depth)
{
	String name = self.name_of(BOX);
	if (name.len > 0 && self.chance(50))
	{
		self.out.append(name);
		self.field_unknown = false;
		return;
	}
	// A function value may perform, so it stays out of guards and conditions.
	bool unknown = self.pure == 0 && self.chance(40);
	self.out.append(unknown ? "Box((do(x): x end)(" : "Box(");
	switch (self.below(3))
	{
		case 0: self.integer(depth == 0 ? 0 : depth - 1);
		case 1: self.words(depth == 0 ? 0 : depth - 1);
		default: self.decimal(depth == 0 ? 0 : depth - 1);
	}
	self.out.append(unknown ? "))" : ")");
	self.field_unknown = unknown;
}

// A pair of an I64 or a text and an I64, a text or an F64, of one of the
// instances of Pair the program names when its arguments fit one, or of Pair.
// Its fields are sometimes given through a function value, as a box's is.
fn void ProgramGenerator.pair(&self, uint depth)
{
	String name = self.name_of(PAIR);
	if (name.len > 0 && self.chance(50))
	{
		self.out.append(name);
		self.field_unknown = false;
		return;
	}
	bool unknown = self.pure == 0 && self.chance(40);
	self.out.append(unknown ? "Pair((do(x): x end)(" : "Pair(");
	if (self.chance(50))
	{
		self.integer(depth == 0 ? 0 : depth - 1);
	}
	else
	{
		self.words(depth == 0 ? 0 : depth - 1);
	}
	self.out.append(unknown ? "), " : ", ");
	switch (self.below(3))
	{
		case 0: self.integer(depth == 0 ? 0 : depth - 1);
		case 1: self.words(depth == 0 ? 0 : depth - 1);
		default: self.decimal(depth == 0 ? 0 : depth - 1);
	}
	self.out.append(")");
	self.field_unknown = unknown;
}

// A call of a function written before, with arguments of its parameters' types.
fn void ProgramGenerator.call(&self, uint depth)
{
	if (self.functions.len() == 0)
	{
		self.out.appendf("%d", self.below(10));
		return;
	}
	GeneratedFunction function = self.functions[self.below((uint)self.functions.len())];
	self.out.appendf("%s(", function.name);
	foreach (index, type : function.parameters)
	{
		if (index > 0) self.out.append(", ");
		self.value(type, depth - 1);
		if (!function.asks_instance[index] || !self.field_unknown) continue;
		if (type == BOX) self.unknown_boxes_asked++;
		if (type == PAIR) self.unknown_pairs_asked++;
	}
	self.out.append(")");
}

// A parameter of a method head: a name with or without its type, `_`, or a
// pattern that can fail. Binds the names it has. Returns whether it is of an
// instance of Box or of Pair.
fn bool ProgramGenerator.parameter(&self, GeneratedType type, bool refutable)
{
	String name = self.fresh_name();
	if (refutable)
	{
		switch (type)
		{
			case INTEGER:
				if (self.chance(50))
				{
					self.out.appendf("%d", self.below(4));
					return false;
				}
			case SHAPE:
				String field = self.fresh_name();
				self.out.appendf("%s(%s)", self.chance(50) ? "Circle" : "Square", field);
				self.scope.push({ field, INTEGER });
				return false;
			case BOX:
				static String[*] instances = { "Box of I64", "Box of Text", "Box of Number" };
				self.out.appendf("%s of %s", name, instances[self.below(instances.len)]);
				self.scope.push({ name, BOX });
				return true;
			case PAIR:
				static String[*] pair_instances = { "Pair of (I64, Text)", "Pair of (I64, B)", "Pair of (A, Text)", "Pair of (Number, B)" };
				self.out.appendf("%s of %s", name, pair_instances[self.below(pair_instances.len)]);
				self.scope.push({ name, PAIR });
				return true;
			case WORDS:
				self.out.append(`"a"`);
				return false;
			default:
				break;
		}
	}
	if (self.chance(15))
	{
		self.out.append("_");
		return false;
	}
	self.out.append(name);
	if (self.chance(60))
	{
		String written = GENERATED_TYPE_NAMES[type.ordinal];
		if (type == BOX && self.chance(50)) written = "Box of T";
		if (type == PAIR && self.chance(50)) written = "Pair of (A, B)";
		self.out.appendf(" of %s", written);
	}
	self.scope.push({ name, type });
	return false;
}

fn void ProgramGenerator.function(&self, uint index)
{
	String name = string::tformat("f%d", index);
	uint count = 1 + self.below(2);
	GeneratedType[] parameters = alloc::new_array(tmem, GeneratedType, count);
	foreach (&parameter : parameters) *parameter = GeneratedType::from_ordinal(self.below(GeneratedType::values.len));
	bool[] asks_instance = alloc::new_array(tmem, bool, count);
	// Methods that can fail first, then one that takes every argument.
	uint refutable = self.below(3);
	for (uint method = 0; method <= refutable; method++)
	{
		bool last = method == refutable;
		self.out.appendf("%s(", name);
		foreach (position, type : parameters)
		{
			if (position > 0) self.out.append(", ");
			if (self.parameter(type, !last && (position == 0 || self.chance(30)))) asks_instance[position] = true;
		}
		self.out.append(")");
		// A guard keeps a method from taking every argument a later one of the same types takes.
		if (!last)
		{
			self.out.append(" when ");
			self.condition(1);
		}
		self.out.append(":");
		self.indent++;
		self.line();
		self.integer(3);
		self.indent--;
		self.scope.clear();
		self.out.append("\nend\n");
	}
	self.functions.push({ name, parameters, asks_instance });
}

// The source of the program of `seed`; adds to `unknown_asked` the boxes and
// the pairs made without their instance that it gives to a function with a
// method for an instance of their type at that position.
fn String generated_program(ulong seed, uint[2]* unknown_asked = null) @private
{
	DString out;
	out.init(tmem);
	ProgramGenerator generator = { .state = seed * 0x9E37_79B9_7F4A_7C15 + 1, .out = &out };
	generator.scope.init(tmem);
	generator.functions.init(tmem);
	out.append("enum Shape: Circle(r) Square(s) end\ntype Box of T: value of T end\n"
		"type Pair of (A, B): first of A second of B end\neffect Ask: get() end\n");
	uint functions = 1 + generator.below(4);
	for (uint index = 0; index < functions; index++) generator.function(index);
	out.append("main(): (");
	for (uint call = 0; call < 2; call++)
	{
		if (call > 0) out.append(", ");
		generator.call(3);
	}
	out.append(") end\n");
	if (unknown_asked)
	{
		(*unknown_asked)[0] += generator.unknown_boxes_asked;
		(*unknown_asked)[1] += generator.unknown_pairs_asked;
	}
	return out.str_view();
}

// Seeds from MITO_FIRST_SEED (default 1), MITO_SEEDS of them (at most and by
// default RANDOM_PROGRAM_SEEDS), so that a sanitizer run can take them in parts.
fn void random_programs_agree_on_one_thread_on_agents_and_by_substitution() @test
{
	Workers workers;
	workers.init(language_test_agents());
	defer workers.free();
	uint followed = 0;
	uint stopped = 0;
	uint[2] unknown_asked;  // boxes and pairs, in the programs compared by substitution
	ulong first = first_seed();
	uint count = seeds_per_family(RANDOM_PROGRAM_SEEDS);
	for (ulong seed = first; seed < first + count; seed++)
	{
		@pool()
		{
			uint[2] asked;
			String source = generated_program(seed, &asked);
			expect_round_trip(string::tformat("seed %d", seed), source);
			Program program;
			defer program.free();
			if (catch program.translate(tmem, source, false))
			{
				unreachable("seed %d did not translate: %s\n%s", seed, program.error.describe(tmem), source);
			}
			Term* main_call = program.call_without_arguments(tmem, "main");
			Reduction reduction;
			Term* alone = reduce_together(tmem, main_call, &reduction, RANDOM_PROGRAM_INTERACTIONS, null, &program.definitions);
			if (!alone)
			{
				stopped++;
				continue;
			}
			Term* together = reduce_together(tmem, main_call, &reduction, RANDOM_PROGRAM_INTERACTIONS, &workers, &program.definitions);
			assert(together != null && together.equals(alone), "seed %d gave %s on one thread and %s on %d agents (%s)\n%s", seed,
				alone.to_string(tmem), together ? together.to_string(tmem) : "nothing", workers.agents.len, reduction.outcome, source);
			ReferenceReduction reference = reduce_by_substitution(tmem, main_call, 200_000, 2_000_000, &program.definitions,
				program.method_bodies.array_view());
			if (!reference.normal_form) continue;
			followed++;
			unknown_asked[0] += asked[0];
			unknown_asked[1] += asked[1];
			assert(reference.normal_form.equals(alone), "seed %d gave %s by substitution and %s on the machine\n%s", seed,
				reference.normal_form.to_string(tmem), alone.to_string(tmem), source);
		};
	}
	assert(stopped * 10 < count, "%d of %d programs met the interaction limit", stopped, count);
	assert(followed * 2 > count, "the substitution reducer followed only %d of %d programs", followed, count);
	io::printfn("%d programs compared by substitution gave %d boxes and %d pairs made without their instance to a method for "
		"an instance", followed, unknown_asked[0], unknown_asked[1]);
	assert(unknown_asked[0] * 10 > followed, "only %d boxes made without their instance went to a method for an instance in %d "
		"programs", unknown_asked[0], followed);
	assert(unknown_asked[1] * 10 > followed, "only %d pairs made without their instance went to a method for an instance in %d "
		"programs", unknown_asked[1], followed);
}
