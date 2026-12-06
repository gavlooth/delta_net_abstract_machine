module mito;
import std::io;
import std::collections::list;
import libc;

enum TermKind : char
{
	BOUND_VARIABLE, FREE_VARIABLE, ABSTRACTION, APPLICATION, NUMBER, OPERATION, CONSTRUCTOR, MATCH, CALL,
	ARRAY, LENGTH, AT, F64, TEXT, TEXT_JOIN, UPDATE,
}

// A lambda term with numbers, texts, constructors, calls of generic functions
// and arrays, with De Bruijn indexes so that equal terms are structurally
// equal. It is what the kernel is tested with, not Mito source.
struct Term
{
	TermKind kind;
	union
	{
		uint index;   // BOUND_VARIABLE: abstractions between the variable and its binder
		String name;  // FREE_VARIABLE
		Term* body;   // ABSTRACTION
		struct { Term* function; Term* argument; }               // APPLICATION
		long number;                                             // NUMBER: an I64
		struct { Operation operation; Term* left; Term* right; }  // OPERATION
		struct { TypeIndex type; ushort tag; Term*[] fields; }  // CONSTRUCTOR
		// MATCH: the arm at the constructor's tag is applied to its fields.
		struct { Term* inspected; Term*[] arms; }
		// CALL: a call of the generic function at `function_index` in Definitions.functions.
		struct { uint function_index; Term*[] arguments; }
		// ARRAY: `constructed` once every element is a value of the element type;
		// before that, `element_type` counts only when `element_type_given`. A
		// constructed array always has its element type.
		struct { TypeIndex element_type; bool element_type_given; bool constructed; Term*[] elements; }
		// LENGTH: `array` only, an array or a text. AT: the element of `array` at `position`, from 0.
		// UPDATE: `array` with `value` as its element at `position`.
		struct { Term* array; Term* position; Term* value; }
		double f64_number;                                       // F64
		String text;                                             // TEXT: UTF-8 bytes
		Term*[] parts;                                           // TEXT_JOIN: texts and numbers, joined into one text
	}
}

fn Term* bound_variable(Allocator allocator, uint index)
{
	return alloc::new(allocator, Term, { .kind = BOUND_VARIABLE, .index = index });
}

fn Term* free_variable(Allocator allocator, String name)
{
	return alloc::new(allocator, Term, { .kind = FREE_VARIABLE, .name = name.copy(allocator) });
}

fn Term* abstraction(Allocator allocator, Term* body)
{
	return alloc::new(allocator, Term, { .kind = ABSTRACTION, .body = body });
}

fn Term* application(Allocator allocator, Term* function, Term* argument)
{
	return alloc::new(allocator, Term, { .kind = APPLICATION, .function = function, .argument = argument });
}

fn Term* number_term(Allocator allocator, long number)
{
	return alloc::new(allocator, Term, { .kind = NUMBER, .number = number });
}

fn Term* f64_term(Allocator allocator, double value)
{
	return alloc::new(allocator, Term, { .kind = F64, .f64_number = value });
}

// `bytes` are copied.
fn Term* text_term(Allocator allocator, String bytes)
{
	return alloc::new(allocator, Term, { .kind = TEXT, .text = bytes.copy(allocator) });
}

// `parts` must live as long as the term.
fn Term* text_join_term(Allocator allocator, Term*[] parts)
{
	return alloc::new(allocator, Term, { .kind = TEXT_JOIN, .parts = parts });
}

fn Term* operation_term(Allocator allocator, Operation operation, Term* left, Term* right)
{
	return alloc::new(allocator, Term, { .kind = OPERATION, .operation = operation, .left = left, .right = right });
}

// `fields`, `arms` and `arguments` must live as long as the term.
fn Term* constructor_term(Allocator allocator, TypeIndex type, ushort tag, Term*[] fields)
{
	return alloc::new(allocator, Term, { .kind = CONSTRUCTOR, .type = type, .tag = tag, .fields = fields });
}

fn Term* match_term(Allocator allocator, Term* inspected, Term*[] arms)
{
	return alloc::new(allocator, Term, { .kind = MATCH, .inspected = inspected, .arms = arms });
}

fn Term* call_term(Allocator allocator, uint function_index, Term*[] arguments)
{
	return alloc::new(allocator, Term, { .kind = CALL, .function_index = function_index, .arguments = arguments });
}

fn Term* bool_term(Allocator allocator, bool value)
{
	return constructor_term(allocator, BOOL_TYPE, value ? TRUE_TAG : FALSE_TAG, {});
}

