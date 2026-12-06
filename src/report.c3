module mito;
import std::collections::list;

// The report of a run that ends without a value. The reduction stops at nodes
// no rule takes: a call no method takes, or that more than one takes with
// none more specific; an operation without a result; an `at`, a `length` or
// a `with` that cannot be done; an application of something that is not a
// function. The report finds the first such node the result waits for,
// innermost first, and says what happened in words.
//
// The machine's nodes carry no source positions, so the translation records
// what it makes where (run sites): for each place in the source where it makes
// a call, an operation, an `at`, a `length`, a `with`, a join or an
// application, what it made and the numbers and texts written as its first
// two operands. A stopped node is put back to the places that could have made
// it: the same function or operation, with the same written operands. One
// such place gives the position; a few are listed; for more, the report has
// no position. Machine methods keep the place of the first method of the
// source they are made of.

enum RunSiteKind : char
{
	CALL_SITE,       // key: the generic function, in Definitions.functions
	OPERATION_SITE,  // key: the Operation's ordinal
	AT_SITE,
	UPDATE_SITE,     // `with`
	LENGTH_SITE,
	JOIN_SITE,
	APPLY_SITE,      // arity: the arguments written, at least one
}

struct RunSite
{
	RunSiteKind kind;
	uint key;
	uint arity;
	bool swapped;  // OPERATION_SITE: the written operands are the other way around, as for `>` made into `<`
	String sign;   // OPERATION_SITE: the operator as written, NEGATION_SIGN, or empty for the machine's own
	String left;   // the first operand when it is written as a number or a text, in the test notation; empty otherwise
	String right;  // the second
	String path;
	uint line;
	uint column;
}

// Where a machine method is written: its first method of the source; line 0 for one the translation adds.
struct MethodPlace
{
	String path;
	uint line;
	uint column;
}

// The sign of an operation that a minus before one operand makes.
const String NEGATION_SIGN = "negation";
// The most places a report lists for a node that may come from several.
const usz REPORTED_PLACES = 3;
const String[*] MACHINE_SIGNS = { "+", "-", "*", "/", "mod", "=", "<" };

// ---- Recording, while translating

// Records that the translation makes a `kind` of `key` at the node being
// translated, with the operands `left` and `right` when there are.
fn void Translator.record_site(&self, RunSiteKind kind, uint key, uint arity = 0, Term* left = null, Term* right = null)
{
	if (self.current_node == 0) return;
	uint node = self.current_node - 1;
	SyntaxNode* found = self.tree.node(node);
	RunSite site = { .kind = kind, .key = key, .arity = arity, .left = written_operand(self.allocator, left),
		.right = written_operand(self.allocator, right), .path = self.tree.path_of(node), .line = found.line,
		.column = found.column };
	if (kind == OPERATION_SITE && found.kind == BINARY)
	{
		site.sign = SOURCE_OPERATOR_SIGNS[found.operator.ordinal];
		site.swapped = found.operator == GREATER || found.operator == LESS_OR_EQUAL;
	}
	if (kind == OPERATION_SITE && found.kind == NEGATION) site.sign = NEGATION_SIGN;
	self.program.run_sites.push(site);
}

// A number, a text or a constructor without fields, in the test notation; empty for anything else.
fn String written_operand(Allocator allocator, Term* term) @private
{
	if (!term) return "";
	if (term.kind != NUMBER && term.kind != F64 && term.kind != TEXT && (term.kind != CONSTRUCTOR || term.fields.len > 0)) return "";
	return term.to_string(allocator);
}

// ---- Finding the node

