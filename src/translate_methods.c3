module mito;
import std::collections::list;

// ---- Functions and methods

fn uint[] Translator.parameters_of(&self, uint method)
{
	uint[] children = self.tree.children_of(method);
	uint count = 0;
	foreach (child : children)
	{
		SyntaxKind kind = self.kind(child);
		if (kind != GUARD && kind != BLOCK && kind != RESULT_TYPE) count++;
	}
	return children[:count];
}

// The RESULT_TYPE of a method, plus one, or 0 when it has none.
fn uint Translator.result_type_of(&self, uint method)
{
	if (self.kind(method) != METHOD) return 0;
	foreach (child : self.tree.children_of(method))
	{
		if (self.kind(child) == RESULT_TYPE) return child + 1;
	}
	return 0;
}

fn uint Translator.guard_of(&self, uint method)
{
	foreach (child : self.tree.children_of(method))
	{
		if (self.kind(child) == GUARD) return self.tree.child(child, 0) + 1;
	}
	return 0;
}

fn uint Translator.block_of(&self, uint node)
{
	uint[] children = self.tree.children_of(node);
	return children[children.len - 1];
}

// Every method goes to its function: one of its own module, one of an
// imported module for `alias.name(...)`, or an operator's, which belongs to
// every module. Modules come after the modules they import, so a function a
// method is added to exists when the method is reached.
fn void? Translator.declare_functions(&self)
{
	List{uint} declarations;
	declarations.init(self.allocator);
	defer declarations.free();
	foreach (this_module : self.module_order)
	{
		declarations.clear();
		self.collect_declarations(this_module, &declarations);
		foreach (declaration : declarations)
		{
			if (self.kind(declaration) != METHOD) continue;
			self.declare_method(declaration, this_module)!;
		}
		foreach (imported : self.imports)
		{
			if (imported.importer != this_module) continue;
			foreach (function : self.program.functions)
			{
				if (function.declared_in != this_module || function.name != imported.alias_name) continue;
				self.fail(imported.node, string::tformat("`%s` names both an imported module and a function of this file",
					imported.alias_name))!;
			}
		}
	}
}

fn void? Translator.declare_method(&self, uint declaration, uint this_module)
{
	String name = self.name(declaration);
	foreach (built_in : BUILT_IN_NAMES)
	{
		if (name == built_in) self.fail(declaration, string::tformat("`%s` is built in and cannot get methods", name))!;
	}
	uint[] params = self.parameters_of(declaration);
	uint arity = (uint)params.len;
	bool variadic = arity > 0 && self.kind(params[arity - 1]) == REST_PATTERN;
	if (arity > ushort::max) self.fail(declaration, "a method has at most 65535 parameters")!;
	bool exported = self.tree.node(declaration).exported;
	uint owner = this_module;
	if (operator_named(name) != NONE)
	{
		owner = EVERY_MODULE;
	}
	else
	{
		owner = self.resolve_target(declaration)!;
		FunctionInfo* function = variadic ? null : self.find_function(declaration, arity)!;
		if (!function && self.is_qualified(declaration))
		{
			self.fail(declaration, string::tformat("%s has no function `%s` with %d parameters", self.module_label(owner),
				name, arity))!;
		}
		// A method of a name that a module exports with the same arity extends that function, prelude included.
		if (function)
		{
			owner = function.declared_in;
			if (owner != this_module && exported)
			{
				self.fail(declaration, "a method added to a function of another module is not exported; "
					"the module that declares the function exports it")!;
			}
		}
	}
	sz position = self.program.functions.len();
	foreach (index, function : self.program.functions)
	{
		if (function.declared_in == owner && function.name == name && function.arity == arity && function.variadic == variadic) position = index;
	}
	if (position == self.program.functions.len())
	{
		uint index = self.program.definitions.add_function(name, max(arity, 1u));
		self.program.functions.push({ name.copy(self.allocator), arity, index, owner, exported, variadic });
		List{uint} methods;
		methods.init(self.allocator);
		self.methods_of_functions.push(methods);
	}
	else if (owner == this_module && self.program.functions[position].exported != exported)
	{
		self.fail(declaration, string::tformat("the methods of `%s` are all exported, or none of them", name))!;
	}
	self.methods_of_functions[position].push(declaration);
}

