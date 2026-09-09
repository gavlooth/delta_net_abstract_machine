module delta_net_abstract_machine::type_format_output_test;

import delta_net_abstract_machine;
import delta_net_abstract_machine::mitos;

fn void type_writer_renders_exact_and_short_fixed_buffers() @test
{
	MitosParseResult parsed = mitos::parse_program("main():\n  1\nend\n", mem);
	defer parsed.deinit();
	assert(parsed.ok());
	mitos::TypeRegistryBuildResult built = mitos::build_type_registry(&parsed.program, mem);
	defer built.deinit();
	assert(built.ok());
	mitos::TypeRegistry* registry = &built.registry;
	String expected = mitos::format_type(registry, mitos::TYPE_ID_I64, mem);
	defer alloc::free(mem, expected);
	assert(expected == "I64");

	mitos::MitosTextWriter measured = { };
	mitos::append_formatted_type(registry, &measured, mitos::TYPE_ID_I64);
	assert(!measured.failed);
	assert(measured.length == expected.len);

	char[3] exact_buffer @noinit;
	mitos::MitosTextWriter writer = { .buffer = exact_buffer[..] };
	mitos::append_formatted_type(registry, &writer, mitos::TYPE_ID_I64);
	assert(!writer.failed);
	assert(writer.length == expected.len);
	assert(((String)exact_buffer[..]) == expected);

	char[2] short_buffer @noinit;
	mitos::MitosTextWriter truncated = { .buffer = short_buffer[..] };
	mitos::append_formatted_type(registry, &truncated, mitos::TYPE_ID_I64);
	assert(truncated.failed);
}

fn void type_writer_falls_back_without_partial_output() @test
{
	MitosParseResult parsed = mitos::parse_program("main():\n  1\nend\n", mem);
	defer parsed.deinit();
	assert(parsed.ok());
	mitos::TypeRegistryBuildResult built = mitos::build_type_registry(&parsed.program, mem);
	defer built.deinit();
	assert(built.ok());
	mitos::TypeRegistry* registry = &built.registry;
	String fallback = "<invalid or excessively deep type>";
	mitos::TypeId[1] arguments = { mitos::TYPE_ID_I64 };
	mitos::TypeId nested;
	assert(mitos::intern_type(registry, mitos::TYPE_ID_ARRAY, arguments[..], &nested));
	mitos::TypeDescriptor* descriptor = mitos::type_descriptor(registry, nested);
	descriptor.arguments[0] = mitos::TYPE_ID_INVALID;
	defer descriptor.arguments[0] = mitos::TYPE_ID_I64;

	DString dynamic;
	dynamic.init(mem);
	defer dynamic.free();
	dynamic.append_string("prefix:");
	mitos::MitosTextWriter writer = { .dynamic = &dynamic };
	mitos::append_formatted_type(registry, &writer, nested);
	assert(!writer.failed);
	assert(dynamic.str_view() == "prefix:<invalid or excessively deep type>");
	String rendered = mitos::format_type(registry, nested, mem);
	defer alloc::free(mem, rendered);
	assert(rendered == fallback);

	mitos::MitosTextWriter measured = { };
	mitos::append_formatted_type(registry, &measured, nested);
	assert(!measured.failed && measured.length == fallback.len);
	char[64] fixed @noinit;
	mitos::MitosTextWriter bounded = { .buffer = fixed[..] };
	mitos::append_formatted_type(registry, &bounded, nested);
	assert(!bounded.failed && bounded.length == fallback.len);
	assert((String)fixed[:bounded.length] == fallback);
}

