module delta_net_abstract_machine;

import delta_net_abstract_machine::mitos;
import libc;
import std::collections::list;
import std::io::file;
import std::io;

extern fn int mitos_aot_mkstemp(ZString template) @cname("mkstemp") @private;

const String MITOS_AOT_MAGIC = "MITOSAOT";
const uint MITOS_AOT_HEADER_LENGTH = 28;
const usz MITOS_AOT_MAX_BYTES = 64 * 1024 * 1024;
const usz MITOS_AOT_MAX_RECORDS = 256;
const usz MITOS_AOT_MAX_EDGES = 4_000_000;
const usz MITOS_AOT_MAX_CONSTRUCTORS = mitos::MITOS_DEFAULT_MAX_TYPES;
const usz MITOS_AOT_MAX_PRIMITIVES = 64;
const usz MITOS_AOT_MAX_SPANS = 1_000_000;
const usz MITOS_AOT_MAX_EFFECT_OPERATIONS = 1_000_000;
const usz MITOS_AOT_MAX_DECODE_BYTES = 64 * 1024 * 1024;

const mitos::DeltaRecordTag AOT_MANIFEST = mitos::DELTA_RECORD_MANIFEST;
const mitos::DeltaRecordTag AOT_MODULE = mitos::DELTA_RECORD_MODULE;
const mitos::DeltaRecordTag AOT_TYPES = mitos::DELTA_RECORD_TYPES;
const mitos::DeltaRecordTag AOT_METHODS = mitos::DELTA_RECORD_METHODS;
const mitos::DeltaRecordTag AOT_CONSTRUCTORS = mitos::DELTA_RECORD_CONSTRUCTORS;
const mitos::DeltaRecordTag AOT_PRIMITIVES = mitos::DELTA_RECORD_PRIMITIVES;
const mitos::DeltaRecordTag AOT_SPANS = mitos::DELTA_RECORD_SPANS;
const mitos::DeltaRecordTag AOT_EFFECTS = mitos::DELTA_RECORD_EFFECTS;
const mitos::DeltaRecordTag AOT_SOURCE_MODULES = mitos::DELTA_RECORD_SOURCE_MODULES;
const mitos::DeltaRecordTag AOT_EXECUTABLE_NET = mitos::DELTA_RECORD_EXECUTABLE_NET;

struct AotManifest
{
	mitos::DeltaSchemaVersion schema;
	mitos::DeltaFeatureManifest features;
	uint[] required_records;
	uint[] optional_records;
}

fn void AotManifest.deinit(&self, Allocator allocator)
{
	alloc::free(allocator, self.required_records);
	alloc::free(allocator, self.optional_records);
	*self = { };
}
enum MitosAotStatus
{
	COMPLETE,
	ERROR,
}


struct MitosAotResult
{
	MitosAotStatus status;
	String result;
	String diagnostic;
	mitos::MitosSpan diagnostic_span;
	String diagnostic_source;
	Allocator allocator;
}

fn void MitosAotResult.free(&self)
{
	if (!self.allocator) return;
	alloc::free(self.allocator, self.result);
	alloc::free(self.allocator, self.diagnostic);
	alloc::free(self.allocator, self.diagnostic_source);
	*self = { };
}

fn MitosAotResult aot_error_at(
	Allocator allocator,
	String message,
	mitos::MitosSpan span = { }
)
{
	return {
		.status = ERROR,
		.diagnostic = message.copy(allocator),
		.diagnostic_span = span,
		.allocator = allocator,
	};
}

fn MitosAotResult aot_error(Allocator allocator, String message)
{
	return aot_error_at(allocator, message);
}

struct AotWriter
{
	List{char} bytes;
	usz encoded_bytes;
	usz* decode_budget;
	bool sizing;
	bool failed;
}

fn void AotWriter.init(
	&self,
	Allocator allocator,
	usz* decode_budget = null,
	bool sizing = false
)
{
	self.decode_budget = decode_budget;
	self.sizing = sizing;
	if (!sizing) self.bytes.init(allocator);
}

fn void AotWriter.deinit(&self)
{
	if (!self.sizing) self.bytes.free();
	*self = { };
}

fn void AotWriter.u8(&self, char value)
{
	if (self.failed) return;
	if (self.encoded_bytes >= MITOS_AOT_MAX_BYTES)
	{
		self.failed = true;
		return;
	}
	if (!self.sizing) self.bytes.push(value);
	self.encoded_bytes++;
}

fn void AotWriter.u32(&self, uint value)
{
	for (uint shift = 0; shift < 32; shift += 8) self.u8((char)((value >> shift) & 0xff));
}

fn void AotWriter.u64(&self, ulong value)
{
	for (uint shift = 0; shift < 64; shift += 8) self.u8((char)((value >> shift) & 0xff));
}

fn bool AotWriter.claim_decode_bytes(&self, usz bytes)
{
	if (self.failed) return false;
	if (self.decode_budget && bytes > *self.decode_budget)
	{
		self.failed = true;
		return false;
	}
	if (self.decode_budget) *self.decode_budget -= bytes;
	return true;
}

fn bool AotWriter.count(
	&self,
	usz value,
	usz maximum,
	usz allocation_item_size
)
{
	if (value > (usz)uint::max || value > maximum
		|| (allocation_item_size && value > usz::max / allocation_item_size)
		|| !self.claim_decode_bytes(value * allocation_item_size))
	{
		self.failed = true;
		return false;
	}
	self.u32((uint)value);
	return !self.failed;
}

fn void AotWriter.patch_u64(&self, usz offset, ulong value)
{
	if (self.failed || offset > self.encoded_bytes
		|| self.encoded_bytes - offset < 8)
	{
		self.failed = true;
		return;
	}
	if (self.sizing) return;
	for (uint shift = 0; shift < 64; shift += 8)
	{
		self.bytes[(sz)(offset + shift / 8)] = (char)((value >> shift) & 0xff);
	}
}

fn void AotWriter.string(&self, String value, usz maximum = (usz)uint::max)
{
	if (value.len > (usz)uint::max || value.len > maximum
		|| value.len > MITOS_AOT_MAX_BYTES - 4
		|| self.encoded_bytes > MITOS_AOT_MAX_BYTES - 4 - value.len)
	{
		self.failed = true;
		return;
	}
	usz allocation_bytes = value.len ? value.len + 1 : 0;
	if (!self.claim_decode_bytes(allocation_bytes)) return;
	self.u32((uint)value.len);
	foreach (character : value) self.u8(character);
}

fn void AotWriter.record(
	&self,
	mitos::DeltaRecordTag tag,
	mitos::DeltaRecordFlags flags,
	AotWriter* record
)
{
	if (record.failed || record.encoded_bytes > MITOS_AOT_MAX_BYTES - 16
		|| self.encoded_bytes > MITOS_AOT_MAX_BYTES - 16 - record.encoded_bytes)
	{
		self.failed = true;
		return;
	}
	self.u32((uint)tag);
	self.u32((uint)flags);
	self.u64((ulong)record.encoded_bytes);
	if (self.sizing)
	{
		self.encoded_bytes += record.encoded_bytes;
		return;
	}
	foreach (byte : record.bytes) self.u8(byte);
}

struct AotReader
{
	Allocator allocator;
	char[] bytes;
	usz cursor;
	bool failed;
	String diagnostic;
	usz* decode_budget;
}

fn void AotReader.fail(&self, String message)
{
	if (self.failed) return;
	self.failed = true;
	self.diagnostic = message;
}

fn bool AotReader.claim_bytes(&self, usz bytes)
{
	if (self.failed || !self.decode_budget) return false;
	if (bytes > *self.decode_budget)
	{
		self.fail("AOT cumulative decode budget exceeds 64 MiB");
		return false;
	}
	*self.decode_budget -= bytes;
	return true;
}

fn bool AotReader.count(
	&self,
	uint encoded,
	usz maximum,
	usz minimum_encoded_bytes,
	usz allocation_item_size
)
{
	if (self.failed || self.cursor > self.bytes.len) return false;
	usz count = (usz)encoded;
	usz remaining = self.bytes.len - self.cursor;
	if (count > maximum
		|| (minimum_encoded_bytes && count > remaining / minimum_encoded_bytes)
		|| (allocation_item_size && count > usz::max / allocation_item_size))
	{
		self.fail("AOT count exceeds production or record limits");
		return false;
	}
	return self.claim_bytes(count * allocation_item_size);
}

fn char AotReader.u8(&self)
{
	if (self.cursor >= self.bytes.len) { self.fail("truncated AOT payload"); return 0; }
	return self.bytes[self.cursor++];
}

fn uint AotReader.u32(&self)
{
	uint value = 0;
	for (uint shift = 0; shift < 32; shift += 8) value |= (uint)self.u8() << shift;
	return value;
}

fn ulong AotReader.u64(&self)
{
	ulong value = 0;
	for (uint shift = 0; shift < 64; shift += 8) value |= (ulong)self.u8() << shift;
	return value;
}

fn uint AotReader.enum_u32(&self, uint maximum, String diagnostic)
{
	uint value = self.u32();
	if (value <= maximum) return value;
	self.fail(diagnostic);
	return 0;
}

fn usz AotReader.usize(&self)
{
	ulong value = self.u64();
	if (value > (ulong)usz::max)
	{
		self.fail("AOT integer cannot be represented by this runtime");
		return 0;
	}
	return (usz)value;
}

fn sz AotReader.ssize(&self)
{
	ulong value = self.u64();
	if (value > (ulong)sz::max)
	{
		self.fail("AOT source position overflows this runtime");
		return 0;
	}
	return (sz)value;
}

fn bool AotReader.boolean(&self)
{
	uint value = self.u32();
	if (value > 1)
	{
		self.fail("AOT boolean domain is invalid");
		return false;
	}
	return value != 0;
}

fn bool AotReader.bounded_length(&self, ulong encoded, usz* length)
{
	if (self.failed || encoded > (ulong)usz::max)
	{
		self.fail("AOT record length overflows this runtime");
		return false;
	}
	usz converted = (usz)encoded;
	if (self.cursor > self.bytes.len || converted > self.bytes.len - self.cursor)
	{
		self.fail("AOT record extends beyond the artifact");
		return false;
	}
	*length = converted;
	return true;
}

fn String AotReader.string(&self, usz maximum = (usz)uint::max)
{
	uint length = self.u32();
	if (self.failed || (usz)length > self.bytes.len - self.cursor)
	{
		self.fail("AOT string extends beyond its bounded record");
		return { };
	}
	if ((usz)length > maximum)
	{
		self.fail("AOT string exceeds its production limit");
		return { };
	}
	if (!length) return { };
	if (!self.claim_bytes((usz)length + 1)) return { };
	String value = (String)self.bytes[self.cursor:length];
	self.cursor += length;
	return value.copy(self.allocator);
}

fn String AotReader.bounded_string(&self, usz maximum, String diagnostic)
{
	uint length = self.u32();
	if (self.failed || (usz)length > self.bytes.len - self.cursor)
	{
		self.fail("AOT string extends beyond its bounded record");
		return { };
	}
	if ((usz)length > maximum)
	{
		self.fail(diagnostic);
		return { };
	}
	if (!length) return { };
	if (!self.claim_bytes((usz)length + 1)) return { };
	String value = (String)self.bytes[self.cursor:length];
	self.cursor += length;
	return value.copy(self.allocator);
}

fn String AotReader.identifier(&self, bool allow_empty = false, bool allow_generated = false)
{
	uint length = self.u32();
	if (self.failed || (usz)length > self.bytes.len - self.cursor)
	{
		self.fail("AOT identifier extends beyond its bounded record");
		return { };
	}
	String value = (String)self.bytes[self.cursor:length];
	if ((!value.len && !allow_empty)
		|| (value.len && !mitos::source_identifier_is_valid(value)
			&& !(allow_generated && value == "$forEachIgnored")))
	{
		self.fail("AOT name is not a source identifier");
		return { };
	}
	if (!length) return { };
	if (!self.claim_bytes((usz)length + 1)) return { };
	self.cursor += length;
	return value.copy(self.allocator);
}

fn String AotReader.linkage_identifier(&self, bool allow_empty = false)
{
	uint length = self.u32();
	if (self.failed || (usz)length > self.bytes.len - self.cursor)
	{
		self.fail("AOT linkage name extends beyond its bounded record");
		return {};
	}
	String value = (String)self.bytes[self.cursor:length];
	if ((!value.len && !allow_empty)
		|| (value.len && !mitos::source_identifier_is_valid(value)
			&& !(mitos::source_linkage_owner(value).len
				&& mitos::source_identifier_is_valid(mitos::source_symbol_name(value)))))
	{
		self.fail("AOT name is neither a source identifier nor canonical module linkage");
		return {};
	}
	if (!length) return {};
	if (!self.claim_bytes((usz)length + 1)) return {};
	self.cursor += length;
	return value.copy(self.allocator);
}

fn mitos::MitosSpan aot_read_span(AotReader* reader)
{
	mitos::MitosSpan span = {
		.start = {
			.offset = reader.ssize(), .row = reader.ssize(), .column = reader.ssize(),
		},
		.end = {
			.offset = reader.ssize(), .row = reader.ssize(), .column = reader.ssize(),
		},
	};
	span.source_id = reader.u32();
	return span;
}

fn void aot_write_span(AotWriter* writer, mitos::MitosSpan span)
{
	writer.u64((ulong)span.start.offset); writer.u64((ulong)span.start.row); writer.u64((ulong)span.start.column);
	writer.u64((ulong)span.end.offset); writer.u64((ulong)span.end.row); writer.u64((ulong)span.end.column);
	writer.u32(span.source_id);
}

fn void aot_write_type_ids(AotWriter* writer, mitos::TypeId[] values)
{
	if (!writer.count(
		values.len, mitos::MITOS_DEFAULT_MAX_TYPES, mitos::TypeId::size
	)) return;
	foreach (value : values) writer.u32((uint)value);
}

fn mitos::TypeId[] aot_read_type_ids(AotReader* reader)
{
	uint count = reader.u32();
	if (!reader.count(count, mitos::MITOS_DEFAULT_MAX_TYPES, 4, mitos::TypeId::size)) return { };
	mitos::TypeId[] values = alloc::new_array(reader.allocator, mitos::TypeId, count);
	foreach (&value : values) *value = (mitos::TypeId)reader.u32();
	return values;
}

fn void aot_write_strings(AotWriter* writer, String[] values)
{
	if (!writer.count(values.len, mitos::MITOS_MAX_METHODS, String::size)) return;
	foreach (value : values) writer.string(value);
}

fn String[] aot_read_strings(AotReader* reader)
{
	uint count = reader.u32();
	if (!reader.count(count, mitos::MITOS_MAX_METHODS, 4, String::size)) return { };
	String[] values = alloc::new_array(reader.allocator, String, count);
	foreach (&value : values) *value = { };
	foreach (&value : values) *value = reader.string();
	return values;
}

fn String[] aot_read_identifiers(AotReader* reader, bool allow_generated = false)
{
	uint count = reader.u32();
	if (!reader.count(count, mitos::MITOS_MAX_METHODS, 4, String::size)) return { };
	String[] values = alloc::new_array(reader.allocator, String, count);
	foreach (&value : values) *value = { };
	foreach (&value : values) *value = reader.identifier(false, allow_generated);
	return values;
}

fn void aot_write_module_key(AotWriter* writer, mitos::ModuleKey* key)
{
	writer.string(key.canonical);
}

fn mitos::ModuleKey aot_read_module_key(AotReader* reader)
{
	return { .canonical = reader.string() };
}

fn void aot_write_symbol_key(AotWriter* writer, mitos::SymbolKey* key)
{
	aot_write_module_key(writer, &key.owner);
	writer.u32((uint)key.kind);
	writer.string(key.name);
	writer.u32(key.arity);
	writer.string(key.canonical_signature);
}

fn mitos::SymbolKey aot_read_symbol_key(AotReader* reader)
{
	mitos::ModuleKey owner = aot_read_module_key(reader);
	uint kind = reader.enum_u32(
		(uint)mitos::SymbolKind.SYMBOL_METHOD,
		"AOT symbol kind is invalid"
	);
	return {
		.owner = owner,
		.kind = (mitos::SymbolKind)kind,
		.name = reader.identifier(true),
		.arity = reader.u32(),
		.canonical_signature = reader.bounded_string(
			mitos::MITOS_MAX_TYPE_FORMAT_BYTES,
			"AOT canonical signature exceeds its rendering limit"
		),
	};
}

fn void aot_write_layout(AotWriter* writer, mitos::LayoutDescriptor* layout)
{
	writer.u32((uint)layout.kind);
	writer.u32((uint)layout.copy_policy);
	writer.u32(layout.sized ? 1 : 0);
	writer.u64(layout.size);
	writer.u64(layout.alignment);
	writer.u64(layout.stride);
	writer.u32((uint)layout.element_type);
	aot_write_symbol_key(writer, &layout.stable_key);
}

fn mitos::LayoutDescriptor aot_read_layout(AotReader* reader)
{
	uint kind = reader.enum_u32(
		(uint)mitos::LayoutKind.LAYOUT_CALLABLE,
		"AOT layout kind is invalid"
	);
	uint copy_policy = reader.enum_u32(
		(uint)mitos::CopyPolicy.COPY_BORROWED,
		"AOT copy policy is invalid"
	);
	return {
		.kind = (mitos::LayoutKind)kind,
		.copy_policy = (mitos::CopyPolicy)copy_policy,
		.sized = reader.boolean(),
		.size = reader.u64(),
		.alignment = reader.u64(),
		.stride = reader.u64(),
		.element_type = (mitos::TypeId)reader.u32(),
		.stable_key = aot_read_symbol_key(reader),
	};
}

fn void aot_write_effect_row(AotWriter* writer, mitos::ResolvedEffectRow* row)
{
	aot_write_effect_ids(writer, row.required);
	writer.u32(row.has_tail ? 1 : 0);
	if (row.has_tail) aot_write_symbol_key(writer, &row.tail);
}

fn mitos::ResolvedEffectRow aot_read_effect_row(AotReader* reader)
{
	mitos::ResolvedEffectRow row = {
		.required = aot_read_effect_ids(reader),
		.has_tail = reader.boolean(),
	};
	if (row.has_tail) row.tail = aot_read_symbol_key(reader);
	return row;
}

