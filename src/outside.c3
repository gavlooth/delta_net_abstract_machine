module mito;
import std::io;
import std::io::file;
import std::collections::list;

// ---- Input and output
//
// The prelude declares the effects Console, Files and FileError. An operation
// of Console or Files that no handler of the program takes reaches the root of
// the run, unlift(continue(k, unhandled operation(site, request))) (effects.c3),
// and the reduction ends at that call. The run command then performs the
// operation itself, on the thread that called it, puts the answer in the
// call's place (`resume_at_ending_call`) and reduces again, so the program
// goes on with the answer. No agent ever acts on the outside world: the walk
// from the root reaches such a call only once everything written before it
// has been performed, so operations happen in source order on any number of
// agents. A program can take the same operations with a handler of its own,
// which is how the tests capture output.
//
// A failure of the outside world (a file that is not there, no permission) is
// answered with the request of FileError; an operation of Files continues with
// AnswerChecked(site), which performs a request it is given at the operation's
// place and gives any other value as it is, so the program's handlers of
// FileError take it there.

const uint NO_OPERATION = uint::max;

// The operations of the prelude's Console, Files and FileError, by their index
// in Program.operations, which is a request's tag, and the prelude's Option,
// whose Some and None answer Console.readLine. NO_OPERATION and 0 without the prelude.
struct OutsideOperations
{
	uint print;
	uint read_line;
	uint read_file;
	uint write_file;
	uint cannot_read;
	uint cannot_write;
	TypeIndex option_type;
	ushort some_tag;
	ushort none_tag;
	TypeIndex answer_checked_type;  // made on first use by the translation; not in images
	uint cell_create;
	uint cell_read;
	uint cell_write;
	uint invalid_cell;
	TypeIndex cell_type;
	uint foreign_failed;
	TypeIndex foreign_handle_type;
}

const OutsideOperations NO_OUTSIDE_OPERATIONS = { NO_OPERATION, NO_OPERATION, NO_OPERATION, NO_OPERATION, NO_OPERATION,
	NO_OPERATION, 0, 0, 0, 0, NO_OPERATION, NO_OPERATION, NO_OPERATION, NO_OPERATION, 0, NO_OPERATION, 0 };

// The operation of FileError or CellError that the outside world performs where `operation` was, or NO_OPERATION.
fn uint OutsideOperations.failure_of(&self, uint operation)
{
	if (operation == NO_OPERATION) return NO_OPERATION;
	if (operation == self.read_file) return self.cannot_read;
	if (operation == self.write_file) return self.cannot_write;
	if (operation == self.cell_read || operation == self.cell_write) return self.invalid_cell;
	return NO_OPERATION;
}

fn uint Program.failure_of(&self, uint operation)
{
	uint built_in = self.outside.failure_of(operation);
	if (built_in != NO_OPERATION) return built_in;
	if (self.outside.foreign_failed != NO_OPERATION && self.find_foreign_binding(operation) != null)
	{
		return self.outside.foreign_failed;
	}
	return NO_OPERATION;
}

