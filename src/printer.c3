module mito;
import std::collections::list;

// Mito source from a syntax tree: parsing what `to_source` writes gives the
// same tree again (test/printer_test.c3), and `mito format` writes a file so
// (src/format.c3). The layout: one declaration after another, with a blank
// line between them, except between one-line declarations that the source
// has on adjacent lines; a body that is one expression and fits on the line
// of its head stays there (`f(x): x * x end`, `0: 1` in a match), otherwise
// each binding and the result go on lines of their own, two spaces of
// indentation a level. An operand is in parentheses only where the parser
// would read it otherwise. The forms the parser rewrites are written as they
// were: `spread(a, b, c)` and `gather: ... end`.
//
// The tree has no comments; a program's come from SyntaxTree.comments. A
// comment goes on a line of its own before the first node that starts a line
// after it in the source; when the nodes after it go on a line already
// begun, it goes at the end of that line. Blank lines around a group of
// comments stay.

// The longest line a body, a list or a declaration's members are kept on one line for.
const uint LINE_WIDTH = 120;

// How tightly a node holds together: an operand whose level is below what
// its place needs goes in parentheses. The levels of operators are twice the
// parser's precedences, so that `not`, which takes a comparison and is taken
// by `and`, fits between them; a minus before one operand holds tighter
// than any operator, and what the parser reads as a primary tightest.
const uint LEVEL_NOT = 2 * PRECEDENCE_AND + 1;
const uint LEVEL_COMPARISON = 2 * PRECEDENCE_COMPARISON;
const uint LEVEL_RANGE = 2 * PRECEDENCE_RANGE;
const uint LEVEL_ADDITIVE = 2 * PRECEDENCE_ADDITIVE;
const uint LEVEL_PREFIX = 2 * PRECEDENCE_MULTIPLICATIVE + 2;
const uint LEVEL_PRIMARY = LEVEL_PREFIX + 1;

struct SourcePrinter @private
{
	SyntaxTree* tree;
	DString* out;
	uint depth;
	sz line_begin;       // where the current line's text begins, after its indentation
	Comment[] comments;  // of the file printed, in source order
	usz next_comment;    // the first of them not written yet
	uint last_line;      // the last source line of the nodes written
	bool measuring;      // writing on one line whatever can be, to measure it
	String source;       // of the file printed, for the blank lines between declarations
	uint[] line_starts;  // the offset in `source` where each line begins, from line 1
}

// The source of `node`, a PROGRAM, with the comments of its file, or any part of one.
fn String SyntaxTree.to_source(&self, Allocator allocator, uint node)
{
	DString out;
	out.init(allocator);
	SourcePrinter printer = { .tree = self, .out = &out };
	if (self.node(node).kind == PROGRAM)
	{
		uint file = self.node(node).file;
		printer.comments = self.comments_of(file);
		printer.source = self.sources[file];
		List{uint} starts;
		starts.init(tmem);
		starts.push(0);
		foreach (uint offset, c : printer.source) if (c == '\n') starts.push(offset + 1);
		printer.line_starts = starts.array_view();
	}
	printer.write(node);
	return out.str_view();
}

// Whether the source printed has a blank line between the lines `after` and
// `before`; without the source, whether a line lies between them.
fn bool SourcePrinter.separated(&self, uint after, uint before)
{
	if (self.line_starts.len == 0) return before > after + 1;
	for (uint line = after + 1; line < before && line <= self.line_starts.len; line++)
	{
		uint start = self.line_starts[line - 1];
		uint end = line < self.line_starts.len ? self.line_starts[line] : (uint)self.source.len;
		if (self.source[start:end - start].trim().len == 0) return true;
	}
	return false;
}

// The comments of `file`.
fn Comment[] SyntaxTree.comments_of(&self, uint file)
{
	sz first = 0;
	while (first < self.comments.len() && self.comments[first].file != file) first++;
	sz end = first;
	while (end < self.comments.len() && self.comments[end].file == file) end++;
	return self.comments.array_view()[first:end - first];
}

fn String SyntaxTree.comment_text(&self, Comment comment) => self.sources[comment.file][comment.start:comment.length].trim_right();

fn SyntaxNode* SourcePrinter.node(&self, uint node) @inline => self.tree.node(node);
fn SyntaxKind SourcePrinter.kind(&self, uint node) @inline => self.tree.node(node).kind;
fn uint[] SourcePrinter.children(&self, uint node) @inline => self.tree.children_of(node);