fn void aot_write_pattern(AotWriter* writer, mitos::MethodTypePattern* pattern, uint depth = 0)
{
	if (depth >= mitos::MITOS_MAX_TYPE_FORMAT_DEPTH) { writer.failed = true; return; }
	writer.u32((uint)pattern.kind);
	writer.string(pattern.name);
	writer.u32((uint)pattern.type_id);
	aot_write_span(writer, pattern.span);
	if (!writer.count(
		pattern.arguments.len,
		mitos::MITOS_MAX_METHOD_VARIABLES,
		mitos::MethodTypePattern::size
	)) return;
	foreach (&argument : pattern.arguments) aot_write_pattern(writer, argument, depth + 1);
}

fn mitos::MethodTypePattern aot_read_pattern(AotReader* reader, uint depth = 0)
{
	mitos::MethodTypePattern pattern = { };
	if (depth >= mitos::MITOS_MAX_TYPE_FORMAT_DEPTH)
	{
		reader.fail("AOT method pattern nesting is too deep");
		return pattern;
	}
	pattern.kind = (mitos::MethodTypePatternKind)reader.enum_u32(
		(uint)mitos::MethodTypePatternKind.METHOD_PATTERN_APPLICATION,
		"AOT method pattern kind is invalid"
	);
	pattern.name = reader.linkage_identifier(true);
	pattern.type_id = (mitos::TypeId)reader.u32();
	pattern.span = aot_read_span(reader);
	uint count = reader.u32();
	if (!reader.count(count, mitos::MITOS_MAX_METHOD_VARIABLES, 68, mitos::MethodTypePattern::size))
	{
		return pattern;
	}
	pattern.arguments = alloc::new_array(reader.allocator, mitos::MethodTypePattern, count);
	foreach (&argument : pattern.arguments) *argument = { };
	foreach (&argument : pattern.arguments) *argument = aot_read_pattern(reader, depth + 1);
	return pattern;
}

fn void aot_write_type_pattern(AotWriter* writer, mitos::TypePattern* pattern, uint depth = 0)
{
	if (depth >= mitos::MITOS_MAX_TYPE_FORMAT_DEPTH)
	{
		writer.failed = true;
		return;
	}
	writer.u32((uint)pattern.kind);
	writer.string(pattern.variable);
	writer.u32((uint)pattern.constructor);
	aot_write_span(writer, pattern.span);
	if (!writer.count(
		pattern.arguments.len,
		mitos::MITOS_MAX_METHOD_VARIABLES,
		mitos::TypePattern::size
	)) return;
	foreach (&argument : pattern.arguments)
	{
		aot_write_type_pattern(writer, argument, depth + 1);
	}
}

fn mitos::TypePattern aot_read_type_pattern(AotReader* reader, uint depth = 0)
{
	mitos::TypePattern pattern = { };
	if (depth >= mitos::MITOS_MAX_TYPE_FORMAT_DEPTH)
	{
		reader.fail("AOT type pattern nesting is too deep");
		return pattern;
	}
	pattern.kind = (mitos::TypePatternKind)reader.enum_u32(
		(uint)mitos::TypePatternKind.TYPE_PATTERN_APPLICATION,
		"AOT type pattern kind is invalid"
	);
	pattern.variable = reader.identifier(true);
	pattern.constructor = (mitos::TypeId)reader.u32();
	pattern.span = aot_read_span(reader);
	uint count = reader.u32();
	if (!reader.count(count, mitos::MITOS_MAX_METHOD_VARIABLES, 68, mitos::TypePattern::size))
	{
		return pattern;
	}
	pattern.arguments = alloc::new_array(reader.allocator, mitos::TypePattern, count);
	foreach (&argument : pattern.arguments) *argument = { };
	foreach (&argument : pattern.arguments)
	{
		*argument = aot_read_type_pattern(reader, depth + 1);
	}
	return pattern;
}

fn void aot_write_types(AotWriter* writer, mitos::DeltaProgram* program)
{
	aot_write_module_key(writer, &program.types.module_key);
	writer.u64(program.types.epoch);
	writer.u64((ulong)program.types.max_types);
	if (!writer.count(
		(usz)program.types.descriptors.len(),
		mitos::MITOS_DEFAULT_MAX_TYPES,
		mitos::TypeDescriptor::size
	)) return;
	foreach (&descriptor : program.types.descriptors)
	{
		aot_write_symbol_key(writer, &descriptor.key);
		aot_write_layout(writer, &descriptor.layout);
		writer.u32((uint)descriptor.id); writer.u32((uint)descriptor.kind); writer.string(descriptor.name);
		aot_write_strings(writer, descriptor.parameters);
		writer.u32((uint)descriptor.nominal_parent); writer.u32((uint)descriptor.constructor);
		aot_write_type_ids(writer, descriptor.arguments); writer.u64((ulong)descriptor.arity);
		aot_write_span(writer, descriptor.span);
		if (!writer.count(
			descriptor.fields.len,
			mitos::MITOS_MAX_TYPE_FIELDS,
			mitos::TypeFieldDescriptor::size
		)) return;
		foreach (&field : descriptor.fields)
		{
			writer.string(field.name); writer.string(field.type_pattern); writer.u32((uint)field.declared_type);
			aot_write_type_pattern(writer, &field.pattern);
			aot_write_span(writer, field.span);
		}
		aot_write_type_ids(writer, descriptor.function_parameters);
		writer.u32((uint)descriptor.function_result);
		aot_write_effect_row(writer, &descriptor.function_effects);
	}
}

fn void aot_read_types(AotReader* reader, mitos::DeltaProgram* program)
{
	program.types = {
		.allocator = reader.allocator,
		.module_key = aot_read_module_key(reader),
		.epoch = reader.u64(),
		.max_types = reader.usize(),
	};
	program.types.descriptors.init(reader.allocator);
	uint count = reader.u32();
	if (!count || !reader.count(count, mitos::MITOS_DEFAULT_MAX_TYPES, 84, mitos::TypeDescriptor::size))
	{
		reader.fail("AOT type registry count is invalid");
		return;
	}
	for (uint index = 0; index < count; index++)
	{
		mitos::TypeDescriptor descriptor = {
			.key = aot_read_symbol_key(reader),
			.layout = aot_read_layout(reader),
			.id = (mitos::TypeId)reader.u32(),
		};
		bool descriptor_owned = true;
		defer if (descriptor_owned) descriptor.deinit(reader.allocator);
		uint descriptor_kind = reader.enum_u32(
			(uint)mitos::TypeDescriptorKind.TYPE_DESCRIPTOR_FUNCTION_INSTANCE,
			"AOT type descriptor kind is invalid"
		);
		descriptor.kind = (mitos::TypeDescriptorKind)descriptor_kind;
		descriptor.name = reader.linkage_identifier();
		descriptor.parameters = aot_read_identifiers(reader);
		descriptor.nominal_parent = (mitos::TypeId)reader.u32();
		descriptor.constructor = (mitos::TypeId)reader.u32();
		descriptor.arguments = aot_read_type_ids(reader);
		descriptor.arity = reader.usize();
		descriptor.span = aot_read_span(reader);
		uint field_count = reader.u32();
		if (!reader.count(field_count, mitos::MITOS_MAX_TYPE_FIELDS, 64, mitos::TypeFieldDescriptor::size))
		{
			return;
		}
		descriptor.fields = alloc::new_array(reader.allocator, mitos::TypeFieldDescriptor, field_count);
		foreach (&field : descriptor.fields) *field = { };
		foreach (&field : descriptor.fields)
		{
			field.name = reader.identifier();
			field.type_pattern = reader.string();
			field.declared_type = (mitos::TypeId)reader.u32();
			field.pattern = aot_read_type_pattern(reader);
			field.span = aot_read_span(reader);
		}
		descriptor.function_parameters = aot_read_type_ids(reader);
		descriptor.function_result = (mitos::TypeId)reader.u32();
		descriptor.function_effects = aot_read_effect_row(reader);
		if (reader.failed) return;
		program.types.descriptors.push(descriptor);
		descriptor_owned = false;
	}
}

fn void aot_write_methods(AotWriter* writer, mitos::DeltaProgram* program)
{
	aot_write_module_key(writer, &program.methods.module_key);
	writer.u64((ulong)program.methods.max_generics); writer.u64((ulong)program.methods.max_methods);
	writer.u64((ulong)program.methods.method_count);
	if (!writer.count(
		(usz)program.methods.generics.len(),
		mitos::MITOS_MAX_GENERIC_FUNCTIONS,
		mitos::GenericFunction::size
	)) return;
	foreach (&generic : program.methods.generics)
	{
		aot_write_symbol_key(writer, &generic.key);
		aot_write_module_key(writer, &generic.owner);
		writer.string(generic.name); writer.u64((ulong)generic.arity); writer.u64(generic.epoch);
		if (!writer.count(
			(usz)generic.methods.len(),
			mitos::MITOS_MAX_METHODS,
			mitos::MethodDescriptor::size
		)) return;
		foreach (&method : generic.methods)
		{
			aot_write_symbol_key(writer, &method.key);
			aot_write_symbol_key(writer, &method.generic_key);
			aot_write_module_key(writer, &method.owner);
			writer.u64((ulong)method.function_index);
			if (!writer.count(
				method.parameters.len,
				mitos::MITOS_MAX_METHOD_VARIABLES,
				mitos::MethodTypePattern::size
			)) return;
			foreach (&parameter : method.parameters) aot_write_pattern(writer, parameter);
			aot_write_pattern(writer, &method.result); aot_write_strings(writer, method.type_variables);
			writer.u64((ulong)method.source_order); aot_write_span(writer, method.span);
		}
	}
}

fn void aot_deinit_generic(
	mitos::GenericFunction* generic,
	Allocator allocator
)
{
	generic.key.deinit(allocator);
	generic.owner.deinit(allocator);
	alloc::free(allocator, generic.name);
	foreach (&method : generic.methods) method.deinit(allocator);
	generic.methods.free();
	*generic = { };
}

fn void aot_read_methods(AotReader* reader, mitos::DeltaProgram* program)
{
	program.methods = {
		.allocator = reader.allocator,
		.module_key = aot_read_module_key(reader),
		.max_generics = reader.usize(), .max_methods = reader.usize(),
		.method_count = reader.usize(),
	};
	program.methods.generics.init(reader.allocator);
	uint generic_count = reader.u32();
	if (!reader.count(generic_count, mitos::MITOS_MAX_GENERIC_FUNCTIONS, 24, mitos::GenericFunction::size))
	{
		return;
	}
	for (uint generic_index = 0; generic_index < generic_count; generic_index++)
	{
		mitos::GenericFunction generic = {
			.key = aot_read_symbol_key(reader),
			.owner = aot_read_module_key(reader),
			.name = reader.linkage_identifier(), .arity = reader.usize(), .epoch = reader.u64(),
		};
		generic.methods.init(reader.allocator);
		bool generic_owned = true;
		defer if (generic_owned) aot_deinit_generic(&generic, reader.allocator);
		uint method_count = reader.u32();
		if (!reader.count(method_count, mitos::MITOS_MAX_METHODS, 136, mitos::MethodDescriptor::size))
		{
			return;
		}
		for (uint method_index = 0; method_index < method_count; method_index++)
		{
			mitos::MethodDescriptor method = {
				.key = aot_read_symbol_key(reader),
				.generic_key = aot_read_symbol_key(reader),
				.owner = aot_read_module_key(reader),
				.function_index = reader.usize(),
			};
			bool method_owned = true;
			defer if (method_owned) method.deinit(reader.allocator);
			uint parameter_count = reader.u32();
			if (!reader.count(
				parameter_count,
				mitos::MITOS_MAX_METHOD_VARIABLES,
				68,
				mitos::MethodTypePattern::size
			)) return;
			method.parameters = alloc::new_array(reader.allocator, mitos::MethodTypePattern, parameter_count);
			foreach (&parameter : method.parameters) *parameter = { };
			foreach (&parameter : method.parameters) *parameter = aot_read_pattern(reader);
			method.result = aot_read_pattern(reader);
			method.type_variables = aot_read_identifiers(reader);
			method.source_order = reader.usize();
			method.span = aot_read_span(reader);
			if (reader.failed) return;
			generic.methods.push(method);
			method_owned = false;
		}
		program.methods.generics.push(generic);
		generic_owned = false;
	}
}

fn void aot_write_constructors(AotWriter* writer, mitos::DeltaProgram* program)
{
	if (!writer.count(
		program.constructors.len,
		MITOS_AOT_MAX_CONSTRUCTORS,
		mitos::DeltaConstructorDescriptor::size
	)) return;
	foreach (&constructor : program.constructors)
	{
		aot_write_symbol_key(writer, &constructor.key);
		writer.u32(constructor.id); writer.string(constructor.name);
		writer.u32((uint)constructor.runtime_type); writer.u32((uint)constructor.type_constructor);
		aot_write_strings(writer, constructor.parameters);
		aot_write_strings(writer, constructor.fields); aot_write_type_ids(writer, constructor.field_types);
		if (!writer.count(
			constructor.field_patterns.len,
			mitos::MITOS_MAX_TYPE_FIELDS,
			mitos::TypePattern::size
		)) return;
		foreach (&pattern : constructor.field_patterns) aot_write_type_pattern(writer, pattern);
		aot_write_span(writer, constructor.span);
	}
}

fn void aot_read_constructors(AotReader* reader, mitos::DeltaProgram* program)
{
	uint count = reader.u32();
	if (!reader.count(count, MITOS_AOT_MAX_CONSTRUCTORS, 68, mitos::DeltaConstructorDescriptor::size))
	{
		return;
	}
	program.constructors = alloc::new_array(reader.allocator, mitos::DeltaConstructorDescriptor, count);
	foreach (&constructor : program.constructors) *constructor = { };
	foreach (&constructor : program.constructors)
	{
		constructor.key = aot_read_symbol_key(reader);
		constructor.id = reader.u32(); constructor.name = reader.linkage_identifier();
		constructor.runtime_type = (mitos::TypeId)reader.u32();
		constructor.type_constructor = (mitos::TypeId)reader.u32();
		constructor.parameters = aot_read_identifiers(reader);
		constructor.fields = aot_read_identifiers(reader);
		constructor.field_types = aot_read_type_ids(reader);
		uint pattern_count = reader.u32();
		if (!reader.count(
			pattern_count,
			mitos::MITOS_MAX_TYPE_FIELDS,
			68,
			mitos::TypePattern::size
		)) return;
		constructor.field_patterns = alloc::new_array(
			reader.allocator,
			mitos::TypePattern,
			pattern_count
		);
		foreach (&pattern : constructor.field_patterns) *pattern = { };
		foreach (&pattern : constructor.field_patterns)
		{
			*pattern = aot_read_type_pattern(reader);
		}
		constructor.span = aot_read_span(reader);
	}
}

fn void aot_write_primitives(AotWriter* writer, mitos::DeltaProgram* program)
{
	if (!writer.count(
		program.primitives.len,
		MITOS_AOT_MAX_PRIMITIVES,
		mitos::DeltaPrimitiveDescriptor::size
	)) return;
	foreach (&primitive : program.primitives)
	{
		aot_write_symbol_key(writer, &primitive.key);
		writer.u32(primitive.id); writer.u32((uint)primitive.operation); writer.string(primitive.name);
		writer.u64((ulong)primitive.arity); aot_write_type_ids(writer, primitive.parameters); writer.u32((uint)primitive.result);
	}
}

fn void aot_read_primitives(AotReader* reader, mitos::DeltaProgram* program)
{
	uint count = reader.u32();
	if (!reader.count(count, MITOS_AOT_MAX_PRIMITIVES, 28, mitos::DeltaPrimitiveDescriptor::size))
	{
		return;
	}
	program.primitives = alloc::new_array(reader.allocator, mitos::DeltaPrimitiveDescriptor, count);
	foreach (&primitive : program.primitives) *primitive = { };
	foreach (&primitive : program.primitives)
	{
		primitive.key = aot_read_symbol_key(reader);
		primitive.id = reader.u32();
		primitive.operation = (mitos::DeltaPrimitiveOp)reader.enum_u32(
			(uint)mitos::DeltaPrimitiveOp.DELTA_PRIMITIVE_GREATER_EQUAL,
			"AOT primitive operation is invalid"
		);
		primitive.name = reader.identifier(); primitive.arity = reader.usize();
		primitive.parameters = aot_read_type_ids(reader); primitive.result = (mitos::TypeId)reader.u32();
	}
}

fn void aot_write_spans(AotWriter* writer, mitos::DeltaProgram* program)
{
	if (!writer.count(
		program.spans.len,
		MITOS_AOT_MAX_SPANS,
		mitos::MitosSpan::size
	)) return;
	foreach (span : program.spans) aot_write_span(writer, span);
}

fn void aot_read_spans(AotReader* reader, mitos::DeltaProgram* program)
{
	uint count = reader.u32();
	if (!reader.count(count, MITOS_AOT_MAX_SPANS, 52, mitos::MitosSpan::size)) return;
	program.spans = alloc::new_array(reader.allocator, mitos::MitosSpan, count);
	foreach (&span : program.spans) *span = aot_read_span(reader);
}

fn void aot_write_effect_ids(AotWriter* writer, mitos::EffectId[] values)
{
	if (!writer.count(
		values.len,
		mitos::MITOS_MAX_EFFECT_INSTANCES,
		mitos::EffectId::size
	)) return;
	foreach (value : values) writer.u32((uint)value);
}

fn mitos::EffectId[] aot_read_effect_ids(AotReader* reader)
{
	uint count = reader.u32();
	if (!reader.count(count, mitos::MITOS_MAX_EFFECT_INSTANCES, 4, mitos::EffectId::size)) return { };
	mitos::EffectId[] values = alloc::new_array(reader.allocator, mitos::EffectId, count);
	foreach (&value : values) *value = (mitos::EffectId)reader.u32();
	return values;
}