// The type a parameter pattern dispatches on: its constructor's type, the
// type after `of`, or Any.
fn TypeIndex? Translator.dispatch_type(&self, uint pattern)
{
	switch (self.kind(pattern))
	{
		case WILDCARD:
		case NAME_PATTERN:
			if (self.tree.node(pattern).child_count == 0) return ANY_TYPE;
			return self.resolve_annotation(self.tree.child(pattern, 0));
		case CONSTRUCTOR_PATTERN:
			if (!self.is_qualified(pattern) && self.name(pattern) == "Array" && self.tree.node(pattern).number == 1)
			{
				return ARRAY_TYPE;
			}
			ConstructorInfo* constructor = self.lookup_constructor(pattern);
			if (!constructor) return ANY_TYPE;  // check_pattern reports it
			return constructor.type;
		case REST_PATTERN:
			return ARRAY_TYPE;
		case NUMBER:
		case DECIMAL:
		case TEXT_LITERAL:
			return literal_type(self.kind(pattern));
		case BOOLEAN:
			return BOOL_TYPE;
		case TUPLE_PATTERN:
			return self.tuple_constructor(pattern, self.tree.node(pattern).child_count)!.type;
		case AS_PATTERN:
			return self.dispatch_type(self.tree.child(pattern, 0));
		case OR_PATTERN:
			TypeIndex left = self.dispatch_type(self.tree.child(pattern, 0))!;
			TypeIndex right = self.dispatch_type(self.tree.child(pattern, 1))!;
			return common_type(&self.program.definitions, left, right);
		default:
			return ANY_TYPE;
	}
}

fn bool same_types(TypeIndex[] these, TypeIndex[] those) @private
{
	foreach (index, type : these)
	{
		if (type != those[index]) return false;
	}
	return true;
}

fn bool Translator.all_subtypes(&self, TypeIndex[] these, TypeIndex[] those)
{
	foreach (index, type : these)
	{
		if (!self.program.definitions.is_subtype(type, those[index])) return false;
	}
	return true;
}

// Whether every argument the group `these` takes, the group `those` takes too:
// its parameter types are subtypes of those of `those`, and its arguments meet
// the type variables of `those`.
fn bool Translator.group_is_as_specific(&self, MethodGroup these, MethodGroup those)
{
	return self.all_subtypes(these.types, those.types)
		&& self.program.definitions.type_variables_implied(these.types, these.variables, those.variables);
}

// The group tried when every arm of `groups[after]` fails: of the groups that
// take every argument it takes, the one that is as specific as all the others.
// Returns false when there is none, and sets `ambiguous` when there are some
// but none of them is as specific as the others.
fn bool Translator.next_group(&self, MethodGroup[] groups, sz after, sz* next, bool* ambiguous)
{
	*ambiguous = false;
	bool found = false;
	foreach (index, group : groups)
	{
		if (index == after || !self.group_is_as_specific(groups[after], group)) continue;
		if (!found || self.group_is_as_specific(group, groups[*next])) *next = index;
		found = true;
	}
	if (!found) return false;
	foreach (index, group : groups)
	{
		if (index == after || index == *next || !self.group_is_as_specific(groups[after], group)) continue;
		if (!self.group_is_as_specific(groups[*next], group))
		{
			*ambiguous = true;
			return false;
		}
	}
	return true;
}

fn String Translator.types_text(&self, TypeIndex[] types)
{
	DString out;
	out.init(self.allocator);
	out.append("(");
	foreach (index, type : types)
	{
		if (index > 0) out.append(", ");
		out.append(self.program.type_name(type));
	}
	out.append(")");
	return out.str_view();
}

// Whether some value has a type that is `type` or one of its subtypes.
fn bool Translator.has_values(&self, TypeIndex type)
{
	Definitions* definitions = &self.program.definitions;
	foreach (index, each : definitions.types)
	{
		if (!each.is_abstract && definitions.is_subtype((TypeIndex)index, type)) return true;
	}
	return false;
}

// Whether some arguments are taken by methods of both `these` and `those`
// parameter types; `meet` gets the types of those arguments.
fn bool Translator.types_overlap(&self, TypeIndex[] these, TypeIndex[] those, TypeIndex[] meet)
{
	Definitions* definitions = &self.program.definitions;
	foreach (index, type : these)
	{
		TypeIndex other = those[index];
		TypeIndex shared;
		if (!definitions.meet(type, other, &shared)) return false;
		meet[index] = shared;
		if (!self.has_values(meet[index])) return false;
	}
	return true;
}

