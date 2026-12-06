module mito;
import std::io;
import std::collections::list;

// An interactive Mito session. It keeps the definitions entered so far: a
// method replaces the kept method of the same function with the same
// parameter patterns and guard, a type the kept type of its name, an import the
// kept import of its alias. An expression is reduced with the kept definitions
// and its value printed. Every entry is translated together with the kept
// definitions; when that fails, the error is printed and nothing is kept.
// An entry may span lines: a line that leaves it incomplete waits for the next.

const String SESSION_HELP = `  name(params): body end    define a method; the same head again replaces it
  type, abstract, enum, import    define a type or import a module
  expression                 reduce it and print its value
  :defs     list the kept definitions
  :reset    drop all kept definitions
  :limit N  stop a reduction after N interactions
  :cancel   drop an entry not finished yet
  :help  :quit`;

// A definition the session keeps, owned by the session.
struct KeptDefinition
{
	String key;    // what makes a later definition replace it
	String text;   // its source, alone
	String label;  // names it in errors
}

struct Session
{
	List{KeptDefinition} kept;
	DString pending;   // the lines of an entry not complete yet
	Workers* workers;  // reduces expressions on several agents; null for one thread
	Jit jit;
	bool use_jit;
	ulong max_interactions;
	uint max_cells;
	bool with_prelude;
	OutsideWorld outside;  // where Console writes and reads: the terminal unless a test says otherwise
}

fn void Session.init(&self, Workers* workers = null, bool with_prelude = true)
{
	*self = { .workers = workers, .max_interactions = REPL_MAX_INTERACTIONS, .max_cells = REPL_MAX_CELLS,
		.with_prelude = with_prelude, .outside = the_terminal() };
	self.kept.init(mem);
	self.pending.init(mem);
	self.use_jit = self.jit.init();
}

fn void Session.free(&self)
{
	foreach (definition : self.kept) free_definition(definition);
	self.kept.free();
	self.pending.free();
	self.outside.free();
	if (self.use_jit) self.jit.free();
}

fn void free_definition(KeptDefinition definition) @private
{
	free((void*)definition.key.ptr);
	free((void*)definition.text.ptr);
	free((void*)definition.label.ptr);
}

// Whether the session waits for more lines of an entry.
fn bool Session.waiting(&self) => self.pending.len() > 0;

// Takes one line and returns what to print, which is empty while an entry is
// not complete. Results live in `allocator`.
fn String Session.enter(&self, Allocator allocator, String line)
{
	String trimmed = line.trim();
	if (trimmed == ":cancel")
	{
		bool had = self.waiting();
		self.pending.clear();
		return had ? "cancelled" : "";
	}
	if (!self.waiting() && trimmed.len > 0 && trimmed[0] == ':') return self.command(allocator, trimmed);
	self.pending.append(line);
	self.pending.append("\n");
	String text = self.pending.str_view().copy(allocator);

	SyntaxTree tree;
	tree.init(allocator);
	defer tree.free();
	SourceError definition_error;
	uint? root = parse_file(allocator, &tree, "", text, &definition_error);
	if (try root)
	{
		self.pending.clear();
		return self.define(allocator, &tree, root, text);
	}
	SourceError expression_error;
	if (@ok(parse_block_file(allocator, &tree, "", text, &expression_error)))
	{
		self.pending.clear();
		return self.evaluate(allocator, text);
	}
	if (is_at_the_end(definition_error) || is_at_the_end(expression_error)) return "";
	self.pending.clear();
	bool definition_went_further = definition_error.line > expression_error.line
		|| (definition_error.line == expression_error.line && definition_error.column >= expression_error.column);
	return (definition_went_further ? definition_error : expression_error).describe(allocator);
}

// Whether the parser stopped at the end of the source, so more lines may complete the entry.
fn bool is_at_the_end(SourceError error) @private => error.message.ends_with("found the end of the source");

fn String Session.command(&self, Allocator allocator, String command)
{
	List{String} words;
	words.init(tmem);
	foreach (part : command.tsplit(" "))
	{
		String trimmed = part.trim();
		if (trimmed.len > 0) words.push(trimmed);
	}
	if (words.len() == 0) return "";
	switch (words[0])
	{
		case ":defs":
			DString out;
			out.init(allocator);
			foreach (index, definition : self.kept)
			{
				if (index > 0) out.append("\n");
				out.append(definition.text);
			}
			return out.str_view();
		case ":reset":
			foreach (definition : self.kept) free_definition(definition);
			self.kept.clear();
			return "cleared definitions";
		case ":limit":
			if (words.len() == 2)
			{
				ulong? limit = words[1].to_ulong();
				if (catch limit) return string::format(allocator, "`%s` is not a valid interaction limit", words[1]);
				self.max_interactions = limit;
			}
			else if (words.len() != 1)
			{
				return "usage: :limit N";
			}
			return string::format(allocator, "a reduction stops after %d interactions", self.max_interactions);
		case ":help":
			return SESSION_HELP;
		default:
			return string::format(allocator, "unknown command %s\n%s", command, SESSION_HELP);
	}
}