// Notes the operations of the prelude's Console, Files and FileError and its
// Option, once the types and effects of every module are declared.
fn void Translator.find_outside_operations(&self)
{
	Program* program = self.program;
	if (!self.has_prelude) return;
	foreach (operation_index, operation : program.operations)
	{
		EffectInfo effect = program.effects[operation.effect];
		if (effect.declared_in != self.prelude_module) continue;
		uint index = (uint)operation_index;
		switch (effect.name)
		{
			case "Console":
				if (operation.name == "print") program.outside.print = index;
				if (operation.name == "readLine") program.outside.read_line = index;
			case "Files":
				if (operation.name == "read") program.outside.read_file = index;
				if (operation.name == "write") program.outside.write_file = index;
			case "FileError":
				if (operation.name == "cannotRead") program.outside.cannot_read = index;
				if (operation.name == "cannotWrite") program.outside.cannot_write = index;
			case "Cells":
				if (operation.name == "create") program.outside.cell_create = index;
				if (operation.name == "read") program.outside.cell_read = index;
				if (operation.name == "write") program.outside.cell_write = index;
			case "CellError":
				if (operation.name == "invalidCell") program.outside.invalid_cell = index;
			case "ForeignError":
				if (operation.name == "failed") program.outside.foreign_failed = index;
		}
	}
	foreach (constructor : program.constructors)
	{
		if (constructor.declared_in != self.prelude_module) continue;
		if (program.type_name(constructor.type) == "Option")
		{
			program.outside.option_type = constructor.type;
			if (constructor.name == "Some") program.outside.some_tag = constructor.tag;
			if (constructor.name == "None") program.outside.none_tag = constructor.tag;
		}
		else if (program.type_name(constructor.type) == "Cell")
		{
			program.outside.cell_type = constructor.type;
		}
		else if (program.type_name(constructor.type) == "ForeignHandle")
		{
			program.outside.foreign_handle_type = constructor.type;
		}
	}
}

// The continuation of an operation of Files performed at `site`:
// AnswerChecked(site). continue(AnswerChecked(site), r) for a request r, the
// run command's answer to a failure, performs r there: Performed(site, r,
// Returned); for any other value it is Done(value).
fn Term* Translator.answer_checked(&self, uint site)
{
	Program* program = self.program;
	Allocator allocator = self.allocator;
	self.computation_runtime();
	if (program.outside.answer_checked_type == 0)
	{
		TypeIndex type = self.added_continuation_type(1);
		program.outside.answer_checked_type = type;
		self.add_method(program.continue_function, { type, self.request_type() }, parse_term(allocator, string::tformat(
			"λt.λr.[t (λs.{%d:%d s r {%d:0}})]", program.computation_type, PERFORMED_TAG, program.returned_type)));
		self.add_method(program.continue_function, { type, ANY_TYPE }, parse_term(allocator, string::tformat(
			"λt.λx.{%d:%d x}", program.computation_type, DONE_TAG)));
	}
	return constructor_term(allocator, program.outside.answer_checked_type, 0, self.terms({ number_term(allocator, site) }));
}

// Where Console writes and reads, and where Cells live outside the net.
struct OutsideWorld
{
	OutStream output;
	InStream input;
	DString stopped;   // why the run stopped at an operation that could not be performed, in words; empty otherwise
	ulong performed;   // the operations performed
	DynamicArenaAllocator cell_arena;
	List{Term*} cells;
	bool cells_initialized;
	ForeignWorld foreign;
}

fn OutsideWorld the_terminal() => { .output = io::stdout(), .input = io::stdin() };

fn void OutsideWorld.ensure_cells(&self)
{
	if (self.cells_initialized) return;
	self.cell_arena.init(mem, 4096);
	self.cells.init(mem);
	self.cells_initialized = true;
}

fn void OutsideWorld.free(&self)
{
	self.stopped.free();
	self.foreign.free();
	if (self.cells_initialized)
	{
		self.cells.free();
		self.cell_arena.free();
		self.cells_initialized = false;
	}
}

fn void OutsideWorld.stop_with(&self, String why)
{
	if (!self.stopped) self.stopped.init(mem);
	self.stopped.clear();
	self.stopped.append(why);
}

