module mito;
import std::io;
import std::io::file;
import std::time::clock;

// Where a test writes its image: in the build directory, one file per test.
fn String image_path(String test) @private => string::tformat("build/%s.mitoimg", test);

// Whether two Definitions hold the same tables, byte for byte.
fn bool same_definitions(Definitions* a, Definitions* b) @private
{
	ImageSections first = definition_sections(a);
	ImageSections second = definition_sections(b);
	for (uint section = 0; section < first.count; section++)
	{
		if ((String)first.sections[section] != (String)second.sections[section]) return false;
	}
	return true;
}

// For each random program and term: the term's net and the program's
// Definitions are written to an image before the reduction and loaded into a
// fresh Definitions and Net. The loaded net reduces with the same rules, as
// often, to the same normal form as the original, on one thread; on 2 and
// test_agents() agents it reaches the normal form substitution gives, leaving
// as many live nodes and stored arrays as one thread.
fn void random_programs_reduce_alike_from_an_image() @test
{
	String path = image_path("random_programs");
	defer (void)file::delete(path);
	Workers two;
	two.init(2);
	defer two.free();
	Workers many;
	many.init(test_agents());
	defer many.free();
	Workers*[2] both = { &two, &many };
	uint compared = 0;
	uint seeds = seeds_per_family(2000);
	for (uint seed = first_seed(); seed < first_seed() + seeds; seed++)
	{
		if (reduce_alike_from_an_image(seed, path, both[..])) compared++;
	}
	assert(compared > seeds / 2, "Only %d programs reached a normal form", compared);
}

// Returns whether the term of `seed` reached the normal form substitution gives.
fn bool reduce_alike_from_an_image(uint seed, String path, Workers*[] workers_list) @private
{
	@pool()
	{
		Definitions definitions;
		definitions.init();
		defer definitions.free();
		DrawnTerm drawn = draw_term(seed, CALLS, &definitions);
		Net original;
		original.init(TEST_RESERVED_CELLS);
		defer original.free();
		original.definitions = &definitions;
		encode(&original, drawn.term);
		write_image(path, &definitions, &original)!!;
		Reduction expected = normalize(&original, 20_000, TEST_MAX_CELLS);
		String source = drawn.term.to_string(tmem);

		Definitions loaded_definitions;
		Net loaded;
		load_image(path, &loaded_definitions, &loaded, TEST_RESERVED_CELLS)!!;
		defer loaded_definitions.free();
		defer loaded.free();
		assert(same_definitions(&definitions, &loaded_definitions), "seed %d: the loaded tables differ", seed);
		assert(loaded.definitions == &loaded_definitions && loaded.every_wire_is_mutual());
		Reduction reduction = normalize(&loaded, 20_000, TEST_MAX_CELLS);
		assert(reduction.outcome == expected.outcome, "seed %d: %s: outcomes differ", seed, source);
		foreach (rule : Rule::values)
		{
			assert(reduction.applied[rule.ordinal] == expected.applied[rule.ordinal],
				"seed %d: %s: %s ran %d times from the image, %d without", seed, source, rule,
				reduction.applied[rule.ordinal], expected.applied[rule.ordinal]);
		}
		assert(loaded.stored_array_references_match(), "seed %d: wrong stored array counts", seed);
		if (expected.outcome != NORMAL_FORM) return false;
		Term* normal_form = readback(tmem, &loaded);
		assert(normal_form.equals(readback(tmem, &original)), "seed %d: %s: normal forms differ", seed, source);
		if (!drawn.normal_form) return false;
		assert(normal_form.equals(drawn.normal_form), "seed %d: %s: substitution disagrees", seed, source);

		foreach (workers : workers_list)
		{
			Definitions shared_definitions;
			Net shared;
			load_image(path, &shared_definitions, &shared, TEST_RESERVED_CELLS)!!;
			defer shared_definitions.free();
			defer shared.free();
			workers.max_seconds = TEST_MAX_SECONDS;
			Reduction together = normalize_together(&shared, workers, 4 * expected.total() + 10_000, TEST_MAX_CELLS, null);
			uint agents = (uint)workers.agents.len;
			assert(together.outcome == NORMAL_FORM, "seed %d, %d agents: %s stopped: %s", seed, agents, source, together.outcome);
			assert(shared.every_wire_is_mutual() && shared.stored_array_references_match());
			assert(readback(tmem, &shared).equals(normal_form), "seed %d, %d agents: %s: normal forms differ", seed, agents, source);
			assert(shared.live_node_count() == original.live_node_count() && shared.arrays.arrays_in_use == original.arrays.arrays_in_use,
				"seed %d, %d agents: %s left other nodes than one thread", seed, agents, source);
		}
		return true;
	};
}

