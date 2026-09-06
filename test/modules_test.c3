module delta_net_abstract_machine::modules_test;

import delta_net_abstract_machine;
import delta_net_abstract_machine::mitos;
import std::collections::list;
import std::io::file;
import libc;

extern fn ZString module_test_mkdtemp(ZString template) @cname("mkdtemp");
extern fn int module_test_rmdir(ZString path) @cname("rmdir");

struct ModuleFixture
{
	String directory;
	List{String} files;
}

fn void ModuleFixture.init(&self)
{
	ZString template = "/tmp/mitos-modules-XXXXXX".zstr_copy(mem);
	defer alloc::free(mem, template);
	ZString directory = module_test_mkdtemp(template);
	assert(directory != null);
	self.directory = directory.copy(mem);
	self.files.init(mem);
}

fn String ModuleFixture.add(&self, String name, String source)
{
	DString path;
	path.init(mem);
	defer path.free();
	path.append_string(self.directory);
	path.append_char('/');
	path.append_string(name);
	String owned = path.copy_str(mem);
	CFile reserved = libc::fopen(owned.zstr_tcopy(), "wx");
	assert(reserved != null);
	assert(libc::fclose(reserved) == 0);
	self.files.push(owned);
	file::save(owned, (char[])source)!!;
	return owned;
}

fn void ModuleFixture.deinit(&self)
{
	foreach (path : self.files)
	{
		(void)file::delete(path);
		alloc::free(mem, path);
	}
	self.files.free();
	assert(module_test_rmdir(self.directory.zstr_tcopy()) == 0);
	alloc::free(mem, self.directory);
}

fn void assert_module_result(String path, String expected)
{
	MitosParseResult parsed = mitos::load_source_program(path, mem);
	defer parsed.deinit();
	assert(parsed.ok());
	DeltaProgramBuildResult lowered = mitos::lower_delta_program(&parsed.program, mem);
	defer lowered.deinit();
	assert(lowered.ok());
	DeltaNetCompileResult compiled = delta_net_abstract_machine::compile_delta_nets(
		&lowered.program, &parsed.program, mem
	);
	defer compiled.deinit();
	assert(compiled.ok());
	DeltaNetExecution execution;
	assert(execution.init(&lowered.program, &compiled.image, mem));
	defer execution.deinit();
	execution.config.workers = 2;
	assert(execution.drive() == DELTA_REDUCTION_DONE);
	assert(execution.formatted == expected);
}

fn void missing_source_file_reports_failure_without_invalid_free() @test
{
	ModuleFixture fixture; fixture.init(); defer fixture.deinit();
	DString missing;
	missing.init(mem);
	defer missing.free();
	missing.append_string(fixture.directory);
	missing.append_string("/missing.mitos");
	MitosParseResult parsed = mitos::load_source_program(missing.str_view(), mem);
	defer parsed.deinit();
	assert(!parsed.ok());
}

fn void source_modules_diamond_aliases_preserve_private_helper_scope() @test
{
	ModuleFixture fixture; fixture.init(); defer fixture.deinit();
	(void)fixture.add("leaf.mitos", `module Leaf
helper(value): value + 1 end
export answer(): helper(20) end
`);
	(void)fixture.add("left.mitos", `module Left
import "leaf.mitos" as leaf
export answer(): leaf.answer() end
`);
	(void)fixture.add("right.mitos", `module Right
import "./leaf.mitos" as other
export answer(): other.answer() end
`);
	String root = fixture.add("root.mitos", `import "left.mitos" as left
import "right.mitos" as right
helper(value): 900 end
main(): left.answer() + right.answer() end
`);
	assert_module_result(root, "42");
}

fn void source_modules_same_spelling_types_remain_nominally_distinct() @test
{
	ModuleFixture fixture; fixture.init(); defer fixture.deinit();
	(void)fixture.add("left.mitos", "module Left\nexport enum Box of T:\nWrap(value of T)\nend\n");
	(void)fixture.add("right.mitos", "module Right\nexport enum Box of T:\nWrap(value of T)\nend\n");
	String root = fixture.add("root.mitos", `import "left.mitos" as left
import "right.mitos" as right
choose(value of left.Box of I64): 10 end
choose(value of right.Box of I64): 32 end
main(): choose(left.Wrap(0)) + choose(right.Wrap(0)) end
`);
	assert_module_result(root, "42");
}

