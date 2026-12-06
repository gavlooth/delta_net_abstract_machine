module mito;
import std::collections::list;

// ---- Handlers

// The operations a handler's arms take whatever their arguments: those with
// an arm whose patterns are names and `_` without types.
fn List{uint} Translator.handled_operations(&self, uint node)
{
	List{uint} handled;
	handled.init(self.allocator);
	foreach (arm : self.tree.children_of(node)[1..])
	{
		if (self.kind(arm) != OPERATION_ARM) continue;
		uint pattern = self.tree.child(arm, 0);
		uint[] fields = self.tree.children_of(pattern)[1..];
		bool takes_all = true;
		foreach (field : fields)
		{
			SyntaxKind kind = self.kind(field);
			takes_all = takes_all && (kind == NAME_PATTERN || kind == WILDCARD) && self.tree.node(field).child_count == 0;
		}
		if (!takes_all) continue;
		if (try operation = self.find_operation(pattern, fields.len)) handled.push(operation);
	}
	return handled;
}

// `handle expression [with state := initial]: arms end`: a call of a generic
// function of its own, made here, with the environment of its arms, the first
// state and the computation of the expression.
fn Term*? Translator.translate_handle(&self, uint node)
{
	Allocator allocator = self.allocator;
	uint owner = HANDLER_OWNER | node;
	bool computing = self.memory.performs(owner);
	if (computing) self.performs_at(node, self.memory.known_operations(owner), PERFORMING_CALL)!;
	uint[] children = self.tree.children_of(node);
	uint state_node = children.len > 1 && self.kind(children[1]) == HANDLER_STATE ? children[1] : 0;
	uint[] arms = children[state_node ? 2 : 1..];
	// The handled expression is computed where the handler is, as a computation.
	self.owners.push(HANDLED_OWNER | node);
	Term*? handled = self.computation(children[0]);
	self.owners.remove_last();
	Term* computation = handled!;
	List{uint} taken = self.handled_operations(node);
	defer taken.free();
	List{uint} escaping;
	escaping.init(allocator);
	defer escaping.free();
	// A copy: noting operations of other owners can move the lists the memory keeps.
	uint[] found = self.memory.found_operations(HANDLED_OWNER | node);
	uint[] reaching = alloc::new_array(allocator, uint, found.len);
	reaching[..] = found[..];
	foreach (operation : reaching)
	{
		if (!taken.contains(operation)) escaping.push(operation);
	}
	self.note(owner, escaping.array_view(), PERFORMING_CALL);
	Term* initial = state_node ? self.translate(self.tree.child(state_node, 0))! : number_term(allocator, 0);
	self.computation_runtime();
	Program* program = self.program;
	bool stateful = state_node != 0;
	uint function = program.definitions.add_function("handle", stateful ? 3 : 2);
	String environment = self.fresh_variable();
	String state = self.fresh_variable();
	String given = self.fresh_variable();
	String value = self.fresh_variable();
	String site = self.fresh_variable();
	String request = self.fresh_variable();
	String continuation = self.fresh_variable();
	HandlerContext context = { node, function, environment, state, continuation, stateful, true };
	self.owners.push(owner);
	defer self.owners.remove_last();
	bool saved_computing = self.computing;
	Term* saved_failure = self.failure;
	defer
	{
		self.computing = saved_computing;
		self.failure = saved_failure;
	}
	self.computing = computing;
	sz scope_length = self.scope.len();
	defer while (self.scope.len() > scope_length) self.scope.remove_last();
	if (state_node) self.scope.push({ self.name(state_node), state, ANY_TYPE });
	// Done(value): the return arm, or the value itself.
	Term* done_arm;
	uint return_arm = 0;
	foreach (arm : arms)
	{
		if (self.kind(arm) != RETURN_ARM) continue;
		if (return_arm) self.fail(arm, "a handler has one return arm")!;
		return_arm = arm;
	}
	if (return_arm)
	{
		List{String} names;
		names.init(allocator);
		defer names.free();
		uint pattern = self.tree.child(return_arm, 0);
		self.check_pattern(pattern, &names)!;
		Row[] rows = alloc::new_array(allocator, Row, 1);
		rows[0] = { .tests = alloc::new_array(allocator, PatternTest, 1), .body = self.tree.child(return_arm, 1), .origin = return_arm };
		rows[0].tests[0] = { value, pattern };
		self.failure = computing ? self.no_match_term(return_arm, "the return arm of this handler", { value }) : null;
		context.in_operation_arm = false;
		self.handlers.push(context);
		Term*? compiled = self.compile(rows, self.with_fact({}, { value, ANY_TYPE, -1, {} }));
		self.handlers.remove_last();
		if (catch error = compiled) return self.handler_fault(error);
		done_arm = compiled;
		if (!done_arm)
		{
			self.note(owner, { NO_MATCH_OPERATION }, MAY_NO_MATCH);
			return RETRY~;
		}
	}
	else
	{
		done_arm = computing ? self.done(self.variable(value)) : self.variable(value);
	}
	// Performed(site, request, continuation): one match on the request, with an
	// arm per operation that can reach the handler (below): the handler's arms
	// for it, which pass the request on when none matches, or the request passed on.
	TypeIndex forward_type = self.added_continuation_type(stateful ? 3 : 2);
	Term*[] forward_fields = stateful
		? self.terms({ self.variable(environment), self.variable(state), self.variable(continuation) })
		: self.terms({ self.variable(environment), self.variable(continuation) });
	Term* forward_continuation = constructor_term(allocator, forward_type, 0, forward_fields);
	TypeIndex request_type = self.request_type();
	List{uint} arm_operations;
	arm_operations.init(allocator);
	defer arm_operations.free();
	foreach (arm : arms)
	{
		if (self.kind(arm) != OPERATION_ARM) continue;
		List{String} names;
		names.init(allocator);
		defer names.free();
		uint pattern = self.tree.child(arm, 0);
		self.check_pattern(pattern, &names)!;
		arm_operations.push(self.find_operation(pattern, self.pattern_fields(pattern).len)!);
	}
	// The request's tag is its operation's index. Arms go up to the highest
	// operation the handler names or the handled expression performs, as no
	// other request reaches it; the prelude's operations come after the
	// program's (`Translator.declare_types`), so a handler of the program's
	// own effects pays nothing for them.
	usz arm_count = 1;
	foreach (operation : reaching) arm_count = max(arm_count, (usz)operation + 1);
	foreach (operation : arm_operations) arm_count = max(arm_count, (usz)operation + 1);
	Term*[] request_arms = alloc::new_array(allocator, Term*, (sz)arm_count);
	context.in_operation_arm = true;
	self.handlers.push(context);
	defer self.handlers.remove_last();
	foreach (operation, info : program.operations.array_view()[:arm_count])
	{
		String[] fields = alloc::new_array(allocator, String, info.arity);
		Term*[] values = alloc::new_array(allocator, Term*, info.arity);
		Fact[] facts = alloc::new_array(allocator, Fact, info.arity);
		foreach (index, &field : fields)
		{
			*field = self.fresh_variable();
			values[index] = self.variable(*field);
			facts[index] = { *field, ANY_TYPE, -1, {} };
		}
		Term* passed_on = constructor_term(allocator, program.computation_type, PERFORMED_TAG, self.terms({ self.variable(site),
			constructor_term(allocator, request_type, (ushort)operation, values), forward_continuation }));
		List{Row} rows;
		rows.init(allocator);
		defer rows.free();
		uint taking = 0;
		foreach (arm : arms)
		{
			if (self.kind(arm) != OPERATION_ARM) continue;
			if (arm_operations[taking++] != operation) continue;
			uint[] patterns = self.pattern_fields(self.tree.child(arm, 0));
			Row row = { .tests = alloc::new_array(allocator, PatternTest, patterns.len), .body = self.tree.child(arm, 1), .origin = arm };
			foreach (index, pattern : patterns) row.tests[index] = { fields[index], pattern };
			rows.push(row);
		}
		// An operation the handled expression never performs gets the smallest
		// arm, a number, as every call of the handler copies the arms and erases
		// those not taken; it is never taken, so it takes no fields.
		if (rows.len() == 0 && !contains_operation(reaching, (uint)operation))
		{
			request_arms[operation] = number_term(allocator, 0);
			continue;
		}
		Term* request_arm = passed_on;
		if (rows.len() > 0)
		{
			self.failure = passed_on;
			Term*? compiled = self.compile(rows.array_view(), facts);
			if (catch error = compiled) return self.handler_fault(error);
			request_arm = compiled;
			// A field the arm leaves unused is reduced first: the machine
			// would otherwise keep, until the end, the replicators that bring
			// the field's value in (see test/effects_test.c3).
			foreach_r (field : fields)
			{
				if (!request_arm.has_free_variable(field)) request_arm = self.forced(self.variable(field), request_arm);
			}
		}
		foreach_r (field : fields) request_arm = abstract_over(allocator, field, request_arm);
		request_arms[operation] = request_arm;
	}
	Term* performed_arm = match_term(allocator, self.variable(request), request_arms);
	foreach (arm : arms)
	{
		if (self.kind(arm) == OPERATION_ARM && !self.reached.contains(arm))
		{
			self.fail(arm, "this arm never runs: the arms above it take every request it takes")!;
		}
	}
	if (!computing && self.memory.found_operations(owner).len > 0) return RETRY~;
	// continue(Forward(environment, state, continuation), x): the handler around continue(continuation, x).
	String forwarded = self.fresh_variable();
	String resumed = self.fresh_variable();
	Term* forward_body = self.handler_call(context, self.variable(state),
		call_term(allocator, program.continue_function, self.terms({ self.variable(continuation), self.variable(resumed) })));
	forward_body = abstract_over(allocator, continuation, forward_body);
	if (stateful) forward_body = abstract_over(allocator, state, forward_body);
	forward_body = abstract_over(allocator, environment, forward_body);
	forward_body = match_term(allocator, self.variable(forwarded), self.terms({ forward_body }));
	self.add_method(program.continue_function, { forward_type, ANY_TYPE },
		abstract_over(allocator, forwarded, abstract_over(allocator, resumed, forward_body)));
	// The body: λenvironment.λstate.λgiven.[environment (λfields...[given (λvalue.done) (λsite.λrequest.λcontinuation.performed)])]
	Term* performed_lambda = abstract_over(allocator, site, abstract_over(allocator, request,
		abstract_over(allocator, continuation, performed_arm)));
	Term* body = match_term(allocator, self.variable(given), self.terms({ abstract_over(allocator, value, done_arm), performed_lambda }));
	List{String} names;
	names.init(allocator);
	defer names.free();
	body.collect_free_names(&names);
	List{String} fields;
	fields.init(allocator);
	defer fields.free();
	foreach (name : names)
	{
		if (name != environment && name != state && name != given && !fields.contains(name)) fields.push(name);
	}
	TypeIndex environment_type = self.added_continuation_type((uint)fields.len());
	foreach_r (field : fields) body = abstract_over(allocator, field, body);
	body = match_term(allocator, self.variable(environment), self.terms({ body }));
	body = abstract_over(allocator, given, body);
	if (stateful) body = abstract_over(allocator, state, body);
	body = abstract_over(allocator, environment, body);
	if (stateful)
	{
		self.add_method(function, { ANY_TYPE, ANY_TYPE, program.computation_type }, body);
	}
	else
	{
		self.add_method(function, { ANY_TYPE, program.computation_type }, body);
	}
	Term*[] captured = alloc::new_array(allocator, Term*, fields.len());
	foreach (index, field : fields) captured[index] = self.variable(field);
	Term* result = self.handler_call(context, initial, computation, constructor_term(allocator, environment_type, 0, captured));
	// The handler gives a computation; code of the strict form around it takes its value.
	if (computing && self.owners.len() > 1 && self.is_strict(self.owners[self.owners.len() - 2])) result = self.unlifted(result);
	return result;
}