fn void aot_write_effects(AotWriter* writer, mitos::DeltaProgram* program)
{
	writer.u32((uint)program.effects.next_effect_id); writer.u32((uint)program.effects.next_operation_id);
	writer.u64(program.effects.epoch);
	if (!writer.count(
		program.effects.effects.len,
		mitos::MITOS_MAX_EFFECTS,
		mitos::DeltaEffectDescriptor::size
	)) return;
	foreach (&effect : program.effects.effects)
	{
		aot_write_symbol_key(writer, &effect.key);
		writer.u32((uint)effect.id); writer.string(effect.name);
		aot_write_strings(writer, effect.parameters);
		if (!writer.count(
			effect.operations.len,
			mitos::MITOS_MAX_EFFECT_OPERATIONS,
			mitos::OperationId::size
		)) return;
		foreach (operation : effect.operations) writer.u32((uint)operation);
		writer.u32(effect.span);
	}
	if (!writer.count(
		program.effects.operations.len,
		MITOS_AOT_MAX_EFFECT_OPERATIONS,
		mitos::DeltaOperationDescriptor::size
	)) return;
	foreach (&operation : program.effects.operations)
	{
		aot_write_symbol_key(writer, &operation.key);
		writer.u32((uint)operation.id); writer.u32((uint)operation.effect); writer.string(operation.name);
		aot_write_strings(writer, operation.parameter_patterns);
		if (!writer.count(
			operation.parameter_types.len,
			mitos::MITOS_MAX_EFFECT_OPERATIONS,
			mitos::TypePattern::size
		)) return;
		foreach (&pattern : operation.parameter_types) aot_write_type_pattern(writer, pattern);
		writer.string(operation.result_pattern); aot_write_type_pattern(writer, &operation.result_type);
		writer.u32(operation.span); writer.u32((uint)operation.host_kind);
		writer.u32(operation.ordered ? 1 : 0); writer.u32(operation.multi ? 1 : 0);
	}
	if (!writer.count(
		program.effects.instances.len,
		mitos::MITOS_MAX_EFFECT_INSTANCES,
		mitos::DeltaEffectInstanceDescriptor::size
	)) return;
	foreach (&instance : program.effects.instances)
	{
		aot_write_symbol_key(writer, &instance.key);
		writer.u32((uint)instance.id); writer.u32((uint)instance.constructor);
		aot_write_type_ids(writer, instance.arguments);
	}
	if (!writer.count(
		program.effects.rows.len,
		mitos::MITOS_MAX_METHODS,
		mitos::DeltaEffectRowDescriptor::size
	)) return;
	foreach (&row : program.effects.rows)
	{
		aot_write_symbol_key(writer, &row.key);
		writer.u64((ulong)row.function_index); aot_write_effect_row(writer, &row.inferred);
		aot_write_effect_row(writer, &row.asserted);
		writer.u32(row.has_assertion ? 1 : 0); writer.u64(row.effect_epoch);
	}
}

fn void aot_read_effects(AotReader* reader, mitos::DeltaProgram* program)
{
	program.effects.next_effect_id = (mitos::EffectId)reader.u32();
	program.effects.next_operation_id = (mitos::OperationId)reader.u32();
	program.effects.epoch = reader.u64();
	uint effect_count = reader.u32();
	if (!reader.count(effect_count, mitos::MITOS_MAX_EFFECTS, 24, mitos::DeltaEffectDescriptor::size))
	{
		return;
	}
	program.effects.effects = alloc::new_array(reader.allocator, mitos::DeltaEffectDescriptor, effect_count);
	foreach (&effect : program.effects.effects) *effect = { };
	foreach (&effect : program.effects.effects)
	{
		effect.key = aot_read_symbol_key(reader);
		effect.id = (mitos::EffectId)reader.u32(); effect.name = reader.linkage_identifier();
		effect.parameters = aot_read_identifiers(reader);
		uint operation_count = reader.u32();
		if (!reader.count(
			operation_count,
			mitos::MITOS_MAX_EFFECT_OPERATIONS,
			4,
			mitos::OperationId::size
		)) return;
		effect.operations = alloc::new_array(reader.allocator, mitos::OperationId, operation_count);
		foreach (&operation : effect.operations) *operation = (mitos::OperationId)reader.u32();
		effect.span = reader.u32();
	}
	uint operation_count = reader.u32();
	if (!reader.count(
		operation_count,
		MITOS_AOT_MAX_EFFECT_OPERATIONS,
		40,
		mitos::DeltaOperationDescriptor::size
	)) return;
	program.effects.operations = alloc::new_array(reader.allocator, mitos::DeltaOperationDescriptor, operation_count);
	foreach (&operation : program.effects.operations) *operation = { };
	foreach (&operation : program.effects.operations)
	{
		operation.key = aot_read_symbol_key(reader);
		operation.id = (mitos::OperationId)reader.u32(); operation.effect = (mitos::EffectId)reader.u32();
		operation.name = reader.identifier(); operation.parameter_patterns = aot_read_strings(reader);
		uint pattern_count = reader.u32();
		if (!reader.count(
			pattern_count,
			mitos::MITOS_MAX_EFFECT_OPERATIONS,
			68,
			mitos::TypePattern::size
		)) return;
		operation.parameter_types = alloc::new_array(
			reader.allocator,
			mitos::TypePattern,
			pattern_count
		);
		foreach (&pattern : operation.parameter_types) *pattern = { };
		foreach (&pattern : operation.parameter_types) *pattern = aot_read_type_pattern(reader);
		operation.result_pattern = reader.string();
		operation.result_type = aot_read_type_pattern(reader);
		operation.span = reader.u32();
		operation.host_kind = (mitos::DeltaEffectHostKind)reader.enum_u32(
			(uint)mitos::DeltaEffectHostKind.DELTA_EFFECT_EXTERNAL,
			"AOT effect host kind is invalid"
		);
		operation.ordered = reader.boolean();
		operation.multi = reader.boolean();
	}
	uint instance_count = reader.u32();
	if (!reader.count(
		instance_count,
		mitos::MITOS_MAX_EFFECT_INSTANCES,
		12,
		mitos::DeltaEffectInstanceDescriptor::size
	)) return;
	program.effects.instances = alloc::new_array(
		reader.allocator, mitos::DeltaEffectInstanceDescriptor, instance_count
	);
	foreach (&instance : program.effects.instances) *instance = { };
	foreach (&instance : program.effects.instances)
	{
		instance.key = aot_read_symbol_key(reader);
		instance.id = (mitos::EffectId)reader.u32();
		instance.constructor = (mitos::EffectId)reader.u32();
		instance.arguments = aot_read_type_ids(reader);
	}
	uint row_count = reader.u32();
	if (!reader.count(row_count, mitos::MITOS_MAX_METHODS, 28, mitos::DeltaEffectRowDescriptor::size))
	{
		return;
	}
	program.effects.rows = alloc::new_array(reader.allocator, mitos::DeltaEffectRowDescriptor, row_count);
	foreach (&row : program.effects.rows) *row = { };
	foreach (&row : program.effects.rows)
	{
		row.key = aot_read_symbol_key(reader);
		row.function_index = reader.usize(); row.inferred = aot_read_effect_row(reader);
		row.asserted = aot_read_effect_row(reader);
		row.has_assertion = reader.boolean(); row.effect_epoch = reader.u64();
	}
}

fn void aot_write_source_modules(AotWriter* writer, mitos::DeltaProgram* program)
{
	if (program.source_names.len != program.source_modules.len)
	{
		writer.failed = true;
		return;
	}
	if (!writer.count(program.source_names.len, mitos::MITOS_MAX_SOURCE_MODULES,
		String::size + mitos::ModuleKey::size)) return;
	foreach (index, name : program.source_names)
	{
		writer.string(name, mitos::MITOS_MAX_SOURCE_PATH_BYTES);
		writer.string(program.source_modules[index].canonical, mitos::MITOS_MAX_SOURCE_PATH_BYTES);
	}
}

fn void aot_read_source_modules(AotReader* reader, mitos::DeltaProgram* program)
{
	uint count = reader.u32();
	if (!reader.count(count, mitos::MITOS_MAX_SOURCE_MODULES, 8,
		String::size + mitos::ModuleKey::size))
	{
		reader.fail("AOT source module table exceeds its bound");
		return;
	}
	program.source_names = alloc::new_array(reader.allocator, String, count);
	program.source_modules = alloc::new_array(reader.allocator, mitos::ModuleKey, count);
	foreach (&name : program.source_names) *name = {};
	foreach (&owner : program.source_modules) *owner = {};
	foreach (index, &name : program.source_names)
	{
		*name = reader.string(mitos::MITOS_MAX_SOURCE_PATH_BYTES);
		program.source_modules[index].canonical = reader.string(mitos::MITOS_MAX_SOURCE_PATH_BYTES);
	}
}

fn void aot_write_module(AotWriter* writer, mitos::DeltaProgram* program)
{
	aot_write_module_key(writer, &program.module_key);
}

fn void aot_read_module(AotReader* reader, mitos::DeltaProgram* program)
{
	program.module_key = aot_read_module_key(reader);
}

fn void aot_write_manifest(AotWriter* writer, mitos::DeltaProgram* program)
{
	writer.u32(program.schema.major);
	writer.u32(program.schema.minor);
	writer.u64((ulong)program.feature_manifest.required);
	writer.u64((ulong)program.feature_manifest.optional);
	uint last = (uint)mitos::DELTA_RECORD_LAST_KNOWN;
	if (!writer.count(
		(usz)last,
		MITOS_AOT_MAX_RECORDS,
		uint::size
	)) return;
	for (uint tag = (uint)mitos::DELTA_RECORD_MANIFEST;
		tag <= last; tag++)
	{
		writer.u32(tag);
	}
	if (!writer.count(0, MITOS_AOT_MAX_RECORDS, uint::size)) return;
}

fn uint[] aot_read_manifest_tags(AotReader* reader)
{
	uint count = reader.u32();
	if (!reader.count(count, MITOS_AOT_MAX_RECORDS, 4, uint::size)) return { };
	uint[] tags = alloc::new_array(reader.allocator, uint, count);
	uint previous = 0;
	foreach (&tag : tags)
	{
		*tag = reader.u32();
		if (!*tag || *tag <= previous)
		{
			reader.fail("AOT manifest record tags are not canonical");
			return tags;
		}
		previous = *tag;
	}
	return tags;
}

fn AotManifest aot_read_manifest(AotReader* reader)
{
	AotManifest manifest = {
		.schema = { .major = reader.u32(), .minor = reader.u32() },
		.features = {
			.required = (mitos::DeltaFeatureBits)reader.u64(),
			.optional = (mitos::DeltaFeatureBits)reader.u64(),
		},
	};
	manifest.required_records = aot_read_manifest_tags(reader);
	manifest.optional_records = aot_read_manifest_tags(reader);
	return manifest;
}

fn bool aot_known_record(uint tag)
{
	return tag >= (uint)mitos::DELTA_RECORD_MANIFEST
		&& tag <= (uint)mitos::DELTA_RECORD_LAST_KNOWN;
}

fn bool aot_manifest_record_flags(
	AotManifest* manifest,
	uint tag,
	mitos::DeltaRecordFlags* flags
)
{
	foreach (required : manifest.required_records)
	{
		if (required == tag)
		{
			*flags = mitos::DELTA_RECORD_REQUIRED;
			return true;
		}
	}
	foreach (optional : manifest.optional_records)
	{
		if (optional == tag)
		{
			*flags = mitos::DELTA_RECORD_OPTIONAL;
			return true;
		}
	}
	return false;
}

fn mitos::DeltaFeatureBits aot_record_prerequisites(uint tag)
{
	switch (tag)
	{
		case (uint)AOT_MANIFEST: return mitos::DELTA_FEATURE_TAGGED_RECORDS;
		case (uint)AOT_MODULE: return mitos::DELTA_FEATURE_IDENTITY_KEYS;
		case (uint)AOT_TYPES:
			return mitos::DELTA_FEATURE_IDENTITY_KEYS
				| mitos::DELTA_FEATURE_EFFECT_ROWS | mitos::DELTA_FEATURE_LAYOUTS;
		case (uint)AOT_METHODS:
			return mitos::DELTA_FEATURE_IDENTITY_KEYS | mitos::DELTA_FEATURE_EFFECT_ROWS;
		case (uint)AOT_CONSTRUCTORS:
		case (uint)AOT_PRIMITIVES:
		case (uint)AOT_EFFECTS:
			return mitos::DELTA_FEATURE_IDENTITY_KEYS;
		case (uint)AOT_SPANS: return (mitos::DeltaFeatureBits)0;
		case (uint)AOT_EXECUTABLE_NET: return mitos::DELTA_FEATURE_IDENTITY_KEYS | mitos::DELTA_FEATURE_EFFECT_ROWS;
		case (uint)AOT_SOURCE_MODULES: return (mitos::DeltaFeatureBits)0;
		default: return (mitos::DeltaFeatureBits)0;
	}
}

fn bool aot_manifest_is_supported(AotManifest* manifest)
{
	if (!manifest
		|| !mitos::delta_schema_is_supported(manifest.schema, manifest.features)
		|| (manifest.features.required & mitos::DELTA_CORE_REQUIRED_FEATURES)
			!= mitos::DELTA_CORE_REQUIRED_FEATURES
		|| manifest.required_records.len != (usz)mitos::DELTA_RECORD_LAST_KNOWN)
	{
		return false;
	}
	foreach (index, required : manifest.required_records)
	{
		if (required != (uint)index + 1) return false;
	}
	foreach (required : manifest.required_records)
	{
		if (!aot_known_record(required)) return false;
		mitos::DeltaFeatureBits prerequisites = aot_record_prerequisites(required);
		if (prerequisites & ~manifest.features.required) return false;
	}
	foreach (optional : manifest.optional_records)
	{
		foreach (required : manifest.required_records)
		{
			if (optional == required) return false;
		}
		if (aot_known_record(optional)) return false;
	}
	return true;
}

fn void aot_serialize_image(
	AotWriter* artifact,
	mitos::DeltaProgram* program,
	DeltaExecutableImage* image,
	Allocator allocator
)
{
	foreach (character : MITOS_AOT_MAGIC) artifact.u8(character);
	artifact.u32(mitos::DELTA_AOT_CONTAINER_MAJOR);
	artifact.u32(mitos::DELTA_AOT_CONTAINER_MINOR);
	artifact.u32(MITOS_AOT_HEADER_LENGTH);
	artifact.u64(0);

	AotWriter record;
	record.init(allocator, artifact.decode_budget, artifact.sizing);
	defer record.deinit();
	aot_write_manifest(&record, program);
	artifact.record(AOT_MANIFEST, mitos::DELTA_RECORD_REQUIRED, &record);
	if (artifact.failed) return;
	record.deinit();
	record.init(allocator, artifact.decode_budget, artifact.sizing);
	aot_write_module(&record, program);
	artifact.record(AOT_MODULE, mitos::DELTA_RECORD_REQUIRED, &record);
	if (artifact.failed) return;
	record.deinit();
	record.init(allocator, artifact.decode_budget, artifact.sizing);
	aot_write_types(&record, program);
	artifact.record(AOT_TYPES, mitos::DELTA_RECORD_REQUIRED, &record);
	if (artifact.failed) return;
	record.deinit();
	record.init(allocator, artifact.decode_budget, artifact.sizing);
	aot_write_methods(&record, program);
	artifact.record(AOT_METHODS, mitos::DELTA_RECORD_REQUIRED, &record);
	if (artifact.failed) return;
	record.deinit();
	record.init(allocator, artifact.decode_budget, artifact.sizing);
	aot_write_constructors(&record, program);
	artifact.record(AOT_CONSTRUCTORS, mitos::DELTA_RECORD_REQUIRED, &record);
	if (artifact.failed) return;
	record.deinit();
	record.init(allocator, artifact.decode_budget, artifact.sizing);
	aot_write_primitives(&record, program);
	artifact.record(AOT_PRIMITIVES, mitos::DELTA_RECORD_REQUIRED, &record);
	if (artifact.failed) return;
	record.deinit();
	record.init(allocator, artifact.decode_budget, artifact.sizing);
	aot_write_spans(&record, program);
	artifact.record(AOT_SPANS, mitos::DELTA_RECORD_REQUIRED, &record);
	if (artifact.failed) return;
	record.deinit();
	record.init(allocator, artifact.decode_budget, artifact.sizing);
	aot_write_effects(&record, program);
	artifact.record(AOT_EFFECTS, mitos::DELTA_RECORD_REQUIRED, &record);
	if (artifact.failed) return;
	record.deinit();
	record.init(allocator, artifact.decode_budget, artifact.sizing);
	aot_write_source_modules(&record, program);
	artifact.record(AOT_SOURCE_MODULES, mitos::DELTA_RECORD_REQUIRED, &record);
	if (artifact.failed) return;
	record.deinit();
	record.init(allocator, artifact.decode_budget, artifact.sizing);
	aot_write_executable_net_image(&record, image);
	artifact.record(AOT_EXECUTABLE_NET, mitos::DELTA_RECORD_REQUIRED, &record);
	artifact.patch_u64(20, (ulong)artifact.encoded_bytes);
}

// Borrows immutable metadata and image only for this call. Neither source IR
// nor parsed bodies need remain alive. Publication is an atomic rename after
// bounded encoding and validation; the returned strings belong to allocator.
fn MitosAotResult write_mitos_aot(
	mitos::DeltaProgram* metadata,
	DeltaExecutableImage* image,
	String path,
	Allocator allocator = mem
)
{
	if (!metadata || !image || !image.entry_initialized || !allocator)
	{
		return aot_error(allocator, "AOT requires valid metadata and an executable Delta-net image");
	}

	usz preflight_budget = MITOS_AOT_MAX_DECODE_BYTES;
	AotWriter preflight;
	preflight.init(allocator, &preflight_budget, true);
	defer preflight.deinit();
	aot_serialize_image(&preflight, metadata, image, allocator);
	if (preflight.failed
		|| preflight.encoded_bytes < MITOS_AOT_HEADER_LENGTH
		|| preflight.encoded_bytes > MITOS_AOT_MAX_BYTES)
	{
		return aot_error(
			allocator,
			"AOT program exceeds its cardinality, string, or cumulative byte limits"
		);
	}
	if (!validate_aot_metadata(metadata) || !validate_aot_executable_image(image, metadata))
	{
		return aot_error(allocator, "AOT requires valid metadata and an executable Delta-net image");
	}

	usz decode_budget = MITOS_AOT_MAX_DECODE_BYTES;
	AotWriter artifact;
	artifact.init(allocator, &decode_budget);
	defer artifact.deinit();
	aot_serialize_image(&artifact, metadata, image, allocator);
	if (artifact.failed || artifact.encoded_bytes != preflight.encoded_bytes
		|| decode_budget != preflight_budget
		|| artifact.bytes.size != (sz)artifact.encoded_bytes)
	{
		return aot_error(allocator, "AOT writer length accounting failed");
	}

	DString temporary; temporary.init(allocator); defer temporary.free();
	temporary.append_string(path);
	temporary.append_string(".tmp.XXXXXX");
	ZString temporary_path = temporary.copy_zstr(allocator);
	defer alloc::free(allocator, temporary_path);
	int descriptor = mitos_aot_mkstemp(temporary_path);
	if (descriptor < 0)
	{
		return aot_error(allocator, "unable to create temporary AOT artifact");
	}
	bool temporary_exists = true;
	defer if (temporary_exists) (void)libc::remove(temporary_path);
	CFile stream = libc::fdopen(descriptor, "wb");
	if (!stream)
	{
		(void)libc::close(descriptor);
		return aot_error(allocator, "unable to open temporary AOT artifact");
	}
	char[] bytes = artifact.bytes.array_view();
	usz written = 0;
	while (written < bytes.len)
	{
		usz count = libc::fwrite(bytes[written..].ptr, 1u, bytes.len - written, stream);
		if (!count)
		{
			(void)libc::fclose(stream);
			return aot_error(allocator, "unable to write temporary AOT artifact");
		}
		written += count;
	}
	if (libc::fclose(stream) != 0)
	{
		return aot_error(allocator, "unable to finish temporary AOT artifact");
	}
	if (libc::rename(temporary_path, path.zstr_tcopy()) != 0)
	{
		return aot_error(allocator, "unable to atomically replace AOT artifact");
	}
	temporary_exists = false;
	return { .status = COMPLETE, .allocator = allocator };
}