fn void source_modules_generic_type_values_capture_the_loaded_lexical_scope() @test
{
	ModuleFixture fixture; fixture.init(); defer fixture.deinit();
	(void)fixture.add("library.mitos", `module Library
export reflect(value of T) of Type of T:
  capture := do() of Type of T: T end
  capture()
end
`);
	String root = fixture.add("root.mitos", `import "library.mitos" as library
main(): library.reflect(42) end
`);
	assert_module_result(root, "Type of I64");
}

fn void source_modules_alias_independent_method_identity_rejects_duplicates() @test
{
	ModuleFixture fixture; fixture.init(); defer fixture.deinit();
	(void)fixture.add("box.mitos", "module Boxes\nexport type Box:\nend\n");
	String root = fixture.add("root.mitos", `import "box.mitos" as first
import "./box.mitos" as second
choose(value of first.Box): 1 end
choose(value of second.Box): 2 end
main(): 0 end
`);
	MitosParseResult parsed = mitos::load_source_program(root, mem);
	defer parsed.deinit();
	assert(!parsed.ok());
}

fn void source_modules_reject_private_access_and_report_imported_file() @test
{
	ModuleFixture fixture; fixture.init(); defer fixture.deinit();
	(void)fixture.add("secret.mitos", "module Secret\nhidden(): 42 end\n");
	String middle = fixture.add("middle.mitos", `module Middle
import "secret.mitos" as secret
export answer(): secret.hidden() end
`);
	String root = fixture.add("root.mitos", "import \"middle.mitos\" as middle\nmain(): middle.answer() end\n");
	MitosParseResult parsed = mitos::load_source_program(root, mem);
	defer parsed.deinit();
	assert(!parsed.ok());
	assert(parsed.diagnostics[0].span.source_id > 0);
	assert(parsed.program.source_names[parsed.diagnostics[0].span.source_id - 1] == middle);
	assert(parsed.diagnostics[0].span.start.row == 3);
}

fn void source_modules_reject_cycles_and_duplicate_module_identities() @test
{
	ModuleFixture fixture; fixture.init(); defer fixture.deinit();
	(void)fixture.add("a.mitos", "module A\nimport \"b.mitos\" as b\nexport answer(): 1 end\n");
	(void)fixture.add("b.mitos", "module B\nimport \"a.mitos\" as a\nexport answer(): 2 end\n");
	String cycle = fixture.add("cycle.mitos", "import \"a.mitos\" as a\nmain(): a.answer() end\n");
	MitosParseResult cyclic = mitos::load_source_program(cycle, mem);
	defer cyclic.deinit();
	assert(!cyclic.ok());
	(void)fixture.add("one.mitos", "module Same\nexport answer(): 1 end\n");
	(void)fixture.add("two.mitos", "module Same\nexport answer(): 2 end\n");
	String duplicate = fixture.add("duplicate.mitos", "import \"one.mitos\" as one\nimport \"two.mitos\" as two\nmain(): one.answer() end\n");
	MitosParseResult ambiguous = mitos::load_source_program(duplicate, mem);
	defer ambiguous.deinit();
	assert(!ambiguous.ok());
}

fn void source_modules_raw_parser_cannot_discard_imports() @test
{
	MitosParseResult parsed = mitos::parse_program("import \"missing.mitos\" as missing\nmain(): 42 end\n", mem);
	defer parsed.deinit();
	assert(!parsed.ok());
}

fn void source_modules_owned_nominal_head_allows_imported_generic_extension() @test
{
	ModuleFixture fixture; fixture.init(); defer fixture.deinit();
	(void)fixture.add("library.mitos", "module Library\nexport choose(value of Any): 1 end\n");
	String root = fixture.add("root.mitos", `import "library.mitos" as library
type Local:
end
library.choose(value of Local): 42 end
main(): library.choose(Local()) end
`);
	assert_module_result(root, "42");
}

fn void source_modules_lexical_alias_shadowing_never_resolves_global_import() @test
{
	ModuleFixture fixture; fixture.init(); defer fixture.deinit();
	(void)fixture.add("library.mitos", "module Library\nexport answer(): 42 end\n");
	String root = fixture.add("root.mitos", `import "library.mitos" as library
read(library): library.answer() end
main(): read(0) end
`);
	MitosParseResult parsed = mitos::load_source_program(root, mem);
	defer parsed.deinit();
	assert(!parsed.ok());
}