// An image without a net holds the definitions only; a term encoded into a new
// net reduces with them as with the originals.
fn void an_image_of_definitions_alone_loads_without_a_net() @test
{
	String path = image_path("definitions_alone");
	defer (void)file::delete(path);
	Definitions definitions;
	definitions.init();
	defer definitions.free();
	add_known_functions(&definitions);
	write_image(path, &definitions)!!;
	Definitions loaded;
	load_image(path, &loaded)!!;
	defer loaded.free();
	assert(same_definitions(&definitions, &loaded));
	expect_normal_form(`(+ <0 {10:0 2}> (+ <6 1> <4 3>))`, "32", &loaded);
	Definitions refused;
	Net net;
	assert(@catch(load_image(path, &refused, &net)) == IMAGE_HAS_NO_NET);
	assert(refused.types.len() == 0 && net.cells == null, "A refused image leaves nothing behind");
}

// The extra bytes a writer gives come back as they were, with or without a
// net, whether the net is loaded or not; an image without them gives none,
// and a changed extra byte is refused.
fn void an_image_keeps_the_extra_bytes_it_was_given() @test
{
	String path = image_path("extra");
	defer (void)file::delete(path);
	Definitions definitions;
	definitions.init();
	defer definitions.free();
	add_known_functions(&definitions);
	Net net;
	net.init(TEST_RESERVED_CELLS);
	defer net.free();
	net.definitions = &definitions;
	@pool() { encode(&net, parse_term(tmem, "(+ <6 1> <4 3>)")); };
	char[] given = "names\n\"with\" bytes \x00 and more";
	foreach (with_net : (bool[]){ false, true })
	{
		write_image(path, &definitions, with_net ? &net : null, given)!!;
		foreach (load_net : (bool[]){ false, true })
		{
			if (load_net && !with_net) continue;
			Definitions loaded;
			Net loaded_net;
			char[] extra;
			load_image(path, &loaded, load_net ? &loaded_net : null, TEST_RESERVED_CELLS, &extra)!!;
			defer mem::free(extra.ptr);
			defer loaded.free();
			defer if (load_net) loaded_net.free();
			assert((String)extra == (String)given, "net written %s, loaded %s: extra bytes differ", with_net, load_net);
			assert(same_definitions(&definitions, &loaded));
		}
	}
	char[] image = file::load(mem, path)!!;
	defer mem::free(image.ptr);
	image[image.len - 3] ^= 1;
	file::save(path, image)!!;
	Definitions refused;
	char[] extra;
	assert(@catch(load_image(path, &refused, null, DEFAULT_RESERVED_CELLS, &extra)) == IMAGE_WRONG_CHECKSUM);
	assert(extra.len == 0 && refused.types.len() == 0, "A refused image leaves nothing behind");
	write_image(path, &definitions)!!;
	Definitions loaded;
	load_image(path, &loaded, null, DEFAULT_RESERVED_CELLS, &extra)!!;
	defer loaded.free();
	assert(extra.len == 0, "an image without extra bytes gives none");
}

fn void expect_refused(String path, char[] bytes, fault problem) @private
{
	file::save(path, bytes)!!;
	Definitions definitions;
	Net net;
	fault found = @catch(load_image(path, &definitions, &net));
	assert(found == problem, "expected %s, got %s: %s", problem, found, image_fault_message(found));
	assert(definitions.types.len() == 0 && net.cells == null, "A refused image leaves nothing behind");
}