fn Term* array_term(Allocator allocator, TypeIndex element_type, bool element_type_given, bool constructed, Term*[] elements)
{
	return alloc::new(allocator, Term, {
		.kind = ARRAY, .element_type = element_type, .element_type_given = element_type_given,
		.constructed = constructed, .elements = elements });
}

fn Term* length_term(Allocator allocator, Term* array)
{
	return alloc::new(allocator, Term, { .kind = LENGTH, .array = array });
}

fn Term* at_term(Allocator allocator, Term* array, Term* position)
{
	return alloc::new(allocator, Term, { .kind = AT, .array = array, .position = position });
}

fn Term* update_term(Allocator allocator, Term* array, Term* position, Term* value)
{
	return alloc::new(allocator, Term, { .kind = UPDATE, .array = array, .position = position, .value = value });
}

fn bool all_equal(Term*[] these, Term*[] those) @private
{
	if (these.len != those.len) return false;
	foreach (index, term : these)
	{
		if (!term.equals(those[index])) return false;
	}
	return true;
}

fn bool Term.equals(&self, Term* other)
{
	if (self.kind != other.kind) return false;
	switch (self.kind)
	{
		case BOUND_VARIABLE: return self.index == other.index;
		case FREE_VARIABLE: return self.name == other.name;
		case ABSTRACTION: return self.body.equals(other.body);
		case APPLICATION: return self.function.equals(other.function) && self.argument.equals(other.argument);
		case NUMBER: return self.number == other.number;
		case OPERATION:
			return self.operation == other.operation && self.left.equals(other.left) && self.right.equals(other.right);
		case CONSTRUCTOR: return self.type == other.type && self.tag == other.tag && all_equal(self.fields, other.fields);
		case MATCH: return self.inspected.equals(other.inspected) && all_equal(self.arms, other.arms);
		case CALL: return self.function_index == other.function_index && all_equal(self.arguments, other.arguments);
		case ARRAY:
			return self.element_type_given == other.element_type_given && self.constructed == other.constructed
				&& (!self.element_type_given || self.element_type == other.element_type)
				&& all_equal(self.elements, other.elements);
		case LENGTH: return self.array.equals(other.array);
		case AT: return self.array.equals(other.array) && self.position.equals(other.position);
		case UPDATE:
			return self.array.equals(other.array) && self.position.equals(other.position) && self.value.equals(other.value);
		// Equal bits, so that 0.0 and -0.0 differ; every NaN is equal to every other.
		case F64:
			return self.f64_number != self.f64_number ? other.f64_number != other.f64_number
				: bitcast(self.f64_number, long) == bitcast(other.f64_number, long);
		case TEXT: return self.text == other.text;
		case TEXT_JOIN: return all_equal(self.parts, other.parts);
	}
}

// One sign per Operation, in the order of the enum.
const String[*] OPERATION_SIGNS = { "+", "-", "*", "/", "%", "=", "<" };

// Parses the kernel's test notation:
//   λx.λy.x y      abstraction and application; `\` works in place of `λ`
//   42  -7         a number, an I64
//   1.5  -2.0e-3   an F64: digits with a fraction, an exponent or both;
//   +inf.0  -inf.0  +nan.0   the infinities and NaN
//   (+ a b)        an operation on two numbers of one type, with one of
//                  + - * / % = < (% for I64 only); = and < give a Bool
//   {8:1 a b}      the constructor with tag 1 of the type at index 8 in
//                  Definitions.types, with the fields a and b; {2:0} and {2:1}
//                  are the Bools False and True
//   [v f g]        a match on v: f is the arm for tag 0, g for tag 1
//   <0 a b>        a call of the generic function at index 0 in
//                  Definitions.functions with the arguments a and b
//   #[1: a b]      an array whose element type is the type at index 1, with
//                  the elements a and b; #[1:] has none
//   #[a b]         an array whose element type is the most specific type that
//                  all its elements share; it needs at least one element
//   (# v)          the length of the array v, or the characters of the text v
//   (@ v i)        the element of the array v at the index i, from 0
//   (! v i x)      the array v with x as its element at the index i
//   "a\"b é"       a text: UTF-8, with the escapes \" \\ \n \r \t
//   ($ a b)        the text that joins the parts a and b, texts and numbers
// Indexes are not checked against any Definitions.
// Returns null and prints the parser's diagnostic when the source is not a term.
faultdef TERM_PARSE_ERROR, TERM_NUMBER_OUT_OF_RANGE;

struct TermParser @private
{
	String source;
	usz pos;
	Allocator allocator;
	List{String} binders;
	String error_message;
	usz error_column;
	uint depth;
}