// `file: line L, column C` of `node`, without the file for a source that has none.
fn String Translator.place_of(&self, uint node)
{
	SyntaxNode* at = self.tree.node(node);
	String path = self.tree.path_of(node);
	if (path.len == 0) return string::tformat("line %d, column %d", at.line, at.column);
	return string::tformat("%s: line %d, column %d", path, at.line, at.column);
}

// Refuses two methods of different modules that take some of the same
// arguments while neither is more specific than the other, as Mitos 1 does.
// Methods of one module may do so, as in Mitos 1; a call of such arguments
// that no more specific method takes stays unreduced in the machine, as a call
// that no method takes does.
fn void? Translator.check_overlaps(&self, String name, MethodGroup[] groups)
{
	foreach (index, group : groups)
	{
		foreach (other : groups[index + 1..])
		{
			if (self.group_is_as_specific(group, other) || self.group_is_as_specific(other, group)) continue;
			TypeIndex[] meet = alloc::new_array(self.allocator, TypeIndex, group.types.len);
			if (!self.types_overlap(group.types, other.types, meet)) continue;
			foreach (method : group.methods)
			{
				foreach (later : other.methods)
				{
					if (self.module_of(method) == self.module_of(later)) continue;
					self.fail(later, string::tformat("the methods %s%s (%s) and %s%s (%s) are of different modules and "
						"both take arguments of types %s, and neither is more specific than the other",
						name, self.types_text(group.types), self.place_of(method),
						name, self.types_text(other.types), self.place_of(later), self.types_text(meet)))!;
				}
			}
		}
	}
}

fn void? Translator.define_methods(&self)
{
	self.find_instance_positions();
	foreach (position, function : self.program.functions)
	{
		if (catch problem = self.define_methods_of((uint)position, function)) self.go_on_after(problem)!;
	}
	if (self.program.errors.len() == 0) return;
	self.program.error = self.program.errors[0];
	return SOURCE_ERROR~;
}

// Every position where a method of a function of the program has an instance
// of a type that takes parameters, other than Array, or a type that takes
// parameters with a type variable as an argument that the head writes more
// than once (`m of Map of (K, V)` beside `key of K`): its calls give the
// argument there to `instance of P` (`generic_call`). An array is made with
// its instance, so Array has no `instance of`. Found before any method is
// translated, since a call may come before the function's methods.
fn void Translator.find_instance_positions(&self)
{
	Definitions* definitions = &self.program.definitions;
	foreach (index, function : self.program.functions)
	{
		foreach (method : self.methods_of_functions[index])
		{
			uint[] parameters = self.parameters_of(method);
			foreach (position, parameter : parameters)
			{
				TypeIndex type = self.instance_written(parameter);
				if (!definitions.is_instance(type) || definitions.types[type].generic == ARRAY_TYPE) continue;
				self.add_instance_position({ function.function, (uint)position, definitions.types[type].generic });
			}
			ushort[] variables = self.type_variables_of(method);
			usz at = 0;
			while (at < variables.len)
			{
				usz count = variables[at++];
				for (usz place = 0; place < count; place++)
				{
					ushort[] words = variables[at..];
					at += place_length(words);
					if (words[1] == 0) continue;
					TypeIndex generic = self.type_written(parameters[words[0]]);
					if (generic == ANY_TYPE || generic == ARRAY_TYPE) continue;
					self.add_instance_position({ function.function, words[0], definitions.types[generic].generic });
				}
			}
		}
	}
}

fn void Translator.add_instance_position(&self, InstancePosition found)
{
	foreach (each : self.instance_positions)
	{
		if (each.function == found.function && each.position == found.position && each.generic == found.generic) return;
	}
	self.instance_positions.push(found);
}

// No annotation: a node index the tree never has (index 0 is a node).
const uint NO_ANNOTATION = uint::max;

// The annotation node of a parameter pattern, `Map of (K, V)` of `m of Map of
// (K, V)`, or NO_ANNOTATION when it has none.
fn uint Translator.annotation_of(&self, uint pattern)
{
	switch (self.kind(pattern))
	{
		case WILDCARD:
		case NAME_PATTERN:
			return self.tree.node(pattern).child_count == 0 ? NO_ANNOTATION : self.tree.child(pattern, 0);
		case AS_PATTERN:
			return self.annotation_of(self.tree.child(pattern, 0));
		default:
			return NO_ANNOTATION;
	}
}

