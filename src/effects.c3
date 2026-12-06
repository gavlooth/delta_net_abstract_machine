module mito;
import std::collections::list;

// ---- Effects by translation
//
// The machine has no effects; the translation makes them values. Code that
// may perform gives a Computation: Done(value), or Performed(site, request,
// continuation). The request is a constructor of the effect's type, one per
// operation; the site says where the operation was performed. A continuation
// is a constructor too, of a type made for the place it continues from, that
// holds the values the rest needs; the generic function `continue` has a
// method for each such type, whose body is that rest. A continuation is not an
// abstraction because the machine reduces under abstractions: the rest of a
// loop would unfold inside one before the handler applies it (see
// test/effects_test.c3).
//
// `bind(computation, continuation)` gives the continuation the value of a
// Done, and wraps the continuation of a Performed in Then(continuation, next),
// which `continue` takes apart. Every call that waits for a result wraps an
// operation's continuation once, so the Thens nest on the left as deep as the
// calls; `continue first` turns them to the right as it reaches them, so that
// an operation costs as much at any depth. A handler is a generic function of
// its own over a Computation; a deep handler gives every resumed continuation
// to itself again.
//
// What may perform is found by translating: an owner (a generic function, the
// function values, a handler) that is translated as pure and turns out to
// perform notes the operations it performs and the translation starts again,
// until the operations of every owner stay the same. Code whose owner performs
// nothing keeps the direct translation.

faultdef PERFORMS, RETRY;

// The operations NoMatch.noMatch(arguments) and TypeError.typeError(value), which the translation performs.
const uint NO_MATCH_OPERATION = 0;
const uint TYPE_ERROR_OPERATION = 1;

const ushort DONE_TAG = 0;
const ushort PERFORMED_TAG = 1;

// Owners of operations besides the generic functions, which are owners by
// their index into Definitions.functions.
const uint FUNCTION_VALUES_OWNER = uint::max;
const uint EXPRESSION_OWNER = uint::max - 1;
const uint HANDLER_OWNER = 1u << 31;  // or the HANDLE node: the operations of the handler
const uint HANDLED_OWNER = 1u << 30;  // or the HANDLE node: the operations of the handled expression

const uint MAX_TRANSLATION_ATTEMPTS = 1000;

struct EffectInfo
{
	String name;
	uint declared_in;   // a module, or EVERY_MODULE
	bool exported;
	uint first_operation;
	uint operation_count;
}

struct OperationInfo
{
	String name;
	uint effect;  // index into Program.effects
	uint arity;
	String[] fields;
}

enum SiteKind : char
{
	PERFORMED_HERE,
	NO_MATCH_HERE,
	TYPE_ERROR_HERE,
}

// Where a Performed comes from, for the error of an operation no handler takes.
struct EffectSite
{
	SiteKind kind;
	String path;
	uint line;
	uint column;
	String what;  // NO_MATCH_HERE: `f(I64)` or `this match`; TYPE_ERROR_HERE: what has the type, and the type
}

struct OwnerOperations @private
{
	uint owner;
	List{uint} operations;
}

// The operations each owner may perform: `known` from the attempts before,
// which decide how code is translated, and `found` by this attempt.
struct EffectMemory
{
	Allocator allocator;
	List{OwnerOperations} known;
	List{OwnerOperations} found;
}

fn void EffectMemory.init(&self, Allocator allocator)
{
	*self = { .allocator = allocator };
	self.known.init(allocator);
	self.found.init(allocator);
}

fn void EffectMemory.free(&self)
{
	foreach (&each : self.known) each.operations.free();
	foreach (&each : self.found) each.operations.free();
	self.known.free();
	self.found.free();
}

fn List{uint}* operations_of(List{OwnerOperations}* owners, uint owner, Allocator allocator, bool make) @private
{
	foreach (&each : *owners)
	{
		if (each.owner == owner) return &each.operations;
	}
	if (!make) return null;
	OwnerOperations added = { .owner = owner };
	added.operations.init(allocator);
	owners.push(added);
	return &(*owners)[owners.len() - 1].operations;
}

// The operations `owner` may perform, as the attempts before found.
fn uint[] EffectMemory.known_operations(&self, uint owner)
{
	List{uint}* operations = operations_of(&self.known, owner, self.allocator, false);
	return operations ? operations.array_view() : {};
}

