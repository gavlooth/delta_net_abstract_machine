module mito;
import std::collections::list;

// ---- Patterns

fn void? Translator.check_new_name(&self, uint node, String name, List{String}* names)
{
	if (names.contains(name)) self.fail(node, string::tformat("`%s` is named twice in one pattern", name))!;
	names.push(name);
}

fn bool Translator.is_array_pattern(&self, uint pattern) @inline
{
	SyntaxNode* node = self.tree.node(pattern);
	return node.kind == CONSTRUCTOR_PATTERN && !self.is_qualified(pattern) && self.name(pattern) == "Array" && node.number == 1;
}

// Checks the names in `pattern` and adds those it binds to `names`.
fn void? Translator.check_pattern(&self, uint pattern, List{String}* names)
{
	SyntaxNode* node = self.tree.node(pattern);
	switch (node.kind)
	{
		case WILDCARD:
			if (node.child_count > 0) self.resolve_annotation(self.tree.child(pattern, 0))!;
		case NAME_PATTERN:
			self.check_new_name(pattern, self.name(pattern), names)!;
			if (node.child_count > 0) self.resolve_annotation(self.tree.child(pattern, 0))!;
		case REST_PATTERN:
			self.check_new_name(pattern, self.name(pattern), names)!;
		case NUMBER:
		case DECIMAL:
		case TEXT_LITERAL:
		case BOOLEAN:
		case COMPARISON_PATTERN:
		case RANGE_PATTERN:
			if (node.kind == RANGE_PATTERN && node.child_count == 1) self.range_constructor(pattern)!;
		case CONSTRUCTOR_PATTERN:
			if (self.is_array_pattern(pattern))
			{
				foreach (child : self.tree.children_of(pattern)) self.check_pattern(child, names)!;
				break;
			}
			String name = self.name(pattern);
			ConstructorInfo* constructor = self.find_constructor(pattern)!;
			if (!constructor)
			{
				TypeIndex type;
				if (self.find_type(pattern, &type)!)
				{
					self.fail(pattern, string::tformat("`%s` is a type; a pattern for any value of it is `x of %s`", name, name))!;
				}
				self.fail(pattern, string::tformat("unknown constructor `%s`", name))!;
			}
			if (node.child_count != constructor.field_count)
			{
				self.fail(pattern, string::tformat("`%s` has %d fields, and the pattern gives %d", name,
					constructor.field_count, node.child_count))!;
			}
			foreach (child : self.tree.children_of(pattern)) self.check_pattern(child, names)!;
		case OR_PATTERN:
			List{String} left;
			left.init(self.allocator);
			defer left.free();
			List{String} right;
			right.init(self.allocator);
			defer right.free();
			foreach (name : *names)
			{
				left.push(name);
				right.push(name);
			}
			self.check_pattern(self.tree.child(pattern, 0), &left)!;
			self.check_pattern(self.tree.child(pattern, 1), &right)!;
			bool same = left.len() == right.len();
			foreach (name : left) same = same && right.contains(name);
			if (!same) self.fail(pattern, "both sides of `or` must name the same values")!;
			for (sz index = names.len(); index < left.len(); index++) names.push(left[index]);
		case AS_PATTERN:
			self.check_pattern(self.tree.child(pattern, 0), names)!;
			self.check_new_name(pattern, self.name(pattern), names)!;
		case TUPLE_PATTERN:
			self.tuple_constructor(pattern, node.child_count)!;
			foreach (child : self.tree.children_of(pattern)) self.check_pattern(child, names)!;
		case OPERATION_PATTERN:
			uint[] fields = self.pattern_fields(pattern);
			self.find_operation(pattern, fields.len)!;
			foreach (child : fields) self.check_pattern(child, names)!;
		default:
			unreachable("not a pattern");
	}
}

