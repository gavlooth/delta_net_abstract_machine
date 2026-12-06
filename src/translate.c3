module mito;
import std::collections::list;
import std::io::file;
import libc;

// Translates a Mito program into what the machine runs: types and generic
// functions in Definitions, and each method's body as a term (term.c3), which
// Definitions.add_method stores as a net through the encoder that the tests use.
//
// Methods and arms. The methods of one function that have the same parameter
// types (a constructor pattern or a literal counts as its type; comparisons and
// guards count as Any) become one machine method; the machine picks it by the
// argument types (rule 1 of "Which arm runs"). Its body tries the arms in
// source order (rule 2), and when all of them fail, the arms of the next most
// specific method (rule 3). That method is known without the arguments: every
// method that accepts arguments the selected method accepts has parameter types
// that the selected method's are subtypes of, so the next one is the most
// specific of those. When the arms can all fail and no method follows, the
// program would need NoMatch (rule 4), which the machine does not have, and the
// translation refuses it.
//
// Patterns become tests on subjects, which are variables of the term: a
// constructor pattern a match node with one arm per constructor of its type, a
// number `(= s 0)`, a comparison `(< s 13)`, and a type that the subject is not
// known to have a call of a function `is T`, whose two methods give True for T
// and False for Any. A match whose remaining arms all need the subject to be of
// type T calls `as T` instead, whose one method takes a T: a subject of another
// type is then a call without a method, as a call of a function with no method
// for its arguments is.

// The module of what every module sees without an alias: the built-in types,
// Bool's constructors and the methods of operators.
const uint EVERY_MODULE = uint::max;
// The owner of the types the translation adds, such as the tuple types; no
// source names them.
const uint ADDED_BY_TRANSLATION = uint::max - 1;

// A constructor by name, for constructor calls, patterns and printing values.
struct ConstructorInfo
{
	String name;
	TypeIndex type;
	ushort tag;
	uint field_count;
	uint declared_in;  // the module that declares it, or EVERY_MODULE
	bool exported;     // its type is exported
	String[] fields;   // the names of its fields, for named arguments
	uint[] field_types;  // the TYPE_ANNOTATION of each field plus one, 0 for a field without a type; empty for none
	uint[] parameter_fields;  // the fields whose type is one of the type's parameters, `value` of `Some(value of T)`: their
	                          // types choose the instance a value is made of; they have no type in field_types
	uint[] parameter_positions;  // for each of parameter_fields, the position of its parameter among the type's
}

// Who declares a type of Definitions.types, at the same index.
struct TypeOwner
{
	uint declared_in;  // or EVERY_MODULE
	bool exported;
}

// A generic function of the source: a module, a name and an arity. A function
// without parameters becomes a machine function of one parameter of type Any,
// which its calls give 0. An operator's function belongs to EVERY_MODULE.
struct FunctionInfo
{
	String name;
	uint arity;
	uint function;  // index into Definitions.functions
	uint declared_in;
	bool exported;
	bool variadic;  // true when the last parameter is `rest...` (receives an Array of trailing args)
}

// `is T` (gives a Bool) and `as T` (gives its argument when it is a T), by type.
struct TypeTestFunction
{
	TypeIndex type;
	bool asserting;  // `as T`
	uint function;
}

// `instance of P` for a type P that takes a parameter (`Translator.instance_finder`).
struct InstanceFinder
{
	TypeIndex type;
	uint function;
}

// A synthesized field-accessor function `.field` for dot syntax (`value.field`).
struct FieldAccessor
{
	String name;
	uint function;
}