fn bool EffectMemory.performs(&self, uint owner) => self.known_operations(owner).len > 0;

fn void EffectMemory.note(&self, uint owner, uint[] operations)
{
	if (operations.len == 0) return;
	List{uint}* noted = operations_of(&self.found, owner, self.allocator, true);
	foreach (operation : operations)
	{
		if (!noted.contains(operation)) noted.push(operation);
	}
}

fn uint[] EffectMemory.found_operations(&self, uint owner)
{
	List{uint}* operations = operations_of(&self.found, owner, self.allocator, false);
	return operations ? operations.array_view() : {};
}

// Adds what this attempt found to what is known and forgets it; whether that changed anything.
fn bool EffectMemory.settle(&self)
{
	bool changed = false;
	foreach (&each : self.found)
	{
		List{uint}* known = operations_of(&self.known, each.owner, self.allocator, true);
		foreach (operation : each.operations)
		{
			if (known.contains(operation)) continue;
			known.push(operation);
			changed = true;
		}
		each.operations.free();
	}
	self.found.clear();
	return changed;
}

// A node of the tree whose translation is a given term, while the node that
// contains it is translated.
struct Override @private
{
	uint node;
	Term* term;
}

// The handler whose arm is being translated, for `resume`.
struct HandlerContext @private
{
	uint node;           // the HANDLE node
	uint function;       // its generic function: environment, state, computation
	String environment;  // the variable of the environment
	String state;        // the variable of the state
	String continuation; // the variable of the continuation, in an operation's arm
	bool stateful;
	bool in_operation_arm;
}

// ---- Declarations

fn void Program.declare_built_in_effects(&self)
{
	self.effects.push({ "NoMatch", EVERY_MODULE, true, NO_MATCH_OPERATION, 1 });
	self.effects.push({ "TypeError", EVERY_MODULE, true, TYPE_ERROR_OPERATION, 1 });
	// The fields live as long as the program: an array literal here would be on the stack.
	String[] no_match_fields = alloc::new_array(self.allocator, String, 1);
	no_match_fields[0] = "arguments";
	String[] type_error_fields = alloc::new_array(self.allocator, String, 1);
	type_error_fields[0] = "value";
	self.operations.push({ "noMatch", 0, 1, no_match_fields });
	self.operations.push({ "typeError", 1, 1, type_error_fields });
}

// `effect Name: operations end`: operations whose requests are constructors
// of the type Request, named `Name.operation`.
fn void? Translator.declare_effect(&self, uint declaration, uint this_module)
{
	self.check_new_type_name(declaration, this_module)!;
	foreach (effect : self.program.effects)
	{
		if (effect.name != self.name(declaration) || (effect.declared_in != this_module && effect.declared_in != EVERY_MODULE)) continue;
		self.fail(declaration, string::tformat("the effect `%s` is already defined", effect.name))!;
	}
	uint[] operations = self.tree.children_of(declaration);
	if (self.program.operations.len() + operations.len > ushort::max) self.fail(declaration, "a program has at most 65535 operations")!;
	String name = self.name(declaration).copy(self.allocator);
	bool exported = self.tree.node(declaration).exported;
	uint effect = (uint)self.program.effects.len();
	self.program.effects.push({ name, this_module, exported, (uint)self.program.operations.len(), (uint)operations.len });
	foreach (index, operation : operations)
	{
		String operation_name = self.name(operation);
		foreach (earlier : operations[:index])
		{
			if (self.name(earlier) == operation_name)
			{
				self.fail(operation, string::tformat("the operation `%s` is already in `%s`", operation_name, name))!;
			}
		}
		uint[] parameters = self.tree.children_of(operation);
		String[] fields = alloc::new_array(self.allocator, String, parameters.len);
		foreach (position, parameter : parameters)
		{
			fields[position] = self.kind(parameter) == NAME_PATTERN ? self.name(parameter).copy(self.allocator) : "_";
		}
		self.program.operations.push({ operation_name.copy(self.allocator), effect, (uint)parameters.len, fields });
	}
}

