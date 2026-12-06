module mito;
import std::io::file;
import std::collections::list;

// docs/TUTORIAL.md cannot go stale: every ```mito block in it is a program,
// and the ```text block after it is what the program prints, what it writes
// with Console first, then its value; each program is run on one thread and
// on several agents, with no input, and must print that.

struct TutorialExample @private
{
	uint line;  // of the ```mito line, from 1
	String program;
	String printed;
}

// The examples of `markdown`, in order. Fails on a program without its printed result.
fn TutorialExample[] tutorial_examples(String markdown) @private
{
	List{TutorialExample} examples;
	examples.init(tmem);
	String[] lines = markdown.tsplit("\n");
	DString block;
	block.init(tmem);
	String kind = "";
	uint started = 0;
	TutorialExample pending;
	bool waiting = false;
	foreach (index, line : lines)
	{
		if (kind.len == 0)
		{
			if (!line.starts_with("```")) continue;
			kind = line[3..].trim();
			started = (uint)index + 1;
			block.clear();
			if (kind == "mito") assert(!waiting, "TUTORIAL.md line %d: the program at line %d has no printed result", started, pending.line);
			if (kind == "text") assert(waiting, "TUTORIAL.md line %d: a printed result without a program before it", started);
			continue;
		}
		if (line != "```")
		{
			if (block.len() > 0) block.append_char('\n');
			block.append(line);
			continue;
		}
		if (kind == "mito")
		{
			pending = { started, block.copy_str(tmem), "" };
			waiting = true;
		}
		else if (kind == "text")
		{
			pending.printed = block.copy_str(tmem);
			examples.push(pending);
			waiting = false;
		}
		kind = "";
	}
	assert(!waiting, "TUTORIAL.md: the program at line %d has no printed result", pending.line);
	return examples.array_view();
}

fn void every_tutorial_example_prints_what_the_tutorial_says() @test
{
	Workers workers;
	workers.init(language_test_agents());
	defer workers.free();
	defer (void)file::delete("build/tutorial-greeting.txt");
	@pool()
	{
		char[]? read = file::load(tmem, "docs/TUTORIAL.md");
		if (catch read) unreachable("docs/TUTORIAL.md cannot be read");
		TutorialExample[] examples = tutorial_examples((String)read);
		assert(examples.len >= 25, "the tutorial has only %d examples", examples.len);
		foreach (example : examples)
		{
			@pool()
			{
				OutsideRun alone = run_outside(example.program, null);
				String printed = string::tformat("%s%s", alone.output, alone.value);
				assert(printed == example.printed, "TUTORIAL.md line %d printed\n%s\nexpected\n%s", example.line, printed, example.printed);
				OutsideRun together = run_outside(example.program, &workers);
				assert(together.agrees_with(alone), "TUTORIAL.md line %d: on %d agents %s; on one thread %s", example.line,
					workers.agents.len, together.describe(), alone.describe());
			};
		}
	};
}
