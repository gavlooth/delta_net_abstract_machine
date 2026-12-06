module mito;
import std::collections::list;

// ---- Expressions

fn ScopeEntry* Translator.lookup(&self, String name)
{
	for (sz at = self.scope.len(); at > 0; at--)
	{
		if (self.scope[at - 1].name == name) return &self.scope[at - 1];
	}
	return null;
}

fn void Translator.push_names(&self, Named[] named, Fact[] facts)
{
	foreach (each : named)
	{
		Fact* fact = find_fact(facts, each.subject);
		self.scope.push({ each.name, each.subject, fact ? fact.type : ANY_TYPE });
	}
}

fn void Translator.pop_names(&self, sz count)
{
	for (sz index = 0; index < count; index++) self.scope.remove_last();
}

fn Term*? Translator.translate_with_names(&self, uint node, Named[] named, Fact[] facts)
{
	self.push_names(named, facts);
	defer self.pop_names(named.len);
	return self.translate(node);
}

fn TypeIndex Translator.known_type_with_names(&self, uint node, Named[] named, Fact[] facts)
{
	self.push_names(named, facts);
	defer self.pop_names(named.len);
	return self.known_type(node);
}

fn bool is_comparison_operator(SourceOperator operator) @private
{
	return precedence_of(operator) == PRECEDENCE_COMPARISON;
}

// The type a node's value is known to have where it is translated, or Any.
// Operations give I64 or Bool, or no value at all.
fn TypeIndex Translator.known_type(&self, uint node)
{
	SyntaxNode* found = self.tree.node(node);
	switch (found.kind)
	{
		case NUMBER:
		case DECIMAL:
		case TEXT_LITERAL:
			return literal_type(found.kind);
		case NEGATION:
			TypeIndex operand = self.known_type(self.tree.child(node, 0));
			if (operand == I64_TYPE || operand == F64_TYPE) return operand;
			return ANY_TYPE;
		case BOOLEAN:
		case NOT:
		case MATCHES_TEST:
			return BOOL_TYPE;
		case BINARY:
			TypeIndex left = self.known_type(self.tree.child(node, 0));
			TypeIndex right = self.known_type(self.tree.child(node, 1));
			switch (found.operator)
			{
				case AND:
				case OR:
				case LESS_OR_EQUAL:
				case GREATER_OR_EQUAL:
					return BOOL_TYPE;
				case GREATER:
					return self.operator_type(LESS, right, left);
				default:
					return self.operator_type(found.operator, left, right);
			}
		case NAME:
			if (self.is_qualified(node)) return ANY_TYPE;
			ScopeEntry* entry = self.lookup(self.name(node));
			return entry ? entry.known_type : ANY_TYPE;
		case CAPITALIZED:
			ConstructorInfo* constructor = self.lookup_constructor(node);
			if (constructor) return constructor.type;
			TypeIndex named_type;
			if ((self.name(node) == "Array" && !self.is_qualified(node)) || self.lookup_type(node, &named_type))
			{
				TypeIndex wrapper = self.program.type_wrapper();
				if (wrapper != 0) return wrapper;
			}
			return ANY_TYPE;
		case RANGE:
			ConstructorInfo* range = self.program.range_constructor_info();
			return range ? range.type : ANY_TYPE;
		case TUPLE:
			ConstructorInfo* tuple = self.program.added_constructor("", found.child_count);
			return tuple ? tuple.type : ANY_TYPE;
		case FUNCTION:
			return FUNCTION_TYPE;
		case CALL:
			uint callee = self.tree.child(node, 0);
			if (self.kind(callee) == CAPITALIZED)
			{
				if (self.name(callee) == "Array" && !self.is_qualified(callee)) return ARRAY_TYPE;
				ConstructorInfo* constructor = self.lookup_constructor(callee);
				return constructor ? constructor.type : ANY_TYPE;
			}
			if (self.kind(callee) == NAME && !self.is_qualified(callee) && self.name(callee) == "length" && !self.lookup("length")) return I64_TYPE;
			if (self.kind(callee) == NAME && !self.is_qualified(callee) && self.name(callee) == "with" && !self.lookup("with")) return ARRAY_TYPE;
			if (self.kind(callee) == NAME && !self.is_qualified(callee) && self.name(callee) == "text" && !self.lookup("text")) return TEXT_TYPE;
			if (self.kind(callee) == NAME && !self.is_qualified(callee) && self.name(callee) == "typeOf" && !self.lookup("typeOf"))
			{
				TypeIndex wrapper = self.program.type_wrapper();
				if (wrapper != 0) return wrapper;
			}
			return ANY_TYPE;
		default:
			return ANY_TYPE;
	}
}

fn Term*? Translator.translate(&self, uint node)
{
	Allocator allocator = self.allocator;
	foreach_r (override : self.overrides)
	{
		if (override.node == node) return override.term;
	}
	uint outer = self.current_node;
	self.current_node = node + 1;
	defer self.current_node = outer;
	SyntaxNode* found = self.tree.node(node);
	switch (found.kind)
	{
		case PERFORM:
			uint operation = self.find_operation(node, (usz)found.child_count - 1)!;
			self.performs_at(node, { operation }, DECLARED_OPERATION)!;
			unreachable("an operation is performed only as a computation");
		case HANDLE:
			return self.translate_handle(node);
		case NUMBER:
		case DECIMAL:
		case TEXT_LITERAL:
			return self.literal_term(node);
		case BOOLEAN:
			return bool_term(allocator, found.number == 1);
		case NAME:
			return self.translate_name(node);
		case CHAIN_INPUT:
			return self.variable(self.chain_input);
		case CAPITALIZED:
			return self.translate_capitalized(node);
		case BINARY:
			return self.translate_binary(node);
		case NOT:
			uint operand = self.tree.child(node, 0);
			Term* value = self.as_bool(self.translate(operand)!, self.known_type(operand));
			return self.branch(value, bool_term(allocator, false), bool_term(allocator, true));
		case NEGATION:
			uint negated = self.tree.child(node, 0);
			return self.negation_term(self.translate(negated)!, self.known_type(negated));
		case CALL:
			uint[] children = self.tree.children_of(node);
			return self.translate_call(node, children[0], children[1..]);
		case DOT_ACCESS:
			uint recv = self.tree.child(node, 0);
			return self.translate_field_access(node, self.translate(recv)!, self.known_type(recv), self.name(node));
		case BLOCK:
			return self.translate_block(node, 0);
		case MATCH:
			return self.translate_match(node, false);
		case PIECEWISE:
			return self.translate_piecewise(node, false);
		case MATCHES_TEST:
			return self.translate_conjunction({ node }, false);
		case FUNCTION:
			return self.translate_function(node);
		case RANGE:
			Term* low = self.translate(self.tree.child(node, 0))!;
			Term* high = self.translate(self.tree.child(node, 1))!;
			return constructor_term(allocator, self.range_constructor(node)!.type, 0, self.terms({ low, high }));
		case TUPLE:
			uint[] parts = self.tree.children_of(node);
			Term*[] fields = alloc::new_array(allocator, Term*, parts.len);
			foreach (index, part : parts) fields[index] = self.translate(part)!;
			return constructor_term(allocator, self.tuple_constructor(node, parts.len)!.type, 0, fields);
		case CHAIN:
			return self.translate_chain(node, false);
		case ELEMENTS:
			self.fail(node, "a list of elements separated by spaces is taken only by Array in the machine")!;
			unreachable();
		default:
			self.fail(node, "this is not an expression")!;
			unreachable();
	}
}