// The type of every request, made on first use: one constructor per
// operation, whose tag is the operation's index. One type lets a handler take
// a request apart with one match, without a type test, so that it uses the
// request once.
fn TypeIndex Translator.request_type(&self)
{
	Program* program = self.program;
	if (program.request_type != 0) return program.request_type;
	TypeIndex type = program.definitions.add_type("Request", (ushort)program.operations.len());
	program.type_owners.push({ ADDED_BY_TRANSLATION, false });
	program.request_type = type;
	foreach (index, operation : program.operations)
	{
		EffectInfo effect = program.effects[operation.effect];
		program.constructors.push({ string::format(self.allocator, "%s.%s", effect.name, operation.name), type, (ushort)index,
			operation.arity, effect.declared_in, effect.exported, operation.fields, {}, {}, {} });
	}
	return type;
}

// The effect the CAPITALIZED node names, `Reader` or `alias.Reader`.
fn uint? Translator.find_effect(&self, uint node)
{
	uint target = self.resolve_target(node)!;
	String name = self.name(node);
	bool hidden = false;
	foreach (index, effect : self.program.effects)
	{
		if (effect.name != name) continue;
		if (self.can_name(node, target, effect.declared_in, effect.exported)) return (uint)index;
		if (effect.declared_in == target) hidden = true;
	}
	if (hidden) self.fail(node, string::tformat("`%s` is not exported by %s", name, self.module_label(target)))!;
	if (self.sees_prelude(node, target))
	{
		foreach (index, effect : self.program.effects)
		{
			if (effect.name == name && effect.declared_in == self.prelude_module && effect.exported) return (uint)index;
		}
	}
	self.fail(node, string::tformat("unknown effect `%s`", name))!;
	unreachable();
}

// The operation a PERFORM or an OPERATION_PATTERN names, with `arity` arguments.
fn uint? Translator.find_operation(&self, uint node, usz arity)
{
	uint effect = self.find_effect(self.tree.child(node, 0))!;
	EffectInfo info = self.program.effects[effect];
	String name = self.name(node);
	for (uint index = 0; index < info.operation_count; index++)
	{
		uint operation = info.first_operation + index;
		if (self.program.operations[operation].name != name) continue;
		uint wanted = self.program.operations[operation].arity;
		if (wanted != arity)
		{
			self.fail(node, string::tformat("`%s.%s` takes %d argument%s, and this gives %d", info.name, name, wanted,
				wanted == 1 ? "" : "s", arity))!;
		}
		return operation;
	}
	self.fail(node, string::tformat("`%s` has no operation `%s`", info.name, name))!;
	unreachable();
}

// The constructor of an operation's requests.
fn ConstructorInfo* Translator.operation_constructor(&self, uint operation)
{
	return self.program.constructor_of(self.request_type(), (ushort)operation);
}

// ---- Owners and what they perform

fn uint Translator.owner(&self) => self.owners[self.owners.len() - 1];

// Why an owner performs: the reasons of Program.performing, as bits.
enum PerformReason : char
{
	DECLARED_OPERATION,   // performs an operation of a declared effect
	MAY_NO_MATCH,         // its arms or patterns can all fail
	MAY_TYPE_ERROR,       // a value may not have the type a field or a parameter needs
	FUNCTION_VALUE_CALL,  // applies a function value, and function values perform
	PERFORMING_CALL,      // calls a function, a handler or a continuation that performs
}

// An owner that performs, with why and what, as the last attempt found.
struct PerformingOwner
{
	uint owner;
	uint reasons;           // bits by PerformReason
	List{uint} operations;  // the operations it may perform
}

// `owner` may perform `operations` for `reason`.
fn void Translator.note(&self, uint owner, uint[] operations, PerformReason reason)
{
	if (operations.len == 0) return;
	self.memory.note(owner, operations);
	PerformingOwner* entry = null;
	foreach (&each : self.program.performing)
	{
		if (each.owner == owner) entry = each;
	}
	if (!entry)
	{
		self.program.performing.push({ .owner = owner });
		entry = &self.program.performing[^1];
		entry.operations.init(self.allocator);
	}
	entry.reasons |= 1u << reason.ordinal;
	foreach (operation : operations)
	{
		if (!entry.operations.contains(operation)) entry.operations.push(operation);
	}
}

// The current owner performs `operations` at `node`, for `reason`. Fails
// with PERFORMS, unless `node` is the one whose translation may be a
// computation; then notes that it is.
fn void? Translator.performs_at(&self, uint node, uint[] operations, PerformReason reason)
{
	self.note(self.owner(), operations, reason);
	if (self.allow_computation_for == node + 1)
	{
		self.result_computes = true;
		return;
	}
	return PERFORMS~;
}

