module mito;

// The syntax tree of each construct, and the errors, with their positions, for
// constructs the machine does not have and for malformed source.

fn void expect_tree(String source, String expected) @private
{
	@pool()
	{
		SyntaxTree tree;
		tree.init(tmem);
		defer tree.free();
		SourceError error;
		uint? root = parse_file(tmem, &tree, "", source, &error);
		if (catch root)
		{
			unreachable("%s did not parse: %s", source, error.describe(tmem));
		}
		String printed = tree.to_text(tmem, root);
		assert(printed == expected, "%s parsed to\n  %s\nexpected\n  %s", source, printed, expected);
	};
}

// The parser refuses `source` at `line` and `column` with a message that contains `words`.
fn void expect_syntax_error(String source, uint line, uint column, String words) @private
{
	@pool()
	{
		SyntaxTree tree;
		tree.init(tmem);
		defer tree.free();
		SourceError error;
		bool failed = !@ok(parse_file(tmem, &tree, "", source, &error));
		assert(failed, "%s parsed, though it should not", source);
		assert(error.line == line && error.column == column && error.message.contains(words),
			"%s: got %s, expected line %d, column %d and `%s`", source, error.describe(tmem), line, column, words);
	};
}

fn void methods_and_their_parameters_parse() @test
{
	expect_tree("fact(0): 1 end\nfact(n): n * fact(n - 1) end",
		"(program (method fact 0 (block 1)) (method fact (name n) (block (* n (call fact (- n 1))))))");
	expect_tree("main(): 42 end", "(program (method main (block 42)))");
	expect_tree("pick(_, x of I64, Some(y), -3, True): y end",
		"(program (method pick _ (name x (of I64)) (pattern Some (name y)) -3 True (block y)))");
	expect_tree("sign(n of I64) when n < 0: -1 end",
		"(program (method sign (name n (of I64)) (when (< n 0)) (block -1)))");
	expect_tree("f(_ of Shape): 0 end", "(program (method f (_ (of Shape)) (block 0)))");
}

fn void operators_follow_their_precedence() @test
{
	expect_tree("f(): 1 + 2 * 3 - 4 end", "(program (method f (block (- (+ 1 (* 2 3)) 4))))");
	expect_tree("f(): 7 mod 3 / 2 end", "(program (method f (block (/ (mod 7 3) 2))))");
	expect_tree("f(): not a < b and c or d end", "(program (method f (block (or (and (not (< a b)) c) d))))");
	expect_tree("f(): (a <= b) = (c >= d) end", "(program (method f (block (= (<= a b) (>= c d)))))");
	expect_tree("f(): a > -b end", "(program (method f (block (> a (negate b)))))");
	expect_tree("f(): -x + -3 end", "(program (method f (block (+ (negate x) -3))))");
	expect_tree("f(): -9223372036854775808 end", "(program (method f (block -9223372036854775808)))");
	// An operator at the end of a line continues the expression; at the start of one it does not.
	expect_tree("f():\n  1 +\n    2\nend", "(program (method f (block (+ 1 2))))");
	expect_tree("f(): (1\n + 2) end", "(program (method f (block (+ 1 2))))");
}

fn void calls_bindings_and_function_values_parse() @test
{
	expect_tree("f(g): g(1)(2, x) end", "(program (method f (name g) (block (call (call g 1) 2 x))))");
	expect_tree("f(): Point(1, y := 4) end", "(program (method f (block (call Point 1 (named y 4)))))");
	expect_tree("f():\n  x := 1\n  y := x + 1\n  y\nend", "(program (method f (block (:= x 1) (:= y (+ x 1)) y)))");
	expect_tree("f(): do(a, _): a end end", "(program (method f (block (do (name a) _ (block a)))))");
	expect_tree("f(): do(): 1 end end", "(program (method f (block (do (block 1)))))");
	expect_tree("f(x): chain x:\n  g\n  h(2)\nend end", "(program (method f (name x) (block (chain x (call g <input>) (call h <input> 2)))))");
	expect_tree("f(): Point(1, True) end", "(program (method f (block (call Point 1 True))))");
	expect_tree("f(): None end", "(program (method f (block None)))");
}

