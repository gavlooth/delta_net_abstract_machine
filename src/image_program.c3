module mito;
import std::io;
import std::io::file;
import std::os::posix;
import std::collections::list;
import libc;

extern fn CInt chmod(ZString path, uint mode);

// Program images from source: `mito build program.mito -o program.mitoimg`
// writes the translated Definitions and a net that holds the call of main()
// as an image (src/image.c3), and in the image's extra section the program's
// names: what printing a result needs beyond Definitions: the constructors with
// their names and fields, the type of computations, the places where
// operations are performed, for the message of one that no handler takes, and
// the run sites and method places, for the report of a run that stops
// (report.c3). The image's checksums cover them.
//
// The names are text, one entry a line, each a word and then its parts:
//   mito program names 4
//   computation <type> <unhandled operation function>
//   constructor <type> <tag> <added 0|1> "<name>" <field count> <named fields> "<field>"...
//   site <kind> <line> <column> "<path>" "<what>"
//   run <kind> <key> <arity> <swapped 0|1> "<sign>" "<left>" "<right>" <line> <column> "<path>"
//   method <method> <line> <column> "<path>"
//   negate <function>
//   outside <request type> <print> <readLine> <read> <write> <cannotRead> <cannotWrite> <Option> <Some> <None>
// Names and texts are written as text literals, with quotes and escapes. The
// outside line, written when the program has the prelude, gives the
// operations the run command performs (outside.c3) by their requests' tags.

const String NAMES_HEADER = "mito program names 4";

faultdef NAMES_DAMAGED, IMAGE_HAS_NO_NAMES;

// Writes `program` and a net that holds the call of its main() as an image
// at `path`, with the program's names in it.
fn void? Program.write_program_image(&self, String path)
{
	@pool()
	{
		Term* main_call = self.call_without_arguments(tmem, "main");
		if (!main_call)
		{
			self.error = { path, 0, 0, "the program has no method `main()`" };
			return SOURCE_ERROR~;
		}
		Net net;
		net.init();
		defer net.free();
		net.definitions = &self.definitions;
		encode(&net, main_call);
		DString names;
		names.init(tmem);
		names.appendf("%s\ncomputation %d %d\n", NAMES_HEADER, self.computation_type, self.unhandled_function);
		foreach (constructor : self.constructors)
		{
			names.appendf("constructor %d %d %d ", constructor.type, constructor.tag,
				constructor.declared_in == ADDED_BY_TRANSLATION ? 1 : 0);
			append_text_literal(&names, constructor.name);
			names.appendf(" %d %d", constructor.field_count, constructor.fields.len);
			foreach (field : constructor.fields)
			{
				names.append(" ");
				append_text_literal(&names, field);
			}
			names.append("\n");
		}
		foreach (site : self.sites)
		{
			names.appendf("site %d %d %d ", site.kind.ordinal, site.line, site.column);
			append_text_literal(&names, site.path);
			names.append(" ");
			append_text_literal(&names, site.what);
			names.append("\n");
		}
		foreach (site : self.run_sites)
		{
			names.appendf("run %d %d %d %d ", site.kind.ordinal, site.key, site.arity, site.swapped ? 1 : 0);
			foreach (text : (String[]){ site.sign, site.left, site.right })
			{
				append_text_literal(&names, text);
				names.append(" ");
			}
			names.appendf("%d %d ", site.line, site.column);
			append_text_literal(&names, site.path);
			names.append("\n");
		}
		foreach (method, place : self.method_places)
		{
			if (place.line == 0) continue;
			names.appendf("method %d %d %d ", method, place.line, place.column);
			append_text_literal(&names, place.path);
			names.append("\n");
		}
		if (self.has_negate) names.appendf("negate %d\n", self.negate_function);
		OutsideOperations outside = self.outside;
		if (outside.print != NO_OPERATION)
		{
			names.appendf("outside %d %d %d %d %d %d %d %d %d %d\n", self.request_type, outside.print, outside.read_line,
				outside.read_file, outside.write_file, outside.cannot_read, outside.cannot_write, outside.option_type,
				outside.some_tag, outside.none_tag);
			if (outside.cell_create != NO_OPERATION)
			{
				names.appendf("cells %d %d %d %d %d\n", outside.cell_create, outside.cell_read, outside.cell_write,
					outside.invalid_cell, outside.cell_type);
			}
			if (outside.foreign_failed != NO_OPERATION)
			{
				names.appendf("foreign_outside %d %d\n", outside.foreign_failed, outside.foreign_handle_type);
			}
		}
		foreach (binding : self.foreign_bindings)
		{
			names.appendf("foreign %d %d %d %d %d %d ", binding.operation, binding.is_host ? 1 : 0, binding.is_pure ? 1 : 0,
				binding.closes_first_handle ? 1 : 0, binding.return_type.ordinal, binding.return_handle_type);
			append_text_literal(&names, binding.effect_name);
			names.append(" ");
			append_text_literal(&names, binding.op_name);
			names.append(" ");
			append_text_literal(&names, binding.library_name);
			names.append(" ");
			append_text_literal(&names, binding.c_symbol);
			names.append(" ");
			append_text_literal(&names, binding.return_close_sym);
			names.appendf(" %d", binding.params.len);
			foreach (p : binding.params)
			{
				names.appendf(" %d %d", p.type.ordinal, p.handle_type);
			}
			names.append("\n");
		}
		if (catch problem = write_image(path, &self.definitions, &net, (char[])names.str_view()))
		{
			self.error = { path, 0, 0, string::format(self.allocator, "the image cannot be written (%s)", problem) };
			return SOURCE_ERROR~;
		}
	};
}