fn Row? Translator.method_row(&self, uint method, String[] parameter_variables)
{
	uint[] parameters = self.parameters_of(method);
	List{String} names;
	names.init(self.allocator);
	defer names.free();
	PatternTest[] tests = alloc::new_array(self.allocator, PatternTest, parameters.len);
	foreach (index, parameter : parameters)
	{
		self.check_pattern(parameter, &names)!;
		tests[index] = { parameter_variables[index], parameter };
	}
	return { .tests = tests, .condition = self.guard_of(method), .body = self.block_of(method), .origin = method };
}

// `rows` with its first row replaced by `first`.
fn Row[] Translator.with_first(&self, Row[] rows, Row[] first)
{
	Row[] result = alloc::new_array(self.allocator, Row, first.len + rows.len - 1);
	result[:first.len] = first[..];
	result[first.len..] = rows[1..];
	return result;
}

// `row` without its first test, and with `subject` named `name` when `name` is not empty.
fn Row Translator.after_first_test(&self, Row row, String name = "", String subject = "")
{
	Row next = row;
	next.tests = row.tests[1..];
	if (name.len > 0)
	{
		next.named = alloc::new_array(self.allocator, Named, row.named.len + 1);
		next.named[:row.named.len] = row.named[..];
		next.named[row.named.len] = { name, subject };
	}
	return next;
}

fn Fact* find_fact(Fact[] facts, String subject) @private
{
	foreach_r (&fact : facts)
	{
		if (fact.subject == subject) return fact;
	}
	return null;
}

fn Fact[] Translator.with_fact(&self, Fact[] facts, Fact fact)
{
	Fact[] result = alloc::new_array(self.allocator, Fact, facts.len + 1);
	result[:facts.len] = facts[..];
	result[facts.len] = fact;
	return result;
}

enum TypeKnowledge @private { KNOWN, DISJOINT, NEEDS_TEST }

fn TypeKnowledge Translator.knowledge(&self, Fact* fact, TypeIndex wanted)
{
	if (wanted == ANY_TYPE) return KNOWN;
	TypeIndex known = fact ? fact.type : ANY_TYPE;
	Definitions* definitions = &self.program.definitions;
	if (definitions.is_subtype(known, wanted)) return KNOWN;
	TypeIndex shared;
	if (definitions.meet(known, wanted, &shared)) return NEEDS_TEST;
	return DISJOINT;
}

// Whether every value `pattern` matches is of type `type`.
fn bool Translator.needs_type(&self, uint pattern, TypeIndex type)
{
	Definitions* definitions = &self.program.definitions;
	SyntaxNode* node = self.tree.node(pattern);
	switch (node.kind)
	{
		case WILDCARD:
		case NAME_PATTERN:
			if (node.child_count == 0) return false;
			TypeIndex annotated;
			if (!self.lookup_type(self.tree.child(pattern, 0), &annotated)) return false;
			return definitions.is_subtype(annotated, type);
		case NUMBER:
		case DECIMAL:
		case TEXT_LITERAL:
			return definitions.is_subtype(literal_type(node.kind), type);
		case BOOLEAN:
			return definitions.is_subtype(BOOL_TYPE, type);
		case CONSTRUCTOR_PATTERN:
		case TUPLE_PATTERN:
		case OPERATION_PATTERN:
			ConstructorInfo* constructor = self.pattern_constructor(pattern);
			return constructor && definitions.is_subtype(constructor.type, type);
		case OR_PATTERN:
			return self.needs_type(self.tree.child(pattern, 0), type) && self.needs_type(self.tree.child(pattern, 1), type);
		case AS_PATTERN:
			return self.needs_type(self.tree.child(pattern, 0), type);
		default:
			return false;
	}
}

// Whether no row can match unless `subject` is of type `type`: each has a test
// that needs it, or a test that the facts already refute.
fn bool Translator.every_row_needs_type(&self, Row[] rows, Fact[] facts, String subject, TypeIndex type)
{
	foreach (row : rows)
	{
		bool needs = false;
		foreach (test : row.tests)
		{
			needs = needs || self.test_needs_type(test, facts, subject, type) || self.is_refuted(test, facts);
		}
		if (!needs) return false;
	}
	return true;
}