struct Program
{
	Allocator allocator;  // terms and names
	Definitions definitions;
	List{Term*} method_bodies;  // by index into Definitions.methods, for the substitution reducer
	List{TypeOwner} type_owners;
	List{ConstructorInfo} constructors;
	List{FunctionInfo} functions;
	List{TypeTestFunction} type_tests;
	List{InstanceFinder} instance_finders;
	List{FieldAccessor} field_accessors;
	Term* expression;           // translate_parts: the expression, a closed term; null for none
	SourceError error;
	List{EffectInfo} effects;
	List{OperationInfo} operations;  // by the index the effect sets use
	List{EffectSite} sites;          // by the number in a Performed
	List{RunSite} run_sites;         // what the translation made where, for the report of a run that stops (report.c3)
	List{MethodPlace} method_places; // where each machine method is written, by index into Definitions.methods
	TypeIndex computation_type;      // 0 until code performs
	TypeIndex request_type;          // 0 until an operation's request is made
	TypeIndex returned_type;
	TypeIndex then_type;             // Then(k1, k2): k1, then k2 with its value
	uint continue_function;
	uint continue_first_function;    // continue first(k1, k2, x): bind(continue(k1, x), k2), turning Thens to the right
	TypeIndex forced_type;
	uint force_function;
	uint bind_function;
	uint unhandled_function;         // `unhandled operation`, without methods: the run ends at a call of it
	uint unlift_function;            // unlift(c): the value of a Done, `unhandled operation` for a Performed
	uint both_function;              // `both`, made on first use for two computations side by side
	bool has_both;
	// The strict form of code that may only fail (effects.c3), made on first use.
	bool has_strict;
	uint hold_function;              // hold(v): Hold(v) once v is a value
	uint hold_pair_function;         // holdPair(a, b): Two(a, b) once both are values
	uint lift_function;              // lift(v): Done(v) once v is a value
	uint negate_function;            // `negate`, made on first use for minus before a number of unknown type
	bool has_negate;
	uint type_of_function;           // `typeOf`, made on first use to return `Type of T` for any value
	bool has_type_of;
	bool collecting;                 // a check: the translation goes on after an error where it can
	List{SourceError} errors;        // a check's errors
	List{PerformingOwner} performing;  // the owners that perform, why and what (effects.c3)
	OutsideOperations outside;       // the prelude's operations that the run command performs (outside.c3)
	List{ForeignBinding} foreign_bindings;  // declared foreign library/host bindings (ffi.c3)
}

// A piece of source of a program made of several pieces, such as the
// definitions a session keeps; `label` names it in errors.
struct SourcePart
{
	String label;
	String source;
}

fn void Program.init(&self, Allocator allocator)
{
	*self = { .allocator = allocator };
	self.definitions.init();
	self.method_bodies.init(allocator);
	self.type_owners.init(allocator);
	self.constructors.init(allocator);
	self.functions.init(allocator);
	self.type_tests.init(allocator);
	self.instance_finders.init(allocator);
	self.field_accessors.init(allocator);
	self.effects.init(allocator);
	self.operations.init(allocator);
	self.sites.init(allocator);
	self.run_sites.init(allocator);
	self.method_places.init(allocator);
	self.errors.init(allocator);
	self.performing.init(allocator);
	self.foreign_bindings.init(allocator);
	for (uint type = 0; type < BUILT_IN_TYPE_COUNT; type++) self.type_owners.push({ EVERY_MODULE, true });
	self.constructors.push({ "False", BOOL_TYPE, FALSE_TAG, 0, EVERY_MODULE, true, {}, {}, {}, {} });
	self.constructors.push({ "True", BOOL_TYPE, TRUE_TAG, 0, EVERY_MODULE, true, {}, {}, {}, {} });
	self.declare_built_in_effects();
	self.outside = NO_OUTSIDE_OPERATIONS;
}

fn void Program.free(&self)
{
	self.definitions.free();
	self.method_bodies.free();
	self.type_owners.free();
	self.constructors.free();
	self.functions.free();
	self.type_tests.free();
	self.instance_finders.free();
	self.field_accessors.free();
	self.effects.free();
	self.operations.free();
	self.sites.free();
	self.run_sites.free();
	self.method_places.free();
	self.errors.free();
	foreach (&each : self.performing) each.operations.free();
	self.performing.free();
	self.foreign_bindings.free();
}

// Parses and translates `source`, a program not read from a file; its imports
// are relative to the working directory; the prelude comes with it unless
// `with_prelude` is false. On the first error, sets `error` and returns
// SOURCE_ERROR.
fn void? Program.translate(&self, Allocator allocator, String source, bool with_prelude = true)
{
	return self.translate_main(allocator, "", source, false, with_prelude, false);
}

