module mito;
import std::collections::list;

// Splits Mito source into tokens. Words of constructs the translation does not
// have yet still become tokens, so that the parser can name them in its error.

enum TokenKind : char
{
	END_OF_INPUT,
	NAME,              // starts with a small letter: a variable or a generic function
	CAPITALIZED_NAME,  // starts with a capital letter: a type or a constructor
	NUMBER,
	DECIMAL_NUMBER,    // 1.5, 2.5e-3, 1e6: an F64
	TEXT,              // "...": its escapes are checked; the token keeps the quotes
	UNDERSCORE,
	LEFT_PARENTHESIS,
	RIGHT_PARENTHESIS,
	COMMA,
	COLON,
	BINDS,             // :=
	PLUS,
	MINUS,
	TIMES,
	SLASH,
	EQUALS,
	LESS,
	LESS_OR_EQUAL,
	GREATER,
	GREATER_OR_EQUAL,
	DOT,               // a.b: a name inside a module, not in the machine
	ELLIPSIS,          // rest...: not in the machine
	// Words
	ABSTRACT, TYPE, ENUM, IS, END, MATCH, DO, OF, AND, OR, NOT, WHEN, AS, IN, TO, MOD, TRUE, FALSE,
	// Words of constructs the machine does not have yet
	MODULE, IMPORT, EXPORT, HANDLE, CHAIN, MATCHES, EFFECT,
}

const String[*] WORDS = {
	"abstract", "type", "enum", "is", "end", "match", "do", "of", "and", "or", "not", "when", "as", "in", "to", "mod",
	"True", "False", "module", "import", "export", "handle", "chain", "matches", "effect",
};
const TokenKind[*] WORD_KINDS = {
	ABSTRACT, TYPE, ENUM, IS, END, MATCH, DO, OF, AND, OR, NOT, WHEN, AS, IN, TO, MOD,
	TRUE, FALSE, MODULE, IMPORT, EXPORT, HANDLE, CHAIN, MATCHES, EFFECT,
};

struct Token
{
	TokenKind kind;
	bool space_before;  // whitespace, a comment or the start of the source comes before it
	bool starts_line;   // no other token comes before it on its line
	uint start;         // offset in the source
	uint length;
	uint line;          // from 1
	uint column;        // from 1, counting characters
	ulong number;       // NUMBER: its value; 2^63 fits, so that a minus sign before it gives the least I64.
	                    // DECIMAL_NUMBER: the bits of the F64.
}

// A comment, `#` to the end of its line, which the parser skips and the
// printer writes back (src/printer.c3).
struct Comment
{
	uint file;        // index into SyntaxTree.sources
	uint line;
	uint column;
	uint start;       // offset of the `#` in the source
	uint length;      // to the end of the line, without the line break
	bool after_code;  // a token comes before it on its line
}

// A position in a source file and what is wrong there. `path` is empty for
// source that does not come from a file.
struct SourceError
{
	String path;
	uint line;
	uint column;
	String message;
}

faultdef SOURCE_ERROR;

// "path: line 3, column 5: message"; without the path when there is none, and
// without the position when it is line 0, for a file that cannot be read.
fn String SourceError.describe(&self, Allocator allocator)
{
	if (self.line == 0) return string::format(allocator, "%s: %s", self.path, self.message);
	if (self.path.len == 0) return string::format(allocator, "line %d, column %d: %s", self.line, self.column, self.message);
	return string::format(allocator, "%s: line %d, column %d: %s", self.path, self.line, self.column, self.message);
}

struct Lexer @private
{
	String source;
	String path;
	uint at;
	uint line;
	uint line_start;  // offset of the first character of the current line
	List{Token}* tokens;
	SourceError* error;
	Allocator allocator;
}

// Splits `source`, from the file at `path`, into `tokens`, ending with
// END_OF_INPUT, and the comments into `comments` when it is not null. On a
// character that is not part of Mito, sets `error` and returns SOURCE_ERROR.
fn void? split_into_tokens(Allocator allocator, String path, String source, List{Token}* tokens, SourceError* error,
	List{Comment}* comments = null)
{
	Lexer lexer = { .source = source, .path = path, .line = 1, .tokens = tokens, .error = error, .allocator = allocator };
	bool space_before = true;
	bool starts_line = true;
	// Every turn takes at least one character, so the loop ends.
	while (lexer.at < source.len)
	{
		char c = source[lexer.at];
		if (c == '\n')
		{
			lexer.at++;
			lexer.line++;
			lexer.line_start = lexer.at;
			space_before = true;
			starts_line = true;
			continue;
		}
		if (c == ' ' || c == '\t' || c == '\r')
		{
			lexer.at++;
			space_before = true;
			continue;
		}
		if (c == '#')
		{
			uint start = lexer.at;
			while (lexer.at < source.len && source[lexer.at] != '\n') lexer.at++;
			if (comments)
			{
				comments.push({ .line = lexer.line, .column = lexer.column_of(start), .start = start, .length = lexer.at - start,
					.after_code = !starts_line });
			}
			space_before = true;
			continue;
		}
		lexer.take_token(space_before, starts_line)!;
		space_before = false;
		starts_line = false;
	}
	tokens.push({ .kind = END_OF_INPUT, .space_before = true, .starts_line = true, .start = (uint)source.len,
		.line = lexer.line, .column = lexer.column_of(lexer.at) });
}