fn void SourcePrinter.indent(&self)
{
	for (uint level = 0; level < self.depth; level++) self.out.append("  ");
	self.line_begin = self.out.len();
}

// No node: what the next line holds is not known.
const uint NO_NODE = uint::max;

// Ends the line, after the comment that comes at its end, if there is one,
// and begins the next `count` lines below at the current indentation;
// `next` is the node written next, when it is known.
fn void SourcePrinter.lines(&self, uint count = 1, uint next = NO_NODE)
{
	self.trailing_comment(next);
	for (uint each = 0; each < count; each++) self.out.append_char('\n');
	self.indent();
}

fn void SourcePrinter.line(&self, uint next = NO_NODE) => self.lines(1, next);

// The next comment at the end of the current line, when the line has text,
// the comment comes before the last line of the nodes written, and before the
// node `next` written after it, so that `A # a` stays after `A`.
fn void SourcePrinter.trailing_comment(&self, uint next)
{
	if (self.next_comment >= self.comments.len || self.out.len() == self.line_begin) return;
	Comment comment = self.comments[self.next_comment];
	if (comment.line > self.last_line) return;
	if (next != NO_NODE)
	{
		SyntaxNode* node = self.node(next);
		if (comment.line > node.line || (comment.line == node.line && comment.column > node.column)) return;
	}
	self.out.append("  ");
	self.out.append(self.tree.comment_text(comment));
	self.next_comment++;
}

// At the start of a line, the comments that come before the source line
// `line`, each on a line of its own; a blank line between them, or between
// the last of them and `line`, stays. A `line` of 0 writes all that are left.
fn void SourcePrinter.comments_before(&self, uint line)
{
	if (self.out.len() != self.line_begin) return;
	// Every turn writes a comment, so the loop ends.
	while (self.next_comment < self.comments.len && (line == 0 || self.comments[self.next_comment].line < line))
	{
		Comment comment = self.comments[self.next_comment++];
		self.out.append(self.tree.comment_text(comment));
		self.out.append_char('\n');
		bool more = self.next_comment < self.comments.len && (line == 0 || self.comments[self.next_comment].line < line);
		uint next = more ? self.comments[self.next_comment].line : line;
		if (next != 0 && self.separated(comment.line, next)) self.out.append_char('\n');
		self.indent();
	}
}

// The last source line of `node` and what it holds.
fn uint SourcePrinter.last_line_of(&self, uint node)
{
	uint last = self.node(node).line;
	foreach (child : self.children(node)) last = max(last, self.last_line_of(child));
	return last;
}

fn void SourcePrinter.name(&self, uint node) => self.tree.print_name(self.out, node);

// The children of `node` from `first` on, separated by `separator`.
fn void SourcePrinter.list(&self, uint[] nodes, String separator)
{
	foreach (index, each : nodes)
	{
		if (index > 0) self.out.append(separator);
		self.write(each);
	}
}

// ` of Type`, ` is Parent` and the like for a child that names a type, with
// its arguments: ` of Option of I64`, ` of Pair of (I64, Text)`.
fn void SourcePrinter.type_reference(&self, String word, uint node)
{
	self.out.appendf(" %s ", word);
	self.name(node);
	self.type_arguments(self.children(node));
}

// ` of X` for one argument or parameter, ` of (X, Y)` for several, nothing for none.
fn void SourcePrinter.type_arguments(&self, uint[] arguments)
{
	if (arguments.len == 0) return;
	if (arguments.len == 1)
	{
		self.type_reference("of", arguments[0]);
		return;
	}
	self.out.append(" of (");
	foreach (index, argument : arguments)
	{
		if (index > 0) self.out.append(", ");
		self.name(argument);
		self.type_arguments(self.children(argument));
	}
	self.out.append(")");
}

// A printer that writes into `text` after a copy of the current line, every
// part that can be on one line, so that `measured` tells whether something
// written after the copy fits on the current line.
fn SourcePrinter SourcePrinter.measurer(&self, DString* text)
{
	text.init(tmem);
	text.append(self.out.str_view()[self.line_begin..]);
	SourcePrinter trial = *self;
	trial.out = text;
	trial.line_begin = 0;
	trial.measuring = true;
	return trial;
}

// Whether what was written into `text` after its first `begun` bytes is on
// one line, which then fits with `after` more characters.
fn bool SourcePrinter.measured(&self, DString* text, sz begun, usz after)
{
	if (text.str_view()[begun..].contains("\n")) return false;
	return (long)self.depth * 2 + text.len() + (long)after <= (long)LINE_WIDTH;
}