// Whether `test` fails unless `subject` is of type `type`: it tests the
// subject itself, or it tests a constructor the facts know the fields of, and
// one of its field patterns needs the type of a field that is the subject.
fn bool Translator.test_needs_type(&self, PatternTest test, Fact[] facts, String subject, TypeIndex type)
{
	if (test.subject == subject) return self.needs_type(test.pattern, type);
	SyntaxNode* pattern = self.tree.node(test.pattern);
	if (pattern.kind == AS_PATTERN) return self.test_needs_type({ test.subject, self.tree.child(test.pattern, 0) }, facts, subject, type);
	if (pattern.kind == OR_PATTERN)
	{
		return self.test_needs_type({ test.subject, self.tree.child(test.pattern, 0) }, facts, subject, type)
			&& self.test_needs_type({ test.subject, self.tree.child(test.pattern, 1) }, facts, subject, type);
	}
	if (pattern.kind != CONSTRUCTOR_PATTERN && pattern.kind != TUPLE_PATTERN && pattern.kind != OPERATION_PATTERN) return false;
	Fact* fact = find_fact(facts, test.subject);
	ConstructorInfo* constructor = self.pattern_constructor(test.pattern);
	if (!fact || !constructor || fact.tag < 0 || fact.type != constructor.type || fact.tag != constructor.tag) return false;
	foreach (index, field : self.pattern_fields(test.pattern))
	{
		if (self.test_needs_type({ fact.fields[index], field }, facts, subject, type)) return true;
	}
	return false;
}

// Whether the facts show that `test` fails: the subject's type has nothing in
// common with the pattern's, or its constructor is another one.
fn bool Translator.is_refuted(&self, PatternTest test, Fact[] facts)
{
	Fact* fact = find_fact(facts, test.subject);
	if (!fact) return false;
	SyntaxNode* pattern = self.tree.node(test.pattern);
	TypeIndex wanted;
	switch (pattern.kind)
	{
		case NUMBER:
		case DECIMAL:
		case TEXT_LITERAL:
			wanted = literal_type(pattern.kind);
		case BOOLEAN:
		case CONSTRUCTOR_PATTERN:
		case TUPLE_PATTERN:
		case OPERATION_PATTERN:
			if (self.is_array_pattern(test.pattern))
			{
				wanted = ARRAY_TYPE;
				break;
			}
			ConstructorInfo* constructor = pattern.kind == BOOLEAN
				? self.program.constructor_of(BOOL_TYPE, pattern.number == 1 ? TRUE_TAG : FALSE_TAG)
				: self.pattern_constructor(test.pattern);
			if (!constructor) return false;
			if (fact.tag >= 0 && fact.type == constructor.type && fact.tag != constructor.tag) return true;
			wanted = constructor.type;
		case REST_PATTERN:
			wanted = ARRAY_TYPE;
		case WILDCARD:
		case NAME_PATTERN:
			if (pattern.child_count == 0) return false;
			if (!self.lookup_type(self.tree.child(test.pattern, 0), &wanted)) return false;
		default:
			return false;
	}
	return self.knowledge(fact, wanted) == DISJOINT;
}

