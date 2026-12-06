module mito;

// Plain normal-order reduction on terms, with no sharing. It is the reference
// the net machine's results are checked against. It reduces in the order of
// the machine's walk from the root: the operand a node waits for first, and
// when that is stuck, its normal form before anything else of the node. So the
// first call of a function that ends the run it reaches, with its selecting
// arguments values and outside the body of every abstraction it normalizes
// (a function nobody applied), is the one the machine's walk reaches first.

struct ReferenceReduction
{
	Term* normal_form;  // null when a limit stopped the reduction first, or a call ended it
	Term* ending_call;  // the call of a function that ends the run that ended it, its arguments in normal form
	ulong beta_steps;
	ulong methods_selected;
	ulong arguments_passed_on;   // arguments after the selecting ones, given to a method's body unreduced
	ulong instance_methods_selected;  // methods selected that have an instance such as `Box of Shape` as a parameter type
	ulong variable_methods_selected;  // methods selected that have a type variable written more than once
	ulong refused_by_variables;       // methods whose parameter types took a call's arguments, and whose type variables did not
	ulong calls_without_method;  // calls whose argument values no method accepts
	ulong ambiguous_calls;       // calls with accepting methods but no most specific one
	ulong calls_answered;        // calls that end the run answered from `answers`
}

// Substitution copies terms, so a term can grow exponentially: the reduction
// gives up after `max_beta_steps` steps or after building `max_new_terms` term nodes.
// A call selects its method from `definitions`, and the method at index i has
// the body `method_bodies[i]`. The first call of a function that ends the run
// whose selecting arguments are values ends the reduction; its arguments are
// then reduced to their normal form, where such a call is only a call without
// a method. While `answers` last, such a call is answered instead, as the run
// command answers an operation it performs (`resume_at_ending_call`): its
// arguments reach their normal form, the next answer takes its place, and the
// reduction goes on.
fn ReferenceReduction reduce_by_substitution(Allocator allocator, Term* term, ulong max_beta_steps, ulong max_new_terms,
	Definitions* definitions = null, Term*[] method_bodies = {}, Term*[] answers = {})
{
	ReferenceReducer reducer = { .allocator = allocator, .steps_left = max_beta_steps, .terms_left = max_new_terms,
		.definitions = definitions, .method_bodies = method_bodies, .answers = answers };
	Term* normal_form = reducer.normal_form(term);
	Term* ending_call = null;
	if (reducer.ending_call && !reducer.gave_up)
	{
		reducer.ending = false;
		Term* reached = reducer.ending_call;
		ending_call = reducer.keep(call_term(allocator, reached.function_index, reducer.normal_forms(reached.arguments)));
	}
	return {
		.normal_form = reducer.gave_up || reducer.ending_call ? null : normal_form,
		.ending_call = reducer.gave_up ? null : ending_call,
		.beta_steps = max_beta_steps - reducer.steps_left,
		.methods_selected = reducer.methods_selected,
		.arguments_passed_on = reducer.arguments_passed_on,
		.instance_methods_selected = reducer.instance_methods_selected,
		.variable_methods_selected = reducer.variable_methods_selected,
		.refused_by_variables = reducer.refused_by_variables,
		.calls_without_method = reducer.calls_without_method,
		.ambiguous_calls = reducer.ambiguous_calls,
		.calls_answered = reducer.answered,
	};
}

struct ReferenceReducer @private
{
	Allocator allocator;
	ulong steps_left;
	ulong terms_left;
	bool gave_up;
	Term* ending_call;  // the first call of a function that ends the run reached with its selecting arguments values
	bool ending;        // that call was just reached: every reduction returns at once
	uint bodies_entered; // abstractions whose body normal_form is reducing: nobody applied them
	Term*[] answers;     // what calls that end the run are answered with, in order
	usz answered;
	uint answering;      // the arguments of an answered call are being reduced: a call in them does not end the run
	Definitions* definitions;
	Term*[] method_bodies;
	ulong methods_selected;
	ulong arguments_passed_on;
	ulong instance_methods_selected;
	ulong variable_methods_selected;
	ulong refused_by_variables;
	ulong calls_without_method;
	ulong ambiguous_calls;
}