// The type a parameter pattern's annotation names, or Any; for nodes checked later.
fn TypeIndex Translator.type_written(&self, uint pattern)
{
	uint annotation = self.annotation_of(pattern);
	TypeIndex type;
	if (annotation == NO_ANNOTATION || !self.lookup_type(annotation, &type)) return ANY_TYPE;
	return type;
}

// One place where a method's head writes a type variable.
struct VariablePlace @private
{
	String name;
	ushort argument;
	ushort[] steps;
}

// The type variables written more than once in the head of `method`, as words
// of Definitions.variable_words: one group per variable, in the order of their
// first places, each place in source order. A variable is written in a
// parameter's annotation, as its whole type or among the arguments of an
// instance; one written once constrains nothing.
fn ushort[] Translator.type_variables_of(&self, uint method)
{
	List{VariablePlace} found;
	found.init(self.allocator);
	defer found.free();
	foreach (position, parameter : self.parameters_of(method))
	{
		uint annotation = self.annotation_of(parameter);
		if (annotation != NO_ANNOTATION) self.collect_variable_places(annotation, (ushort)position, {}, &found);
	}
	List{ushort} words;
	words.init(self.allocator);
	foreach (index, place : found)
	{
		bool seen_before = false;
		foreach (earlier : found.array_view()[:index]) seen_before = seen_before || earlier.name == place.name;
		if (seen_before) continue;
		ushort count = 0;
		foreach (other : found) if (other.name == place.name) count++;
		if (count < 2) continue;
		words.push(count);
		foreach (other : found)
		{
			if (other.name != place.name) continue;
			words.push(other.argument);
			words.push((ushort)other.steps.len);
			foreach (step : other.steps) words.push(step);
		}
	}
	return words.array_view();
}

fn void Translator.collect_variable_places(&self, uint node, ushort argument, ushort[] steps, List{VariablePlace}* found)
{
	if (self.names_a_type_variable(node))
	{
		found.push({ self.name(node), argument, steps });
		return;
	}
	foreach (position, type_argument : self.type_arguments_of(node))
	{
		ushort[] deeper = alloc::new_array(self.allocator, ushort, steps.len + 1);
		deeper[:steps.len] = steps[..];
		deeper[steps.len] = (ushort)position;
		self.collect_variable_places(type_argument, argument, deeper, found);
	}
}

// Whether `node`, a type in an annotation, is a type variable; as
// `is_type_variable`, for nodes whose errors are reported elsewhere.
fn bool Translator.names_a_type_variable(&self, uint node)
{
	String name = self.name(node);
	if (self.is_qualified(node) || self.type_arguments_of(node).len > 0 || name.len != 1 || name[0] < 'A' || name[0] > 'Z') return false;
	TypeIndex type;
	return !self.lookup_type(node, &type);
}

// The instance a parameter pattern dispatches on, `Option of I64` of `o of
// Option of I64`, or Any; as `dispatch_type` gives it, without its errors,
// which the translation of the method reports.
fn TypeIndex Translator.instance_written(&self, uint pattern)
{
	switch (self.kind(pattern))
	{
		case WILDCARD:
		case NAME_PATTERN:
			TypeIndex type;
			if (self.tree.node(pattern).child_count == 0 || !self.lookup_type(self.tree.child(pattern, 0), &type)) return ANY_TYPE;
			return type;
		case AS_PATTERN:
			return self.instance_written(self.tree.child(pattern, 0));
		case OR_PATTERN:
			return common_type(&self.program.definitions, self.instance_written(self.tree.child(pattern, 0)),
				self.instance_written(self.tree.child(pattern, 1)));
		default:
			return ANY_TYPE;
	}
}

// In a check, adds the error `problem` to the program's errors, and the
// translation goes on with the next method; otherwise `problem` again.
fn void? Translator.go_on_after(&self, fault problem)
{
	if (problem != SOURCE_ERROR || !self.program.collecting) return problem~;
	self.program.errors.push(self.program.error);
}