fn void expression_statements_and_discard_bindings_parse_in_blocks() @test
{
	expect_tree("f():\n  Console.print(1)\n  _ := Console.print(2)\n  3\nend",
		"(program (method f (block (discard (perform print Console 1)) (discard _ (perform print Console 2)) 3)))");
	expect_tree("f(x): match x:\n Some(v):\n  Console.print(v)\n  v\n n of I64: n\nend end",
		"(program (method f (name x) (block (match x (arm (pattern Some (name v)) (block (discard (perform print Console v)) v)) "
		"(arm (name n (of I64)) (block n))))))");
	expect_tree("f(): handle E.get():\n E.get():\n  Console.print(1)\n  resume(2)\n return(v): v\nend end",
		"(program (method f (block (handle (perform get E) (arm (operation get E) "
		"(block (discard (perform print Console 1)) (call resume 2))) (return (name v) (block v))))))");
	expect_syntax_error("f(): _ := 1 end", 1, 13, "the result of the block");
}

fn void chain_steps_parse_fields_constructors_operations_and_placeholders() @test
{
	expect_tree("f(x, slot): chain x: .stock, find(1), Some, Cells.write(slot, _ + 1), Console.print end end",
		"(program (method f (name x) (name slot) (block (chain x (dot stock <input>) (call find <input> 1) "
		"(call Some <input>) (perform write Cells slot (+ _ 1)) (perform print Console <input>)))))");
	expect_tree("f(x): chain x:\n  choose(chain _: second(2, _), Some end, _)\nend end",
		"(program (method f (name x) (block (chain x (call choose (chain _ (call second 2 _) (call Some <input>)) _)))))");
	expect_tree("f(x): chain x: choose(chain 1: second(2, _) end) end end",
		"(program (method f (name x) (block (chain x (call choose <input> (chain 1 (call second 2 _)))))))");
	expect_tree("f(x): chain x: make_adder(2)(3), other_adder(_)(3), E.next()(4) end end",
		"(program (method f (name x) (block (chain x (call (call make_adder 2) <input> 3) "
		"(call (call other_adder _) 3) (call (perform next E) <input> 4)))))");
}

fn void piecewise_conditions_and_the_fallback_parse_with_full_precedence() @test
{
	expect_tree("f(a, b): (a = 1 or b = 2 : (True or False) or a = 0 : False or a = b or False) end",
		"(program (method f (name a) (name b) (block (piecewise (arm (or (= a 1) (= b 2)) (block (or True False))) "
		"(arm (= a 0) (block False)) (arm _ (block (or (= a b) False)))))))");
	expect_tree("f(x): (x matches Some(n) and n > 0 : n or 0) end",
		"(program (method f (name x) (block (piecewise (arm (and (matches x (pattern Some (name n))) (> n 0)) (block n)) (arm _ (block 0))))))");
	expect_tree("f(x): (True : x matches Some(_) or False) end",
		"(program (method f (name x) (block (piecewise (arm True (block (matches x (pattern Some _)))) (arm _ (block False))))))");
	expect_syntax_error("f(): (True: 1) end", 1, 14, "needs a final fallback");
	expect_syntax_error("f(): (True: 1 or ) end", 1, 15, "needs a final fallback");
}