// The source of the declaration `declarations[index]` of the entry `text`,
// with everything before it on the entry turned into spaces, so that its
// errors give positions in the entry as it was typed.
fn String declaration_source(Allocator allocator, SyntaxTree* tree, uint[] declarations, sz index, String text, bool blank_before) @private
{
	sz start = (sz)offset_of(text, tree.node(declarations[index]).line, tree.node(declarations[index]).column);
	sz end = index + 1 < declarations.len
		? (sz)offset_of(text, tree.node(declarations[index + 1]).line, tree.node(declarations[index + 1]).column)
		: (sz)text.len;
	if (!blank_before) return text[start:end - start].trim().copy(allocator);
	char[] source = alloc::new_array(allocator, char, (usz)end);
	foreach (at, character : text[:end])
	{
		source[at] = at < start && character != '\n' ? ' ' : character;
	}
	return (String)source;
}

// The offset of `column` of `line`, both from 1, counting characters as the lexer does.
fn usz offset_of(String text, uint line, uint column) @private
{
	usz at = 0;
	for (uint current = 1; current < line && at < text.len; at++)
	{
		if (text[at] == '\n') current++;
	}
	for (uint current = 1; current < column && at < text.len; at++)
	{
		if ((text[at] & 0xC0) != 0x80) current++;
	}
	while (at < text.len && (text[at] & 0xC0) == 0x80) at++;
	return at;
}

// Prints a pattern node for `definition_key`, normalizing variable binder names
// so redefining `f(x): ...` as `f(y): ...` replaces the kept method instead of shadowing it.
fn void print_pattern_key(DString* out, SyntaxTree* tree, uint node) @private
{
	SyntaxNode* found = tree.node(node);
	switch (found.kind)
	{
		case NAME_PATTERN:
		case WILDCARD:
			out.append("(param");
			foreach (child : tree.children_of(node))
			{
				out.append(" ");
				print_pattern_key(out, tree, child);
			}
			out.append(")");
			return;
		case AS_PATTERN:
			// Ignore the `as name` alias; keep the underlying pattern structure.
			print_pattern_key(out, tree, tree.child(node, 0));
			return;
		case CONSTRUCTOR_PATTERN:
		case TUPLE_PATTERN:
		case OR_PATTERN:
			out.append("(");
			out.append(SYNTAX_WORDS[found.kind.ordinal]);
			if (found.name_length > 0)
			{
				out.append(" ");
				tree.print_name(out, node);
			}
			foreach (child : tree.children_of(node))
			{
				out.append(" ");
				print_pattern_key(out, tree, child);
			}
			out.append(")");
			return;
		default:
			tree.print(out, node);
	}
}

// What makes a later definition replace a kept one: a method's function, its
// normalized parameter patterns and its guard (ignoring result type and binder
// renames); a type's name; an import's alias.
fn String definition_key(Allocator allocator, SyntaxTree* tree, uint declaration) @private
{
	DString key;
	key.init(allocator);
	SyntaxNode* node = tree.node(declaration);
	switch (node.kind)
	{
		case METHOD:
			key.append("method ");
			tree.print_name(&key, declaration);
			foreach (child : tree.children_of(declaration))
			{
				SyntaxKind child_kind = tree.node(child).kind;
				if (child_kind == BLOCK || child_kind == RESULT_TYPE) continue;
				key.append(" ");
				print_pattern_key(&key, tree, child);
			}
		case IMPORT:
			key.appendf("import %s", tree.name(declaration));
		default:
			key.appendf("type %s", tree.name(declaration));
	}
	return key.str_view();
}

