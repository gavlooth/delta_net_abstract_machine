module mito;
import std::io::file;
import std::io::path;

// The programs of test/programs/, larger than the other tests and examples of
// the language: each must print what is in its .expected file on one thread
// and on several agents, from source and from its image.
const String[*] TEST_PROGRAMS = { "queens", "evaluator", "merge_sort", "sieve", "showcase" };

// Room for the larger programs: on several agents the cells one agent frees
// are not yet taken by another, so the array of cells grows past what one
// thread needs.
const uint PROGRAM_MAX_CELLS = 1 << 23;

// Where the tests write images.
const String TEST_IMAGES = "build/test-images";

// Console output followed by the result, as the CLI prints them.
fn String net_output(Program* program, Net* net, Workers* workers, String label) @private
{
	OutsideRun run = run_net_outside(program, net, workers, "", LANGUAGE_TEST_MAX_INTERACTIONS, PROGRAM_MAX_CELLS);
	assert(run.outcome == NORMAL_FORM || run.outcome == ENDED_AT_A_CALL, "%s stopped on %d agents: %s", label,
		workers ? workers.agents.len : 1, run.describe());
	return string::tformat("%s%s", run.output, run.value);
}

// Runs main() of the translated `program`.
fn String program_output(Program* program, Workers* workers, String label) @private
{
	Net net;
	net.init(2 * PROGRAM_MAX_CELLS);
	defer net.free();
	net.definitions = &program.definitions;
	encode(&net, program.call_without_arguments(tmem, "main"));
	return net_output(program, &net, workers, label);
}

// Runs the image at `path`, loaded with the program's names in it.
fn String image_output(String path, Workers* workers) @private
{
	Program program;
	program.init(tmem);
	defer program.free();
	Net net;
	if (catch problem = load_program_image(&program, &net, path)) unreachable("%s: %s", path, image_problem(problem));
	defer net.free();
	return net_output(&program, &net, workers, path);
}

fn void the_test_programs_print_their_expected_output_from_source_and_from_images() @test
{
	Workers workers;
	workers.init(language_test_agents());
	defer workers.free();
	defer (void)file::delete("build/showcase-receipt.txt");
	(void)path::mkdir(TEST_IMAGES, true);
	foreach (name : TEST_PROGRAMS)
	{
		@pool()
		{
			String path = string::tformat("test/programs/%s.mito", name);
			char[]? read = file::load(tmem, string::tformat("test/programs/%s.expected", name));
			if (catch read) unreachable("the expected value of %s cannot be read", path);
			String expected = ((String)read).trim();
			Program program;
			defer program.free();
			if (catch program.translate_file(tmem, path)) unreachable("%s did not translate: %s", path, program.error.describe(tmem));
			String alone = program_output(&program, null, path);
			assert(alone == expected, "%s gave %s, expected %s", path, alone, expected);
			String together = program_output(&program, &workers, path);
			assert(together == expected, "%s gave %s on %d agents, expected %s", path, together, workers.agents.len, expected);
			String image = string::tformat("%s/%s.mitoimg", TEST_IMAGES, name);
			if (catch program.write_program_image(image)) unreachable("%s", program.error.describe(tmem));
			alone = image_output(image, null);
			assert(alone == expected, "%s gave %s, expected %s", image, alone, expected);
			together = image_output(image, &workers);
			assert(together == expected, "%s gave %s on %d agents, expected %s", image, together, workers.agents.len, expected);
		};
	}
}

// The reason loading the image at `path` gives, or "loaded".
fn String image_load_problem(String path) @private
{
	Program program;
	program.init(tmem);
	defer program.free();
	Net net;
	if (catch problem = load_program_image(&program, &net, path)) return image_problem(problem);
	net.free();
	return "loaded";
}

