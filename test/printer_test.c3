module mito;
import std::io::file;
import std::io::path;

// Printing a syntax tree as source and parsing that again gives the same
// tree; printing that again gives the same source (`mito format` is
// idempotent), with the same comments.

// Parses `source`, prints it, parses the print and compares both trees and
// their comments; the print printed again must be the print. Returns the print.
fn String expect_round_trip(String label, String source) @private
{
	SyntaxTree tree;
	tree.init(tmem);
	defer tree.free();
	SourceError error;
	uint? root = parse_file(tmem, &tree, label, source, &error);
	if (catch root) unreachable("%s did not parse: %s", label, error.describe(tmem));
	String printed = tree.to_source(tmem, root);
	SyntaxTree again;
	again.init(tmem);
	defer again.free();
	uint? reparsed = parse_file(tmem, &again, label, printed, &error);
	if (catch reparsed) unreachable("the print of %s did not parse: %s\n%s", label, error.describe(tmem), printed);
	String first = tree.to_text(tmem, root);
	String second = again.to_text(tmem, reparsed);
	assert(first == second, "%s printed as\n%s\nwhich parses to\n  %s\nnot\n  %s", label, printed, second, first);
	assert(tree.comments.len() == again.comments.len(), "%s printed as\n%s\nwith %d comments, not %d", label, printed,
		again.comments.len(), tree.comments.len());
	foreach (index, comment : tree.comments)
	{
		assert(tree.comment_text(comment) == again.comment_text(again.comments[index]), "%s printed as\n%s\nchanged a comment",
			label, printed);
	}
	String reprinted = again.to_source(tmem, reparsed);
	assert(reprinted == printed, "%s printed as\n%s\nwhich prints as\n%s", label, printed, reprinted);
	return printed;
}

const String[*] PRINTED_FILES = {
	"examples/fact.mito", "examples/shapes.mito", "examples/patterns.mito", "examples/lines.mito",
	"examples/ffi_math.mito", "examples/sqlite_demo.mito", "test/programs/showcase.mito",
	"test/programs/queens.mito", "test/programs/evaluator.mito", "test/programs/merge_sort.mito",
	"test/programs/sieve.mito", "test/modules/geometry.mito", "test/modules/uses_geometry.mito",
};