fn void methods_of_operators_parse() @test
{
	expect_tree("(a of Vector) + (b of Vector): Vector(1, 2) end",
		"(program (method + (name a (of Vector)) (name b (of Vector)) (block (call Vector 1 2))))");
	expect_tree("-(Vector(x, y)): x end", "(program (method - (pattern Vector (name x) (name y)) (block x)))");
	expect_tree("a mod _: 1 end", "(program (method mod (name a) _ (block 1)))");
	expect_tree("(Some(x)) = (None) when x > 0: True end",
		"(program (method = (pattern Some (name x)) (pattern None) (when (> x 0)) (block True)))");
	expect_syntax_error("(a) > (b): True end", 1, 5, "derived from `<`");
	expect_syntax_error("a and b: 1 end", 1, 3, "cannot get methods");
	expect_syntax_error("a of Vector + b: 1 end", 1, 3, "in parentheses");
	expect_syntax_error("a b: 1 end", 1, 3, "an operator that can get methods");
}

fn void modules_imports_and_qualified_names_parse() @test
{
	expect_tree("module shapes\nimport \"geometry.mito\" as geo\nexport area(geo.Circle(r) as c): geo.radius(c) end",
		"(program (module shapes) (import geo (path geometry.mito)) "
		"(export method area (as c (pattern geo.Circle (name r))) (block (call geo.radius c))))");
	expect_tree("export type Square is geo.Shape: side end\nexport abstract Shape\nexport enum E: A end",
		"(program (export type Square (is geo.Shape) side) (export abstract Shape) (export enum E (constructor A)))");
	expect_tree("geo.area(x of Square): geo.Unit end", "(program (method geo.area (name x (of Square)) (block geo.Unit)))");
	expect_tree("f(x of geo.Shape): Array(geo.Point, geo.Point(1, 2)) end",
		"(program (method f (name x (of geo.Shape)) (block (call Array geo.Point (call geo.Point 1 2)))))");
}

fn void types_and_enums_parse() @test
{
	expect_tree("abstract Shape\nabstract Round is Shape",
		"(program (abstract Shape) (abstract Round (is Shape)))");
	expect_tree("type Circle is Round: radius end\ntype Unit\ntype Point: x, y end",
		"(program (type Circle (is Round) radius) (type Unit) (type Point x y))");
	expect_tree("enum Option:\n  Some(value)\n  None\nend",
		"(program (enum Option (constructor Some value) (constructor None)))");
	expect_tree("enum Color is Thing: Red Green Blue end",
		"(program (enum Color (is Thing) (constructor Red) (constructor Green) (constructor Blue)))");
}

