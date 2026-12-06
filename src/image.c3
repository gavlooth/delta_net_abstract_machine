module mito;
import std::io;
import std::io::file;
import std::os::posix;
import libc;

extern fn CInt fsync(CInt fd);

// Writes `bytes` to `path` via a sibling temporary file + fsync + atomic rename
// so an interrupted write or ENOSPC never truncates an existing file.
fn void? save_atomically(String path, char[] bytes)
{
	@pool()
	{
		String temp_path = string::tformat("%s.mito-tmp.%d", path, (int)posix::getpid());
		File out = file::open(temp_path, "wb")!;
		bool closed = false;
		defer if (!closed)
		{
			(void)out.close();
			(void)file::delete(temp_path);
		}
		if (bytes.len > 0) out.write(bytes)!;
		out.flush()!;
		(void)fsync(libc::fileno(out.file));
		out.close()!;
		closed = true;
		if (libc::rename(temp_path.zstr_tcopy(), path.zstr_tcopy()) != 0)
		{
			(void)file::delete(temp_path);
			return io::GENERAL_ERROR~;
		}
	};
}

// A program image: Definitions, and optionally a net to reduce, written to a
// file as they are in memory. Both hold indexes and offsets only, never
// addresses, so loading reads each table and the net's cells straight into
// place, with no work per node, and then checks checksums over what it read.
//
// The file is an ImageHeader, then these sections, each the raw bytes of one
// table: Definitions.text, types, functions, methods, parameter_types,
// type_arguments, variable_words and body_cells, then the entries and the words of
// Definitions.arrays; with a net,
// then its cells, its free lists by cell count and their counts, the lengths of the names of its
// free variables, those names' bytes one after another, and the entries and
// the words of its store; last, the extra bytes the writer gave, if any, which
// the image keeps without reading them (the translator puts its names there).
// Numbers are in the machine's byte order.

// 5 (calls that end the run): a generic function records whether it ends the run.
// 5 (types that take a parameter): a type's entry holds its instance's type and argument and the type of its arrays.
// 6: both.
// 7 (types that take several parameters): an instance's arguments are a table of their own, and a type's entry
//   holds where they start, its number of parameters and the links between the instances of one type.
// 8 (type variables written more than once in a method's head): a table of their places, and a method's entry
//   holds where its own start.
// 9 (array update): nets and method bodies may hold UPDATE nodes, and the translator's names a run site of `with`.
const uint IMAGE_FORMAT_VERSION = 9;
const uint IMAGE_BYTE_ORDER = 0x0102_0304;
const String IMAGE_MAGIC = "MITOIMG";

// Why a file was refused; `image_fault_message` says it in words.
faultdef IMAGE_NOT_AN_IMAGE, IMAGE_OTHER_FORMAT, IMAGE_TRUNCATED, IMAGE_TOO_LONG, IMAGE_WRONG_CHECKSUM,
	IMAGE_TOO_LARGE, IMAGE_HAS_NO_NET;

// The sizes of one array store in an image.
struct ImageStore
{
	uint array_count;
	uint word_count;
	uint first_free_array;
	uint arrays_in_use;
	uint[WORD_SIZE_CLASSES] first_free_block;
}

const IMAGE_RECORD_KINDS = 7;

// Every field is 8 or 4 bytes and the 4-byte ones come in an even number after
// the 8-byte ones, so the header has no padding and every byte of it is checksummed.
struct ImageHeader
{
	char[8] magic;                          // IMAGE_MAGIC and a zero byte
	ulong file_size;                        // the header and every section
	ulong definitions_checksum;             // of the header with both checksums 0, then of the definitions' sections
	ulong net_checksum;                     // of the net's sections
	ulong extra_bytes;                      // of the extra section, after the net's
	ulong extra_checksum;                   // of the extra section
	uint version;                           // IMAGE_FORMAT_VERSION
	uint byte_order;                        // IMAGE_BYTE_ORDER as the writer stored it
	uint[IMAGE_RECORD_KINDS] record_sizes;  // of Cell, TypeDefinition, GenericFunction, Method, TypeIndex, StoredArray
	                                        // and the words of type variables
	uint has_net;                           // 1 when the net's sections follow the definitions'
	uint type_argument_count;
	uint variable_word_count;
	uint text_bytes;
	uint type_count;
	uint function_count;
	uint method_count;
	uint parameter_type_count;
	uint body_cell_count;
	ImageStore definitions_store;
	uint net_cells;
	uint net_free_list_count;
	uint net_name_count;
	uint net_name_bytes;
	ImageStore net_store;
}