// Characters from the start of the line to `offset`, plus one; a byte that
// continues a UTF-8 character does not count.
fn uint Lexer.column_of(&self, uint offset)
{
	uint column = 1;
	for (uint at = self.line_start; at < offset; at++)
	{
		if ((self.source[at] & 0xC0) != 0x80) column++;
	}
	return column;
}

fn void? Lexer.fail(&self, uint offset, String message)
{
	*self.error = { self.path, self.line, self.column_of(offset), message.copy(self.allocator) };
	return SOURCE_ERROR~;
}

fn void? Lexer.take_token(&self, bool space_before, bool starts_line)
{
	String source = self.source;
	uint start = self.at;
	char c = source[start];
	Token token = { .space_before = space_before, .starts_line = starts_line, .start = start, .line = self.line,
		.column = self.column_of(start) };
	if (c.is_alpha() || c == '_')
	{
		uint end = start;
		while (end < source.len && (source[end].is_alnum() || source[end] == '_')) end++;
		String word = source[start:end - start];
		token.kind = c.is_upper() ? CAPITALIZED_NAME : NAME;
		if (word == "_") token.kind = UNDERSCORE;
		foreach (index, known : WORDS)
		{
			if (known == word) token.kind = WORD_KINDS[index];
		}
		self.at = end;
	}
	else if (c.is_digit())
	{
		uint end = start;
		while (end < source.len && source[end].is_digit()) end++;
		uint digits_end = end;
		bool decimal = false;
		if ((usz)end + 1 < source.len && source[end] == '.' && source[end + 1].is_digit())
		{
			end++;
			while (end < source.len && source[end].is_digit()) end++;
			decimal = true;
		}
		// An exponent: `e`, an optional sign, digits.
		if (end < source.len && (source[end] == 'e' || source[end] == 'E'))
		{
			uint digit = end + 1;
			if (digit < source.len && (source[digit] == '+' || source[digit] == '-')) digit++;
			if (digit < source.len && source[digit].is_digit())
			{
				end = digit;
				while (end < source.len && source[end].is_digit()) end++;
				decimal = true;
			}
		}
		if (decimal)
		{
			double value = parse_f64(source[start:end - start]);
			if (is_infinite(value)) return self.fail(start, "this number is too large for F64");
			token.kind = DECIMAL_NUMBER;
			token.number = bitcast(value, ulong);
		}
		else
		{
			ulong value = 0;
			for (uint at = start; at < digits_end; at++)
			{
				ulong digit = (ulong)(source[at] - '0');
				if (value > ((ulong)long::max + 1 - digit) / 10)
				{
					return self.fail(start, "this number is too large for I64, whose largest value is 9223372036854775807");
				}
				value = value * 10 + digit;
			}
			token.kind = NUMBER;
			token.number = value;
		}
		if (end < source.len && (source[end].is_alpha() || source[end] == '_'))
		{
			return self.fail(end, "a number cannot be followed directly by a name");
		}
		self.at = end;
	}
	else if (c == '"')
	{
		uint end = start + 1;
		while (end < source.len && source[end] != '"' && source[end] != '\n')
		{
			if (source[end] == '\\')
			{
				if ((usz)end + 1 >= source.len || !"\"\\nrt".contains_char(source[end + 1]))
				{
					return self.fail(end, "a text knows only the escapes \\\" \\\\ \\n \\r and \\t");
				}
				end++;
			}
			end++;
		}
		if (end >= source.len || source[end] != '"') return self.fail(start, "this text has no closing `\"` on its line");
		end++;
		token.kind = TEXT;
		self.at = end;
	}
	else
	{
		String rest = source[start..];
		TokenKind kind;
		uint length = 1;
		switch (c)
		{
			case '(': kind = LEFT_PARENTHESIS;
			case ')': kind = RIGHT_PARENTHESIS;
			case ',': kind = COMMA;
			case '+': kind = PLUS;
			case '-': kind = MINUS;
			case '*': kind = TIMES;
			case '/': kind = SLASH;
			case '=': kind = EQUALS;
			case ':':
				kind = COLON;
				if (rest.starts_with(":=")) { kind = BINDS; length = 2; }
			case '<':
				kind = LESS;
				if (rest.starts_with("<=")) { kind = LESS_OR_EQUAL; length = 2; }
			case '>':
				kind = GREATER;
				if (rest.starts_with(">=")) { kind = GREATER_OR_EQUAL; length = 2; }
			case '.':
				kind = DOT;
				if (rest.starts_with("...")) { kind = ELLIPSIS; length = 3; }
			case '%':
				return self.fail(start, "`%` is not part of Mito: the remainder is written `a mod b`");
			case '[':
			case ']':
			case '{':
			case '}':
				return self.fail(start, string::tformat("`%c` is not part of Mito: there are no brackets or braces, "
					"and a literal is a constructor call such as Array(I64, 1 2 3)", c));
			default:
				if (c < 0x80) return self.fail(start, string::tformat("`%c` is not part of Mito", c));
				return self.fail(start, "this character is not part of Mito: names and symbols are ASCII");
		}
		token.kind = kind;
		self.at = start + length;
	}
	token.length = self.at - start;
	self.tokens.push(token);
}