fn void matches_and_patterns_parse() @test
{
	expect_tree("classify(age):\n  match age:\n    < 13: 1\n    < 20: 2\n    _: 3\n  end\nend",
		"(program (method classify (name age) (block (match age (arm (comparison < 13) (block 1)) "
		"(arm (comparison < 20) (block 2)) (arm _ (block 3))))))");
	expect_tree("f(x): match: x < 0: 1\n _: 2 end end",
		"(program (method f (name x) (block (match (arm (< x 0) (block 1)) (arm _ (block 2))))))");
	expect_tree("f(a, b): match (a, b):\n (0, _) or (_, 0): 1\n _: 2\n end end",
		"(program (method f (name a) (name b) (block (match a b (arm (or (tuple 0 _) (tuple _ 0)) (block 1)) "
		"(arm _ (block 2))))))");
	expect_tree("f(p): match p:\n (0, (a, _)): a\n _: 2\n end end",
		"(program (method f (name p) (block (match p (arm (tuple 0 (tuple (name a) _)) (block a)) (arm _ (block 2))))))");
	expect_tree("f(): (3, (4, x)) end", "(program (method f (block (tuple 3 (tuple 4 x)))))");
	expect_tree("f((a, b)): x := 1\n (c, _) := (a, b)\n Array((1, 2) (c, x)) end",
		"(program (method f (tuple (name a) (name b)) (block (:= x 1) (:= (tuple (name c) _) (tuple a b)) "
		"(call Array (elements (tuple 1 2) (tuple c x))))))");
	expect_tree("f(p): (p + 1, 2) * 3 end", "(program (method f (name p) (block (* (tuple (+ p 1) 2) 3))))");
	expect_tree("effect Reader: read() multi pick(a, _) of I64 end",
		"(program (effect Reader (operation read) (operation pick (name a) _)))");
	expect_tree("f(): handle Reader.read() + 1 with s := 0:\n Reader.read(): resume(1)\n return(v): v\n end end",
		"(program (method f (block (handle (+ (perform read Reader) 1) (with s 0) "
		"(arm (operation read Reader) (block (call resume 1))) (return (name v) (block v))))))");
	expect_tree("f(x) of I64 effect (A, B) when x > 0: x end",
		"(program (method f (name x) (result I64) (when (> x 0)) (block x)))");
	expect_tree("type Point: x of I64 y end", "(program (type Point (field x (of I64)) y))");
	expect_tree("f(n): x := 1 to n + 1\n match n: in x: 1\n in (0 to 2): 2\n _: x = 2 * 3 to 9 end end",
		"(program (method f (name n) (block (:= x (to 1 (+ n 1))) (match n (arm (in x) (block 1)) (arm (in 0 2) (block 2)) "
		"(arm _ (block (= x (to (* 2 3) 9))))))))");
	expect_tree("f(x): match x:\n in 1 to 9 as d when d > 2: d\n Some(None) or Red: 0\n = limit + 1: 1\n >= 3: 2\n _: 3\n end end",
		"(program (method f (name x) (block (match x (arm (as d (in 1 9)) (when (> d 2)) (block d)) "
		"(arm (or (pattern Some (pattern None)) (pattern Red)) (block 0)) (arm (comparison = (+ limit 1)) (block 1)) "
		"(arm (comparison >= 3) (block 2)) (arm _ (block 3))))))");
	expect_tree("f(x): match (x + 1) * 2: _: 0 end end",
		"(program (method f (name x) (block (match (* (+ x 1) 2) (arm _ (block 0))))))");
	// `matches` has the precedence of a comparison and takes a whole pattern, `or` included.
	expect_tree("f(x) when x matches Some(y) and y > 3: 1 end",
		"(program (method f (name x) (when (and (matches x (pattern Some (name y))) (> y 3))) (block 1)))");
	expect_tree("f(x): not x + 1 matches 0 or 1 end",
		"(program (method f (name x) (block (not (matches (+ x 1) (or 0 1))))))");
	// An arm body is a block: bindings, then its result.
	expect_tree("f(x): match x:\n Some(v):\n  w := v + 1\n  w\n None: 0\n end end",
		"(program (method f (name x) (block (match x (arm (pattern Some (name v)) (block (:= w (+ v 1)) w)) "
		"(arm (pattern None) (block 0))))))");
}

fn void elements_separated_by_spaces_parse() @test
{
	expect_tree("f(): Array(I64, 2 3 4) end", "(program (method f (block (call Array I64 (elements 2 3 4)))))");
	expect_tree("f(): Array(I64) end", "(program (method f (block (call Array I64))))");
	expect_tree("f(): Array(1 -2 3) end", "(program (method f (block (call Array (elements 1 -2 3)))))");
	expect_tree("f(): Array(1 - 2) end", "(program (method f (block (call Array (- 1 2)))))");
	expect_tree("f(): Array((1 + 2) g(x) y) end", "(program (method f (block (call Array (elements (+ 1 2) (call g x) y)))))");
	expect_tree("f(): Array(Point,\n  Point(1, 2)\n  Point(3, 4)) end",
		"(program (method f (block (call Array Point (elements (call Point 1 2) (call Point 3 4))))))");
}

