module mito;
import std::io::file;
import std::io::path;

// `mito check`: every error of a program, not only the first. The parser goes
// on at the next declaration after an error; the translation of a program
// that parses goes on at the next method.

// Writes `source` to a file named `name` under TEST_IMAGES and returns its path.
fn String checked_file(String name, String source) @private
{
	(void)path::mkdir(TEST_IMAGES, true);
	String file_path = string::tformat("%s/%s", TEST_IMAGES, name);
	if (catch file::save(file_path, source)) unreachable("%s cannot be written", file_path);
	return file_path;
}

// Checks the file at `path`, which must give the errors `expected`, each
// written as `line L, column C: words`, after the path.
fn void expect_check(String file_path, String[] expected) @private
{
	Program program;
	defer program.free();
	bool failed = !@ok(program.check_file(tmem, file_path));
	assert(failed == (expected.len > 0), "%s: the check %s", file_path, failed ? "failed" : "passed");
	if (!failed) return;
	assert(program.errors.len() == expected.len, "%s: %d errors, expected %d; the first is %s", file_path,
		program.errors.len(), expected.len, program.errors[0].describe(tmem));
	foreach (index, error : program.errors)
	{
		String described = error.describe(tmem);
		String wanted = string::tformat("%s: %s", file_path, expected[index]);
		assert(described.starts_with(wanted), "%s: error %d is\n  %s\nexpected\n  %s", file_path, index, described, wanted);
	}
	assert(program.error.line == program.errors[0].line && program.error.column == program.errors[0].column,
		"the error of the check is its first");
}

fn void a_check_gives_every_syntax_error_after_the_next_declaration() @test
{
	@pool()
	{
		String source = "f(x): x +  end\n\ng(: 1 end\n\nh(x): x end\n\nk(x):\n  y := \n  x\nend\n\nmain(): h(1) end\n";
		expect_check(checked_file("syntax_errors.mito", source), {
			"line 1, column 12: expected an expression, found `end`",
			"line 3, column 3: expected a pattern",
			"line 10, column 1: expected the result of the block after its bindings, found `end`",
		});
	};
}

fn void a_check_gives_every_translation_error_once_in_source_order() @test
{
	@pool()
	{
		// The method of Any is tried after the method of I64, so its error is
		// found in both machine methods; it is given once.
		String source = "f(x of I64): x end\nf(x): x + y end\n\ng(x): nope(x) end\n\nh(x): Unknown(x) end\n\n"
			"main(): (f(1), g(2), h(3)) end\n";
		expect_check(checked_file("translation_errors.mito", source), {
			"line 2, column 11: unknown name `y`",
			"line 4, column 7: unknown function `nope`",
			"line 6, column 7: unknown constructor `Unknown`",
		});
	};
}

// A built-in given the wrong number of arguments is an error of its method.
fn void a_check_gives_the_wrong_numbers_of_arguments_of_built_ins() @test
{
	@pool()
	{
		String source = "f(a): with(a, 1) end\n\ng(a): at(a) end\n\nh(a): with(a, 0, 1, 2) end\n\nmain(): f(1) end\n";
		expect_check(checked_file("built_in_arguments.mito", source), {
			"line 1, column 7: `with` takes 3 arguments",
			"line 3, column 7: `at` takes 2 arguments",
			"line 5, column 7: `with` takes 3 arguments",
		});
	};
}

fn void a_check_of_a_program_without_errors_passes() @test
{
	@pool()
	{
		expect_check("examples/shapes.mito", {});
		expect_check("test/programs/evaluator.mito", {});
		expect_check("test/modules/uses_geometry.mito", {});
		String pairs = "type Pair of (A, B): first of A second of B end\nkind(p of Pair of (I64, Text)): 1 end\nkind(p): 2 end\n"
			"main(): kind(Pair(1, \"a\")) end\n";
		expect_check(checked_file("pairs.mito", pairs), {});
		expect_check(checked_file("pair_errors.mito", "type Pair of (A, B): first of A second of B end\nf(p of Pair of I64): p end\n"),
			{ "line 2, column 5: `Pair` takes 2 parameters, not 1" });
	};
}

fn void a_check_gives_the_errors_of_an_imported_file() @test
{
	@pool()
	{
		String imported = checked_file("checked_module.mito", "module checked\nexport f(: 1 end\nexport g(x): x end\nh(x of): x end\n");
		String main = checked_file("checks_a_module.mito", "import \"checked_module.mito\" as m\nmain(): m.g(1) end\n");
		Program program;
		defer program.free();
		assert(!@ok(program.check_file(tmem, main)), "the check of %s fails", main);
		assert(program.errors.len() == 2, "%s: %d errors, expected 2", main, program.errors.len());
		assert(program.errors[0].path.ends_with("checked_module.mito") && program.errors[0].line == 2, "the first error is in line 2 of %s",
			imported);
		assert(program.errors[1].line == 4, "the second error is in line 4 of %s", imported);
	};
}

// `mito check` ends with status 1 when there is an error and 0 otherwise.
fn void mito_check_ends_with_status_one_on_an_error() @test
{
	@pool()
	{
		assert(check_command({ checked_file("status_errors.mito", "f(: 1 end\ng(x): nope end\n") }) == 1, "an error gives status 1");
		assert(check_command({ "examples/fact.mito" }) == 0, "no error gives status 0");
		assert(check_command({ "examples/fact.mito", "--no-prelude" }) == 0, "no error without the prelude gives status 0");
	};
}