const uint MAX_TERM_PARSE_DEPTH = 4096;

fn Term* parse_term(Allocator allocator, String source)
{
	TermParser parser = { .source = source, .allocator = allocator };
	parser.binders.init(mem);
	defer parser.binders.free();
	Term*? term = parser.parse_whole();
	if (catch err = term)
	{
		if (err == TERM_NUMBER_OUT_OF_RANGE)
		{
			io::eprintn("parse error: a number or index in the term is out of range");
		}
		else
		{
			io::eprintfn("parse error at column %d: %s", parser.error_column + 1,
				parser.error_message.len > 0 ? parser.error_message : "unexpected input");
		}
		return null;
	}
	return term;
}

fn Term*? TermParser.parse_whole(&self)
{
	self.skip_space();
	Term* term = self.parse_term_expr()!;
	self.skip_space();
	if (self.pos < self.source.len) return self.fail("unexpected trailing characters")~;
	return term;
}

fn fault TermParser.fail(&self, String message)
{
	if (self.error_message.len == 0)
	{
		self.error_message = message;
		self.error_column = self.pos;
	}
	return TERM_PARSE_ERROR;
}

fn void TermParser.skip_space(&self) @inline
{
	while (self.pos < self.source.len)
	{
		char c = self.source[self.pos];
		if (c != ' ' && c != '\t' && c != '\r' && c != '\n') break;
		self.pos++;
	}
}

fn bool TermParser.starts_with(&self, String prefix) @inline
{
	return self.pos + prefix.len <= self.source.len && self.source[self.pos:prefix.len] == prefix;
}

fn bool TermParser.at_lambda(&self) @inline
{
	if (self.pos >= self.source.len) return false;
	if (self.source[self.pos] == '\\') return true;
	return self.pos + 1 < self.source.len && self.source[self.pos] == 0xCE && self.source[self.pos + 1] == 0xBB;
}

fn bool TermParser.at_atom_start(&self)
{
	self.skip_space();
	if (self.pos >= self.source.len) return false;
	char c = self.source[self.pos];
	return c != ')' && c != '}' && c != ']' && c != '>';
}

fn Term*? TermParser.parse_term_expr(&self)
{
	if (++self.depth > MAX_TERM_PARSE_DEPTH) return self.fail("term is nested too deeply")~;
	defer self.depth--;
	self.skip_space();
	if (self.at_lambda()) return self.parse_abstraction();
	Term* term = self.parse_atom()!;
	for (usz iter = 0; iter <= self.source.len && self.at_atom_start(); iter++)
	{
		Term* arg = self.parse_atom()!;
		term = application(self.allocator, term, arg);
	}
	return term;
}

fn Term*? TermParser.parse_abstraction(&self)
{
	self.skip_space();
	if (self.source[self.pos] == '\\')
	{
		self.pos++;
	}
	else if (self.pos + 1 < self.source.len && self.source[self.pos] == 0xCE && self.source[self.pos + 1] == 0xBB)
	{
		self.pos += 2;
	}
	else
	{
		return self.fail("expected λ or \\")~;
	}
	self.skip_space();
	String binder = self.parse_ident()!;
	self.skip_space();
	if (self.pos >= self.source.len || self.source[self.pos] != '.') return self.fail("expected `.` after binder")~;
	self.pos++;
	self.binders.push(binder);
	defer self.binders.remove_last();
	Term* body = self.parse_term_expr()!;
	return abstraction(self.allocator, body);
}

fn String? TermParser.parse_ident(&self)
{
	self.skip_space();
	usz start = self.pos;
	if (start >= self.source.len) return self.fail("expected an identifier")~;
	char first = self.source[start];
	if (!((first >= 'A' && first <= 'Z') || (first >= 'a' && first <= 'z') || first == '_'))
	{
		return self.fail("expected an identifier")~;
	}
	self.pos++;
	while (self.pos < self.source.len)
	{
		char c = self.source[self.pos];
		if (!((c >= 'A' && c <= 'Z') || (c >= 'a' && c <= 'z') || (c >= '0' && c <= '9') || c == '_')) break;
		self.pos++;
	}
	return self.source[start:self.pos - start];
}

fn String? TermParser.parse_digits(&self)
{
	self.skip_space();
	usz start = self.pos;
	while (self.pos < self.source.len && self.source[self.pos] >= '0' && self.source[self.pos] <= '9') self.pos++;
	if (self.pos == start) return self.fail("expected a number")~;
	return self.source[start:self.pos - start];
}

