module mito;
import std::collections::list;

// Recursive descent over the tokens of lexer.c3, with precedence climbing for
// operators. The syntax tree is one array of nodes; a node's children are a
// run of node indexes in SyntaxTree.children.
//
// Line breaks: an operator at the start of a line does not continue the
// expression above it, except inside parentheses. So a match arm such as
// `< 20: ...` on a new line starts a new arm, and an expression that goes on
// over several lines ends its lines with the operator.

enum SyntaxKind : char
{
	PROGRAM,                  // declarations
	ABSTRACT_TYPE,            // name; [PARENT]
	CONCRETE_TYPE,            // name; TYPE_PARAMETER* [PARENT] FIELD*
	ENUM_TYPE,                // name; TYPE_PARAMETER* [PARENT] CONSTRUCTOR_DECLARATION+
	PARENT,                   // name: the type after `is`
	FIELD,                    // name; [TYPE_ANNOTATION]
	CONSTRUCTOR_DECLARATION,  // name; FIELD*
	METHOD,                   // name; pattern* [RESULT_TYPE] [GUARD] BLOCK
	GUARD,                    // expression: the condition after `when`
	BLOCK,                    // (BINDING | TUPLE_BINDING | DISCARD)* expression
	BINDING,                  // name; expression
	NUMBER,                   // number
	BOOLEAN,                  // number: 1 for True, 0 for False
	NAME,                     // name: starts with a small letter
	CAPITALIZED,              // name: a type or a constructor
	BINARY,                   // operator; left right
	NOT,                      // expression
	NEGATION,                 // expression: minus before something that is not a number
	CALL,                     // callee part*
	ELEMENTS,                 // element element+: one part made of elements separated by spaces
	MATCH,                    // number: how many subjects; subject* ARM+
	ARM,                      // pattern, or condition in a match without subject; [GUARD] BLOCK
	FUNCTION,                 // `do`: parameter* BLOCK, each parameter a NAME_PATTERN or WILDCARD
	CHAIN,                    // subject step+
	WILDCARD,                 // [TYPE_ANNOTATION]
	NAME_PATTERN,             // name; [TYPE_ANNOTATION]
	TYPE_ANNOTATION,          // name: the type after `of`; TYPE_ARGUMENT*
	CONSTRUCTOR_PATTERN,      // name; pattern*; number 1 when written with parentheses
	COMPARISON_PATTERN,       // operator; expression
	RANGE_PATTERN,            // low high
	OR_PATTERN,               // pattern pattern
	AS_PATTERN,               // name; pattern
	TUPLE_PATTERN,            // pattern pattern+
	MATCHES_TEST,             // value pattern: `value matches pattern`, a Bool
	MODULE_HEADER,            // name: `module name`
	IMPORT,                   // name: the alias; IMPORT_PATH
	IMPORT_PATH,              // name: the file to import, without the quotes
	NAMED_ARGUMENT,           // name; expression: `name := value` in a constructor call
	TUPLE,                    // expression expression+: `(3, 4)`
	TUPLE_BINDING,            // TUPLE_PATTERN expression: `(x, y) := value` in a block
	RANGE,                    // low high: `1 to 9`
	EFFECT_DECLARATION,       // name; OPERATION_DECLARATION+
	OPERATION_DECLARATION,    // name; parameter*, each a NAME_PATTERN or WILDCARD
	PERFORM,                  // name: the operation; CAPITALIZED: the effect, then part*
	HANDLE,                   // expression [HANDLER_STATE] (OPERATION_ARM | RETURN_ARM)+
	HANDLER_STATE,            // name; expression: `with state := initial`
	OPERATION_ARM,            // OPERATION_PATTERN BLOCK
	OPERATION_PATTERN,        // name: the operation; CAPITALIZED: the effect, then pattern*
	RETURN_ARM,               // pattern BLOCK: `return(value): ...`
	RESULT_TYPE,              // name: the type after `of` in a method's head; TYPE_ARGUMENT*
	DECIMAL,                  // number: the bits of an F64
	TEXT_LITERAL,             // name: the literal with its quotes and escapes, as written
	TYPE_ARGUMENT,            // name: the argument of a type, `I64` in `Option of I64`, each of `(I64, Text)` in `Pair of (I64, Text)`; TYPE_ARGUMENT*
	TYPE_PARAMETER,           // name: the parameter of a type, `T` in `type Box of T`, each of `(A, B)` in `type Pair of (A, B)`
	DOT_ACCESS,               // name: field or method name; child 0: receiver expression (`expr.field`, `expr.method(args)`)
	REST_PATTERN,             // name: `rest...` trailing parameter of a method, receives an Array
	FOREIGN_DECLARATION,      // name: effect name; number: bit 0 = host, bit 1 = pure; [TEXT_LITERAL lib] FOREIGN_HANDLE* FOREIGN_OPERATION+
	FOREIGN_HANDLE,           // name: handle type name; [NAME closer]
	FOREIGN_OPERATION,        // name: operation name; number: 1 if pure; param* [RESULT_TYPE] [TEXT_LITERAL symbol]
	DISCARD,                  // expression; number: 1 for `_ := expression`, 0 for a bare statement
	PIECEWISE,                // ARM+ with a WILDCARD fallback; same children as a subjectless MATCH
	CHAIN_INPUT,              // the step input; number: 1 when inserted by the parser, 0 when written `_`
}