fn Term*? Translator.translate_name(&self, uint node)
{
	Allocator allocator = self.allocator;
	String name = self.name(node);
	bool qualified = self.is_qualified(node);
	if (!qualified)
	{
		ScopeEntry* entry = self.lookup(name);
		if (entry) return self.variable(entry.variable);
		if (name == "length")
		{
			self.record_site(LENGTH_SITE, 0);
			return abstraction(allocator, self.value_result(length_term(allocator, bound_variable(allocator, 0))));
		}
		if (name == "at")
		{
			self.record_site(AT_SITE, 0);
			return abstraction(allocator, abstraction(allocator,
				self.value_result(at_term(allocator, bound_variable(allocator, 1), bound_variable(allocator, 0)))));
		}
		if (name == "with")
		{
			self.record_site(UPDATE_SITE, 0);
			return abstraction(allocator, abstraction(allocator, abstraction(allocator, self.value_result(
				update_term(allocator, bound_variable(allocator, 2), bound_variable(allocator, 1), bound_variable(allocator, 0))))));
		}
	}
	else if (self.is_dot_name(node))
	{
		ScopeEntry* entry = self.lookup(self.tree.qualifier(node));
		return self.translate_field_access(node, self.variable(entry.variable), entry.known_type, name);
	}
	// A generic function as a value: do(a, b): f(a, b) end.
	uint target = self.resolve_target(node)!;
	FunctionInfo* only = null;
	uint arities = 0;
	foreach (&function : self.program.functions)
	{
		if (function.declared_in != target || function.name != name) continue;
		if (qualified && !function.exported)
		{
			self.fail(node, string::tformat("`%s` is not exported by %s", name, self.module_label(target)))!;
		}
		only = function;
		arities++;
	}
	if (arities == 0 && self.sees_prelude(node, target))
	{
		foreach (&function : self.program.functions)
		{
			if (function.declared_in != self.prelude_module || !function.exported || function.name != name) continue;
			only = function;
			arities++;
		}
	}
	if (arities == 0)
	{
		self.reject_reserved_name(node, name)!;
		self.fail(node, string::tformat("unknown name `%s`", name))!;
	}
	if (arities > 1)
	{
		self.fail(node, string::tformat("`%s` has methods with different numbers of parameters; as a value, "
			"write a function value such as `do(x): %s(x) end`", name, name))!;
	}
	if (only.arity == 0)
	{
		self.fail(node, string::tformat("`%s` takes no arguments: write `%s()`", name, name))!;
	}
	Term*[] arguments = alloc::new_array(allocator, Term*, only.arity);
	foreach (uint index, &argument : arguments) *argument = bound_variable(allocator, only.arity - 1 - index);
	self.record_site(CALL_SITE, only.function);
	Term* term = self.generic_call(only.function, arguments);
	uint[] performed = self.memory.known_operations(only.function);
	self.note(FUNCTION_VALUES_OWNER, performed, PERFORMING_CALL);
	if (performed.len == 0) term = self.value_result(term);
	// A function of the strict form where function values give computations.
	if (performed.len > 0 && self.is_strict(only.function) && !self.is_strict(FUNCTION_VALUES_OWNER)) term = self.lifted(term);
	for (uint index = 0; index < only.arity; index++) term = abstraction(allocator, term);
	return term;
}

// The result `term` of a function value that performs nothing: Done(term)
// when function values give computations, the term itself otherwise.
fn Term* Translator.value_result(&self, Term* term)
{
	if (!self.memory.performs(FUNCTION_VALUES_OWNER) || self.is_strict(FUNCTION_VALUES_OWNER)) return term;
	return self.done(term);
}

// Names that stand for constructs the machine does not have.
fn void? Translator.reject_reserved_name(&self, uint node, String name)
{
	switch (name)
	{
		case "spread":
		case "gather":
			self.fail(node, string::tformat("`%s` comes with the prelude, which this program is translated without", name))!;
		case "resume":
		case "resumeWithState":
			self.fail(node, string::tformat("`%s` is used in an operation's arm of a handler", name))!;
		case "typeOf":
			self.fail(node, "`typeOf` takes 1 argument: write `typeOf(value)`")!;
		default:
			return;
	}
}

fn Term*? Translator.translate_capitalized(&self, uint node)
{
	String name = self.name(node);
	ConstructorInfo* constructor = self.find_constructor(node)!;
	if (constructor)
	{
		if (constructor.field_count > 0)
		{
			self.fail(node, string::tformat("`%s` has %d fields: write `%s(...)` with them", name, constructor.field_count, name))!;
		}
		return constructor_term(self.allocator, constructor.type, constructor.tag, {});
	}
	TypeIndex type;
	bool found_type = false;
	if (name == "Array" && !self.is_qualified(node))
	{
		type = ARRAY_TYPE;
		found_type = true;
	}
	else if (self.find_type(node, &type)!)
	{
		found_type = true;
	}
	if (found_type)
	{
		TypeIndex wrapper = self.program.type_wrapper();
		if (wrapper == 0)
		{
			self.fail(node, string::tformat("types as values (`%s`) require the prelude's `Type`", name))!;
		}
		TypeIndex inst = self.program.definitions.add_instance(wrapper, { type });
		return constructor_term(self.allocator, inst, 0, self.terms({ number_term(self.allocator, (long)type) }));
	}
	self.fail(node, string::tformat("unknown constructor `%s`", name))!;
	unreachable();
}

// The operation a `+ - * / mod = <` of the source computes on two numbers.
fn Operation machine_operation(SourceOperator operator) @private
{
	switch (operator)
	{
		case ADD: return ADD;
		case SUBTRACT: return SUBTRACT;
		case MULTIPLY: return MULTIPLY;
		case DIVIDE: return DIVIDE;
		case REMAINDER: return REMAINDER;
		case EQUAL: return EQUAL;
		case LESS: return LESS;
		default: unreachable("only + - * / mod = < are operations");
	}
}

// The operator whose sign is `name`, of those that can get methods, or NONE.
fn SourceOperator operator_named(String name) @private
{
	foreach (operator : (SourceOperator[]){ ADD, SUBTRACT, MULTIPLY, DIVIDE, REMAINDER, EQUAL, LESS })
	{
		if (SOURCE_OPERATOR_SIGNS[operator.ordinal] == name) return operator;
	}
	return NONE;
}

// The generic function of `operator` with `arity` operands, when the program gives it methods; null otherwise.
fn FunctionInfo* Translator.operator_function(&self, SourceOperator operator, uint arity)
{
	return self.program.function_in(EVERY_MODULE, SOURCE_OPERATOR_SIGNS[operator.ordinal], arity);
}

// Whether `left operator right` calls the operator's generic function: it has
// methods, and the operands are not both known to be numbers of one type.
fn bool Translator.goes_through_method(&self, SourceOperator operator, TypeIndex left, TypeIndex right)
{
	if (!self.operator_function(operator, 2)) return false;
	if (left != right) return true;
	foreach (type : built_in_operand_types(operator, 2))
	{
		if (type == left) return false;
	}
	return true;
}

// `left operator right` for + - * / mod = <: an operation node, or a call when
// the program gives the operator methods and the operands may not be numbers.
fn Term* Translator.operator_term(&self, SourceOperator operator, Term* left, TypeIndex left_type, Term* right, TypeIndex right_type)
{
	if (operator == EQUAL && !self.operator_function(operator, 2)
		&& (self.program.is_type_wrapper(left_type) || self.program.is_type_wrapper(right_type)))
	{
		Allocator allocator = self.allocator;
		Term* unwrap = abstraction(allocator, bound_variable(allocator, 0));
		Term* left_id = match_term(allocator, left, self.terms({ unwrap }));
		Term* right_id = match_term(allocator, right, self.terms({ unwrap }));
		return operation_term(allocator, EQUAL, left_id, right_id);
	}
	if (self.goes_through_method(operator, left_type, right_type))
	{
		uint function = self.operator_function(operator, 2).function;
		self.record_site(CALL_SITE, function, 2, left, right);
		return self.generic_call(function, self.terms({ left, right }));
	}
	self.record_site(OPERATION_SITE, machine_operation(operator).ordinal, 2, left, right);
	return operation_term(self.allocator, machine_operation(operator), left, right);
}

fn TypeIndex Translator.operator_type(&self, SourceOperator operator, TypeIndex left_type, TypeIndex right_type)
{
	if (self.goes_through_method(operator, left_type, right_type)) return ANY_TYPE;
	if (operator == EQUAL || operator == LESS) return BOOL_TYPE;
	return number_result(machine_operation(operator), left_type, right_type);
}

// `-operand`: an operation when the operand is known to be an I64 or an F64;
// otherwise a call of the program's methods of minus before one operand, or
// of `negate`, which has a method for each kind of number.
fn Term* Translator.negation_term(&self, Term* operand, TypeIndex type)
{
	if (type == I64_TYPE || type == F64_TYPE)
	{
		Term* negation = negation_of(self.allocator, operand, type);
		self.record_site(OPERATION_SITE, negation.operation.ordinal, 2, negation.left, negation.right);
		return negation;
	}
	FunctionInfo* function = self.operator_function(SUBTRACT, 1);
	if (function)
	{
		self.record_site(CALL_SITE, function.function, 1, operand);
		return self.generic_call(function.function, self.terms({ operand }));
	}
	Program* program = self.program;
	if (!program.has_negate)
	{
		program.negate_function = program.definitions.add_function("negate", 1);
		program.has_negate = true;
		foreach (number : built_in_operand_types(SUBTRACT, 1))
		{
			self.add_method(program.negate_function, { number }, abstraction(self.allocator,
				negation_of(self.allocator, bound_variable(self.allocator, 0), number)));
		}
	}
	self.record_site(CALL_SITE, program.negate_function, 1, operand);
	return call_term(self.allocator, program.negate_function, self.terms({ operand }));
}