// ---- The run-time functions

// Makes the type Computation, the continuation Returned, and the functions
// `continue`, `bind`, `force`, `unhandled operation` and `unlift`, on first use.
fn void Translator.computation_runtime(&self)
{
	Program* program = self.program;
	if (program.computation_type != 0) return;
	Definitions* definitions = &program.definitions;
	Allocator allocator = self.allocator;
	TypeIndex computation = definitions.add_type("Computation", 2);
	program.type_owners.push({ ADDED_BY_TRANSLATION, false });
	program.constructors.push({ "Done", computation, DONE_TAG, 1, ADDED_BY_TRANSLATION, false, {}, {}, {}, {} });
	program.constructors.push({ "Performed", computation, PERFORMED_TAG, 3, ADDED_BY_TRANSLATION, false, {}, {}, {}, {} });
	program.computation_type = computation;
	program.returned_type = self.added_continuation_type(0);
	TypeIndex then = self.added_continuation_type(2);
	program.then_type = then;
	program.continue_function = definitions.add_function("continue", 2);
	// bind selects its method by c alone: it only keeps k in a Then or gives it
	// to `continue`. Looking at k would take apart, at every bind, the copies a
	// loop leaves on a continuation it shares (the waiting threads of the
	// prelude's scheduler share theirs), and push them into the fields of a
	// Then that `continue first` keeps from one operation to the next, where
	// the walk does not go: two threads that yield to each other grew by 16
	// cells a yield.
	program.bind_function = definitions.add_function("bind", 2, 1);
	// bind(c, k): [c (λv.continue(k, v)) (λs.λr.λk1.Performed(s, r, Then(k1, k)))]
	Term* bind_body = parse_term(allocator, string::tformat(
		"λc.λk.[c (λv.<%d k v>) (λs.λr.λk1.{%d:%d s r {%d:0 k1 k}})]",
		program.continue_function, computation, PERFORMED_TAG, then));
	self.add_method(program.bind_function, { computation, ANY_TYPE }, bind_body);
	// continue(Then(k1, k2), x): continue first(k1, k2, x), which is
	// bind(continue(k1, x), k2). Every call that waits for a result wraps the
	// continuation of an operation performed below it once, so the Thens nest
	// on the left as deep as the calls; continued as they are, every operation
	// would pass through all of them again on the way back. So `continue first`
	// turns them to the right as it reaches them, one each time: for k1 =
	// Then(a, b) it is continue first(a, Then(b, k2), x), and a Then turned
	// once is not passed again. It selects its method by k1 alone; each
	// continuation type that `Translator.continuation` makes has a method with
	// the continuation's body in it, so that k1 is looked at once.
	uint continue_first = definitions.add_function("continue first", 3, 1);
	program.continue_first_function = continue_first;
	self.add_method(continue_first, { then, ANY_TYPE, ANY_TYPE }, parse_term(allocator, string::tformat(
		"λt.λk2.λx.[t (λa.λb.<%d a {%d:0 b k2} x>)]", continue_first, then)));
	// continue first(Returned, k2, x): continue(k2, x)
	self.add_method(continue_first, { program.returned_type, ANY_TYPE, ANY_TYPE }, parse_term(allocator, string::tformat(
		"λt.λk2.λx.<%d k2 x>", program.continue_function)));
	self.add_method(continue_first, { ANY_TYPE, ANY_TYPE, ANY_TYPE }, parse_term(allocator, string::tformat(
		"λk1.λk2.λx.<%d <%d k1 x> k2>", program.bind_function, program.continue_function)));
	self.add_method(program.continue_function, { then, ANY_TYPE }, parse_term(allocator, string::tformat(
		"λt.λx.[t (λk1.λk2.<%d k1 k2 x>)]", continue_first)));
	// continue(Returned, x): Done(x)
	self.add_method(program.continue_function, { program.returned_type, ANY_TYPE }, parse_term(allocator, string::tformat(
		"λt.λx.{%d:%d x}", computation, DONE_TAG)));
	// force(x): Forced, once x shows its type.
	program.forced_type = self.added_continuation_type(0);
	program.force_function = definitions.add_function("force", 1);
	self.add_method(program.force_function, { ANY_TYPE }, parse_term(allocator, string::tformat("λx.{%d:0}", program.forced_type)));
	// unhandled operation(site, request), without methods, ends the run (see
	// `Definitions.add_function`): an operation no handler took. unlift(c):
	// the value of a Done; for a Performed, unlift(continue(k, that call)),
	// so that the run ends at the call without reducing the continuation, and
	// the run command, when it performs the operation itself (outside.c3),
	// puts the answer in the call's place and goes on; any other value as it is.
	program.unhandled_function = definitions.add_function(UNHANDLED_OPERATION, 2, ends_the_run: true);
	program.unlift_function = definitions.add_function("unlift", 1);
	self.add_method(program.unlift_function, { computation }, parse_term(allocator, string::tformat(
		"λc.[c (λv.v) (λs.λr.λk.<%d <%d k <%d s r>>>)]", program.unlift_function, program.continue_function,
		program.unhandled_function)));
	self.add_method(program.unlift_function, { ANY_TYPE }, parse_term(allocator, "λv.v"));
}