// Whether a comment not written yet comes before the last line of one of `nodes`.
fn bool SourcePrinter.comment_within(&self, uint[] nodes)
{
	if (self.next_comment >= self.comments.len) return false;
	uint last = 0;
	foreach (node : nodes) last = max(last, self.last_line_of(node));
	return self.comments[self.next_comment].line < last;
}

// Whether the one expression of `block` goes on the current line, followed
// by `after` more characters: it is written on one line, fits, and no
// comment comes before its last line.
fn bool SourcePrinter.fits_on_the_line(&self, uint block, usz after)
{
	uint[] children = self.children(block);
	if (children.len != 1 || self.comment_within({ block })) return false;
	if (self.measuring) return true;
	DString text;
	SourcePrinter trial = self.measurer(&text);
	sz begun = text.len();
	text.append(" ");
	trial.write(children[0]);
	return self.measured(&text, begun, after);
}

// After a head that ends with `:`, `block` on the same line when it fits
// with `after` more characters, otherwise indented on the lines below.
// Returns whether it went on the same line.
fn bool SourcePrinter.block_after_head(&self, uint block, usz after)
{
	if (self.fits_on_the_line(block, after))
	{
		self.out.append(" ");
		self.write(self.children(block)[0]);
		return true;
	}
	self.depth++;
	self.line(block);
	self.write(block);
	self.depth--;
	return false;
}

// `block` then `end`: on the line of the head when it fits, otherwise
// indented on the lines below with `end` on a line of its own.
fn void SourcePrinter.body(&self, uint block)
{
	if (self.block_after_head(block, " end".len))
	{
		self.out.append(" end");
		return;
	}
	self.line();
	self.out.append("end");
}

// Whether `node` is written over lines of its own, after a head on the current line.
fn bool SourcePrinter.takes_lines(&self, uint node)
{
	switch (self.kind(node))
	{
		case FUNCTION:
		case MATCH:
		case HANDLE:
		case CHAIN:
			return true;
		case CALL:
			return self.is_unqualified(self.children(node)[0], "gather") && !self.is_simple(node);
		default:
			return false;
	}
}

// `(a, b, c)`: on the current line when it fits, otherwise with each item
// after the first on a line of its own, one level in, which the parser reads
// the same, as a line break inside parentheses ends nothing. A last item that
// takes lines of its own, such as a function value, starts on the current
// line when the items before it fit there: `fold(xs, 0, do(a, x):`.
fn void SourcePrinter.items(&self, uint[] nodes)
{
	bool fits = nodes.len < 2 || self.measuring;
	if (!fits && !self.comment_within(nodes))
	{
		DString text;
		SourcePrinter trial = self.measurer(&text);
		sz begun = text.len();
		text.append("(");
		trial.list(nodes, ", ");
		fits = self.measured(&text, begun, ")".len);
	}
	if (!fits && self.takes_lines(nodes[^1]) && !self.comment_within(nodes[:^1]))
	{
		DString text;
		SourcePrinter trial = self.measurer(&text);
		sz begun = text.len();
		text.append("(");
		trial.list(nodes[:^1], ", ");
		fits = self.measured(&text, begun, ", ".len);
	}
	self.out.append("(");
	if (fits)
	{
		self.list(nodes, ", ");
		self.out.append(")");
		return;
	}
	self.depth++;
	foreach (index, node : nodes)
	{
		if (index > 0)
		{
			self.out.append(",");
			self.line(node);
		}
		self.write(node);
	}
	self.depth--;
	self.out.append(")");
}

// The elements of an array separated by spaces: on the current line when
// they fit, otherwise each on a line of its own, one level in.
fn void SourcePrinter.elements(&self, uint[] nodes)
{
	bool fits = self.measuring;
	if (!fits && !self.comment_within(nodes))
	{
		DString text;
		SourcePrinter trial = self.measurer(&text);
		sz begun = text.len();
		foreach (index, node : nodes)
		{
			if (index > 0) text.append(" ");
			trial.simple(node);
		}
		fits = self.measured(&text, begun, ")".len);
	}
	if (fits)
	{
		foreach (index, node : nodes)
		{
			if (index > 0) self.out.append(" ");
			self.simple(node);
		}
		return;
	}
	self.depth++;
	foreach (node : nodes)
	{
		self.line(node);
		self.simple(node);
	}
	self.depth--;
}