// The first node the value `term` waits for that no rule takes, innermost
// first, or null when `term` is a value throughout. A function value is a
// value, whatever its body holds.
fn Term* stopped_node(Term* term) @private
{
	switch (term.kind)
	{
		case ABSTRACTION:
		case NUMBER:
		case F64:
		case TEXT:
		case FREE_VARIABLE:
		case BOUND_VARIABLE:
			return null;
		case CONSTRUCTOR:
			return first_stopped(term.fields);
		case ARRAY:
			Term* inner = first_stopped(term.elements);
			if (inner) return inner;
			return term.constructed ? null : term;
		case CALL:
			Term* inner = first_stopped(term.arguments);
			return inner ? inner : term;
		case TEXT_JOIN:
			Term* inner = first_stopped(term.parts);
			return inner ? inner : term;
		case OPERATION:
			Term* inner = stopped_node(term.left);
			if (!inner) inner = stopped_node(term.right);
			return inner ? inner : term;
		case AT:
			Term* inner = stopped_node(term.array);
			if (!inner) inner = stopped_node(term.position);
			return inner ? inner : term;
		case UPDATE:
			Term* inner = stopped_node(term.array);
			if (!inner) inner = stopped_node(term.position);
			if (!inner) inner = stopped_node(term.value);
			return inner ? inner : term;
		case LENGTH:
			Term* inner = stopped_node(term.array);
			return inner ? inner : term;
		case APPLICATION:
			// The head of the applications, then their arguments, first to last.
			Term* head = term;
			while (head.kind == APPLICATION) head = head.function;
			Term* inner = stopped_node(head);
			if (inner) return inner;
			Term*[] arguments = applied_arguments(term);
			inner = first_stopped(arguments);
			return inner ? inner : term;
		case MATCH:
			Term* inner = stopped_node(term.inspected);
			return inner ? inner : term;
	}
}

fn Term* first_stopped(Term*[] terms) @private
{
	foreach (each : terms)
	{
		Term* inner = stopped_node(each);
		if (inner) return inner;
	}
	return null;
}

// The arguments of the applications that `application` heads, first to last.
fn Term*[] applied_arguments(Term* application) @private
{
	sz count = 0;
	for (Term* each = application; each.kind == APPLICATION; each = each.function) count++;
	Term*[] arguments = mem::temp_array(Term*, count);
	for (Term* each = application; each.kind == APPLICATION; each = each.function) arguments[--count] = each.argument;
	return arguments;
}

// ---- Writing the report