const String UNHANDLED_OPERATION = "unhandled operation";

// `then` after `value` has been reduced far enough to show its type.
fn Term* Translator.forced(&self, Term* value, Term* then)
{
	self.computation_runtime();
	Term* force = call_term(self.allocator, self.program.force_function, self.terms({ value }));
	return match_term(self.allocator, force, self.terms({ then }));
}

// A type with one constructor of `field_count` fields, for a continuation or an environment.
fn TypeIndex Translator.added_continuation_type(&self, uint field_count)
{
	Definitions* definitions = &self.program.definitions;
	TypeIndex type = definitions.add_type("Continuation", 1);
	self.program.type_owners.push({ ADDED_BY_TRANSLATION, false });
	self.program.constructors.push({ "Continuation", type, 0, field_count, ADDED_BY_TRANSLATION, false, {}, {}, {}, {} });
	return type;
}

fn Term* Translator.done(&self, Term* value)
{
	self.computation_runtime();
	return constructor_term(self.allocator, self.program.computation_type, DONE_TAG, self.terms({ value }));
}

fn Term* Translator.performed(&self, uint site, Term* request, Term* continuation)
{
	self.computation_runtime();
	if (self.strict_now())
	{
		assert(continuation.kind == CONSTRUCTOR && continuation.type == self.program.returned_type, "only NoMatch and TypeError fail in the strict form");
		return call_term(self.allocator, self.program.unhandled_function, self.terms({ number_term(self.allocator, site), request }));
	}
	return constructor_term(self.allocator, self.program.computation_type, PERFORMED_TAG,
		self.terms({ number_term(self.allocator, site), request, continuation }));
}

// ---- The strict form
//
// Code whose owner may perform only NoMatch and TypeError, in a program where
// no handler takes them, gives values, not computations: when it fails, it
// calls `unhandled operation`, which ends the run there, and the run's report
// gives the error an unhandled NoMatch or TypeError gives. The order
// of evaluation stays that of the performing form: a value that may fail is
// held, hold(v), before the code after it, so that this code waits for it and
// a failure stops it, and failures are reported in source order; a value is
// never dropped before it is known not to fail. Computations side by side are
// held by holdPair(a, b), which waits for a, then b, and lets the machine
// reduce b beside a. In the translation, a computation of the strict form is
// Done(v) for a value that cannot fail, as in the performing form, and the
// plain term otherwise; Done is taken apart wherever a computation goes into
// a term (`embedded`).

// Whether `owner`, which may perform, gives values in the strict form.
fn bool Translator.is_strict(&self, uint owner)
{
	if (self.failures_handled) return false;
	if (owner != FUNCTION_VALUES_OWNER && owner != EXPRESSION_OWNER && (owner & (HANDLER_OWNER | HANDLED_OWNER)) != 0) return false;
	uint[] operations = self.memory.known_operations(owner);
	if (operations.len == 0) return false;
	foreach (operation : operations)
	{
		if (operation != NO_MATCH_OPERATION && operation != TYPE_ERROR_OPERATION) return false;
	}
	return true;
}

// Whether the code translated now is in the strict form.
fn bool Translator.strict_now(&self) => self.owners.len() > 0 && self.is_strict(self.owner());