fn String image_fault_message(fault problem)
{
	if (problem == IMAGE_NOT_AN_IMAGE) return "not a Mito image: the file does not begin with the image's magic bytes";
	if (problem == IMAGE_OTHER_FORMAT) return "the image was written in another format version, byte order or record layout than this build reads";
	if (problem == IMAGE_TRUNCATED) return "the image is truncated: the file is shorter than its header says";
	if (problem == IMAGE_TOO_LONG) return "the image file is longer than its header says";
	if (problem == IMAGE_WRONG_CHECKSUM) return "the image is corrupt: a checksum or a size in it does not match its contents";
	if (problem == IMAGE_TOO_LARGE) return "the image holds more cells or stored arrays than this build reserves room for";
	if (problem == IMAGE_HAS_NO_NET) return "the image holds no net to reduce";
	return "the image file could not be opened, read or written";
}

fn void image_record_sizes(uint[IMAGE_RECORD_KINDS]* sizes) @private
{
	*sizes = { Cell::size, TypeDefinition::size, GenericFunction::size, Method::size, TypeIndex::size, StoredArray::size,
		ushort::size };
}

// FNV-1a over 64-bit words, with a shift that folds the high bits down, then
// over the bytes left; the length goes in last.
const ulong CHECKSUM_START = 0xcbf2_9ce4_8422_2325;
const ulong CHECKSUM_PRIME = 0x0000_0100_0000_01b3;

fn ulong checksum_add(ulong hash, char[] bytes) @private
{
	usz words = bytes.len / 8;
	for (usz word = 0; word < words; word++)
	{
		hash = (hash ^ mem::load((ulong*)&bytes[word * 8], 1)) * CHECKSUM_PRIME;
		hash ^= hash >> 32;
	}
	for (usz at = words * 8; at < bytes.len; at++) hash = (hash ^ bytes[at]) * CHECKSUM_PRIME;
	return (hash ^ bytes.len) * CHECKSUM_PRIME;
}

// The bytes of `count` values from `ptr`.
macro char[] @bytes_of(ptr, count) @private => count == 0 ? (char[]){} : ((char*)ptr)[:(usz)count * @sizeof(*ptr)];

// The definitions have 10 tables, more than a net's 7; each is one section.
const IMAGE_MOST_SECTIONS = 10;

// Byte ranges of tables, in file order.
struct ImageSections @private
{
	char[][IMAGE_MOST_SECTIONS] sections;
	uint count;
}

fn void ImageSections.add(&self, char[] bytes)
{
	self.sections[self.count++] = bytes;
}

fn void ImageSections.add_store(&self, ArrayStore* store)
{
	self.add(@bytes_of(store.arrays, store.array_count));
	self.add(@bytes_of(store.words, store.word_count));
}

fn ulong ImageSections.checksum(&self, ulong start)
{
	ulong checksum = start;
	for (uint section = 0; section < self.count; section++) checksum = checksum_add(checksum, self.sections[section]);
	return checksum;
}

fn ImageSections definition_sections(Definitions* definitions) @private
{
	ImageSections sections;
	sections.add(@bytes_of(definitions.text.entries, definitions.text.len()));
	sections.add(@bytes_of(definitions.types.entries, definitions.types.len()));
	sections.add(@bytes_of(definitions.functions.entries, definitions.functions.len()));
	sections.add(@bytes_of(definitions.methods.entries, definitions.methods.len()));
	sections.add(@bytes_of(definitions.parameter_types.entries, definitions.parameter_types.len()));
	sections.add(@bytes_of(definitions.type_arguments.entries, definitions.type_arguments.len()));
	sections.add(@bytes_of(definitions.variable_words.entries, definitions.variable_words.len()));
	sections.add(@bytes_of(definitions.body_cells.entries, definitions.body_cells.len()));
	sections.add_store(&definitions.arrays);
	return sections;
}