fn bool ReferenceReducer.stopped(&self) @inline => self.gave_up || self.ending;

fn Term*[] ReferenceReducer.normal_forms(&self, Term*[] terms)
{
	Term*[] reduced = alloc::new_array(self.allocator, Term*, terms.len);
	foreach (index, term : terms) reduced[index] = self.normal_form(term);
	return reduced;
}

// The normal forms of `terms`, the one at `first` reduced first, then the
// others in order.
fn Term*[] ReferenceReducer.normal_forms_from(&self, Term*[] terms, usz first)
{
	Term*[] reduced = alloc::new_array(self.allocator, Term*, terms.len);
	reduced[..] = terms[..];
	if (first < terms.len) reduced[first] = self.normal_form(terms[first]);
	foreach (usz index, term : terms)
	{
		if (index != first) reduced[index] = self.normal_form(term);
	}
	return reduced;
}

fn Term* ReferenceReducer.normal_form(&self, Term* term)
{
	if (self.stopped()) return term;
	Term* head = self.weak_head_normal_form(term);
	if (self.stopped()) return term;
	switch (head.kind)
	{
		case BOUND_VARIABLE:
		case FREE_VARIABLE:
		case NUMBER:
		case F64:
		case TEXT:
			return head;
		case ABSTRACTION:
			self.bodies_entered++;
			Term* body = self.normal_form(head.body);
			self.bodies_entered--;
			return self.keep(abstraction(self.allocator, body));
		case APPLICATION:
			Term* function = self.normal_form(head.function);
			Term* argument = self.normal_form(head.argument);
			return self.keep(application(self.allocator, function, argument));
		case OPERATION:
			Term* left = self.normal_form(head.left);
			Term* right = self.normal_form(head.right);
			return self.operate(head.operation, left, right);
		case CONSTRUCTOR:
			return self.keep(constructor_term(self.allocator, head.type, head.tag, self.normal_forms(head.fields)));
		case MATCH:
			Term* inspected = self.normal_form(head.inspected);
			return self.keep(match_term(self.allocator, inspected, self.normal_forms(head.arms)));
		case CALL:
			// The machine's call faces the argument it is stuck at; the others
			// come after it.
			usz selecting = self.selecting_arguments_of(head);
			usz stuck_at = selecting > 0 ? selecting - 1 : 0;
			foreach (usz index, argument : head.arguments[:stuck_at])
			{
				TypeIndex type;
				if (type_of_value_term(self.definitions, argument, &type)) continue;
				stuck_at = index;
				break;
			}
			return self.keep(call_term(self.allocator, head.function_index, self.normal_forms_from(head.arguments, stuck_at)));
		case ARRAY:
			if (head.constructed)
			{
				return self.keep(array_term(self.allocator, head.element_type, head.element_type_given, true,
					self.normal_forms(head.elements)));
			}
			usz stuck_at = 0;
			foreach (usz index, element : head.elements)
			{
				TypeIndex type;
				if (type_of_value_term(self.definitions, element, &type)
					&& (!head.element_type_given || type_is_subtype(self.definitions, type, head.element_type))) continue;
				stuck_at = index;
				break;
			}
			return self.keep(array_term(self.allocator, head.element_type, head.element_type_given, false,
				self.normal_forms_from(head.elements, stuck_at)));
		case LENGTH:
			return self.keep(length_term(self.allocator, self.normal_form(head.array)));
		case AT:
			Term* position = self.normal_form(head.position);
			Term* array = self.normal_form(head.array);
			return self.keep(at_term(self.allocator, array, position));
		case UPDATE:
			// As for a call: the machine's update faces the operand it is stuck
			// at, the index, the value or the array, and the others come after it.
			Term*[3] operands = { head.position, head.value, head.array };
			usz stuck_at = head.position.kind != NUMBER ? 0 : is_value_term(self.definitions, head.value) ? 2 : 1;
			Term*[] reduced = self.normal_forms_from(operands[..], stuck_at);
			return self.keep(update_term(self.allocator, reduced[2], reduced[0], reduced[1]));
		case TEXT_JOIN:
			usz stuck_at = 0;
			foreach (usz index, part : head.parts)
			{
				if (part.kind == TEXT || part.kind == NUMBER || part.kind == F64) continue;
				stuck_at = index;
				break;
			}
			return self.keep(text_join_term(self.allocator, self.normal_forms_from(head.parts, stuck_at)));
	}
}

