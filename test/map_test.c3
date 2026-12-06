module mito;
import std::io;

// The prelude's Map of (K, V), a balanced tree written in Mito: each program
// on one thread and on several agents, the small ones also by substitution.

fn void maps_insert_find_remove_and_fold() @test
{
	Workers workers;
	workers.init(language_test_agents());
	defer workers.free();
	expect_program(&workers, `
main():
  ages := Map("ann" 31, "bob" 27, "cid" 40, "ann" 32)
  (size(ages), find(ages, "ann"), find(ages, "dan"), keys(ages), values(remove(ages, "bob")),
    fold(ages, 0, do(total, key, value): total + value end), size(Map()), find(remove(remove(ages, "ann"), "cid"), "bob"),
    remove(Map(), 1))
end
`, `(3, Some(32), None, Link("ann", Link("bob", Link("cid", Empty))), Link(32, Link(40, Empty)), 99, 0, Some(27), Leaf)`,
		200_000);
	// Keys of 1 to 200 inserted in descending order, then the even ones removed:
	// the tree stays balanced, so its height is at most 1.44 log2(n + 2).
	expect_program(&workers, `
fill(map, 0): map end
fill(map, n): fill(insert(map, n, n * n), n - 1) end
removeEvens(map, 0): map end
removeEvens(map, n): removeEvens(remove(map, n * 2), n - 1) end
height(Node(_, _, _, _, h)): h end
height(Leaf): 0 end
main():
  full := fill(Map(), 200)
  odd := removeEvens(full, 100)
  (size(full), height(full), size(odd), height(odd), fold(odd, 0, do(total, key, _): total + key end), find(odd, 7), find(odd, 8))
end
`, "(200, 8, 100, 7, 10000, Some(49), None)", 0);
	// A method for an instance of Map finds the instance of a map made by the
	// prelude's insert, whose fields' types the translation does not know.
	expect_program(&workers, `
describe(m of Map of (Text, I64)): "names to numbers" end
describe(m of Map of (K, V)): "some map" end
main(): Array(Text, describe(Map("a" 1)) describe(Map(1 "a")) describe(Map())) end
`, `Array(Text, "names to numbers" "some map" "some map")`, 200_000);
	expect_translation_error("main(): Map(1) end", 1, 13, "a key and its value");
	expect_translation_error("main(): Map(1 2 3) end", 1, 13, "a key and its value");
}

// The source of a program that inserts `count` keys in an order spread over
// the keys, then finds every one of them.
fn String many_keys_source(uint count) @private
{
	return string::tformat(`
build(map, 0): map end
build(map, n): build(insert(map, (n * 7919) mod 1000003, n), n - 1) end
found(map, 0, count): count end
found(map, n, count):
  match find(map, (n * 7919) mod 1000003):
    Some(v) when v = n: found(map, n - 1, count + 1)
    _: found(map, n - 1, count)
  end
end
main():
  map := build(Map(), %d)
  (size(map), found(map, %d, 0), find(map, -1))
end
`, count, count);
}

// 10,000 inserts and lookups take rules in proportion to n log n: from 1,000
// to 10,000 keys the rules grow by about (10,000 log 10,000) / (1,000 log
// 1,000) = 13.3 (n would give 10, n squared 100). The net returns to a small
// size: what is left after the run is the result, the same few nodes at both
// sizes. One thread and agents give the same value.
fn void ten_thousand_keys_take_rules_in_proportion_to_n_log_n() @test
{
	Workers workers;
	workers.init(language_test_agents());
	defer workers.free();
	uint[2] counts = { 1000, 10_000 };
	ulong[2] rules;
	uint[2] live;
	foreach (index, count : counts)
	{
		@pool()
		{
			String source = many_keys_source(count);
			Program program;
			defer program.free();
			if (catch program.translate(tmem, source)) unreachable("%s", program.error.describe(tmem));
			Net net;
			net.init(TEST_RESERVED_CELLS);
			defer net.free();
			net.definitions = &program.definitions;
			encode(&net, program.call_without_arguments(tmem, "main"));
			Reduction reduction = normalize(&net, 1_000_000_000, TEST_MAX_CELLS);
			assert(reduction.outcome == NORMAL_FORM, "%d keys stopped: %s", count, reduction.outcome);
			String value = value_text(&program, readback(tmem, &net));
			assert(value == string::tformat("(%d, %d, None)", count, count), "%d keys gave %s", count, value);
			rules[index] = reduction.total();
			live[index] = net.live_node_count();
			io::printfn("%d keys: %d rules, %.1f per key, %d cells used, %d live nodes after", count, rules[index],
				(double)rules[index] / count, net.used, live[index]);
			// The inserts follow one another, so agents find little to share; 10,000 keys take longer than
			// TEST_MAX_SECONDS on agents in a test build, and get the scale's 600 seconds at most.
			Reduction together;
			Term* got = reduce_together(tmem, program.call_without_arguments(tmem, "main"), &together, 1_000_000_000, &workers,
				&program.definitions, max_seconds: 600);
			assert(got != null && value_text(&program, got) == value, "%d keys gave %s on %d agents (%s)", count,
				got ? value_text(&program, got) : "nothing", workers.agents.len, together.outcome);
			io::printfn("%d keys on %d agents: %d rules", count, workers.agents.len, together.total());
		};
	}
	double ratio = (double)rules[1] / rules[0];
	assert(ratio > 11.5 && ratio < 15.5, "the rules grew %.2f times from 1,000 to 10,000 keys, n log n gives 13.3", ratio);
	assert(live[0] == live[1] && live[1] < 100, "%d and %d nodes are left after the runs", live[0], live[1]);
}