// Reduces `net`, and each time the run ends at an operation of Console or
// Files that no handler took, performs it, puts the answer in the call's
// place and reduces again. Returns the last reduction's outcome with the
// rules of all of them. When an operation cannot be performed (output that
// cannot be written, a value that is not one), the run stops at its call
// with `world.stopped` saying why.
fn Reduction Program.reduce_with_the_outside_world(&self, Net* net, OutsideWorld* world, ulong max_interactions = ulong::max,
	uint max_cells = DEFAULT_MAX_CELLS, Jit* jit = null, Workers* workers = null)
{
	Reduction total;
	ulong remaining = max_interactions;
	// The pools of every turn come out of this one. Out of a pool with little
	// room left, as the translation leaves the caller's, each would get its own
	// memory from the heap, which took most of the time of a turn.
	total.outcome = INTERACTION_LIMIT;
	@pool()
	{
		// Every turn applies a rule at least, the continuation taking the answer, so the turns end with the interactions.
		for (ulong turn = 0; turn < max_interactions; turn++)
		{
			Reduction reduction = normalize(net, remaining, max_cells, jit, workers);
			total.add(&reduction);
			total.outcome = reduction.outcome;
			total.ending_call = reduction.ending_call;
			remaining -= min(remaining, reduction.total());
			if (reduction.outcome != ENDED_AT_A_CALL || self.computation_type == 0
				|| (self.outside.print == NO_OPERATION && self.foreign_bindings.len() == 0)) break;
			bool answered;
			@pool()
			{
				answered = self.perform_outside(net, world, reduction.ending_call, max_cells, &total, &remaining);
			};
			if (!answered) break;
			world.performed++;
			total.outcome = INTERACTION_LIMIT;
		}
	};
	return total;
}