fn Term*[]? TermParser.parse_atoms_until(&self, char closer, bool require_one)
{
	List{Term*} items;
	items.init(mem);
	defer items.free();
	for (usz iter = 0; iter <= self.source.len; iter++)
	{
		self.skip_space();
		if (self.pos < self.source.len && self.source[self.pos] == closer) break;
		if (self.pos >= self.source.len) return self.fail("unexpected end of term")~;
		items.push(self.parse_atom()!);
	}
	if (require_one && items.len() == 0) return self.fail("expected at least one argument")~;
	if (self.pos >= self.source.len || self.source[self.pos] != closer) return self.fail("expected closing delimiter")~;
	self.pos++;
	Term*[] result = alloc::new_array(self.allocator, Term*, items.len());
	foreach (index, item : items) result[index] = item;
	return result;
}

fn Term*? TermParser.parse_atom(&self)
{
	if (++self.depth > MAX_TERM_PARSE_DEPTH) return self.fail("term is nested too deeply")~;
	defer self.depth--;
	self.skip_space();
	if (self.pos >= self.source.len) return self.fail("expected a term")~;
	if (self.at_lambda()) return self.parse_abstraction();
	char c = self.source[self.pos];
	if (c == '"') return self.parse_text_atom();
	if (c == '{') return self.parse_constructor_atom();
	if (c == '[') return self.parse_match_atom();
	if (c == '<') return self.parse_call_atom();
	if (c == '#' && self.pos + 1 < self.source.len && self.source[self.pos + 1] == '[') return self.parse_array_atom();
	if (c == '(') return self.parse_paren_atom();
	if (self.starts_with("+inf.0") || self.starts_with("-inf.0") || self.starts_with("+nan.0"))
	{
		String lit = self.source[self.pos:6];
		self.pos += 6;
		return f64_term(self.allocator, parse_f64(lit));
	}
	if ((c >= '0' && c <= '9') || (c == '-' && self.pos + 1 < self.source.len && self.source[self.pos + 1] >= '0' && self.source[self.pos + 1] <= '9'))
	{
		return self.parse_number_atom();
	}
	if ((c >= 'A' && c <= 'Z') || (c >= 'a' && c <= 'z') || c == '_')
	{
		String name = self.parse_ident()!;
		for (sz depth = self.binders.len(); depth > 0; depth--)
		{
			if (self.binders[depth - 1] == name) return bound_variable(self.allocator, (uint)(self.binders.len() - depth));
		}
		return free_variable(self.allocator, name);
	}
	return self.fail("unexpected character")~;
}

fn Term*? TermParser.parse_number_atom(&self)
{
	usz start = self.pos;
	if (self.source[self.pos] == '-') self.pos++;
	while (self.pos < self.source.len && self.source[self.pos] >= '0' && self.source[self.pos] <= '9') self.pos++;
	bool is_f64 = false;
	if (self.pos + 1 < self.source.len && self.source[self.pos] == '.'
		&& self.source[self.pos + 1] >= '0' && self.source[self.pos + 1] <= '9')
	{
		is_f64 = true;
		self.pos++;
		while (self.pos < self.source.len && self.source[self.pos] >= '0' && self.source[self.pos] <= '9') self.pos++;
	}
	if (self.pos < self.source.len && self.source[self.pos] == 'e')
	{
		usz exp_start = self.pos + 1;
		if (exp_start < self.source.len && (self.source[exp_start] == '+' || self.source[exp_start] == '-')) exp_start++;
		if (exp_start < self.source.len && self.source[exp_start] >= '0' && self.source[exp_start] <= '9')
		{
			is_f64 = true;
			self.pos = exp_start;
			while (self.pos < self.source.len && self.source[self.pos] >= '0' && self.source[self.pos] <= '9') self.pos++;
		}
	}
	String token = self.source[start:self.pos - start];
	if (is_f64) return f64_term(self.allocator, parse_f64(token));
	long? value = token.to_long();
	if (catch value) return TERM_NUMBER_OUT_OF_RANGE~;
	return number_term(self.allocator, value);
}

fn Term*? TermParser.parse_text_atom(&self)
{
	usz start = self.pos;
	self.pos++;  // opening '"'
	while (self.pos < self.source.len)
	{
		char c = self.source[self.pos];
		if (c == '"')
		{
			self.pos++;
			return text_term(self.allocator, unescape_text(self.source[start:self.pos - start]));
		}
		if (c == '\\')
		{
			if (self.pos + 1 >= self.source.len) return self.fail("unterminated escape sequence")~;
			char esc = self.source[self.pos + 1];
			if (esc != '"' && esc != '\\' && esc != 'n' && esc != 'r' && esc != 't')
			{
				return self.fail("unknown escape sequence")~;
			}
			self.pos += 2;
			continue;
		}
		self.pos++;
	}
	return self.fail("unterminated text literal")~;
}