// The Bool `left operator right` for = < > <= >=; `>`, `<=` and `>=` come from `<`.
fn Term* Translator.comparison_term(&self, SourceOperator operator, Term* left, TypeIndex left_type, Term* right, TypeIndex right_type)
{
	Allocator allocator = self.allocator;
	switch (operator)
	{
		case EQUAL:
		case LESS:
			return self.as_bool(self.operator_term(operator, left, left_type, right, right_type),
				self.operator_type(operator, left_type, right_type));
		case GREATER:
			return self.comparison_term(LESS, right, right_type, left, left_type);
		case LESS_OR_EQUAL:
			return self.branch(self.comparison_term(LESS, right, right_type, left, left_type), bool_term(allocator, false),
				bool_term(allocator, true));
		case GREATER_OR_EQUAL:
			return self.branch(self.comparison_term(LESS, left, left_type, right, right_type), bool_term(allocator, false),
				bool_term(allocator, true));
		default:
			unreachable("not a comparison");
	}
}

fn Term*? Translator.translate_binary(&self, uint node)
{
	Allocator allocator = self.allocator;
	SyntaxNode* found = self.tree.node(node);
	if (found.operator == AND)
	{
		List{uint} conjuncts;
		conjuncts.init(allocator);
		self.collect_conjuncts(node, &conjuncts);
		return self.translate_conjunction(conjuncts.array_view(), false);
	}
	uint left_node = self.tree.child(node, 0);
	uint right_node = self.tree.child(node, 1);
	Term* left = self.translate(left_node)!;
	Term* right = self.translate(right_node)!;
	TypeIndex left_type = self.known_type(left_node);
	TypeIndex right_type = self.known_type(right_node);
	switch (found.operator)
	{
		case ADD:
		case SUBTRACT:
		case MULTIPLY:
		case DIVIDE:
		case REMAINDER:
		case EQUAL:
		case LESS:
			return self.operator_term(found.operator, left, left_type, right, right_type);
		case GREATER:
			return self.operator_term(LESS, right, right_type, left, left_type);
		case LESS_OR_EQUAL:
		case GREATER_OR_EQUAL:
			return self.comparison_term(found.operator, left, left_type, right, right_type);
		case AND:
			unreachable("`and` is translated as a list of conjuncts");
		case OR:
			return self.branch(self.as_bool(left, self.known_type(left_node)), bool_term(allocator, true),
				self.as_bool(right, self.known_type(right_node)));
		case NONE:
			unreachable("a binary node has an operator");
	}
}

// Whether `callee` names the prelude's type Map, which no constructor of the program's is named like.
fn bool? Translator.names_the_prelude_map(&self, uint callee)
{
	TypeIndex type;
	if (!self.has_prelude || self.lookup_constructor(callee) || !self.find_named_type(callee, &type)!) return false;
	return self.program.type_owners[type].declared_in == self.prelude_module;
}

// `Map()`, the empty map, and `Map(k1 v1, k2 v2, ...)`: the empty map given to
// the prelude's insert once per part, a key and its value separated by a
// space, from the first part to the last, so a later equal key wins.
fn Term*? Translator.translate_map(&self, uint node, uint[] parts)
{
	ConstructorInfo* leaf = null;
	foreach (&constructor : self.program.constructors)
	{
		if (constructor.declared_in == self.prelude_module && constructor.name == "Leaf") leaf = constructor;
	}
	uint insert = uint::max;
	foreach (function : self.program.functions)
	{
		if (function.declared_in == self.prelude_module && function.name == "insert" && function.arity == 3) insert = function.function;
	}
	assert(leaf && insert != uint::max, "The prelude has Leaf and insert");
	bool insert_performs = parts.len > 0 && self.memory.performs(insert);
	if (insert_performs) self.performs_at(node, self.memory.known_operations(insert), PERFORMING_CALL)!;
	bool insert_computes = insert_performs && !self.is_strict(insert);
	Term* map = constructor_term(self.allocator, leaf.type, leaf.tag, {});
	if (insert_computes) map = self.done(map);
	foreach (part : parts)
	{
		if (self.kind(part) != ELEMENTS || self.tree.node(part).child_count != 2)
		{
			self.fail(part, "each part of Map(...) is a key and its value separated by a space, as in Map(\"ann\" 31, \"bob\" 27)")!;
		}
		Term* key = self.translate(self.tree.child(part, 0))!;
		Term* value = self.translate(self.tree.child(part, 1))!;
		if (insert_computes)
		{
			String hole = self.fresh_variable();
			Term* step = self.generic_call(insert, self.terms({ self.variable(hole), key, value }));
			map = self.then(map, hole, step);
		}
		else
		{
			self.record_site(CALL_SITE, insert, 3, map, key);
			map = self.generic_call(insert, self.terms({ map, key, value }));
		}
	}
	if (insert_computes) self.result_computes = true;
	return map;
}