// How many of a call's first arguments select its method (see `Definitions.add_function`).
fn usz ReferenceReducer.selecting_arguments_of(&self, Term* call)
{
	Definitions* definitions = self.definitions;
	if (!definitions || call.function_index >= definitions.functions.len()) return call.arguments.len;
	GenericFunction* generic = &definitions.functions[call.function_index];
	return generic.arity == call.arguments.len ? generic.selecting_arguments : call.arguments.len;
}

fn bool ReferenceReducer.ends_the_run(&self, Term* call)
{
	Definitions* definitions = self.definitions;
	if (!definitions || call.function_index >= definitions.functions.len()) return false;
	GenericFunction* generic = &definitions.functions[call.function_index];
	return generic.ends_the_run && generic.arity == call.arguments.len;
}

// The number an operation gives when both operands are numbers of one type and
// it has a result, or the Bool a comparison of two numbers or two texts gives;
// otherwise the operation on those operands.
fn Term* ReferenceReducer.operate(&self, Operation operation, Term* left, Term* right)
{
	long result;
	bool computed = false;
	if (left.kind == NUMBER && right.kind == NUMBER) computed = compute(operation, left.number, right.number, &result);
	if (left.kind == F64 && right.kind == F64) computed = compute_f64(operation, left.f64_number, right.f64_number, &result);
	if (left.kind == TEXT && right.kind == TEXT && is_comparison(operation))
	{
		int order = compare_texts(left.text, right.text);
		return self.keep(bool_term(self.allocator, operation == EQUAL ? order == 0 : order < 0));
	}
	if (!computed) return self.keep(operation_term(self.allocator, operation, left, right));
	if (is_comparison(operation)) return self.keep(bool_term(self.allocator, result == 1));
	if (left.kind == F64) return self.keep(f64_term(self.allocator, bitcast(result, double)));
	return self.keep(number_term(self.allocator, result));
}