fn ImageSections net_sections(Net* net, uint[] name_lengths, char[] name_bytes) @private
{
	return net_sections_for_checksum(net, (uint)net.first_free_node_by_cell_count.len, name_lengths, name_bytes);
}

fn ImageSections net_sections_for_checksum(Net* net, uint free_list_count, uint[] name_lengths, char[] name_bytes) @private
{
	ImageSections sections;
	sections.add(@bytes_of(net.cells, net.used));
	sections.add(@bytes_of(net.first_free_node_by_cell_count.ptr, free_list_count));
	sections.add(@bytes_of(net.free_node_counts.ptr, free_list_count));
	sections.add(@bytes_of(name_lengths.ptr, name_lengths.len));
	sections.add(name_bytes);
	sections.add_store(&net.arrays);
	return sections;
}

// The checksum of the header with both checksums 0.
fn ulong ImageHeader.own_checksum(self)
{
	self.definitions_checksum = 0;
	self.net_checksum = 0;
	return checksum_add(CHECKSUM_START, @bytes_of(&self, 1));
}

fn ImageStore image_store_of(ArrayStore* store) @private
{
	return { store.array_count, store.word_count, store.first_free_array, store.arrays_in_use, store.first_free_block };
}

fn ulong ImageHeader.definitions_end(&self)
{
	uint[IMAGE_RECORD_KINDS] sizes;
	image_record_sizes(&sizes);
	return ImageHeader::size + (ulong)self.text_bytes + (ulong)self.type_count * sizes[1]
		+ (ulong)self.function_count * sizes[2] + (ulong)self.method_count * sizes[3]
		+ (ulong)self.parameter_type_count * sizes[4] + (ulong)self.type_argument_count * sizes[4]
		+ (ulong)self.variable_word_count * sizes[6] + (ulong)self.body_cell_count * sizes[0]
		+ (ulong)self.definitions_store.array_count * sizes[5] + (ulong)self.definitions_store.word_count * long::size;
}

fn ulong ImageHeader.net_end(&self)
{
	if (!self.has_net) return self.definitions_end();
	return self.definitions_end() + (ulong)self.net_cells * Cell::size + 2 * (ulong)self.net_free_list_count * uint::size
		+ (ulong)self.net_name_count * uint::size + (ulong)self.net_name_bytes
		+ (ulong)self.net_store.array_count * StoredArray::size + (ulong)self.net_store.word_count * long::size;
}

fn ulong ImageHeader.expected_file_size(&self) => self.net_end() + self.extra_bytes;