// Reads, parses and translates the program in the file at `path` and the files it imports.
fn void? Program.translate_file(&self, Allocator allocator, String path, bool with_prelude = true)
{
	return self.translate_main(allocator, path, "", true, with_prelude, false);
}

// Translates the program in the file at `path` as translate_file does, going
// on after an error where it can: the parser at the next declaration, the
// translation, when the program parses, at the next method. On an error,
// `errors` holds every error found, each once, in the order of the files and
// of the source, and `error` the first.
fn void? Program.check_file(&self, Allocator allocator, String path, bool with_prelude = true)
{
	if (try self.translate_main(allocator, path, "", true, with_prelude, true)) return;
	if (self.errors.len() == 0) self.errors.push(self.error);
	List{SourceError} sorted;
	sorted.init(allocator);
	foreach (error : self.errors)
	{
		sz at = sorted.len();
		bool seen = false;
		foreach_r (index, other : sorted)
		{
			seen = seen || (other.path == error.path && other.line == error.line && other.column == error.column
				&& other.message == error.message);
			if (other.path == error.path && (other.line > error.line || (other.line == error.line && other.column > error.column))) at = index;
		}
		if (!seen) sorted.insert_at(at, error);
	}
	self.errors.free();
	self.errors = sorted;
	self.error = self.errors[0];
	return SOURCE_ERROR~;
}

fn void? Program.translate_main(&self, Allocator allocator, String path, String source, bool from_file, bool with_prelude,
	bool collecting)
{
	if (from_file)
	{
		char[]? read = file::load(allocator, path);
		if (catch read)
		{
			self.init(allocator);
			self.error = { path, 0, 0, "the file cannot be read" };
			return SOURCE_ERROR~;
		}
		source = (String)read;
	}
	String canonical = from_file ? canonical_path(allocator, path) : "";
	EffectMemory memory;
	memory.init(allocator);
	defer memory.free();
	self.init(allocator);
	self.collecting = collecting;
	SyntaxTree tree;
	tree.init(allocator);
	defer tree.free();
	Translator loader;
	loader.init(self, &tree, allocator, &memory);
	loader.with_prelude = with_prelude;
	defer loader.free();
	if (catch error = loader.load_whole(path, canonical, source)) return self.attempt_fault(error);
	// Each attempt translates with what the attempts before found to perform;
	// what is found grows, so the attempts end. Sources and prelude are parsed once above.
	for (uint attempt = 0; attempt < MAX_TRANSLATION_ATTEMPTS; attempt++)
	{
		if (attempt > 0)
		{
			self.free();
			self.init(allocator);
			self.collecting = collecting;
		}
		Translator translator;
		translator.init_from_loaded(&loader, self, &memory);
		defer translator.free();
		fault error = @catch(translator.translate_loaded());
		if (memory.settle()) continue;
		if (error) return self.attempt_fault(error);
		translator.emit_methods();
		return;
	}
	self.error = { path, 0, 0, "the translation did not settle what performs" };
	return SOURCE_ERROR~;
}

fn void? Translator.load_whole(&self, String path, String canonical, String source)
{
	self.load_module(path, canonical, source, 0)!;
	self.load_prelude()!;
	self.failures_handled = self.handles_failures();
}

fn void? Translator.translate_loaded(&self)
{
	self.declare_types()!;
	self.declare_functions()!;
	foreach (index, node : self.tree.nodes)
	{
		if (node.kind != METHOD || self.file_modules[node.file] != 0 || self.name((uint)index) != "main") continue;
		if (self.parameters_of((uint)index).len != 0) continue;
		if (catch problem = self.check_spreads((uint)index)) self.go_on_after(problem)!;
	}
	self.define_methods()!;
}

