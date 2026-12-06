module mito;
import std::collections::list;

// ---- Computations

// The computation of `node`: Done of its direct translation when it performs
// nothing, otherwise a translation that sequences what it performs.
fn Term*? Translator.computation(&self, uint node)
{
	sz scope_length = self.scope.len();
	sz override_length = self.overrides.len();
	uint saved_allow = self.allow_computation_for;
	self.allow_computation_for = 0;
	Term*? value = self.translate(node);
	self.allow_computation_for = saved_allow;
	if (catch error = value)
	{
		if (error != PERFORMS) return error~;
		while (self.scope.len() > scope_length) self.scope.remove_last();
		while (self.overrides.len() > override_length) self.overrides.remove_last();
		return self.performing(node);
	}
	return self.done(value);
}

fn Term*? Translator.performing(&self, uint node)
{
	SyntaxNode* found = self.tree.node(node);
	switch (found.kind)
	{
		case PERFORM:
			return self.perform_computation(node);
		case BLOCK:
			return self.block_computation(node, 0);
		case MATCH:
			return self.match_computation(node);
		case PIECEWISE:
			return self.translate_piecewise(node, true);
		case BINARY:
			if (found.operator == AND || found.operator == OR) return self.logic_computation(node);
			return self.operands_first(node, self.tree.children_of(node));
		case NOT:
		case NEGATION:
		case TUPLE:
		case RANGE:
		case DOT_ACCESS:
			return self.operands_first(node, self.tree.children_of(node));
		case MATCHES_TEST:
			return self.translate_conjunction({ node }, true);
		case CALL:
			return self.operands_first(node, self.call_operands(node));
		case CHAIN:
			return self.translate_chain(node, true);
		case HANDLE:
			uint[] children = self.tree.children_of(node);
			if (children.len > 1 && self.kind(children[1]) == HANDLER_STATE)
			{
				return self.operands_first(node, self.tree.children_of(children[1]));
			}
			return self.operands_first(node, {});
		default:
			self.fail(node, "this cannot perform an effect here")!;
			unreachable();
	}
}

// The expressions of a call that are evaluated before it, in order. The
// element type that Array takes first is a type, not an expression.
fn uint[] Translator.call_operands(&self, uint node)
{
	List{uint} operands;
	operands.init(self.allocator);
	uint[] children = self.tree.children_of(node);
	SyntaxKind callee = self.kind(children[0]);
	if (callee == DOT_ACCESS)
	{
		operands.push(self.tree.child(children[0], 0));
	}
	else if (callee != NAME && callee != CAPITALIZED)
	{
		operands.push(children[0]);
	}
	uint[] parts = children[1..];
	if (callee == CAPITALIZED && self.name(children[0]) == "Array" && !self.is_qualified(children[0]) && parts.len > 0
		&& self.kind(parts[0]) == CAPITALIZED)
	{
		TypeIndex type;
		if (self.find_type(parts[0], &type) ?? false) parts = parts[1..];
	}
	foreach (part : parts)
	{
		switch (self.kind(part))
		{
			case NAMED_ARGUMENT:
				operands.push(self.tree.child(part, 0));
			case ELEMENTS:
				foreach (element : self.tree.children_of(part)) operands.push(element);
			default:
				operands.push(part);
		}
	}
	return operands.array_view();
}