// Reduces at the head only, and not under an abstraction or inside a
// constructor. An operation needs its first operand as a number, or as a text
// for a comparison, and then its second; a match needs the value it
// inspects, and then becomes its arm applied to the constructor's fields. A
// call needs the selecting arguments as values, left to right, and then becomes
// its method's body applied to all arguments, or ends the run when its function
// does. An array needs each element as a
// value of its element type, left to right, and a join each part as a text or
// a number. A length needs the array or the text; an at needs the index as an
// I64 first, then the array, and becomes the element; an update needs the
// index, then the value, then the array (`ReferenceReducer.update`).
fn Term* ReferenceReducer.weak_head_normal_form(&self, Term* term)
{
	while (!self.stopped())
	{
		switch (term.kind)
		{
			case OPERATION:
				Term* left = self.weak_head_normal_form(term.left);
				bool taken = left.kind == NUMBER || left.kind == F64 || (left.kind == TEXT && is_comparison(term.operation));
				if (!taken) return self.keep(operation_term(self.allocator, term.operation, left, term.right));
				return self.operate(term.operation, left, self.weak_head_normal_form(term.right));
			case MATCH:
				Term* inspected = self.weak_head_normal_form(term.inspected);
				if (inspected.kind != CONSTRUCTOR || inspected.tag >= term.arms.len)
				{
					return self.keep(match_term(self.allocator, inspected, term.arms));
				}
				term = term.arms[inspected.tag];
				foreach (field : inspected.fields) term = self.keep(application(self.allocator, term, field));
			case CALL:
				// The selecting arguments are reduced, in order, until their types
				// show; the others go to the method's body as they are.
				Term*[] arguments = alloc::new_array(self.allocator, Term*, term.arguments.len);
				TypeIndex[] types = alloc::new_array(self.allocator, TypeIndex, term.arguments.len);
				arguments[..] = term.arguments[..];
				types[..] = ANY_TYPE;
				usz selecting = self.selecting_arguments_of(term);
				bool all_values = true;
				foreach (index, &argument : arguments[:selecting])
				{
					*argument = self.weak_head_normal_form(*argument);
					if (self.stopped() || !type_of_value_term(self.definitions, *argument, &types[index]))
					{
						all_values = false;
						break;
					}
				}
				if (all_values && !self.ending_call && self.answering == 0 && self.bodies_entered == 0 && self.ends_the_run(term))
				{
					if (self.answered < self.answers.len)
					{
						// As the machine's run command does: the call's arguments reach
						// their normal form, then the answer takes the call's place.
						self.answering++;
						self.normal_forms(arguments);
						self.answering--;
						if (self.stopped()) return term;
						term = self.answers[self.answered++];
						continue;
					}
					self.ending_call = self.keep(call_term(self.allocator, term.function_index, arguments));
					self.ending = true;
					return self.ending_call;
				}
				uint method;
				if (!all_values || !self.select_method(term.function_index, types, &method))
				{
					return self.keep(call_term(self.allocator, term.function_index, arguments));
				}
				self.methods_selected++;
				self.arguments_passed_on += arguments.len - selecting;
				foreach (parameter : self.definitions.parameters_of(method))
				{
					if (!self.definitions.is_instance(parameter)) continue;
					self.instance_methods_selected++;
					break;
				}
				if (self.definitions.variables_of(method).len > 0) self.variable_methods_selected++;
				term = self.method_bodies[method];
				foreach (argument : arguments) term = self.keep(application(self.allocator, term, argument));
			case ARRAY:
				return self.construct_array(term);
			case TEXT_JOIN:
				return self.join_text(term);
			case LENGTH:
				Term* array = self.weak_head_normal_form(term.array);
				if (array.kind == ARRAY && array.constructed) return self.keep(number_term(self.allocator, array.elements.len));
				if (array.kind == TEXT) return self.keep(number_term(self.allocator, characters_in(array.text)));
				return self.keep(length_term(self.allocator, array));
			case AT:
				Term* position = self.weak_head_normal_form(term.position);
				if (position.kind != NUMBER) return self.keep(at_term(self.allocator, term.array, position));
				Term* array = self.weak_head_normal_form(term.array);
				if (array.kind != ARRAY || !array.constructed || position.number < 0 || position.number >= array.elements.len)
				{
					return self.keep(at_term(self.allocator, array, position));
				}
				term = array.elements[position.number];
			case UPDATE:
				return self.update(term);
			case APPLICATION:
				Term* function = self.weak_head_normal_form(term.function);
				if (function.kind != ABSTRACTION || !self.spend_step())
				{
					return function == term.function ? term : self.keep(application(self.allocator, function, term.argument));
				}
				term = self.substitute(function.body, 0, term.argument);
			default:
				return term;
		}
	}
	return term;
}

// The array once every element, left to right, is a value of its element type;
// otherwise the array with its elements reduced up to the first that is not.
fn Term* ReferenceReducer.construct_array(&self, Term* term)
{
	if (term.constructed) return term;
	Term*[] elements = alloc::new_array(self.allocator, Term*, term.elements.len);
	TypeIndex[] types = alloc::new_array(self.allocator, TypeIndex, term.elements.len);
	elements[..] = term.elements[..];
	foreach (index, &element : elements)
	{
		*element = self.weak_head_normal_form(*element);
		bool fits = type_of_value_term(self.definitions, *element, &types[index])
			&& (!term.element_type_given || type_is_subtype(self.definitions, types[index], term.element_type));
		if (!fits || self.stopped()) return self.keep(array_term(self.allocator, term.element_type, term.element_type_given, false, elements));
	}
	TypeIndex element_type = term.element_type_given ? term.element_type : most_specific_shared_type(self.definitions, types);
	return self.keep(array_term(self.allocator, element_type, true, true, elements));
}