fn bool aot_valid_type(mitos::DeltaProgram* program, mitos::TypeId type_id)
{
	return type_id != mitos::TYPE_ID_INVALID
		&& (usz)type_id <= (usz)program.types.descriptors.len();
}

fn mitos::DeltaEffectDescriptor* aot_effect_descriptor(
	mitos::DeltaProgram* program,
	mitos::EffectId effect_id
)
{
	if (!effect_id || (usz)effect_id > program.effects.effects.len) return null;
	mitos::DeltaEffectDescriptor* effect = &program.effects.effects[(usz)effect_id - 1];
	return effect.id == effect_id ? effect : null;
}

fn mitos::DeltaEffectInstanceDescriptor* aot_effect_instance(
	mitos::DeltaProgram* program,
	mitos::EffectId effect_id
)
{
	if ((usz)effect_id <= program.effects.effects.len) return null;
	usz index = (usz)effect_id - program.effects.effects.len - 1;
	if (index >= program.effects.instances.len) return null;
	mitos::DeltaEffectInstanceDescriptor* instance = &program.effects.instances[index];
	return instance.id == effect_id ? instance : null;
}

fn mitos::DeltaOperationDescriptor* aot_operation_descriptor(
	mitos::DeltaProgram* program,
	mitos::OperationId operation_id
)
{
	if (!operation_id || (usz)operation_id > program.effects.operations.len) return null;
	mitos::DeltaOperationDescriptor* operation =
		&program.effects.operations[(usz)operation_id - 1];
	return operation.id == operation_id ? operation : null;
}

fn bool aot_valid_effect_id(mitos::DeltaProgram* program, mitos::EffectId effect_id)
{
	return aot_effect_descriptor(program, effect_id) != null
		|| aot_effect_instance(program, effect_id) != null;
}
fn mitos::SymbolKey* aot_effect_key(
	mitos::DeltaProgram* program,
	mitos::EffectId effect_id
)
{
	mitos::DeltaEffectDescriptor* descriptor = aot_effect_descriptor(
		program, effect_id
	);
	if (descriptor) return &descriptor.key;
	mitos::DeltaEffectInstanceDescriptor* instance = aot_effect_instance(
		program, effect_id
	);
	return instance ? &instance.key : null;
}


fn bool aot_valid_span(mitos::MitosSpan span, usz source_count)
{
	if (span.source_id > source_count) return false;
	if (span.start.offset < 0 || span.start.row < 0 || span.start.column < 0
		|| span.end.offset < 0 || span.end.row < 0 || span.end.column < 0
		|| span.start.offset > span.end.offset || span.start.row > span.end.row)
	{
		return false;
	}
	return span.start.row != span.end.row
		|| span.start.column <= span.end.column;
}

fn bool aot_valid_type_pattern(
	mitos::DeltaProgram* program,
	mitos::TypePattern* pattern,
	uint depth = 0
)
{
	if (depth >= mitos::MITOS_MAX_TYPE_FORMAT_DEPTH || !aot_valid_span(pattern.span, program.source_names.len)
		|| (uint)pattern.kind > (uint)mitos::TypePatternKind.TYPE_PATTERN_APPLICATION)
	{
		return false;
	}
	switch (pattern.kind)
	{
		case TYPE_PATTERN_ANY:
			return !pattern.variable.len
				&& pattern.constructor == mitos::TYPE_ID_ANY
				&& !pattern.arguments.len;
		case TYPE_PATTERN_VARIABLE:
			return mitos::source_identifier_is_valid(pattern.variable)
				&& !pattern.constructor && !pattern.arguments.len;
		case TYPE_PATTERN_EXACT:
			mitos::TypeDescriptor* exact = mitos::type_descriptor(
				&program.types, pattern.constructor
			);
			return !pattern.variable.len && exact
				&& pattern.constructor != mitos::TYPE_ID_ANY
				&& exact.kind != mitos::TypeDescriptorKind.TYPE_DESCRIPTOR_INSTANCE
				&& exact.kind
					!= mitos::TypeDescriptorKind.TYPE_DESCRIPTOR_FUNCTION_INSTANCE
				&& !exact.arity && !pattern.arguments.len;
		case TYPE_PATTERN_APPLICATION:
			mitos::TypeDescriptor* application = mitos::type_descriptor(
				&program.types, pattern.constructor
			);
			if (pattern.variable.len || !application
				|| application.arity != pattern.arguments.len) return false;
			foreach (&argument : pattern.arguments)
			{
				if (!aot_valid_type_pattern(program, argument, depth + 1)) return false;
			}
			return true;
	}

}

fn bool aot_source_modules_are_valid(mitos::DeltaProgram* program)
{
	bool required = (bool)(program.feature_manifest.required & mitos::DELTA_FEATURE_SOURCE_MODULES);
	if (program.source_names.len != program.source_modules.len
		|| program.source_names.len > mitos::MITOS_MAX_SOURCE_MODULES
		|| required != (program.source_names.len != 0)) return false;
	if (!required) return true;
	if (!mitos::module_key_equal(&program.source_modules[0], &program.module_key)) return false;
	String prefix = "mitos:source:";
	foreach (index, name : program.source_names)
	{
		if (!name.len || name.len > mitos::MITOS_MAX_SOURCE_PATH_BYTES) return false;
		foreach (byte : name) if (!byte) return false;
		String owner = program.source_modules[index].canonical;
		if (!owner.len || owner.len > mitos::MITOS_MAX_SOURCE_PATH_BYTES) return false;
		foreach (byte : owner) if (!byte) return false;
		if (index && (owner.len <= prefix.len || owner[:prefix.len] != prefix
			|| !mitos::source_identifier_is_valid(owner[prefix.len..]))) return false;
		for (usz previous = 0; previous < (usz)index; previous++)
		{
			if (program.source_names[previous] == name
				|| program.source_modules[previous].canonical == owner) return false;
		}
	}
	return true;
}

fn bool aot_valid_key(mitos::DeltaProgram* program, mitos::SymbolKey* key)
{
	if (!program || !mitos::symbol_key_is_canonical(key)
		|| !mitos::source_identifier_is_valid(key.name)
		|| key.canonical_signature.len > mitos::MITOS_MAX_TYPE_FORMAT_BYTES)
	{
		return false;
	}
	return mitos::source_module_is_known(&key.owner, &program.module_key, program.source_modules);
}

fn bool aot_valid_effect_row(
	mitos::DeltaProgram* program,
	mitos::ResolvedEffectRow* row
)
{
	if (!mitos::resolved_effect_row_is_canonical(row)) return false;
	foreach (effect : row.required)
	{
		if (!aot_valid_effect_id(program, effect)) return false;
	}
	return !row.has_tail
		|| (row.tail.kind == mitos::SymbolKind.SYMBOL_EFFECT_ROW_TAIL
			&& aot_valid_key(program, &row.tail));
}

fn bool aot_valid_method_pattern(
	mitos::DeltaProgram* program,
	mitos::MethodTypePattern* pattern,
	uint depth = 0
)
{
	if (!pattern || depth >= mitos::MITOS_MAX_TYPE_FORMAT_DEPTH
		|| !aot_valid_span(pattern.span, program.source_names.len)
		|| (uint)pattern.kind
			> (uint)mitos::MethodTypePatternKind.METHOD_PATTERN_APPLICATION)
	{
		return false;
	}
	switch (pattern.kind)
	{
		case METHOD_PATTERN_ANY:
			return !pattern.name.len
				&& pattern.type_id == mitos::TYPE_ID_ANY
				&& !pattern.arguments.len;
		case METHOD_PATTERN_EXACT:
			mitos::TypeDescriptor* exact = mitos::type_descriptor(
				&program.types, pattern.type_id
			);
			return !pattern.name.len && exact
				&& pattern.type_id != mitos::TYPE_ID_ANY
				&& exact.kind != mitos::TypeDescriptorKind.TYPE_DESCRIPTOR_INSTANCE
				&& exact.kind
					!= mitos::TypeDescriptorKind.TYPE_DESCRIPTOR_FUNCTION_INSTANCE
				&& !exact.arity && !pattern.arguments.len;
		case METHOD_PATTERN_VARIABLE:
			return pattern.name.len == 1
				&& pattern.name[0] >= 'A' && pattern.name[0] <= 'Z'
				&& !pattern.type_id && !pattern.arguments.len;
		case METHOD_PATTERN_APPLICATION:
			mitos::TypeDescriptor* application = mitos::type_descriptor(
				&program.types, pattern.type_id
			);
			if (pattern.name.len || !application
				|| application.arity != pattern.arguments.len
				|| !pattern.arguments.len)
			{
				return false;
			}
			foreach (&argument : pattern.arguments)
			{
				if (!aot_valid_method_pattern(program, argument, depth + 1)) return false;
			}
			return true;
	}
}

fn int aot_compare_strings(String left, String right)
{
	usz common = left.len < right.len ? left.len : right.len;
	for (usz index = 0; index < common; index++)
	{
		uint left_character = (uint)left[index];
		uint right_character = (uint)right[index];
		if (left_character < right_character) return -1;
		if (left_character > right_character) return 1;
	}
	if (left.len < right.len) return -1;
	if (left.len > right.len) return 1;
	return 0;
}

fn int aot_compare_keys(mitos::SymbolKey* left, mitos::SymbolKey* right)
{
	int order = aot_compare_strings(left.owner.canonical, right.owner.canonical);
	if (order) return order;
	if ((uint)left.kind < (uint)right.kind) return -1;
	if ((uint)left.kind > (uint)right.kind) return 1;
	order = aot_compare_strings(left.name, right.name);
	if (order) return order;
	if (left.arity < right.arity) return -1;
	if (left.arity > right.arity) return 1;
	return aot_compare_strings(left.canonical_signature, right.canonical_signature);
}

fn void aot_sort_keys(
	mitos::SymbolKey*[] keys,
	mitos::SymbolKey*[] scratch,
	usz begin,
	usz end
)
{
	if (end - begin < 2) return;
	usz middle = begin + (end - begin) / 2;
	aot_sort_keys(keys, scratch, begin, middle);
	aot_sort_keys(keys, scratch, middle, end);
	usz left = begin;
	usz right = middle;
	usz output = begin;
	while (left < middle || right < end)
	{
		if (right >= end
			|| (left < middle && aot_compare_keys(keys[left], keys[right]) <= 0))
		{
			scratch[output++] = keys[left++];
		}
		else
		{
			scratch[output++] = keys[right++];
		}
	}
	for (usz index = begin; index < end; index++) keys[index] = scratch[index];
}

fn bool aot_keys_are_unique(
	mitos::SymbolKey*[] keys,
	Allocator allocator
)
{
	if (keys.len < 2) return true;
	mitos::SymbolKey*[] scratch = alloc::new_array(
		allocator, mitos::SymbolKey*, (sz)keys.len
	);
	defer alloc::free(allocator, scratch);
	aot_sort_keys(keys, scratch, 0, keys.len);
	for (usz index = 1; index < keys.len; index++)
	{
		if (mitos::symbol_key_equal(keys[index - 1], keys[index])) return false;
	}
	return true;
}

struct AotSignatureRenderer
{
	DString* output;
	usz length;
}

fn bool aot_signature_append(
	AotSignatureRenderer* renderer,
	String text
)
{
	if (!renderer || renderer.length > mitos::MITOS_MAX_TYPE_FORMAT_BYTES
		|| text.len > mitos::MITOS_MAX_TYPE_FORMAT_BYTES - renderer.length)
	{
		return false;
	}
	renderer.length += text.len;
	if (renderer.output) renderer.output.append_string(text);
	return true;
}

fn bool aot_signature_append_char(
	AotSignatureRenderer* renderer,
	char character
)
{
	if (!renderer
		|| renderer.length >= mitos::MITOS_MAX_TYPE_FORMAT_BYTES) return false;
	renderer.length++;
	if (renderer.output) renderer.output.append_char(character);
	return true;
}

fn bool aot_signature_append_escaped(
	AotSignatureRenderer* renderer,
	String component
)
{
	foreach (character : component)
	{
		if ((character == '\\' || character == '|' || character == ';'
				|| character == '!' || character == ',')
			&& !aot_signature_append_char(renderer, '\\')) return false;
		if (!aot_signature_append_char(renderer, character)) return false;
	}
	return true;
}

fn bool aot_signature_append_number(
	AotSignatureRenderer* renderer,
	long value
)
{
	char[32] buffer;
	return aot_signature_append(
		renderer, (String)io::bprintf(&buffer, "%d", value)!!
	);
}

fn bool aot_signature_append_length_prefixed(
	AotSignatureRenderer* renderer,
	String component
)
{
	return aot_signature_append_number(renderer, (long)component.len)
		&& aot_signature_append_char(renderer, ':')
		&& aot_signature_append(renderer, component);
}

fn bool aot_render_type_key(
	AotSignatureRenderer* renderer,
	mitos::SymbolKey* key
)
{
	return key
		&& aot_signature_append_escaped(renderer, key.owner.canonical)
		&& aot_signature_append_char(renderer, '|')
		&& aot_signature_append_escaped(renderer, key.name)
		&& aot_signature_append_char(renderer, '|')
		&& aot_signature_append_number(renderer, (long)key.arity)
		&& aot_signature_append_char(renderer, '|')
		&& aot_signature_append_escaped(renderer, key.canonical_signature);
}

fn bool aot_render_type_tuple_signature(
	mitos::DeltaProgram* program,
	mitos::TypeId[] types,
	AotSignatureRenderer* renderer
)
{
	foreach (index, type_id : types)
	{
		mitos::TypeDescriptor* descriptor = mitos::type_descriptor(
			&program.types, type_id
		);
		if (!descriptor || (index
				&& !aot_signature_append_char(renderer, ';'))
			|| !aot_render_type_key(renderer, &descriptor.key))
		{
			return false;
		}
	}
	return true;
}

fn bool aot_type_tuple_key_is_coherent(
	mitos::DeltaProgram* program,
	mitos::TypeId[] types,
	String persisted
)
{
	AotSignatureRenderer sizing = { };
	if (!aot_render_type_tuple_signature(program, types, &sizing)
		|| sizing.length != persisted.len) return false;
	DString output;
	output.init(program.allocator);
	defer output.free();
	AotSignatureRenderer rendering = { .output = &output };
	return aot_render_type_tuple_signature(program, types, &rendering)
		&& rendering.length == sizing.length
		&& output.str_view() == persisted;
}

fn bool aot_type_tuple_key_signature(
	mitos::DeltaProgram* program,
	mitos::TypeId[] types,
	String* result
)
{
	AotSignatureRenderer sizing = { };
	if (!aot_render_type_tuple_signature(program, types, &sizing)) return false;
	DString output;
	output.init(program.allocator);
	defer output.free();
	AotSignatureRenderer rendering = { .output = &output };
	if (!aot_render_type_tuple_signature(program, types, &rendering)
		|| rendering.length != sizing.length) return false;
	*result = output.copy_str(program.allocator);
	return true;
}

fn bool aot_render_full_key_identity(
	AotSignatureRenderer* renderer,
	mitos::SymbolKey* key
)
{
	return key
		&& aot_signature_append_length_prefixed(renderer, key.owner.canonical)
		&& aot_signature_append_char(renderer, '/')
		&& aot_signature_append_number(renderer, (long)key.kind)
		&& aot_signature_append_char(renderer, '/')
		&& aot_signature_append_length_prefixed(renderer, key.name)
		&& aot_signature_append_char(renderer, '/')
		&& aot_signature_append_number(renderer, (long)key.arity)
		&& aot_signature_append_char(renderer, '/')
		&& aot_signature_append_length_prefixed(
			renderer, key.canonical_signature
		);
}

fn bool aot_full_key_identity_is_equal(
	mitos::SymbolKey* key,
	String persisted,
	Allocator allocator
)
{
	AotSignatureRenderer sizing = { };
	if (!aot_render_full_key_identity(&sizing, key)
		|| sizing.length != persisted.len) return false;
	DString output;
	output.init(allocator);
	defer output.free();
	AotSignatureRenderer rendering = { .output = &output };
	return aot_render_full_key_identity(&rendering, key)
		&& rendering.length == sizing.length
		&& output.str_view() == persisted;
}

fn bool aot_render_function_type_signature(
	mitos::DeltaProgram* program,
	mitos::TypeDescriptor* descriptor,
	mitos::SymbolKey*[] effect_keys,
	AotSignatureRenderer* renderer
)
{
	foreach (index, parameter : descriptor.function_parameters)
	{
		mitos::TypeDescriptor* type = mitos::type_descriptor(
			&program.types, parameter
		);
		if (!type || (index && !aot_signature_append_char(renderer, ';'))
			|| !aot_render_type_key(renderer, &type.key)) return false;
	}
	mitos::TypeDescriptor* result = mitos::type_descriptor(
		&program.types, descriptor.function_result
	);
	if (!result
		|| (descriptor.function_parameters.len
			&& !aot_signature_append_char(renderer, ';'))
		|| !aot_render_type_key(renderer, &result.key)
		|| !aot_signature_append_char(renderer, '!')) return false;
	foreach (index, key : effect_keys)
	{
		if ((index && !aot_signature_append_char(renderer, ','))
			|| !aot_render_full_key_identity(renderer, key)) return false;
	}
	if (descriptor.function_effects.has_tail)
	{
		return aot_signature_append(renderer, "|tail:")
			&& aot_render_full_key_identity(
				renderer, &descriptor.function_effects.tail
			);
	}
	return true;
}