// `node` with its `operands` computed first, left to right, each standing for
// its value in the translation of `node`, which may be a computation itself.
// In the strict form, a node that takes its operands in order and keeps them
// (a call of a generic function, an operation, `at`, `length`, `with`,
// `text`, an Array) takes values that may fail as they are: it stops at the
// first that does, as holding would, and the machine reduces the others
// beside it.
fn Term*? Translator.operands_first(&self, uint node, uint[] operands)
{
	sz override_length = self.overrides.len();
	defer while (self.overrides.len() > override_length) self.overrides.remove_last();
	bool takes_in_order = self.strict_now() && self.takes_operands_in_order(node);
	bool may_fail = false;
	List{Term*} computations;
	computations.init(self.allocator);
	List{String} holes;
	holes.init(self.allocator);
	foreach (operand : operands)
	{
		Term* computation = self.computation(operand)!;
		if (self.is_done(computation))
		{
			self.overrides.push({ operand, computation.fields[0] });
			continue;
		}
		if (takes_in_order)
		{
			self.overrides.push({ operand, computation });
			may_fail = true;
			continue;
		}
		String hole = self.fresh_variable();
		self.overrides.push({ operand, self.variable(hole) });
		computations.push(computation);
		holes.push(hole);
	}
	uint saved_allow = self.allow_computation_for;
	bool saved_computes = self.result_computes;
	self.allow_computation_for = node + 1;
	self.result_computes = false;
	Term*? value = self.translate(node);
	bool computes = self.result_computes;
	self.allow_computation_for = saved_allow;
	self.result_computes = saved_computes;
	Term* rest = computes || may_fail ? value! : self.done(value!);
	return self.side_by_side(computations.array_view(), holes.array_view(), rest);
}

// Whether `node` translates to a node of the machine that takes its operands
// in order once they are values, and keeps them: a call of a generic
// function, an operator, `at`, `length`, `with`, `text` or Array.
fn bool Translator.takes_operands_in_order(&self, uint node)
{
	SyntaxNode* found = self.tree.node(node);
	switch (found.kind)
	{
		case BINARY:
			return found.operator != AND && found.operator != OR;
		case NEGATION:
		case NOT:
			return true;
		case CALL:
			uint callee = self.tree.child(node, 0);
			String name = self.name(callee);
			if (self.kind(callee) == CAPITALIZED) return name == "Array" && !self.is_qualified(callee);
			if (self.kind(callee) == DOT_ACCESS || self.is_dot_name(callee))
			{
				if (self.lookup(name)) return false;
				if (name == "at" || name == "length" || name == "with" || name == "text" || name == "typeOf") return true;
				uint dot_arity = (uint)self.tree.children_of(node).len;
				if (self.find_unqualified_function(callee, name, dot_arity) != null) return true;
				return (self.find_variadic_function(callee, name, dot_arity, true) ?? null) != null;
			}
			if (self.kind(callee) != NAME || (!self.is_qualified(callee) && self.lookup(name))) return false;
			if (!self.is_qualified(callee) && (name == "at" || name == "length" || name == "with" || name == "text" || name == "typeOf")) return true;
			uint arity = (uint)self.tree.children_of(node).len - 1;
			FunctionInfo* function = self.find_function(callee, arity) ?? null;
			if (function != null) return true;
			return (self.find_variadic_function(callee, name, arity, false) ?? null) != null;
		case DOT_ACCESS:
			return true;
		default:
			return false;
	}
}

// `Effect.operation(arguments)`: Performed(site, request, Returned), after the
// arguments. An operation of Files performs FileError there too when the run
// command answers with a failure (`Translator.answer_checked`).
fn Term*? Translator.perform_computation(&self, uint node)
{
	uint[] arguments = self.tree.children_of(node)[1..];
	foreach (argument : arguments)
	{
		if (self.kind(argument) == NAMED_ARGUMENT || self.kind(argument) == ELEMENTS)
		{
			self.fail(argument, "an operation's arguments are expressions separated by commas")!;
		}
	}
	uint operation = self.find_operation(node, arguments.len)!;
	self.note(self.owner(), { operation }, DECLARED_OPERATION);
	uint failure = self.program.failure_of(operation);
	if (failure != NO_OPERATION) self.note(self.owner(), { failure }, DECLARED_OPERATION);
	List{Term*} computations;
	computations.init(self.allocator);
	List{String} holes;
	holes.init(self.allocator);
	Term*[] values = alloc::new_array(self.allocator, Term*, arguments.len);
	foreach (index, argument : arguments)
	{
		Term* computation = self.computation(argument)!;
		if (self.is_done(computation))
		{
			values[index] = computation.fields[0];
			continue;
		}
		String hole = self.fresh_variable();
		values[index] = self.variable(hole);
		computations.push(computation);
		holes.push(hole);
	}
	ConstructorInfo* constructor = self.operation_constructor(operation);
	Term* request = constructor_term(self.allocator, constructor.type, constructor.tag, values);
	uint site = self.add_site(PERFORMED_HERE, node, constructor.name);
	Term* continuation = failure != NO_OPERATION ? self.answer_checked(site) : self.returned();
	return self.side_by_side(computations.array_view(), holes.array_view(), self.performed(site, request, continuation));
}