// A `spread` written in main() or in an expression of a session, the root of
// the run, must be inside a `gather` block or a handler of Spread.choose there,
// as nothing outside can take its choice. A function value is not looked into:
// it may be called inside a gather.
fn void? Translator.check_spreads(&self, uint node)
{
	switch (self.kind(node))
	{
		case FUNCTION:
			return;
		case HANDLE:
			uint[] children = self.tree.children_of(node);
			bool handles_spread = false;
			foreach (arm : children)
			{
				if (self.kind(arm) != OPERATION_ARM) continue;
				uint operation = self.tree.child(arm, 0);
				if (self.name(operation) == "choose" && self.name(self.tree.child(operation, 0)) == "Spread")
				{
					handles_spread = true;
					break;
				}
			}
			// Only the handled expression (children[0]) is inside the handler; state initializers and arms are outside it.
			foreach (index, child : children)
			{
				if (handles_spread && index == 0) continue;
				self.check_spreads(child)!;
			}
			return;
		case CALL:
			uint callee = self.tree.child(node, 0);
			if (self.kind(callee) == NAME && !self.is_qualified(callee) && self.name(callee) == "gather")
			{
				// `gather: ... end` passes a FUNCTION value, which check_spreads skips; check eager arguments of `gather(expr)`.
				foreach (child : self.tree.children_of(node)[1..]) self.check_spreads(child)!;
				return;
			}
			if (self.kind(callee) == NAME && !self.is_qualified(callee) && self.name(callee) == "spread")
			{
				self.fail(node, "this spread is not inside a `gather` block, and nothing around it takes its choice")!;
			}
		default:
			break;
	}
	foreach (child : self.tree.children_of(node)) self.check_spreads(child)!;
}

// The prelude as a module of its own, declared before every other, when the
// program is translated with it.
fn void? Translator.load_prelude(&self)
{
	if (!self.with_prelude) return;
	uint prelude = self.load_module(PRELUDE_PATH, "", PRELUDE, 0)!;
	self.module_order.remove_last();
	self.module_order.insert_at(0, prelude);
	self.prelude_module = prelude;
	self.has_prelude = true;
}

// The fault of the last attempt, which found nothing new to perform.
fn void? Program.attempt_fault(&self, fault error)
{
	if (error == SOURCE_ERROR) return error~;
	self.error = { "", 0, 0, "the translation stopped without finding what performs" };
	return SOURCE_ERROR~;
}

// Translates `parts` as one module without a name, whose imports are relative
// to the working directory, and, when `expression` is not empty, the block
// `expression` in its scope into `self.expression`.
fn void? Program.translate_parts(&self, Allocator allocator, SourcePart[] parts, String expression, bool with_prelude = true)
{
	EffectMemory memory;
	memory.init(allocator);
	defer memory.free();
	self.init(allocator);
	SyntaxTree tree;
	tree.init(allocator);
	defer tree.free();
	Translator loader;
	loader.init(self, &tree, allocator, &memory);
	loader.with_prelude = with_prelude;
	defer loader.free();
	uint block = 0;
	if (catch error = loader.load_parts(parts, expression, &block)) return self.attempt_fault(error);
	for (uint attempt = 0; attempt < MAX_TRANSLATION_ATTEMPTS; attempt++)
	{
		if (attempt > 0)
		{
			self.free();
			self.init(allocator);
		}
		Translator translator;
		translator.init_from_loaded(&loader, self, &memory);
		defer translator.free();
		fault error = @catch(translator.translate_loaded_parts(expression.len > 0, block));
		if (memory.settle()) continue;
		if (error) return self.attempt_fault(error);
		translator.emit_methods();
		return;
	}
	self.error = { "", 0, 0, "the translation did not settle what performs" };
	return SOURCE_ERROR~;
}

fn void? Translator.load_parts(&self, SourcePart[] parts, String expression, uint* block)
{
	self.modules.push({ "", "", "" });
	self.loading.push(0);
	foreach (part : parts) self.load_file(0, part.label, "", part.source, 0)!;
	self.loading.remove_last();
	self.module_order.push(0);
	self.load_prelude()!;
	// The expression is parsed first, as a handler in it can take NoMatch or TypeError.
	if (expression.len > 0) *block = parse_block_file(self.allocator, self.tree, "", expression, &self.program.error)!;
	self.failures_handled = self.handles_failures();
}