// `: a b c end` after the head of a type, an enum or an effect: on the
// current line when it fits, otherwise one member a line, one level in.
fn void SourcePrinter.members(&self, uint[] nodes)
{
	bool fits = self.measuring;
	if (!fits && !self.comment_within(nodes))
	{
		DString text;
		SourcePrinter trial = self.measurer(&text);
		sz begun = text.len();
		text.append(":");
		foreach (node : nodes)
		{
			text.append(" ");
			trial.write(node);
		}
		fits = self.measured(&text, begun, " end".len);
	}
	self.out.append(":");
	if (fits)
	{
		foreach (node : nodes)
		{
			self.out.append(" ");
			self.write(node);
		}
		self.out.append(" end");
		return;
	}
	self.depth++;
	foreach (node : nodes)
	{
		self.line(node);
		self.write(node);
	}
	self.depth--;
	self.line();
	self.out.append("end");
}

fn void SourcePrinter.declaration_head(&self, uint node, String word)
{
	if (self.node(node).exported) self.out.append("export ");
	self.out.appendf("%s ", word);
	self.name(node);
}

// Whether `node` is the name `word` without `alias.` before it.
fn bool SourcePrinter.is_unqualified(&self, uint node, String word)
{
	return self.kind(node) == NAME && self.node(node).qualifier_length == 0 && self.tree.name(node) == word;
}

// A FUNCTION without parameters whose block is its result alone: what the
// parser makes of an alternative of `spread`. Gives that result.
fn uint SourcePrinter.alternative(&self, uint node)
{
	uint[] function = self.children(node);
	if (self.kind(node) != FUNCTION || function.len != 1) return 0;
	uint[] block = self.children(function[0]);
	return block.len == 1 ? block[0] + 1 : 0;
}

// Whether `call` is what the parser makes of `spread(a, b, ...)`.
fn bool SourcePrinter.is_spread(&self, uint call)
{
	uint[] parts = self.children(call);
	return self.kind(call) == CALL && parts.len == 3 && self.is_unqualified(parts[0], "spread")
		&& self.alternative(parts[1]) && self.alternative(parts[2]);
}

fn void SourcePrinter.spread_alternatives(&self, uint call)
{
	uint[] parts = self.children(call);
	self.write(self.alternative(parts[1]) - 1);
	self.out.append(", ");
	uint rest = self.alternative(parts[2]) - 1;
	if (self.is_spread(rest))
	{
		self.spread_alternatives(rest);
		return;
	}
	self.write(rest);
}

// Whether `node` can stand as an element of a list separated by spaces, or
// as a callee, without parentheses.
fn bool SourcePrinter.is_simple(&self, uint node)
{
	SyntaxNode* found = self.node(node);
	switch (found.kind)
	{
		case NUMBER:
		case DECIMAL:
		case TEXT_LITERAL:
		case BOOLEAN:
		case NAME:
		case CAPITALIZED:
		case CHAIN_INPUT:
		case PIECEWISE:
		case TUPLE:
		case PERFORM:
			return true;
		case CALL:
			return !self.is_spread(node) && !(self.is_unqualified(self.children(node)[0], "gather") && self.children(node).len == 2);
		default:
			return false;
	}
}

fn void SourcePrinter.simple(&self, uint node)
{
	if (self.is_simple(node))
	{
		self.write(node);
		return;
	}
	self.out.append("(");
	self.write(node);
	self.out.append(")");
}

// How tightly `node` holds together as an operand (the LEVEL constants).
fn uint SourcePrinter.level(&self, uint node)
{
	SyntaxNode* found = self.node(node);
	switch (found.kind)
	{
		case BINARY: return 2 * precedence_of(found.operator);
		case MATCHES_TEST: return LEVEL_COMPARISON;
		case RANGE: return LEVEL_RANGE;
		case NOT: return LEVEL_NOT;
		case NEGATION: return LEVEL_PREFIX;
		case NUMBER: return found.number < 0 ? LEVEL_PREFIX : LEVEL_PRIMARY;
		case DECIMAL: return bitcast(found.number, long) < 0 ? LEVEL_PREFIX : LEVEL_PRIMARY;
		default: return LEVEL_PRIMARY;
	}
}

// Whether the text of `node` ends with a pattern after `matches`, outside parentheses.
fn bool SourcePrinter.ends_with_pattern(&self, uint node)
{
	uint[] children = self.children(node);
	switch (self.kind(node))
	{
		case MATCHES_TEST:
			return true;
		case BINARY:
			uint right = children[1];
			return self.level(right) > 2 * precedence_of(self.node(node).operator) && self.ends_with_pattern(right);
		case NOT:
			return self.level(children[0]) >= LEVEL_COMPARISON && self.ends_with_pattern(children[0]);
		default:
			return false;
	}
}