// The words of one line of the names; a text literal is one word, with its quotes.
fn String[] names_words(String line) @private
{
	List{String} words;
	words.init(tmem);
	usz at = 0;
	// Every turn takes at least one byte, so the loop ends.
	while (at < line.len)
	{
		if (line[at] == ' ')
		{
			at++;
			continue;
		}
		usz start = at;
		if (line[at] == '"')
		{
			at++;
			while (at < line.len && line[at] != '"')
			{
				if (line[at] == '\\')
				{
					if (at + 1 >= line.len)
					{
						at = line.len;
						break;
					}
					at += 2;
				}
				else
				{
					at++;
				}
			}
			if (at < line.len && line[at] == '"') at++;
		}
		else
		{
			while (at < line.len && line[at] != ' ') at++;
		}
		words.push(line[start:at - start]);
	}
	return words.array_view();
}

fn uint? names_number(String word) @private
{
	uint? number = word.to_uint();
	if (catch number) return NAMES_DAMAGED~;
	return number;
}

fn String? names_text(Allocator allocator, String word) @private
{
	if (word.len < 2 || word[0] != '"' || word[word.len - 1] != '"') return NAMES_DAMAGED~;
	// Verify the closing quote is not escaped (odd number of trailing backslashes).
	usz slashes = 0;
	for (usz i = word.len - 1; i > 1 && word[i - 1] == '\\'; i--) slashes++;
	if (slashes % 2 == 1) return NAMES_DAMAGED~;
	return unescape_text(word).copy(allocator);
}

