module mito;
import std::collections::list;

struct Parser @private
{
	SyntaxTree* tree;
	uint file;
	Token[] tokens;
	uint at;
	List{uint} pending;            // children of the nodes being built, innermost last
	bool line_break_ends_operand;  // false inside parentheses
	bool in_part;                  // parsing a part of a call, where `1 -2` is two elements
	bool reading_chain_arguments;
	bool chain_input_written;
	SourceError* error;
	List{SourceError}* errors;     // when not null, every error, the parser going on at the next declaration
	Allocator allocator;
}

// Parses the source of one file into `tree` and returns its PROGRAM node. On
// the first error, sets `error` and returns SOURCE_ERROR. `path` names the
// file in errors; `source` must live as long as the tree. With `errors`, the
// parser goes on after an error at the start of the next declaration, a line
// that begins in the first column, and adds every error to `errors`; `error`
// is then the first.
fn uint? parse_file(Allocator allocator, SyntaxTree* tree, String path, String source, SourceError* error,
	List{SourceError}* errors = null)
{
	List{Token} tokens;
	tokens.init(allocator);
	defer tokens.free();
	uint file = (uint)tree.sources.len();
	sz first_comment = tree.comments.len();
	split_into_tokens(allocator, path, source, &tokens, error, &tree.comments)!;
	foreach (&comment : tree.comments.array_view()[first_comment..]) comment.file = file;
	tree.sources.push(source);
	tree.paths.push(path);
	Parser parser = { .tree = tree, .file = file, .tokens = tokens.array_view(), .line_break_ends_operand = true,
		.error = error, .errors = errors, .allocator = allocator };
	parser.pending.init(allocator);
	defer parser.pending.free();
	return parser.parse_program();
}

// Parses `source` as a block, statements and then a result, such as an
// expression typed into a session, and returns the BLOCK node.
fn uint? parse_block_file(Allocator allocator, SyntaxTree* tree, String path, String source, SourceError* error)
{
	List{Token} tokens;
	tokens.init(allocator);
	defer tokens.free();
	split_into_tokens(allocator, path, source, &tokens, error)!;
	uint file = (uint)tree.sources.len();
	tree.sources.push(source);
	tree.paths.push(path);
	Parser parser = { .tree = tree, .file = file, .tokens = tokens.array_view(), .line_break_ends_operand = true,
		.error = error, .allocator = allocator };
	parser.pending.init(allocator);
	defer parser.pending.free();
	uint block = parser.parse_block()!;
	if (!parser.is(END_OF_INPUT)) parser.fail_expected("the end of the input after the result")!;
	return block;
}

fn Token* Parser.current(&self) @inline => &self.tokens[self.at];

// The token `ahead` tokens after the current one, or END_OF_INPUT.
fn Token* Parser.peek(&self, uint ahead) @inline => &self.tokens[min(self.at + ahead, (uint)self.tokens.len - 1)];

fn Token* Parser.advance(&self)
{
	Token* taken = self.current();
	if (taken.kind != END_OF_INPUT) self.at++;
	return taken;
}

fn bool Parser.is(&self, TokenKind kind) @inline => self.current().kind == kind;

fn String Parser.token_text(&self, Token* token) => self.tree.sources[self.file][token.start:token.length];

fn String Parser.current_text(&self) => self.token_text(self.current());

fn bool Parser.foreign_comes(&self)
{
	if (!self.is(NAME) || self.current_text() != "foreign") return false;
	Token* next = self.peek(1);
	if (next.kind != NAME) return false;
	String next_text = self.token_text(next);
	if (next_text == "library" || next_text == "host") return true;
	if (next_text == "pure")
	{
		Token* after = self.peek(2);
		if (after.kind == NAME)
		{
			String after_text = self.token_text(after);
			if (after_text == "library" || after_text == "host") return true;
		}
	}
	return false;
}

fn String Parser.describe(&self, Token* token)
{
	if (token.kind == END_OF_INPUT) return "the end of the source";
	return string::tformat("`%s`", self.tree.sources[self.file][token.start:token.length]);
}

fn uint? Parser.fail(&self, Token* token, String message)
{
	*self.error = { self.tree.paths[self.file], token.line, token.column, message.copy(self.allocator) };
	return SOURCE_ERROR~;
}

// The error at the place of the node `node`.
fn uint? Parser.fail_at(&self, uint node, String message)
{
	SyntaxNode* place = self.tree.node(node);
	Token token = { .line = place.line, .column = place.column };
	return self.fail(&token, message);
}

fn uint? Parser.fail_expected(&self, String what)
{
	return self.fail(self.current(), string::tformat("expected %s, found %s", what, self.describe(self.current())));
}

fn Token*? Parser.expect(&self, TokenKind kind, String what)
{
	if (!self.is(kind))
	{
		self.fail_expected(what)!;
	}
	return self.advance();
}

// A node at `token` whose children are the pending entries from `mark` on.
fn uint Parser.add(&self, SyntaxKind kind, Token* token, uint mark, Token* name = null, long number = 0,
	SourceOperator operator = NONE, Token* qualifier = null)
{
	SyntaxTree* tree = self.tree;
	uint first_child = (uint)tree.children.len();
	for (sz index = mark; index < self.pending.len(); index++) tree.children.push(self.pending[index]);
	uint child_count = (uint)self.pending.len() - mark;
	while (self.pending.len() > mark) self.pending.remove_last();
	tree.nodes.push({
		.kind = kind, .operator = operator, .file = self.file, .line = token.line, .column = token.column,
		.name_start = name ? name.start : 0, .name_length = name ? name.length : 0,
		.qualifier_start = qualifier ? qualifier.start : 0, .qualifier_length = qualifier ? qualifier.length : 0,
		.number = number, .first_child = first_child, .child_count = child_count });
	return (uint)tree.nodes.len() - 1;
}

fn uint Parser.mark(&self) @inline => (uint)self.pending.len();

fn void Parser.keep(&self, uint node) @inline => self.pending.push(node);

// Whether `alias.` comes next: a name, then a `.` and a name with no space between.
fn bool Parser.qualifier_comes(&self)
{
	Token* dot = self.peek(1);
	Token* member = self.peek(2);
	return self.is(NAME) && dot.kind == DOT && !dot.space_before && !member.space_before
		&& (member.kind == NAME || member.kind == CAPITALIZED_NAME);
}

// Takes `alias.` when it comes next, and returns the alias, or null.
fn Token* Parser.take_qualifier(&self)
{
	if (!self.qualifier_comes()) return null;
	Token* module_alias = self.advance();
	self.advance();
	return module_alias;
}

// `module name`, then `import "file.mito" as alias` lines, then the declarations.
fn uint? Parser.parse_program(&self)
{
	Token* first = self.current();
	uint mark = self.mark();
	uint start = self.at;
	if (catch problem = self.parse_header()) self.recover(problem, start, mark)!;
	// Every declaration takes at least one token, and recovering skips at least one, so the loop ends.
	while (!self.is(END_OF_INPUT))
	{
		uint declaration_start = self.at;
		uint declaration_mark = self.mark();
		uint? declaration = self.parse_declaration();
		if (catch problem = declaration)
		{
			self.recover(problem, declaration_start, declaration_mark)!;
			continue;
		}
		self.keep(declaration);
	}
	if (self.errors && self.errors.len() > 0)
	{
		*self.error = (*self.errors)[0];
		return SOURCE_ERROR~;
	}
	return self.add(PROGRAM, first, mark);
}

// After the error `problem` in what began at the token `start`, with the
// pending nodes from `mark` on: without a list of errors, the error again;
// otherwise adds it to the list and goes on at the next declaration, a token
// at the start of a line in the first column other than `end`, at the
// earliest after the first token of what failed.
fn void? Parser.recover(&self, fault problem, uint start, uint mark)
{
	if (!self.errors || problem != SOURCE_ERROR) return problem~;
	self.errors.push(*self.error);
	while (self.pending.len() > mark) self.pending.remove_last();
	self.line_break_ends_operand = true;
	self.in_part = false;
	if (self.at == start) self.advance();
	// Every turn takes a token, so the loop ends.
	while (!self.is(END_OF_INPUT))
	{
		Token* token = self.current();
		if (token.starts_line && token.column == 1 && token.kind != END) return;
		self.advance();
	}
}