// `node` where an operand of level `least` or more is read as written; in parentheses when its level is below.
fn void SourcePrinter.operand(&self, uint node, uint least)
{
	if (self.level(node) >= least)
	{
		self.write(node);
		return;
	}
	self.out.append("(");
	self.write(node);
	self.out.append(")");
}

// A pattern inside `or` or `as`, in parentheses when `grouped`.
fn void SourcePrinter.pattern_part(&self, uint node, bool grouped)
{
	if (grouped) self.out.append("(");
	self.write(node);
	if (grouped) self.out.append(")");
}

fn void SourcePrinter.write(&self, uint node, bool chain_step = false)
{
	SyntaxNode* found = self.node(node);
	uint[] children = self.children(node);
	self.comments_before(found.line);
	self.last_line = max(self.last_line, found.line);
	switch (found.kind)
	{
		case PROGRAM:
			foreach (index, child : children)
			{
				if (index > 0)
				{
					// A blank line between declarations, or between a declaration and the
					// comments before the next, stays, and so does its absence; imports are
					// one a line.
					uint previous_last = self.last_line_of(children[index - 1]);
					uint next = self.node(child).line;
					foreach (comment : self.comments[self.next_comment..])
					{
						if (comment.line <= previous_last) continue;
						next = min(next, comment.line);
						break;
					}
					bool adjacent = self.kind(child) == IMPORT || !self.separated(previous_last, next);
					self.lines(adjacent ? 1 : 2, child);
				}
				self.write(child);
			}
			if (children.len > 0) self.line();
			// The comments after the last declaration, after a blank line when the source has one.
			if (self.next_comment < self.comments.len && children.len > 0 && self.separated(self.last_line, self.comments[self.next_comment].line))
			{
				self.lines(1);
			}
			self.comments_before(0);
			if (self.out.len() == 0) self.out.append("\n");
		case MODULE_HEADER:
			self.out.append("module ");
			self.name(node);
		case IMPORT:
			self.out.append("import \"");
			self.name(children[0]);
			self.out.append("\" as ");
			self.name(node);
		case ABSTRACT_TYPE:
			self.declaration_head(node, "abstract");
			foreach (child : children) self.type_reference("is", child);
		case CONCRETE_TYPE:
		case ENUM_TYPE:
			// The parameters, the parents, then the fields or constructors.
			self.declaration_head(node, found.kind == ENUM_TYPE ? "enum" : "type");
			usz parents = 0;
			while (parents < children.len && self.kind(children[parents]) == TYPE_PARAMETER) parents++;
			self.type_arguments(children[:parents]);
			while (parents < children.len && self.kind(children[parents]) == PARENT) self.type_reference("is", children[parents++]);
			if (parents < children.len || found.kind == ENUM_TYPE) self.members(children[parents..]);
		case CONSTRUCTOR_DECLARATION:
			self.name(node);
			if (children.len == 0) break;
			self.out.append("(");
			self.list(children, ", ");
			self.out.append(")");
		case FIELD:
			self.name(node);
			foreach (child : children) self.type_reference("of", child);
		case EFFECT_DECLARATION:
			self.declaration_head(node, "effect");
			self.members(children);
		case OPERATION_DECLARATION:
			self.name(node);
			self.out.append("(");
			self.list(children, ", ");
			self.out.append(")");
		case FOREIGN_DECLARATION:
			if (found.exported) self.out.append("export ");
			self.out.append("foreign ");
			if ((found.number & 2) != 0) self.out.append("pure ");
			usz body_start = 0;
			if ((found.number & 1) != 0)
			{
				self.out.append("host ");
				self.name(node);
			}
			else
			{
				self.out.append("library ");
				self.write(children[0]);
				self.out.append(" as ");
				self.name(node);
				body_start = 1;
			}
			self.members(children[body_start..]);
		case FOREIGN_HANDLE:
			self.out.append("handle ");
			self.name(node);
			if (children.len > 0)
			{
				self.out.append(" closed by ");
				self.write(children[0]);
			}
		case FOREIGN_OPERATION:
			if (found.number != 0) self.out.append("pure ");
			self.name(node);
			self.out.append("(");
			usz param_end = 0;
			while (param_end < children.len && (self.kind(children[param_end]) == NAME_PATTERN || self.kind(children[param_end]) == WILDCARD))
			{
				param_end++;
			}
			self.list(children[:param_end], ", ");
			self.out.append(")");
			for (usz ci = param_end; ci < children.len; ci++)
			{
				if (self.kind(children[ci]) == RESULT_TYPE)
				{
					self.type_reference("of", children[ci]);
				}
				else if (self.kind(children[ci]) == TEXT_LITERAL)
				{
					self.out.append(" symbol ");
					self.write(children[ci]);
				}
			}
		case METHOD:
			self.method(node);
		case GUARD:
			self.out.append(" when ");
			self.write(children[0]);
		case BLOCK:
			foreach (index, child : children)
			{
				if (index > 0) self.line(child);
				self.write(child);
			}
		case BINDING:
			self.name(node);
			self.out.append(" := ");
			self.write(children[0]);
		case DISCARD:
			if (found.number != 0) self.out.append("_ := ");
			self.write(children[0]);
		case TUPLE_BINDING:
			self.write(children[0]);
			self.out.append(" := ");
			self.write(children[1]);
		case NUMBER:
			self.out.appendf("%d", found.number);
		case DECIMAL:
			append_f64_value(self.out, bitcast(found.number, double));
		case TEXT_LITERAL:
		case NAME:
		case CAPITALIZED:
			self.name(node);
		case BOOLEAN:
			self.out.append(found.number == 1 ? "True" : "False");
		case BINARY:
			// Operators group to the left, and comparisons do not chain. A pattern
			// after `matches` would take an `or` after it as one of its alternatives.
			uint level = 2 * precedence_of(found.operator);
			uint left = level == LEVEL_COMPARISON ? level + 1 : level;
			if (found.operator == OR && self.ends_with_pattern(children[0])) left = LEVEL_PRIMARY;
			self.operand(children[0], left);
			self.out.appendf(" %s ", SOURCE_OPERATOR_SIGNS[found.operator.ordinal]);
			self.operand(children[1], level + 1);
		case NOT:
			self.out.append("not ");
			self.operand(children[0], LEVEL_COMPARISON);
		case NEGATION:
			// A minus before a number is read as a negative number, not as a negation.
			uint negated = children[0];
			SyntaxKind kind = self.kind(negated);
			bool bare = self.level(negated) == LEVEL_PRIMARY && kind != NUMBER && kind != DECIMAL;
			self.out.append(bare ? "-" : "-(");
			self.write(negated);
			if (!bare) self.out.append(")");
		case MATCHES_TEST:
			self.operand(children[0], LEVEL_COMPARISON + 1);
			self.out.append(" matches ");
			self.write(children[1]);
		case RANGE:
			self.operand(children[0], LEVEL_RANGE + 1);
			self.out.append(" to ");
			self.operand(children[1], LEVEL_RANGE + 1);
		case CALL:
			self.call(node, chain_step);
		case DOT_ACCESS:
			if (!self.is_implicit_chain_input(children[0]))
			{
				SyntaxKind recv_kind = self.kind(children[0]);
				bool parens = recv_kind == BINARY || recv_kind == NOT || recv_kind == NEGATION
					|| recv_kind == MATCHES_TEST || recv_kind == RANGE || recv_kind == FUNCTION;
				if (parens) self.out.append("(");
				self.write(children[0]);
				if (parens) self.out.append(")");
			}
			self.out.append(".");
			self.name(node);
		case ELEMENTS:
			self.elements(children);
		case NAMED_ARGUMENT:
			self.name(node);
			self.out.append(" := ");
			self.write(children[0]);
		case TUPLE:
			self.items(children);
		case MATCH:
			self.match(node);
		case PIECEWISE:
			self.piecewise(children);
		case ARM:
			self.write(children[0]);
			foreach (child : children[1..])
			{
				if (self.kind(child) == GUARD) self.write(child);
			}
			self.out.append(":");
			self.block_after_head(children[^1], 0);
		case FUNCTION:
			uint param_end = (uint)children.len - 1;
			uint result_type = 0;
			if (param_end > 0 && self.kind(children[param_end - 1]) == RESULT_TYPE)
			{
				result_type = children[param_end - 1];
				param_end--;
			}
			self.out.append("do(");
			self.list(children[:param_end], ", ");
			self.out.append(")");
			if (result_type != 0) self.type_reference("of", result_type);
			self.out.append(":");
			self.body(children[^1]);
		case CHAIN:
			self.chain(children);
		case CHAIN_INPUT:
			self.out.append("_");
		case PERFORM:
			self.write(children[0]);
			self.out.append(".");
			self.name(node);
			if (children.len != 2 || !self.is_implicit_chain_input(children[1]))
			{
				usz first = children.len > 1 && self.is_implicit_chain_input(children[1]) ? 2 : 1;
				self.out.append("(");
				self.list(children[first..], ", ");
				self.out.append(")");
			}
		case HANDLE:
			self.handle(node);
		case HANDLER_STATE:
			self.out.append(" with ");
			self.name(node);
			self.out.append(" := ");
			self.write(children[0]);
		case OPERATION_ARM:
		case RETURN_ARM:
			if (found.kind == RETURN_ARM)
			{
				self.out.append("return(");
				self.write(children[0]);
				self.out.append(")");
			}
			else
			{
				self.write(children[0]);
			}
			self.out.append(":");
			self.block_after_head(children[1], 0);
		case OPERATION_PATTERN:
			self.write(children[0]);
			self.out.append(".");
			self.name(node);
			self.out.append("(");
			self.list(children[1..], ", ");
			self.out.append(")");
		case WILDCARD:
		case NAME_PATTERN:
			if (found.kind == WILDCARD) self.out.append("_");
			if (found.kind == NAME_PATTERN) self.name(node);
			foreach (child : children) self.type_reference("of", child);
		case REST_PATTERN:
			self.name(node);
			self.out.append("...");
		case CONSTRUCTOR_PATTERN:
			self.name(node);
			if (children.len == 0 && found.number == 0) break;
			self.out.append("(");
			self.list(children, ", ");
			self.out.append(")");
		case COMPARISON_PATTERN:
			self.out.appendf("%s ", SOURCE_OPERATOR_SIGNS[found.operator.ordinal]);
			self.operand(children[0], LEVEL_ADDITIVE);
		case RANGE_PATTERN:
			self.out.append("in ");
			self.operand(children[0], LEVEL_RANGE + 1);
			if (children.len == 2)
			{
				self.out.append(" to ");
				self.operand(children[1], LEVEL_RANGE + 1);
			}
		case OR_PATTERN:
			// `or` groups to the left, and `as` takes all the alternatives before it.
			self.pattern_part(children[0], self.kind(children[0]) == AS_PATTERN);
			self.out.append(" or ");
			self.pattern_part(children[1], self.kind(children[1]) == AS_PATTERN || self.kind(children[1]) == OR_PATTERN);
		case AS_PATTERN:
			self.pattern_part(children[0], self.kind(children[0]) == AS_PATTERN);
			self.out.append(" as ");
			self.name(node);
		case TUPLE_PATTERN:
			self.out.append("(");
			self.list(children, ", ");
			self.out.append(")");
		case PARENT:
		case TYPE_ANNOTATION:
		case RESULT_TYPE:
		case TYPE_ARGUMENT:
		case TYPE_PARAMETER:
		case IMPORT_PATH:
			self.name(node);
			self.type_arguments(children);
	}
}