// The term that tries `rows` in order on the subjects, or null when it can
// happen that none of them matches.
fn Term*? Translator.compile(&self, Row[] rows, Fact[] facts)
{
	if (rows.len == 0)
	{
		if (self.failure && self.is_no_match(self.failure)) self.note(self.owner(), { NO_MATCH_OPERATION }, MAY_NO_MATCH);
		return self.failure;
	}
	Row row = rows[0];
	if (row.tests.len == 0) return self.compile_complete_row(rows, facts);
	PatternTest test = row.tests[0];
	Fact* fact = find_fact(facts, test.subject);
	SyntaxNode* pattern = self.tree.node(test.pattern);
	switch (pattern.kind)
	{
		case WILDCARD:
		case NAME_PATTERN:
		case REST_PATTERN:
			TypeIndex wanted = pattern.kind == REST_PATTERN ? ARRAY_TYPE : ANY_TYPE;
			if (pattern.kind != REST_PATTERN && pattern.child_count > 0) wanted = self.resolve_annotation(self.tree.child(test.pattern, 0))!;
			switch (self.knowledge(fact, wanted))
			{
				case KNOWN:
					String name = pattern.kind != WILDCARD ? self.name(test.pattern) : "";
					return self.compile(self.with_first(rows, { self.after_first_test(row, name, test.subject) }), facts);
				case DISJOINT:
					return self.compile(rows[1..], facts);
				case NEEDS_TEST:
					return self.compile_type_test(rows, facts, test.subject, wanted);
			}
		case NUMBER:
		case DECIMAL:
		case TEXT_LITERAL:
			TypeIndex wanted = literal_type(pattern.kind);
			switch (self.knowledge(fact, wanted))
			{
				case KNOWN:
					Term* matched = self.compile(self.with_first(rows, { self.after_first_test(row) }), facts)!;
					Term* failed = self.compile(rows[1..], facts)!;
					if (!matched || !failed) return null;
					Term* equal = operation_term(self.allocator, EQUAL, self.variable(test.subject), self.literal_term(test.pattern));
					return self.branch(equal, matched, failed);
				case DISJOINT:
					return self.compile(rows[1..], facts);
				case NEEDS_TEST:
					return self.compile_type_test(rows, facts, test.subject, wanted);
			}
		case BOOLEAN:
		case CONSTRUCTOR_PATTERN:
		case TUPLE_PATTERN:
		case OPERATION_PATTERN:
			if (self.is_array_pattern(test.pattern))
			{
				switch (self.knowledge(fact, ARRAY_TYPE))
				{
					case KNOWN:
						return self.compile_array_pattern(rows, facts);
					case DISJOINT:
						return self.compile(rows[1..], facts);
					case NEEDS_TEST:
						return self.compile_type_test(rows, facts, test.subject, ARRAY_TYPE);
				}
			}
			ConstructorInfo constructor;
			if (pattern.kind == BOOLEAN)
			{
				constructor = *self.program.constructor_of(BOOL_TYPE, pattern.number == 1 ? TRUE_TAG : FALSE_TAG);
			}
			else
			{
				constructor = *self.pattern_constructor(test.pattern);
			}
			switch (self.knowledge(fact, constructor.type))
			{
				case KNOWN:
					return self.compile_constructor(rows, facts, fact, constructor);
				case DISJOINT:
					return self.compile(rows[1..], facts);
				case NEEDS_TEST:
					return self.compile_type_test(rows, facts, test.subject, constructor.type);
			}
		case COMPARISON_PATTERN:
			uint operand_node = self.tree.child(test.pattern, 0);
			Term* operand = self.pure_with_names(operand_node, row.named, facts, "a value in a pattern")!;
			TypeIndex operand_type = self.known_type_with_names(operand_node, row.named, facts);
			if (is_compared_by_the_machine(operand_type))
			{
				switch (self.knowledge(fact, operand_type))
				{
					case KNOWN: break;
					case DISJOINT: return self.compile(rows[1..], facts);
					case NEEDS_TEST: return self.compile_type_test(rows, facts, test.subject, operand_type);
				}
			}
			Term* matched = self.compile(self.with_first(rows, { self.after_first_test(row) }), facts)!;
			Term* failed = self.compile(rows[1..], facts)!;
			if (!matched || !failed) return null;
			TypeIndex subject_type = fact ? fact.type : ANY_TYPE;
			Term* compared = self.comparison_term(pattern.operator, self.variable(test.subject), subject_type, operand, operand_type);
			return self.branch(compared, matched, failed);
		case RANGE_PATTERN:
			if (pattern.child_count == 1) return self.compile_range_value(rows, facts, fact);
			uint low_node = self.tree.child(test.pattern, 0);
			uint high_node = self.tree.child(test.pattern, 1);
			Term* low = self.pure_with_names(low_node, row.named, facts, "a value in a pattern")!;
			Term* high = self.pure_with_names(high_node, row.named, facts, "a value in a pattern")!;
			TypeIndex low_type = self.known_type_with_names(low_node, row.named, facts);
			TypeIndex high_type = self.known_type_with_names(high_node, row.named, facts);
			if (low_type == high_type && is_compared_by_the_machine(low_type))
			{
				switch (self.knowledge(fact, low_type))
				{
					case KNOWN: break;
					case DISJOINT: return self.compile(rows[1..], facts);
					case NEEDS_TEST: return self.compile_type_test(rows, facts, test.subject, low_type);
				}
			}
			Term* matched = self.compile(self.with_first(rows, { self.after_first_test(row) }), facts)!;
			Term* failed = self.compile(rows[1..], facts)!;
			if (!matched || !failed) return null;
			TypeIndex subject_type = fact ? fact.type : ANY_TYPE;
			return self.range_test(self.variable(test.subject), subject_type, low, low_type, high, high_type, matched, failed);
		case OR_PATTERN:
			Row left = row;
			Row right = row;
			left.tests = alloc::new_array(self.allocator, PatternTest, row.tests.len);
			left.tests[..] = row.tests[..];
			left.tests[0].pattern = self.tree.child(test.pattern, 0);
			right.tests = alloc::new_array(self.allocator, PatternTest, row.tests.len);
			right.tests[..] = row.tests[..];
			right.tests[0].pattern = self.tree.child(test.pattern, 1);
			return self.compile(self.with_first(rows, { left, right }), facts);
		case AS_PATTERN:
			Row named = self.after_first_test(row, self.name(test.pattern), test.subject);
			named.tests = alloc::new_array(self.allocator, PatternTest, row.tests.len);
			named.tests[..] = row.tests[..];
			named.tests[0].pattern = self.tree.child(test.pattern, 0);
			return self.compile(self.with_first(rows, { named }), facts);
		default:
			unreachable("not a pattern");
	}
}