const String[*] PRINTED_SNIPPETS = {
	"module shapes\nimport \"a.mito\" as a\nimport \"b.mito\" as b\nexport abstract Shape\nabstract Round is Shape",
	"type Unit\ntype Point: x of I64 y end\nexport type Circle is a.Round: radius of F64 end",
	"enum Option: Some(value) None end\nenum Color is Thing: Red Green Blue end\nenum P: Q(a of I64, b) end",
	"effect Reader: read() pick(a, _) end\nexport effect E: e(x) end",
	"f(0): 1 end\nf(n of I64) of I64 when n > 0: n * f(n - 1) end\nexport g(_ of Text, x): x end",
	"a.area(x of Square): a.Unit end\n(a of Vector) + (b of Vector): a end\n-(Vector(x, y)): Vector(-x, -y) end\n(a) mod (_) when a < 0: 1 end",
	"f(x): -x - -3 + -2.5 * -(f(x)) end",
	"f(): (not 1 < 2, 1 <= 2 or 3 >= 4 and 5 > 6, 1 = 2, x matches Some(y) or None, 1 to 9, 2 * 3 to 10 - 1) end",
	"f(): Array(I64, 1 -2 3) end\ng(): Array((1 + 2) g(x) (3, 4) \"t\" True -1.5 (do(x): x end) Point(1, 2)) end",
	"f(): (Point(x := 1, y := 2), Point(1, y := 2), text(\"a\\tb\", 1), length(\"\"), at(v, 0)) end",
	"f(x):\n  y := x + 1\n  (a, (b, _)) := (y, (2, 3))\n  z := do(p, _): p end\n  z(a)(b)\nend",
	"f(x):\n  match x:\n    0: 1\n    < 13: 2\n    in 1 to 9 as d when d > 2: d\n    in r: 3\n    Some(None) or Red: 0\n    = limit + 1: 1\n    -3 or 2.5 or \"s\" or True: 4\n    Some(v) when v > 0: v\n    _ of I64: 5\n    n of Text: 6\n    _: 7\n  end\nend",
	"f(a, b):\n  match (a, b):\n    (0, _) or (_, 0): 1\n    _: 2\n  end\nend\ng(x): match: x < 0: 1\n _: 2 end end\nh(x): match (x + 1) * 2: _: 0 end end",
	"f(xs): chain xs:\n  filter(active)\n  map(email)\n  sort\nend end",
	"f(xs, slot): chain xs:\n  .stock # unwrap the inventory\n  find(1)\n  Cells.write(slot, _ + 1)\n  Console.print\nend end",
	"f(): chain 5: gather(do(): _ end) end end\ng(): chain 5: spread(do(): _ end, do(): 9 end) end end",
	"f(x): chain x: make_adder(2)(3), other_adder(_)(3), E.next()(4) end end",
	"f(x): chain x: make_adder(2)(), E.next()() end end",
	"f(x): (True : (not x matches (0 or 1) as n) or False) end",
	"f(x): (True : x matches Some(_) or False) end",
	"f(): handle Reader.read() + 1 with s := 0:\n Reader.read(): resumeWithState(1, s + 1)\n Reader.pick(a, _): resume(a)\n return(v): v\n end end",
	"f(): handle geo.E.e(1):\n geo.E.e(Some(x) or None): x\n end end",
	"f(): gather:\n  a := spread(1, spread(2, 3), x + 1)\n  a * 2\nend end\ng(): spread(7) end\nh(): (gather: spread(do(): 1 end, f) end) + 1 end",
	"f(): (match 1: _: 2 end + 1, handle 1: return(v): v end) end",
	"f(): (E.e(1), geo.Point(1, 2), geo.area(x), geo.E.e(), (f)(1), g(1)(2)) end",
	"type Pair of (A, B): first of A second of B end\nenum Result of (T, E): Ok(value of T) Error(reason of E) end\nf(p of Pair of (I64, Option of Text), q of Box of Pair of (A, B)) of Pair of (Text, Array of I64): p end",
};

fn void printed_source_parses_to_the_same_tree() @test
{
	foreach (path : PRINTED_FILES)
	{
		@pool()
		{
			char[]? read = file::load(tmem, path);
			if (catch read) unreachable("%s cannot be read", path);
			String printed = expect_round_trip(path, (String)read);
			assert(printed == (String)read, "%s is not as `mito format` writes it:\n%s", path, printed);
		};
	}
	@pool()
	{
		String printed = expect_round_trip("the prelude", PRELUDE);
		assert(printed == PRELUDE, "the prelude is not as `mito format` writes it:\n%s", printed);
	};
	foreach (index, snippet : PRINTED_SNIPPETS)
	{
		@pool()
		{
			expect_round_trip(string::tformat("snippet %d", index), snippet);
		};
	}
	// A print reads as a reader would write it.
	@pool()
	{
		String printed = expect_round_trip("fact", "fact(0): 1 end\nfact(n): n * fact(n - 1) end");
		assert(printed == "fact(0): 1 end\nfact(n): n * fact(n - 1) end\n", "printed as\n%s", printed);
	};
	foreach (example : FORMATTED)
	{
		@pool()
		{
			String printed = expect_round_trip(example.source, example.source);
			assert(printed == example.formatted, "%s\nprinted as\n%s\nexpected\n%s", example.source, printed, example.formatted);
		};
	}
}

struct FormattedExample @private
{
	String source;
	String formatted;
}