// The statements and bindings of a block from `index` on, then its result, as a computation.
fn Term*? Translator.block_computation(&self, uint node, sz index)
{
	uint[] children = self.tree.children_of(node);
	uint child = children[index];
	switch (self.kind(child))
	{
		case DISCARD:
			Term* value = self.computation(self.tree.child(child, 0))!;
			Term* rest = self.block_computation(node, index + 1)!;
			return self.then(value, self.fresh_variable(), rest, true);
		case BINDING:
			uint value_node = self.tree.child(child, 0);
			Term* value = self.computation(value_node)!;
			String name = self.name(child);
			self.scope.push({ name, name, self.known_type(value_node) });
			Term*? rest = self.block_computation(node, index + 1);
			self.scope.remove_last();
			return self.then(value, name, rest!);
		case TUPLE_BINDING:
			Term* value = self.computation(self.tree.child(child, 1))!;
			String subject = self.fresh_variable();
			Term* taken_apart = self.tuple_binding_term(node, index, subject, true)!;
			return self.then(value, subject, taken_apart);
		default:
			return self.computation(child);
	}
}

// A match whose arms perform: its subjects first, then arms that give computations.
fn Term*? Translator.match_computation(&self, uint node)
{
	uint subject_count = (uint)self.tree.node(node).number;
	sz override_length = self.overrides.len();
	defer while (self.overrides.len() > override_length) self.overrides.remove_last();
	List{Term*} computations;
	computations.init(self.allocator);
	List{String} holes;
	holes.init(self.allocator);
	foreach (subject : self.tree.children_of(node)[:subject_count])
	{
		Term* computation = self.computation(subject)!;
		if (self.is_done(computation))
		{
			self.overrides.push({ subject, computation.fields[0] });
			continue;
		}
		String hole = self.fresh_variable();
		self.overrides.push({ subject, self.variable(hole) });
		computations.push(computation);
		holes.push(hole);
	}
	Term* matched = self.translate_match(node, true)!;
	return self.side_by_side(computations.array_view(), holes.array_view(), matched);
}

// `a and b`, `a or b` when b performs: b is computed only when a does not decide.
fn Term*? Translator.logic_computation(&self, uint node)
{
	if (self.tree.node(node).operator == AND)
	{
		List{uint} conjuncts;
		conjuncts.init(self.allocator);
		defer conjuncts.free();
		self.collect_conjuncts(node, &conjuncts);
		return self.translate_conjunction(conjuncts.array_view(), true);
	}
	uint left_node = self.tree.child(node, 0);
	uint right_node = self.tree.child(node, 1);
	Term* left = self.computation(left_node)!;
	Term* right = self.computation(right_node)!;
	String hole = self.fresh_variable();
	String right_hole = self.fresh_variable();
	Term* right_bool = self.then(right, right_hole, self.done(self.as_bool(self.variable(right_hole), self.known_type(right_node))));
	Term* left_bool = self.as_bool(self.variable(hole), self.known_type(left_node));
	Term* decided = self.branch(left_bool, self.embedded(self.done(bool_term(self.allocator, true))), self.embedded(right_bool));
	return self.then(left, hole, decided);
}