// A damaged image, a cut one, damaged names and an image without names are refused with their reasons.
fn void damaged_images_are_refused_with_the_reason() @test
{
	(void)path::mkdir(TEST_IMAGES, true);
	@pool()
	{
		String image = TEST_IMAGES +++ "/damaged.mitoimg";
		Program program;
		defer program.free();
		if (catch program.translate(tmem, "effect E: e(x) end\nmain(): E.e(\"a\") end")) unreachable("%s", program.error.describe(tmem));
		String old_names = string::tformat("%s.names", image);
		(void)file::delete(old_names);
		if (catch program.write_program_image(image)) unreachable("%s", program.error.describe(tmem));
		assert(image_load_problem(image) == "loaded");
		assert(!@ok(file::load(tmem, old_names)), "the names are in the image, not beside it");
		char[] bytes = file::load(tmem, image)!!;
		// An unhandled operation is reported from the names, as from source.
		@pool()
		{
			Program loaded;
			loaded.init(tmem);
			defer loaded.free();
			Net net;
			load_program_image(&loaded, &net, image)!!;
			defer net.free();
			Reduction reduction = normalize(&net, LANGUAGE_TEST_MAX_INTERACTIONS, PROGRAM_MAX_CELLS);
			assert(value_text(&loaded, readback_result(tmem, &net, &reduction))
				== `line 2, column 9: E.e("a") was performed, and no handler takes it`);
		};
		// One changed byte in the middle, then one in the names, which come last.
		char[] changed = mem::temp_array(char, bytes.len);
		foreach (at : (usz[]){ bytes.len / 2, bytes.len - 2 })
		{
			changed[..] = bytes[..];
			changed[at] ^= 0x40;
			file::save(image, changed)!!;
			assert(image_load_problem(image) == image_fault_message(IMAGE_WRONG_CHECKSUM), "got %s", image_load_problem(image));
		}
		// Cut short.
		file::save(image, bytes[:bytes.len - 8])!!;
		assert(image_load_problem(image) == image_fault_message(IMAGE_TRUNCATED), "got %s", image_load_problem(image));
		// Written by the machine without the program's names, then with names that are damaged.
		Net net;
		net.init();
		defer net.free();
		net.definitions = &program.definitions;
		encode(&net, program.call_without_arguments(tmem, "main"));
		write_image(image, &program.definitions, &net)!!;
		assert(image_load_problem(image) == image_problem(IMAGE_HAS_NO_NAMES), "got %s", image_load_problem(image));
		write_image(image, &program.definitions, &net, "mito program names 3\nconstructor 2\n")!!;
		assert(image_load_problem(image) == image_problem(NAMES_DAMAGED), "got %s", image_load_problem(image));
		file::save(image, bytes)!!;
		assert(image_load_problem(image) == "loaded");
	};
}

struct ExampleCase @private
{
	String path;
	String expected;
}

// The standalone examples in examples/ also translate and reduce to their expected values.
fn void examples_give_their_expected_values() @test
{
	Workers workers;
	workers.init(language_test_agents());
	defer workers.free();
	ExampleCase[*] cases = {
		{ "examples/fact.mito", "2432902008176640000" },
		{ "examples/shapes.mito", `(Array(I64, 31 124), Array(Text, "a large circle" "something round" "a shape" "not a shape"))` },
		{ "examples/patterns.mito", `Array(Text, "child" "teen" "adult")` },
		{ "examples/ffi_math.mito", "(9.0, 4, 100)" },
	};
	foreach (c : cases)
	{
		@pool()
		{
			Program program;
			defer program.free();
			if (catch program.translate_file(tmem, c.path)) unreachable("%s did not translate: %s", c.path, program.error.describe(tmem));
			String alone = program_output(&program, null, c.path);
			assert(alone == c.expected, "%s gave %s, expected %s", c.path, alone, c.expected);
			String together = program_output(&program, &workers, c.path);
			assert(together == c.expected, "%s gave %s on %d agents, expected %s", c.path, together, workers.agents.len, c.expected);
		};
	}
}