// A truncated file, a file with bytes after the image, another format, and
// any single changed bit are refused, each with its own fault.
fn void a_damaged_image_is_refused() @test
{
	String path = image_path("damaged");
	defer (void)file::delete(path);
	Definitions definitions;
	definitions.init();
	defer definitions.free();
	add_known_functions(&definitions);
	@pool()
	{
		Net net;
		net.init();
		defer net.free();
		net.definitions = &definitions;
		encode(&net, parse_term(tmem, `(λx.(+ x (# ($ "aé" free)))) <6 (@ #[1 2 3] 2)>`));
		write_image(path, &definitions, &net)!!;
		char[] image = file::load_temp(path)!!;
		ImageHeader* header = (ImageHeader*)image.ptr;
		assert(header.file_size == image.len && header.net_name_count == 1);

		expect_refused(path, image[:image.len - 1], IMAGE_TRUNCATED);
		expect_refused(path, image[:ImageHeader::size - 1], IMAGE_TRUNCATED);
		expect_refused(path, image[:3], IMAGE_NOT_AN_IMAGE);
		expect_refused(path, (char[]){}, IMAGE_TRUNCATED);
		char[] longer = mem::temp_array(char, image.len + 1);
		longer[:image.len] = image[..];
		expect_refused(path, longer, IMAGE_TOO_LONG);
		char[] changed = mem::temp_array(char, image.len);
		changed[..] = image[..];
		((ImageHeader*)changed.ptr).version++;
		expect_refused(path, changed, IMAGE_OTHER_FORMAT);
		changed[..] = image[..];
		((ImageHeader*)changed.ptr).record_sizes[0]++;
		expect_refused(path, changed, IMAGE_OTHER_FORMAT);
		changed[..] = image[..];
		changed[0] = 'X';
		expect_refused(path, changed, IMAGE_NOT_AN_IMAGE);
		// Every byte, with one bit changed: the checksums change with every
		// single changed word, since each step of them is one-to-one.
		for (usz at = 0; at < image.len; at++)
		{
			changed[..] = image[..];
			changed[at] ^= (char)(1 << (at % 8));
			file::save(path, changed)!!;
			Definitions loaded_definitions;
			Net loaded;
			assert(!@ok(load_image(path, &loaded_definitions, &loaded)), "a changed bit in byte %d of %d was not seen", at, image.len);
		}
		file::save(path, image)!!;
		Definitions loaded_definitions;
		Net loaded;
		load_image(path, &loaded_definitions, &loaded)!!;
		loaded_definitions.free();
		loaded.free();
	};
}

const uint LARGE_IMAGE_METHODS = 20_000;
const uint LARGE_IMAGE_TERMS = 20_000;

// Builds a large program as translating it again would, from terms already
// parsed (parsing the test notation is far slower and is not timed), and
// compares that with writing it as an image and loading it back. The program
// has 20 000 generic functions with one method each, a random closed body of
// size 40, and a net of 20 000 random terms of size 30 in one constructor.
fn void an_image_loads_faster_than_translating_again() @test
{
	String path = image_path("large");
	defer (void)file::delete(path);
	@pool()
	{
		Term*[] bodies = mem::temp_array(Term*, LARGE_IMAGE_METHODS);
		RandomTerms random = { .allocator = tmem, .state = 99, .contents = NUMBERS_AND_CONSTRUCTORS };
		foreach (&body : bodies) *body = random.method_body(1, 0, 40);
		Term*[] terms = mem::temp_array(Term*, LARGE_IMAGE_TERMS);
		foreach (&term : terms) *term = random.term(30, 0);
		Term* net_term = constructor_term(tmem, PAIR_TYPE, 0, terms);

		Clock started = clock::now();
		Definitions definitions;
		definitions.init();
		defer definitions.free();
		add_test_types(&definitions);
		foreach (body : bodies) definitions.add_method(definitions.add_function("f", 1), { ANY_TYPE }, body);
		Net net;
		net.init();
		defer net.free();
		net.definitions = &definitions;
		encode(&net, net_term);
		double translated = started.to_now().to_sec();

		started = clock::now();
		write_image(path, &definitions, &net)!!;
		double written = started.to_now().to_sec();
		double loaded_in = 1e9;
		for (int trial = 0; trial < 3; trial++)
		{
			started = clock::now();
			Definitions loaded_definitions;
			Net loaded;
			load_image(path, &loaded_definitions, &loaded)!!;
			double elapsed = started.to_now().to_sec();
			if (elapsed < loaded_in) loaded_in = elapsed;
			assert(same_definitions(&definitions, &loaded_definitions) && loaded.used == net.used);
			loaded_definitions.free();
			loaded.free();
		}
		ulong bytes = (ulong)file::get_size(path)!!;
		double ratio = loaded_in > 0.0 ? translated / loaded_in : 0.0;
		io::printfn("image of %d methods and a net of %d cells, %d bytes: translated in %.4f s, written in %.4f s, loaded in %.4f s (%.0fx faster than translating)",
			LARGE_IMAGE_METHODS, net.used, bytes, translated, written, loaded_in, ratio);
		assert(loaded_in < translated, "Loading took longer than translating again");
	};
}