fn Term*? TermParser.parse_constructor_atom(&self)
{
	self.pos++;  // '{'
	String type_digits = self.parse_digits()!;
	if (self.pos >= self.source.len || self.source[self.pos] != ':') return self.fail("expected `:` in constructor")~;
	self.pos++;
	usz tag_start = self.pos;
	while (self.pos < self.source.len && self.source[self.pos] >= '0' && self.source[self.pos] <= '9') self.pos++;
	if (self.pos == tag_start) return self.fail("expected constructor tag")~;
	String tag_digits = self.source[tag_start:self.pos - tag_start];
	ushort? type_id = type_digits.to_ushort();
	ushort? tag_id = tag_digits.to_ushort();
	if (catch type_id) return TERM_NUMBER_OUT_OF_RANGE~;
	if (catch tag_id) return TERM_NUMBER_OUT_OF_RANGE~;
	Term*[] fields = self.parse_atoms_until('}', false)!;
	return constructor_term(self.allocator, type_id, tag_id, fields);
}

fn Term*? TermParser.parse_match_atom(&self)
{
	self.pos++;  // '['
	Term* inspected = self.parse_atom()!;
	Term*[] arms = self.parse_atoms_until(']', false)!;
	return match_term(self.allocator, inspected, arms);
}

fn Term*? TermParser.parse_call_atom(&self)
{
	self.pos++;  // '<'
	String fn_digits = self.parse_digits()!;
	uint? function_id = fn_digits.to_uint();
	if (catch function_id) return TERM_NUMBER_OUT_OF_RANGE~;
	Term*[] arguments = self.parse_atoms_until('>', true)!;
	return call_term(self.allocator, function_id, arguments);
}

fn Term*? TermParser.parse_array_atom(&self)
{
	self.pos += 2;  // '#['
	self.skip_space();
	usz probe = self.pos;
	while (probe < self.source.len && self.source[probe] >= '0' && self.source[probe] <= '9') probe++;
	if (probe > self.pos && probe < self.source.len && self.source[probe] == ':')
	{
		String type_digits = self.source[self.pos:probe - self.pos];
		self.pos = probe + 1;
		ushort? type_id = type_digits.to_ushort();
		if (catch type_id) return TERM_NUMBER_OUT_OF_RANGE~;
		Term*[] elements = self.parse_atoms_until(']', false)!;
		return array_term(self.allocator, type_id, true, elements.len == 0, elements);
	}
	Term*[] elements = self.parse_atoms_until(']', true)!;
	return array_term(self.allocator, ANY_TYPE, false, false, elements);
}

fn Term*? TermParser.parse_paren_atom(&self)
{
	self.pos++;  // '('
	self.skip_space();
	if (self.pos >= self.source.len) return self.fail("unexpected end after `(`")~;
	char c = self.source[self.pos];
	if (c == '#' && !(self.pos + 1 < self.source.len && self.source[self.pos + 1] == '['))
	{
		self.pos++;
		Term* array = self.parse_atom()!;
		self.skip_space();
		if (self.pos >= self.source.len || self.source[self.pos] != ')') return self.fail("expected `)`")~;
		self.pos++;
		return length_term(self.allocator, array);
	}
	if (c == '@')
	{
		self.pos++;
		Term* array = self.parse_atom()!;
		Term* index = self.parse_atom()!;
		self.skip_space();
		if (self.pos >= self.source.len || self.source[self.pos] != ')') return self.fail("expected `)`")~;
		self.pos++;
		return at_term(self.allocator, array, index);
	}
	if (c == '!')
	{
		self.pos++;
		Term* array = self.parse_atom()!;
		Term* index = self.parse_atom()!;
		Term* value = self.parse_atom()!;
		self.skip_space();
		if (self.pos >= self.source.len || self.source[self.pos] != ')') return self.fail("expected `)`")~;
		self.pos++;
		return update_term(self.allocator, array, index, value);
	}
	if (c == '$')
	{
		self.pos++;
		Term*[] parts = self.parse_atoms_until(')', false)!;
		return text_join_term(self.allocator, parts);
	}
	bool maybe_op = (c == '+' || c == '-' || c == '*' || c == '/' || c == '%' || c == '=' || c == '<')
		&& !self.starts_with("+inf.0") && !self.starts_with("-inf.0") && !self.starts_with("+nan.0")
		&& !(c == '-' && self.pos + 1 < self.source.len && self.source[self.pos + 1] >= '0' && self.source[self.pos + 1] <= '9');
	if (maybe_op)
	{
		usz saved = self.pos;
		String saved_err = self.error_message;
		usz saved_col = self.error_column;
		Operation op;
		foreach (ordinal, sign : OPERATION_SIGNS)
		{
			if (sign[0] == c) op = Operation::from_ordinal(ordinal);
		}
		self.pos++;
		Term*? left = self.parse_atom();
		if (try l = left)
		{
			Term*? right = self.parse_atom();
			if (try r = right)
			{
				self.skip_space();
				if (self.pos < self.source.len && self.source[self.pos] == ')')
				{
					self.pos++;
					return operation_term(self.allocator, op, l, r);
				}
			}
			else if (catch err = right)
			{
				if (err == TERM_NUMBER_OUT_OF_RANGE) return err~;
			}
		}
		else if (catch err = left)
		{
			if (err == TERM_NUMBER_OUT_OF_RANGE) return err~;
		}
		self.pos = saved;
		self.error_message = saved_err;
		self.error_column = saved_col;
	}
	Term* inner = self.parse_term_expr()!;
	self.skip_space();
	if (self.pos >= self.source.len || self.source[self.pos] != ')') return self.fail("expected `)`")~;
	self.pos++;
	return inner;
}