// Whether a handler arm of the program, its imports or the prelude names NoMatch or TypeError.
fn bool Translator.handles_failures(&self)
{
	foreach (index, node : self.tree.nodes)
	{
		if (node.kind != OPERATION_PATTERN) continue;
		String effect = self.name(self.tree.child((uint)index, 0));
		if (effect == "NoMatch" || effect == "TypeError") return true;
	}
	return false;
}

// Makes the functions of the strict form on first use.
fn void Translator.strict_runtime(&self)
{
	Program* program = self.program;
	if (program.has_strict) return;
	self.computation_runtime();
	Definitions* definitions = &program.definitions;
	Allocator allocator = self.allocator;
	program.has_strict = true;
	TypeIndex hold = self.added_continuation_type(1);
	TypeIndex two = self.added_continuation_type(2);
	program.hold_function = definitions.add_function("hold", 1);
	self.add_method(program.hold_function, { ANY_TYPE }, parse_term(allocator, string::tformat("λv.{%d:0 v}", hold)));
	program.hold_pair_function = definitions.add_function("holdPair", 2);
	self.add_method(program.hold_pair_function, { ANY_TYPE, ANY_TYPE }, parse_term(allocator, string::tformat("λa.λb.{%d:0 a b}", two)));
	program.lift_function = definitions.add_function("lift", 1);
	self.add_method(program.lift_function, { ANY_TYPE }, parse_term(allocator, string::tformat("λv.{%d:%d v}",
		program.computation_type, DONE_TAG)));
}

// What a computation of the code translated now stands for inside a term:
// in the strict form, the value of a Done, and the term itself otherwise.
fn Term* Translator.embedded(&self, Term* computation)
{
	if (!self.strict_now() || !self.is_done(computation)) return computation;
	return computation.fields[0];
}

// `body` with `hole` naming the value of `value` once it is one: [hold(value) (λhole.body)].
fn Term* Translator.held(&self, Term* value, String hole, Term* body)
{
	self.strict_runtime();
	Allocator allocator = self.allocator;
	Term* hold = call_term(allocator, self.program.hold_function, self.terms({ value }));
	return match_term(allocator, hold, self.terms({ abstract_over(allocator, hole, body) }));
}

// The call `term` of a function of the strict form, or a function value of
// it, where the code translated now gives computations: lift(term).
fn Term* Translator.lifted(&self, Term* term)
{
	self.strict_runtime();
	return call_term(self.allocator, self.program.lift_function, self.terms({ term }));
}

// The computation `term` where the code translated now gives values: a
// handler's computation in code of the strict form: unlift(term).
fn Term* Translator.unlifted(&self, Term* term)
{
	self.computation_runtime();
	return call_term(self.allocator, self.program.unlift_function, self.terms({ term }));
}

fn Term* Translator.returned(&self)
{
	self.computation_runtime();
	return constructor_term(self.allocator, self.program.returned_type, 0, {});
}

fn bool Translator.is_done(&self, Term* term)
{
	return term.kind == CONSTRUCTOR && self.program.computation_type != 0 && term.type == self.program.computation_type
		&& term.tag == DONE_TAG;
}

// Whether `term` is a Performed whose continuation is Returned, as an operation gives it.
fn bool Translator.is_performed_here(&self, Term* term)
{
	if (term.kind != CONSTRUCTOR || self.program.computation_type == 0 || term.type != self.program.computation_type
		|| term.tag != PERFORMED_TAG) return false;
	Term* continuation = term.fields[2];
	return continuation.kind == CONSTRUCTOR && continuation.type == self.program.returned_type;
}

fn uint Translator.add_site(&self, SiteKind kind, uint node, String what)
{
	SyntaxNode* at = self.tree.node(node);
	self.program.sites.push({ kind, self.tree.path_of(node), at.line, at.column, what.copy(self.allocator) });
	return (uint)self.program.sites.len() - 1;
}

// ---- Sequencing