// A method with a name, or a method of an operator, which is named by its sign.
fn void SourcePrinter.method(&self, uint node)
{
	SyntaxNode* found = self.node(node);
	uint[] children = self.children(node);
	uint parameters = 0;
	while (parameters < children.len - 1 && self.kind(children[parameters]) != RESULT_TYPE
		&& self.kind(children[parameters]) != GUARD) parameters++;
	if (operator_named(self.tree.name(node)) != NONE)
	{
		if (parameters == 1)
		{
			self.out.appendf("%s(", self.tree.name(node));
			self.write(children[0]);
			self.out.append(")");
		}
		else
		{
			self.out.append("(");
			self.write(children[0]);
			self.out.appendf(") %s (", self.tree.name(node));
			self.write(children[1]);
			self.out.append(")");
		}
	}
	else
	{
		if (found.exported) self.out.append("export ");
		self.name(node);
		self.out.append("(");
		self.list(children[:parameters], ", ");
		self.out.append(")");
	}
	foreach (child : children[parameters:children.len - 1 - parameters])
	{
		if (self.kind(child) == RESULT_TYPE) self.type_reference("of", child);
		if (self.kind(child) == GUARD) self.write(child);
	}
	self.out.append(":");
	self.body(children[^1]);
}

fn bool SourcePrinter.is_implicit_chain_input(&self, uint node)
{
	return self.kind(node) == CHAIN_INPUT && self.node(node).number != 0;
}