// `callee(parts)`, including the receiver before the parts in a dot call.
fn Term*? Translator.translate_call(&self, uint node, uint callee, uint[] parts)
{
	Allocator allocator = self.allocator;
	Term* receiver = null;
	if (self.kind(callee) == DOT_ACCESS)
	{
		receiver = self.translate(self.tree.child(callee, 0))!;
	}
	else if (self.is_dot_name(callee))
	{
		ScopeEntry* entry = self.lookup(self.tree.qualifier(callee));
		receiver = self.variable(entry.variable);
	}
	bool dot_call = receiver != null;
	String name = self.kind(callee) == NAME || self.kind(callee) == CAPITALIZED || dot_call ? self.name(callee) : "";
	if (self.kind(callee) == CAPITALIZED && !self.is_qualified(callee) && name == "Array") return self.translate_array(node, parts);
	if (self.kind(callee) == CAPITALIZED && name == "Map" && self.names_the_prelude_map(callee)!)
	{
		return self.translate_map(node, parts);
	}
	uint named = 0;
	foreach (part : parts)
	{
		if (self.kind(part) == ELEMENTS)
		{
			self.fail(part, "a list of elements separated by spaces is taken only by Array in the machine")!;
		}
		if (self.kind(part) == NAMED_ARGUMENT)
		{
			named++;
		}
		else if (named > 0)
		{
			self.fail(part, "an argument without a name comes after a named one")!;
		}
	}
	if (named > 0 && self.kind(callee) != CAPITALIZED)
	{
		self.fail(parts[parts.len - named], "named arguments are taken only by constructors")!;
	}
	sz first_part = dot_call ? 1 : 0;
	Term*[] arguments = alloc::new_array(allocator, Term*, first_part + parts.len);
	if (dot_call) arguments[0] = receiver;
	foreach (index, part : parts)
	{
		uint value = self.kind(part) == NAMED_ARGUMENT ? self.tree.child(part, 0) : part;
		arguments[first_part + index] = self.translate(value)!;
	}
	SyntaxKind callee_kind = dot_call ? SyntaxKind.NAME : self.kind(callee);
	bool callee_qualified = !dot_call && self.is_qualified(callee);
	switch (callee_kind)
	{
		case NAME:
			if (!callee_qualified && self.lookup(name))
			{
				if (dot_call)
				{
					ScopeEntry* fn_entry = self.lookup(name);
					Term* fn_term = self.variable(fn_entry.variable);
					if (self.memory.performs(FUNCTION_VALUES_OWNER)) self.performs_at(node, self.memory.known_operations(FUNCTION_VALUES_OWNER), FUNCTION_VALUE_CALL)!;
					self.record_site(APPLY_SITE, 0, (uint)arguments.len, fn_term);
					foreach (argument : arguments) fn_term = application(allocator, fn_term, argument);
					if (self.memory.performs(FUNCTION_VALUES_OWNER) && self.is_strict(FUNCTION_VALUES_OWNER) && !self.strict_now())
					{
						fn_term = self.lifted(fn_term);
					}
					return fn_term;
				}
				break;
			}
			if (!callee_qualified && self.handlers.len() > 0 && (name == "resume" || name == "resumeWithState"))
			{
				return self.translate_resume(node, name, arguments);
			}
			if (!callee_qualified && (name == "length" || name == "at" || name == "with"))
			{
				uint wanted = name == "length" ? 1 : name == "at" ? 2 : 3;
				if (arguments.len != wanted)
				{
					self.fail(node, string::tformat("`%s` takes %d argument%s", name, wanted, wanted == 1 ? "" : "s"))!;
				}
				RunSiteKind site = name == "length" ? LENGTH_SITE : name == "at" ? AT_SITE : UPDATE_SITE;
				self.record_site(site, 0, wanted, arguments[0], wanted >= 2 ? arguments[1] : null);
				if (name == "length") return length_term(allocator, arguments[0]);
				if (name == "at") return at_term(allocator, arguments[0], arguments[1]);
				return update_term(allocator, arguments[0], arguments[1], arguments[2]);
			}
			// `text(a, b, ...)`: the join of the texts and numbers, one rule once every part is one.
			if (!callee_qualified && name == "text")
			{
				if (arguments.len == 0) return text_term(allocator, "");
				if (arguments.len > ushort::max) self.fail(node, "`text` takes at most 65535 parts")!;
				self.record_site(JOIN_SITE, 0, (uint)arguments.len, arguments[0], arguments.len > 1 ? arguments[1] : null);
				return text_join_term(allocator, arguments);
			}
			// `typeOf(value)`: returns the runtime `Type of T` value for `value`.
			if (!callee_qualified && name == "typeOf")
			{
				if (arguments.len != 1) self.fail(node, "`typeOf` takes 1 argument")!;
				uint fn_id = self.type_of_function(node)!;
				self.record_site(CALL_SITE, fn_id, 1, arguments[0]);
				return self.generic_call(fn_id, arguments);
			}
			FunctionInfo* function = dot_call
				? self.find_unqualified_function(callee, name, (uint)arguments.len)
				: self.find_function(callee, (uint)arguments.len)!;
			if (!function)
			{
				FunctionInfo* variadic = self.find_variadic_function(callee, name, (uint)arguments.len, dot_call)!;
				if (variadic)
				{
					uint fixed = variadic.arity - 1;
					Term*[] trailing = arguments[fixed..];
					Term* rest_array = array_term(allocator, ANY_TYPE, trailing.len == 0, trailing.len == 0, self.terms(trailing));
					Term*[] packed = alloc::new_array(allocator, Term*, variadic.arity);
					packed[:fixed] = arguments[:fixed];
					packed[fixed] = rest_array;
					arguments = packed;
					function = variadic;
				}
			}
			if (function)
			{
				if (arguments.len > ushort::max) self.fail(node, "a call takes at most 65535 arguments")!;
				if (arguments.len == 0) arguments = self.terms({ number_term(allocator, 0) });
				if (self.memory.performs(function.function)) self.performs_at(node, self.memory.known_operations(function.function), PERFORMING_CALL)!;
				self.record_site(CALL_SITE, function.function, (uint)arguments.len, arguments[0],
					arguments.len > 1 ? arguments[1] : null);
				Term* call = self.generic_call(function.function, arguments);
				// A function of the strict form called where code gives computations.
				if (self.memory.performs(function.function) && self.is_strict(function.function) && !self.strict_now())
				{
					call = self.lifted(call);
				}
				return call;
			}
			self.reject_reserved_name(callee, name)!;
			DString arities;
			arities.init(allocator);
			uint target = dot_call ? self.module_of(callee) : self.resolve_target(callee)!;
			bool qualified = callee_qualified;
			foreach (each : self.program.functions)
			{
				if (each.declared_in != target || each.name != name) continue;
				if (qualified && !each.exported) continue;
				arities.appendf("%s%d", arities.len() ? ", " : "", each.arity);
			}
			if (arities.len() == 0 && (dot_call ? (self.has_prelude && target != self.prelude_module) : self.sees_prelude(callee, target)))
			{
				foreach (each : self.program.functions)
				{
					if (each.declared_in != self.prelude_module || !each.exported || each.name != name) continue;
					arities.appendf("%s%d", arities.len() ? ", " : "", each.arity);
				}
			}
			if (arities.len() == 0) self.fail(callee, string::tformat("unknown function `%s`", name))!;
			self.fail(node, string::tformat("`%s` has no method with %d arguments; its methods take %s", name,
				arguments.len, arities.str_view()))!;
		case CAPITALIZED:
			ConstructorInfo* constructor = self.find_constructor(callee)!;
			if (constructor)
			{
				if (named > 0) arguments = self.arguments_by_field(node, constructor, arguments, parts[parts.len - named..])!;
				if (constructor.field_count != arguments.len)
				{
					self.fail(node, string::tformat("`%s` has %d fields, and this call gives %d", name,
						constructor.field_count, arguments.len))!;
				}
				return self.constructed(node, constructor, arguments);
			}
			TypeIndex type;
			if (self.find_type(callee, &type)! || (!self.is_qualified(callee) && name == "Array"))
			{
				self.fail(callee, string::tformat("`%s` is a type without a constructor of that name", name))!;
			}
			self.fail(callee, string::tformat("unknown constructor `%s`", name))!;
		case NUMBER:
		case DECIMAL:
		case TEXT_LITERAL:
		case BOOLEAN:
			self.fail(callee, "a number, a text or a Bool cannot be applied like a function")!;
		default:
			break;
	}
	// A function value: one application per argument; one without parameters takes 0.
	if (self.memory.performs(FUNCTION_VALUES_OWNER)) self.performs_at(node, self.memory.known_operations(FUNCTION_VALUES_OWNER), FUNCTION_VALUE_CALL)!;
	Term* term = self.translate(callee)!;
	if (arguments.len == 0)
	{
		Term* zero = number_term(allocator, 0);
		self.record_site(APPLY_SITE, 0, 1, null, zero);
		term = application(allocator, term, zero);
	}
	else
	{
		self.record_site(APPLY_SITE, 0, (uint)arguments.len, null, arguments[^1]);
		foreach (argument : arguments) term = application(allocator, term, argument);
	}
	// Function values of the strict form applied where code gives computations.
	if (self.memory.performs(FUNCTION_VALUES_OWNER) && self.is_strict(FUNCTION_VALUES_OWNER) && !self.strict_now())
	{
		term = self.lifted(term);
	}
	return term;
}

// `constructor(arguments)`. A field with a type whose argument is not known to
// have it is checked, and the value is made only when every check passes; one
// that fails performs TypeError.typeError, and a resumed value takes the
// argument's place.
fn Term*? Translator.constructed(&self, uint node, ConstructorInfo* constructor, Term*[] arguments)
{
	Allocator allocator = self.allocator;
	List{sz} checked_fields;
	checked_fields.init(allocator);
	defer checked_fields.free();
	TypeIndex[] field_types = alloc::new_array(allocator, TypeIndex, arguments.len);
	foreach (index, field_type : constructor.field_types)
	{
		if (!field_type) continue;
		field_types[index] = self.resolve_type(field_type - 1)!;
		if (!self.program.definitions.is_subtype(self.term_type(arguments[index]), field_types[index])) checked_fields.push(index);
	}
	if (checked_fields.len() == 0) return self.construction(constructor, arguments);
	String[] names = constructor.fields;
	String constructor_name = constructor.name;
	self.performs_at(node, { TYPE_ERROR_OPERATION }, MAY_TYPE_ERROR)!;
	Term*[] fields = alloc::new_array(allocator, Term*, arguments.len);
	fields[..] = arguments[..];
	String[] values = alloc::new_array(allocator, String, arguments.len);
	String[] holes = alloc::new_array(allocator, String, arguments.len);
	foreach (index : checked_fields)
	{
		values[index] = self.fresh_variable();
		holes[index] = self.fresh_variable();
		fields[index] = self.variable(holes[index]);
	}
	Term* result = self.done(self.construction(constructor, fields));
	foreach_r (index : checked_fields)
	{
		String what = string::tformat("the field %s of %s", names[index], constructor_name);
		result = self.then(self.checked(node, what, values[index], field_types[index]), holes[index], result);
	}
	foreach_r (index : checked_fields) result = application(allocator, abstract_over(allocator, values[index], result), arguments[index]);
	return result;
}

// A value of `constructor` with `fields`; making it reduces none of them. A
// constructor of a type that takes parameters makes a value of the instance
// for the types of its parameter fields when the translation knows them well
// enough: `Some(5)` is an `Option of I64` when the program names that
// instance, an `Option of Number` when it names only that one, and an Option
// when it names neither or the constructor has no parameter field (`None`).
// A parameter that no field of the constructor has is Any in the instance:
// `Ok(5)` of `enum Result of (T, E)` is a `Result of (I64, Any)` at most.
// Otherwise, as for `Some(f(x))`, the value is made without its instance, as
// a value of the type itself, and `instance of P` finds the instance where a
// method or a type test asks for it (`generic_call`).
fn Term* Translator.construction(&self, ConstructorInfo* constructor, Term*[] fields)
{
	Definitions* definitions = &self.program.definitions;
	TypeIndex type = constructor.type;
	if (constructor.parameter_fields.len == 0 || definitions.types[type].parameter_count == 0)
	{
		return constructor_term(self.allocator, type, constructor.tag, fields);
	}
	TypeIndex[] known = self.known_arguments(constructor, fields);
	if (!self.has_instance_below(constructor, known)) type = definitions.nearest_instance(type, known);
	return constructor_term(self.allocator, type, constructor.tag, fields);
}

// For each parameter of the type of `constructor`, the common type of what
// the translation knows of its parameter fields in `fields`; Any when it
// knows nothing or the constructor has no field of that parameter.
fn TypeIndex[] Translator.known_arguments(&self, ConstructorInfo* constructor, Term*[] fields)
{
	TypeIndex[] known = alloc::new_array(self.allocator, TypeIndex, self.program.definitions.types[constructor.type].parameter_count);
	bool[] seen = alloc::new_array(self.allocator, bool, known.len);
	foreach (index, field : constructor.parameter_fields)
	{
		uint position = constructor.parameter_positions[index];
		TypeIndex type = self.term_type(fields[field]);
		known[position] = seen[position] ? common_type(&self.program.definitions, known[position], type) : type;
		seen[position] = true;
	}
	return known;
}