// Whether the machine compares two values of `type` with = and <: numbers of
// one type, or two texts. A comparison pattern whose value is known to be of
// such a type matches only subjects of that type, so that an I64 is never
// compared with an F64 or a text, which would stay an unreduced operation.
fn bool is_compared_by_the_machine(TypeIndex type) => type == I64_TYPE || type == F64_TYPE || type == TEXT_TYPE;

// `in r` with `r` a range value: a match on the range, whose one arm tests the
// subject against its two ends.
fn Term*? Translator.compile_range_value(&self, Row[] rows, Fact[] facts, Fact* fact)
{
	Row row = rows[0];
	PatternTest test = row.tests[0];
	uint range_node = self.tree.child(test.pattern, 0);
	Term* range = self.pure_with_names(range_node, row.named, facts, "a value in a pattern")!;
	TypeIndex range_type = self.program.range_constructor_info().type;  // check_pattern or prelude added it
	if (self.known_type_with_names(range_node, row.named, facts) != range_type)
	{
		range = self.type_test_call(range_type, true, range);
	}
	Term* matched = self.compile(self.with_first(rows, { self.after_first_test(row) }), facts)!;
	Term* failed = self.compile(rows[1..], facts)!;
	if (!matched || !failed) return null;
	String low = self.fresh_variable();
	String high = self.fresh_variable();
	TypeIndex subject_type = fact ? fact.type : ANY_TYPE;
	Term* inside = self.range_test(self.variable(test.subject), subject_type, self.variable(low), ANY_TYPE,
		self.variable(high), ANY_TYPE, matched, failed);
	inside = abstract_over(self.allocator, low, abstract_over(self.allocator, high, inside));
	return match_term(self.allocator, range, self.terms({ inside }));
}