// The array once the index is an I64, then the value a value, then the array
// one with an element at the index, each reduced in that order: a copy of the
// array with the value at the index, whose element type is the most specific
// type the array's element type and the value's type share. Otherwise the
// update with its operands reduced up to the first that is not so.
fn Term* ReferenceReducer.update(&self, Term* term)
{
	Term* position = self.weak_head_normal_form(term.position);
	if (self.stopped() || position.kind != NUMBER) return self.keep(update_term(self.allocator, term.array, position, term.value));
	Term* value = self.weak_head_normal_form(term.value);
	TypeIndex[2] types;
	if (self.stopped() || !type_of_value_term(self.definitions, value, &types[1]))
	{
		return self.keep(update_term(self.allocator, term.array, position, value));
	}
	Term* array = self.weak_head_normal_form(term.array);
	if (self.stopped() || array.kind != ARRAY || !array.constructed || position.number < 0 || position.number >= array.elements.len)
	{
		return self.keep(update_term(self.allocator, array, position, value));
	}
	types[0] = array.element_type;
	Term*[] elements = alloc::new_array(self.allocator, Term*, array.elements.len);
	elements[..] = array.elements[..];
	elements[position.number] = value;
	return self.keep(array_term(self.allocator, most_specific_shared_type(self.definitions, types[..]), true, true, elements));
}

// Whether `term` is a value, of a type: what an update takes as its value.
fn bool is_value_term(Definitions* definitions, Term* term) @private
{
	TypeIndex type;
	return type_of_value_term(definitions, term, &type);
}

// The text of the parts once every part, left to right, is a text or a number,
// a number written as `append_number_text` writes it; otherwise the join with
// its parts reduced up to the first that is not.
fn Term* ReferenceReducer.join_text(&self, Term* term)
{
	Term*[] parts = alloc::new_array(self.allocator, Term*, term.parts.len);
	parts[..] = term.parts[..];
	DString joined;
	joined.init(self.allocator);
	defer joined.free();
	foreach (&part : parts)
	{
		*part = self.weak_head_normal_form(*part);
		switch ((*part).kind)
		{
			case TEXT: joined.append((*part).text);
			case NUMBER: append_number_text(&joined, false, (*part).number);
			case F64: append_number_text(&joined, true, bitcast((*part).f64_number, long));
			default: return self.keep(text_join_term(self.allocator, parts));
		}
		if (self.stopped()) return self.keep(text_join_term(self.allocator, parts));
	}
	return self.keep(text_term(self.allocator, joined.str_view()));
}

// The most specific type every one of `types` is a subtype of, found by trying
// every type in the table, apart from `common_type`, which walks up from one
// type: the type itself when all are equal, and Any when no type in the table
// is shared.
fn TypeIndex most_specific_shared_type(Definitions* definitions, TypeIndex[] types) @private
{
	if (types.len == 0) return ANY_TYPE;
	bool all_equal = true;
	foreach (type : types) all_equal = all_equal && type == types[0];
	if (all_equal) return types[0];
	uint type_count = definitions ? (uint)definitions.types.len() : BUILT_IN_TYPE_COUNT;
	for (uint candidate = 0; candidate < type_count; candidate++)
	{
		if (!is_shared_by(definitions, (TypeIndex)candidate, types)) continue;
		bool below_every_other = true;
		for (uint other = 0; other < type_count; other++)
		{
			if (is_shared_by(definitions, (TypeIndex)other, types) && !type_is_subtype(definitions, (TypeIndex)candidate, (TypeIndex)other))
			{
				below_every_other = false;
			}
		}
		if (below_every_other) return (TypeIndex)candidate;
	}
	return ANY_TYPE;
}

fn bool is_shared_by(Definitions* definitions, TypeIndex candidate, TypeIndex[] types) @private
{
	foreach (type : types)
	{
		if (!type_is_subtype(definitions, type, candidate)) return false;
	}
	return true;
}

fn bool type_of_value_term(Definitions* definitions, Term* term, TypeIndex* type) @private
{
	switch (term.kind)
	{
		case NUMBER: *type = I64_TYPE;
		case F64: *type = F64_TYPE;
		case TEXT: *type = TEXT_TYPE;
		case CONSTRUCTOR: *type = term.type;
		case ABSTRACTION: *type = FUNCTION_TYPE;
		case ARRAY:
			if (!term.constructed) return false;
			*type = array_type_by_search(definitions, term.element_type);
		default: return false;
	}
	return true;
}