// The machine methods of the function at `position` of Program.functions.
fn void? Translator.define_methods_of(&self, uint position, FunctionInfo function)
{
	uint[] methods = self.methods_of_functions[position].array_view();
	List{MethodGroup} groups;
	groups.init(self.allocator);
	defer
	{
		foreach (&group : groups) group.methods.free();
		groups.free();
	}
	uint parameter_count = max(function.arity, 1u);
	foreach (method : methods)
	{
		TypeIndex[] types = alloc::new_array(self.allocator, TypeIndex, parameter_count);
		uint[] parameters = self.parameters_of(method);
		foreach (index, parameter : parameters) types[index] = self.dispatch_type(parameter)!;
		if (parameters.len == 0) types[0] = ANY_TYPE;
		if (self.is_qualified(method) && function.declared_in != EVERY_MODULE && function.declared_in != self.module_of(method))
		{
			bool owns_a_type = false;
			foreach (type : types)
			{
				TypeIndex generic = self.program.definitions.types[type].generic;
				owns_a_type = owns_a_type || self.program.type_owners[generic].declared_in == self.module_of(method);
			}
			if (!owns_a_type)
			{
				self.fail(method, string::tformat("a method added to `%s` takes a parameter of a type this file "
					"declares", string::tformat("%s.%s", self.tree.qualifier(method), function.name)))!;
			}
		}
		ushort[] variables = self.type_variables_of(method);
		bool added = false;
		foreach (&group : groups)
		{
			if (!same_types(group.types, types) || !same_words(group.variables, variables)) continue;
			if (self.has_prelude && self.module_of(group.methods[0]) == self.prelude_module && self.module_of(method) != self.prelude_module)
			{
				self.fail(method, string::tformat("a method added to `%s` takes the same parameter types as a prelude method",
					function.name))!;
			}
			group.methods.push(method);
			added = true;
			break;
		}
		if (added) continue;
		MethodGroup group = { .types = types, .variables = variables };
		group.methods.init(self.allocator);
		group.methods.push(method);
		groups.push(group);
	}
	SourceOperator operator = operator_named(function.name);
	TypeIndex[] built_in_types;
	if (operator != NONE) built_in_types = built_in_operand_types(operator, function.arity);
	foreach (type : built_in_types)
	{
		TypeIndex[2] pair = { type, type };
		TypeIndex[] operands = pair[:function.arity];
		foreach (group : groups)
		{
			if (!same_types(group.types, operands)) continue;
			self.fail(group.methods[0], string::tformat("the method of `%s` for %s is built in", function.name,
				self.types_text(operands)))!;
		}
	}
	self.check_overlaps(function.name, groups.array_view())!;
	if (operator != NONE && self.memory.performs(function.function))
	{
		self.fail(groups[0].methods[0], string::tformat("a method of `%s` performs an effect, NoMatch included; methods of "
			"operators are pure, so that comparisons in patterns need no handler: give the operator methods that "
			"take every argument and perform nothing", function.name))!;
	}
	String[] parameter_variables = alloc::new_array(self.allocator, String, parameter_count);
	foreach (index, &variable : parameter_variables) *variable = string::format(self.allocator, "#p%d", index);
	self.match_arms_to_check.clear();
	bool settled = true;
	foreach (index, group : groups)
	{
		Term*? body = self.group_body(function, groups.array_view(), index, parameter_variables);
		if (catch error = body)
		{
			// A function translated as pure that performs: the next attempt translates it as performing.
			if (error == PERFORMS || error == RETRY)
			{
				settled = false;
				break;
			}
			self.go_on_after(error)!;
			continue;
		}
		self.add_method(function.function, group.types, body, group.methods[0], group.variables);
	}
	if (settled) self.verify_match_arms_reached()!;
	foreach (type : built_in_types)
	{
		TypeIndex[2] pair = { type, type };
		self.add_method(function.function, pair[:function.arity], self.operation_method_body(operator, function.arity, type));
	}
}