// `module name`, then `import "file.mito" as alias` lines.
fn void? Parser.parse_header(&self)
{
	if (self.is(MODULE))
	{
		Token* module_word = self.advance();
		Token* name = self.current();
		if (name.kind != NAME && name.kind != CAPITALIZED_NAME) self.fail_expected("the name of the module")!;
		self.advance();
		self.keep(self.add(MODULE_HEADER, module_word, self.mark(), name));
	}
	// Every import takes tokens, so the loop ends.
	while (self.is(IMPORT))
	{
		Token* import_word = self.advance();
		uint import_mark = self.mark();
		Token* path = self.expect(TEXT, "the file to import, in quotes, such as \"shapes.mito\"")!;
		if (path.length < 3 || self.tree.sources[self.file][path.start + path.length - 1] != '"')
		{
			self.fail(path, "the file to import is a name in quotes, such as \"shapes.mito\"")!;
		}
		Token inside = *path;
		inside.start++;
		inside.length -= 2;
		self.keep(self.add(IMPORT_PATH, path, self.mark(), &inside));
		self.expect(AS, "`as` and the name the imported module goes by")!;
		Token* module_alias = self.expect(NAME, "the name the imported module goes by, which starts with a small letter")!;
		self.keep(self.add(IMPORT, import_word, import_mark, module_alias));
	}
}

fn uint? Parser.parse_declaration(&self)
{
	switch (self.current().kind)
	{
		case ABSTRACT: return self.parse_abstract_type();
		case TYPE: return self.parse_concrete_type();
		case ENUM: return self.parse_enum();
		case EFFECT: return self.parse_effect();
		case NAME:
			if (self.foreign_comes()) return self.parse_foreign();
			if (self.qualifier_comes() || self.peek(1).kind == LEFT_PARENTHESIS) return self.parse_method();
			return self.parse_operator_method();
		case LEFT_PARENTHESIS:
		case UNDERSCORE:
		case MINUS:
			return self.parse_operator_method();
		case EXPORT:
			Token* export = self.advance();
			switch (self.current().kind)
			{
				case ABSTRACT:
				case TYPE:
				case ENUM:
				case EFFECT:
					break;
				case NAME:
					if (self.foreign_comes() || self.qualifier_comes() || self.peek(1).kind == LEFT_PARENTHESIS) break;
					nextcase default;
				default:
					return self.fail(export, "`export` comes before a type, an enum, an effect or a method with a name; "
						"methods of operators belong to every module");
			}
			uint declaration = self.parse_declaration()!;
			self.tree.node(declaration).exported = true;
			return declaration;
		case MODULE:
			return self.fail(self.current(), "`module name` comes first in its file");
		case IMPORT:
			return self.fail(self.current(), "imports come after `module name` and before the declarations");
		default:
			return self.fail_expected("a declaration: `abstract`, `type`, `enum`, `effect` or a method such as `name(x): ... end`");
	}
}

// A type where a type is used, `Shape`, `alias.Shape`, `Option of I64` or
// `Pair of (I64, Text)`, as a node of `kind` at `at`. The arguments after `of`
// are its TYPE_ARGUMENT children, which can have arguments in turn: `Array of
// Option of I64` is `Array of (Option of I64)`.
fn uint? Parser.parse_type_reference(&self, SyntaxKind kind, Token* at)
{
	uint mark = self.mark();
	Token* qualifier = self.take_qualifier();
	Token* type = self.expect(CAPITALIZED_NAME, "a type name, which starts with a capital letter")!;
	if (self.is(OF))
	{
		Token* of = self.advance();
		if (self.is(LEFT_PARENTHESIS))
		{
			self.advance();
			// Every argument takes a token, so the loop ends.
			while (true)
			{
				self.keep(self.parse_type_reference(TYPE_ARGUMENT, self.current())!);
				if (self.is(RIGHT_PARENTHESIS)) break;
				self.expect(COMMA, "`,` or `)` after a type argument")!;
			}
			self.advance();
		}
		else
		{
			self.keep(self.parse_type_reference(TYPE_ARGUMENT, of)!);
		}
	}
	return self.add(kind, at, mark, type, 0, NONE, qualifier);
}

fn Token*? Parser.expect_type_name(&self)
{
	return self.expect(CAPITALIZED_NAME, "a type name, which starts with a capital letter");
}

// `of T` or `of (A, B)` after the name of a type that takes parameters, when it is there.
fn void? Parser.parse_type_parameters(&self)
{
	if (!self.is(OF)) return;
	self.advance();
	if (!self.is(LEFT_PARENTHESIS))
	{
		self.parse_type_parameter()!;
		return;
	}
	self.advance();
	// Every parameter takes a token, so the loop ends.
	while (true)
	{
		self.parse_type_parameter()!;
		if (self.is(RIGHT_PARENTHESIS)) break;
		self.expect(COMMA, "`,` or `)` after a type parameter")!;
	}
	self.advance();
}

fn void? Parser.parse_type_parameter(&self)
{
	uint mark = self.mark();
	Token* parameter = self.expect(CAPITALIZED_NAME, "a type parameter, a capital letter such as `T`")!;
	self.keep(self.add(TYPE_PARAMETER, parameter, mark, parameter));
}

// `is Parent`, when it is there.
fn void? Parser.parse_parent(&self)
{
	if (!self.is(IS)) return;
	Token* is = self.advance();
	uint parent = self.parse_type_reference(PARENT, is)!;
	if (self.tree.node(parent).child_count > 0) self.fail(is, "a parent is an abstract type, which takes no argument")!;
	self.keep(parent);
}

fn uint? Parser.parse_abstract_type(&self)
{
	Token* first = self.advance();
	uint mark = self.mark();
	Token* name = self.expect_type_name()!;
	if (self.is(OF)) self.fail(self.current(), "only a `type` or an `enum` takes a parameter")!;
	self.parse_parent()!;
	if (self.is(COLON)) self.fail(self.current(), "an abstract type has no fields and no constructors")!;
	return self.add(ABSTRACT_TYPE, first, mark, name);
}

// A field's name, and its type when it has one: `x`, `x of I64` or `x of
// Option of T`. A value made with a field of the wrong type performs
// TypeError.typeError.
fn uint? Parser.parse_field(&self)
{
	Token* name = self.expect(NAME, "a field name, which starts with a small letter")!;
	uint mark = self.mark();
	if (self.is(OF))
	{
		Token* of = self.advance();
		self.keep(self.parse_type_reference(TYPE_ANNOTATION, of)!);
	}
	return self.add(FIELD, name, mark, name);
}

fn uint? Parser.parse_concrete_type(&self)
{
	Token* first = self.advance();
	uint mark = self.mark();
	Token* name = self.expect_type_name()!;
	self.parse_type_parameters()!;
	self.parse_parent()!;
	if (self.is(COLON))
	{
		self.advance();
		// Every field takes a token, so the loop ends.
		while (!self.is(END))
		{
			self.keep(self.parse_field()!);
			if (self.is(COMMA)) self.advance();
		}
		self.advance();
	}
	return self.add(CONCRETE_TYPE, first, mark, name);
}

fn uint? Parser.parse_enum(&self)
{
	Token* first = self.advance();
	uint mark = self.mark();
	Token* name = self.expect_type_name()!;
	self.parse_type_parameters()!;
	self.parse_parent()!;
	self.expect(COLON, "`:` before the constructors of the enum")!;
	if (self.is(END)) self.fail(self.current(), "an enum needs at least one constructor")!;
	// Every constructor takes a token, so the loop ends.
	while (!self.is(END))
	{
		uint constructor_mark = self.mark();
		Token* constructor = self.expect(CAPITALIZED_NAME, "a constructor name, which starts with a capital letter, or `end`")!;
		if (self.is(LEFT_PARENTHESIS))
		{
			self.advance();
			while (!self.is(RIGHT_PARENTHESIS))
			{
				self.keep(self.parse_field()!);
				if (!self.is(RIGHT_PARENTHESIS)) self.expect(COMMA, "`,` or `)` after a field")!;
			}
			self.advance();
		}
		self.keep(self.add(CONSTRUCTOR_DECLARATION, constructor, constructor_mark, constructor));
	}
	self.advance();
	return self.add(ENUM_TYPE, first, mark, name);
}

