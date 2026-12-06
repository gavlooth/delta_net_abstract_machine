module mito;
import std::io;

// `mito check program.mito [--no-prelude]`: translates the program and the
// files it imports without running it, and prints every error found, not
// only the first: the parser goes on at the next declaration after an error,
// and the translation of a program that parses goes on at the next method
// (Program.check_file).

const String CHECK_USAGE = `usage: mito check <program.mito> [--no-prelude]

Translates the program without running it and prints every error found, one
a line; the status is 1 when there is one.`;

// The command line `mito check program.mito [--no-prelude]`.
fn int check_command(String[] args)
{
	String path;
	bool with_prelude = true;
	foreach (arg : args)
	{
		if (arg == "--no-prelude" && with_prelude)
		{
			with_prelude = false;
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
		io::eprintn(CHECK_USAGE);
		return 2;
	}
	@pool()
	{
		Program program;
		defer program.free();
		if (try program.check_file(tmem, path, with_prelude)) return 0;
		foreach (error : program.errors) io::eprintn(error.describe(tmem));
	};
	return 1;
}