fn bool aot_function_type_key_is_coherent(
	mitos::DeltaProgram* program,
	mitos::TypeDescriptor* descriptor
)
{
	mitos::SymbolKey*[] effect_keys = alloc::new_array(
		program.allocator,
		mitos::SymbolKey*,
		descriptor.function_effects.required.len
	);
	defer alloc::free(program.allocator, effect_keys);
	foreach (index, effect : descriptor.function_effects.required)
	{
		effect_keys[index] = aot_effect_key(program, effect);
		if (!effect_keys[index]) return false;
	}
	if (effect_keys.len > 1)
	{
		mitos::SymbolKey*[] scratch = alloc::new_array(
			program.allocator, mitos::SymbolKey*, (sz)effect_keys.len
		);
		defer alloc::free(program.allocator, scratch);
		aot_sort_keys(effect_keys, scratch, 0, effect_keys.len);
	}
	AotSignatureRenderer sizing = { };
	if (!aot_render_function_type_signature(
			program, descriptor, effect_keys, &sizing
		) || sizing.length != descriptor.key.canonical_signature.len)
	{
		return false;
	}
	DString output;
	output.init(program.allocator);
	defer output.free();
	AotSignatureRenderer rendering = { .output = &output };
	return aot_render_function_type_signature(
		program, descriptor, effect_keys, &rendering
	) && rendering.length == sizing.length
		&& output.str_view() == descriptor.key.canonical_signature;
}

fn usz aot_method_variable_ordinal(
	String[] variables,
	usz count,
	String name
)
{
	foreach (index, variable : variables[:(sz)count])
	{
		if (variable == name) return (usz)index;
	}
	return usz::max;
}

fn bool aot_collect_method_variables(
	mitos::MethodTypePattern* pattern,
	String[] variables,
	usz* count,
	bool allow_new,
	uint depth = 0
)
{
	if (!pattern || !count || depth >= mitos::MITOS_MAX_TYPE_FORMAT_DEPTH)
	{
		return false;
	}
	if (pattern.kind == mitos::MethodTypePatternKind.METHOD_PATTERN_VARIABLE)
	{
		if (aot_method_variable_ordinal(variables, *count, pattern.name)
			!= usz::max) return true;
		if (!allow_new || *count >= variables.len) return false;
		variables[*count] = pattern.name;
		(*count)++;
		return true;
	}
	foreach (&argument : pattern.arguments)
	{
		if (!aot_collect_method_variables(
			argument, variables, count, allow_new, depth + 1
		)) return false;
	}
	return true;
}

fn bool aot_render_method_pattern(
	mitos::DeltaProgram* program,
	AotSignatureRenderer* renderer,
	mitos::MethodTypePattern* pattern,
	String[] variables,
	usz variable_count,
	uint depth = 0
)
{
	if (!pattern || depth >= mitos::MITOS_MAX_TYPE_FORMAT_DEPTH) return false;
	switch (pattern.kind)
	{
		case METHOD_PATTERN_ANY:
			return aot_signature_append_char(renderer, '*');
		case METHOD_PATTERN_VARIABLE:
			usz ordinal = aot_method_variable_ordinal(
				variables, variable_count, pattern.name
			);
			return ordinal != usz::max
				&& aot_signature_append_char(renderer, '$')
				&& aot_signature_append_number(renderer, (long)ordinal);
		case METHOD_PATTERN_EXACT:
			mitos::TypeDescriptor* exact = mitos::type_descriptor(
				&program.types, pattern.type_id
			);
			return exact
				&& aot_signature_append_char(renderer, '=')
				&& aot_signature_append_length_prefixed(
					renderer, exact.key.owner.canonical
				)
				&& aot_signature_append_length_prefixed(
					renderer, exact.key.name
				)
				&& aot_signature_append_length_prefixed(
					renderer, exact.key.canonical_signature
				);
		case METHOD_PATTERN_APPLICATION:
			mitos::TypeDescriptor* application = mitos::type_descriptor(
				&program.types, pattern.type_id
			);
			if (!application
				|| !aot_signature_append_char(renderer, '@')
				|| !aot_signature_append_length_prefixed(
					renderer, application.key.owner.canonical
				)
				|| !aot_signature_append_length_prefixed(
					renderer, application.key.name
				)
				|| !aot_signature_append_length_prefixed(
					renderer, application.key.canonical_signature
				)
				|| !aot_signature_append_char(renderer, '[')) return false;
			foreach (&argument : pattern.arguments)
			{
				if (!aot_render_method_pattern(
						program, renderer, argument, variables,
						variable_count, depth + 1
					)
					|| !aot_signature_append_char(renderer, ';'))
				{
					return false;
				}
			}
			return aot_signature_append_char(renderer, ']');
	}
}

fn bool aot_render_method_signature(
	mitos::DeltaProgram* program,
	AotSignatureRenderer* renderer,
	mitos::MethodTypePattern[] parameters,
	String[] variables,
	usz variable_count
)
{
	if (!aot_signature_append_char(renderer, '(')) return false;
	foreach (index, &parameter : parameters)
	{
		if ((index && !aot_signature_append_char(renderer, ','))
			|| !aot_render_method_pattern(
				program, renderer, parameter, variables, variable_count
			)) return false;
	}
	return aot_signature_append_char(renderer, ')');
}

fn bool aot_method_pattern_equal(
	mitos::MethodTypePattern* left,
	mitos::MethodTypePattern* right,
	uint depth = 0
)
{
	if (!left || !right || depth >= mitos::MITOS_MAX_TYPE_FORMAT_DEPTH
		|| left.kind != right.kind || left.name != right.name
		|| left.type_id != right.type_id
		|| left.arguments.len != right.arguments.len) return false;
	foreach (index, &argument : left.arguments)
	{
		if (!aot_method_pattern_equal(
			argument, &right.arguments[index], depth + 1
		)) return false;
	}
	return true;
}

fn bool aot_method_metadata_is_coherent(
	mitos::DeltaProgram* program,
	mitos::GenericFunction* generic,
	mitos::MethodDescriptor* method
)
{
	if (!method || !generic
		|| method.key.kind != mitos::SymbolKind.SYMBOL_METHOD
		|| method.key.name != generic.key.name
		|| method.key.arity != (uint)method.parameters.len
		|| (!mitos::module_key_equal(&method.key.owner, &generic.key.owner)
			&& !mitos::method_has_nominal_head_owned_by(method, &program.types, &method.key.owner))
		|| method.type_variables.len > mitos::MITOS_MAX_METHOD_VARIABLES)
	{
		return false;
	}
	String[mitos::MITOS_MAX_METHOD_VARIABLES] variables;
	usz variable_count = 0;
	foreach (&parameter : method.parameters)
	{
		if (!aot_collect_method_variables(
			parameter, variables[..], &variable_count, true
		)) return false;
	}
	if (method.type_variables.len != variable_count) return false;
	foreach (index, variable : method.type_variables)
	{
		if (variable != variables[(usz)index]) return false;
	}
	if (!aot_collect_method_variables(
		&method.result, variables[..], &variable_count, false
	)) return false;
	AotSignatureRenderer sizing = { };
	if (!aot_render_method_signature(
			program, &sizing, method.parameters, variables[..], variable_count
		) || sizing.length != method.key.canonical_signature.len)
	{
		return false;
	}
	DString output;
	output.init(program.allocator);
	defer output.free();
	AotSignatureRenderer rendering = { .output = &output };
	return aot_render_method_signature(
		program, &rendering, method.parameters, variables[..], variable_count
	) && rendering.length == sizing.length
		&& output.str_view() == method.key.canonical_signature;
}

fn bool aot_operation_key_signature_is_coherent(
	mitos::DeltaProgram* program,
	mitos::DeltaEffectDescriptor* effect,
	mitos::DeltaOperationDescriptor* operation
)
{
	return effect && operation && aot_full_key_identity_is_equal(
		&effect.key, operation.key.canonical_signature, program.allocator
	);
}

fn bool aot_render_effect_instance_signature(
	mitos::DeltaProgram* program,
	mitos::TypeId[] arguments,
	AotSignatureRenderer* renderer
)
{
	foreach (argument : arguments)
	{
		mitos::TypeDescriptor* type = mitos::type_descriptor(
			&program.types, argument
		);
		if (!type
			|| !aot_signature_append_length_prefixed(
				renderer, type.key.owner.canonical
			)
			|| !aot_signature_append_length_prefixed(
				renderer, type.key.name
			)
			|| !aot_signature_append_length_prefixed(
				renderer, type.key.canonical_signature
			)) return false;
	}
	return true;
}

fn bool aot_effect_instance_key_signature_is_coherent(
	mitos::DeltaProgram* program,
	mitos::DeltaEffectInstanceDescriptor* instance
)
{
	AotSignatureRenderer sizing = { };
	if (!aot_render_effect_instance_signature(
			program, instance.arguments, &sizing
		) || sizing.length != instance.key.canonical_signature.len)
	{
		return false;
	}
	DString output;
	output.init(program.allocator);
	defer output.free();
	AotSignatureRenderer rendering = { .output = &output };
	return aot_render_effect_instance_signature(
		program, instance.arguments, &rendering
	) && rendering.length == sizing.length
		&& output.str_view() == instance.key.canonical_signature;
}

fn bool aot_constructor_key_is_coherent(
	mitos::DeltaProgram* program,
	mitos::DeltaConstructorDescriptor* constructor
)
{
	mitos::TypeDescriptor* parent = mitos::type_descriptor(
		&program.types, constructor.type_constructor
	);
	if (!parent
		|| !mitos::module_key_equal(&constructor.key.owner, &parent.key.owner)
		|| !mitos::source_linkage_matches(constructor.name, &constructor.key)
		|| constructor.parameters.len != parent.parameters.len
		|| (constructor.parameters.len
			? constructor.runtime_type != mitos::TYPE_ID_INVALID
			: constructor.runtime_type != constructor.type_constructor))
	{
		return false;
	}
	foreach (index, parameter : constructor.parameters)
	{
		if (!parameter.len || parameter != parent.parameters[index]) return false;
	}
	if (parent.key.kind == mitos::SymbolKind.SYMBOL_ENUM)
	{
		if (constructor.key.kind != mitos::SymbolKind.SYMBOL_VARIANT
			|| constructor.key.arity != (uint)constructor.fields.len)
		{
			return false;
		}
		return aot_full_key_identity_is_equal(
			&parent.key, constructor.key.canonical_signature, program.allocator
		);
	}
	if (parent.key.kind != mitos::SymbolKind.SYMBOL_TYPE
		|| !mitos::symbol_key_equal(&constructor.key, &parent.key)
		|| constructor.fields.len != parent.fields.len)
	{
		return false;
	}
	foreach (index, field : constructor.fields)
	{
		if (!field.len || field != parent.fields[index].name
			|| constructor.field_types[index] != parent.fields[index].declared_type
			|| !aot_type_patterns_equal(
				&constructor.field_patterns[index],
				&parent.fields[index].pattern
			))
		{
			return false;
		}
	}
	return true;
}

fn bool aot_type_descriptor_key_is_coherent(
	mitos::DeltaProgram* program,
	mitos::TypeDescriptor* descriptor
)
{
	if (!mitos::source_linkage_matches(descriptor.name, &descriptor.key)) return false;
	switch (descriptor.kind)
	{
		case TYPE_DESCRIPTOR_ABSTRACT:
		case TYPE_DESCRIPTOR_CONCRETE:
			return (descriptor.key.kind == mitos::SymbolKind.SYMBOL_TYPE
					|| descriptor.key.kind == mitos::SymbolKind.SYMBOL_ENUM)
				&& descriptor.key.arity == (uint)descriptor.arity
				&& !descriptor.key.canonical_signature.len
				&& (descriptor.id <= mitos::TYPE_ID_CELL
					? !descriptor.parameters.len
					: descriptor.parameters.len == descriptor.arity)
				&& !descriptor.constructor && !descriptor.arguments.len
				&& !descriptor.function_parameters.len
				&& !descriptor.function_result
				&& !descriptor.function_effects.required.len
				&& !descriptor.function_effects.has_tail;
		case TYPE_DESCRIPTOR_INSTANCE:
			mitos::TypeDescriptor* constructor = mitos::type_descriptor(
				&program.types, descriptor.constructor
			);
			if (!constructor
				|| descriptor.key.kind != mitos::SymbolKind.SYMBOL_TYPE
				|| !mitos::module_key_equal(
					&descriptor.key.owner, &constructor.key.owner
				)
				|| descriptor.name != constructor.name
				|| descriptor.nominal_parent != constructor.nominal_parent
				|| descriptor.key.arity != (uint)descriptor.arguments.len
				|| descriptor.parameters.len || descriptor.arity
				|| descriptor.fields.len
				|| descriptor.function_parameters.len
				|| descriptor.function_result
				|| descriptor.function_effects.required.len
				|| descriptor.function_effects.has_tail) return false;
			return aot_type_tuple_key_is_coherent(
				program, descriptor.arguments,
				descriptor.key.canonical_signature
			);
		case TYPE_DESCRIPTOR_FUNCTION_INSTANCE:
			mitos::TypeDescriptor* function = mitos::type_descriptor(
				&program.types, mitos::TYPE_ID_FUNCTION
			);
			if (!function
				|| descriptor.key.kind != mitos::SymbolKind.SYMBOL_TYPE
				|| !mitos::module_key_equal(
					&descriptor.key.owner, &function.key.owner
				)
				|| descriptor.name != function.name
				|| descriptor.key.arity
					!= (uint)descriptor.function_parameters.len) return false;
			return aot_function_type_key_is_coherent(program, descriptor);
	}
}

fn void aot_sort_strings(
	String*[] values,
	String*[] scratch,
	usz begin,
	usz end
)
{
	if (end - begin < 2) return;
	usz middle = begin + (end - begin) / 2;
	aot_sort_strings(values, scratch, begin, middle);
	aot_sort_strings(values, scratch, middle, end);
	usz left = begin;
	usz right = middle;
	usz output = begin;
	while (left < middle || right < end)
	{
		if (right >= end || (left < middle
				&& aot_compare_strings(*values[left], *values[right]) <= 0))
		{
			scratch[output++] = values[left++];
		}
		else
		{
			scratch[output++] = values[right++];
		}
	}
	for (usz index = begin; index < end; index++) values[index] = scratch[index];
}

fn bool aot_strings_are_unique_nonempty(
	String[] values,
	Allocator allocator
)
{
	if (!values.len) return true;
	String*[] pointers = alloc::new_array(allocator, String*, (sz)values.len);
	defer alloc::free(allocator, pointers);
	String*[] scratch = alloc::new_array(allocator, String*, (sz)values.len);
	defer alloc::free(allocator, scratch);
	foreach (index, &value : values)
	{
		if (!mitos::source_identifier_is_valid(*value)) return false;
		pointers[(usz)index] = value;
	}
	aot_sort_strings(pointers, scratch, 0, pointers.len);
	for (usz index = 1; index < pointers.len; index++)
	{
		if (*pointers[index - 1] == *pointers[index]) return false;
	}
	return true;
}

fn bool aot_type_patterns_equal(
	mitos::TypePattern* left,
	mitos::TypePattern* right,
	uint depth = 0
)
{
	if (!left || !right || depth >= mitos::MITOS_MAX_TYPE_FORMAT_DEPTH
		|| left.kind != right.kind || left.variable != right.variable
		|| left.constructor != right.constructor
		|| left.span.source_id != right.span.source_id
		|| left.span.start.offset != right.span.start.offset
		|| left.span.start.row != right.span.start.row
		|| left.span.start.column != right.span.start.column
		|| left.span.end.offset != right.span.end.offset
		|| left.span.end.row != right.span.end.row
		|| left.span.end.column != right.span.end.column
		|| left.arguments.len != right.arguments.len)
	{
		return false;
	}
	foreach (index, &argument : left.arguments)
	{
		if (!aot_type_patterns_equal(
			argument, &right.arguments[index], depth + 1
		)) return false;
	}
	return true;
}

fn int aot_compare_nominal_types(
	mitos::TypeDescriptor* left,
	mitos::TypeDescriptor* right
)
{
	int order = aot_compare_strings(
		left.key.owner.canonical, right.key.owner.canonical
	);
	return order ? order : aot_compare_strings(left.name, right.name);
}

fn void aot_sort_nominal_types(
	mitos::TypeDescriptor*[] values,
	mitos::TypeDescriptor*[] scratch,
	usz begin,
	usz end
)
{
	if (end - begin < 2) return;
	usz middle = begin + (end - begin) / 2;
	aot_sort_nominal_types(values, scratch, begin, middle);
	aot_sort_nominal_types(values, scratch, middle, end);
	usz left = begin;
	usz right = middle;
	usz output = begin;
	while (left < middle || right < end)
	{
		if (right >= end || (left < middle
				&& aot_compare_nominal_types(values[left], values[right]) <= 0))
		{
			scratch[output++] = values[left++];
		}
		else
		{
			scratch[output++] = values[right++];
		}
	}
	for (usz index = begin; index < end; index++) values[index] = scratch[index];
}

fn bool aot_nominal_type_names_are_unique(
	mitos::TypeRegistry* registry,
	Allocator allocator
)
{
	usz count = 0;
	foreach (&descriptor : registry.descriptors)
	{
		if (descriptor.kind != mitos::TypeDescriptorKind.TYPE_DESCRIPTOR_INSTANCE
			&& descriptor.kind
				!= mitos::TypeDescriptorKind.TYPE_DESCRIPTOR_FUNCTION_INSTANCE)
		{
			count++;
		}
	}
	mitos::TypeDescriptor*[] values = alloc::new_array(
		allocator, mitos::TypeDescriptor*, (sz)count
	);
	defer alloc::free(allocator, values);
	mitos::TypeDescriptor*[] scratch = alloc::new_array(
		allocator, mitos::TypeDescriptor*, (sz)count
	);
	defer alloc::free(allocator, scratch);
	usz cursor = 0;
	foreach (&descriptor : registry.descriptors)
	{
		if (descriptor.kind != mitos::TypeDescriptorKind.TYPE_DESCRIPTOR_INSTANCE
			&& descriptor.kind
				!= mitos::TypeDescriptorKind.TYPE_DESCRIPTOR_FUNCTION_INSTANCE)
		{
			values[cursor++] = descriptor;
		}
	}
	aot_sort_nominal_types(values, scratch, 0, values.len);
	for (usz index = 1; index < values.len; index++)
	{
		if (mitos::module_key_equal(
				&values[index - 1].key.owner, &values[index].key.owner
			) && values[index - 1].name == values[index].name) return false;
	}
	return true;
}