// `effect Name: [multi] operation(parameters) [of Type] ... end`. `multi` and
// the result type are read and not used: every continuation can be resumed any
// number of times, and a result is not checked.
fn uint? Parser.parse_effect(&self)
{
	Token* first = self.advance();
	uint mark = self.mark();
	Token* name = self.expect_type_name()!;
	if (self.is(OF)) self.fail(self.current(), "only a `type` or an `enum` takes a parameter")!;
	self.expect(COLON, "`:` before the operations of the effect")!;
	if (self.is(END)) self.fail(self.current(), "an effect needs at least one operation")!;
	// Every operation takes tokens, so the loop ends.
	while (!self.is(END))
	{
		if (self.is(NAME) && self.current_text() == "multi" && self.peek(1).kind == NAME) self.advance();
		Token* operation = self.expect(NAME, "an operation, such as `read()`, or `end`")!;
		uint operation_mark = self.mark();
		self.expect(LEFT_PARENTHESIS, "`(` and the parameters after the operation's name")!;
		while (!self.is(RIGHT_PARENTHESIS))
		{
			Token* at = self.current();
			uint parameter = self.parse_pattern()!;
			SyntaxKind kind = self.tree.node(parameter).kind;
			if (kind != NAME_PATTERN && kind != WILDCARD) return self.fail(at, "an operation's parameter is a name or `_`");
			self.keep(parameter);
			if (!self.is(RIGHT_PARENTHESIS)) self.expect(COMMA, "`,` or `)` after a parameter")!;
		}
		self.advance();
		if (self.is(OF))
		{
			Token* of = self.advance();
			self.parse_type_reference(RESULT_TYPE, of)!;
		}
		self.keep(self.add(OPERATION_DECLARATION, operation, operation_mark, operation));
	}
	self.advance();
	return self.add(EFFECT_DECLARATION, first, mark, name);
}

// `foreign [pure] library "<lib>" as Name: ... end` or
// `foreign [pure] host Name: ... end`.
// Body members:
//   `handle HandleType [closed by c_close_sym]`
//   `[pure] op(p1 of Type, ...) [of RetType] [symbol "c_sym"]`
fn uint? Parser.parse_foreign(&self)
{
	Token* first = self.advance(); // `foreign`
	uint mark = self.mark();
	long flags = 0;
	if (self.is(NAME) && self.current_text() == "pure")
	{
		flags |= 2;
		self.advance();
	}
	bool is_host = false;
	if (self.is(NAME) && self.current_text() == "host")
	{
		is_host = true;
		flags |= 1;
		self.advance();
	}
	else if (self.is(NAME) && self.current_text() == "library")
	{
		self.advance();
		Token* lib = self.expect(TEXT, "a library name in quotes, such as \"m\" or \"c\"")!;
		self.keep(self.add(TEXT_LITERAL, lib, self.mark(), lib));
		self.expect(AS, "`as` and the effect name for the foreign library")!;
	}
	else
	{
		self.fail_expected("`library` or `host` after `foreign`")!;
	}
	Token* name = self.expect_type_name()!;
	self.expect(COLON, "`:` before the foreign declarations")!;
	if (self.is(END)) self.fail(self.current(), "a foreign block needs at least one operation")!;
	uint op_count = 0;
	// Every member takes tokens, so the loop ends.
	while (!self.is(END))
	{
		if (self.is(HANDLE))
		{
			Token* handle_tok = self.advance();
			uint handle_mark = self.mark();
			Token* handle_name = self.expect_type_name()!;
			if (self.is(NAME) && self.current_text() == "closed")
			{
				self.advance();
				if (!self.is(NAME) || self.current_text() != "by")
				{
					self.fail_expected("`by` after `closed`")!;
				}
				self.advance();
				Token* closer = self.expect(NAME, "the C closer function name after `closed by`")!;
				self.keep(self.add(NAME, closer, self.mark(), closer));
			}
			self.keep(self.add(FOREIGN_HANDLE, handle_tok, handle_mark, handle_name));
			continue;
		}
		long op_flags = 0;
		if (self.is(NAME) && self.current_text() == "pure" && self.peek(1).kind == NAME)
		{
			op_flags = 1;
			self.advance();
		}
		Token* op_tok = self.expect(NAME, "a foreign operation name, `handle`, or `end`")!;
		uint op_mark = self.mark();
		self.expect(LEFT_PARENTHESIS, "`(` and the parameters after the foreign operation's name")!;
		while (!self.is(RIGHT_PARENTHESIS))
		{
			Token* at = self.current();
			uint parameter = self.parse_pattern()!;
			SyntaxKind kind = self.tree.node(parameter).kind;
			if (kind != NAME_PATTERN && kind != WILDCARD)
			{
				return self.fail(at, "a foreign operation's parameter is a name or `_` (with optional `of Type`)");
			}
			self.keep(parameter);
			if (!self.is(RIGHT_PARENTHESIS)) self.expect(COMMA, "`,` or `)` after a parameter")!;
		}
		self.advance();
		if (self.is(OF))
		{
			Token* of = self.advance();
			self.keep(self.parse_type_reference(RESULT_TYPE, of)!);
		}
		if (!is_host && self.is(NAME) && self.current_text() == "symbol")
		{
			self.advance();
			Token* sym = self.expect(TEXT, "a C symbol name in quotes after `symbol`")!;
			self.keep(self.add(TEXT_LITERAL, sym, self.mark(), sym));
		}
		self.keep(self.add(FOREIGN_OPERATION, op_tok, op_mark, op_tok, op_flags));
		op_count++;
	}
	if (op_count == 0) self.fail(self.current(), "a foreign block needs at least one operation")!;
	self.advance();
	return self.add(FOREIGN_DECLARATION, first, mark, name, flags);
}

// Whether `.operation` follows the effect just read, as in `Reader.read()`.
fn bool Parser.operation_comes(&self)
{
	Token* dot = self.current();
	Token* operation = self.peek(1);
	return dot.kind == DOT && !dot.space_before && operation.kind == NAME && !operation.space_before;
}

// `.operation(arguments)` after the effect node `effect`, which starts at `first`.
fn uint? Parser.parse_perform(&self, Token* first, uint effect, bool chain_step = false)
{
	uint mark = self.mark();
	self.keep(effect);
	self.advance();
	Token* operation = self.advance();
	if (self.arguments_come())
	{
		self.parse_arguments()!;
	}
	else if (!chain_step)
	{
		return self.fail_expected("`(` and the arguments of the operation, as in `Reader.read()`");
	}
	if (chain_step && !self.arguments_come()) self.insert_chain_input(mark + 1, first);
	return self.add(PERFORM, first, mark, operation);
}

// `handle expression [with state := initial]: arms end`. An arm is
// `Effect.operation(patterns): block` or `return(pattern): block`.
fn uint? Parser.parse_handle(&self)
{
	Token* first = self.advance();
	uint mark = self.mark();
	bool saved = self.line_break_ends_operand;
	bool saved_part = self.in_part;
	self.line_break_ends_operand = false;
	self.in_part = false;
	self.keep(self.parse_expression()!);
	if (self.is(NAME) && self.current_text() == "with")
	{
		self.advance();
		Token* state = self.expect(NAME, "the name of the handler's state after `with`")!;
		self.expect(BINDS, "`:=` and the first state")!;
		uint state_mark = self.mark();
		self.keep(self.parse_expression()!);
		self.keep(self.add(HANDLER_STATE, state, state_mark, state));
	}
	self.in_part = saved_part;
	self.expect(COLON, "`:` before the arms of the handler")!;
	self.line_break_ends_operand = true;
	defer self.line_break_ends_operand = saved;
	if (self.is(END)) self.fail(self.current(), "a handler needs at least one arm")!;
	// Every arm takes tokens, so the loop ends.
	while (!self.is(END))
	{
		Token* arm = self.current();
		uint arm_mark = self.mark();
		SyntaxKind kind = OPERATION_ARM;
		if (self.is(NAME) && self.current_text() == "return" && self.peek(1).kind == LEFT_PARENTHESIS)
		{
			kind = RETURN_ARM;
			self.advance();
			self.advance();
			self.keep(self.parse_pattern()!);
			self.expect(RIGHT_PARENTHESIS, "`)` after the pattern of the result")!;
		}
		else
		{
			self.keep(self.parse_operation_pattern()!);
		}
		if (self.is(WHEN)) self.fail(self.current(), "an arm of a handler has no guard")!;
		self.expect(COLON, "`:` after the pattern of the arm")!;
		self.keep(self.parse_block(true)!);
		self.keep(self.add(kind, arm, arm_mark));
	}
	self.advance();
	return self.add(HANDLE, first, mark);
}