// Whether a value of `constructor` can be of `instance`: the instance has Any
// for every parameter that no field of the constructor has.
fn bool Translator.can_be_of(&self, ConstructorInfo* constructor, TypeIndex instance)
{
	foreach (position, argument : self.program.definitions.arguments_of(instance))
	{
		bool has_field = false;
		foreach (each : constructor.parameter_positions) has_field = has_field || each == position;
		if (!has_field && argument != ANY_TYPE) return false;
	}
	return true;
}

// Whether the type of `constructor` has an instance that a value of it can be
// of whose arguments are subtypes of `known`, one at least a proper one: then
// a value whose fields are known only to be of the types `known` may be of
// that instance.
fn bool Translator.has_instance_below(&self, ConstructorInfo* constructor, TypeIndex[] known)
{
	Definitions* definitions = &self.program.definitions;
	for (TypeIndex each = definitions.types[constructor.type].first_instance; each != 0; each = definitions.types[each].next_instance)
	{
		if (!self.can_be_of(constructor, each)) continue;
		TypeIndex[] arguments = definitions.arguments_of(each);
		bool same = true;
		foreach (index, argument : arguments) same = same && argument == known[index];
		if (!same && definitions.are_subtypes(arguments, known)) return true;
	}
	return false;
}

// Whether the term alone shows that `instance of generic` would give its
// value unchanged: its type is not `generic` or an ancestor of it (an
// instance of `generic` included), or it is a constructor of `generic` that
// `construction` made of the type its fields settle.
fn bool Translator.instance_is_known(&self, TypeIndex generic, Term* term)
{
	TypeIndex type = self.term_type(term);
	if (!self.program.definitions.is_subtype(generic, type)) return true;
	if (term.kind != CONSTRUCTOR || type != generic) return false;
	ConstructorInfo* constructor = self.program.constructor_of(type, term.tag);
	return constructor.parameter_fields.len == 0 || !self.has_instance_below(constructor, self.known_arguments(constructor, term.fields));
}

// A call of the generic function `function` with `arguments`, which it may
// change: an argument at a position where a method of the function has an
// instance of a type P (`instance_positions`) goes to `instance of P` first,
// so that the call selects its method by the instance of a value made
// without it. A call of a function without such a method takes its
// arguments as they are, and reduces no field of them.
fn Term* Translator.generic_call(&self, uint function, Term*[] arguments)
{
	foreach (each : self.instance_positions)
	{
		if (each.function != function || each.position >= arguments.len) continue;
		arguments[each.position] = self.with_instance_found(each.generic, arguments[each.position]);
	}
	return call_term(self.allocator, function, arguments);
}

// `instance of generic` of `argument`, or `argument` itself when the term
// shows its instance already.
fn Term* Translator.with_instance_found(&self, TypeIndex generic, Term* argument)
{
	if (generic == ARRAY_TYPE || self.instance_is_known(generic, argument)) return argument;
	return call_term(self.allocator, self.instance_finder(generic), self.terms({ argument }));
}

// The function `instance of P` of a type P that takes a parameter, made on
// first use. A value of P made without its instance goes to its method for P,
// which takes it apart and makes it again, through `instance of C(...)` of its
// constructor C, with the instance its parameter fields' types select: those
// fields are reduced there, so only where a method or a type test asks for an
// instance. A constructor without a parameter field makes a value of P again.
// Its methods for the instances of P and for Any give their argument as it is.
fn uint Translator.instance_finder(&self, TypeIndex type)
{
	foreach (finder : self.program.instance_finders)
	{
		if (finder.type == type) return finder.function;
	}
	Allocator allocator = self.allocator;
	Definitions* definitions = &self.program.definitions;
	uint function = definitions.add_function(string::tformat("instance of %s", self.program.type_name(type)), 1);
	// Known before its methods are made, as an instance of P may have an instance of P as argument.
	self.program.instance_finders.push({ type, function });
	Term* unchanged = abstraction(allocator, bound_variable(allocator, 0));
	self.add_method(function, { ANY_TYPE }, unchanged);
	for (sz each = (sz)type + 1; each < definitions.types.len(); each++)
	{
		if (definitions.types[each].generic != type || definitions.types[each].parent != type) continue;
		self.add_method(function, { (TypeIndex)each }, unchanged);
	}
	ushort count = definitions.types[type].constructor_count;
	Term*[] arms = alloc::new_array(allocator, Term*, count);
	for (ushort tag = 0; tag < count; tag++)
	{
		ConstructorInfo* constructor = self.program.constructor_of(type, tag);
		uint arity = constructor.field_count;
		Term*[] fields = alloc::new_array(allocator, Term*, arity);
		// The field at `index` is bound by the abstraction `arity - 1 - index` levels out.
		foreach (index, &field : fields) *field = bound_variable(allocator, arity - 1 - (uint)index);
		Term* arm = constructor.parameter_fields.len == 0
			? constructor_term(allocator, type, tag, fields)
			: self.constructor_instance_call(constructor, fields);
		for (uint binder = 0; binder < arity; binder++) arm = abstraction(allocator, arm);
		arms[tag] = arm;
	}
	self.add_method(function, { type }, abstraction(allocator, match_term(allocator, bound_variable(allocator, 0), arms)));
	return function;
}

// The fields of `constructor` in the order `instance of C(...)` takes them:
// the parameter fields, which select its method, then the others.
fn uint[] parameter_fields_first(ConstructorInfo* constructor, Allocator allocator) @private
{
	uint[] order = alloc::new_array(allocator, uint, constructor.field_count);
	usz position = 0;
	foreach (field : constructor.parameter_fields) order[position++] = field;
	for (uint field = 0; field < constructor.field_count; field++)
	{
		bool selects = false;
		foreach (each : constructor.parameter_fields) selects = selects || each == field;
		if (!selects) order[position++] = field;
	}
	return order;
}

// The call of `instance of C(...)` of `constructor` with its `fields`. When
// an instance its value can be of has an instance of a type Q as argument, as
// `Option of Option of I64` has, the parameter fields of that parameter go to
// `instance of Q` first, as an argument of any method of an instance does.
fn Term* Translator.constructor_instance_call(&self, ConstructorInfo* constructor, Term*[] fields)
{
	Allocator allocator = self.allocator;
	Definitions* definitions = &self.program.definitions;
	uint function = self.constructor_instance(constructor);
	Term*[] arguments = alloc::new_array(allocator, Term*, fields.len);
	foreach (position, field : parameter_fields_first(constructor, allocator)) arguments[position] = fields[field];
	// Each parameter field is the argument at its place in parameter_fields, the first ones.
	foreach (index, parameter : constructor.parameter_positions)
	{
		List{TypeIndex} inner;
		inner.init(allocator);
		defer inner.free();
		for (TypeIndex each = definitions.types[constructor.type].first_instance; each != 0; each = definitions.types[each].next_instance)
		{
			if (!self.can_be_of(constructor, each)) continue;
			TypeIndex argument = definitions.arguments_of(each)[parameter];
			if (definitions.is_instance(argument) && !inner.contains(definitions.types[argument].generic))
			{
				inner.push(definitions.types[argument].generic);
			}
		}
		foreach (generic : inner) arguments[index] = self.with_instance_found(generic, arguments[index]);
	}
	return call_term(allocator, function, arguments);
}

// The function `instance of C(...)` of a constructor C with a parameter
// field, made with `instance of P` of its type. It takes C's fields in
// `parameter_fields_first` order and selects its method by the types of the
// parameter fields: one method for each instance a value of C can be of, with
// the instance's argument for each parameter field's parameter, that makes a
// value of that instance, and one with Any for them that makes a value of the
// type itself. The instances are closed under meets, so of those that take
// given fields one is the most specific: the nearest.
fn uint Translator.constructor_instance(&self, ConstructorInfo* constructor)
{
	Allocator allocator = self.allocator;
	Definitions* definitions = &self.program.definitions;
	uint arity = constructor.field_count;
	uint function = definitions.add_function(string::tformat("instance of %s(...)", constructor.name), arity,
		(uint)constructor.parameter_fields.len);
	uint[] order = parameter_fields_first(constructor, allocator);
	TypeIndex[] parameters = alloc::new_array(allocator, TypeIndex, arity);
	// One turn for the type itself, then one per instance of it.
	for (sz type = constructor.type; type < definitions.types.len(); type++)
	{
		if (definitions.types[type].generic != constructor.type || !self.can_be_of(constructor, (TypeIndex)type)) continue;
		parameters[..] = ANY_TYPE;
		if (type != constructor.type)
		{
			TypeIndex[] arguments = definitions.arguments_of((TypeIndex)type);
			foreach (index, position : constructor.parameter_positions) parameters[index] = arguments[position];
		}
		Term*[] fields = alloc::new_array(allocator, Term*, arity);
		// The argument at `position` is bound by the abstraction `arity - 1 - position` levels out.
		foreach (position, field : order) fields[field] = bound_variable(allocator, arity - 1 - (uint)position);
		Term* body = constructor_term(allocator, (TypeIndex)type, constructor.tag, fields);
		for (uint binder = 0; binder < arity; binder++) body = abstraction(allocator, body);
		self.add_method(function, parameters, body);
	}
	return function;
}