// Sources and how `mito format` writes them: parentheses only where they are
// needed, short bodies on the line of their head, long lists broken, and
// comments where they were, or at the end of the line their code goes to.
const FormattedExample[*] FORMATTED @private = {
	{ "f(a, b): ((a + b) * (a - (b - 1))) - (-a) end",
		"f(a, b): (a + b) * (a - (b - 1)) - -a end\n" },
	// A pattern after `matches` would take the `or` after it.
	{ "f(x): (not (x < 1)) and (x matches Some(_)) or -(1) < (2 to 3) end",
		"f(x): (not x < 1 and x matches Some(_)) or -(1) < 2 to 3 end\n" },
	{ "f(x): match x: (A as a) or B: 1 end end",
		"f(x):\n  match x:\n    (A as a) or B: 1\n  end\nend\n" },
	{ "# The head of the file.\n\n# About f.\nf(x):  # after the head\n  # before the result\n  x + 1  # after the result\nend\ng(): 2 end # after g\n\n# At the end.\n",
		"# The head of the file.\n\n# About f.\nf(x):  # after the head\n  # before the result\n  x + 1  # after the result\nend\ng(): 2 end  # after g\n\n# At the end.\n" },
	{ "f(x): x end   # one line\n\n\n\ng(x):\n  y := x # a binding\n  y\nend\n",
		"f(x): x end  # one line\n\ng(x):\n  y := x  # a binding\n  y\nend\n" },
	{ "enum E: A # first\n  B end\nf(): (1, # one\n  2) end",
		"enum E:\n  A  # first\n  B\nend\nf():\n  (1,  # one\n    2)\nend\n" },
	{ "main(): (some_function_with_a_long_name(1, 2, 3), another_function_with_a_long_name(4, 5, 6), a_third_one(7, 8, 9, 10, 11), last) end",
		"main():\n  (some_function_with_a_long_name(1, 2, 3),\n    another_function_with_a_long_name(4, 5, 6),\n    a_third_one(7, 8, 9, 10, 11),\n    last)\nend\n" },
	{ "count(xs): fold(xs, 0, do(n, x): match x: 0: n _: n + 1 end end) end",
		"count(xs):\n  fold(xs, 0, do(n, x):\n    match x:\n      0: n\n      _: n + 1\n    end\n  end)\nend\n" },
	{ "f(): Array(I64, 1 -2 3) end",
		"f(): Array(I64, 1 -2 3) end\n" },
	{ "f(x of Pair of ( I64 , Box of (Text) )): x end",
		"f(x of Pair of (I64, Box of Text)): x end\n" },
	{ "f(): Console.print(1)\n_ := Console.print(2)\n3 end",
		"f():\n  Console.print(1)\n  _ := Console.print(2)\n  3\nend\n" },
	{ "f(x): chain x:\n.stock\nfind(1)\nSome\nend end",
		"f(x): chain x: .stock, find(1), Some end end\n" },
	{ "f(a, b): (a = 1 or b = 2:(True or False) or b = 3:True or False) end",
		"f(a, b): (a = 1 or b = 2 : (True or False) or b = 3 : True or False) end\n" },
};

// `mito format file --write` replaces the file with its formatted text, which
// formatting again leaves as it is; a file that does not parse is refused.
fn void mito_format_writes_the_file_formatted() @test
{
	(void)path::mkdir(TEST_IMAGES, true);
	@pool()
	{
		String path = string::tformat("%s/formatted.mito", TEST_IMAGES);
		String source = "# Squares.\nsquare(x):\n  (x * x)   # the square\nend\nmain(): square(  3 ) end\n";
		String formatted = "# Squares.\nsquare(x): x * x end  # the square\nmain(): square(3) end\n";
		if (catch file::save(path, source)) unreachable("%s cannot be written", path);
		assert(format_command({ path, "--write" }) == 0, "formatting %s failed", path);
		char[]? read = file::load(tmem, path);
		if (catch read) unreachable("%s cannot be read", path);
		assert((String)read == formatted, "%s was written as\n%s", path, (String)read);
		assert(format_command({ path, "--write" }) == 0, "formatting %s again failed", path);
		char[]? again = file::load(tmem, path);
		if (catch again) unreachable("%s cannot be read", path);
		assert((String)again == formatted, "%s was written again as\n%s", path, (String)again);
		SourceError error;
		String? refused = format_source(tmem, "broken.mito", "main(: 1 end", &error);
		assert(!@ok(refused) && error.line == 1, "a program that does not parse is refused where it fails");
	};
}