// `Effect.operation(patterns)` or `alias.Effect.operation(patterns)` in a handler's arm.
fn uint? Parser.parse_operation_pattern(&self)
{
	Token* first = self.current();
	uint mark = self.mark();
	uint effect_mark = self.mark();
	Token* qualifier = self.take_qualifier();
	Token* effect = self.expect(CAPITALIZED_NAME, "an operation such as `Reader.read()`, or `return(value)`")!;
	self.keep(self.add(CAPITALIZED, first, effect_mark, effect, 0, NONE, qualifier));
	if (!self.operation_comes()) return self.fail_expected("`.` and the operation, as in `Reader.read()`");
	self.advance();
	Token* operation = self.advance();
	self.expect(LEFT_PARENTHESIS, "`(` and the patterns of the operation's arguments")!;
	while (!self.is(RIGHT_PARENTHESIS))
	{
		self.keep(self.parse_pattern()!);
		if (!self.is(RIGHT_PARENTHESIS)) self.expect(COMMA, "`,` or `)` after a pattern")!;
	}
	self.advance();
	return self.add(OPERATION_PATTERN, first, mark, operation);
}

// `when condition`, when it is there.
fn void? Parser.parse_guard(&self)
{
	if (!self.is(WHEN)) return;
	Token* when = self.advance();
	uint mark = self.mark();
	bool saved_part = self.in_part;
	self.in_part = false;
	defer self.in_part = saved_part;
	self.keep(self.parse_expression()!);
	self.keep(self.add(GUARD, when, mark));
}

// `of Type` after the parameters of a method, when it is there.
fn void? Parser.parse_result_type(&self)
{
	if (!self.is(OF)) return;
	Token* of = self.advance();
	self.keep(self.parse_type_reference(RESULT_TYPE, of)!);
}

// After the parameters of an operator's method or a function value: refuses a result type.
fn void? Parser.refuse_result_type(&self)
{
	if (self.is(OF))
	{
		self.fail(self.current(), "only a method with a name has a result type (`of I64` after the parameters)")!;
	}
}

// Mitos 1's effect row, `effect Reader` or `effect (Reader, State of I64)`,
// which is read and not checked: the translation finds what a function may
// perform by itself.
fn void? Parser.skip_effect_row(&self)
{
	if (!self.is(EFFECT)) return;
	Token* effect = self.advance();
	uint depth = 0;
	// Every turn takes a token, so the loop ends at the end of the input at the latest.
	while (depth > 0 || (!self.is(COLON) && !self.is(WHEN)))
	{
		if (self.is(END_OF_INPUT)) self.fail(effect, "an effect row ends at the `:` before the body")!;
		if (self.is(LEFT_PARENTHESIS)) depth++;
		if (self.is(RIGHT_PARENTHESIS))
		{
			if (depth == 0) self.fail(self.current(), "an effect row ends at the `:` before the body")!;
			depth--;
		}
		self.advance();
	}
}

// A method of an operator: `(a of Vector) + (b of Vector): ... end`, `a + b:
// ... end`, or for minus before one operand `-(a of Vector): ... end`. The
// node is a METHOD named by the operator.
fn uint? Parser.parse_operator_method(&self)
{
	Token* first = self.current();
	uint mark = self.mark();
	Token* operator;
	if (first.kind == MINUS)
	{
		operator = self.advance();
		self.keep(self.parse_operator_parameter()!);
	}
	else
	{
		self.keep(self.parse_operator_parameter()!);
		operator = self.current();
		switch (operator.kind)
		{
			case PLUS:
			case MINUS:
			case TIMES:
			case SLASH:
			case MOD:
			case EQUALS:
			case LESS:
				break;
			case GREATER:
			case LESS_OR_EQUAL:
			case GREATER_OR_EQUAL:
				return self.fail(operator, "`>`, `<=` and `>=` are derived from `<`: give `<` a method instead");
			case AND:
			case OR:
				return self.fail(operator, "`and` and `or` cannot get methods");
			default:
				return self.fail_expected("`(` after a method name, or an operator that can get methods: + - * / mod = <");
		}
		self.advance();
		self.keep(self.parse_operator_parameter()!);
	}
	self.parse_guard()!;
	self.refuse_result_type()!;
	self.skip_effect_row()!;
	self.expect(COLON, "`:` before the body of the method")!;
	self.keep(self.parse_block()!);
	self.expect(END, "`end` after the result of the method")!;
	return self.add(METHOD, first, mark, operator);
}

// An operand of an operator method's head: a name, `_`, or a pattern in parentheses.
fn uint? Parser.parse_operator_parameter(&self)
{
	Token* token = self.current();
	switch (token.kind)
	{
		case NAME:
			self.advance();
			if (self.is(OF)) return self.fail(self.current(), "a typed operand is written in parentheses: `(a of Vector)`");
			return self.add(NAME_PATTERN, token, self.mark(), token);
		case UNDERSCORE:
			self.advance();
			return self.add(WILDCARD, token, self.mark());
		case LEFT_PARENTHESIS:
			self.advance();
			uint pattern = self.parse_pattern()!;
			self.expect(RIGHT_PARENTHESIS, "`)` after the operand's pattern")!;
			return pattern;
		default:
			return self.fail_expected("an operand of the operator: a name, `_`, or a pattern in parentheses");
	}
}

// `name(parameters) [when guard]: body end`, or `alias.name(...)` for a method
// added to a function of an imported module.
fn uint? Parser.parse_method(&self)
{
	Token* first = self.current();
	Token* qualifier = self.take_qualifier();
	Token* name = self.advance();
	uint mark = self.mark();
	self.expect(LEFT_PARENTHESIS, "`(` and the parameters after the method name")!;
	while (!self.is(RIGHT_PARENTHESIS))
	{
		if (self.is(NAME) && self.peek(1).kind == ELLIPSIS)
		{
			Token* rest = self.advance();
			self.advance();  // `...`
			self.keep(self.add(REST_PATTERN, rest, self.mark(), rest));
			if (!self.is(RIGHT_PARENTHESIS))
			{
				return self.fail(self.current(), "a `rest...` parameter must be the last parameter");
			}
			break;
		}
		self.keep(self.parse_pattern()!);
		if (!self.is(RIGHT_PARENTHESIS)) self.expect(COMMA, "`,` or `)` after a parameter")!;
	}
	self.advance();
	self.parse_result_type()!;
	self.skip_effect_row()!;
	self.parse_guard()!;
	self.expect(COLON, "`:` before the body of the method")!;
	self.keep(self.parse_block()!);
	self.expect(END, "`end` after the result of the method")!;
	return self.add(METHOD, first, mark, name, 0, NONE, qualifier);
}