// Prints with generated binder names: a, b, c ... by nesting depth.
fn String Term.to_string(&self, Allocator allocator)
{
	DString out;
	out.init(allocator);
	List{String} free_names;
	free_names.init(mem);
	defer free_names.free();
	self.collect_free_names(&free_names);
	self.print(&out, 0, &free_names);
	return out.str_view();
}

fn void Term.collect_free_names(&self, List{String}* names)
{
	switch (self.kind)
	{
		case BOUND_VARIABLE:
		case NUMBER:
		case F64:
		case TEXT:
			return;
		case FREE_VARIABLE: names.push(self.name);
		case ABSTRACTION: self.body.collect_free_names(names);
		case APPLICATION:
			self.function.collect_free_names(names);
			self.argument.collect_free_names(names);
		case OPERATION:
			self.left.collect_free_names(names);
			self.right.collect_free_names(names);
		case CONSTRUCTOR:
			foreach (field : self.fields) field.collect_free_names(names);
		case MATCH:
			self.inspected.collect_free_names(names);
			foreach (arm : self.arms) arm.collect_free_names(names);
		case CALL:
			foreach (argument : self.arguments) argument.collect_free_names(names);
		case ARRAY:
			foreach (element : self.elements) element.collect_free_names(names);
		case LENGTH:
			self.array.collect_free_names(names);
		case AT:
			self.array.collect_free_names(names);
			self.position.collect_free_names(names);
		case UPDATE:
			self.array.collect_free_names(names);
			self.position.collect_free_names(names);
			self.value.collect_free_names(names);
		case TEXT_JOIN:
			foreach (part : self.parts) part.collect_free_names(names);
	}
}

fn void append_binder_name(DString* out, uint depth, List{String}* free_names) @private
{
	DString name;
	name.init(mem);
	defer name.free();
	if (depth < 26) { name.append_char((char)('a' + depth)); } else { name.appendf("v%d", depth); }
	while (free_names.contains(name.str_view())) name.append_char('_');
	out.append(name.str_view());
}

// A part of a larger term stands alone unless it is an abstraction or an
// application; everything else brings its own brackets or has none to need.
fn bool Term.needs_parentheses(&self) @inline => self.kind == ABSTRACTION || self.kind == APPLICATION;

fn void Term.print_as_part(&self, DString* out, uint depth, List{String}* free_names)
{
	if (self.needs_parentheses()) out.append("(");
	self.print(out, depth, free_names);
	if (self.needs_parentheses()) out.append(")");
}