fn bool aot_nominal_hierarchy_is_valid(
	mitos::TypeRegistry* registry,
	Allocator allocator
)
{
	usz count = (usz)registry.descriptors.len();
	char[] colors = alloc::new_array(allocator, char, (sz)(count + 1));
	defer alloc::free(allocator, colors);
	mitos::TypeId[] path = alloc::new_array(
		allocator, mitos::TypeId, (sz)count
	);
	defer alloc::free(allocator, path);
	foreach (&color : colors) *color = 0;
	for (mitos::TypeId start = (mitos::TypeId)1;
		(usz)start <= count; start++)
	{
		if (colors[(usz)start] == 2) continue;
		usz path_length = 0;
		mitos::TypeId current = start;
		while (current)
		{
			if ((usz)current > count || colors[(usz)current] == 1) return false;
			if (colors[(usz)current] == 2) break;
			colors[(usz)current] = 1;
			path[path_length++] = current;
			mitos::TypeDescriptor* descriptor =
				mitos::type_descriptor(registry, current);
			if (!descriptor) return false;
			current = descriptor.nominal_parent;
		}
		foreach (visited : path[:(sz)path_length])
			colors[(usz)visited] = 2;
	}
	return true;
}

fn bool aot_checked_layout_add(ulong left, ulong right, ulong* result)
{
	if (right > ulong::max - left) return false;
	*result = left + right;
	return true;
}

fn bool aot_checked_layout_align(
	ulong value,
	ulong alignment,
	ulong* result
)
{
	if (!alignment || (alignment & (alignment - 1))) return false;
	ulong remainder = value & (alignment - 1);
	if (!remainder)
	{
		*result = value;
		return true;
	}
	return aot_checked_layout_add(value, alignment - remainder, result);
}

fn mitos::CopyPolicy aot_combined_copy_policy(
	mitos::CopyPolicy current,
	mitos::CopyPolicy field
)
{
	if (current == mitos::CopyPolicy.COPY_BORROWED
		|| field == mitos::CopyPolicy.COPY_BORROWED)
	{
		return mitos::CopyPolicy.COPY_BORROWED;
	}
	if (current == mitos::CopyPolicy.COPY_AFFINE
		|| field == mitos::CopyPolicy.COPY_AFFINE)
	{
		return mitos::CopyPolicy.COPY_AFFINE;
	}
	if (current == mitos::CopyPolicy.COPY_SHARED_IMMUTABLE
		|| field == mitos::CopyPolicy.COPY_SHARED_IMMUTABLE)
	{
		return mitos::CopyPolicy.COPY_SHARED_IMMUTABLE;
	}
	return mitos::CopyPolicy.COPY_TRIVIAL;
}

fn bool aot_layout_pattern_type(
	mitos::DeltaProgram* program,
	mitos::TypeDescriptor* base,
	mitos::TypeId[] arguments,
	mitos::TypePattern* pattern,
	mitos::TypeId* result,
	uint depth = 0
)
{
	if (!pattern || depth >= mitos::MITOS_MAX_TYPE_FORMAT_DEPTH) return false;
	switch (pattern.kind)
	{
		case TYPE_PATTERN_ANY:
			*result = mitos::TYPE_ID_ANY;
			return true;
		case TYPE_PATTERN_EXACT:
			*result = pattern.constructor;
			return aot_valid_type(program, *result);
		case TYPE_PATTERN_VARIABLE:
			foreach (index, parameter : base.parameters)
			{
				if (parameter == pattern.variable)
				{
					if ((usz)index >= arguments.len) return false;
					*result = arguments[(usz)index];
					return aot_valid_type(program, *result);
				}
			}
			return false;
		case TYPE_PATTERN_APPLICATION:
			mitos::TypeId[] resolved_arguments = alloc::new_array(
				program.allocator, mitos::TypeId, pattern.arguments.len
			);
			defer alloc::free(program.allocator, resolved_arguments);
			foreach (index, &argument : pattern.arguments)
			{
				if (!aot_layout_pattern_type(
					program, base, arguments, argument,
					&resolved_arguments[index], depth + 1
				)) return false;
			}
			mitos::TypeDescriptor* constructor = mitos::type_descriptor(
				&program.types, pattern.constructor
			);
			if (!constructor
				|| constructor.kind
					== mitos::TypeDescriptorKind.TYPE_DESCRIPTOR_INSTANCE
				|| constructor.kind
					== mitos::TypeDescriptorKind.TYPE_DESCRIPTOR_FUNCTION_INSTANCE
				|| constructor.arity != resolved_arguments.len) return false;
			String signature;
			if (!aot_type_tuple_key_signature(
				program, resolved_arguments, &signature
			)) return false;
			defer alloc::free(program.allocator, signature);
			mitos::SymbolKey key = mitos::symbol_key(
				&constructor.key.owner,
				mitos::SymbolKind.SYMBOL_TYPE,
				constructor.key.name,
				resolved_arguments.len,
				signature,
				program.allocator
			);
			defer key.deinit(program.allocator);
			mitos::TypeId resolved = mitos::find_type_by_key(
				&program.types, &key
			);
			mitos::TypeDescriptor* descriptor = mitos::type_descriptor(
				&program.types, resolved
			);
			if (!descriptor
				|| descriptor.kind
					!= mitos::TypeDescriptorKind.TYPE_DESCRIPTOR_INSTANCE
				|| descriptor.constructor != pattern.constructor
				|| descriptor.arguments.len != resolved_arguments.len)
			{
				return false;
			}
			foreach (index, argument : descriptor.arguments)
			{
				if (argument != resolved_arguments[(usz)index]) return false;
			}
			*result = resolved;
			return true;
	}
}

fn void aot_make_expected_unsized(
	mitos::LayoutDescriptor* layout,
	mitos::CopyPolicy policy
)
{
	layout.kind = mitos::LayoutKind.LAYOUT_UNSIZED;
	layout.copy_policy = policy;
	layout.sized = false;
	layout.size = 0;
	layout.alignment = 1;
	layout.stride = 0;
	layout.element_type = mitos::TYPE_ID_INVALID;
}

fn bool aot_derive_expected_tagged_layout(
	mitos::DeltaProgram* program,
	mitos::TypeDescriptor* base,
	mitos::TypeId[] arguments,
	mitos::CopyPolicy blocked_policy,
	mitos::LayoutDescriptor* result
)
{
	if (!base || base.kind == mitos::TypeDescriptorKind.TYPE_DESCRIPTOR_ABSTRACT
		|| base.parameters.len != arguments.len) return false;
	ulong size = 4;
	ulong alignment = 4;
	mitos::CopyPolicy policy = mitos::CopyPolicy.COPY_TRIVIAL;
	bool blocked = false;
	foreach (&field : base.fields)
	{
		mitos::TypeId field_type = field.declared_type;
		if (!field_type || field_type == mitos::TYPE_ID_ANY)
		{
			if (!aot_layout_pattern_type(
				program, base, arguments, &field.pattern, &field_type
			)) return false;
		}
		mitos::TypeDescriptor* field_descriptor =
			mitos::type_descriptor(&program.types, field_type);
		if (!field_descriptor
			|| !mitos::layout_descriptor_is_valid(&field_descriptor.layout))
		{
			return false;
		}
		if (!field_descriptor.layout.sized)
		{
			blocked = true;
			continue;
		}
		if (blocked) continue;
		ulong field_offset;
		if (!aot_checked_layout_align(
				size, field_descriptor.layout.alignment, &field_offset
			) || !aot_checked_layout_add(
				field_offset, field_descriptor.layout.size, &size
			)) return false;
		if (field_descriptor.layout.alignment > alignment)
		{
			alignment = field_descriptor.layout.alignment;
		}
		policy = aot_combined_copy_policy(
			policy, field_descriptor.layout.copy_policy
		);
	}
	if (blocked)
	{
		aot_make_expected_unsized(result, blocked_policy);
		return true;
	}
	ulong stride;
	if (!aot_checked_layout_align(size, alignment, &stride)) return false;
	result.kind = mitos::LayoutKind.LAYOUT_TAGGED_RECORD;
	result.copy_policy = policy;
	result.sized = true;
	result.size = size;
	result.alignment = alignment;
	result.stride = stride ? stride : alignment;
	result.element_type = mitos::TYPE_ID_INVALID;
	return true;
}

fn bool aot_layout_shape_equal(
	mitos::LayoutDescriptor* left,
	mitos::LayoutDescriptor* right
)
{
	return left.kind == right.kind
		&& left.copy_policy == right.copy_policy
		&& left.sized == right.sized
		&& left.size == right.size
		&& left.alignment == right.alignment
		&& left.stride == right.stride
		&& left.element_type == right.element_type;
}

fn bool aot_custom_layout_is_coherent(
	mitos::DeltaProgram* program,
	mitos::TypeDescriptor* descriptor
)
{
	if (descriptor.id <= mitos::TYPE_ID_CELL) return true;
	mitos::LayoutDescriptor expected = { };
	switch (descriptor.kind)
	{
		case TYPE_DESCRIPTOR_ABSTRACT:
			aot_make_expected_unsized(
				&expected, mitos::CopyPolicy.COPY_BORROWED
			);
		case TYPE_DESCRIPTOR_CONCRETE:
			if (descriptor.key.kind == mitos::SymbolKind.SYMBOL_ENUM)
			{
				if (descriptor.fields.len) return false;
				aot_make_expected_unsized(
					&expected, mitos::CopyPolicy.COPY_AFFINE
				);
			}
			else if (descriptor.parameters.len)
			{
				aot_make_expected_unsized(
					&expected, mitos::CopyPolicy.COPY_AFFINE
				);
			}
			else if (!aot_derive_expected_tagged_layout(
				program, descriptor, { }, mitos::CopyPolicy.COPY_AFFINE,
				&expected
			)) return false;
		case TYPE_DESCRIPTOR_INSTANCE:
			mitos::TypeDescriptor* base = mitos::type_descriptor(
				&program.types, descriptor.constructor
			);
			if (!base) return false;
			expected = base.layout;
			if (base.layout.kind == mitos::LayoutKind.LAYOUT_SEQUENCE
				&& descriptor.arguments.len)
			{
				expected.element_type = descriptor.arguments[0];
			}
			else if (base.fields.len)
			{
				if (!aot_derive_expected_tagged_layout(
					program, base, descriptor.arguments,
					base.layout.copy_policy, &expected
				)) return false;
			}
		case TYPE_DESCRIPTOR_FUNCTION_INSTANCE:
			mitos::TypeDescriptor* function = mitos::type_descriptor(
				&program.types, mitos::TYPE_ID_FUNCTION
			);
			if (!function) return false;
			expected = function.layout;
	}
	return aot_layout_shape_equal(&descriptor.layout, &expected);
}

fn bool aot_append_bounded_type_text(DString* output, String text)
{
	usz length = output.str_view().len;
	if (length > mitos::MITOS_MAX_TYPE_FORMAT_BYTES
		|| text.len > mitos::MITOS_MAX_TYPE_FORMAT_BYTES - length)
	{
		return false;
	}
	output.append_string(text);
	return true;
}

fn bool aot_append_resolved_type_pattern(
	mitos::DeltaProgram* program,
	DString* output,
	mitos::TypePattern* pattern,
	uint depth = 0
)
{
	if (!pattern || depth >= mitos::MITOS_MAX_TYPE_FORMAT_DEPTH) return false;
	if (pattern.kind == mitos::TypePatternKind.TYPE_PATTERN_VARIABLE)
	{
		return aot_append_bounded_type_text(output, pattern.variable);
	}
	mitos::TypeId constructor = pattern.kind
		== mitos::TypePatternKind.TYPE_PATTERN_ANY
		? mitos::TYPE_ID_ANY : pattern.constructor;
	mitos::TypeDescriptor* descriptor = mitos::type_descriptor(
		&program.types, constructor
	);
	if (!descriptor
		|| !aot_append_bounded_type_text(output, descriptor.name)) return false;
	if (pattern.kind != mitos::TypePatternKind.TYPE_PATTERN_APPLICATION)
	{
		return true;
	}
	if (!aot_append_bounded_type_text(output, " of ")) return false;
	if (pattern.arguments.len > 1
		&& !aot_append_bounded_type_text(output, "(")) return false;
	foreach (index, &argument : pattern.arguments)
	{
		if (index && !aot_append_bounded_type_text(output, ", ")) return false;
		if (!aot_append_resolved_type_pattern(
			program, output, argument, depth + 1
		)) return false;
	}
	return pattern.arguments.len <= 1
		|| aot_append_bounded_type_text(output, ")");
}

fn bool aot_effect_pattern_text_is_coherent(
	mitos::DeltaProgram* program,
	String text,
	mitos::TypePattern* pattern
)
{
	DString formatted;
	formatted.init(program.allocator);
	defer formatted.free();
	return aot_append_resolved_type_pattern(
		program, &formatted, pattern
	) && text == formatted.str_view();
}

fn bool aot_effect_type_matches(
	mitos::DeltaProgram* program,
	mitos::DeltaEffectDescriptor* effect,
	mitos::DeltaEffectInstanceDescriptor* instance,
	mitos::TypePattern* pattern,
	mitos::TypeId actual,
	uint depth = 0
)
{
	if (depth >= mitos::MITOS_MAX_TYPE_FORMAT_DEPTH
		|| (uint)pattern.kind > (uint)mitos::TypePatternKind.TYPE_PATTERN_APPLICATION
		|| !aot_valid_type(program, actual)) return false;
	switch (pattern.kind)
	{
		case TYPE_PATTERN_ANY: return actual == mitos::TYPE_ID_ANY;
		case TYPE_PATTERN_EXACT: return actual == pattern.constructor;
		case TYPE_PATTERN_VARIABLE:
			foreach (index, parameter : effect.parameters)
			{
				if (parameter == pattern.variable)
				{
					return instance && index < instance.arguments.len
						&& actual == instance.arguments[index];
				}
			}
			return false;
		case TYPE_PATTERN_APPLICATION:
			mitos::TypeDescriptor* descriptor = mitos::type_descriptor(
				&program.types, actual
			);
			if (!descriptor
				|| descriptor.kind != mitos::TypeDescriptorKind.TYPE_DESCRIPTOR_INSTANCE
				|| descriptor.constructor != pattern.constructor
				|| descriptor.arguments.len != pattern.arguments.len) return false;
			foreach (index, &argument : pattern.arguments)
			{
				if (!aot_effect_type_matches(
					program, effect, instance, argument,
					descriptor.arguments[index], depth + 1
				)) return false;
			}
			return true;
	}

}
fn mitos::DeltaEffectHostKind aot_expected_host_kind(
	mitos::DeltaEffectDescriptor* effect
)
{
	if (effect.key.name == "Console" || effect.key.name == "IO")
	{
		return mitos::DeltaEffectHostKind.DELTA_EFFECT_EXTERNAL;
	}
	if (effect.key.name == "State" || effect.key.name == "Cells")
	{
		return mitos::DeltaEffectHostKind.DELTA_EFFECT_ORDERED;
	}
	return mitos::DeltaEffectHostKind.DELTA_EFFECT_PURE;
}

fn bool aot_builtin_layout_exact(
	mitos::TypeId id,
	mitos::LayoutDescriptor* layout
)
{
	if (!layout || layout.element_type != mitos::TYPE_ID_INVALID) return false;
	switch (id)
	{
		case mitos::TYPE_ID_ANY:
			return layout.kind == mitos::LayoutKind.LAYOUT_UNSIZED
				&& layout.copy_policy == mitos::CopyPolicy.COPY_BORROWED
				&& !layout.sized && !layout.size && layout.alignment == 1 && !layout.stride;
		case mitos::TYPE_ID_NEVER:
			return layout.kind == mitos::LayoutKind.LAYOUT_UNSIZED
				&& layout.copy_policy == mitos::CopyPolicy.COPY_TRIVIAL
				&& !layout.sized && !layout.size && layout.alignment == 1 && !layout.stride;
		case mitos::TYPE_ID_TYPE:
			return layout.kind == mitos::LayoutKind.LAYOUT_SCALAR
				&& layout.copy_policy == mitos::CopyPolicy.COPY_TRIVIAL
				&& layout.sized && layout.size == 4 && layout.alignment == 4
				&& layout.stride == 4;
		case mitos::TYPE_ID_I64:
			return layout.kind == mitos::LayoutKind.LAYOUT_SCALAR
				&& layout.copy_policy == mitos::CopyPolicy.COPY_TRIVIAL
				&& layout.sized && layout.size == 8 && layout.alignment == 8
				&& layout.stride == 8;
		case mitos::TYPE_ID_BOOL:
			return layout.kind == mitos::LayoutKind.LAYOUT_SCALAR
				&& layout.copy_policy == mitos::CopyPolicy.COPY_TRIVIAL
				&& layout.sized && layout.size == 1 && layout.alignment == 1
				&& layout.stride == 1;
		case mitos::TYPE_ID_UNIT:
			return layout.kind == mitos::LayoutKind.LAYOUT_SCALAR
				&& layout.copy_policy == mitos::CopyPolicy.COPY_TRIVIAL
				&& layout.sized && !layout.size && layout.alignment == 1
				&& layout.stride == 1;
		case mitos::TYPE_ID_STRING:
		case mitos::TYPE_ID_ARRAY:
		case mitos::TYPE_ID_SPREAD:
			return layout.kind == mitos::LayoutKind.LAYOUT_SEQUENCE
				&& layout.copy_policy == mitos::CopyPolicy.COPY_SHARED_IMMUTABLE
				&& !layout.sized && !layout.size && layout.alignment == 1 && !layout.stride;
		case mitos::TYPE_ID_FUNCTION:
			return layout.kind == mitos::LayoutKind.LAYOUT_CALLABLE
				&& layout.copy_policy == mitos::CopyPolicy.COPY_AFFINE
				&& !layout.sized && !layout.size && layout.alignment == 1 && !layout.stride;
		case mitos::TYPE_ID_CELL:
			return layout.kind == mitos::LayoutKind.LAYOUT_UNSIZED
				&& layout.copy_policy == mitos::CopyPolicy.COPY_AFFINE
				&& !layout.sized && !layout.size && layout.alignment == 1
				&& !layout.stride;
		default: return false;
	}
}