// Writes why the run stopped at the first node of the result `value` that no
// rule takes. Returns false when `value` is a value throughout.
fn bool Program.report_stopped(&self, DString* out, Term* value)
{
	if (value.kind == CONSTRUCTOR && self.computation_type != 0 && value.type == self.computation_type && value.tag == DONE_TAG)
	{
		value = value.fields[0];
	}
	Term* stopped = stopped_node(value);
	if (!stopped) return false;
	switch (stopped.kind)
	{
		case CALL:
			self.report_call(out, stopped);
		case OPERATION:
			self.report_operation(out, stopped);
		case AT:
			RunSite[] sites = self.places_of(AT_SITE, 0, stopped.array, stopped.position);
			position_prefix(out, sites);
			Term* array = stopped.array;
			if (array.kind != ARRAY)
			{
				out.append("`at` takes an array, and was given ");
				self.append_typed(out, array);
			}
			else if (stopped.position.kind != NUMBER)
			{
				out.append("`at` takes an index that is an I64, and was given ");
				self.append_typed(out, stopped.position);
			}
			else
			{
				out.appendf("the index %d is outside the array, whose length is %d", stopped.position.number, array.elements.len);
			}
			position_suffix(out, sites);
		case UPDATE:
			RunSite[] sites = self.places_of(UPDATE_SITE, 0, stopped.array, stopped.position);
			position_prefix(out, sites);
			Term* array = stopped.array;
			if (array.kind != ARRAY)
			{
				out.append("`with` takes an array, and was given ");
				self.append_typed(out, array);
			}
			else if (stopped.position.kind != NUMBER)
			{
				out.append("`with` takes an index that is an I64, and was given ");
				self.append_typed(out, stopped.position);
			}
			else if (stopped.position.number < 0 || stopped.position.number >= array.elements.len)
			{
				out.appendf("the index %d is outside the array, whose length is %d", stopped.position.number, array.elements.len);
			}
			else
			{
				// The value is not a value: only a variable stays so in a normal form.
				out.appendf("the run stopped at %s", stopped.to_string(tmem));
			}
			position_suffix(out, sites);
		case LENGTH:
			RunSite[] sites = self.places_of(LENGTH_SITE, 0, stopped.array);
			position_prefix(out, sites);
			out.append("`length` takes an array or a text, and was given ");
			self.append_typed(out, stopped.array);
			position_suffix(out, sites);
		case TEXT_JOIN:
			Term* first = stopped.parts.len > 0 ? stopped.parts[0] : null;
			Term* second = stopped.parts.len > 1 ? stopped.parts[1] : null;
			RunSite[] sites = self.places_of(JOIN_SITE, 0, first, second, (uint)stopped.parts.len);
			position_prefix(out, sites);
			out.append("`text` joins texts and numbers, and was given ");
			foreach (part : stopped.parts)
			{
				if (part.kind == TEXT || part.kind == NUMBER || part.kind == F64) continue;
				self.append_typed(out, part);
				break;
			}
			position_suffix(out, sites);
		case APPLICATION:
			self.report_application(out, stopped);
		case ARRAY:
			out.appendf("an array of %s was given ", self.type_name(stopped.element_type));
			foreach (element : stopped.elements)
			{
				TypeIndex type = self.value_type(element);
				if (type != ANY_TYPE && self.definitions.is_subtype(type, stopped.element_type)) continue;
				self.append_typed(out, element);
				break;
			}
		default:
			out.appendf("the run stopped at %s", stopped.to_string(tmem));
	}
	return true;
}

// The type of the value `term`, or Any when it is not one.
fn TypeIndex Program.value_type(&self, Term* term)
{
	switch (term.kind)
	{
		case NUMBER: return I64_TYPE;
		case F64: return F64_TYPE;
		case TEXT: return TEXT_TYPE;
		case CONSTRUCTOR: return term.type;
		case ARRAY: return term.constructed ? array_type_of(&self.definitions, term.element_type) : ARRAY_TYPE;
		case ABSTRACTION: return FUNCTION_TYPE;
		default: return ANY_TYPE;
	}
}

// `value (Type)`, as a program prints the value; `a function value` for one.
fn void Program.append_typed(&self, DString* out, Term* value)
{
	if (value.kind == ABSTRACTION)
	{
		out.append("a function value");
		return;
	}
	DString printed;
	printed.init(tmem);
	if (!self.print_value(&printed, value))
	{
		out.append(value.to_string(tmem));
		return;
	}
	out.appendf("%s (%s)", printed.str_view(), self.type_name(self.value_type(value)));
}

// `(1 (I64), "a" (Text))`.
fn void Program.append_arguments(&self, DString* out, Term*[] arguments)
{
	out.append("(");
	foreach (index, argument : arguments)
	{
		if (index > 0) out.append(", ");
		self.append_typed(out, argument);
	}
	out.append(")");
}