// Reads the program's names, from the extra section of the image its
// Definitions come from, into `self`.
fn void? Program.read_names(&self, char[] read)
{
	self.constructors.clear();
	self.sites.clear();
	self.run_sites.clear();
	self.method_places.clear();
	self.has_negate = false;
	self.negate_function = 0;
	self.computation_type = 0;
	self.unhandled_function = 0;
	self.request_type = 0;
	self.outside = NO_OUTSIDE_OPERATIONS;
	self.foreign_bindings.clear();
	Allocator allocator = self.allocator;
	@pool()
	{
		String[] lines = ((String)read).tsplit("\n");
		if (lines.len < 2 || lines[0] != NAMES_HEADER) return NAMES_DAMAGED~;
		foreach (index, line : lines[1..])
		{
			if (line.len == 0) continue;
			String[] words = names_words(line);
			if (words.len == 0) continue;
			switch (words[0])
			{
				case "computation":
					if (words.len != 3) return NAMES_DAMAGED~;
					uint comp_type = names_number(words[1])!;
					uint unhandled = names_number(words[2])!;
					if (comp_type >= self.definitions.types.len()) return NAMES_DAMAGED~;
					if (comp_type != 0 && unhandled >= self.definitions.functions.len()) return NAMES_DAMAGED~;
					self.computation_type = (TypeIndex)comp_type;
					self.unhandled_function = unhandled;
				case "constructor":
					if (words.len < 7) return NAMES_DAMAGED~;
					uint type_num = names_number(words[1])!;
					uint tag_num = names_number(words[2])!;
					uint field_count = names_number(words[5])!;
					uint named = names_number(words[6])!;
					if (type_num >= self.definitions.types.len() || tag_num > ushort::max || named > field_count) return NAMES_DAMAGED~;
					if (words.len != 7 + (usz)named) return NAMES_DAMAGED~;
					String[] fields = alloc::new_array(allocator, String, named);
					foreach (field, &name : fields) *name = names_text(allocator, words[7 + field])!;
					self.constructors.push({ names_text(allocator, words[4])!, (TypeIndex)type_num, (ushort)tag_num,
						field_count, names_number(words[3])! == 1 ? ADDED_BY_TRANSLATION : EVERY_MODULE, true, fields, {}, {}, {} });
				case "site":
					if (words.len != 6) return NAMES_DAMAGED~;
					uint kind = names_number(words[1])!;
					if (kind >= SiteKind::values.len) return NAMES_DAMAGED~;
					self.sites.push({ SiteKind::from_ordinal(kind), names_text(allocator, words[4])!, names_number(words[2])!,
						names_number(words[3])!, names_text(allocator, words[5])! });
				case "run":
					if (words.len != 11) return NAMES_DAMAGED~;
					uint kind = names_number(words[1])!;
					if (kind >= RunSiteKind::values.len) return NAMES_DAMAGED~;
					self.run_sites.push({ RunSiteKind::from_ordinal(kind), names_number(words[2])!, names_number(words[3])!,
						names_number(words[4])! == 1, names_text(allocator, words[5])!, names_text(allocator, words[6])!,
						names_text(allocator, words[7])!, names_text(allocator, words[10])!, names_number(words[8])!,
						names_number(words[9])! });
				case "method":
					if (words.len != 5) return NAMES_DAMAGED~;
					uint method = names_number(words[1])!;
					if (method >= self.definitions.methods.len()) return NAMES_DAMAGED~;
					while (self.method_places.len() <= method) self.method_places.push({});
					self.method_places[method] = { names_text(allocator, words[4])!, names_number(words[2])!, names_number(words[3])! };
				case "negate":
					if (words.len != 2) return NAMES_DAMAGED~;
					self.negate_function = names_number(words[1])!;
					if (self.negate_function >= self.definitions.functions.len()) return NAMES_DAMAGED~;
					self.has_negate = true;
				case "outside":
					if (words.len != 11) return NAMES_DAMAGED~;
					uint[10] numbers;
					foreach (position, &number : numbers) *number = names_number(words[position + 1])!;
					if (numbers[0] >= self.definitions.types.len() || numbers[7] >= self.definitions.types.len()
						|| numbers[8] > ushort::max || numbers[9] > ushort::max)
					{
						return NAMES_DAMAGED~;
					}
					self.request_type = (TypeIndex)numbers[0];
					self.outside.print = numbers[1];
					self.outside.read_line = numbers[2];
					self.outside.read_file = numbers[3];
					self.outside.write_file = numbers[4];
					self.outside.cannot_read = numbers[5];
					self.outside.cannot_write = numbers[6];
					self.outside.option_type = (TypeIndex)numbers[7];
					self.outside.some_tag = (ushort)numbers[8];
					self.outside.none_tag = (ushort)numbers[9];
					self.outside.answer_checked_type = 0;
				case "cells":
					if (words.len != 6) return NAMES_DAMAGED~;
					uint[5] cnums;
					foreach (position, &number : cnums) *number = names_number(words[position + 1])!;
					if (cnums[4] >= self.definitions.types.len()) return NAMES_DAMAGED~;
					self.outside.cell_create = cnums[0];
					self.outside.cell_read = cnums[1];
					self.outside.cell_write = cnums[2];
					self.outside.invalid_cell = cnums[3];
					self.outside.cell_type = (TypeIndex)cnums[4];
				case "foreign_outside":
					if (words.len != 3) return NAMES_DAMAGED~;
					uint f_failed = names_number(words[1])!;
					uint f_htype = names_number(words[2])!;
					if (f_htype >= self.definitions.types.len()) return NAMES_DAMAGED~;
					self.outside.foreign_failed = f_failed;
					self.outside.foreign_handle_type = (TypeIndex)f_htype;
				case "foreign":
					if (words.len < 13) return NAMES_DAMAGED~;
					uint op = names_number(words[1])!;
					bool is_host = names_number(words[2])! != 0;
					bool is_pure = names_number(words[3])! != 0;
					bool closes_first = names_number(words[4])! != 0;
					uint ret_ord = names_number(words[5])!;
					uint ret_htype = names_number(words[6])!;
					if (ret_ord >= FfiType::values.len || ret_htype >= self.definitions.types.len()) return NAMES_DAMAGED~;
					String eff_name = names_text(allocator, words[7])!;
					String op_name = names_text(allocator, words[8])!;
					String lib_name = names_text(allocator, words[9])!;
					String c_sym = names_text(allocator, words[10])!;
					String ret_close = names_text(allocator, words[11])!;
					uint pcount = names_number(words[12])!;
					if (words.len != 13 + (usz)pcount * 2) return NAMES_DAMAGED~;
					ForeignParam[] params = alloc::new_array(allocator, ForeignParam, pcount);
					for (uint pi = 0; pi < pcount; pi++)
					{
						uint pord = names_number(words[13 + (usz)pi * 2])!;
						uint phtype = names_number(words[13 + (usz)pi * 2 + 1])!;
						if (pord >= FfiType::values.len || phtype >= self.definitions.types.len()) return NAMES_DAMAGED~;
						params[pi] = { FfiType::from_ordinal(pord), (TypeIndex)phtype };
					}
					self.foreign_bindings.push({
						.operation = op,
						.effect_name = eff_name,
						.op_name = op_name,
						.library_name = lib_name,
						.c_symbol = c_sym,
						.is_host = is_host,
						.is_pure = is_pure,
						.closes_first_handle = closes_first,
						.return_close_sym = ret_close,
						.return_type = FfiType::from_ordinal(ret_ord),
						.return_handle_type = (TypeIndex)ret_htype,
						.params = params,
					});
				default:
					return NAMES_DAMAGED~;
			}
		}
	};
}