fn void f64_literals_parse() @test
{
	// A fraction, an exponent or both make an F64; the tree writes it as the test notation does.
	expect_tree("f(): Array(1.5 -2.25 2e3 2.5e-3 1E+2) end",
		"(program (method f (block (call Array (elements 1.5 -2.25 2000.0 0.0025 100.0)))))");
	expect_tree("f(0.5): -1.5 - 2.0 end", "(program (method f 0.5 (block (- -1.5 2.0))))");
	expect_tree("f(x): match x: -0.5: 1\n < 1e2: 2\n _: 3 end end",
		"(program (method f (name x) (block (match x (arm -0.5 (block 1)) (arm (comparison < 100.0) (block 2)) "
		"(arm _ (block 3))))))");
	// `1.` is not a number with a fraction: the `.` is the one after a module's name.
	expect_syntax_error("f(): 1e400 end", 1, 6, "too large for F64");
	expect_syntax_error("f(): 1. end", 1, 7, "only the name of an imported module");
}

fn void text_literals_parse() @test
{
	expect_tree(`describe(0): "zero" end`, `(program (method describe 0 (block "zero")))`);
	expect_tree(`f("a\tb"): text("x", 1) end`, `(program (method f "a\tb" (block (call text "x" 1))))`);
	expect_tree(`f(x): match x: "yes" or "y": 1 _: 0 end end`,
		`(program (method f (name x) (block (match x (arm (or "yes" "y") (block 1)) (arm _ (block 0))))))`);
	expect_syntax_error(`f(): "a\qb" end`, 1, 8, "the escapes");
	expect_syntax_error("f(): \"open\nend", 1, 6, "no closing");
}

fn void gather_blocks_and_spreads_parse() @test
{
	// The alternatives become functions, taken two at a time; the block becomes a function too.
	expect_tree("f(): gather: spread(1, x + 1, g(2)) end end",
		"(program (method f (block (call gather (do (block (call spread (do (block 1)) "
		"(do (block (call spread (do (block (+ x 1))) (do (block (call g 2)))))))))))))");
	expect_tree("f(): gather:\n a := spread(1, 2)\n a * 2\n end end",
		"(program (method f (block (call gather (do (block (:= a (call spread (do (block 1)) (do (block 2)))) (* a 2)))))))");
	expect_tree("f(): spread(7) end", "(program (method f (block 7)))");
	// `gather` is a name elsewhere.
	expect_tree("gather(x): x end", "(program (method gather (name x) (block x)))");
	expect_syntax_error("f(): spread() end", 1, 6, "at least one alternative");
	expect_syntax_error("f(): spread(1 2) end", 1, 13, "an alternative of `spread` is an expression");
}

fn void constructs_the_machine_does_not_have_are_refused_with_their_position() @test
{
	expect_tree("f(): (a).b end", "(program (method f (block (dot b a))))");
	expect_syntax_error("f(): x end\nmodule m", 2, 1, "comes first");
	expect_syntax_error("f(): x end\nimport \"a.mito\" as a", 2, 1, "before the declarations");
	expect_syntax_error("export (a) + (b): 1 end", 1, 1, "methods of operators");
	expect_syntax_error("import shapes as s", 1, 8, "in quotes");
	expect_syntax_error("f(): handle g(): 1 end end", 1, 18, "expected an operation such as `Reader.read()`");
	expect_syntax_error("effect E: end", 1, 11, "at least one operation");
	expect_syntax_error("f(): Reader.read end", 1, 18, "the arguments of the operation");
	expect_syntax_error("f(): handle g(): E.x() when True: 1 end end", 1, 24, "no guard");
	expect_syntax_error("abstract Box of T", 1, 14, "only a `type` or an `enum` takes a parameter");
	expect_syntax_error("effect E of T: x() end", 1, 10, "only a `type` or an `enum` takes a parameter");
	expect_syntax_error("type Pair of (K, 1): a end", 1, 18, "a type parameter");
	expect_syntax_error("type Box is Shape of T: a end", 1, 10, "takes no argument");
	expect_syntax_error("f(): () end", 1, 6, "a tuple without parts");
	expect_syntax_error("f(): (x) := 1\n x end", 1, 6, "only a name or a tuple of patterns");
	expect_syntax_error("f(): x + 1 := 2 end", 1, 12, "only a name or a tuple of patterns");
	expect_syntax_error("f(): Point(x := ) end", 1, 17, "expected an expression");
	expect_syntax_error("f(rest..., x): 1 end", 1, 10, "last parameter");
	expect_syntax_error("f(): g(xs...) end", 1, 10, "rest...");
	expect_syntax_error("f(): 1 to 5 to 9 end", 1, 13, "two ends");
	expect_syntax_error("f(x): x matches 1 < 2 end", 1, 19, "comparisons do not chain");
	expect_syntax_error("f(do(x of I64): x end): 1 end", 1, 3, "pattern");
	expect_syntax_error("f(): 7 % 2 end", 1, 8, "mod");
	expect_syntax_error("f(): [1, 2] end", 1, 6, "brackets");
}