// Bindings and discarded expressions, then the result. The caller takes what follows.
fn uint? Parser.parse_block(&self, bool followed_by_arms = false)
{
	bool saved = self.line_break_ends_operand;
	bool saved_part = self.in_part;
	self.line_break_ends_operand = true;
	self.in_part = false;
	defer
	{
		self.line_break_ends_operand = saved;
		self.in_part = saved_part;
	}
	Token* first = self.current();
	uint mark = self.mark();
	// Each statement consumes tokens. The last expression supplies the result.
	while (true)
	{
		Token* entry = self.current();
		uint entry_mark = self.mark();
		if ((self.is(NAME) || self.is(UNDERSCORE)) && self.peek(1).kind == BINDS)
		{
			self.advance();
			self.advance();
			self.keep(self.parse_expression()!);
			self.keep(entry.kind == UNDERSCORE ? self.add(DISCARD, entry, entry_mark, null, 1)
				: self.add(BINDING, entry, entry_mark, entry));
			continue;
		}
		if (self.is(LEFT_PARENTHESIS) && self.tuple_binding_comes())
		{
			uint pattern = self.parse_pattern()!;
			if (self.tree.node(pattern).kind != TUPLE_PATTERN)
			{
				return self.fail(entry, "only a name or a tuple of patterns, such as `(x, y)`, is bound with `:=`");
			}
			self.keep(pattern);
			self.advance();
			self.keep(self.parse_expression()!);
			self.keep(self.add(TUPLE_BINDING, entry, entry_mark));
			continue;
		}
		if (self.is(END))
		{
			return self.fail_expected("the result of the block after its bindings");
		}
		self.keep(self.parse_expression()!);
		if (self.is(BINDS))
		{
			return self.fail(self.current(), "only a name or a tuple of patterns, such as `(x, y)`, is bound with `:=`");
		}
		if (!self.current().starts_line || self.is(END) || self.is(END_OF_INPUT)
			|| self.is(RIGHT_PARENTHESIS) || self.is(COMMA) || (followed_by_arms && self.arm_head_comes())) break;
		self.keep(self.add(DISCARD, entry, entry_mark));
	}
	return self.add(BLOCK, first, mark);
}

// An arm head has an exposed colon. Colons inside calls, parentheses and
// nested blocks belong to the expression itself. Look only through this
// logical line, so a following arm does not turn a statement into a head.
fn bool Parser.arm_head_comes(&self)
{
	uint parentheses = 0;
	uint blocks = 0;
	bool continues_line = false;
	for (uint index = self.at; index < self.tokens.len; index++)
	{
		Token* token = &self.tokens[index];
		TokenKind kind = token.kind;
		if (kind == END_OF_INPUT) return false;
		if (parentheses == 0 && blocks == 0 && index > self.at && token.starts_line && !continues_line
			&& kind != COLON && kind != WHEN && kind != OF && kind != AS && kind != OR) return false;
		if (kind == LEFT_PARENTHESIS)
		{
			parentheses++;
			continue;
		}
		if (kind == RIGHT_PARENTHESIS)
		{
			if (parentheses == 0) return false;
			parentheses--;
			continues_line = false;
			continue;
		}
		if (parentheses > 0) continue;
		if (kind == MATCH || kind == HANDLE || kind == CHAIN || kind == DO
			|| (kind == NAME && self.token_text(token) == "gather" && self.peek(index - self.at + 1).kind == COLON)) blocks++;
		if (kind == END)
		{
			if (blocks == 0) return false;
			blocks--;
		}
		if (kind == COLON && blocks == 0) return true;
		continues_line = operator_of(kind) != NONE || kind == MATCHES || kind == TO || kind == WHEN
			|| kind == AS || kind == OF || kind == IN || kind == NOT;
	}
	return false;
}

// Whether the parenthesis at the current token closes before a `:=`, as in
// `(x, y) := point`.
fn bool Parser.tuple_binding_comes(&self)
{
	uint depth = 0;
	for (usz ahead = 0; (usz)self.at + ahead < self.tokens.len; ahead++)
	{
		switch (self.peek((uint)ahead).kind)
		{
			case LEFT_PARENTHESIS:
				depth++;
			case RIGHT_PARENTHESIS:
				depth--;
				if (depth == 0) return self.peek((uint)ahead + 1).kind == BINDS;
			case END_OF_INPUT:
				return false;
			default:
				break;
		}
	}
	return false;
}

fn uint? Parser.parse_expression(&self) => self.parse_binary(PRECEDENCE_OR);

fn uint? Parser.parse_binary(&self, uint lowest, bool piecewise_value = false)
{
	uint left = self.parse_prefix(piecewise_value)!;
	return self.parse_binary_rest(left, lowest, piecewise_value);
}

// Whether `token` is a minus that starts a negative number in a list of
// elements: `1 -2` is two elements, `1 - 2` and `1-2` one subtraction.
fn bool Parser.is_negative_element(&self, Token* token, Token* next)
{
	return token.kind == MINUS && token.space_before && (next.kind == NUMBER || next.kind == DECIMAL_NUMBER) && !next.space_before;
}

// Whether `token` continues an expression with an operator of comparison precedence.
fn bool Parser.is_comparison_next(&self, Token* token)
{
	if (token.starts_line && self.line_break_ends_operand) return false;
	return token.kind == MATCHES || precedence_of(operator_of(token.kind)) == PRECEDENCE_COMPARISON;
}

// Operators after `left` whose precedence is `lowest` or more. `matches` has
// the precedence of a comparison and a pattern on its right; `to` makes a
// range of two sums.
fn uint? Parser.parse_binary_rest(&self, uint left, uint lowest, bool piecewise_value = false)
{
	// Every turn takes an operator, so the loop ends.
	while (true)
	{
		Token* token = self.current();
		SourceOperator operator = operator_of(token.kind);
		if (operator == NONE && token.kind != MATCHES && token.kind != TO) break;
		if (token.starts_line && self.line_break_ends_operand) break;
		if (self.in_part && self.is_negative_element(token, self.peek(1))) break;
		uint precedence = precedence_of(operator);
		if (token.kind == MATCHES) precedence = PRECEDENCE_COMPARISON;
		if (token.kind == TO) precedence = PRECEDENCE_RANGE;
		if (precedence < lowest) break;
		self.advance();
		uint mark = self.mark();
		self.keep(left);
		switch (token.kind)
		{
			case MATCHES:
				self.keep(self.parse_pattern(!piecewise_value)!);
				left = self.add(MATCHES_TEST, token, mark);
			case TO:
				self.keep(self.parse_binary(PRECEDENCE_RANGE + 1, piecewise_value)!);
				left = self.add(RANGE, token, mark);
				Token* after = self.current();
				if (after.kind == TO && !(after.starts_line && self.line_break_ends_operand))
				{
					self.fail(after, "a range has two ends: `a to b`")!;
				}
			default:
				self.keep(self.parse_binary(precedence + 1, piecewise_value)!);
				left = self.add(BINARY, token, mark, null, 0, operator);
		}
		if (precedence == PRECEDENCE_COMPARISON && self.is_comparison_next(self.current()))
		{
			self.fail(self.current(), "comparisons do not chain: write `a < b and b < c`")!;
		}
	}
	Token* after = self.current();
	if (after.kind == DOT && !(after.starts_line && self.line_break_ends_operand))
	{
		self.fail(after, "only the name of an imported module comes before a `.`, as in `shapes.area(c)`")!;
	}
	return left;
}

fn uint? Parser.parse_prefix(&self, bool piecewise_value = false)
{
	Token* token = self.current();
	switch (token.kind)
	{
		case NOT:
			self.advance();
			uint mark = self.mark();
			self.keep(self.parse_binary(PRECEDENCE_COMPARISON, piecewise_value)!);
			return self.add(NOT, token, mark);
		case MINUS:
			self.advance();
			if (self.is(NUMBER) || self.is(DECIMAL_NUMBER)) return self.parse_number(token, true);
			uint mark = self.mark();
			self.keep(self.parse_prefix(piecewise_value)!);
			return self.add(NEGATION, token, mark);
		default:
			return self.parse_postfix();
	}
}

// The number token at the current position, an I64 or an F64, negated when
// `negative`; `at` is where the node starts.
fn uint? Parser.parse_number(&self, Token* at, bool negative)
{
	Token* number = self.advance();
	if (number.kind == DECIMAL_NUMBER)
	{
		double value = bitcast(number.number, double);
		return self.add(DECIMAL, at, self.mark(), null, bitcast(negative ? -value : value, long));
	}
	if (!negative && number.number > (ulong)long::max)
	{
		return self.fail(number, "this number is too large for I64, whose largest value is 9223372036854775807");
	}
	long value = negative ? (long)(0 - number.number) : (long)number.number;
	return self.add(NUMBER, at, self.mark(), null, value);
}