fn void Term.print(&self, DString* out, uint depth, List{String}* free_names)
{
	switch (self.kind)
	{
		case BOUND_VARIABLE:
			append_binder_name(out, depth - 1 - self.index, free_names);
		case FREE_VARIABLE:
			out.append(self.name);
		case NUMBER:
			out.appendf("%d", self.number);
		case F64:
			append_f64_literal(out, self.f64_number);
		case TEXT:
			append_text_literal(out, self.text);
		case TEXT_JOIN:
			out.append("($");
			foreach (part : self.parts)
			{
				out.append(" ");
				part.print_as_part(out, depth, free_names);
			}
			out.append(")");
		case ABSTRACTION:
			out.append("λ");
			append_binder_name(out, depth, free_names);
			out.append(".");
			self.body.print(out, depth + 1, free_names);
		case APPLICATION:
			bool function_needs_parentheses = self.function.kind == ABSTRACTION;
			if (function_needs_parentheses) out.append("(");
			self.function.print(out, depth, free_names);
			if (function_needs_parentheses) out.append(")");
			out.append(" ");
			self.argument.print_as_part(out, depth, free_names);
		case OPERATION:
			out.appendf("(%s ", OPERATION_SIGNS[self.operation.ordinal]);
			self.left.print_as_part(out, depth, free_names);
			out.append(" ");
			self.right.print_as_part(out, depth, free_names);
			out.append(")");
		case CONSTRUCTOR:
			out.appendf("{%d:%d", self.type, self.tag);
			foreach (field : self.fields)
			{
				out.append(" ");
				field.print_as_part(out, depth, free_names);
			}
			out.append("}");
		case MATCH:
			out.append("[");
			self.inspected.print_as_part(out, depth, free_names);
			foreach (arm : self.arms)
			{
				out.append(" ");
				arm.print_as_part(out, depth, free_names);
			}
			out.append("]");
		case CALL:
			out.appendf("<%d", self.function_index);
			foreach (argument : self.arguments)
			{
				out.append(" ");
				argument.print_as_part(out, depth, free_names);
			}
			out.append(">");
		case ARRAY:
			out.append("#[");
			if (self.element_type_given) out.appendf("%d:", self.element_type);
			foreach (index, element : self.elements)
			{
				if (index > 0 || self.element_type_given) out.append(" ");
				element.print_as_part(out, depth, free_names);
			}
			out.append("]");
		case LENGTH:
			out.append("(# ");
			self.array.print_as_part(out, depth, free_names);
			out.append(")");
		case AT:
			out.append("(@ ");
			self.array.print_as_part(out, depth, free_names);
			out.append(" ");
			self.position.print_as_part(out, depth, free_names);
			out.append(")");
		case UPDATE:
			out.append("(! ");
			self.array.print_as_part(out, depth, free_names);
			out.append(" ");
			self.position.print_as_part(out, depth, free_names);
			out.append(" ");
			self.value.print_as_part(out, depth, free_names);
			out.append(")");
	}
}

fn bool Term.has_free_variable(&self, String name)
{
	switch (self.kind)
	{
		case BOUND_VARIABLE:
		case NUMBER:
		case F64:
		case TEXT:
			return false;
		case FREE_VARIABLE: return self.name == name;
		case ABSTRACTION: return self.body.has_free_variable(name);
		case APPLICATION: return self.function.has_free_variable(name) || self.argument.has_free_variable(name);
		case OPERATION: return self.left.has_free_variable(name) || self.right.has_free_variable(name);
		case CONSTRUCTOR:
			foreach (field : self.fields)
			{
				if (field.has_free_variable(name)) return true;
			}
			return false;
		case MATCH:
			foreach (arm : self.arms)
			{
				if (arm.has_free_variable(name)) return true;
			}
			return self.inspected.has_free_variable(name);
		case CALL:
			foreach (argument : self.arguments)
			{
				if (argument.has_free_variable(name)) return true;
			}
			return false;
		case ARRAY:
			foreach (element : self.elements)
			{
				if (element.has_free_variable(name)) return true;
			}
			return false;
		case LENGTH: return self.array.has_free_variable(name);
		case AT: return self.array.has_free_variable(name) || self.position.has_free_variable(name);
		case UPDATE:
			return self.array.has_free_variable(name) || self.position.has_free_variable(name) || self.value.has_free_variable(name);
		case TEXT_JOIN:
			foreach (part : self.parts)
			{
				if (part.has_free_variable(name)) return true;
			}
			return false;
	}
}

// λname.term: a copy of `term` under a new abstraction that binds its free variable `name`.
fn Term* abstract_over(Allocator allocator, String name, Term* term)
{
	return abstraction(allocator, bind_free_variable(allocator, name, term, 0));
}

fn Term*[] bind_free_variable_in_all(Allocator allocator, String name, Term*[] terms, uint depth) @private
{
	Term*[] bound = alloc::new_array(allocator, Term*, terms.len);
	foreach (index, term : terms) bound[index] = bind_free_variable(allocator, name, term, depth);
	return bound;
}