fn void malformed_source_is_refused_with_what_was_expected() @test
{
	expect_syntax_error("f(x: x end", 1, 4, "expected `,` or `)` after a parameter");
	expect_syntax_error("f(x): x", 1, 8, "expected `end` after the result of the method, found the end of the source");
	expect_syntax_error("f(x): end", 1, 7, "the result of the block");
	expect_syntax_error("f(): 1 < 2 < 3 end", 1, 12, "comparisons do not chain");
	expect_syntax_error("f(x): match x: end end", 1, 16, "at least one arm");
	expect_syntax_error("f(): (1 + 2 end", 1, 13, "expected `)`");
	expect_syntax_error("f(): 99999999999999999999 end", 1, 6, "too large");
	expect_syntax_error("f(): 9223372036854775808 end", 1, 6, "too large");
	expect_syntax_error("type point", 1, 6, "type name");
	expect_syntax_error("f(): Array(1 + 2 3) end", 1, 12, "needs parentheses");
	expect_syntax_error("f(): Array(1 2 + 3) end", 1, 14, "needs parentheses");
	expect_syntax_error("f(): Array(1-2 3) end", 1, 12, "needs parentheses");
	expect_syntax_error("1 + 2", 1, 1, "expected a declaration");
	expect_syntax_error("f(): x :=\nend", 2, 1, "expected an expression");
	expect_syntax_error("f(x): match x:\n  1 2\nend end", 2, 5, "expected `:` after the pattern");
	expect_syntax_error("f(): _ end", 1, 6, "`_` is a pattern");
	expect_syntax_error("enum E: end", 1, 9, "at least one constructor");
	expect_syntax_error("f(): λ end", 1, 6, "ASCII");
}

fn void type_parameters_and_arguments_parse() @test
{
	expect_tree("type Box of T: value of T end", "(program (type Box (of T) (field value (of T))))");
	expect_tree("enum Option of T: Some(value of T) None end",
		"(program (enum Option (of T) (constructor Some (field value (of T))) (constructor None)))");
	expect_tree("f(x of Option of I64) of Array of Option of I64: x end",
		"(program (method f (name x (of Option (of I64))) (result Array (of Option (of I64))) (block x)))");
	expect_tree("f(x): match x: _ of List of T: 1 end end",
		"(program (method f (name x) (block (match x (arm (_ (of List (of T))) (block 1))))))");
	expect_tree("type Pair of (A, B): first of A second of B end",
		"(program (type Pair (of A) (of B) (field first (of A)) (field second (of B))))");
	expect_tree("f(x of Pair of (I64, Option of Text)): x end",
		"(program (method f (name x (of Pair (of I64) (of Option (of Text)))) (block x)))");
	expect_tree("f(x of Box of (I64)): x end", "(program (method f (name x (of Box (of I64))) (block x)))");
	expect_syntax_error("type Pair of (A B): x end", 1, 17, "`,` or `)` after a type parameter");
	expect_syntax_error("f(x of Pair of (I64 Text)): x end", 1, 21, "`,` or `)` after a type argument");
}