const String[*] SYNTAX_WORDS = {
	"program", "abstract", "type", "enum", "is", "field", "constructor", "method", "when", "block", ":=", "number", "boolean",
	"name", "capitalized", "binary", "not", "negate", "call", "elements", "match", "arm", "do", "chain", "_", "name",
	"of", "pattern", "comparison", "in", "or", "as", "tuple", "matches", "module", "import", "path", "named", "tuple", ":=",
	"to", "effect", "operation", "perform", "handle", "with", "arm", "operation", "return", "result", "f64", "text", "of", "of", "dot", "rest",
	"foreign", "handle", "operation", "discard", "piecewise", "chain input",
};

enum SourceOperator : char
{
	NONE, ADD, SUBTRACT, MULTIPLY, DIVIDE, REMAINDER, EQUAL, LESS, LESS_OR_EQUAL, GREATER, GREATER_OR_EQUAL, AND, OR,
}

const String[*] SOURCE_OPERATOR_SIGNS = { "", "+", "-", "*", "/", "mod", "=", "<", "<=", ">", ">=", "and", "or" };

// Precedences, lowest first. `not` takes a comparison and is taken by `and`.
const uint PRECEDENCE_OR = 1;
const uint PRECEDENCE_AND = 2;
const uint PRECEDENCE_COMPARISON = 3;
const uint PRECEDENCE_RANGE = 4;
const uint PRECEDENCE_ADDITIVE = 5;
const uint PRECEDENCE_MULTIPLICATIVE = 6;

fn uint precedence_of(SourceOperator operator)
{
	switch (operator)
	{
		case OR: return PRECEDENCE_OR;
		case AND: return PRECEDENCE_AND;
		case EQUAL:
		case LESS:
		case LESS_OR_EQUAL:
		case GREATER:
		case GREATER_OR_EQUAL:
			return PRECEDENCE_COMPARISON;
		case ADD:
		case SUBTRACT:
			return PRECEDENCE_ADDITIVE;
		case MULTIPLY:
		case DIVIDE:
		case REMAINDER:
			return PRECEDENCE_MULTIPLICATIVE;
		case NONE:
			return 0;
	}
}

fn SourceOperator operator_of(TokenKind kind)
{
	switch (kind)
	{
		case PLUS: return ADD;
		case MINUS: return SUBTRACT;
		case TIMES: return MULTIPLY;
		case SLASH: return DIVIDE;
		case MOD: return REMAINDER;
		case EQUALS: return EQUAL;
		case LESS: return LESS;
		case LESS_OR_EQUAL: return LESS_OR_EQUAL;
		case GREATER: return GREATER;
		case GREATER_OR_EQUAL: return GREATER_OR_EQUAL;
		case AND: return AND;
		case OR: return OR;
		default: return NONE;
	}
}