// The type a term's value is known to have from the term alone, or Any.
fn TypeIndex Translator.term_type(&self, Term* term)
{
	switch (term.kind)
	{
		case NUMBER: return I64_TYPE;
		case F64: return F64_TYPE;
		case TEXT:
		case TEXT_JOIN:
			return TEXT_TYPE;
		case CONSTRUCTOR: return term.type;
		case ABSTRACTION: return FUNCTION_TYPE;
		case ARRAY: return ARRAY_TYPE;
		case LENGTH: return I64_TYPE;
		case UPDATE: return ARRAY_TYPE;
		case OPERATION:
			if (term.operation == EQUAL || term.operation == LESS) return BOOL_TYPE;
			return number_result(term.operation, self.term_type(term.left), self.term_type(term.right));
		default: return ANY_TYPE;
	}
}

// The fields of `constructor` in order, from `arguments`, whose last ones are
// the values of the NAMED_ARGUMENT nodes `named`, and whose others are given
// by position.
fn Term*[]? Translator.arguments_by_field(&self, uint node, ConstructorInfo* constructor, Term*[] arguments, uint[] named)
{
	sz by_position = arguments.len - named.len;
	if (by_position > constructor.field_count)
	{
		self.fail(node, string::tformat("`%s` has %d fields, and this call gives %d by position", constructor.name,
			constructor.field_count, by_position))!;
	}
	Term*[] fields = alloc::new_array(self.allocator, Term*, constructor.field_count);
	fields[:by_position] = arguments[:by_position];
	foreach (index, argument : named)
	{
		String field_name = self.name(argument);
		sz field = -1;
		foreach (position, each : constructor.fields)
		{
			if (each == field_name) field = position;
		}
		if (field < 0) self.fail(argument, string::tformat("`%s` has no field `%s`", constructor.name, field_name))!;
		if (fields[field]) self.fail(argument, string::tformat("the field `%s` is given twice", field_name))!;
		fields[field] = arguments[by_position + index];
	}
	foreach (position, field : fields)
	{
		if (!field)
		{
			self.fail(node, string::tformat("`%s` needs its field `%s`", constructor.name, constructor.fields[position]))!;
		}
	}
	return fields;
}

// `Array(Type, elements)`, `Array(Type)` or `Array(elements)`.
fn Term*? Translator.translate_array(&self, uint node, uint[] parts)
{
	if (parts.len == 0) self.fail(node, "`Array()` as a value needs the element type, as in `Array(I64)`")!;
	TypeIndex element_type = ANY_TYPE;
	bool type_given = false;
	if (self.kind(parts[0]) == CAPITALIZED && self.find_type(parts[0], &element_type)!)
	{
		type_given = true;
		parts = parts[1..];
	}
	if (parts.len > 1)
	{
		self.fail(node, "Array takes its elements as one list separated by spaces, after an optional element type, "
			"as in `Array(I64, 1 2 3)`")!;
	}
	uint[] element_nodes = parts;
	if (parts.len == 1 && self.kind(parts[0]) == ELEMENTS) element_nodes = self.tree.children_of(parts[0]);
	Term*[] elements = alloc::new_array(self.allocator, Term*, element_nodes.len);
	foreach (index, element : element_nodes) elements[index] = self.translate(element)!;
	if (elements.len > ushort::max)
	{
		// Only homogeneous numeric literals skip ARRAY_CONSTRUCTION (emit_stored_array).
		bool all_i64 = true;
		bool all_f64 = true;
		foreach (element : elements)
		{
			all_i64 = all_i64 && element.kind == NUMBER;
			all_f64 = all_f64 && element.kind == F64;
		}
		bool stored = (all_i64 && (!type_given || element_type == I64_TYPE || element_type == ANY_TYPE))
			|| (all_f64 && (!type_given || element_type == F64_TYPE || element_type == ANY_TYPE));
		if (!stored) self.fail(node, "an Array literal whose elements need construction has at most 65535 elements")!;
	}
	return array_term(self.allocator, element_type, type_given, type_given && elements.len == 0, elements);
}

// The statements and bindings of a block from `index` on, then its result.
fn Term*? Translator.translate_block(&self, uint node, sz index)
{
	uint[] children = self.tree.children_of(node);
	uint child = children[index];
	if (self.kind(child) == TUPLE_BINDING) return self.translate_tuple_binding(node, index);
	if (self.kind(child) == DISCARD)
	{
		Term* value = self.translate(self.tree.child(child, 0))!;
		return self.forced(value, self.translate_block(node, index + 1)!);
	}
	if (self.kind(child) != BINDING) return self.translate(child);
	uint value_node = self.tree.child(child, 0);
	Term* value = self.translate(value_node)!;
	String name = self.name(child);
	self.scope.push({ name, name, self.known_type(value_node) });
	Term*? rest = self.translate_block(node, index + 1);
	self.scope.remove_last();
	return application(self.allocator, abstract_over(self.allocator, name, rest!), value);
}

// `(x, y) := value` at `index` of the block `node`: a match of the value with
// the pattern, whose one arm is the rest of the block.
fn Term*? Translator.translate_tuple_binding(&self, uint node, sz index)
{
	Term* value = self.translate(self.tree.child(self.tree.child(node, (uint)index), 1))!;
	String subject = self.fresh_variable();
	Term* term = self.tuple_binding_term(node, index, subject, false)!;
	return application(self.allocator, abstract_over(self.allocator, subject, term), value);
}

// The match of `(x, y) := value` at `index` of the block `node`, on the
// variable `subject`, whose arm is the rest of the block; with `computing`, its
// arm gives a computation, and NoMatch is performed when the pattern fails.
fn Term*? Translator.tuple_binding_term(&self, uint node, sz index, String subject, bool computing)
{
	uint binding = self.tree.child(node, (uint)index);
	uint pattern = self.tree.child(binding, 0);
	uint value_node = self.tree.child(binding, 1);
	List{String} names;
	names.init(self.allocator);
	defer names.free();
	self.check_pattern(pattern, &names)!;
	Fact[] facts = self.with_fact({}, { subject, self.known_type(value_node), -1, {} });
	Row[] rows = alloc::new_array(self.allocator, Row, 1);
	rows[0] = { .tests = alloc::new_array(self.allocator, PatternTest, 1), .body = node, .block_index = index + 1,
		.origin = binding, .ending = REST_OF_BLOCK };
	rows[0].tests[0] = { subject, pattern };
	bool saved_computing = self.computing;
	Term* saved_failure = self.failure;
	defer
	{
		self.computing = saved_computing;
		self.failure = saved_failure;
	}
	self.computing = computing;
	self.failure = computing ? self.no_match_term(binding, "this binding", { subject }) : null;
	Term* term = self.compile(rows, facts)!;
	if (!term) self.performs_at(binding, { NO_MATCH_OPERATION }, MAY_NO_MATCH)!;
	return term;
}

// Synthesizes (or reuses) the built-in `typeOf` function mapping any runtime
// value of concrete type `T` to its `Type of T` value.
fn uint? Translator.type_of_function(&self, uint node)
{
	if (self.program.has_type_of) return self.program.type_of_function;
	TypeIndex wrapper = self.program.type_wrapper();
	if (wrapper == 0) self.fail(node, "`typeOf` requires the prelude's `Type`")!;
	Allocator allocator = self.allocator;
	Definitions* definitions = &self.program.definitions;
	uint fn_id = definitions.add_function("typeOf", 1);
	self.program.type_of_function = fn_id;
	self.program.has_type_of = true;
	sz existing_count = definitions.types.len();
	for (sz t = 0; t < existing_count; t++)
	{
		TypeDefinition def = definitions.types[t];
		if (def.is_abstract) continue;
		if (def.generic == wrapper && (TypeIndex)t != wrapper) continue;
		TypeIndex inst = definitions.add_instance(wrapper, { (TypeIndex)t });
		Term* val = constructor_term(allocator, inst, 0, self.terms({ number_term(allocator, (long)t) }));
		self.add_method(fn_id, { (TypeIndex)t }, abstraction(allocator, val));
	}
	(void)definitions.add_meets_of_instances();
	return fn_id;
}