// The body of the machine method of `groups[index]`: its methods' arms, then
// those of the methods tried after it. A function that performs gives
// computations, and performs NoMatch when every arm fails.
fn Term*? Translator.group_body(&self, FunctionInfo function, MethodGroup[] groups, sz index, String[] parameter_variables)
{
	MethodGroup group = groups[index];
	List{Row} rows;
	rows.init(self.allocator);
	defer rows.free();
	sz current = index;
	bool ambiguous = false;
	// Each group is tried once, as the next group is always less specific.
	for (sz turn = 0; turn < groups.len; turn++)
	{
		foreach (method : groups[current].methods) rows.push(self.method_row(method, parameter_variables)!);
		sz next;
		if (!self.next_group(groups, current, &next, &ambiguous)) break;
		current = next;
	}
	Fact[] facts = alloc::new_array(self.allocator, Fact, parameter_variables.len);
	foreach (parameter, &fact : facts) *fact = { parameter_variables[parameter], group.types[parameter], -1, {} };
	uint first = group.methods[0];
	String signature = string::tformat("%s%s", function.name, self.types_text(group.types));
	bool computing = self.memory.performs(function.function);
	self.owners.push(function.function);
	bool saved_computing = self.computing;
	Term* saved_failure = self.failure;
	defer
	{
		self.owners.remove_last();
		self.computing = saved_computing;
		self.failure = saved_failure;
	}
	self.computing = computing;
	self.failure = computing ? self.no_match_term(first, signature, parameter_variables) : null;
	Term* body = self.compile(rows.array_view(), facts)!;
	if (!body)
	{
		if (operator_named(function.name) != NONE)
		{
			self.fail(first, string::tformat("the arms of %s can all fail, and a method of an operator cannot perform "
				"NoMatch; add an arm or a method that takes every argument", signature))!;
		}
		self.note(function.function, { NO_MATCH_OPERATION }, MAY_NO_MATCH);
		return RETRY~;
	}
	foreach (method : group.methods)
	{
		if (!self.reached.contains(method))
		{
			self.fail(method, "this method never runs: the methods above it with the same parameter types "
				"take every argument it takes")!;
		}
	}
	for (usz parameter = parameter_variables.len; parameter > 0; parameter--)
	{
		body = abstract_over(self.allocator, parameter_variables[parameter - 1], body);
	}
	return body;
}

// The operand types for which the machine computes `operator`: I64 and F64,
// I64 only for `mod`; = and < compare two texts too.
fn TypeIndex[] built_in_operand_types(SourceOperator operator, uint arity)
{
	static TypeIndex[3] machine_types = { I64_TYPE, F64_TYPE, TEXT_TYPE };
	if (arity == 2 && operator == REMAINDER) return machine_types[:1];
	if (arity == 2 && (operator == EQUAL || operator == LESS)) return machine_types[..];
	return machine_types[:2];
}

// The built-in method of an operator for two operands of `type`:
// λa.λb.(op a b); for minus before one operand, λa.(- 0 a) or λa.(* -1.0 a).
fn Term* Translator.operation_method_body(&self, SourceOperator operator, uint arity, TypeIndex type)
{
	Allocator allocator = self.allocator;
	if (arity == 1) return abstraction(allocator, negation_of(allocator, bound_variable(allocator, 0), type));
	return abstraction(allocator, abstraction(allocator,
		operation_term(allocator, machine_operation(operator), bound_variable(allocator, 1), bound_variable(allocator, 0))));
}

// `-operand` for a number of `type`: `0 - operand` for an I64; `-1.0 * operand`
// for an F64, which keeps the sign of zero, infinities and NaN as negation does.
fn Term* negation_of(Allocator allocator, Term* operand, TypeIndex type)
{
	if (type == F64_TYPE) return operation_term(allocator, MULTIPLY, f64_term(allocator, -1.0), operand);
	return operation_term(allocator, SUBTRACT, number_term(allocator, 0), operand);
}

// The type of a value of the literal pattern or expression kind `kind`.
fn TypeIndex literal_type(SyntaxKind kind)
{
	switch (kind)
	{
		case NUMBER: return I64_TYPE;
		case DECIMAL: return F64_TYPE;
		case TEXT_LITERAL: return TEXT_TYPE;
		default: unreachable("not a literal");
	}
}

fn Term* Translator.literal_term(&self, uint node)
{
	SyntaxNode* found = self.tree.node(node);
	switch (found.kind)
	{
		case NUMBER: return number_term(self.allocator, found.number);
		case DECIMAL: return f64_term(self.allocator, bitcast(found.number, double));
		case TEXT_LITERAL: return text_term(self.allocator, unescape_text(self.name(node)));
		default: unreachable("not a literal");
	}
}