// Regressions for IMG-01, IMG-02, IMG-03, CORE-06, CORE-10: crafted/malformed images
// and names sections must fail cleanly without overflow, null deref, or OOB reads,
// and readback/repeated normalize must remain safe.
fn void malformed_images_and_names_are_refused_safely() @test
{
	String path = image_path("crafted");
	defer (void)file::delete(path);
	@pool()
	{
		Definitions defs;
		defs.init();
		defer defs.free();
		Net net;
		net.init();
		defer net.free();
		encode(&net, parse_term(tmem, "42"));
		write_image(path, &defs, &net)!!;
		char[] base = file::load(tmem, path)!!;

		// IMG-01: 64-bit wraparound on header.extra_bytes.
		{
			char[] crafted = mem::temp_array(char, base.len);
			crafted[..] = base[..];
			ImageHeader* hdr = (ImageHeader*)crafted.ptr;
			hdr.text_bytes = 1_000_000_000;
			ulong net_end = hdr.net_end();
			hdr.extra_bytes = (ulong)base.len - net_end; // wraps so net_end + extra_bytes == base.len
			hdr.file_size = base.len;
			file::save(path, crafted)!!;
			Definitions d;
			Net n;
			fault problem = @catch(load_image(path, &d, &n));
			assert(problem == IMAGE_WRONG_CHECKSUM, "IMG-01 wraparound must fail with IMAGE_WRONG_CHECKSUM, got %s", problem);
		}

		// IMG-02: array_count == 0 with word_count > 0 must not dereference null.
		{
			char[] crafted = mem::temp_array(char, base.len + 8);
			crafted[:base.len] = base[..];
			ImageHeader* hdr = (ImageHeader*)crafted.ptr;
			hdr.definitions_store.array_count = 0;
			hdr.definitions_store.word_count = 1;
			hdr.file_size = crafted.len;
			file::save(path, crafted)!!;
			Definitions d;
			Net n;
			fault problem = @catch(load_image(path, &d, &n));
			assert(problem == IMAGE_WRONG_CHECKSUM, "IMG-02 0-array store must fail with IMAGE_WRONG_CHECKSUM, got %s", problem);
		}

		// IMG-03: malformed program names (space-only line, trailing escaped quote, bad indices).
		Program program;
		program.init(tmem);
		defer program.free();
		assert(@catch(program.read_names((char[])"mito program names 4\n   \n")) == (fault){}, "space-only line should not panic");
		assert(@catch(program.read_names((char[])"mito program names 4\nconstructor 0 0 0 \"\\\" 0 0\n")) == NAMES_DAMAGED,
			"dangling escaped quote must fail with NAMES_DAMAGED");
		assert(@catch(program.read_names((char[])"mito program names 4\ncomputation 99999 0\n")) == NAMES_DAMAGED,
			"out-of-range computation type must fail with NAMES_DAMAGED");
		assert(@catch(program.read_names((char[])"mito program names 4\noutside 0 0 0 0 0 0 0 0 70000 0\n")) == NAMES_DAMAGED,
			"out-of-range outside tag must fail with NAMES_DAMAGED");

		// CORE-06: calling normalize a second time after erase_unreachable still works.
		Net second;
		second.init();
		defer second.free();
		encode(&second, parse_term(tmem, "(λx.x) 7"));
		assert(normalize(&second).outcome == NORMAL_FORM);
		assert(normalize(&second).outcome == NORMAL_FORM);
		Term* read_second = readback(tmem, &second);
		assert(read_second != null && read_second.to_string(tmem) == "7");

		// CORE-10: readback on a cyclic net returns null instead of overflowing the stack.
		Net cyclic;
		cyclic.init();
		defer cyclic.free();
		uint rep = cyclic.add(REPLICATOR, 1);
		cyclic.link(ROOT_PORT, { rep, 1 });
		cyclic.link({ rep, 0 }, { rep, 1 });
		assert(readback(tmem, &cyclic) == null, "readback on a cycle must return null");
	};
}