fn void? Translator.translate_loaded_parts(&self, bool has_expression, uint block)
{
	self.declare_types()!;
	self.declare_functions()!;
	self.define_methods()!;
	if (!has_expression) return;
	self.check_spreads(block)!;
	self.file_modules.push(0);
	self.file_roots.push(block);
	self.owners.push(EXPRESSION_OWNER);
	self.match_arms_to_check.clear();
	Term* computation = self.computation(block)!;
	self.verify_match_arms_reached()!;
	self.program.expression = self.program.at_the_root(self.allocator, self.is_done(computation) ? computation.fields[0] : computation);
}

// The function `name` with `arity` parameters that `module` declares, or null.
fn FunctionInfo* Program.function_in(&self, uint declared_in, String name, uint arity)
{
	foreach (&function : self.functions)
	{
		if (!function.variadic && function.declared_in == declared_in && function.name == name && function.arity == arity) return function;
	}
	return null;
}

// The term `name()`, a call of the function without parameters `name` of the
// first module, the one translated, or null when there is none.
fn Term* Program.call_without_arguments(&self, Allocator allocator, String name)
{
	FunctionInfo* function = self.function_in(0, name, 0);
	if (!function) return null;
	Term*[] arguments = alloc::new_array(allocator, Term*, 1);
	arguments[0] = number_term(allocator, 0);
	return self.at_the_root(allocator, call_term(allocator, function.function, arguments));
}

// `term` as the root of a run. When the program gives computations anywhere,
// unlift(term): a Performed that comes out, an operation no handler took, ends
// the run at a call of `unhandled operation` without reducing its continuation.
fn Term* Program.at_the_root(&self, Allocator allocator, Term* term)
{
	if (self.computation_type == 0) return term;
	Term*[] arguments = alloc::new_array(allocator, Term*, 1);
	arguments[0] = term;
	return call_term(allocator, self.unlift_function, arguments);
}

// The constructor with `tag` of `type`, or of the type `type` is an instance of.
fn ConstructorInfo* Program.constructor_of(&self, TypeIndex type, ushort tag)
{
	if (type < self.definitions.types.len()) type = self.definitions.types[type].generic;
	foreach (&constructor : self.constructors)
	{
		if (constructor.type == type && constructor.tag == tag) return constructor;
	}
	return null;
}

fn String Program.type_name(&self, TypeIndex type) => self.definitions.text_of(self.definitions.types[type].name);

extern fn ZString realpath(ZString path, char* resolved) @cname("realpath");
extern fn void free_c_memory(void* pointer) @cname("free");

// The absolute path of the file at `path` without `.`, `..` or links, or an
// empty string when there is no such file.
fn String canonical_path(Allocator allocator, String path) @private
{
	ZString resolved = realpath(path.zstr_tcopy(), null);
	if (!resolved) return "";
	defer free_c_memory(resolved);
	return resolved.str_view().copy(allocator);
}

// Writes `value` in Mito notation: 42, 1.5, "a\n", True, Some(3), Red,
// Array(I64, 1 2 3), or "a Function"; a text with its quotes and escapes, as
// it is written in source. Returns false when it is not a value made of
// these, such as a call that no method takes.
fn bool Program.print_value(&self, DString* out, Term* value)
{
	switch (value.kind)
	{
		case NUMBER:
			out.appendf("%d", value.number);
			return true;
		case F64:
			append_f64_value(out, value.f64_number);
			return true;
		case TEXT:
			append_text_literal(out, value.text);
			return true;
		case ABSTRACTION:
			out.append("a Function");
			return true;
		case CONSTRUCTOR:
			ConstructorInfo* constructor = self.constructor_of(value.type, value.tag);
			if (!constructor || constructor.field_count != value.fields.len) return false;
			if (self.is_type_wrapper(value.type) && value.fields.len == 1 && value.fields[0].kind == NUMBER)
			{
				long id = value.fields[0].number;
				if (id >= 0 && (sz)id < self.definitions.types.len())
				{
					out.append(self.type_name((TypeIndex)id));
					return true;
				}
			}
			if (self.is_range(constructor))
			{
				if (!self.print_value(out, value.fields[0])) return false;
				out.append(" to ");
				return self.print_value(out, value.fields[1]);
			}
			out.append(constructor.name);
			if (value.fields.len == 0) return true;
			out.append("(");
			foreach (index, field : value.fields)
			{
				if (index > 0) out.append(", ");
				if (!self.print_value(out, field)) return false;
			}
			out.append(")");
			return true;
		case ARRAY:
			if (!value.constructed || value.element_type >= self.definitions.types.len()) return false;
			out.appendf("Array(%s", self.type_name(value.element_type));
			// An element with an operator needs parentheses, as in the source.
			foreach (index, element : value.elements)
			{
				out.append(index == 0 ? ", " : " ");
				bool range = element.kind == CONSTRUCTOR && self.is_range(self.constructor_of(element.type, element.tag));
				if (range) out.append("(");
				if (!self.print_value(out, element)) return false;
				if (range) out.append(")");
			}
			out.append(")");
			return true;
		default:
			return false;
	}
}

