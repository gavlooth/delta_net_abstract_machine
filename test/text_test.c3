module mito;

fn void texts_join_measure_and_compare() @test
{
	expect_normal_form(`"abc"`, `"abc"`);
	expect_normal_form(`($ "ab" "cé")`, `"abcé"`);
	expect_normal_form(`($)`, `""`);
	expect_normal_form(`($ ($ "a" "b") ($ "c"))`, `"abc"`);
	// A joined number is written as the notation writes it; an F64 keeps ".0".
	expect_normal_form(`($ "x=" 42 ", " -7 ", " (+ 2 3))`, `"x=42, -7, 5"`);
	expect_normal_form(`($ 1.5 " " 2.0 " " -0.0 " " 1e300 " " 0.1)`, `"1.5 2.0 -0.0 1e300 0.1"`);
	expect_normal_form(`($ (/ 1.0 0.0) " " (/ -1.0 0.0) " " (/ 0.0 0.0))`, `"inf -inf nan"`);
	// The length counts characters, not bytes.
	expect_normal_form(`(# "日本🙂é")`, "4");
	expect_normal_form(`(# "")`, "0");
	expect_normal_form(`(# ($ "é" 10))`, "3");
	// Comparisons are in byte order, which is the order of the code points.
	expect_normal_form(`(= "é" "é")`, "{2:1}");
	expect_normal_form(`(= "é" "e")`, "{2:0}");
	expect_normal_form(`(< "a" "ab")`, "{2:1}");
	expect_normal_form(`(< "b" "ab")`, "{2:0}");
	expect_normal_form(`(< "z" "é")`, "{2:1}");
	expect_normal_form(`(< "ab" "ab")`, "{2:0}");
	// A shared text is read by both users.
	expect_normal_form(`(λt.(+ (# t) (# t))) ($ "ab" "c")`, "6");
	expect_normal_form(`(λt.[(= t "ab") 1 2]) ($ "a" "b")`, "2");
	// Escapes read and print back.
	expect_normal_form(`($ "a\"b" "\\c\n" "d\te\r")`, `"a\"b\\c\nd\te\r"`);
	// A part that is no text and no number keeps the join; operations other than
	// comparisons, and comparisons of a text with a number, have no result.
	expect_normal_form(`($ "a" (λx.x) "b")`, `($ "a" (λa.a) "b")`);
	expect_normal_form(`($ "a" {2:1})`, `($ "a" {2:1})`);
	expect_normal_form(`($ "a" x)`, `($ "a" x)`);
	expect_normal_form(`(+ "a" "b")`, `(+ "a" "b")`);
	expect_normal_form(`(= "1" 1)`, `(= "1" 1)`);
	expect_normal_form(`(< 1.5 "a")`, `(< 1.5 "a")`);
	expect_normal_form(`(@ "abc" 0)`, `(@ "abc" 0)`);
	// Texts in arrays, and a method selected for a text.
	expect_normal_form(`#["a" ($ "b" 1)]`, `#[6: "a" "b1"]`);
	expect_normal_form(`(# #["a" "b"])`, "2");
	Definitions definitions;
	definitions.init();
	defer definitions.free();
	@pool()
	{
		uint kind = definitions.add_function("kind", 1);
		definitions.add_method(kind, { TEXT_TYPE }, parse_term(tmem, `λt.($ "text " t)`));
		definitions.add_method(kind, { I64_TYPE }, parse_term(tmem, `λn.($ "number " n)`));
	};
	expect_normal_form(`<0 ($ "a" "b")>`, `"text ab"`, &definitions);
	expect_normal_form(`<0 (# "ab")>`, `"number 2"`, &definitions);
}

// Each rule on texts is one interaction, and copies and drops of a text change
// only its count.
fn void texts_are_joined_measured_compared_and_copied_in_one_rule_each() @test
{
	Reduction joined = reduce_to(`($ "a" 1 "b")`, `"a1b"`);
	assert(joined.times(TEXT_JOINED) == 1 && joined.times(ERASURE) == 0);
	Reduction length = reduce_to(`(# "abc")`, "3");
	assert(length.times(TEXT_LENGTH) == 1 && length.times(ERASURE) == 0);
	Reduction compared = reduce_to(`(< "a" "b")`, "{2:1}");
	assert(compared.times(TEXT_COMPARISON) == 1);
	Reduction shared = reduce_to(`(λt.(= t t)) "ab"`, "{2:1}");
	assert(shared.times(STORED_ARRAY_COPY) == 1 && shared.times(TEXT_COMPARISON) == 1);
	Reduction dropped = reduce_to(`(λt.7) "ab"`, "7");
	assert(dropped.times(STORED_ARRAY_ERASURE) == 1);
}