// The places of the sites of `kind` and `key` whose written operands are
// those of the node, each once. Only the sites that match the most written
// operands count: for a division by zero, `x / 0` rules out `a / b`. A literal
// site in the prelude never discards a variable-operand site in user code.
fn RunSite[] Program.places_of(&self, RunSiteKind kind, uint key, Term* left = null, Term* right = null, uint arity = 0)
{
	String left_text = written_operand(tmem, left);
	String right_text = written_operand(tmem, right);
	List{RunSite} user_found;
	user_found.init(tmem);
	List{RunSite} prelude_found;
	prelude_found.init(tmem);
	uint best_user = 0;
	uint best_prelude = 0;
	foreach (site : self.run_sites)
	{
		if (site.kind != kind || site.key != key || site.arity < arity) continue;
		if (site.left.len > 0 && site.left != left_text) continue;
		if (site.right.len > 0 && site.right != right_text) continue;
		uint matched = (site.left.len > 0 ? 1 : 0) + (site.right.len > 0 ? 1 : 0);
		bool is_prelude = site.path == PRELUDE_PATH;
		List{RunSite}* target = is_prelude ? &prelude_found : &user_found;
		uint* best = is_prelude ? &best_prelude : &best_user;
		if (matched < *best) continue;
		if (matched > *best)
		{
			target.clear();
			*best = matched;
		}
		bool seen = false;
		foreach (other : *target) seen = seen || (other.line == site.line && other.column == site.column && other.path == site.path);
		if (!seen) target.push(site);
	}
	if (user_found.len() == 0) return prelude_found.array_view();
	if (prelude_found.len() == 0 || best_prelude != best_user) return user_found.array_view();
	// Equal specificity between prelude and user sites: preserve source order (prelude sites first).
	List{RunSite} combined;
	combined.init(tmem);
	combined.push_all(prelude_found.array_view());
	combined.push_all(user_found.array_view());
	return combined.array_view();
}

fn void append_place(DString* out, String path, uint line, uint column) @private
{
	if (path.len > 0) out.appendf("%s: ", path);
	out.appendf("line %d, column %d", line, column);
}

// The place of the one site the node comes from, before the message.
fn void position_prefix(DString* out, RunSite[] sites) @private
{
	if (sites.len != 1) return;
	append_place(out, sites[0].path, sites[0].line, sites[0].column);
	out.append(": ");
}

// The places of the few sites the node may come from, after the message.
fn void position_suffix(DString* out, RunSite[] sites) @private
{
	if (sites.len < 2 || sites.len > REPORTED_PLACES) return;
	out.append(" (at ");
	foreach (index, site : sites)
	{
		if (index > 0) out.append(index == sites.len - 1 ? " or " : ", ");
		append_place(out, site.path, site.line, site.column);
	}
	out.append(")");
}

fn String Program.function_name(&self, uint function) => self.definitions.text_of(self.definitions.functions[function].name);

// The generic function named `name` with `arity` parameters, or none.
fn uint? Program.function_named(&self, String name, uint arity)
{
	foreach (index, function : self.definitions.functions)
	{
		if (function.arity == arity && self.definitions.text_of(function.name) == name) return (uint)index;
	}
	return NOT_FOUND~;
}

// `f(I64, Any) (line 3, column 1)`; the place is left out for a method the translation adds.
// When the method carries repeated type variables at whole-type parameter positions,
// displays variable letters (T, U, ...) instead of `Any`.
fn void Program.append_method(&self, DString* out, uint method)
{
	out.append(self.function_name(self.definitions.methods[method].function));
	out.append("(");
	TypeIndex[] params = self.definitions.parameters_of(method);
	ushort[] variables = self.definitions.variables_of(method);
	char[] var_for_param = mem::temp_array(char, params.len);
	var_for_param[..] = 0;
	if (variables.len > 0)
	{
		usz at = 0;
		char letter = 'T';
		while (at < variables.len)
		{
			usz count = variables[at++];
			for (usz place = 0; place < count; place++)
			{
				ushort param = variables[at];
				ushort steps = variables[at + 1];
				if (steps == 0 && param < params.len) var_for_param[param] = letter;
				at += 2 + (usz)steps;
			}
			letter = letter == 'Z' ? 'A' : (char)(letter + 1);
		}
	}
	foreach (index, type : params)
	{
		if (index > 0) out.append(", ");
		if (var_for_param[index] != 0 && type == ANY_TYPE)
		{
			out.append_char(var_for_param[index]);
		}
		else
		{
			out.append(self.type_name(type));
		}
	}
	out.append(")");
	if (method >= self.method_places.len() || self.method_places[method].line == 0) return;
	MethodPlace place = self.method_places[method];
	out.append(" (");
	append_place(out, place.path, place.line, place.column);
	out.append(")");
}