// An F64 as a Mito literal writes it: the fewest significant digits that read
// back as the same number, positional with at least one digit after the point
// when the decimal exponent is from -4 to 15 (`100.0`, `0.0025`), otherwise
// with an exponent without `+` or leading zeros (`1e16`, `2.5e-7`); `inf`,
// `-inf` and `nan`, which have no literal, as a join of texts writes them.
fn void append_f64_value(DString* out, double value)
{
	if (value != value)
	{
		out.append("nan");
		return;
	}
	if (is_infinite(value))
	{
		out.append(value > 0 ? "inf" : "-inf");
		return;
	}
	// "%.*e" gives [-]d.ddde±xx; the loop ends at 17 digits, which always read back.
	char[48] buffer;
	for (CInt precision = 0; precision < 17; precision++)
	{
		libc::snprintf(&buffer, buffer.len, "%.*e", precision, value);
		if (libc::strtod(&buffer, null) == value) break;
	}
	String written = ((ZString)&buffer).str_view();
	if (written[0] == '-')
	{
		out.append_char('-');
		written = written[1..];
	}
	usz e = (usz)written.index_of_char('e')!!;
	DString digits;
	digits.init(tmem);
	foreach (c : written[:e]) if (c != '.') digits.append_char(c);
	String significant = digits.str_view();
	long exponent = 0;
	foreach (c : written[e + 2..]) exponent = exponent * 10 + (long)(c - '0');
	if (written[e + 1] == '-') exponent = -exponent;
	if (exponent < -4 || exponent > 15)
	{
		out.append_char(significant[0]);
		if (significant.len > 1) out.appendf(".%s", significant[1..]);
		out.appendf("e%d", exponent);
		return;
	}
	if (exponent < 0)
	{
		out.append("0.");
		for (long zero = -1; zero > exponent; zero--) out.append_char('0');
		out.append(significant);
		return;
	}
	// The digits before the point, padded with zeros, then those after it, or 0.
	for (long place = 0; place <= exponent; place++) out.append_char(place < significant.len ? significant[place] : '0');
	out.append_char('.');
	out.append((usz)exponent + 1 < significant.len ? significant[exponent + 1..] : "0");
}

fn TypeIndex Program.type_wrapper(&self)
{
	for (sz i = BUILT_IN_TYPE_COUNT; i < self.definitions.types.len(); i++)
	{
		TypeDefinition def = self.definitions.types[i];
		if (def.parameter_count == 1 && def.generic == (TypeIndex)i && self.type_name((TypeIndex)i) == "Type"
			&& i < self.type_owners.len() && self.type_owners[i].exported)
		{
			return (TypeIndex)i;
		}
	}
	return 0;
}

fn bool Program.is_type_wrapper(&self, TypeIndex type)
{
	TypeIndex wrapper = self.type_wrapper();
	if (wrapper == 0 || type >= self.definitions.types.len()) return false;
	return self.definitions.types[type].generic == wrapper;
}