fn Term*? Translator.translate_field_access(&self, uint node, Term* receiver, TypeIndex receiver_type, String field_name)
{
	Allocator allocator = self.allocator;
	Definitions* definitions = &self.program.definitions;
	// Fast path: receiver's concrete 1-constructor type is statically known and has this field.
	if (receiver_type != ANY_TYPE && receiver_type < definitions.types.len())
	{
		TypeIndex base = definitions.types[receiver_type].generic;
		if (!definitions.types[base].is_abstract && definitions.types[base].constructor_count == 1)
		{
			ConstructorInfo* only = self.program.constructor_of(base, 0);
			if (only)
			{
				foreach (pos, fname : only.fields)
				{
					if (fname != field_name) continue;
					Term* arm = bound_variable(allocator, only.field_count - 1 - (uint)pos);
					for (uint i = 0; i < only.field_count; i++) arm = abstraction(allocator, arm);
					return match_term(allocator, receiver, self.terms({ arm }));
				}
			}
		}
	}
	uint accessor = self.field_accessor(node, field_name)!;
	self.record_site(CALL_SITE, accessor, 1, receiver);
	return self.generic_call(accessor, self.terms({ receiver }));
}

// Synthesizes (or reuses) a 1-argument generic function `.field_name` with one
// method per concrete type that defines a field named `field_name`.
fn uint? Translator.field_accessor(&self, uint node, String field_name)
{
	foreach (existing : self.program.field_accessors)
	{
		if (existing.name == field_name) return existing.function;
	}
	Allocator allocator = self.allocator;
	Definitions* definitions = &self.program.definitions;
	List{TypeIndex} matching_types;
	matching_types.init(tmem);
	foreach (constructor : self.program.constructors)
	{
		bool has_field = false;
		foreach (fname : constructor.fields)
		{
			if (fname == field_name) { has_field = true; break; }
		}
		if (!has_field) continue;
		if (!matching_types.contains(constructor.type)) matching_types.push(constructor.type);
	}
	if (matching_types.len() == 0)
	{
		self.fail(node, string::tformat("no type has a field named `%s`", field_name))!;
	}
	String fn_name = string::format(allocator, ".%s", field_name);
	uint function = definitions.add_function(fn_name, 1);
	foreach (type : matching_types)
	{
		uint count = definitions.types[type].constructor_count;
		Term*[] arms = alloc::new_array(allocator, Term*, count);
		for (uint tag = 0; tag < count; tag++)
		{
			ConstructorInfo* c = self.program.constructor_of(type, (ushort)tag);
			sz found_pos = -1;
			foreach (pos, fname : c.fields)
			{
				if (fname == field_name) { found_pos = (sz)pos; break; }
			}
			Term* arm;
			if (found_pos >= 0)
			{
				arm = bound_variable(allocator, c.field_count - 1 - (uint)found_pos);
			}
			else
			{
				// Constructor of this enum does not have `field_name`: stall cleanly on a 0-method `.field` call.
				uint missing = definitions.add_function(fn_name, 1);
				Term*[] reconstructed = alloc::new_array(allocator, Term*, c.field_count);
				for (uint f = 0; f < c.field_count; f++) reconstructed[f] = bound_variable(allocator, c.field_count - 1 - f);
				arm = call_term(allocator, missing, self.terms({ constructor_term(allocator, type, (ushort)tag, reconstructed) }));
			}
			for (uint i = 0; i < c.field_count; i++) arm = abstraction(allocator, arm);
			arms[tag] = arm;
		}
		Term* body = abstraction(allocator, match_term(allocator, bound_variable(allocator, 0), arms));
		self.add_method(function, { type }, body);
	}
	self.program.field_accessors.push({ field_name.copy(allocator), function });
	return function;
}

fn Term*? Translator.translate_function(&self, uint node)
{
	uint[] children = self.tree.children_of(node);
	uint body_node = children[children.len - 1];
	uint result_type_node = children.len >= 2 && self.kind(children[children.len - 2]) == RESULT_TYPE
		? children[children.len - 2] : 0;
	uint[] parameters = children[:children.len - (result_type_node ? 2 : 1)];
	String[] raw_variables = alloc::new_array(self.allocator, String, parameters.len == 0 ? 1 : parameters.len);
	String[] bound_variables = alloc::new_array(self.allocator, String, parameters.len == 0 ? 1 : parameters.len);
	TypeIndex[] param_types = alloc::new_array(self.allocator, TypeIndex, parameters.len);
	if (parameters.len == 0)
	{
		raw_variables[0] = self.fresh_variable();
		bound_variables[0] = raw_variables[0];
	}
	bool needs_type_check = false;
	foreach (index, parameter : parameters)
	{
		TypeIndex expected = ANY_TYPE;
		if (self.tree.children_of(parameter).len > 0)
		{
			expected = self.resolve_annotation(self.tree.child(parameter, 0))!;
			if (expected != ANY_TYPE) needs_type_check = true;
		}
		param_types[index] = expected;
		if (self.kind(parameter) == WILDCARD)
		{
			raw_variables[index] = self.fresh_variable();
			bound_variables[index] = expected != ANY_TYPE ? self.fresh_variable() : raw_variables[index];
			continue;
		}
		String name = self.name(parameter);
		foreach (earlier : parameters[:index])
		{
			if (self.kind(earlier) == NAME_PATTERN && self.name(earlier) == name)
			{
				self.fail(parameter, string::tformat("`%s` is named twice in the parameters", name))!;
			}
		}
		raw_variables[index] = expected != ANY_TYPE ? self.fresh_variable() : name;
		bound_variables[index] = name;
	}
	TypeIndex result_type = ANY_TYPE;
	if (result_type_node != 0)
	{
		result_type = self.resolve_annotation(result_type_node)!;
		if (result_type != ANY_TYPE) needs_type_check = true;
	}
	foreach (index, parameter : parameters)
	{
		if (self.kind(parameter) == NAME_PATTERN) self.scope.push({ self.name(parameter), bound_variables[index], param_types[index] });
	}
	defer foreach (parameter : parameters)
	{
		if (self.kind(parameter) == NAME_PATTERN) self.scope.remove_last();
	}
	// Function values give computations when any of them may perform.
	self.owners.push(FUNCTION_VALUES_OWNER);
	defer self.owners.remove_last();
	if (needs_type_check)
	{
		if (!self.memory.performs(FUNCTION_VALUES_OWNER))
		{
			self.note(FUNCTION_VALUES_OWNER, { TYPE_ERROR_OPERATION }, MAY_TYPE_ERROR);
			return RETRY~;
		}
		self.note(FUNCTION_VALUES_OWNER, { TYPE_ERROR_OPERATION }, MAY_TYPE_ERROR);
	}
	bool saved_computing = self.computing;
	self.computing = self.memory.performs(FUNCTION_VALUES_OWNER);
	defer self.computing = saved_computing;
	Term*? body = self.computing ? self.computation(body_node) : self.translate(body_node);
	if (catch error = body)
	{
		if (error == PERFORMS) return RETRY~;
		return error~;
	}
	Term* term = body;
	if (result_type_node != 0 && result_type != ANY_TYPE)
	{
		uint[] body_parts = self.tree.children_of(body_node);
		if (!(body_parts.len == 1 && self.program.definitions.is_subtype(self.known_type(body_parts[0]), result_type)))
		{
			String rv = self.fresh_variable();
			term = self.then(term, rv, self.checked(node, "the result of the function", rv, result_type));
		}
	}
	foreach_r (index, parameter : parameters)
	{
		if (param_types[index] == ANY_TYPE) continue;
		String what = self.kind(parameter) == NAME_PATTERN
			? string::tformat("the parameter %s", self.name(parameter))
			: "a parameter of the function";
		Term* check = self.checked(parameter, what, raw_variables[index], param_types[index]);
		term = self.then(check, bound_variables[index], term);
	}
	term = self.embedded(term);
	foreach_r (variable : raw_variables) term = abstract_over(self.allocator, variable, term);
	return term;
}

// The template for each step uses the same variable at every `_`.
fn Term*? Translator.translate_chain(&self, uint node, bool computing)
{
	String outside_input = self.chain_input;
	defer self.chain_input = outside_input;
	uint[] children = self.tree.children_of(node);
	Term* value = computing ? self.computation(children[0])! : self.translate(children[0])!;
	foreach (step : children[1..])
	{
		String input = self.fresh_variable();
		self.chain_input = input;
		Term* next = computing ? self.computation(step)! : self.translate(step)!;
		value = computing ? self.then(value, input, next, true) : self.held(value, input, next);
	}
	return value;
}

// The tuples and `_` that `or` joins in the arm of a match on several subjects, left to right.
fn void Translator.collect_tuple_alternatives(&self, uint pattern, List{uint}* alternatives)
{
	if (self.kind(pattern) != OR_PATTERN)
	{
		alternatives.push(pattern);
		return;
	}
	self.collect_tuple_alternatives(self.tree.child(pattern, 0), alternatives);
	self.collect_tuple_alternatives(self.tree.child(pattern, 1), alternatives);
}