// Writes `definitions` and, when given, `net` and `extra` to the file at
// `path` as an image. The net must not be in a reduction on several agents.
fn void? write_image(String path, Definitions* definitions, Net* net = null, char[] extra = {})
{
	assert(!net || !net.together, "A net is written between reductions");
	@pool()
	{
		uint name_count = net ? (uint)net.names.len() : 0;
		uint[] name_lengths = mem::temp_array(uint, name_count);
		DString name_bytes;
		name_bytes.init(tmem);
		for (uint name = 0; name < name_count; name++)
		{
			name_lengths[name] = (uint)net.names[name].len;
			name_bytes.append(net.names[name]);
		}
		if (definitions.text.len() > uint::max || definitions.types.len() > 65536 || definitions.functions.len() > uint::max
			|| definitions.methods.len() > uint::max || definitions.parameter_types.len() > uint::max
			|| definitions.type_arguments.len() > uint::max || definitions.variable_words.len() > uint::max
			|| definitions.body_cells.len() > uint::max || name_bytes.len() > uint::max)
		{
			return IMAGE_TOO_LARGE~;
		}
		ImageHeader header = {
			.version = IMAGE_FORMAT_VERSION,
			.byte_order = IMAGE_BYTE_ORDER,
			.has_net = net ? 1 : 0,
			.text_bytes = (uint)definitions.text.len(),
			.type_count = (uint)definitions.types.len(),
			.function_count = (uint)definitions.functions.len(),
			.method_count = (uint)definitions.methods.len(),
			.parameter_type_count = (uint)definitions.parameter_types.len(),
			.type_argument_count = (uint)definitions.type_arguments.len(),
			.variable_word_count = (uint)definitions.variable_words.len(),
			.body_cell_count = (uint)definitions.body_cells.len(),
			.definitions_store = image_store_of(&definitions.arrays),
			.extra_bytes = extra.len,
			.extra_checksum = checksum_add(CHECKSUM_START, extra),
		};
		header.magic[:IMAGE_MAGIC.len] = IMAGE_MAGIC[..];
		image_record_sizes(&header.record_sizes);
		ImageSections definition_parts = definition_sections(definitions);
		ImageSections net_parts;
		if (net)
		{
			header.net_cells = net.used;
			header.net_free_list_count = (uint)net.first_free_node_by_cell_count.len;
			header.net_name_count = name_count;
			header.net_name_bytes = (uint)name_bytes.len();
			header.net_store = image_store_of(&net.arrays);
			net_parts = net_sections(net, name_lengths, (char[])name_bytes.str_view());
		}
		header.file_size = header.expected_file_size();
		header.definitions_checksum = definition_parts.checksum(header.own_checksum());
		header.net_checksum = net_parts.checksum(CHECKSUM_START);

		String temp_path = string::tformat("%s.mito-tmp.%d", path, (int)posix::getpid());
		File image = file::open(temp_path, "wb")!;
		bool closed = false;
		defer if (!closed)
		{
			(void)image.close();
			(void)file::delete(temp_path);
		}
		image.write(@bytes_of(&header, 1))!;
		for (uint section = 0; section < definition_parts.count; section++) image.write(definition_parts.sections[section])!;
		for (uint section = 0; section < net_parts.count; section++) image.write(net_parts.sections[section])!;
		if (extra.len) image.write(extra)!;
		image.flush()!;
		(void)fsync(libc::fileno(image.file));
		image.close()!;
		closed = true;
		if (libc::rename(temp_path.zstr_tcopy(), path.zstr_tcopy()) != 0)
		{
			(void)file::delete(temp_path);
			return io::GENERAL_ERROR~;
		}
	};
}

// Reads exactly `bytes.len` bytes, or fails with IMAGE_TRUNCATED.
fn void? read_exactly(File* image, char[] bytes) @private
{
	usz done = 0;
	while (done < bytes.len)
	{
		sz read = image.read(bytes[done..])!;
		if (read <= 0) return IMAGE_TRUNCATED~;
		done += (usz)read;
	}
}

// Sets the list `list` points to to `count` entries read from the image into its storage.
macro void? @read_list(File* image, list, uint count) @private
{
	list.clear();
	if (count == 0) return;
	list.reserve(count);
	read_exactly(image, @bytes_of(list.entries, count))!;
	list.size = count;
}