fn ConstructorInfo* Program.range_constructor_info(&self)
{
	foreach (&constructor : self.constructors)
	{
		if (constructor.name == "Range" && constructor.field_count == 2
			&& (constructor.declared_in == ADDED_BY_TRANSLATION || constructor.exported))
		{
			return constructor;
		}
	}
	return null;
}

fn bool Program.is_range(&self, ConstructorInfo* constructor)
{
	if (!constructor || constructor.name != "Range" || constructor.field_count != 2) return false;
	return constructor.declared_in == ADDED_BY_TRANSLATION || constructor.exported;
}

// A name the source can use and the variable of the term it stands for.
struct ScopeEntry @private
{
	String name;
	String variable;
	TypeIndex known_type;  // Any when nothing is known
}

// A pattern still to be tried on a subject.
struct PatternTest @private
{
	String subject;
	uint pattern;
}

// A name a pattern gave to a subject.
struct Named @private
{
	String name;
	String subject;
}

// What a row gives once its patterns and its guard have passed.
enum RowEnding @private
{
	BLOCK_RESULT,   // the result of the block `body`
	CONDITION_RESULT,  // finish testing `conjuncts` with the row's names in scope, then choose a result
	GIVEN_TERM,    // the already translated `otherwise` term
	REST_OF_BLOCK,  // the bindings and result of the block `body` from `block_index` on, with the row's names in scope
}

// One arm of a match, or one method, while its patterns are being translated.
struct Row @private
{
	PatternTest[] tests;
	Named[] named;
	uint condition;  // the guard or the condition, plus one; 0 for none
	uint body;       // a BLOCK node
	uint origin;     // the METHOD or ARM node
	RowEnding ending;
	uint[] conjuncts;
	Term* otherwise;
	sz block_index;
}

// What a translation has established about a subject where a term is built.
struct Fact @private
{
	String subject;
	TypeIndex type;
	int tag;          // -1 when not known
	String[] fields;  // when the tag is known: the variables that hold the fields
}

struct MethodGroup @private
{
	TypeIndex[] types;
	ushort[] variables;  // its type variables written more than once, as words of Definitions.variable_words
	List{uint} methods;  // METHOD nodes in source order
}

// A position of a function's arguments where one of its methods has an
// instance of `generic`, a type that takes a parameter: its calls give the
// argument there to `instance of generic` first (`Translator.generic_call`).
struct InstancePosition @private
{
	uint function;  // index into Definitions.functions
	uint position;
	TypeIndex generic;
}

// A module: one file, or for a session the definitions it keeps.
struct ModuleInfo @private
{
	String name;       // after `module`; empty for a first file without it
	String path;       // as written, for errors
	String canonical;  // for knowing a file imported twice; empty for source not from a file
}

// `import "path" as alias` in the module `importer`.
struct ModuleImport @private
{
	uint importer;
	String alias_name;
	uint imported_module;
	uint node;
}

const uint MAX_MODULES = 256;
const uint MAX_IMPORT_DEPTH = 64;

// Method queued during translation and encoded into Definitions only once
// the effect fixpoint converges.
struct PendingMethod @private
{
	uint function;
	TypeIndex[] types;
	Term* body;
	uint written;
	ushort[] variables;
}