fn uint? Parser.parse_postfix(&self)
{
	return self.parse_calls_after(self.parse_primary()!);
}

// `callee(parts)...` and `callee.member...`: a call's `(` and a dot access `.name`
// follow without a space.
fn uint? Parser.parse_calls_after(&self, uint callee)
{
	// Every turn takes a `(` or `.name`, so the loop ends.
	while (true)
	{
		if (self.arguments_come())
		{
			Token* open = self.current();
			uint mark = self.mark();
			self.keep(callee);
			self.parse_arguments()!;
			uint called = callee;
			callee = self.add(CALL, open, mark);
			// The call starts where its callee does.
			self.tree.node(callee).line = self.tree.node(called).line;
			self.tree.node(callee).column = self.tree.node(called).column;
			if (self.is_unqualified(called, "spread")) callee = self.spread_alternatives(callee)!;
			continue;
		}
		Token* dot = self.current();
		Token* member = self.peek(1);
		if (dot.kind == DOT && !dot.space_before && member.kind == NAME && !member.space_before)
		{
			self.advance();  // `.`
			self.advance();  // member name
			uint mark = self.mark();
			self.keep(callee);
			uint receiver = callee;
			callee = self.add(DOT_ACCESS, member, mark, member);
			self.tree.node(callee).line = self.tree.node(receiver).line;
			self.tree.node(callee).column = self.tree.node(receiver).column;
			continue;
		}
		break;
	}
	return callee;
}

fn bool Parser.arguments_come(&self) => self.is(LEFT_PARENTHESIS) && !self.current().space_before;

// Parses the `(...)` after a callee and keeps its arguments.
fn void? Parser.parse_arguments(&self)
{
	self.advance();
	bool saved = self.line_break_ends_operand;
	bool saved_part = self.in_part;
	self.line_break_ends_operand = false;
	self.in_part = true;
	defer
	{
		self.line_break_ends_operand = saved;
		self.in_part = saved_part;
	}
	// Each argument consumes tokens.
	while (!self.is(RIGHT_PARENTHESIS))
	{
		self.keep(self.parse_part()!);
		if (!self.is(RIGHT_PARENTHESIS)) self.expect(COMMA, "`,` or `)` after an argument")!;
	}
	self.advance();
}

// Whether `node` is the name `word` without `alias.` before it.
fn bool Parser.is_unqualified(&self, uint node, String word)
{
	SyntaxNode* found = self.tree.node(node);
	return found.kind == NAME && found.qualifier_length == 0 && self.tree.name(node) == word;
}

// A node of `kind` at the place of the node `at`, with `children`.
fn uint Parser.node_at(&self, SyntaxKind kind, uint at, uint[] children)
{
	SyntaxNode* place = self.tree.node(at);
	Token token = { .line = place.line, .column = place.column };
	uint mark = self.mark();
	foreach (child : children) self.keep(child);
	return self.add(kind, &token, mark);
}

// `do(): expression end` around the node `expression`.
fn uint Parser.function_around(&self, uint expression)
{
	return self.node_at(FUNCTION, expression, { self.node_at(BLOCK, expression, { expression }) });
}

// `spread(a, b, c)` takes its alternatives one at a time and unevaluated, as
// functions: spread(do(): a end, do(): spread(do(): b end, do(): c end) end),
// a call of the prelude's spread, which evaluates only the alternative chosen.
// `spread(a)` is `a`.
fn uint? Parser.spread_alternatives(&self, uint call)
{
	uint[] written = self.tree.children_of(call);
	if (written.len == 1) return self.fail_at(call, "`spread` needs at least one alternative");
	// Nodes are added below, which can move the children the view shows.
	uint[] alternatives = alloc::new_array(tmem, uint, written.len - 1);
	alternatives[..] = written[1..];
	foreach (alternative : alternatives)
	{
		SyntaxKind kind = self.tree.node(alternative).kind;
		if (kind == ELEMENTS || kind == NAMED_ARGUMENT)
		{
			return self.fail_at(alternative, "an alternative of `spread` is an expression, separated from the next by `,`");
		}
	}
	uint callee = written[0];
	uint result = alternatives[alternatives.len - 1];
	foreach_r (alternative : alternatives[:alternatives.len - 1])
	{
		result = self.node_at(CALL, alternative, { callee, self.function_around(alternative), self.function_around(result) });
	}
	// The outermost call is where `spread` is written.
	if (alternatives.len > 1)
	{
		self.tree.node(result).line = self.tree.node(call).line;
		self.tree.node(result).column = self.tree.node(call).column;
	}
	return result;
}

// `gather: block end`: the call gather(do(): block end) of the prelude's
// gather, the handler of the spreads in the block.
fn uint? Parser.parse_gather(&self, uint callee)
{
	self.advance();
	uint block = self.parse_block()!;
	self.expect(END, "`end` after the result of the gather block")!;
	return self.node_at(CALL, callee, { callee, self.node_at(FUNCTION, block, { block }) });
}

fn bool Parser.starts_element(&self)
{
	switch (self.current().kind)
	{
		case NUMBER:
		case DECIMAL_NUMBER:
		case TEXT:
		case NAME:
		case CAPITALIZED_NAME:
		case TRUE:
		case FALSE:
			return true;
		case LEFT_PARENTHESIS:
			return true;
		case UNDERSCORE:
			return self.reading_chain_arguments;
		case MINUS:
			return self.is_negative_element(self.current(), self.peek(1));
		default:
			return false;
	}
}

// One part of a call: an expression, or elements separated by spaces.
fn uint? Parser.parse_part(&self)
{
	Token* first = self.current();
	if (first.kind == NAME && self.peek(1).kind == BINDS)
	{
		self.advance();
		self.advance();
		uint mark = self.mark();
		self.keep(self.parse_expression()!);
		return self.add(NAMED_ARGUMENT, first, mark, first);
	}
	uint element = self.parse_prefix()!;
	SyntaxKind kind = self.tree.node(element).kind;
	bool has_operator = kind == NOT || kind == NEGATION;
	uint part = self.parse_binary_rest(element, PRECEDENCE_OR)!;
	if (part != element) has_operator = true;
	if (self.is(ELLIPSIS)) return self.fail(self.current(), "`rest...` is not in the machine yet");
	if (!self.starts_element()) return part;
	if (has_operator)
	{
		return self.fail(first, "in a list of elements separated by spaces, an element with an operator "
			"needs parentheses, as in Array((1 + 2) 3)");
	}
	uint mark = self.mark();
	self.keep(element);
	// Every element takes tokens, so the loop ends.
	while (self.starts_element())
	{
		Token* at = self.current();
		uint next = self.parse_prefix()!;
		if (operator_of(self.current().kind) != NONE && !self.is_negative_element(self.current(), self.peek(1)))
		{
			return self.fail(at, "in a list of elements separated by spaces, an element with an operator "
				"needs parentheses, as in Array((1 + 2) 3)");
		}
		self.keep(next);
	}
	if (self.is(ELLIPSIS)) return self.fail(self.current(), "`rest...` is not in the machine yet");
	return self.add(ELEMENTS, first, mark);
}