// The operands of `and`s, left to right: `a and b and c` gives a, b, c.
fn void Translator.collect_conjuncts(&self, uint node, List{uint}* conjuncts)
{
	SyntaxNode* found = self.tree.node(node);
	if (found.kind != BINARY || found.operator != AND)
	{
		conjuncts.push(node);
		return;
	}
	self.collect_conjuncts(self.tree.child(node, 0), conjuncts);
	self.collect_conjuncts(self.tree.child(node, 1), conjuncts);
}

fn Term*? Translator.translate_conjunction(&self, uint[] conjuncts, bool computing)
{
	Term* no = bool_term(self.allocator, false);
	return self.condition_result(conjuncts, 0, computing ? self.done(no) : no, computing);
}

// Test the parts of an `and` from left to right. On success, translate the
// selected block with the names from `matches` in scope, or give True for a Bool expression.
fn Term*? Translator.condition_result(&self, uint[] conjuncts, uint body, Term* otherwise, bool computing)
{
	if (conjuncts.len == 0)
	{
		if (body != 0) return computing ? self.computation(body) : self.translate(body);
		Term* yes = bool_term(self.allocator, true);
		return computing ? self.done(yes) : yes;
	}
	uint first = conjuncts[0];
	if (self.kind(first) == MATCHES_TEST) return self.condition_matches(first, conjuncts[1..], body, otherwise, computing);
	Term* test = computing ? self.computation(first)! : self.translate(first)!;
	String hole = computing ? self.fresh_variable() : "";
	Term* condition = self.as_bool(computing ? self.variable(hole) : test, self.known_type(first));
	if (body == 0 && conjuncts.len == 1) return computing ? self.then(test, hole, self.done(condition)) : condition;
	Term* selected = self.condition_result(conjuncts[1..], body, otherwise, computing)!;
	if (!computing) return self.branch(condition, selected, otherwise);
	return self.then(test, hole, self.branch(condition, self.embedded(selected), self.embedded(otherwise)));
}

// Compile a `matches` test followed by the remaining conditions and the
// selected block. The alternative row cannot see any names from the pattern.
fn Term*? Translator.condition_matches(&self, uint node, uint[] rest, uint body, Term* otherwise, bool computing)
{
	uint subject_node = self.tree.child(node, 0);
	uint pattern = self.tree.child(node, 1);
	List{String} names;
	names.init(self.allocator);
	defer names.free();
	self.check_pattern(pattern, &names)!;
	ScopeEntry* entry = !computing && self.kind(subject_node) == NAME && !self.is_qualified(subject_node)
		? self.lookup(self.name(subject_node)) : null;
	String subject = entry ? entry.variable : self.fresh_variable();
	Term* value = entry ? null : computing ? self.computation(subject_node)! : self.translate(subject_node)!;
	Fact[] facts = self.with_fact({}, { subject, self.known_type(subject_node), -1, {} });
	Row[] rows = alloc::new_array(self.allocator, Row, 2);
	rows[0] = { .tests = alloc::new_array(self.allocator, PatternTest, 1), .origin = node, .ending = CONDITION_RESULT,
		.conjuncts = rest, .body = body, .otherwise = otherwise };
	rows[0].tests[0] = { subject, pattern };
	rows[1] = { .origin = node, .ending = GIVEN_TERM, .otherwise = otherwise };
	bool saved_computing = self.computing;
	self.computing = computing;
	defer self.computing = saved_computing;
	Term* term = self.compile(rows, facts)!;
	assert(term != null, "a row without tests follows, so the rows cannot all fail");
	if (computing) return self.then(value, subject, term);
	if (entry) return term;
	return application(self.allocator, abstract_over(self.allocator, subject, term), value);
}

fn Term*? Translator.translate_piecewise(&self, uint node, bool computing)
{
	uint[] arms = self.tree.children_of(node);
	uint fallback = self.tree.child(arms[^1], 1);
	Term* result = computing ? self.computation(fallback)! : self.translate(fallback)!;
	List{uint} conjuncts;
	conjuncts.init(self.allocator);
	defer conjuncts.free();
	foreach_r (arm : arms[:arms.len - 1])
	{
		conjuncts.clear();
		self.collect_conjuncts(self.tree.child(arm, 0), &conjuncts);
		// Name the alternative once, even when several pattern tests can fail.
		String otherwise = self.fresh_variable();
		Term* choice = self.condition_result(conjuncts.array_view(), self.tree.child(arm, 1), self.variable(otherwise), computing)!;
		result = application(self.allocator, abstract_over(self.allocator, otherwise, choice), computing ? self.embedded(result) : result);
	}
	return result;
}

// A match; with `computing`, its arms give computations, and NoMatch is
// performed when none matches.
fn Term*? Translator.translate_match(&self, uint node, bool computing)
{
	SyntaxNode* found = self.tree.node(node);
	uint subject_count = (uint)found.number;
	uint[] children = self.tree.children_of(node);
	uint[] subject_nodes = children[:subject_count];
	uint[] arms = children[subject_count..];
	// A subject that is a variable is used as it is; any other is bound to a new variable.
	String[] subjects = alloc::new_array(self.allocator, String, subject_count);
	Term*[] bound_values = alloc::new_array(self.allocator, Term*, subject_count);
	Fact[] facts = alloc::new_array(self.allocator, Fact, subject_count);
	foreach (index, subject : subject_nodes)
	{
		TypeIndex known = self.known_type(subject);
		ScopeEntry* entry = self.kind(subject) == NAME && !self.is_qualified(subject) ? self.lookup(self.name(subject)) : null;
		if (entry)
		{
			subjects[index] = entry.variable;
		}
		else
		{
			subjects[index] = self.fresh_variable();
			bound_values[index] = self.translate(subject)!;
		}
		facts[index] = { subjects[index], known, -1, {} };
	}
	List{Row} rows;
	rows.init(self.allocator);
	defer rows.free();
	foreach (arm : arms)
	{
		uint[] parts = self.tree.children_of(arm);
		uint pattern = parts[0];
		Row row = { .body = parts[parts.len - 1], .origin = arm };
		if (subject_count == 0)
		{
			if (self.kind(pattern) != WILDCARD) row.condition = pattern + 1;
			rows.push(row);
			continue;
		}
		row.condition = self.guard_of(arm);
		if (subject_count == 1)
		{
			List{String} names;
			names.init(self.allocator);
			defer names.free();
			self.check_pattern(pattern, &names)!;
			row.tests = alloc::new_array(self.allocator, PatternTest, 1);
			row.tests[0] = { subjects[0], pattern };
			rows.push(row);
			continue;
		}
		// Tuples joined by `or` are tried one after another, with the same body.
		List{uint} alternatives;
		alternatives.init(self.allocator);
		defer alternatives.free();
		self.collect_tuple_alternatives(pattern, &alternatives);
		List{String} first_names;
		first_names.init(self.allocator);
		defer first_names.free();
		foreach (number, alternative : alternatives)
		{
			List{String} names;
			names.init(self.allocator);
			defer names.free();
			Row each = row;
			if (self.kind(alternative) == TUPLE_PATTERN)
			{
				uint[] patterns = self.tree.children_of(alternative);
				each.tests = alloc::new_array(self.allocator, PatternTest, patterns.len);
				foreach (position, part : patterns)
				{
					self.check_pattern(part, &names)!;
					each.tests[position] = { subjects[position], part };
				}
			}
			if (number == 0)
			{
				foreach (name : names) first_names.push(name);
			}
			bool same = names.len() == first_names.len();
			foreach (name : names) same = same && first_names.contains(name);
			if (!same) self.fail(alternative, "both sides of `or` must name the same values")!;
			rows.push(each);
		}
	}
	bool saved_computing = self.computing;
	Term* saved_failure = self.failure;
	defer
	{
		self.computing = saved_computing;
		self.failure = saved_failure;
	}
	self.computing = computing;
	self.failure = computing ? self.no_match_term(node, "this match", subjects) : null;
	Term* term = self.compile(rows.array_view(), facts)!;
	if (!term) self.performs_at(node, { NO_MATCH_OPERATION }, MAY_NO_MATCH)!;
	foreach (arm : arms)
	{
		if (!self.match_arms_to_check.contains(arm)) self.match_arms_to_check.push(arm);
	}
	foreach_r (index, value : bound_values)
	{
		if (value) term = application(self.allocator, abstract_over(self.allocator, subjects[index], term), value);
	}
	return term;
}

fn void? Translator.verify_match_arms_reached(&self)
{
	foreach (arm : self.match_arms_to_check)
	{
		if (!self.reached.contains(arm)) self.fail(arm, "this arm never runs: the arms above it take every value it takes")!;
	}
	self.match_arms_to_check.clear();
}