// Fills the empty `store` with the sizes of `sizes` and reads its entries and words.
fn void? read_store(File* image, ArrayStore* store, ImageStore* sizes) @private
{
	if (sizes.array_count > MAX_STORED_ARRAYS || sizes.word_count > MAX_STORED_WORDS) return IMAGE_TOO_LARGE~;
	if (sizes.array_count == 0 && sizes.word_count > 0) return IMAGE_WRONG_CHECKSUM~;
	if (sizes.array_count > 0)
	{
		store.ensure_mapped();
	}
	read_exactly(image, @bytes_of(store.arrays, sizes.array_count))!;
	read_exactly(image, @bytes_of(store.words, sizes.word_count))!;
	for (uint i = 0; i < sizes.array_count; i++)
	{
		StoredArray entry = store.arrays[i];
		if (entry.references == 0) continue;
		if (entry.length > (1u << 31)) return IMAGE_WRONG_CHECKSUM~;
		if (entry.length > 0 && (entry.size_class >= WORD_SIZE_CLASSES
			|| (ulong)entry.first_word + words_of(entry.element_kind, entry.length) > sizes.word_count))
		{
			return IMAGE_WRONG_CHECKSUM~;
		}
	}
	store.array_count = sizes.array_count;
	store.word_count = sizes.word_count;
	store.first_free_array = sizes.first_free_array;
	store.arrays_in_use = sizes.arrays_in_use;
	store.first_free_block = sizes.first_free_block;
}

// Loads the image at `path` into `definitions` and, when `net` is given, into
// `net`, whose calls then select from `definitions`. Both are initialized here
// and must not hold anything; after a failure they are freed and empty. The
// net reserves `reserved_cells` cells, at least as many as the image's net
// uses. When `extra` is given, it receives the image's extra section, checked
// against its checksum and allocated with `mem` (empty when the image has none).
fn void? load_image(String path, Definitions* definitions, Net* net = null, uint reserved_cells = DEFAULT_RESERVED_CELLS,
	char[]* extra = null)
{
	return load_image_at_offset(path, 0, 0, definitions, net, reserved_cells, extra);
}

// Loads an image embedded inside `path` starting at `offset` with byte length `length`
// (or the entire file when `offset == 0 && length == 0`).
fn void? load_image_at_offset(String path, ulong offset, ulong length, Definitions* definitions, Net* net = null,
	uint reserved_cells = DEFAULT_RESERVED_CELLS, char[]* extra = null)
{
	definitions.init();
	if (net) net.init(reserved_cells);
	if (extra) *extra = {};
	if (catch problem = read_image(path, offset, length, definitions, net, extra))
	{
		definitions.free();
		if (net) net.free();
		if (extra)
		{
			mem::free(extra.ptr);
			*extra = {};
		}
		return problem~;
	}
	if (net) net.definitions = definitions;
}

fn void? read_image(String path, ulong offset, ulong length, Definitions* definitions, Net* net, char[]* extra) @private
{
	File image = file::open(path, "rb")!;
	defer (void)image.close();
	ulong total_size = (ulong)image.size()!;
	if (offset > total_size || length > total_size - offset) return IMAGE_TRUNCATED~;
	ulong file_size = length > 0 ? length : total_size - offset;
	if (offset > 0) image.seek((long)offset)!;
	ImageHeader header;
	if (file_size < header.magic.len) return file_size == 0 ? IMAGE_TRUNCATED~ : IMAGE_NOT_AN_IMAGE~;
	read_exactly(&image, @bytes_of(&header.magic, 1))!;
	if ((String)header.magic[:IMAGE_MAGIC.len] != IMAGE_MAGIC || header.magic[IMAGE_MAGIC.len] != 0) return IMAGE_NOT_AN_IMAGE~;
	if (file_size < ImageHeader::size) return IMAGE_TRUNCATED~;
	read_exactly(&image, @bytes_of(&header, 1)[header.magic.len..])!;
	uint[IMAGE_RECORD_KINDS] record_sizes;
	image_record_sizes(&record_sizes);
	bool same_layout = true;
	foreach (index, size : record_sizes) same_layout = same_layout && header.record_sizes[index] == size;
	if (header.version != IMAGE_FORMAT_VERSION || header.byte_order != IMAGE_BYTE_ORDER || !same_layout) return IMAGE_OTHER_FORMAT~;
	// The sizes bound every count by the file's length before anything is allocated.
	// Use subtraction instead of addition to avoid 64-bit wraparound on `extra_bytes`.
	ulong net_end = header.net_end();
	if (header.has_net > 1 || header.file_size < net_end || header.extra_bytes != header.file_size - net_end
		|| header.extra_bytes > (ulong)sz::max)
	{
		return IMAGE_WRONG_CHECKSUM~;
	}
	if (header.type_count < BUILT_IN_TYPE_COUNT || header.type_count > 65536) return IMAGE_WRONG_CHECKSUM~;
	if (file_size < header.file_size) return IMAGE_TRUNCATED~;
	if (file_size > header.file_size) return IMAGE_TOO_LONG~;
	if (net && !header.has_net) return IMAGE_HAS_NO_NET~;
	if (net && header.net_cells < 2) return IMAGE_WRONG_CHECKSUM~;
	if (net && header.net_cells > net.capacity) return IMAGE_TOO_LARGE~;

	@read_list(&image, &definitions.text, header.text_bytes)!;
	@read_list(&image, &definitions.types, header.type_count)!;
	@read_list(&image, &definitions.functions, header.function_count)!;
	@read_list(&image, &definitions.methods, header.method_count)!;
	@read_list(&image, &definitions.parameter_types, header.parameter_type_count)!;
	@read_list(&image, &definitions.type_arguments, header.type_argument_count)!;
	@read_list(&image, &definitions.variable_words, header.variable_word_count)!;
	@read_list(&image, &definitions.body_cells, header.body_cell_count)!;
	read_store(&image, &definitions.arrays, &header.definitions_store)!;
	if (definition_sections(definitions).checksum(header.own_checksum()) != header.definitions_checksum) return IMAGE_WRONG_CHECKSUM~;
	if (net) read_net(&image, &header, net)!;
	if (!extra || header.extra_bytes == 0) return;
	if (!net) image.seek((long)(offset + header.net_end()))!;
	*extra = mem::new_array(char, (sz)header.extra_bytes);
	read_exactly(&image, *extra)!;
	if (checksum_add(CHECKSUM_START, *extra) != header.extra_checksum) return IMAGE_WRONG_CHECKSUM~;
}