// Why an image could not be run, in words.
fn String image_problem(fault problem)
{
	if (problem == NAMES_DAMAGED) return "the program's names in the image are damaged";
	if (problem == IMAGE_HAS_NO_NAMES) return "the image holds no program names (it was not written by mito build)";
	if (problem == io::FILE_NOT_FOUND) return "the file is not there";
	return image_fault_message(problem);
}

// Loads the image at `path`, with the program's names in it, into `program` and `net`.
fn void? load_program_image(Program* program, Net* net, String path)
{
	return load_program_image_at_offset(program, net, path, 0, 0);
}

// Loads a program image embedded inside `path` at `[offset, offset + length)`.
fn void? load_program_image_at_offset(Program* program, Net* net, String path, ulong offset, ulong length)
{
	program.definitions.free();
	char[] names;
	load_image_at_offset(path, offset, length, &program.definitions, net, DEFAULT_RESERVED_CELLS, &names)!;
	defer mem::free(names.ptr);
	fault problem = names.len == 0 ? IMAGE_HAS_NO_NAMES : @catch(program.read_names(names));
	if (problem)
	{
		net.free();
		program.definitions.free();
		return problem~;
	}
}

const String EXEC_FOOTER_MAGIC = "MITOEXEC";

// Appended to the end of a standalone executable produced by `mito build --executable`.
struct ExecFooter
{
	ulong image_offset;
	ulong image_length;
	char[8] magic;
}

// Checks whether `exe_path` ends with a valid embedded Mito program image footer.
fn bool find_embedded_image(String exe_path, ulong* offset_out, ulong* length_out)
{
	File? exe = file::open(exe_path, "rb");
	if (catch exe) return false;
	defer (void)exe.close();
	long? size_opt = exe.size();
	if (catch size_opt) return false;
	if (size_opt <= ExecFooter::size) return false;
	ulong file_size = (ulong)size_opt;
	if (catch exe.seek((long)(file_size - ExecFooter::size))) return false;
	ExecFooter footer;
	char[] footer_bytes = ((char*)&footer)[:ExecFooter::size];
	usz done = 0;
	while (done < footer_bytes.len)
	{
		sz? r = exe.read(footer_bytes[done..]);
		if (catch r) return false;
		if (r <= 0) return false;
		done += (usz)r;
	}
	if ((String)footer.magic[:EXEC_FOOTER_MAGIC.len] != EXEC_FOOTER_MAGIC) return false;
	ulong payload_end = file_size - ExecFooter::size;
	if (footer.image_length == 0 || footer.image_offset > payload_end || footer.image_length != payload_end - footer.image_offset)
	{
		return false;
	}
	*offset_out = footer.image_offset;
	*length_out = footer.image_length;
	return true;
}