// Performs the operation of Console or Files at which the run ended at `call`
// and puts its answer in the call's place. Returns false, leaving the net as
// it is, for any other call, and when the operation cannot be performed, with
// `world.stopped` saying why.
fn bool Program.perform_outside(&self, Net* net, OutsideWorld* world, uint call, uint max_cells, Reduction* total, ulong* remaining)
{
	Term* read = readback_ending_call(tmem, net, call);
	if (!read || read.kind != CALL || read.function_index != self.unhandled_function || read.arguments.len != 2) return false;
	Term* request = read.arguments[1];
	if (request.kind != CONSTRUCTOR || request.type != self.request_type) return false;
	OutsideOperations* outside = &self.outside;
	uint operation = request.tag;
	Term* answer;
	if (operation == outside.print)
	{
		if (request.fields.len < 1) return false;
		String? written = self.written_text(request.fields[0], world);
		if (catch written) return false;
		DString line;
		line.init(tmem);
		line.append(written);
		line.append("\n");
		if (catch problem = write_and_flush(world.output, line.str_view()))
		{
			world.stop_with(string::tformat("Console.print: the output cannot be written (%s)", failure_reason(problem)));
			return false;
		}
		answer = text_term(tmem, written);
	}
	else if (operation == outside.read_line)
	{
		String? line = io::treadline(world.input);
		if (catch problem = line)
		{
			if (problem != io::EOF)
			{
				world.stop_with(string::tformat("Console.readLine: the input cannot be read (%s)", failure_reason(problem)));
				return false;
			}
			answer = constructor_term(tmem, outside.option_type, outside.none_tag, {});
		}
		else
		{
			answer = constructor_term(tmem, outside.option_type, outside.some_tag, terms_in_tmem({ text_term(tmem, line) }));
		}
	}
	else if (operation == outside.read_file)
	{
		if (request.fields.len < 1) return false;
		Term* path = request.fields[0];
		if (path.kind != TEXT)
		{
			answer = self.file_failure(outside.cannot_read, path, "the path is not a text");
		}
		else if (file::is_dir(path.text))
		{
			answer = self.file_failure(outside.cannot_read, path, "it is a directory");
		}
		else
		{
			long? size = file::get_size(path.text);
			if (catch problem = size)
			{
				answer = self.file_failure(outside.cannot_read, path, failure_reason(problem));
			}
			else if (size < 0 || (ulong)size > (1ul << 31))
			{
				answer = self.file_failure(outside.cannot_read, path, "the file is too large");
			}
			else
			{
				char[]? contents = file::load(tmem, path.text);
				if (catch load_problem = contents)
				{
					answer = self.file_failure(outside.cannot_read, path, failure_reason(load_problem));
				}
				else if (contents.len > (1ul << 31))
				{
					answer = self.file_failure(outside.cannot_read, path, "the file is too large");
				}
				else
				{
					answer = text_term(tmem, (String)contents);
				}
			}
		}
	}
	else if (operation == outside.write_file)
	{
		if (request.fields.len < 2) return false;
		Term* path = request.fields[0];
		String? written = self.written_text(request.fields[1], world);
		if (catch written) return false;
		if (path.kind != TEXT)
		{
			answer = self.file_failure(outside.cannot_write, path, "the path is not a text");
		}
		else if (catch problem = file::save(path.text, written))
		{
			answer = self.file_failure(outside.cannot_write, path, failure_reason(problem));
		}
		else
		{
			answer = text_term(tmem, written);
		}
	}
	else if (operation == outside.cell_create && outside.cell_create != NO_OPERATION)
	{
		if (request.fields.len < 1) return false;
		world.ensure_cells();
		long id = (long)world.cells.len();
		world.cells.push(clone_term(&world.cell_arena, request.fields[0]));
		answer = constructor_term(tmem, outside.cell_type, 0, terms_in_tmem({ number_term(tmem, id) }));
	}
	else if (operation == outside.cell_read && outside.cell_read != NO_OPERATION)
	{
		if (request.fields.len < 1) return false;
		Term* handle = request.fields[0];
		long id;
		if (!extract_cell_id(handle, outside.cell_type, &id))
		{
			answer = self.file_failure(outside.invalid_cell, handle, "not a Cell handle");
		}
		else if (!world.cells_initialized || id < 0 || (sz)id >= world.cells.len())
		{
			answer = self.file_failure(outside.invalid_cell, handle, "unknown Cell handle");
		}
		else
		{
			answer = clone_term(tmem, world.cells[(usz)id]);
		}
	}
	else if (operation == outside.cell_write && outside.cell_write != NO_OPERATION)
	{
		if (request.fields.len < 2) return false;
		Term* handle = request.fields[0];
		Term* value = request.fields[1];
		long id;
		if (!extract_cell_id(handle, outside.cell_type, &id))
		{
			answer = self.file_failure(outside.invalid_cell, handle, "not a Cell handle");
		}
		else if (!world.cells_initialized || id < 0 || (sz)id >= world.cells.len())
		{
			answer = self.file_failure(outside.invalid_cell, handle, "unknown Cell handle");
		}
		else
		{
			world.cells[(usz)id] = clone_term(&world.cell_arena, value);
			answer = value;
		}
	}
	else
	{
		ForeignBinding* binding = self.find_foreign_binding(operation);
		if (binding == null) return false;
		if (!self.perform_foreign(binding, request, world, &answer)) return false;
	}
	Reduction erased = resume_at_ending_call(net, call, answer, max_cells);
	total.add(&erased);
	*remaining -= min(*remaining, erased.total());
	return true;
}

faultdef NOT_A_VALUE;

// `value` as Console.print and Files.write write it: a text as its
// characters, any other value as the run command prints a result. A value
// that is not one stops the run, with the report of why in `world.stopped`.
fn String? Program.written_text(&self, Term* value, OutsideWorld* world)
{
	DString out;
	out.init(tmem);
	if (self.print_result(&out, value, true)) return out.str_view();
	DString report;
	report.init(tmem);
	world.stop_with(self.report_stopped(&report, value) ? report.str_view()
		: string::tformat("the value to write is not a value: %s", value.to_string(tmem)));
	return NOT_A_VALUE~;
}

fn void? write_and_flush(OutStream output, String text) @private
{
	io::write_all(output, text)!;
	if (&output.flush) output.flush()!;
}