// The type of an array of `element_type` by its definition: of the instances
// `Array of X` in the table whose X the element type is a subtype of, the one
// whose X is a subtype of every other's; Array when there is none. It is
// written apart from Definitions.array_type, which is kept up to date as
// instances are added, so that each checks the other.
fn TypeIndex array_type_by_search(Definitions* definitions, TypeIndex element_type) @private
{
	if (!definitions) return ARRAY_TYPE;
	TypeIndex found = ARRAY_TYPE;
	foreach (index, each : definitions.types)
	{
		if (each.generic != ARRAY_TYPE || index == ARRAY_TYPE || !definitions.is_subtype(element_type, definitions.arguments_of((TypeIndex)index)[0])) continue;
		if (found == ARRAY_TYPE || definitions.is_subtype(definitions.arguments_of((TypeIndex)index)[0], definitions.arguments_of(found)[0])) found = (TypeIndex)index;
	}
	return found;
}

// The method by its definition: of the methods of `function` that accept
// arguments of `types`, the one whose parameter types are subtypes of those of
// every other. It is written apart from Definitions.select_method, which walks
// the methods in another order, so that each checks the other.
fn bool ReferenceReducer.select_method(&self, uint function, TypeIndex[] types, uint* selected)
{
	Definitions* definitions = self.definitions;
	if (!definitions || function >= definitions.functions.len() || types.len != definitions.functions[function].arity)
	{
		self.calls_without_method++;
		return false;
	}
	uint accepting = 0;
	uint most_specific = 0;
	foreach (uint method, candidate : definitions.methods)
	{
		if (candidate.function != function) continue;
		if (parameters_are_supertypes(definitions, method, types) && !takes_arguments(definitions, method, types)) self.refused_by_variables++;
		if (!takes_arguments(definitions, method, types)) continue;
		accepting++;
		bool is_most_specific = true;
		foreach (uint other, rival : definitions.methods)
		{
			if (rival.function != function || !takes_arguments(definitions, other, types)) continue;
			if (!parameters_are_supertypes(definitions, other, definitions.parameters_of(method))
				|| !definitions.type_variables_implied(definitions.parameters_of(method), definitions.variables_of(method),
					definitions.variables_of(other)))
			{
				is_most_specific = false;
			}
		}
		if (!is_most_specific) continue;
		most_specific++;
		*selected = method;
	}
	if (accepting == 0) self.calls_without_method++;
	if (accepting > 0 && most_specific != 1) self.ambiguous_calls++;
	return most_specific == 1;
}

// Whether `method` takes arguments of `types`: its parameter types are their
// supertypes, and they meet its type variables.
fn bool takes_arguments(Definitions* definitions, uint method, TypeIndex[] types) @private
{
	return parameters_are_supertypes(definitions, method, types)
		&& definitions.type_variables_hold(types, definitions.variables_of(method));
}

// Whether each parameter type of `method` is a supertype of the type at the same place in `types`.
fn bool parameters_are_supertypes(Definitions* definitions, uint method, TypeIndex[] types) @private
{
	foreach (index, parameter : definitions.parameters_of(method))
	{
		if (!definitions.is_subtype(types[index], parameter)) return false;
	}
	return true;
}

fn bool ReferenceReducer.spend_step(&self)
{
	if (self.gave_up || self.steps_left == 0)
	{
		self.gave_up = true;
		return false;
	}
	self.steps_left--;
	return true;
}

// Counts one newly built term node against the limit.
fn Term* ReferenceReducer.keep(&self, Term* built)
{
	if (self.terms_left == 0) { self.gave_up = true; } else { self.terms_left--; }
	return built;
}

fn Term*[] ReferenceReducer.substitute_in_all(&self, Term*[] terms, uint depth, Term* argument)
{
	Term*[] substituted = alloc::new_array(self.allocator, Term*, terms.len);
	foreach (index, term : terms) substituted[index] = self.substitute(term, depth, argument);
	return substituted;
}