// Returns the path of the running `mito` executable.
fn String self_executable_path(String argv0)
{
	$if env::LINUX:
		return "/proc/self/exe";
	$else
		return argv0;
	$endif
}

// Writes a standalone executable at `path`: copies the current `mito` runtime binary,
// appends the program's `.mitoimg` bytes and an `ExecFooter`, saves atomically, and marks executable.
fn void? Program.write_standalone_executable(&self, String path, String argv0 = "")
{
	@pool()
	{
		String self_path = self_executable_path(argv0);
		char[]? runtime_bytes = file::load(tmem, self_path);
		if (catch problem = runtime_bytes)
		{
			self.error = { path, 0, 0, string::format(self.allocator, "the runtime binary cannot be read (%s)", problem) };
			return SOURCE_ERROR~;
		}
		// If invoked from a standalone executable itself, strip its embedded payload first.
		ulong base_len = runtime_bytes.len;
		ulong existing_off = 0;
		ulong existing_len = 0;
		if (find_embedded_image(self_path, &existing_off, &existing_len))
		{
			base_len = existing_off;
		}
		String temp_img = string::tformat("%s.mitoimg-tmp.%d", path, (int)posix::getpid());
		defer (void)file::delete(temp_img);
		self.write_program_image(temp_img)!;
		char[]? img_bytes = file::load(tmem, temp_img);
		if (catch problem = img_bytes)
		{
			self.error = { path, 0, 0, string::format(self.allocator, "the temporary image cannot be read (%s)", problem) };
			return SOURCE_ERROR~;
		}
		ExecFooter footer = {
			.image_offset = base_len,
			.image_length = img_bytes.len,
		};
		footer.magic[:EXEC_FOOTER_MAGIC.len] = EXEC_FOOTER_MAGIC[..];
		usz total_len = (usz)base_len + img_bytes.len + ExecFooter::size;
		char[] out_bytes = mem::new_array(char, (sz)total_len);
		defer mem::free(out_bytes.ptr);
		out_bytes[:(usz)base_len] = runtime_bytes[:(usz)base_len];
		out_bytes[(usz)base_len:img_bytes.len] = img_bytes[..];
		out_bytes[(usz)base_len + img_bytes.len:ExecFooter::size] = ((char*)&footer)[:ExecFooter::size];
		if (catch problem = save_atomically(path, out_bytes))
		{
			self.error = { path, 0, 0, string::format(self.allocator, "the executable cannot be written (%s)", problem) };
			return SOURCE_ERROR~;
		}
		(void)chmod(path.zstr_tcopy(), 0o755);
	};
}

const String BUILD_USAGE = `usage: mito build <program.mito> -o <output> [--executable] [--no-prelude]

Translates the program, with the files it imports and the prelude, and writes
its image (.mitoimg), or with --executable a self-contained native executable
that embeds the program image and runs directly without an external C compiler.`;

// The command line `mito build program.mito -o output [--executable] [--no-prelude]`.
fn int build_command(String[] args, String argv0 = "")
{
	String source;
	String output;
	bool with_prelude = true;
	bool executable = false;
	// Every turn takes at least one argument, so the loop ends.
	for (usz at = 0; at < args.len; at++)
	{
		if (args[at] == "--no-prelude")
		{
			with_prelude = false;
		}
		else if (args[at] == "--executable")
		{
			executable = true;
		}
		else if (args[at] == "-o" && at + 1 < args.len && !args[at + 1].starts_with("-"))
		{
			output = args[++at];
		}
		else if (source.len == 0 && args[at].ends_with(".mito"))
		{
			source = args[at];
		}
		else
		{
			source = "";
			break;
		}
	}
	if (source.len == 0 || output.len == 0)
	{
		io::eprintn(BUILD_USAGE);
		return 2;
	}
	@pool()
	{
		Program program;
		defer program.free();
		bool failed = !@ok(program.translate_file(tmem, source, with_prelude));
		if (!failed)
		{
			failed = executable
				? !@ok(program.write_standalone_executable(output, argv0))
				: !@ok(program.write_program_image(output));
		}
		if (failed)
		{
			io::eprintn(program.error.describe(tmem));
			return 2;
		}
	};
	return 0;
}