// The computation that runs `computation`, names its value `hole`, and goes on with the computation `rest`.
// Statements and chain steps wait for the value even when the computation is already Done.
fn Term* Translator.then(&self, Term* computation, String hole, Term* rest, bool wait_for_value = false)
{
	Allocator allocator = self.allocator;
	bool strict = self.strict_now();
	if (self.is_done(computation))
	{
		if (wait_for_value)
		{
			Term* waited = self.held(computation.fields[0], hole, self.embedded(rest));
			return strict && self.is_done(rest) ? self.done(waited) : waited;
		}
		if (!strict) return application(allocator, abstract_over(allocator, hole, rest), computation.fields[0]);
		Term* applied = application(allocator, abstract_over(allocator, hole, self.embedded(rest)), computation.fields[0]);
		return self.is_done(rest) ? self.done(applied) : applied;
	}
	if (self.is_done(rest) && rest.fields[0].kind == FREE_VARIABLE && rest.fields[0].name == hole) return computation;
	if (strict) return self.held(computation, hole, self.embedded(rest));
	if (self.is_performed_here(computation))
	{
		return constructor_term(allocator, computation.type, PERFORMED_TAG,
			self.terms({ computation.fields[0], computation.fields[1], self.continuation(hole, rest) }));
	}
	return call_term(allocator, self.program.bind_function, self.terms({ computation, self.continuation(hole, rest) }));
}

// `then` for each computation in turn, the last going on with `rest`.
fn Term* Translator.sequence(&self, Term*[] computations, String[] holes, Term* rest)
{
	foreach_r (index, computation : computations) rest = self.then(computation, holes[index], rest);
	return rest;
}

// Makes `both` on first use: both(c1, c2) is the computation of Two(v1, v2)
// for the values of the computations c1 and c2, whose operations it performs
// in that order. `both` selects its method by c1 alone, so c2 goes to the
// method unreduced; while the call waits for c1, c2 is a task the machine
// reduces beside it, asked to stop once c1 is a value. When c1 performs, the
// request goes out with c2 in the continuation as far as it got,
// BothThen(k1, c2), and a handler that does not resume drops it unreduced;
// once c1 is done, c2 is looked at, PairWith(v1).
fn void Translator.both_runtime(&self)
{
	Program* program = self.program;
	if (program.has_both) return;
	self.computation_runtime();
	Definitions* definitions = &program.definitions;
	Allocator allocator = self.allocator;
	TypeIndex two = self.added_continuation_type(2);
	TypeIndex pair_with = self.added_continuation_type(1);
	TypeIndex both_then = self.added_continuation_type(2);
	program.both_function = definitions.add_function("both", 2, 1);
	program.has_both = true;
	// both(c1, c2): c2 is applied to the arm taken, so that the arms do not share it.
	self.add_method(program.both_function, { program.computation_type, ANY_TYPE }, parse_term(allocator, string::tformat(
		"λc1.λc2.([c1 (λv1.λc.<%d c {%d:0 v1}>) (λs.λr.λk1.λc.{%d:%d s r {%d:0 k1 c}})] c2)",
		program.bind_function, pair_with, program.computation_type, PERFORMED_TAG, both_then)));
	// continue(PairWith(v1), v2): Done(Two(v1, v2))
	self.add_method(program.continue_function, { pair_with, ANY_TYPE }, parse_term(allocator, string::tformat(
		"λt.λx.[t (λv1.{%d:%d {%d:0 v1 x}})]", program.computation_type, DONE_TAG, two)));
	// continue(BothThen(k1, c2), x): both(continue(k1, x), c2)
	self.add_method(program.continue_function, { both_then, ANY_TYPE }, parse_term(allocator, string::tformat(
		"λt.λx.[t (λk1.λc.<%d <%d k1 x> c>)]", program.both_function, program.continue_function)));
	// continue first(BothThen(k1, c2), k2, x): both first(k1, c2, k2, x), which
	// is bind(both(continue(k1, x), c2), k2) unless k1 is a Then(a, b); then
	// it is continue first(a, Then(BothThen(b, c2), k2), x). A call waiting
	// beside a second computation wraps an operation's continuation in a
	// BothThen and then in a Then, so these too nest as deep as the calls, and
	// would be passed by every operation; turned, c2 waits in the continuation
	// until the frames below its own call have their value, then is reduced
	// beside the rest of c1 again.
	uint both_first = definitions.add_function("both first", 4, 1);
	self.add_method(program.continue_first_function, { both_then, ANY_TYPE, ANY_TYPE }, parse_term(allocator, string::tformat(
		"λt.λk2.λx.[t (λk1.λc.<%d k1 c k2 x>)]", both_first)));
	self.add_method(both_first, { program.then_type, ANY_TYPE, ANY_TYPE, ANY_TYPE }, parse_term(allocator, string::tformat(
		"λt.λc.λk2.λx.[t (λa.λb.<%d a {%d:0 {%d:0 b c} k2} x>)]", program.continue_first_function, program.then_type, both_then)));
	self.add_method(both_first, { ANY_TYPE, ANY_TYPE, ANY_TYPE, ANY_TYPE }, parse_term(allocator, string::tformat(
		"λk1.λc.λk2.λx.<%d <%d <%d k1 x> c> k2>", program.bind_function, program.both_function, program.continue_function)));
}