// A text's entry is given back when its last reference goes.
fn void texts_are_given_back() @test
{
	expect_arrays_in_use(`"abc"`, 1);
	expect_arrays_in_use(`($ "a" "b")`, 1);
	expect_arrays_in_use(`($ "a" x)`, 1);
	expect_arrays_in_use(`(# ($ "a" "b"))`, 0);
	expect_arrays_in_use(`(λt.(= t t)) "a"`, 0);
	expect_arrays_in_use(`(λt.{12:0 t t}) "ab"`, 1);
	expect_arrays_in_use(`(λt.7) "abc"`, 0);
	expect_arrays_in_use(`{12:0 "a" "b"}`, 2);
	expect_arrays_in_use(`(λt.(< t "b")) ($ "a" 1)`, 0);
	expect_arrays_in_use(`(@ #["a" "b" "c"] 1)`, 1);
}

// Appends `code_point` as UTF-8.
fn void append_utf8(DString* out, uint code_point) @private
{
	if (code_point < 0x80)
	{
		out.append_char((char)code_point);
	}
	else if (code_point < 0x800)
	{
		out.append_char((char)(0xC0 | code_point >> 6));
		out.append_char((char)(0x80 | (code_point & 0x3F)));
	}
	else if (code_point < 0x10000)
	{
		out.append_char((char)(0xE0 | code_point >> 12));
		out.append_char((char)(0x80 | (code_point >> 6 & 0x3F)));
		out.append_char((char)(0x80 | (code_point & 0x3F)));
	}
	else
	{
		out.append_char((char)(0xF0 | code_point >> 18));
		out.append_char((char)(0x80 | (code_point >> 12 & 0x3F)));
		out.append_char((char)(0x80 | (code_point >> 6 & 0x3F)));
		out.append_char((char)(0x80 | (code_point & 0x3F)));
	}
}

// Random texts of characters of every UTF-8 length, the escaped ones and other
// control characters among them, print in the test notation and read back as
// the same bytes, as a term and through a net; the length counts the
// characters drawn.
fn void texts_print_and_read_back_unchanged() @test
{
	ulong state = 11;
	for (uint drawn = 0; drawn < 3000; drawn++)
	{
		@pool()
		{
			DString bytes;
			bytes.init(tmem);
			uint characters = (uint)(drawn % 9);
			for (uint character = 0; character < characters; character++)
			{
				state = state * 6364136223846793005 + 1442695040888963407;
				uint code_point;
				switch ((state >> 33) % 5)
				{
					case 0: code_point = 1 + (uint)(state >> 40) % 0x7F;
					case 1: code_point = 0x80 + (uint)(state >> 40) % (0x800 - 0x80);
					case 2: code_point = 0x800 + (uint)(state >> 40) % (0xD800 - 0x800);
					case 3: code_point = 0x10000 + (uint)(state >> 40) % (0x110000 - 0x10000);
					default:
						char[6] escaped = { '"', '\\', '\n', '\r', '\t', ' ' };
						code_point = escaped[(state >> 40) % escaped.len];
				}
				append_utf8(&bytes, code_point);
			}
			Term* term = text_term(tmem, bytes.str_view());
			String printed = term.to_string(tmem);
			Term* parsed = parse_term(tmem, printed);
			assert(parsed != null && parsed.equals(term), "%s did not read back", printed);
			assert(characters_in(term.text) == characters, "%s has %d characters, not %d", printed,
				characters_in(term.text), characters);
			Net net;
			net.init();
			defer net.free();
			encode(&net, term);
			assert(readback(tmem, &net).equals(term), "%s did not read back from a net", printed);
			assert(net.arrays.arrays_in_use == 1 && net.stored_array_references_match());
		};
	}
}