// The type of `left op right` for + - * / mod on operands of the types given:
// the machine computes only on two numbers of one type, so one I64 operand
// makes the result an I64 (or no value), one F64 an F64; `mod` takes I64s only.
fn TypeIndex number_result(Operation operation, TypeIndex left, TypeIndex right)
{
	if (operation == REMAINDER || left == I64_TYPE || right == I64_TYPE) return I64_TYPE;
	if (left == F64_TYPE || right == F64_TYPE) return F64_TYPE;
	return ANY_TYPE;
}

// `written`: the METHOD node the machine method starts with, for the report of a run that stops; none for one the translation adds.
// Queued here and encoded into Definitions only once the effect fixpoint converges (`emit_methods`).
fn void Translator.add_method(&self, uint function, TypeIndex[] types, Term* body, uint written = uint::max, ushort[] variables = {})
{
	TypeIndex[] types_copy = alloc::new_array(self.allocator, TypeIndex, types.len);
	types_copy[..] = types[..];
	ushort[] vars_copy = {};
	if (variables.len > 0)
	{
		vars_copy = alloc::new_array(self.allocator, ushort, variables.len);
		vars_copy[..] = variables[..];
	}
	self.pending_methods.push({ function, types_copy, body, written, vars_copy });
}

// Encodes every queued method into `self.program.definitions`, called once after convergence.
fn void Translator.emit_methods(&self)
{
	foreach (pending : self.pending_methods)
	{
		@pool()
		{
			List{String} free_names;
			free_names.init(tmem);
			pending.body.collect_free_names(&free_names);
			assert(free_names.len() == 0, "The translation left the free variable %s in a method body", free_names.len() ? free_names[0] : "");
		};
		uint method = self.program.definitions.add_method(pending.function, pending.types, pending.body, pending.variables);
		if (method == self.program.method_bodies.len())
		{
			self.program.method_bodies.push(pending.body);
		}
		else
		{
			self.program.method_bodies[method] = pending.body;
		}
		List{MethodPlace}* places = &self.program.method_places;
		while (places.len() <= method) places.push({});
		if (pending.written == uint::max) continue;
		SyntaxNode* at = self.tree.node(pending.written);
		(*places)[method] = { self.tree.path_of(pending.written), at.line, at.column };
	}
}

// The function `is T`, or `as T` when `asserting`, made on first use.
fn uint Translator.type_test_function(&self, TypeIndex type, bool asserting)
{
	foreach (test : self.program.type_tests)
	{
		if (test.type == type && test.asserting == asserting) return test.function;
	}
	Definitions* definitions = &self.program.definitions;
	String name = string::tformat("%s %s", asserting ? "as" : "is", self.program.type_name(type));
	uint function = definitions.add_function(name, 1);
	Allocator allocator = self.allocator;
	if (asserting)
	{
		self.add_method(function, { type }, abstraction(allocator, bound_variable(allocator, 0)));
	}
	else
	{
		self.add_method(function, { type }, abstraction(allocator, bool_term(allocator, true)));
		if (type != ANY_TYPE) self.add_method(function, { ANY_TYPE }, abstraction(allocator, bool_term(allocator, false)));
	}
	self.program.type_tests.push({ type, asserting, function });
	return function;
}

// `is T` or `as T` of `subject`. For an instance T of a type P, the subject
// goes to `instance of P` first, as it does for a method of an instance.
fn Term* Translator.type_test_call(&self, TypeIndex type, bool asserting, Term* subject)
{
	if (asserting) self.record_site(CALL_SITE, self.type_test_function(type, asserting));
	Definitions* definitions = &self.program.definitions;
	if (definitions.is_instance(type)) subject = self.with_instance_found(definitions.types[type].generic, subject);
	return call_term(self.allocator, self.type_test_function(type, asserting), self.terms({ subject }));
}

// A Bool for a term whose value should be a Bool: the term itself when it is
// known to be one, otherwise `as Bool` of it.
fn Term* Translator.as_bool(&self, Term* term, TypeIndex known_type)
{
	if (known_type == BOOL_TYPE) return term;
	return self.type_test_call(BOOL_TYPE, true, term);
}

// [condition when_false when_true]
fn Term* Translator.branch(&self, Term* condition, Term* when_true, Term* when_false)
{
	return match_term(self.allocator, condition, self.terms({ when_false, when_true }));
}