// `body` with the variable of index `depth` replaced by `argument` and the
// binder that bound it removed.
fn Term* ReferenceReducer.substitute(&self, Term* body, uint depth, Term* argument)
{
	if (self.gave_up) return body;
	switch (body.kind)
	{
		case FREE_VARIABLE:
		case NUMBER:
		case F64:
		case TEXT:
			return body;
		case BOUND_VARIABLE:
			if (body.index == depth) return self.shift(argument, depth, 0);
			return body.index > depth ? self.keep(bound_variable(self.allocator, body.index - 1)) : body;
		case ABSTRACTION:
			return self.keep(abstraction(self.allocator, self.substitute(body.body, depth + 1, argument)));
		case APPLICATION:
			return self.keep(application(self.allocator,
				self.substitute(body.function, depth, argument),
				self.substitute(body.argument, depth, argument)));
		case OPERATION:
			return self.keep(operation_term(self.allocator, body.operation,
				self.substitute(body.left, depth, argument),
				self.substitute(body.right, depth, argument)));
		case CONSTRUCTOR:
			return self.keep(constructor_term(self.allocator, body.type, body.tag, self.substitute_in_all(body.fields, depth, argument)));
		case MATCH:
			return self.keep(match_term(self.allocator, self.substitute(body.inspected, depth, argument),
				self.substitute_in_all(body.arms, depth, argument)));
		case CALL:
			return self.keep(call_term(self.allocator, body.function_index, self.substitute_in_all(body.arguments, depth, argument)));
		case ARRAY:
			return self.keep(array_term(self.allocator, body.element_type, body.element_type_given, body.constructed,
				self.substitute_in_all(body.elements, depth, argument)));
		case LENGTH:
			return self.keep(length_term(self.allocator, self.substitute(body.array, depth, argument)));
		case AT:
			return self.keep(at_term(self.allocator, self.substitute(body.array, depth, argument),
				self.substitute(body.position, depth, argument)));
		case UPDATE:
			return self.keep(update_term(self.allocator, self.substitute(body.array, depth, argument),
				self.substitute(body.position, depth, argument), self.substitute(body.value, depth, argument)));
		case TEXT_JOIN:
			return self.keep(text_join_term(self.allocator, self.substitute_in_all(body.parts, depth, argument)));
	}
}

fn Term*[] ReferenceReducer.shift_all(&self, Term*[] terms, uint by, uint inside)
{
	Term*[] shifted = alloc::new_array(self.allocator, Term*, terms.len);
	foreach (index, term : terms) shifted[index] = self.shift(term, by, inside);
	return shifted;
}

// `term` moved under `by` more binders: its variables that point outside it grow by `by`.
fn Term* ReferenceReducer.shift(&self, Term* term, uint by, uint inside)
{
	if (by == 0 || self.gave_up) return term;
	switch (term.kind)
	{
		case FREE_VARIABLE:
		case NUMBER:
		case F64:
		case TEXT:
			return term;
		case BOUND_VARIABLE:
			return term.index >= inside ? self.keep(bound_variable(self.allocator, term.index + by)) : term;
		case ABSTRACTION:
			return self.keep(abstraction(self.allocator, self.shift(term.body, by, inside + 1)));
		case APPLICATION:
			return self.keep(application(self.allocator,
				self.shift(term.function, by, inside),
				self.shift(term.argument, by, inside)));
		case OPERATION:
			return self.keep(operation_term(self.allocator, term.operation,
				self.shift(term.left, by, inside), self.shift(term.right, by, inside)));
		case CONSTRUCTOR:
			return self.keep(constructor_term(self.allocator, term.type, term.tag, self.shift_all(term.fields, by, inside)));
		case MATCH:
			return self.keep(match_term(self.allocator, self.shift(term.inspected, by, inside),
				self.shift_all(term.arms, by, inside)));
		case CALL:
			return self.keep(call_term(self.allocator, term.function_index, self.shift_all(term.arguments, by, inside)));
		case ARRAY:
			return self.keep(array_term(self.allocator, term.element_type, term.element_type_given, term.constructed,
				self.shift_all(term.elements, by, inside)));
		case LENGTH:
			return self.keep(length_term(self.allocator, self.shift(term.array, by, inside)));
		case AT:
			return self.keep(at_term(self.allocator, self.shift(term.array, by, inside), self.shift(term.position, by, inside)));
		case UPDATE:
			return self.keep(update_term(self.allocator, self.shift(term.array, by, inside), self.shift(term.position, by, inside),
				self.shift(term.value, by, inside)));
		case TEXT_JOIN:
			return self.keep(text_join_term(self.allocator, self.shift_all(term.parts, by, inside)));
	}
}