struct SyntaxNode
{
	SyntaxKind kind;
	SourceOperator operator;
	bool exported;           // a declaration written after `export`
	uint file;               // index into SyntaxTree.sources
	uint line;
	uint column;
	uint name_start;         // the node's name, where it has one, in its file's source
	uint name_length;
	uint qualifier_start;    // the module alias of `alias.name`, where it has one
	uint qualifier_length;
	long number;
	uint first_child;        // index into SyntaxTree.children
	uint child_count;
}

// The syntax of every file of a program; node indexes are shared by all files.
struct SyntaxTree
{
	List{String} sources;  // not owned
	List{String} paths;    // as the files were named, for errors; empty for source not from a file
	List{SyntaxNode} nodes;
	List{uint} children;
	List{Comment} comments;  // of every file, in the order of the files and then of the source
}

fn void SyntaxTree.init(&self, Allocator allocator)
{
	*self = {};
	self.sources.init(allocator);
	self.paths.init(allocator);
	self.nodes.init(allocator);
	self.children.init(allocator);
	self.comments.init(allocator);
}

fn void SyntaxTree.free(&self)
{
	self.sources.free();
	self.paths.free();
	self.nodes.free();
	self.children.free();
	self.comments.free();
}

fn SyntaxNode* SyntaxTree.node(&self, uint node) @inline => &self.nodes[node];

fn String SyntaxTree.name(&self, uint node)
{
	SyntaxNode* found = &self.nodes[node];
	return self.sources[found.file][found.name_start:found.name_length];
}

// The module alias before the name, or empty.
fn String SyntaxTree.qualifier(&self, uint node)
{
	SyntaxNode* found = &self.nodes[node];
	return self.sources[found.file][found.qualifier_start:found.qualifier_length];
}

fn String SyntaxTree.path_of(&self, uint node) => self.paths[self.nodes[node].file];

fn uint[] SyntaxTree.children_of(&self, uint node)
{
	SyntaxNode* found = &self.nodes[node];
	return self.children.array_view()[found.first_child:found.child_count];
}

fn uint SyntaxTree.child(&self, uint node, uint index) => self.children_of(node)[index];

// The tree below `node` as nested parentheses, for tests: `(method fact (name n) (block ...))`.
fn String SyntaxTree.to_text(&self, Allocator allocator, uint node)
{
	DString out;
	out.init(allocator);
	self.print(&out, node);
	return out.str_view();
}

fn void SyntaxTree.print_name(&self, DString* out, uint node)
{
	if (self.node(node).qualifier_length > 0) out.appendf("%s.", self.qualifier(node));
	out.append(self.name(node));
}

fn void SyntaxTree.print(&self, DString* out, uint node)
{
	SyntaxNode* found = self.node(node);
	switch (found.kind)
	{
		case NUMBER:
			out.appendf("%d", found.number);
			return;
		case DECIMAL:
			append_f64_value(out, bitcast(found.number, double));
			return;
		case TEXT_LITERAL:
			out.append(self.name(node));
			return;
		case BOOLEAN:
			out.append(found.number == 1 ? "True" : "False");
			return;
		case NAME:
		case CAPITALIZED:
			self.print_name(out, node);
			return;
		case CHAIN_INPUT:
			out.append(found.number == 0 ? "_" : "<input>");
			return;
		case FIELD:
			if (found.child_count > 0) break;
			self.print_name(out, node);
			return;
		case WILDCARD:
			if (found.child_count == 0)
			{
				out.append("_");
				return;
			}
		default:
			break;
	}
	out.append("(");
	if (found.exported) out.append("export ");
	if (found.kind == BINARY)
	{
		out.append(SOURCE_OPERATOR_SIGNS[found.operator.ordinal]);
	}
	else
	{
		out.append(SYNTAX_WORDS[found.kind.ordinal]);
	}
	if (found.kind == COMPARISON_PATTERN) out.appendf(" %s", SOURCE_OPERATOR_SIGNS[found.operator.ordinal]);
	if (found.kind == DISCARD && found.number != 0) out.append(" _");
	if (found.name_length > 0)
	{
		out.append(" ");
		self.print_name(out, node);
	}
	foreach (child : self.children_of(node))
	{
		out.append(" ");
		self.print(out, child);
	}
	out.append(")");
}