struct Translator @private
{
	Program* program;
	SyntaxTree* tree;
	Allocator allocator;
	List{ScopeEntry} scope;
	List{List{uint}} methods_of_functions;  // METHOD nodes of each entry of Program.functions
	List{InstancePosition} instance_positions;  // of the functions of the program, found before their methods are translated
	List{uint} reached;                     // arms and methods whose body a translation has used
	List{uint} match_arms_to_check;         // ARM nodes seen while compiling the current function or expression
	List{PendingMethod} pending_methods;    // methods queued for Definitions.add_method after convergence
	List{ModuleInfo} modules;
	List{uint} file_modules;                // the module of each file of the tree
	List{uint} file_roots;                  // the PROGRAM node of each file, or the BLOCK of an expression
	List{ModuleImport} imports;
	List{uint} module_order;                // every module after the modules it imports
	List{uint} loading;                     // the modules being loaded, each imported by the one before it
	uint fresh;
	EffectMemory* memory;
	List{uint} owners;                      // the owner whose code is translated, innermost last
	List{Override} overrides;
	List{HandlerContext} handlers;          // the handlers whose arms are translated, innermost last
	String chain_input;                    // the variable for `_` in the current chain step
	uint allow_computation_for;             // the node, plus one, whose translation may be a computation
	bool result_computes;                   // that node's translation is a computation
	bool computing;                         // the bodies of the rows compiled now give computations
	Term* failure;                          // what the rows compiled now give when none matches; null for nothing
	bool with_prelude;                      // load the prelude
	bool has_prelude;                       // the prelude is loaded, as `prelude_module`
	uint prelude_module;
	uint current_node;                      // the node being translated, plus one, for the run sites; 0 for none
	bool failures_handled;                  // a handler arm names NoMatch or TypeError: no code is in the strict form
}

fn void Translator.init(&self, Program* program, SyntaxTree* tree, Allocator allocator, EffectMemory* memory)
{
	*self = { .program = program, .tree = tree, .allocator = allocator, .memory = memory };
	self.scope.init(allocator);
	self.methods_of_functions.init(allocator);
	self.instance_positions.init(allocator);
	self.reached.init(allocator);
	self.match_arms_to_check.init(allocator);
	self.pending_methods.init(allocator);
	self.modules.init(allocator);
	self.file_modules.init(allocator);
	self.file_roots.init(allocator);
	self.imports.init(allocator);
	self.module_order.init(allocator);
	self.loading.init(allocator);
	self.owners.init(allocator);
	self.overrides.init(allocator);
	self.handlers.init(allocator);
}

fn void Translator.init_from_loaded(&self, Translator* loaded, Program* program, EffectMemory* memory)
{
	self.init(program, loaded.tree, loaded.allocator, memory);
	self.with_prelude = loaded.with_prelude;
	self.has_prelude = loaded.has_prelude;
	self.prelude_module = loaded.prelude_module;
	self.failures_handled = loaded.failures_handled;
	foreach (item : loaded.modules) self.modules.push(item);
	foreach (item : loaded.file_modules) self.file_modules.push(item);
	foreach (item : loaded.file_roots) self.file_roots.push(item);
	foreach (item : loaded.imports) self.imports.push(item);
	foreach (item : loaded.module_order) self.module_order.push(item);
}

fn void Translator.free(&self)
{
	self.scope.free();
	foreach (&methods : self.methods_of_functions) methods.free();
	self.methods_of_functions.free();
	self.instance_positions.free();
	self.reached.free();
	self.match_arms_to_check.free();
	self.pending_methods.free();
	self.modules.free();
	self.file_modules.free();
	self.file_roots.free();
	self.imports.free();
	self.module_order.free();
	self.loading.free();
	self.owners.free();
	self.overrides.free();
	self.handlers.free();
}

// The declarations of every file of `module`.
fn void Translator.collect_declarations(&self, uint module_index, List{uint}* declarations)
{
	foreach (file, owner : self.file_modules)
	{
		if (owner != module_index) continue;
		foreach (declaration : self.tree.children_of(self.file_roots[file])) declarations.push(declaration);
	}
}

fn void? Translator.fail(&self, uint node, String message)
{
	SyntaxNode* at = self.tree.node(node);
	self.program.error = { self.tree.path_of(node), at.line, at.column, message.copy(self.allocator) };
	return SOURCE_ERROR~;
}

fn String Translator.name(&self, uint node) @inline => self.tree.name(node);

fn SyntaxKind Translator.kind(&self, uint node) @inline => self.tree.node(node).kind;

fn String Translator.fresh_variable(&self) => string::format(self.allocator, "#%d", self.fresh++);

fn Term* Translator.variable(&self, String name) @inline => free_variable(self.allocator, name);

fn Term*[] Translator.terms(&self, Term*[] items)
{
	Term*[] copy = alloc::new_array(self.allocator, Term*, items.len);
	copy[..] = items[..];
	return copy;
}