fn uint? Parser.parse_primary(&self)
{
	Token* token = self.current();
	switch (token.kind)
	{
		case NUMBER:
		case DECIMAL_NUMBER:
			return self.parse_number(token, false);
		case TRUE:
		case FALSE:
			self.advance();
			return self.add(BOOLEAN, token, self.mark(), null, token.kind == TRUE ? 1 : 0);
		case NAME:
			Token* qualifier = self.take_qualifier();
			Token* name = self.advance();
			if (self.is(ELLIPSIS)) return self.fail(self.current(), "`rest...` is not in the machine yet");
			uint named = self.add(name.kind == CAPITALIZED_NAME ? CAPITALIZED : NAME, token, self.mark(), name, 0, NONE, qualifier);
			if (name.kind == CAPITALIZED_NAME && self.operation_comes()) return self.parse_perform(token, named);
			if (self.is(COLON) && self.is_unqualified(named, "gather")) return self.parse_gather(named);
			return named;
		case CAPITALIZED_NAME:
			self.advance();
			uint effect = self.add(CAPITALIZED, token, self.mark(), token);
			if (self.operation_comes()) return self.parse_perform(token, effect);
			return effect;
		case LEFT_PARENTHESIS:
			return self.parse_parenthesized();
		case MATCH:
			return self.parse_match();
		case DO:
			return self.parse_function();
		case CHAIN:
			return self.parse_chain();
		case TEXT:
			self.advance();
			return self.add(TEXT_LITERAL, token, self.mark(), token);
		case HANDLE:
			return self.parse_handle();
		case MODULE:
		case IMPORT:
		case EXPORT:
			return self.fail(token, "`module`, `import` and `export` begin a line at the top level of a file");
		case UNDERSCORE:
			if (self.reading_chain_arguments)
			{
				self.advance();
				self.chain_input_written = true;
				return self.add(CHAIN_INPUT, token, self.mark());
			}
			return self.fail(token, "`_` is a pattern, not a value");
		default:
			return self.fail_expected("an expression");
	}
}

fn uint? Parser.parse_parenthesized(&self)
{
	Token* open = self.advance();
	if (self.is(RIGHT_PARENTHESIS)) return self.fail(open, "`()`, a tuple without parts, is not a value");
	bool saved = self.line_break_ends_operand;
	bool saved_part = self.in_part;
	self.line_break_ends_operand = false;
	self.in_part = false;
	defer
	{
		self.line_break_ends_operand = saved;
		self.in_part = saved_part;
	}
	uint mark = self.mark();
	uint inner = self.parse_expression()!;
	if (self.is(COLON)) return self.parse_piecewise(open, inner);
	if (self.is(COMMA))
	{
		self.keep(inner);
		// Every part takes tokens, so the loop ends.
		while (self.is(COMMA))
		{
			self.advance();
			self.keep(self.parse_expression()!);
		}
		inner = self.add(TUPLE, open, mark);
	}
	self.expect(RIGHT_PARENTHESIS, "`)`")!;
	return inner;
}

// `(condition : value or condition : value or fallback)` uses the same arms
// as a subjectless match, ending with an unconditional arm.
fn uint? Parser.parse_piecewise(&self, Token* open, uint condition)
{
	uint mark = self.mark();
	// Every arm consumes `:`, a value, `or`, and the next expression.
	while (self.is(COLON))
	{
		self.advance();
		uint value = self.parse_binary(PRECEDENCE_OR + 1, true)!;
		uint block = self.node_at(BLOCK, value, { value });
		self.keep(self.node_at(ARM, condition, { condition, block }));
		if (!self.is(OR) || self.peek(1).kind == RIGHT_PARENTHESIS || self.peek(1).kind == END_OF_INPUT)
		{
			return self.fail(self.current(), "a piecewise conditional needs a final fallback after `or`");
		}
		self.advance();
		condition = self.parse_expression()!;
	}
	uint fallback = self.node_at(WILDCARD, condition, {});
	uint block = self.node_at(BLOCK, condition, { condition });
	self.keep(self.node_at(ARM, condition, { fallback, block }));
	self.expect(RIGHT_PARENTHESIS, "`)` after the fallback of the piecewise conditional")!;
	return self.add(PIECEWISE, open, mark);
}

// `match subject: arms end`, `match (a, b): arms end` or `match: arms end`.
fn uint? Parser.parse_match(&self)
{
	Token* first = self.advance();
	uint mark = self.mark();
	bool saved_part = self.in_part;
	self.in_part = false;
	defer self.in_part = saved_part;
	uint subjects = 0;
	if (self.is(LEFT_PARENTHESIS))
	{
		Token* open = self.advance();
		bool saved = self.line_break_ends_operand;
		self.line_break_ends_operand = false;
		uint subject = self.parse_expression()!;
		subjects = 1;
		if (self.is(COLON))
		{
			// These parentheses are part of the subject, rather than a list of subjects.
			subject = self.parse_piecewise(open, subject)!;
		}
		else
		{
			if (self.is(COMMA)) self.keep(subject);
			while (self.is(COMMA))
			{
				self.advance();
				self.keep(self.parse_expression()!);
				subjects++;
			}
			self.expect(RIGHT_PARENTHESIS, "`,` or `)` after a subject")!;
		}
		self.line_break_ends_operand = saved;
		if (subjects == 1) self.keep(self.parse_binary_rest(self.parse_calls_after(subject)!, PRECEDENCE_OR)!);
	}
	else if (!self.is(COLON))
	{
		self.keep(self.parse_expression()!);
		subjects = 1;
	}
	self.expect(COLON, "`:` after the subject of `match`")!;
	bool saved = self.line_break_ends_operand;
	self.line_break_ends_operand = true;
	defer self.line_break_ends_operand = saved;
	if (self.is(END)) self.fail(self.current(), "a match needs at least one arm")!;
	// Every arm takes tokens, so the loop ends.
	while (!self.is(END))
	{
		Token* arm = self.current();
		uint arm_mark = self.mark();
		if (subjects == 0)
		{
			if (self.is(UNDERSCORE) && self.peek(1).kind == COLON)
			{
				self.advance();
				self.keep(self.add(WILDCARD, arm, self.mark()));
			}
			else
			{
				self.keep(self.parse_expression()!);
			}
		}
		else
		{
			uint pattern = self.parse_pattern()!;
			if (subjects > 1 && !self.is_tuple_arm(pattern, subjects))
			{
				return self.fail(arm, string::tformat("an arm of a match on %d subjects is a tuple of %d patterns, "
					"such as (0, _), `_`, or tuples joined by `or`", subjects, subjects));
			}
			self.keep(pattern);
			self.parse_guard()!;
		}
		self.expect(COLON, "`:` after the pattern of the arm")!;
		self.keep(self.parse_block(true)!);
		self.keep(self.add(ARM, arm, arm_mark));
	}
	self.advance();
	return self.add(MATCH, first, mark, null, subjects);
}

// Whether `pattern` is a whole arm of a match on `subjects` subjects: `_`, a
// tuple of that many patterns, or such arms joined by `or`.
fn bool Parser.is_tuple_arm(&self, uint pattern, uint subjects)
{
	SyntaxNode* node = self.tree.node(pattern);
	switch (node.kind)
	{
		case WILDCARD: return node.child_count == 0;
		case TUPLE_PATTERN: return node.child_count == subjects;
		case OR_PATTERN:
			return self.is_tuple_arm(self.tree.child(pattern, 0), subjects) && self.is_tuple_arm(self.tree.child(pattern, 1), subjects);
		default: return false;
	}
}

// `do(a, b): body end`
fn uint? Parser.parse_function(&self)
{
	Token* first = self.advance();
	uint mark = self.mark();
	self.expect(LEFT_PARENTHESIS, "`(` and the parameters after `do`")!;
	while (!self.is(RIGHT_PARENTHESIS))
	{
		Token* parameter = self.current();
		uint parameter_mark = self.mark();
		switch (parameter.kind)
		{
			case NAME:
				self.advance();
				self.parse_type_annotation()!;
				self.keep(self.add(NAME_PATTERN, parameter, parameter_mark, parameter));
			case UNDERSCORE:
				self.advance();
				self.parse_type_annotation()!;
				self.keep(self.add(WILDCARD, parameter, parameter_mark));
			default:
				return self.fail(parameter, "the parameters of a function value are names or `_`");
		}
		if (self.is(ELLIPSIS)) return self.fail(self.current(), "`rest...` is not in the machine yet");
		if (!self.is(RIGHT_PARENTHESIS)) self.expect(COMMA, "`,` or `)` after a parameter")!;
	}
	self.advance();
	self.parse_result_type()!;
	self.skip_effect_row()!;
	self.expect(COLON, "`:` before the body of the function value")!;
	self.keep(self.parse_block()!);
	self.expect(END, "`end` after the result of the function value")!;
	return self.add(FUNCTION, first, mark);
}