// A call of the handler's function: with `environment` or the environment's
// variable, the state when the handler has one, and the computation.
fn Term* Translator.handler_call(&self, HandlerContext context, Term* state, Term* computation, Term* environment = null)
{
	if (!environment) environment = self.variable(context.environment);
	if (context.stateful) return call_term(self.allocator, context.function, self.terms({ environment, state, computation }));
	return call_term(self.allocator, context.function, self.terms({ environment, computation }));
}

// The fault of a part of a handler's body; PERFORMS from it means the handler
// must be translated as performing, which the next attempt does.
fn Term*? Translator.handler_fault(&self, fault error)
{
	if (error == PERFORMS) return RETRY~;
	return error~;
}

fn bool contains_operation(uint[] operations, uint operation) @private
{
	foreach (each : operations)
	{
		if (each == operation) return true;
	}
	return false;
}

// `resume(value)` or `resumeWithState(value, state)` in an operation's arm: the
// handler around the rest of the handled computation.
fn Term*? Translator.translate_resume(&self, uint node, String name, Term*[] arguments)
{
	if (self.handlers.len() == 0) self.fail(node, string::tformat("`%s` is used in an operation's arm of a handler", name))!;
	HandlerContext context = self.handlers[self.handlers.len() - 1];
	if (!context.in_operation_arm) self.fail(node, string::tformat("`%s` is used in an operation's arm, not in the return arm", name))!;
	bool with_state = name == "resumeWithState";
	if (with_state && !context.stateful)
	{
		self.fail(node, "`resumeWithState` is for a handler with a state: `handle ... with state := first:`")!;
	}
	uint wanted = with_state ? 2 : 1;
	if (arguments.len != wanted)
	{
		self.fail(node, string::tformat("`%s` takes %d argument%s", name, wanted, wanted == 1 ? "" : "s"))!;
	}
	uint owner = HANDLER_OWNER | context.node;
	if (self.memory.performs(owner)) self.performs_at(node, self.memory.known_operations(owner), PERFORMING_CALL)!;
	Allocator allocator = self.allocator;
	Term* state = with_state ? arguments[1] : self.variable(context.state);
	Term* rest = call_term(self.allocator, self.program.continue_function, self.terms({ self.variable(context.continuation), arguments[0] }));
	Term* result = self.handler_call(context, state, rest);
	if (self.memory.performs(owner) && self.strict_now()) result = self.unlifted(result);
	return result;
}