// `matched` when `low <= value` and `value <= high`, `failed` otherwise.
// Computes a Bool first so `failed` is emitted once rather than duplicated per range arm.
fn Term* Translator.range_test(&self, Term* value, TypeIndex value_type, Term* low, TypeIndex low_type, Term* high,
	TypeIndex high_type, Term* matched, Term* failed)
{
	Term* below = self.comparison_term(LESS, value, value_type, low, low_type);
	Term* above = self.comparison_term(LESS, high, high_type, value, value_type);
	Term* in_range = self.branch(below, bool_term(self.allocator, false),
		self.branch(above, bool_term(self.allocator, false), bool_term(self.allocator, true)));
	return self.branch(in_range, matched, failed);
}

// The first row has passed all its tests: its body, after its guard when it has one.
fn Term*? Translator.compile_complete_row(&self, Row[] rows, Fact[] facts)
{
	Row row = rows[0];
	if (!self.reached.contains(row.origin)) self.reached.push(row.origin);
	Term* body;
	switch (row.ending)
	{
		case BLOCK_RESULT:
			self.push_names(row.named, facts);
			defer self.pop_names(row.named.len);
			Term* result = self.computing ? self.computation(row.body)! : self.translate(row.body)!;
			body = self.embedded(self.checked_result(row, result)!);
		case CONDITION_RESULT:
			self.push_names(row.named, facts);
			defer self.pop_names(row.named.len);
			body = self.condition_result(row.conjuncts, row.body, row.otherwise, self.computing)!;
			if (self.computing) body = self.embedded(body);
		case GIVEN_TERM:
			body = self.computing ? self.embedded(row.otherwise) : row.otherwise;
		case REST_OF_BLOCK:
			self.push_names(row.named, facts);
			defer self.pop_names(row.named.len);
			Term* rest = self.computing ? self.block_computation(row.body, row.block_index)! : self.translate_block(row.body, row.block_index)!;
			body = self.embedded(rest);
	}
	if (row.condition == 0) return body;
	uint condition_node = row.condition - 1;
	Term* condition = self.pure_with_names(condition_node, row.named, facts, "a guard")!;
	TypeIndex known = self.known_type_with_names(condition_node, row.named, facts);
	Term* failed = self.compile(rows[1..], facts)!;
	if (!failed) return null;
	return self.branch(self.as_bool(condition, known), body, failed);
}

// The translation of `node` with the names a row gave, which must not
// perform: a guard, a condition or a value in a pattern, which `what` names.
fn Term*? Translator.pure_with_names(&self, uint node, Named[] named, Fact[] facts, String what)
{
	Term*? term = self.translate_with_names(node, named, facts);
	if (catch error = term)
	{
		if (error == PERFORMS) self.fail(node, string::tformat("%s cannot perform an effect", what))!;
		return error~;
	}
	return term;
}

// The body of a row whose method has a result type `of T`: checked when its
// value is not known to be a T, which performs TypeError.typeError otherwise.
fn Term*? Translator.checked_result(&self, Row row, Term* body)
{
	uint result_type = self.result_type_of(row.origin);
	if (!result_type) return body;
	TypeIndex type = self.resolve_annotation(result_type - 1)!;
	uint[] parts = self.tree.children_of(row.body);
	if (parts.len == 1 && self.program.definitions.is_subtype(self.known_type(parts[0]), type)) return body;
	if (!self.computing) self.performs_at(row.origin, { TYPE_ERROR_OPERATION }, MAY_TYPE_ERROR)!;
	self.note(self.owner(), { TYPE_ERROR_OPERATION }, MAY_TYPE_ERROR);
	String value = self.fresh_variable();
	String what = string::tformat("the result of %s", self.name(row.origin));
	return self.then(body, value, self.checked(row.origin, what, value, type));
}