// `a, b and c`.
fn void Program.append_methods(&self, DString* out, uint[] methods)
{
	foreach (index, method : methods)
	{
		if (index > 0) out.append(index == methods.len - 1 ? " and " : ", ");
		self.append_method(out, method);
	}
}

fn void Program.report_call(&self, DString* out, Term* call)
{
	uint function = call.function_index;
	String name = self.function_name(function);
	Term* first = call.arguments.len > 0 ? call.arguments[0] : null;
	Term* second = call.arguments.len > 1 ? call.arguments[1] : null;
	RunSite[] sites = self.places_of(CALL_SITE, function, first, second);
	position_prefix(out, sites);
	defer position_suffix(out, sites);
	// `as T`, which the translation calls where a value must be a T, as the condition of an `if` a Bool.
	if (name.starts_with("as "))
	{
		out.appendf("a value of type %s is needed here, and this is ", name[3..]);
		self.append_typed(out, first);
		return;
	}
	if (name.starts_with("."))
	{
		self.append_typed(out, first);
		out.appendf(" has no field `%s`", name[1..]);
		return;
	}
	if (self.has_negate && function == self.negate_function)
	{
		out.append("minus before one operand takes a number, and was given ");
		self.append_typed(out, first);
		return;
	}
	TypeIndex[] types = mem::temp_array(TypeIndex, call.arguments.len);
	foreach (index, argument : call.arguments) types[index] = self.value_type(argument);
	// The methods in the order they are written, and those that accept the arguments.
	List{uint} methods;
	methods.init(tmem);
	List{uint} accepting;
	accepting.init(tmem);
	for (uint at = self.definitions.functions[function].last_method; at != 0; at = self.definitions.earlier_method(at))
	{
		methods.insert_at(0, at - 1);
		if (self.definitions.accepts(at - 1, types)) accepting.insert_at(0, at - 1);
	}
	if (accepting.len() == 0)
	{
		out.appendf("no method of `%s` takes ", name);
		self.append_arguments(out, call.arguments);
		if (methods.len() == 0) return;
		out.append(methods.len() == 1 ? "; its method is " : "; its methods are ");
		self.append_methods(out, methods.array_view());
		return;
	}
	// The candidates: the accepting methods that no other accepting method is more specific than.
	List{uint} candidates;
	candidates.init(tmem);
	foreach (method : accepting)
	{
		bool beaten = false;
		foreach (other : accepting)
		{
			beaten = beaten || (other != method && self.definitions.is_as_specific(other, method)
				&& !self.definitions.is_as_specific(method, other));
		}
		if (!beaten) candidates.push(method);
	}
	if (candidates.len() == 1)
	{
		out.appendf("the call of `%s` with ", name);
		self.append_arguments(out, call.arguments);
		out.append(" stopped before running ");
		self.append_method(out, candidates[0]);
		return;
	}
	out.appendf("the call of `%s` with ", name);
	self.append_arguments(out, call.arguments);
	out.append(" is ambiguous: ");
	self.append_methods(out, candidates.array_view());
	out.append(" take these arguments, and none of them is more specific than the others");
}