fn Term* bind_free_variable(Allocator allocator, String name, Term* term, uint depth) @private
{
	switch (term.kind)
	{
		case BOUND_VARIABLE:
		case NUMBER:
		case F64:
		case TEXT:
			return term;
		case FREE_VARIABLE:
			return term.name == name ? bound_variable(allocator, depth) : term;
		case ABSTRACTION:
			return abstraction(allocator, bind_free_variable(allocator, name, term.body, depth + 1));
		case APPLICATION:
			return application(allocator,
				bind_free_variable(allocator, name, term.function, depth),
				bind_free_variable(allocator, name, term.argument, depth));
		case OPERATION:
			return operation_term(allocator, term.operation,
				bind_free_variable(allocator, name, term.left, depth),
				bind_free_variable(allocator, name, term.right, depth));
		case CONSTRUCTOR:
			return constructor_term(allocator, term.type, term.tag, bind_free_variable_in_all(allocator, name, term.fields, depth));
		case MATCH:
			return match_term(allocator, bind_free_variable(allocator, name, term.inspected, depth),
				bind_free_variable_in_all(allocator, name, term.arms, depth));
		case CALL:
			return call_term(allocator, term.function_index, bind_free_variable_in_all(allocator, name, term.arguments, depth));
		case ARRAY:
			return array_term(allocator, term.element_type, term.element_type_given, term.constructed,
				bind_free_variable_in_all(allocator, name, term.elements, depth));
		case LENGTH:
			return length_term(allocator, bind_free_variable(allocator, name, term.array, depth));
		case AT:
			return at_term(allocator, bind_free_variable(allocator, name, term.array, depth),
				bind_free_variable(allocator, name, term.position, depth));
		case UPDATE:
			return update_term(allocator, bind_free_variable(allocator, name, term.array, depth),
				bind_free_variable(allocator, name, term.position, depth), bind_free_variable(allocator, name, term.value, depth));
		case TEXT_JOIN:
			return text_join_term(allocator, bind_free_variable_in_all(allocator, name, term.parts, depth));
	}
}

// The F64 an `f64` token of the test notation stands for.
fn double parse_f64(String text)
{
	switch (text)
	{
		case "+inf.0": return bitcast(0x7FF0_0000_0000_0000UL, double);
		case "-inf.0": return bitcast(0xFFF0_0000_0000_0000UL, double);
		case "+nan.0": return bitcast(0x7FF8_0000_0000_0000UL, double);
	}
	@pool() { return libc::strtod(text.zstr_tcopy(), null); };
}

// Appends the shortest decimal form of the finite `value` that reads back as
// the same F64: what C's "%.Ng" writes for the smallest such N.
fn void append_shortest_f64(DString* out, double value)
{
	char[32] buffer;
	for (CInt precision = 1; precision <= 17; precision++)
	{
		libc::snprintf(&buffer, buffer.len, "%.*g", precision, value);
		if (libc::strtod(&buffer, null) == value) break;
	}
	out.append(((ZString)&buffer).str_view());
}

// Appends `value` in the test notation, which reads back as the same F64: a
// whole number gets ".0" so that it is not read as an I64; every NaN is
// written +nan.0.
fn void append_f64_literal(DString* out, double value)
{
	if (value != value)
	{
		out.append("+nan.0");
		return;
	}
	if (is_infinite(value))
	{
		out.append(value > 0 ? "+inf.0" : "-inf.0");
		return;
	}
	usz start = (usz)out.len();
	append_shortest_f64(out, value);
	String digits = out.str_view()[start..];
	if (!digits.contains_char('.') && !digits.contains_char('e')) out.append(".0");
}

// The bytes a `text` token of the test notation stands for: the token without
// its quotes, with \" \\ \n \r \t replaced by what they stand for. The result
// lives in the temporary allocator.
fn String unescape_text(String token)
{
	DString bytes;
	bytes.init(tmem);
	String inside = token[1:token.len - 2];
	for (usz at = 0; at < inside.len; at++)
	{
		char byte = inside[at];
		if (byte != '\\')
		{
			bytes.append_char(byte);
			continue;
		}
		at++;
		if (at >= inside.len) break;
		switch (inside[at])
		{
			case 'n': bytes.append_char('\n');
			case 'r': bytes.append_char('\r');
			case 't': bytes.append_char('\t');
			default: bytes.append_char(inside[at]);
		}
	}
	return bytes.str_view();
}

// Appends `bytes` as a text literal of the test notation, which reads back as
// the same bytes.
fn void append_text_literal(DString* out, String bytes)
{
	out.append_char('"');
	foreach (byte : bytes)
	{
		switch (byte)
		{
			case '"': out.append("\\\"");
			case '\\': out.append("\\\\");
			case '\n': out.append("\\n");
			case '\r': out.append("\\r");
			case '\t': out.append("\\t");
			default: out.append_char(byte);
		}
	}
	out.append_char('"');
}