// Compiles `Array(p0, ..., p_{k-1})` when the subject is known to be an Array:
// tests `length(subject) == k`, extracts each element via `at(subject, i)`, and compiles subpatterns.
fn Term*? Translator.compile_array_pattern(&self, Row[] rows, Fact[] facts)
{
	Allocator allocator = self.allocator;
	Row row = rows[0];
	PatternTest test = row.tests[0];
	uint[] elements = self.tree.children_of(test.pattern);
	String[] elem_vars = alloc::new_array(allocator, String, elements.len);
	Row next = row;
	next.tests = alloc::new_array(allocator, PatternTest, elements.len + row.tests.len - 1);
	foreach (index, elem_pattern : elements)
	{
		elem_vars[index] = self.fresh_variable();
		next.tests[index] = { elem_vars[index], elem_pattern };
	}
	next.tests[elements.len..] = row.tests[1..];
	Term* matched = self.compile(self.with_first(rows, { next }), facts)!;
	Term* failed = self.compile(rows[1..], facts)!;
	if (!matched || !failed) return null;
	foreach_r (index, var_name : elem_vars)
	{
		Term* elem_value = at_term(allocator, self.variable(test.subject), number_term(allocator, (long)index));
		matched = application(allocator, abstract_over(allocator, var_name, matched), elem_value);
	}
	Term* len_eq = operation_term(allocator, EQUAL, length_term(allocator, self.variable(test.subject)),
		number_term(allocator, (long)elements.len));
	return self.branch(len_eq, matched, failed);
}

// The subject is known to be of the constructor's type: a match on it with
// an arm per constructor, unless its constructor is known already.
fn Term*? Translator.compile_constructor(&self, Row[] rows, Fact[] facts, Fact* fact, ConstructorInfo constructor)
{
	Row row = rows[0];
	PatternTest test = row.tests[0];
	if (fact && fact.tag >= 0)
	{
		if (fact.tag != constructor.tag) return self.compile(rows[1..], facts);
		uint[] fields = self.pattern_fields(test.pattern);
		Row next = row;
		next.tests = alloc::new_array(self.allocator, PatternTest, fields.len + row.tests.len - 1);
		foreach (index, field : fields) next.tests[index] = { fact.fields[index], field };
		next.tests[fields.len..] = row.tests[1..];
		return self.compile(self.with_first(rows, { next }), facts);
	}
	uint count = self.program.definitions.types[constructor.type].constructor_count;
	Term*[] arms = alloc::new_array(self.allocator, Term*, count);
	for (uint tag = 0; tag < count; tag++)
	{
		ConstructorInfo* each = self.program.constructor_of(constructor.type, (ushort)tag);
		String[] fields = alloc::new_array(self.allocator, String, each.field_count);
		foreach (&field : fields) *field = self.fresh_variable();
		Term* arm = self.compile(rows, self.with_fact(facts, { test.subject, constructor.type, (int)tag, fields }))!;
		if (!arm) return null;
		foreach_r (field : fields) arm = abstract_over(self.allocator, field, arm);
		arms[tag] = arm;
	}
	return match_term(self.allocator, self.variable(test.subject), arms);
}

// The subject's type must be tested: `is T`, or `as T` when no remaining row
// can take a subject of another type.
fn Term*? Translator.compile_type_test(&self, Row[] rows, Fact[] facts, String subject, TypeIndex type)
{
	Fact* existing = find_fact(facts, subject);
	TypeIndex refined = type;
	if (existing) (void)self.program.definitions.meet(existing.type, type, &refined);
	Term* matched = self.compile(rows, self.with_fact(facts, { subject, refined, -1, {} }))!;
	if (!matched) return null;
	if (self.every_row_needs_type(rows[1..], facts, subject, type))
	{
		return application(self.allocator, abstract_over(self.allocator, subject, matched),
			self.type_test_call(type, true, self.variable(subject)));
	}
	Term* failed = self.compile(rows[1..], facts)!;
	if (!failed) return null;
	return self.branch(self.type_test_call(type, false, self.variable(subject)), matched, failed);
}