// `chain subject: steps end`, with a comma or a line break between steps.
fn uint? Parser.parse_chain(&self)
{
	Token* first = self.advance();
	uint mark = self.mark();
	bool saved_part = self.in_part;
	self.in_part = false;
	defer self.in_part = saved_part;
	bool saved = self.line_break_ends_operand;
	self.line_break_ends_operand = true;
	defer self.line_break_ends_operand = saved;
	self.keep(self.parse_expression()!);
	self.expect(COLON, "`:` after the value that `chain` starts with")!;
	if (self.is(END)) self.fail(self.current(), "a chain needs at least one step")!;
	// Each step consumes at least a name.
	while (true)
	{
		self.keep(self.parse_chain_step()!);
		if (self.is(END)) break;
		if (self.is(COMMA))
		{
			self.advance();
			continue;
		}
		if (!self.current().starts_line || self.is(END_OF_INPUT)) return self.fail_expected("a comma, a line break, or `end` after a chain step");
	}
	self.advance();
	return self.add(CHAIN, first, mark);
}

// A step is one ordinary call, operation or field access with its incoming
// value represented by CHAIN_INPUT. Written placeholders take precedence.
fn uint? Parser.parse_chain_step(&self)
{
	Token* step = self.current();
	uint mark = self.mark();
	if (self.is(DOT))
	{
		self.advance();
		Token* field = self.expect(NAME, "a field name after `.` in a chain step")!;
		if (field.space_before) return self.fail(field, "a field step is written without a space after `.`, as in `.stock`");
		self.keep(self.add(CHAIN_INPUT, step, self.mark(), null, 1));
		return self.add(DOT_ACCESS, step, mark, field);
	}
	if (!self.is(NAME) && !self.is(CAPITALIZED_NAME))
	{
		return self.fail_expected("a chain step such as `.field`, `f(x)`, `Some`, or `Console.print`");
	}
	bool reading_outer = self.reading_chain_arguments;
	bool outer_input_written = self.chain_input_written;
	self.reading_chain_arguments = true;
	self.chain_input_written = false;
	defer
	{
		self.reading_chain_arguments = reading_outer;
		self.chain_input_written = outer_input_written;
	}
	Token* qualifier = self.take_qualifier();
	Token* name = self.advance();
	bool capitalized = name.kind == CAPITALIZED_NAME;
	uint callee = self.add(capitalized ? CAPITALIZED : NAME, step, self.mark(), name, 0, NONE, qualifier);
	if (capitalized && self.operation_comes())
	{
		callee = self.parse_perform(step, callee, true)!;
		if (!self.arguments_come()) return callee;
	}
	// An applied result may be called again. Inject into the final call if
	// none of the argument lists of this step wrote a placeholder.
	while (true)
	{
		self.keep(callee);
		if (self.arguments_come()) self.parse_arguments()!;
		bool last_call = !self.arguments_come();
		if (last_call) self.insert_chain_input(mark + 1, step);
		callee = self.add(CALL, step, mark);
		if (last_call) return callee;
	}
}

fn void Parser.insert_chain_input(&self, uint first_argument, Token* step)
{
	if (self.chain_input_written) return;
	self.pending.insert_at(first_argument, self.add(CHAIN_INPUT, step, self.mark(), null, 1));
}

// `of Type` after a name or `_`, when it is there.
fn void? Parser.parse_type_annotation(&self)
{
	if (!self.is(OF)) return;
	Token* of = self.advance();
	self.keep(self.parse_type_reference(TYPE_ANNOTATION, of)!);
}

// A pattern: `p or q`, then `p as name`. A tuple of patterns `(p, q)` takes
// a tuple apart, except as the whole arm of a match on several subjects.
fn uint? Parser.parse_pattern(&self, bool alternatives = true)
{
	Token* first = self.current();
	uint pattern = self.parse_simple_pattern()!;
	// Every turn takes `or`, so the loop ends.
	while (alternatives && self.is(OR))
	{
		self.advance();
		uint mark = self.mark();
		self.keep(pattern);
		self.keep(self.parse_simple_pattern()!);
		pattern = self.add(OR_PATTERN, first, mark);
	}
	if (self.is(AS))
	{
		self.advance();
		uint mark = self.mark();
		self.keep(pattern);
		Token* name = self.expect(NAME, "a name after `as`")!;
		pattern = self.add(AS_PATTERN, first, mark, name);
	}
	return pattern;
}

fn uint? Parser.parse_simple_pattern(&self)
{
	Token* token = self.current();
	uint mark = self.mark();
	switch (token.kind)
	{
		case UNDERSCORE:
			self.advance();
			self.parse_type_annotation()!;
			return self.add(WILDCARD, token, mark);
		case NUMBER:
		case DECIMAL_NUMBER:
			return self.parse_number(token, false);
		case MINUS:
			self.advance();
			if (!self.is(NUMBER) && !self.is(DECIMAL_NUMBER)) return self.fail_expected("a number after `-` in a pattern");
			return self.parse_number(token, true);
		case TEXT:
			self.advance();
			return self.add(TEXT_LITERAL, token, mark, token);
		case TRUE:
		case FALSE:
			self.advance();
			return self.add(BOOLEAN, token, mark, null, token.kind == TRUE ? 1 : 0);
		case NAME:
			if (self.qualifier_comes())
			{
				Token* qualifier = self.take_qualifier();
				if (!self.is(CAPITALIZED_NAME)) return self.fail_expected("a constructor of the module, such as `shapes.Circle(r)`");
				return self.parse_constructor_pattern(token, mark, qualifier);
			}
			self.advance();
			if (self.is(ELLIPSIS)) return self.fail(self.current(), "`rest...` is not in the machine yet");
			self.parse_type_annotation()!;
			return self.add(NAME_PATTERN, token, mark, token);
		case CAPITALIZED_NAME:
			return self.parse_constructor_pattern(token, mark, null);
		case EQUALS:
		case LESS:
		case LESS_OR_EQUAL:
		case GREATER:
		case GREATER_OR_EQUAL:
			self.advance();
			self.keep(self.parse_binary(PRECEDENCE_ADDITIVE)!);
			return self.add(COMPARISON_PATTERN, token, mark, null, 0, operator_of(token.kind));
		case IN:
			// `in a to b` keeps the two ends; `in r` takes a range value.
			self.advance();
			uint range = self.parse_binary(PRECEDENCE_RANGE)!;
			if (self.tree.node(range).kind == RANGE)
			{
				self.keep(self.tree.child(range, 0));
				self.keep(self.tree.child(range, 1));
			}
			else
			{
				self.keep(range);
			}
			return self.add(RANGE_PATTERN, token, mark);
		case LEFT_PARENTHESIS:
			self.advance();
			uint inner = self.parse_pattern()!;
			if (!self.is(COMMA))
			{
				self.expect(RIGHT_PARENTHESIS, "`)` after the pattern")!;
				return inner;
			}
			self.keep(inner);
			// Every part takes tokens, so the loop ends.
			while (self.is(COMMA))
			{
				self.advance();
				self.keep(self.parse_pattern()!);
			}
			self.expect(RIGHT_PARENTHESIS, "`,` or `)` after a pattern")!;
			return self.add(TUPLE_PATTERN, token, mark);
		default:
			return self.fail_expected("a pattern: a number, a text, `True`, `False`, `_`, a name, a constructor such as "
				"`Some(x)`, or a comparison such as `< 13`");
	}
}

// `Name` or `Name(patterns)`, after `alias.` when `qualifier` is not null; the node starts at `first`.
fn uint? Parser.parse_constructor_pattern(&self, Token* first, uint mark, Token* qualifier)
{
	Token* name = self.advance();
	long parenthesized = 0;
	if (self.is(LEFT_PARENTHESIS))
	{
		self.advance();
		parenthesized = 1;
		while (!self.is(RIGHT_PARENTHESIS))
		{
			self.keep(self.parse_pattern()!);
			if (!self.is(RIGHT_PARENTHESIS)) self.expect(COMMA, "`,` or `)` after a pattern")!;
		}
		self.advance();
	}
	return self.add(CONSTRUCTOR_PATTERN, first, mark, name, parenthesized, NONE, qualifier);
}