// Reads the net's sections, which follow the definitions', into the empty `net`.
fn void? read_net(File* image, ImageHeader* header, Net* net) @private
{
	@pool()
	{
		uint[] name_lengths = mem::temp_array(uint, header.net_name_count);
		char[] name_bytes = mem::temp_array(char, header.net_name_bytes);
		read_exactly(image, @bytes_of(net.cells, header.net_cells))!;
		net.used = header.net_cells;
		// Compiled MIR rules index free lists up to FREE_LISTS_FROM_THE_START without bounds checks.
		usz free_list_len = max((usz)header.net_free_list_count, (usz)FREE_LISTS_FROM_THE_START);
		if (free_list_len != net.first_free_node_by_cell_count.len)
		{
			mem::free(net.first_free_node_by_cell_count);
			mem::free(net.free_node_counts);
			net.first_free_node_by_cell_count = mem::new_array(uint, (sz)free_list_len);
			net.free_node_counts = mem::new_array(uint, (sz)free_list_len);
		}
		else
		{
			net.first_free_node_by_cell_count[..] = 0;
			net.free_node_counts[..] = 0;
		}
		read_exactly(image, @bytes_of(net.first_free_node_by_cell_count.ptr, header.net_free_list_count))!;
		read_exactly(image, @bytes_of(net.free_node_counts.ptr, header.net_free_list_count))!;
		read_exactly(image, @bytes_of(name_lengths.ptr, header.net_name_count))!;
		read_exactly(image, name_bytes)!;
		read_store(image, &net.arrays, &header.net_store)!;
		if (net_sections_for_checksum(net, header.net_free_list_count, name_lengths, name_bytes).checksum(CHECKSUM_START) != header.net_checksum)
		{
			return IMAGE_WRONG_CHECKSUM~;
		}
		usz at = 0;
		foreach (length : name_lengths)
		{
			if (at + length > name_bytes.len) return IMAGE_WRONG_CHECKSUM~;
			net.names.push(((String)name_bytes[at:length]).copy(mem));
			at += length;
		}
		if (at != name_bytes.len) return IMAGE_WRONG_CHECKSUM~;
	};
}