fn bool aot_valid_builtin_descriptor(
	mitos::DeltaProgram* program,
	mitos::TypeId id,
	String name,
	mitos::TypeDescriptorKind kind,
	mitos::TypeId parent,
	usz arity
)
{
	mitos::TypeDescriptor* descriptor = mitos::type_descriptor(&program.types, id);
	mitos::ModuleKey core = { .canonical = mitos::MITOS_CORE_MODULE_CANONICAL };
	return descriptor != null
		&& descriptor.id == id
		&& descriptor.kind == kind
		&& descriptor.name == name
		&& descriptor.nominal_parent == parent
		&& descriptor.arity == arity
		&& descriptor.key.kind == mitos::SymbolKind.SYMBOL_TYPE
		&& mitos::module_key_equal(&descriptor.key.owner, &core)
		&& descriptor.key.name == name
		&& descriptor.key.arity == (uint)arity
		&& !descriptor.key.canonical_signature.len
		&& aot_builtin_layout_exact(id, &descriptor.layout)
		&& mitos::symbol_key_equal(&descriptor.layout.stable_key, &descriptor.key)
		&& !descriptor.parameters.len
		&& !descriptor.constructor
		&& !descriptor.arguments.len
		&& !descriptor.fields.len
		&& !descriptor.function_parameters.len
		&& !descriptor.function_result
		&& !descriptor.function_effects.required.len
		&& !descriptor.function_effects.has_tail;
}

fn bool aot_valid_spread_bootstrap(mitos::DeltaProgram* program)
{
	return (usz)program.types.descriptors.len() >= (usz)mitos::TYPE_ID_CELL
		&& aot_valid_builtin_descriptor(program, mitos::TYPE_ID_ANY, "Any", mitos::TypeDescriptorKind.TYPE_DESCRIPTOR_ABSTRACT, mitos::TYPE_ID_INVALID, 0)
		&& aot_valid_builtin_descriptor(program, mitos::TYPE_ID_NEVER, "Never", mitos::TypeDescriptorKind.TYPE_DESCRIPTOR_CONCRETE, mitos::TYPE_ID_ANY, 0)
		&& aot_valid_builtin_descriptor(program, mitos::TYPE_ID_TYPE, "Type", mitos::TypeDescriptorKind.TYPE_DESCRIPTOR_CONCRETE, mitos::TYPE_ID_ANY, 1)
		&& aot_valid_builtin_descriptor(program, mitos::TYPE_ID_I64, "I64", mitos::TypeDescriptorKind.TYPE_DESCRIPTOR_CONCRETE, mitos::TYPE_ID_ANY, 0)
		&& aot_valid_builtin_descriptor(program, mitos::TYPE_ID_BOOL, "Bool", mitos::TypeDescriptorKind.TYPE_DESCRIPTOR_CONCRETE, mitos::TYPE_ID_ANY, 0)
		&& aot_valid_builtin_descriptor(program, mitos::TYPE_ID_UNIT, "Unit", mitos::TypeDescriptorKind.TYPE_DESCRIPTOR_CONCRETE, mitos::TYPE_ID_ANY, 0)
		&& aot_valid_builtin_descriptor(program, mitos::TYPE_ID_STRING, "String", mitos::TypeDescriptorKind.TYPE_DESCRIPTOR_CONCRETE, mitos::TYPE_ID_ANY, 0)
		&& aot_valid_builtin_descriptor(program, mitos::TYPE_ID_ARRAY, "Array", mitos::TypeDescriptorKind.TYPE_DESCRIPTOR_CONCRETE, mitos::TYPE_ID_ANY, 1)
		&& aot_valid_builtin_descriptor(program, mitos::TYPE_ID_FUNCTION, "Function", mitos::TypeDescriptorKind.TYPE_DESCRIPTOR_CONCRETE, mitos::TYPE_ID_ANY, 0)
		&& aot_valid_builtin_descriptor(program, mitos::TYPE_ID_SPREAD, "Spread", mitos::TypeDescriptorKind.TYPE_DESCRIPTOR_CONCRETE, mitos::TYPE_ID_ANY, 1)
		&& aot_valid_builtin_descriptor(program, mitos::TYPE_ID_CELL, "Cell", mitos::TypeDescriptorKind.TYPE_DESCRIPTOR_CONCRETE, mitos::TYPE_ID_ANY, 1);
}

fn bool aot_function_type_graph_is_valid(
	mitos::TypeRegistry* registry,
	Allocator allocator
)
{
	usz descriptor_count = (usz)registry.descriptors.len();
	uint[] incoming = alloc::new_array(
		allocator, uint, (sz)descriptor_count
	);
	defer alloc::free(allocator, incoming);
	uint[] depths = alloc::new_array(
		allocator, uint, (sz)descriptor_count
	);
	defer alloc::free(allocator, depths);
	usz[] ready = alloc::new_array(
		allocator, usz, (sz)descriptor_count
	);
	defer alloc::free(allocator, ready);
	foreach (index, &count : incoming)
	{
		*count = 0;
		depths[(usz)index] = 0;
	}

	usz function_count = 0;
	foreach (&descriptor : registry.descriptors)
	{
		if (descriptor.kind
			!= mitos::TypeDescriptorKind.TYPE_DESCRIPTOR_FUNCTION_INSTANCE)
		{
			continue;
		}
		function_count++;
		depths[(usz)descriptor.id - 1] = 1;
		foreach (reference : descriptor.function_parameters)
		{
			mitos::TypeDescriptor* referenced = mitos::type_descriptor(
				registry, reference
			);
			if (referenced && referenced.kind
				== mitos::TypeDescriptorKind.TYPE_DESCRIPTOR_FUNCTION_INSTANCE)
			{
				incoming[(usz)reference - 1]++;
			}
		}
		mitos::TypeDescriptor* result = mitos::type_descriptor(
			registry, descriptor.function_result
		);
		if (result && result.kind
			== mitos::TypeDescriptorKind.TYPE_DESCRIPTOR_FUNCTION_INSTANCE)
		{
			incoming[(usz)descriptor.function_result - 1]++;
		}
	}

	usz ready_count = 0;
	foreach (index, &descriptor : registry.descriptors)
	{
		if (descriptor.kind
				== mitos::TypeDescriptorKind.TYPE_DESCRIPTOR_FUNCTION_INSTANCE
			&& !incoming[(usz)index])
		{
			ready[ready_count++] = (usz)index;
		}
	}
	usz processed = 0;
	for (usz cursor = 0; cursor < ready_count; cursor++)
	{
		usz current_index = ready[cursor];
		mitos::TypeDescriptor* descriptor =
			&registry.descriptors[(sz)current_index];
		processed++;
		foreach (reference : descriptor.function_parameters)
		{
			mitos::TypeDescriptor* referenced = mitos::type_descriptor(
				registry, reference
			);
			if (referenced && referenced.kind
				== mitos::TypeDescriptorKind.TYPE_DESCRIPTOR_FUNCTION_INSTANCE)
			{
				usz index = (usz)reference - 1;
				if ((usz)depths[current_index]
					>= mitos::MITOS_MAX_TYPE_FORMAT_DEPTH) return false;
				uint next_depth = depths[current_index] + 1;
				if (next_depth > depths[index]) depths[index] = next_depth;
				incoming[index]--;
				if (!incoming[index]) ready[ready_count++] = index;
			}
		}
		mitos::TypeDescriptor* result = mitos::type_descriptor(
			registry, descriptor.function_result
		);
		if (result && result.kind
			== mitos::TypeDescriptorKind.TYPE_DESCRIPTOR_FUNCTION_INSTANCE)
		{
			usz index = (usz)descriptor.function_result - 1;
			if ((usz)depths[current_index]
				>= mitos::MITOS_MAX_TYPE_FORMAT_DEPTH) return false;
			uint next_depth = depths[current_index] + 1;
			if (next_depth > depths[index]) depths[index] = next_depth;
			incoming[index]--;
			if (!incoming[index]) ready[ready_count++] = index;
		}
	}
	return processed == function_count;
}

fn bool validate_aot_metadata(mitos::DeltaProgram* program)
{
	if (!program || !program.module_key.canonical.len
		|| !aot_source_modules_are_valid(program)
		|| !mitos::delta_schema_is_supported(program.schema, program.feature_manifest)
		|| (program.feature_manifest.required & mitos::DELTA_CORE_REQUIRED_FEATURES) != mitos::DELTA_CORE_REQUIRED_FEATURES
		|| !mitos::module_key_equal(&program.types.module_key, &program.module_key)
		|| !mitos::module_key_equal(&program.methods.module_key, &program.module_key)
		|| !program.effects.epoch
		|| !program.types.epoch
		|| program.types.max_types < (usz)program.types.descriptors.len()
		|| program.types.max_types > mitos::MITOS_DEFAULT_MAX_TYPES
		|| program.methods.max_generics < (usz)program.methods.generics.len()
		|| program.methods.max_generics > mitos::MITOS_MAX_GENERIC_FUNCTIONS
		|| program.methods.max_methods < program.methods.method_count
		|| program.methods.max_methods > mitos::MITOS_MAX_METHODS
		|| program.methods.method_count > mitos::MITOS_MAX_METHODS
		|| !mitos::type_registry_layouts_are_valid(&program.types)
		|| !aot_valid_spread_bootstrap(program)) return false;
	foreach (index, &type : program.types.descriptors)
	{
		if ((usz)type.id != (usz)index + 1 || !type.name.len
			|| !aot_valid_span(type.span, program.source_names.len)
			|| !aot_valid_key(program, &type.key)
			|| !mitos::layout_descriptor_is_valid(&type.layout)
			|| !mitos::symbol_key_equal(&type.layout.stable_key, &type.key)
			|| (uint)type.layout.kind > (uint)mitos::LayoutKind.LAYOUT_CALLABLE
			|| (uint)type.layout.copy_policy > (uint)mitos::CopyPolicy.COPY_BORROWED
			|| (type.layout.element_type
				&& !aot_valid_type(program, type.layout.element_type))
			|| (uint)type.kind
				> (uint)mitos::TypeDescriptorKind.TYPE_DESCRIPTOR_FUNCTION_INSTANCE
			|| type.arity > mitos::MITOS_MAX_CONSTRUCTOR_FIELDS
			|| !aot_strings_are_unique_nonempty(
				type.parameters, program.allocator
			)
			|| (type.nominal_parent && !aot_valid_type(program, type.nominal_parent))
			|| (type.constructor && !aot_valid_type(program, type.constructor)))
		{
			return false;
		}
		if (type.nominal_parent)
		{
			mitos::TypeDescriptor* parent = mitos::type_descriptor(
				&program.types, type.nominal_parent
			);
			if (!parent || parent.kind
				!= mitos::TypeDescriptorKind.TYPE_DESCRIPTOR_ABSTRACT)
			{
				return false;
			}
		}
		if (type.kind == mitos::TypeDescriptorKind.TYPE_DESCRIPTOR_INSTANCE)
		{
			mitos::TypeDescriptor* constructor = mitos::type_descriptor(
				&program.types, type.constructor
			);
			if (!constructor
				|| constructor.kind == mitos::TypeDescriptorKind.TYPE_DESCRIPTOR_INSTANCE
				|| constructor.kind
					== mitos::TypeDescriptorKind.TYPE_DESCRIPTOR_FUNCTION_INSTANCE
				|| type.arguments.len != constructor.arity) return false;
		}
		else if (type.kind == mitos::TypeDescriptorKind.TYPE_DESCRIPTOR_FUNCTION_INSTANCE)
		{
			if (type.constructor != mitos::TYPE_ID_FUNCTION
				|| type.nominal_parent != mitos::TYPE_ID_ANY
				|| type.name != "Function"
				|| type.key.kind != mitos::SymbolKind.SYMBOL_TYPE
				|| type.key.name != type.name
				|| type.key.arity != (uint)type.function_parameters.len
				|| type.layout.kind != mitos::LayoutKind.LAYOUT_CALLABLE
				|| type.parameters.len || type.arguments.len || type.arity
				|| type.fields.len
				|| type.function_parameters.len
					> mitos::MITOS_MAX_FUNCTION_PARAMETERS
				|| !aot_valid_type(program, type.function_result)) return false;
		}
		foreach (argument : type.arguments)
		{
			if (!aot_valid_type(program, argument)) return false;
		}
		foreach (parameter : type.function_parameters)
		{
			if (!aot_valid_type(program, parameter)) return false;
		}
		if (!aot_valid_effect_row(program, &type.function_effects)) return false;
		if (type.function_result && !aot_valid_type(program, type.function_result))
		{
			return false;
		}
		foreach (&field : type.fields)
		{
			if (!mitos::source_identifier_is_valid(field.name)
				|| !aot_valid_span(field.span, program.source_names.len)
				|| !aot_valid_type(program, field.declared_type)
				|| !aot_valid_type_pattern(program, &field.pattern)) return false;
		}
		if (!aot_type_descriptor_key_is_coherent(program, type)
			|| !aot_custom_layout_is_coherent(program, type)) return false;
	}
	mitos::SymbolKey*[] type_keys = alloc::new_array(
		program.allocator,
		mitos::SymbolKey*,
		program.types.descriptors.len()
	);
	defer alloc::free(program.allocator, type_keys);
	foreach (index, &type : program.types.descriptors)
		type_keys[(usz)index] = &type.key;
	if (!aot_keys_are_unique(type_keys, program.allocator)
		|| !aot_nominal_type_names_are_unique(
			&program.types, program.allocator
		)
		|| !aot_nominal_hierarchy_is_valid(
			&program.types, program.allocator
		)) return false;
	if (!aot_function_type_graph_is_valid(&program.types, program.allocator))
	{
		return false;
	}
	usz actual_method_count = 0;
	foreach (generic_index, &generic : program.methods.generics)
	{
		if (!generic.name.len || !generic.epoch
			|| generic.arity > mitos::MITOS_MAX_METHOD_VARIABLES
			|| !aot_valid_key(program, &generic.key)
			|| generic.key.kind != mitos::SymbolKind.SYMBOL_GENERIC
			|| !mitos::source_linkage_matches(generic.name, &generic.key)
			|| generic.key.arity != (uint)generic.arity
			|| generic.key.canonical_signature.len
			|| !mitos::module_key_equal(&generic.owner, &generic.key.owner))
		{
			return false;
		}
		if ((usz)generic.methods.len() > usz::max - actual_method_count)
		{
			return false;
		}
		actual_method_count += (usz)generic.methods.len();
		foreach (method_index, &method : generic.methods)
		{
			if (method.parameters.len != generic.arity
				|| !aot_valid_span(method.span, program.source_names.len)
				|| !aot_valid_key(program, &method.key)
				|| method.key.kind != mitos::SymbolKind.SYMBOL_METHOD
				|| !mitos::symbol_key_equal(&method.generic_key, &generic.key)
				|| !mitos::module_key_equal(&method.owner, &method.key.owner)
				|| method.source_order != method.function_index
				|| !aot_valid_method_pattern(program, &method.result)
				|| method.function_index >= program.effects.rows.len
				|| !mitos::symbol_key_equal(&method.key, &program.effects.rows[method.function_index].key))
			{
				return false;
			}
			foreach (&parameter : method.parameters)
			{
				if (!aot_valid_method_pattern(program, parameter)) return false;
			}
			if (!aot_method_metadata_is_coherent(
				program, generic, method
			)) return false;
			for (sz previous_index = 0; previous_index < method_index; previous_index++)
			{
				mitos::MethodDescriptor* previous = &generic.methods[previous_index];
				if (mitos::module_key_equal(&previous.owner, &method.owner)) continue;
				mitos::TypeCompatibilityBudget overlap_budget =
					mitos::type_compatibility_budget(&program.types);
				mitos::TypeCompatibilityResult overlap = mitos::method_tuples_overlap(
					&program.types, previous, method, &overlap_budget
				);
				if (overlap != mitos::TypeCompatibilityResult.TYPE_COMPATIBLE)
				{
					if (overlap != mitos::TypeCompatibilityResult.TYPE_MISMATCH) return false;
					continue;
				}
				mitos::TypeCompatibilityBudget forward_budget =
					mitos::type_compatibility_budget(&program.types);
				mitos::TypeCompatibilityBudget backward_budget =
					mitos::type_compatibility_budget(&program.types);
				mitos::TypeCompatibilityResult forward = mitos::method_more_specific(
					&program.types, previous, method, &forward_budget
				);
				mitos::TypeCompatibilityResult backward = mitos::method_more_specific(
					&program.types, method, previous, &backward_budget
				);
				if (forward == mitos::TypeCompatibilityResult.TYPE_RESOURCE_EXHAUSTED
					|| forward == mitos::TypeCompatibilityResult.TYPE_INVALID_METADATA
					|| backward == mitos::TypeCompatibilityResult.TYPE_RESOURCE_EXHAUSTED
					|| backward == mitos::TypeCompatibilityResult.TYPE_INVALID_METADATA)
				{
					return false;
				}
				if (forward != mitos::TypeCompatibilityResult.TYPE_COMPATIBLE
					&& backward != mitos::TypeCompatibilityResult.TYPE_COMPATIBLE) return false;
			}
		}
	}
	if (actual_method_count != program.methods.method_count) return false;
	mitos::SymbolKey*[] generic_keys = alloc::new_array(
		program.allocator, mitos::SymbolKey*, program.methods.generics.len()
	);
	defer alloc::free(program.allocator, generic_keys);
	mitos::SymbolKey*[] method_keys = alloc::new_array(
		program.allocator, mitos::SymbolKey*, (sz)actual_method_count
	);
	defer alloc::free(program.allocator, method_keys);
	usz method_key_index = 0;
	foreach (generic_index, &generic : program.methods.generics)
	{
		generic_keys[(usz)generic_index] = &generic.key;
		foreach (&method : generic.methods)
		{
			method_keys[method_key_index++] = &method.key;
		}
	}
	if (!aot_keys_are_unique(generic_keys, program.allocator)
		|| !aot_keys_are_unique(method_keys, program.allocator)) return false;
	foreach (index, &constructor : program.constructors)
	{
		if (constructor.id != (uint)index + 1 || !constructor.name.len
			|| !aot_valid_span(constructor.span, program.source_names.len)
			|| !aot_valid_key(program, &constructor.key)
			|| !aot_valid_type(program, constructor.type_constructor)
			|| constructor.fields.len != constructor.field_types.len
			|| constructor.fields.len != constructor.field_patterns.len
			|| !aot_strings_are_unique_nonempty(
				constructor.parameters, program.allocator
			)
			|| !aot_strings_are_unique_nonempty(
				constructor.fields, program.allocator
			)
			|| !aot_constructor_key_is_coherent(program, constructor))
		{
			return false;
		}
		foreach (type_id : constructor.field_types)
		{
			if (!aot_valid_type(program, type_id)) return false;
		}
		foreach (&pattern : constructor.field_patterns)
		{
			if (!aot_valid_type_pattern(program, pattern)) return false;
		}
	}
	mitos::SymbolKey*[] constructor_keys = alloc::new_array(
		program.allocator, mitos::SymbolKey*, program.constructors.len
	);
	defer alloc::free(program.allocator, constructor_keys);
	foreach (index, &constructor : program.constructors)
		constructor_keys[(usz)index] = &constructor.key;
	if (!aot_keys_are_unique(constructor_keys, program.allocator)) return false;
	String[10] primitive_names = {
		"add", "subtract", "multiply", "divide", "remainder",
		"equal", "less", "lessEqual", "greater", "greaterEqual",
	};
	if (program.primitives.len != primitive_names.len) return false;
	foreach (index, &primitive : program.primitives)
	{
		mitos::ModuleKey core = {
			.canonical = mitos::MITOS_CORE_MODULE_CANONICAL
		};
		mitos::TypeId expected_result = index >= 5
			? mitos::TYPE_ID_BOOL : mitos::TYPE_ID_I64;
		if (primitive.id != (uint)index + 1 || !primitive.name.len
			|| primitive.name != primitive_names[(usz)index]
			|| !aot_valid_key(program, &primitive.key)
			|| primitive.key.kind != mitos::SymbolKind.SYMBOL_FUNCTION
			|| primitive.key.name != primitive.name
			|| primitive.key.arity != (uint)primitive.arity
			|| primitive.key.canonical_signature != "primitive"
			|| !mitos::module_key_equal(&primitive.key.owner, &core)
			|| primitive.operation != (mitos::DeltaPrimitiveOp)index
			|| primitive.arity != 2
			|| primitive.parameters.len != 2
			|| primitive.parameters[0] != mitos::TYPE_ID_I64
			|| primitive.parameters[1] != mitos::TYPE_ID_I64
			|| primitive.result != expected_result) return false;
	}
	foreach (span : program.spans)
	{
		if (!aot_valid_span(span, program.source_names.len)) return false;
	}
	foreach (instance_index, &instance : program.effects.instances)
	{
		mitos::DeltaEffectDescriptor* constructor =
			aot_effect_descriptor(program, instance.constructor);
		if (instance.id != (mitos::EffectId)(
				program.effects.effects.len + (usz)instance_index + 1
			)
			|| !constructor
			|| !aot_valid_key(program, &instance.key)
			|| instance.key.kind != mitos::SymbolKind.SYMBOL_EFFECT
			|| instance.key.name != constructor.key.name
			|| instance.key.arity != (uint)instance.arguments.len
			|| !mitos::module_key_equal(&instance.key.owner, &constructor.key.owner)
			|| instance.arguments.len != constructor.parameters.len
			|| !aot_effect_instance_key_signature_is_coherent(
				program, instance
			))
		{
			return false;
		}
		foreach (type_id : instance.arguments)
		{
			if (!aot_valid_type(program, type_id)) return false;
		}
	}
	if (program.effects.next_effect_id
			!= (mitos::EffectId)(
				program.effects.effects.len + program.effects.instances.len + 1
			)
		|| program.effects.next_operation_id
			!= (mitos::OperationId)(program.effects.operations.len + 1)
		|| program.effects.rows.len != program.methods.method_count)
	{
		return false;
	}
	foreach (row_index, &row : program.effects.rows)
	{
		if (row.effect_epoch != program.effects.epoch
			|| !aot_valid_key(program, &row.key)
			|| row.function_index != (usz)row_index
			|| row.function_index >= program.methods.method_count
			|| !aot_valid_effect_row(program, &row.inferred)
			|| !aot_valid_effect_row(program, &row.asserted)
			|| (!row.has_assertion
				&& (row.asserted.required.len || row.asserted.has_tail))
			|| (row.has_assertion
				&& !mitos::resolved_effect_row_satisfies(
					&row.inferred, &row.asserted
				)))
		{
			return false;
		}
	}
	usz[] operation_counts = alloc::new_array(
		program.allocator, usz, (sz)program.effects.effects.len
	);
	defer alloc::free(program.allocator, operation_counts);
	foreach (operation_index, &operation : program.effects.operations)
	{
		mitos::DeltaEffectDescriptor* effect =
			aot_effect_descriptor(program, operation.effect);
		if (operation.id != (mitos::OperationId)((usz)operation_index + 1)
			|| operation.id >= program.effects.next_operation_id
			|| !effect
			|| !operation.name.len || !aot_valid_key(program, &operation.key)
			|| operation.key.kind != mitos::SymbolKind.SYMBOL_EFFECT_OPERATION
			|| operation.key.name != operation.name
			|| operation.key.arity != (uint)operation.parameter_types.len
			|| operation.parameter_types.len > (usz)mitos::MITOS_MAX_PARAMETERS
			|| !mitos::module_key_equal(&operation.key.owner, &effect.key.owner)
			|| !aot_operation_key_signature_is_coherent(
				program, effect, operation
			)
			|| (uint)operation.host_kind
				> (uint)mitos::DeltaEffectHostKind.DELTA_EFFECT_EXTERNAL
			|| operation.host_kind != aot_expected_host_kind(effect)
			|| operation.ordered
				!= (operation.host_kind != mitos::DeltaEffectHostKind.DELTA_EFFECT_PURE)
			|| operation.parameter_patterns.len != operation.parameter_types.len
			|| !aot_valid_type_pattern(program, &operation.result_type)
			|| (operation.span && (usz)operation.span > program.spans.len))
		{
			return false;
		}
		foreach (pattern_index, &pattern : operation.parameter_types)
		{
			if (!aot_valid_type_pattern(program, pattern)
				|| !aot_effect_pattern_text_is_coherent(
					program,
					operation.parameter_patterns[(usz)pattern_index],
					pattern
				)) return false;
		}
		if (!aot_effect_pattern_text_is_coherent(
			program, operation.result_pattern, &operation.result_type
		)) return false;
		operation_counts[(usz)effect.id - 1]++;
	}
	bool[] operation_seen = alloc::new_array(
		program.allocator, bool, (sz)program.effects.operations.len
	);
	defer alloc::free(program.allocator, operation_seen);
	foreach (effect_index, &effect : program.effects.effects)
	{
		if (effect.id != (mitos::EffectId)((usz)effect_index + 1)
			|| effect.id >= program.effects.next_effect_id
			|| !effect.name.len || !aot_valid_key(program, &effect.key)
			|| effect.key.kind != mitos::SymbolKind.SYMBOL_EFFECT
			|| !mitos::source_linkage_matches(effect.name, &effect.key)
			|| effect.key.arity != (uint)effect.parameters.len
			|| effect.key.canonical_signature.len
			|| effect.parameters.len > (usz)mitos::MITOS_MAX_TYPE_ARGUMENTS
			|| !aot_strings_are_unique_nonempty(
				effect.parameters, program.allocator
			)
			|| (effect.span && (usz)effect.span > program.spans.len)
			|| operation_counts[(usz)effect_index] != effect.operations.len)
		{
			return false;
		}
		mitos::OperationId previous_operation = mitos::OPERATION_ID_INVALID;
		foreach (operation_id : effect.operations)
		{
			mitos::DeltaOperationDescriptor* operation =
				aot_operation_descriptor(program, operation_id);
			if (!operation || operation.effect != effect.id
				|| operation_seen[(usz)operation_id - 1]) return false;
			operation_seen[(usz)operation_id - 1] = true;
			if (operation_id <= previous_operation) return false;
			previous_operation = operation_id;
		}
	}
	foreach (seen : operation_seen) if (!seen) return false;
	mitos::SymbolKey*[] effect_keys = alloc::new_array(
		program.allocator, mitos::SymbolKey*, (sz)program.effects.effects.len
	);
	defer alloc::free(program.allocator, effect_keys);
	foreach (index, &effect : program.effects.effects)
	{
		effect_keys[(usz)index] = &effect.key;
	}
	mitos::SymbolKey*[] instance_keys = alloc::new_array(
		program.allocator, mitos::SymbolKey*, (sz)program.effects.instances.len
	);
	defer alloc::free(program.allocator, instance_keys);
	foreach (index, &instance : program.effects.instances)
	{
		instance_keys[(usz)index] = &instance.key;
	}
	mitos::SymbolKey*[] operation_keys = alloc::new_array(
		program.allocator, mitos::SymbolKey*, (sz)program.effects.operations.len
	);
	defer alloc::free(program.allocator, operation_keys);
	foreach (index, &operation : program.effects.operations)
	{
		operation_keys[(usz)index] = &operation.key;
	}
	if (!aot_keys_are_unique(effect_keys, program.allocator)
		|| !aot_keys_are_unique(instance_keys, program.allocator)
		|| !aot_keys_are_unique(operation_keys, program.allocator)) return false;
	return true;
}