fn void Program.report_operation(&self, DString* out, Term* operation)
{
	Operation kind = operation.operation;
	RunSite[] sites = self.places_of(OPERATION_SITE, kind.ordinal, operation.left, operation.right);
	// A minus before one operand: an operation where the operand is known to be a
	// number, otherwise a call of `negate`, whose methods make the same operation.
	bool negation = (kind == SUBTRACT && operation.left.kind == NUMBER && operation.left.number == 0)
		|| (kind == MULTIPLY && operation.left.kind == F64 && operation.left.f64_number == -1.0);
	if (negation && self.has_negate)
	{
		List{RunSite} both;
		both.init(tmem);
		both.push_all(sites);
		both.push_all(self.places_of(CALL_SITE, self.negate_function, operation.right));
		sites = both.array_view();
	}
	// An operation in the method of an operator: the places of its calls.
	if (sites.len == 0)
	{
		if (try function = self.function_named(MACHINE_SIGNS[kind.ordinal], 2))
		{
			sites = self.places_of(CALL_SITE, function, operation.left, operation.right);
		}
	}
	foreach (site : sites) negation = negation && (site.kind == CALL_SITE || site.sign == NEGATION_SIGN);
	position_prefix(out, sites);
	defer position_suffix(out, sites);
	Term* left = operation.left;
	Term* right = operation.right;
	String sign = MACHINE_SIGNS[kind.ordinal];
	if (sites.len > 0 && sites[0].kind == OPERATION_SITE && sites[0].sign.len > 0)
	{
		bool all_same = true;
		foreach (site : sites[1..])
		{
			if (site.kind != OPERATION_SITE || site.sign != sites[0].sign || site.swapped != sites[0].swapped) all_same = false;
		}
		if (all_same)
		{
			sign = sites[0].sign;
			if (sites[0].swapped) @swap(left, right);
		}
	}
	if (negation && sites.len > 0)
	{
		out.append("the negation of ");
		self.append_typed(out, operation.right);
		out.append(" does not fit in an ");
		out.append(operation.right.kind == F64 ? "F64" : "I64");
		return;
	}
	if (left.kind == NUMBER && right.kind == NUMBER)
	{
		if ((kind == DIVIDE || kind == REMAINDER) && operation.right.number == 0)
		{
			out.appendf("%s by zero: %d %s %d", kind == DIVIDE ? "division" : "the remainder of a division", left.number, sign,
				right.number);
			return;
		}
		out.appendf("the result of %d %s %d does not fit in an I64", left.number, sign, right.number);
		return;
	}
	if (left.kind == F64 && right.kind == F64 && kind != REMAINDER)
	{
		out.append("the result of ");
		self.append_typed(out, left);
		out.appendf(" %s ", sign);
		self.append_typed(out, right);
		out.append(" is too large for an F64");
		return;
	}
	if (kind == REMAINDER)
	{
		out.append("`mod` takes two I64s, and was given ");
	}
	else
	{
		out.appendf("`%s` takes two numbers of one type%s, and was given ", sign,
			kind == EQUAL || kind == LESS ? " or two texts" : "");
	}
	self.append_typed(out, left);
	out.append(" and ");
	self.append_typed(out, right);
}

// The application of a value that is not a function: written so, or the
// result of a function value given more arguments than it has parameters,
// which the written number of arguments tells apart.
fn void Program.report_application(&self, DString* out, Term* application)
{
	Term* head = application;
	while (head.kind == APPLICATION) head = head.function;
	// The result of a function value, when function values give computations.
	if (head.kind == CONSTRUCTOR && self.computation_type != 0 && head.type == self.computation_type && head.tag == DONE_TAG)
	{
		head = head.fields[0];
	}
	Term*[] arguments = applied_arguments(application);
	// The written arguments end with those the node is given.
	RunSite[] sites = self.places_of(APPLY_SITE, 0, null, arguments[^1], (uint)arguments.len);
	bool more = false;
	bool as_many = false;
	foreach (site : sites)
	{
		more = more || site.arity > arguments.len;
		as_many = as_many || site.arity == arguments.len;
	}
	position_prefix(out, sites);
	if (more && !as_many)
	{
		out.append("a function value was given more arguments than it has parameters: its result, ");
		self.append_typed(out, head);
		out.append(", was given ");
	}
	else
	{
		self.append_typed(out, head);
		out.append(" is not a function, and was given ");
	}
	self.append_arguments(out, arguments);
	if (more && as_many) out.append(" (or a function value was given more arguments than it has parameters)");
	position_suffix(out, sites);
}