// The request FileError.cannotRead(path, reason) or cannotWrite(path, reason).
fn Term* Program.file_failure(&self, uint operation, Term* path, String reason)
{
	return constructor_term(tmem, self.request_type, (ushort)operation, terms_in_tmem({ path, text_term(tmem, reason) }));
}

// `terms` copied to the temporary allocator, for a term that outlives the array literal.
fn Term*[] terms_in_tmem(Term*[] terms) @private
{
	Term*[] copy = alloc::new_array(tmem, Term*, terms.len);
	copy[..] = terms[..];
	return copy;
}

fn bool extract_cell_id(Term* term, TypeIndex cell_type, long* id) @private
{
	if (!term || term.kind != CONSTRUCTOR || term.type != cell_type || term.tag != 0 || term.fields.len != 1) return false;
	if (term.fields[0].kind != NUMBER) return false;
	*id = term.fields[0].number;
	return true;
}

fn Term*[] clone_terms(Allocator allocator, Term*[] terms) @private
{
	Term*[] copy = alloc::new_array(allocator, Term*, terms.len);
	foreach (i, item : terms) copy[i] = clone_term(allocator, item);
	return copy;
}

fn Term* clone_term(Allocator allocator, Term* term)
{
	if (!term) return null;
	switch (term.kind)
	{
		case BOUND_VARIABLE: return bound_variable(allocator, term.index);
		case FREE_VARIABLE: return free_variable(allocator, term.name);
		case ABSTRACTION: return abstraction(allocator, clone_term(allocator, term.body));
		case APPLICATION: return application(allocator, clone_term(allocator, term.function), clone_term(allocator, term.argument));
		case NUMBER: return number_term(allocator, term.number);
		case F64: return f64_term(allocator, term.f64_number);
		case TEXT: return text_term(allocator, term.text);
		case TEXT_JOIN: return text_join_term(allocator, clone_terms(allocator, term.parts));
		case OPERATION: return operation_term(allocator, term.operation, clone_term(allocator, term.left), clone_term(allocator, term.right));
		case CONSTRUCTOR: return constructor_term(allocator, term.type, term.tag, clone_terms(allocator, term.fields));
		case MATCH: return match_term(allocator, clone_term(allocator, term.inspected), clone_terms(allocator, term.arms));
		case CALL: return call_term(allocator, term.function_index, clone_terms(allocator, term.arguments));
		case ARRAY: return array_term(allocator, term.element_type, term.element_type_given, term.constructed, clone_terms(allocator, term.elements));
		case LENGTH: return length_term(allocator, clone_term(allocator, term.array));
		case AT: return at_term(allocator, clone_term(allocator, term.array), clone_term(allocator, term.position));
		case UPDATE: return update_term(allocator, clone_term(allocator, term.array), clone_term(allocator, term.position), clone_term(allocator, term.value));
	}
}

// Why the outside world failed, in words.
fn String failure_reason(fault problem)
{
	if (problem == io::FILE_NOT_FOUND) return "no such file";
	if (problem == io::NO_PERMISSION) return "no permission";
	if (problem == io::FILE_IS_DIR) return "it is a directory";
	if (problem == io::PARENT_DIR_MISSING || problem == io::PATH_COULD_NOT_BE_FOUND || problem == io::FILE_NOT_DIR) return "no such directory";
	if (problem == io::OUT_OF_SPACE) return "no space left";
	if (problem == io::READ_ONLY) return "the file system is read-only";
	if (problem == io::NAME_TOO_LONG) return "the name is too long";
	if (problem == io::INTERRUPTED) return "interrupted";
	if (problem == io::WOULD_BLOCK) return "would block";
	if (problem == io::ALREADY_EXISTS) return "the file already exists";
	if (problem == io::BUSY) return "the resource is busy";
	if (problem == io::TOO_MANY_DESCRIPTORS) return "too many open files";
	if (problem == io::INCOMPLETE_WRITE) return "incomplete write";
	return string::tformat("%s", problem).to_lower_tcopy();
}