fn MitosAotResult execute_mitos_aot(String path, Allocator allocator = mem)
{
	long? size_result = file::get_size(path);
	if (catch err = size_result)
	{
		(void)err;
		return aot_error(allocator, "unable to inspect AOT artifact");
	}
	long size = size_result;
	if (size < (long)(MITOS_AOT_MAGIC.len + 4) || (ulong)size > MITOS_AOT_MAX_BYTES)
	{
		return aot_error(allocator, "AOT artifact size is outside the supported range");
	}
	char[] storage = alloc::new_array(allocator, char, (sz)((usz)size + 1));
	defer alloc::free(allocator, storage);
	char[]? loaded = file::load_buffer(path, storage);
	if (catch err = loaded)
	{
		(void)err;
		return aot_error(allocator, "unable to read AOT artifact");
	}
	char[] bytes = loaded;
	if (bytes.len != (usz)size
		|| (String)bytes[:MITOS_AOT_MAGIC.len] != MITOS_AOT_MAGIC)
	{
		return aot_error(allocator, "invalid AOT artifact magic");
	}

	usz decode_budget = MITOS_AOT_MAX_DECODE_BYTES;
	AotReader header = {
		.allocator = allocator,
		.bytes = bytes,
		.cursor = MITOS_AOT_MAGIC.len,
		.decode_budget = &decode_budget,
	};
	uint container_major = header.u32();
	if (container_major != mitos::DELTA_AOT_CONTAINER_MAJOR)
	{
		return aot_error(allocator, "unsupported AOT artifact major version");
	}
	uint container_minor = header.u32();
	if (container_minor != mitos::DELTA_AOT_CONTAINER_MINOR)
	{
		return aot_error(
			allocator, "unsupported AOT artifact minor version"
		);
	}
	uint header_length = header.u32();
	ulong artifact_length = header.u64();
	if (header.failed || header_length != MITOS_AOT_HEADER_LENGTH
		|| artifact_length != (ulong)bytes.len
		|| header.cursor != (usz)header_length)
	{
		return aot_error(allocator, "AOT header is invalid");
	}

	mitos::DeltaTaggedRecordHeader manifest_header = {
		.tag = (mitos::DeltaRecordTag)header.u32(),
		.flags = (mitos::DeltaRecordFlags)header.u32(),
		.byte_length = header.u64(),
	};
	usz manifest_length = 0;
	if (!mitos::delta_tagged_record_header_is_valid(manifest_header)
		|| manifest_header.tag != AOT_MANIFEST
		|| manifest_header.flags != mitos::DELTA_RECORD_REQUIRED
		|| !header.bounded_length(manifest_header.byte_length, &manifest_length))
	{
		return aot_error(allocator, "AOT manifest must be the first required record");
	}
	AotReader manifest_reader = {
		.allocator = allocator,
		.bytes = bytes[header.cursor:manifest_length],
		.decode_budget = &decode_budget,
	};
	header.cursor += manifest_length;
	AotManifest manifest = aot_read_manifest(&manifest_reader);
	defer manifest.deinit(allocator);
	if (manifest_reader.failed || manifest_reader.cursor != manifest_reader.bytes.len
		|| !aot_manifest_is_supported(&manifest))
	{
		return aot_error(
			allocator,
			manifest_reader.failed
				? manifest_reader.diagnostic
				: "AOT manifest is unsupported or noncanonical"
		);
	}

	AotReader scan = header;
	uint previous_tag = (uint)AOT_MANIFEST;
	usz record_count = 1;
	while (scan.cursor < scan.bytes.len)
	{
		mitos::DeltaTaggedRecordHeader record_header = {
			.tag = (mitos::DeltaRecordTag)scan.u32(),
			.flags = (mitos::DeltaRecordFlags)scan.u32(),
			.byte_length = scan.u64(),
		};
		usz record_length = 0;
		mitos::DeltaRecordFlags manifested_flags = (mitos::DeltaRecordFlags)0;
		if (!mitos::delta_tagged_record_header_is_valid(record_header)
			|| (uint)record_header.tag <= previous_tag
			|| !aot_manifest_record_flags(
				&manifest, (uint)record_header.tag, &manifested_flags
			)
			|| record_header.flags != manifested_flags
			|| !scan.bounded_length(record_header.byte_length, &record_length))
		{
			return aot_error(
				allocator,
				"AOT record order, flags, manifest entry, or length is invalid"
			);
		}
		if (!aot_known_record((uint)record_header.tag)
			&& record_header.flags == mitos::DELTA_RECORD_REQUIRED)
		{
			return aot_error(allocator, "AOT contains an unknown required record");
		}
		if (aot_known_record((uint)record_header.tag))
		{
			mitos::DeltaFeatureBits prerequisites =
				aot_record_prerequisites((uint)record_header.tag);
			if (prerequisites
				& ~(manifest.features.required | manifest.features.optional))
			{
				return aot_error(
					allocator, "AOT record feature prerequisite is absent"
				);
			}
		}
		scan.cursor += record_length;
		previous_tag = (uint)record_header.tag;
		record_count++;
		if (record_count > MITOS_AOT_MAX_RECORDS)
		{
			return aot_error(allocator, "AOT record count exceeds its limit");
		}
	}
	if (scan.failed || scan.cursor != scan.bytes.len
		|| record_count
			!= manifest.required_records.len + manifest.optional_records.len)
	{
		return aot_error(
			allocator, "AOT has missing, duplicate, truncated, or trailing records"
		);
	}

	mitos::DeltaProgram program = {
		.allocator = allocator,
		.runtime_identity = mitos::new_runtime_identity(),
		.schema = manifest.schema,
		.feature_manifest = manifest.features,
	};
	defer program.deinit();
	DeltaExecutableImage image;
	defer image.deinit();
	while (header.cursor < header.bytes.len)
	{
		mitos::DeltaRecordTag tag = (mitos::DeltaRecordTag)header.u32();
		mitos::DeltaRecordFlags flags = (mitos::DeltaRecordFlags)header.u32();
		ulong encoded_length = header.u64();
		(void)flags;
		usz record_length = 0;
		if (!header.bounded_length(encoded_length, &record_length))
		{
			return aot_error(allocator, header.diagnostic);
		}
		AotReader record = {
			.allocator = allocator,
			.bytes = bytes[header.cursor:record_length],
			.decode_budget = &decode_budget,
		};
		header.cursor += record_length;
		switch ((uint)tag)
		{
			case (uint)AOT_MODULE: aot_read_module(&record, &program);
			case (uint)AOT_TYPES: aot_read_types(&record, &program);
			case (uint)AOT_METHODS: aot_read_methods(&record, &program);
			case (uint)AOT_CONSTRUCTORS: aot_read_constructors(&record, &program);
			case (uint)AOT_PRIMITIVES: aot_read_primitives(&record, &program);
			case (uint)AOT_SPANS: aot_read_spans(&record, &program);
			case (uint)AOT_EFFECTS: aot_read_effects(&record, &program);
			case (uint)AOT_SOURCE_MODULES: aot_read_source_modules(&record, &program);
			case (uint)AOT_EXECUTABLE_NET:
				if (!validate_aot_metadata(&program)) return aot_error(allocator, "AOT metadata is invalid");
				image = aot_read_executable_net_image(&record, &program);
			default:
				record.cursor = record.bytes.len;
		}
		if (record.failed || record.cursor != record.bytes.len)
		{
			return aot_error(
				allocator,
				record.failed
					? record.diagnostic
					: "AOT known record has trailing bytes"
			);
		}
	}
	if (header.failed || header.cursor != bytes.len
		|| !image.entry_initialized)
	{
		return aot_error(
			allocator,
			header.failed
				? header.diagnostic
				: "AOT is missing its executable Delta-net image"
		);
	}
	DeltaNetExecution execution;
	bool initialized = execution.init(&program, &image, allocator);
	defer execution.deinit();
	DeltaReductionStatus status = initialized ? execution.drive() : DELTA_REDUCTION_RULE_ERROR;
	MitosAotResult result;
	if (status == DELTA_REDUCTION_DONE)
	{
		result = { .status = COMPLETE, .result = execution.formatted.copy(allocator), .allocator = allocator };
	}
	else
	{
		String message = execution.runtime.diagnostic.message.len
			? execution.runtime.diagnostic.message : execution.reduction.diagnostic;
		if (!message.len) message = status == DELTA_REDUCTION_BLOCKED
			? "AOT execution suspended without an embedding scheduler"
			: "AOT executable Delta-net reduction failed";
		result = aot_error_at(allocator, message, execution.runtime.diagnostic.span);
  DeltaNetExternalRequest request;
  if (status == DELTA_REDUCTION_BLOCKED && delta_net_request_peek(&execution.runtime, &request))
		{
   uint span = request.span;
			if (span && span <= program.spans.len) result.diagnostic_span = program.spans[span - 1];
		}
	}
	if (result.diagnostic_span.source_id && result.diagnostic_span.source_id <= program.source_names.len)
	{
		result.diagnostic_source = program.source_names[result.diagnostic_span.source_id - 1].copy(allocator);
	}
	return result;
}