// ---- NoMatch and TypeError

// Whether `term` is NoMatch.noMatch as no_match_term makes it: a Performed of
// it, or in the strict form a call of `unhandled operation` with it.
fn bool Translator.is_no_match(&self, Term* term)
{
	Term* request;
	if (self.is_performed_here(term))
	{
		request = term.fields[1];
	}
	else if (term.kind == CALL && self.program.computation_type != 0 && term.function_index == self.program.unhandled_function)
	{
		request = term.arguments[1];
	}
	else
	{
		return false;
	}
	ConstructorInfo* constructor = self.operation_constructor(NO_MATCH_OPERATION);
	return request.kind == CONSTRUCTOR && request.type == constructor.type && request.tag == constructor.tag;
}

// Performed(site, NoMatch.noMatch(Array(values)), Returned), for `what` at `node`.
fn Term* Translator.no_match_term(&self, uint node, String what, String[] variables)
{
	Allocator allocator = self.allocator;
	Term*[] values = alloc::new_array(allocator, Term*, variables.len);
	foreach (index, variable : variables) values[index] = self.variable(variable);
	Term* array = array_term(allocator, ANY_TYPE, true, values.len == 0, values);
	ConstructorInfo* constructor = self.operation_constructor(NO_MATCH_OPERATION);
	Term* request = constructor_term(allocator, constructor.type, constructor.tag, self.terms({ array }));
	return self.performed(self.add_site(NO_MATCH_HERE, node, what), request, self.returned());
}