fn String Session.define(&self, Allocator allocator, SyntaxTree* tree, uint root, String text)
{
	uint[] declarations = tree.children_of(root);
	if (declarations.len == 0) return "";
	if (tree.node(declarations[0]).kind == MODULE_HEADER)
	{
		SyntaxNode* header = tree.node(declarations[0]);
		return string::format(allocator, "line %d, column %d: a session has no `module` line", header.line, header.column);
	}
	// The kept definitions with the new ones in their place, or after them.
	List{SourcePart} parts;
	parts.init(allocator);
	List{String} keys;
	keys.init(allocator);
	foreach (definition : self.kept)
	{
		parts.push({ definition.label, definition.text });
		keys.push(definition.key);
	}
	DString messages;
	messages.init(allocator);
	sz[] replaced = alloc::new_array(allocator, sz, declarations.len);
	foreach (index, declaration : declarations)
	{
		String key = definition_key(allocator, tree, declaration);
		SourcePart part = { "", declaration_source(allocator, tree, declarations, index, text, true) };
		replaced[index] = -1;
		foreach (position, kept_key : keys)
		{
			if (kept_key == key) replaced[index] = position;
		}
		if (replaced[index] >= 0)
		{
			parts[replaced[index]] = part;
		}
		else
		{
			parts.push(part);
			keys.push(key);
		}
		SyntaxNode* node = tree.node(declaration);
		DString method_name;
		method_name.init(tmem);
		tree.print_name(&method_name, declaration);
		String what = node.kind == METHOD ? string::tformat("a method of %s", method_name.str_view()) : tree.name(declaration);
		if (node.kind == IMPORT) what = string::tformat("the module %s", tree.name(declaration));
		if (index > 0) messages.append("\n");
		messages.appendf("%s %s", replaced[index] >= 0 ? "replaced" : "defined", what);
	}
	{
		Program program;
		defer program.free();
		if (catch program.translate_parts(allocator, parts.array_view(), "", self.with_prelude)) return program.error.describe(allocator);
	}
	foreach (index, declaration : declarations)
	{
		String key = definition_key(allocator, tree, declaration);
		String source = declaration_source(allocator, tree, declarations, index, text, false);
		String first_line = source;
		if (try newline = source.index_of_char('\n')) first_line = source[:newline];
		KeptDefinition definition = {
			key.copy(mem), source.copy(mem), string::format(mem, "the definition `%s`", first_line.trim()) };
		sz position = -1;
		foreach (at, kept : self.kept)
		{
			if (kept.key == key) position = at;
		}
		if (position >= 0)
		{
			free_definition(self.kept[position]);
			self.kept[position] = definition;
		}
		else
		{
			self.kept.push(definition);
		}
	}
	return messages.str_view();
}

// Reduces the block `text` with the kept definitions and prints its value.
fn String Session.evaluate(&self, Allocator allocator, String text)
{
	List{SourcePart} parts;
	parts.init(allocator);
	foreach (definition : self.kept) parts.push({ definition.label, definition.text });
	Program program;
	defer program.free();
	if (catch program.translate_parts(allocator, parts.array_view(), text, self.with_prelude)) return program.error.describe(allocator);
	Net net;
	net.init();
	defer net.free();
	net.definitions = &program.definitions;
	encode(&net, program.expression);
	Reduction reduction;
	self.outside.stopped.clear();
	if (self.workers && self.workers.agents.len > 1)
	{
		double saved_seconds = self.workers.max_seconds;
		self.workers.max_seconds = 0;
		defer self.workers.max_seconds = saved_seconds;
		reduction = program.reduce_with_the_outside_world(&net, &self.outside, self.max_interactions, self.max_cells,
			self.use_jit ? &self.jit : null, self.workers);
	}
	else
	{
		reduction = program.reduce_with_the_outside_world(&net, &self.outside, self.max_interactions, self.max_cells,
			self.use_jit ? &self.jit : null);
	}
	if (self.outside.stopped.len() > 0) return self.outside.stopped.str_view().copy(allocator);
	switch (reduction.outcome)
	{
		case NORMAL_FORM:
			break;
		case INTERACTION_LIMIT:
			return string::format(allocator, "stopped: no value within %d interactions", self.max_interactions);
		case SIZE_LIMIT:
			return string::format(allocator, "stopped: the net would grow past %d cells", self.max_cells);
		case TIME_LIMIT:
			return "stopped: the time limit was reached";
		case ENDED_AT_A_CALL:
			Term* call = readback_ending_call(allocator, &net, reduction.ending_call);
			DString report;
			report.init(allocator);
			if (!call || !program.report_ending_call(&report, call)) return "the run ended at a call that cannot be read";
			return report.str_view();
	}
	Term* value = readback(allocator, &net);
	if (!value) return "the reduced net is not canonical";
	DString printed;
	printed.init(allocator);
	if (!program.print_result(&printed, value))
	{
		DString report;
		report.init(allocator);
		if (!program.report_stopped(&report, value)) return string::format(allocator, "not a value: %s", value.to_string(allocator));
		return report.str_view();
	}
	return printed.str_view();
}

// `mito` or `mito --repl`: a session on the terminal, with the prelude unless `with_prelude` is false.
fn int run_session(bool with_prelude = true, uint agents = 1)
{
	Workers workers;
	bool has_workers = agents > 1;
	if (has_workers) workers.init(agents);
	defer if (has_workers) workers.free();
	Session session;
	session.init(has_workers ? &workers : null, with_prelude);
	defer session.free();
	io::printn("Mito. Enter definitions and expressions; :help lists the commands, :quit ends.");
	// Every turn reads a line, and the loop ends at the end of the input or at :quit.
	while (true)
	{
		io::print(session.waiting() ? "  ... " : "mito> ");
		(void)io::stdout().flush();
		@pool()
		{
			String? line = io::treadline();
			if (catch line)
			{
				io::printn();
				if (session.waiting())
				{
					io::eprintn("incomplete entry at end of input");
					return 1;
				}
				return 0;
			}
			String trimmed = line.trim();
			if (trimmed == ":quit" || trimmed == ":q") return 0;
			String output = session.enter(tmem, line);
			if (output.len > 0) io::printn(output);
		};
	}
}