fn void SourcePrinter.call(&self, uint node, bool chain_step)
{
	uint[] children = self.children(node);
	if (!chain_step && self.is_spread(node))
	{
		self.out.append("spread(");
		self.spread_alternatives(node);
		self.out.append(")");
		return;
	}
	if (!chain_step && self.is_unqualified(children[0], "gather") && children.len == 2 && self.kind(children[1]) == FUNCTION
		&& self.children(children[1]).len == 1)
	{
		self.out.append("gather:");
		self.body(self.children(children[1])[0]);
		return;
	}
	SyntaxKind callee = self.kind(children[0]);
	bool chain_callee = chain_step && (callee == CALL || callee == PERFORM);
	if (callee == NAME || callee == CAPITALIZED || chain_callee || (callee == CALL && self.is_simple(children[0])))
	{
		self.write(children[0], chain_callee);
	}
	else
	{
		self.out.append("(");
		self.write(children[0]);
		self.out.append(")");
	}
	bool inserted_input = children.len > 1 && self.is_implicit_chain_input(children[1]);
	if (inserted_input && children.len == 2 && (callee == NAME || callee == CAPITALIZED)) return;
	usz first = inserted_input ? 2 : 1;
	self.items(children[first..]);
}

fn void SourcePrinter.chain_steps(&self, uint[] steps, bool multiline)
{
	foreach (index, step : steps)
	{
		if (multiline)
		{
			self.line(step);
		}
		else if (index > 0)
		{
			self.out.append(", ");
		}
		self.write(step, true);
	}
}