// The computations, which do not depend on each other, side by side, each
// value named by its hole, then `rest`: both(c1, both(c2, c3)), whose
// Two(v1, Two(v2, v3)) is taken apart, so that the machine reduces each
// computation after the first beside it. Their operations are still
// performed in order. With fewer than two computations that call a function
// (an operation on its own has nothing to reduce), they go one after the other.
// In the strict form, holdPair(c1, holdPair(c2, c3)) holds the values.
fn Term* Translator.side_by_side(&self, Term*[] computations, String[] holes, Term* rest)
{
	bool strict = self.strict_now();
	uint calling = 0;
	foreach (computation : computations) if (!self.is_performed_here(computation)) calling++;
	if (calling < 2) return self.sequence(computations, holes, rest);
	if (strict)
	{
		self.strict_runtime();
	}
	else
	{
		self.both_runtime();
	}
	uint pairing = strict ? self.program.hold_pair_function : self.program.both_function;
	Allocator allocator = self.allocator;
	sz last = computations.len - 1;
	String[] pairs = alloc::new_array(allocator, String, last);
	Term* paired = computations[last];
	for (sz index = last - 1; index >= 0; index--)
	{
		paired = call_term(allocator, pairing, self.terms({ computations[index], paired }));
		pairs[index] = self.fresh_variable();
	}
	Term* body = strict ? self.embedded(rest) : rest;
	for (sz index = last - 1; index >= 0; index--)
	{
		String second = index == last - 1 ? holes[last] : pairs[index + 1];
		Term* arm = abstract_over(allocator, holes[index], abstract_over(allocator, second, body));
		body = match_term(allocator, self.variable(pairs[index]), self.terms({ arm }));
	}
	// The body takes the pair apart first, so it waits for holdPair.
	if (strict) return application(allocator, abstract_over(allocator, pairs[0], body), paired);
	return self.then(paired, pairs[0], body);
}

// A continuation that gives its value the name `hole` and goes on with the
// computation `rest`: a constructor of a type of its own that holds the other
// variables of `rest`, a method of `continue` for that type, and one of
// `continue first`, which binds `rest` to the continuation after it.
fn Term* Translator.continuation(&self, String hole, Term* rest)
{
	Allocator allocator = self.allocator;
	self.computation_runtime();
	List{String} names;
	names.init(allocator);
	defer names.free();
	rest.collect_free_names(&names);
	List{String} fields;
	fields.init(allocator);
	foreach (name : names)
	{
		if (name != hole && !fields.contains(name)) fields.push(name);
	}
	TypeIndex type = self.added_continuation_type((uint)fields.len());
	String taken = self.fresh_variable();
	String after = self.fresh_variable();
	Term* body = rest;
	Term* first_body = call_term(allocator, self.program.bind_function, self.terms({ rest, self.variable(after) }));
	foreach_r (field : fields)
	{
		body = abstract_over(allocator, field, body);
		first_body = abstract_over(allocator, field, first_body);
	}
	body = match_term(allocator, self.variable(taken), self.terms({ body }));
	body = abstract_over(allocator, taken, abstract_over(allocator, hole, body));
	self.add_method(self.program.continue_function, { type, ANY_TYPE }, body);
	first_body = match_term(allocator, self.variable(taken), self.terms({ first_body }));
	first_body = abstract_over(allocator, taken, abstract_over(allocator, after, abstract_over(allocator, hole, first_body)));
	self.add_method(self.program.continue_first_function, { type, ANY_TYPE, ANY_TYPE }, first_body);
	Term*[] values = alloc::new_array(allocator, Term*, fields.len());
	foreach (index, field : fields) values[index] = self.variable(field);
	return constructor_term(allocator, type, 0, values);
}

