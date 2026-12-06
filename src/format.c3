module mito;
import std::io;
import std::io::file;

// `mito format program.mito [--write]`: the program written back from its
// syntax tree in the layout of src/printer.c3, with its comments. Before the
// result is shown or written, it is parsed again and must give the same tree
// and the same comments.

const String FORMAT_USAGE = `usage: mito format <program.mito> [--write|--check]

Prints the program in the layout of the printer, with its comments; with
--write, replaces the file with it instead; with --check, exits 1 if the file
would change without modifying it.`;

faultdef FORMAT_CHANGES_THE_PROGRAM;

// The formatted text of `source`, read from `path`. For source that does not
// parse, sets `error` and returns SOURCE_ERROR.
fn String? format_source(Allocator allocator, String path, String source, SourceError* error)
{
	SyntaxTree tree;
	tree.init(allocator);
	defer tree.free();
	uint root = parse_file(allocator, &tree, path, source, error)!;
	String formatted = tree.to_source(allocator, root);
	SyntaxTree again;
	again.init(allocator);
	defer again.free();
	SourceError ignored;
	uint? reparsed = parse_file(allocator, &again, path, formatted, &ignored);
	if (catch reparsed) return FORMAT_CHANGES_THE_PROGRAM~;
	if (tree.to_text(tmem, root) != again.to_text(tmem, reparsed)) return FORMAT_CHANGES_THE_PROGRAM~;
	if (tree.comments.len() != again.comments.len()) return FORMAT_CHANGES_THE_PROGRAM~;
	foreach (index, comment : tree.comments)
	{
		if (tree.comment_text(comment) != again.comment_text(again.comments[index])) return FORMAT_CHANGES_THE_PROGRAM~;
	}
	return formatted;
}

// The command line `mito format program.mito [--write|--check]`.
fn int format_command(String[] args)
{
	String path;
	bool write = false;
	bool check = false;
	foreach (arg : args)
	{
		if (arg == "--write" && !write && !check)
		{
			write = true;
		}
		else if (arg == "--check" && !check && !write)
		{
			check = true;
		}
		else if (path.len == 0 && arg.ends_with(".mito"))
		{
			path = arg;
		}
		else
		{
			path = "";
			break;
		}
	}
	if (path.len == 0)
	{
		io::eprintn(FORMAT_USAGE);
		return 2;
	}
	@pool()
	{
		char[]? read = file::load(tmem, path);
		if (catch problem = read)
		{
			io::eprintfn("%s: the file cannot be read (%s)", path, failure_reason(problem));
			return 2;
		}
		SourceError error;
		String? formatted = format_source(tmem, path, (String)read, &error);
		if (catch problem = formatted)
		{
			if (problem == SOURCE_ERROR)
			{
				io::eprintn(error.describe(tmem));
			}
			else
			{
				io::eprintfn("%s: the formatted program would not parse to the same tree, so it is not given", path);
			}
			return 2;
		}
		if (check) return formatted == (String)read ? 0 : 1;
		if (!write)
		{
			io::print(formatted);
			return 0;
		}
		if (formatted == (String)read) return 0;
		if (catch problem = save_atomically(path, (char[])formatted))
		{
			io::eprintfn("%s: the file cannot be written (%s)", path, failure_reason(problem));
			return 2;
		}
	};
	return 0;
}