fn void SourcePrinter.chain(&self, uint[] children)
{
	self.out.append("chain ");
	self.write(children[0]);
	self.out.append(":");
	uint[] steps = children[1..];
	bool fits = self.measuring;
	if (!fits && !self.comment_within(steps))
	{
		DString text;
		SourcePrinter trial = self.measurer(&text);
		sz begun = text.len();
		text.append(" ");
		trial.chain_steps(steps, false);
		fits = self.measured(&text, begun, " end".len);
	}
	if (fits)
	{
		self.out.append(" ");
		self.chain_steps(steps, false);
		self.out.append(" end");
		return;
	}
	self.depth++;
	self.chain_steps(steps, true);
	self.depth--;
	self.line();
	self.out.append("end");
}

// An exposed `or` in a branch value would be read as the next arm separator.
fn bool SourcePrinter.piecewise_value_needs_parentheses(&self, uint node)
{
	uint[] children = self.children(node);
	switch (self.kind(node))
	{
		case BINARY:
			if (self.node(node).operator == OR) return true;
			if (self.node(node).operator != AND) return false;
			return self.piecewise_value_needs_parentheses(children[0]) || self.piecewise_value_needs_parentheses(children[1]);
		case NOT:
			return self.piecewise_value_needs_parentheses(children[0]);
		case MATCHES_TEST:
			uint pattern = children[1];
			if (self.kind(pattern) == AS_PATTERN) pattern = self.children(pattern)[0];
			return self.kind(pattern) == OR_PATTERN;
		default:
			return false;
	}
}

fn void SourcePrinter.piecewise(&self, uint[] arms)
{
	self.out.append("(");
	foreach (arm : arms[:^1])
	{
		self.write(self.children(arm)[0]);
		self.out.append(" : ");
		uint value = self.children(self.children(arm)[1])[0];
		self.pattern_part(value, self.piecewise_value_needs_parentheses(value));
		self.out.append(" or ");
	}
	self.write(self.children(self.children(arms[^1])[1])[0]);
	self.out.append(")");
}

fn void SourcePrinter.match(&self, uint node)
{
	SyntaxNode* found = self.node(node);
	uint[] children = self.children(node);
	usz subjects = (usz)found.number;
	self.out.append("match");
	if (subjects == 1)
	{
		// A tuple as the one subject would be read as several subjects.
		bool tuple = self.kind(children[0]) == TUPLE;
		self.out.append(tuple ? " (" : " ");
		self.write(children[0]);
		if (tuple) self.out.append(")");
	}
	if (subjects > 1)
	{
		self.out.append(" (");
		self.list(children[:subjects], ", ");
		self.out.append(")");
	}
	self.out.append(":");
	self.depth++;
	foreach (arm : children[subjects..])
	{
		self.line(arm);
		self.write(arm);
	}
	self.depth--;
	self.line();
	self.out.append("end");
}

fn void SourcePrinter.handle(&self, uint node)
{
	uint[] children = self.children(node);
	self.out.append("handle ");
	self.write(children[0]);
	foreach (child : children[1..])
	{
		if (self.kind(child) == HANDLER_STATE) self.write(child);
	}
	self.out.append(":");
	self.depth++;
	foreach (child : children[1..])
	{
		if (self.kind(child) == HANDLER_STATE) continue;
		self.line(child);
		self.write(child);
	}
	self.depth--;
	self.line();
	self.out.append("end");
}