// The computation Done(value) when the variable `value` holds a `type`,
// otherwise TypeError.typeError(value) performed at `node`.
fn Term* Translator.checked(&self, uint node, String what, String value, TypeIndex type)
{
	Allocator allocator = self.allocator;
	ConstructorInfo* constructor = self.operation_constructor(TYPE_ERROR_OPERATION);
	Term* request = constructor_term(allocator, constructor.type, constructor.tag, self.terms({ self.variable(value) }));
	uint site = self.add_site(TYPE_ERROR_HERE, node, string::tformat("%s must be a value of type %s", what,
		self.program.type_name(type)));
	return self.branch(self.type_test_call(type, false, self.variable(value)), self.embedded(self.done(self.variable(value))),
		self.performed(site, request, self.returned()));
}

// ---- Outcomes

// Writes the value a reduction gave, as print_value does; with `plain_text`,
// a result that is a text is written as its characters, without quotes or
// escapes. Returns false when it is not a value. An operation no handler took
// never reaches the result: it ends the run (`report_ending_call`).
fn bool Program.print_result(&self, DString* out, Term* value, bool plain_text = false)
{
	if (plain_text && value.kind == TEXT)
	{
		out.append(value.text);
		return true;
	}
	return self.print_value(out, value);
}

// The error of a run that ended at a call of `unhandled operation`, read back
// by `readback_result`: the operation no handler took. Returns false for any
// other term.
fn bool Program.report_ending_call(&self, DString* out, Term* call)
{
	if (call.kind != CALL || self.computation_type == 0 || call.function_index != self.unhandled_function) return false;
	return self.append_unhandled(out, call.arguments[0], call.arguments[1]);
}