fn void source_modules_qualified_effects_cross_library_function_boundaries() @test
{
	ModuleFixture fixture; fixture.init(); defer fixture.deinit();
	(void)fixture.add("library.mitos", `module Library
export effect Reader:
  read() of I64
end
export answer(): Reader.read() end
`);
	String root = fixture.add("root.mitos", `import "library.mitos" as library
main():
  handle library.answer():
    library.Reader.read(): resume(42)
    return(value of I64): value
  end
end
`);
	assert_module_result(root, "42");
}

fn void source_modules_qualified_pattern_arms_keep_constructor_identity() @test
{
	ModuleFixture fixture; fixture.init(); defer fixture.deinit();
	(void)fixture.add("library.mitos", "module Library\nexport enum Choice:\nFirst\nSecond\nend\n");
	String root = fixture.add("root.mitos", `import "library.mitos" as library
main():
  match library.Second():
    library.First: 0
    library.Second: 42
  end
end
`);
	assert_module_result(root, "42");
}

fn void source_modules_iteration_artifact_runs_without_source_files() @test
{
	ModuleFixture fixture; fixture.init(); defer fixture.deinit();
	String library = fixture.add("library.mitos", `module Library
export enum Entry:
  Item(value of I64)
end
extract(value of Entry):
  match value:
    Item(number): number
  end
end
export read(value of Entry): extract(value) end
`);
	String root = fixture.add("root.mitos", `import "library.mitos" as library
main():
  items := arrayOf(library.Entry, library.Item(20), library.Item(22))
  forEach item in items:
    library.read(item)
  end
  library.read(at(items, 0)) + library.read(at(items, 1))
end
`);
	String artifact = fixture.add("image.mita", "");
	MitosParseResult parsed = mitos::load_source_program(root, mem);
	defer parsed.deinit();
	assert(parsed.ok());
	DeltaProgramBuildResult lowered = mitos::lower_delta_program(&parsed.program, mem);
	defer lowered.deinit();
	assert(lowered.ok());
	DeltaNetCompileResult compiled = delta_net_abstract_machine::compile_delta_nets(
		&lowered.program, &parsed.program, mem
	);
	defer compiled.deinit();
	assert(compiled.ok());
	MitosAotResult written = delta_net_abstract_machine::write_mitos_aot(&lowered.program, &compiled.image, artifact, mem);
	defer written.free();
	assert(written.status == MitosAotStatus.COMPLETE);
	file::delete(root)!!;
	file::delete(library)!!;
	MitosAotResult executed = delta_net_abstract_machine::execute_mitos_aot(artifact, mem);
	defer executed.free();
	assert(executed.status == MitosAotStatus.COMPLETE);
	assert(executed.result == "42");
}

fn void source_modules_builtin_declarations_retain_core_dispatch_identity() @test
{
	ModuleFixture fixture; fixture.init(); defer fixture.deinit();
	(void)fixture.add("library.mitos", "module Library\nexport type Unit\n");
	String root = fixture.add("root.mitos", `import "library.mitos" as library
consume(value of Unit) of I64: 42 end
main(): consume(library.Unit()) end
`);
	assert_module_result(root, "42");
}

fn void source_modules_artifact_failure_retains_imported_origin() @test
{
	ModuleFixture fixture; fixture.init(); defer fixture.deinit();
	String library = fixture.add("library.mitos", "module Library\nexport bad():\n  1 / 0\nend\n");
	String root = fixture.add("root.mitos", "import \"library.mitos\" as library\nmain(): library.bad() end\n");
	String artifact = fixture.add("image.mita", "");
	MitosParseResult parsed = mitos::load_source_program(root, mem);
	defer parsed.deinit();
	assert(parsed.ok());
	DeltaProgramBuildResult lowered = mitos::lower_delta_program(&parsed.program, mem);
	defer lowered.deinit();
	assert(lowered.ok());
	DeltaNetCompileResult compiled = delta_net_abstract_machine::compile_delta_nets(
		&lowered.program, &parsed.program, mem
	);
	defer compiled.deinit();
	assert(compiled.ok());
	MitosAotResult written = delta_net_abstract_machine::write_mitos_aot(&lowered.program, &compiled.image, artifact, mem);
	defer written.free();
	assert(written.status == MitosAotStatus.COMPLETE);
	file::delete(root)!!;
	file::delete(library)!!;
	MitosAotResult executed = delta_net_abstract_machine::execute_mitos_aot(artifact, mem);
	defer executed.free();
	assert(executed.status == MitosAotStatus.ERROR);
	assert(executed.diagnostic_source == library);
	assert(executed.diagnostic_span.start.row == 3);
}