// The error of the request `request`, made at the site numbered `site_term`,
// which no handler took: an operation, NoMatch or TypeError. Returns false
// when they are not a site and a request.
fn bool Program.append_unhandled(&self, DString* out, Term* site_term, Term* request)
{
	if (site_term.kind != NUMBER || site_term.number < 0 || site_term.number >= self.sites.len()) return false;
	EffectSite site = self.sites[(sz)site_term.number];
	if (request.kind != CONSTRUCTOR || request.fields.len != self.constructor_of(request.type, request.tag).field_count) return false;
	// The prelude's spread performs Spread.choose; its place in the prelude says nothing.
	if (site.path == PRELUDE_PATH && self.constructor_of(request.type, request.tag).name == "Spread.choose")
	{
		out.append("a spread was reached outside any gather: Spread.choose() was performed, and no handler takes it");
		return true;
	}
	if (site.path.len > 0) out.appendf("%s: ", site.path);
	out.appendf("line %d, column %d: ", site.line, site.column);
	// A failure of the outside world, which the run command performed at the place of the operation of Files.
	uint failure = request.tag;
	if (request.type == self.request_type && (failure == self.outside.cannot_read || failure == self.outside.cannot_write)
		&& request.fields[1].kind == TEXT)
	{
		out.append("the file ");
		if (!self.print_value(out, request.fields[0])) return false;
		out.appendf(" cannot be %s (%s): %s was performed, and no handler takes it", failure == self.outside.cannot_read ? "read" : "written",
			request.fields[1].text, self.constructor_of(request.type, request.tag).name);
		return true;
	}
	switch (site.kind)
	{
		case PERFORMED_HERE:
			out.appendf("%s(", self.constructor_of(request.type, request.tag).name);
			foreach (index, field : request.fields)
			{
				if (index > 0) out.append(", ");
				if (!self.print_value(out, field)) return false;
			}
			out.append(") was performed, and no handler takes it");
		case NO_MATCH_HERE:
			out.appendf("no arm of %s takes (", site.what);
			Term* array = request.fields[0];
			if (array.kind != ARRAY) return false;
			foreach (index, element : array.elements)
			{
				if (index > 0) out.append(", ");
				if (!self.print_value(out, element)) return false;
			}
			out.append(")");
		case TYPE_ERROR_HERE:
			out.appendf("%s, and is ", site.what);
			if (!self.print_value(out, request.fields[0])) return false;
	}
	return true;
}
