module mito;
import std::os::posix;
import std::atomic;
import std::thread;

// Arrays whose elements are all plain values live here, outside the net; the
// net holds STORED_ARRAY nodes that refer to them by index. Texts live here as
// well, as entries of the kind TEXT that TEXT nodes refer to. Like the net and
// the definitions, the store holds indexes and offsets only, never memory
// addresses, so it can be written to a file with them.
//
// Every element of an array is one 64-bit word, read by the array's element
// kind. A text's entry holds its UTF-8 bytes, eight to a word, and its length
// is the number of bytes.
enum StoredElementKind : char
{
	NUMBER,                      // the I64 itself
	CONSTRUCTOR_WITHOUT_FIELDS,  // the type index shifted left by 16, then the tag
	F64,                         // the F64's bits
	TEXT,                        // a text, not an array: its bytes
}

struct StoredArray
{
	uint first_word;            // index into ArrayStore.words; for a free entry, the next free entry plus one
	uint length;                // elements, or a text's bytes
	uint references;            // nodes that refer to it; 0 for a free entry
	TypeIndex element_type;
	StoredElementKind element_kind;
	char size_class;            // it has 1 << size_class words when `length` > 0
}

// The words an entry of `length` elements or bytes takes.
fn uint words_of(StoredElementKind kind, uint length) @inline => kind == TEXT ? (length + 7) / 8 : length;

// Words are handed out in blocks of a power of two, each size with its own free
// list, linked through the first word of each free block.
const uint WORD_SIZE_CLASSES = 32;

// The entries and the words each live in one reserved address range that never
// moves, so that several agents can read an array while another one adds one.
// The ranges are reserved when the first array is added; pages become memory
// only when they are first written. The thread sanitizer keeps shadow memory
// for every reserved range, so its builds reserve less.
const ulong MAX_STORED_ARRAYS = env::THREAD_SANITIZER ??? 1ul << 16 : uint::max;
const ulong MAX_STORED_WORDS = env::THREAD_SANITIZER ??? 1ul << 18 : uint::max;

// Portable address-space reservation without upfront backing (Linux MAP_NORESERVE, 0 elsewhere).
const CInt MAP_NORESERVE = env::LINUX ? 0x4000 : 0;

struct ArrayStore
{
	StoredArray* arrays;                          // `array_count` entries, free ones included
	long* words;                                  // `word_count` words, free blocks included
	usz arrays_reserved_bytes;
	usz words_reserved_bytes;
	uint array_count;
	uint word_count;
	uint first_free_array;                        // plus one; 0 for none
	uint[WORD_SIZE_CLASSES] first_free_block;     // by size class, the block's first word plus one; 0 for none
	uint arrays_in_use;
	bool shared;                                  // several agents use the store: adding and giving back take `lock`
	bool lock;
}

fn void ArrayStore.init(&self)
{
	*self = {};
}

fn void ArrayStore.free(&self)
{
	if (self.arrays) posix::munmap(self.arrays, self.arrays_reserved_bytes);
	if (self.words) posix::munmap(self.words, self.words_reserved_bytes);
	*self = {};
}

// Address space for `bytes`, or an abort when there is none.
fn void* reserve_address_space(usz bytes, String what)
{
	void* range = posix::mmap(null, bytes, posix::PROT_READ | posix::PROT_WRITE,
		posix::MAP_PRIVATE | posix::MAP_ANONYMOUS | MAP_NORESERVE, -1, 0);
	if (range == posix::MAP_FAILED) abort("Could not reserve address space for %s", what);
	return range;
}

// Reserves up to `bytes` of virtual address space, stepping down on constrained
// environments (e.g. Valgrind or containers with tight virtual-memory caps).
fn void* reserve_address_space_flexible(usz bytes, String what, usz* reserved)
{
	usz attempt = bytes;
	for (uint tries = 0; tries < 16 && attempt >= (1ul << 20); tries++)
	{
		void* range = posix::mmap(null, attempt, posix::PROT_READ | posix::PROT_WRITE,
			posix::MAP_PRIVATE | posix::MAP_ANONYMOUS | MAP_NORESERVE, -1, 0);
		if (range != posix::MAP_FAILED)
		{
			*reserved = attempt;
			return range;
		}
		attempt /= 4;
	}
	abort("Could not reserve address space for %s", what);
}

fn void ArrayStore.ensure_mapped(&self)
{
	if (self.arrays) return;
	self.arrays = reserve_address_space_flexible((usz)MAX_STORED_ARRAYS * StoredArray::size,
		"stored arrays", &self.arrays_reserved_bytes);
	self.words = reserve_address_space_flexible((usz)MAX_STORED_WORDS * long::size,
		"stored array words", &self.words_reserved_bytes);
}

fn void ArrayStore.reset(&self)
{
	self.array_count = 0;
	self.word_count = 0;
	self.first_free_array = 0;
	self.arrays_in_use = 0;
	self.first_free_block = {};
}

// The entries and the words of the arrays, in index order.
fn StoredArray[] ArrayStore.entries(&self) => self.arrays ? self.arrays[:self.array_count] : {};
fn long[] ArrayStore.all_words(&self) => self.words ? self.words[:self.word_count] : {};

// Runs the body holding the store's lock when several agents use the store.
macro void ArrayStore.@while_locked(&self; @body)
{
	if (!self.shared)
	{
		@body();
		return;
	}
	for (uint attempt = 0; ; attempt++)
	{
		if (!@atomic_load(self.lock, RELAXED) && !mem::compare_exchange(&self.lock, false, true, ACQUIRE, RELAXED)) break;
		if (attempt % 64 == 63) thread::yield();
	}
	@body();
	@atomic_store(self.lock, false, RELEASE);
}

// The smallest size class whose blocks hold `length` words.
fn char size_class_of(uint length) @inline
{
	char size_class = 0;
	while ((1u << size_class) < length) size_class++;
	return size_class;
}

// A new array of `length` elements, or a text of `length` bytes, with no
// reference yet: the caller adds the first one. At most 2^31 elements or
// bytes, 2^32 - 1 words in all and 2^32 - 1 entries.
fn uint ArrayStore.add(&self, TypeIndex element_type, StoredElementKind element_kind, uint length)
{
	if (length > 1u << 31) abort("A stored array has at most 2^31 elements, a text 2^31 bytes");
	StoredArray entry = { .length = length, .element_type = element_type, .element_kind = element_kind };
	uint array;
	self.@while_locked()
	{
		self.ensure_mapped();
		if (length > 0)
		{
			entry.size_class = size_class_of(words_of(element_kind, length));
			entry.first_word = self.take_block(entry.size_class);
		}
		self.arrays_in_use++;
		if (self.first_free_array)
		{
			array = self.first_free_array - 1;
			self.first_free_array = self.arrays[array].first_word;
		}
		else
		{
			if (self.array_count >= MAX_STORED_ARRAYS) abort("The store holds at most 2^32 - 1 arrays");
			array = self.array_count++;
		}
		self.arrays[array] = entry;
	};
	return array;
}

fn uint ArrayStore.take_block(&self, char size_class)
{
	if (self.first_free_block[size_class])
	{
		uint block = self.first_free_block[size_class] - 1;
		self.first_free_block[size_class] = (uint)self.words[block];
		return block;
	}
	uint words = 1u << size_class;
	if ((ulong)self.word_count + words > MAX_STORED_WORDS) abort("The store holds at most 2^32 - 1 words");
	uint block = self.word_count;
	self.word_count += words;
	return block;
}

// A copy of `array` of `other`, with no reference yet. Only the entry's fields
// that do not change while it is in use are read, not its count, which other
// agents may change meanwhile.
fn uint ArrayStore.copy_from(&self, ArrayStore* other, uint array)
{
	StoredArray* original = &other.arrays[array];
	uint copy = self.add(original.element_type, original.element_kind, original.length);
	for (uint word = 0; word < words_of(original.element_kind, original.length); word++)
	{
		*self.word(copy, word) = *other.word(array, word);
	}
	return copy;
}

fn long* ArrayStore.word(&self, uint array, uint element) @inline
{
	return &self.words[(usz)self.arrays[array].first_word + element];
}

// A new text of `bytes`, with no reference yet.
fn uint ArrayStore.add_text(&self, String bytes)
{
	if (bytes.len > (1ul << 31)) abort("A text has at most 2^31 bytes");
	uint text = self.add(TEXT_TYPE, TEXT, (uint)bytes.len);
	if (bytes.len > 0)
	{
		// Zero the final word so trailing padding bytes from reused blocks never leak into images.
		*self.word(text, words_of(TEXT, (uint)bytes.len) - 1) = 0;
		((char[])self.text(text))[..] = bytes[..];
	}
	return text;
}

// The bytes of the text `text`. Reads only the entry's fields that do not
// change while it is in use, not its count, which other agents change.
fn String ArrayStore.text(&self, uint text) @inline
{
	uint length = self.arrays[text].length;
	if (length == 0) return "";
	return (String)((char*)&self.words[self.arrays[text].first_word])[:length];
}

// Every change of a reference count goes through here, as one atomic addition,
// so that agents that copy and drop references at once count right. An array
// whose count reaches zero gives its words and its entry back for reuse; only
// the agent that dropped the last reference can see that.
fn void ArrayStore.change_references(&self, uint array, int by)
{
	StoredArray* entry = &self.arrays[array];
	if (by > 0)
	{
		atomic::fetch_add(&entry.references, (uint)by, RELAXED);
		return;
	}
	uint before = atomic::fetch_sub(&entry.references, (uint)-by, ACQUIRE_RELEASE);
	assert(before >= (uint)-by, "A stored array lost more references than it had");
	if (before != (uint)-by) return;
	self.@while_locked()
	{
		if (entry.length > 0)
		{
			self.words[entry.first_word] = self.first_free_block[entry.size_class];
			self.first_free_block[entry.size_class] = entry.first_word + 1;
		}
		*entry = { .first_word = self.first_free_array };
		self.first_free_array = array + 1;
		self.arrays_in_use--;
	};
}

// Whether exactly one node refers to `array`. The caller holds that node, under
// its lock when several agents share the net, so the answer stays true while
// the caller writes the words: a count grows only when a rule copies a node
// that refers to the entry, and the only such node is held. More than one may
// fall to one meanwhile, which costs only a copy that was not needed. The load
// acquires, so that the reads of the words by agents whose references are gone
// came before the caller's writes.
fn bool ArrayStore.has_one_reference(&self, uint array) @inline
{
	return @atomic_load(self.arrays[array].references, ACQUIRE) == 1;
}

// The word for `element` when it is a plain value: a number, or a constructor
// without fields. Returns false for anything else.
fn bool Net.plain_word(&net, Port element, StoredElementKind* kind, long* word)
{
	if (element.slot != 0) return false;
	Node header = *net.node(element.node);
	if (header.kind == NUMBER)
	{
		*kind = header.flags.f64 ? StoredElementKind.F64 : StoredElementKind.NUMBER;
		*word = *net.value(element.node);
		return true;
	}
	if (header.kind != CONSTRUCTOR || header.arity != 0) return false;
	*kind = CONSTRUCTOR_WITHOUT_FIELDS;
	*word = (long)header.type << 16 | header.tag;
	return true;
}

// The node for a word of a stored array.
fn uint Net.add_plain_value(&net, StoredElementKind kind, long word)
{
	switch (kind)
	{
		case NUMBER: return net.add_number(word);
		case CONSTRUCTOR_WITHOUT_FIELDS: return net.add_constructor((TypeIndex)(word >> 16), (ushort)(word & 0xFFFF), 0);
		case F64: return net.add_f64(bitcast(word, double));
		case TEXT: unreachable("A text is not an element of a stored array");
	}
}

// The term for a word of a stored array.
fn Term* plain_term(Allocator allocator, StoredElementKind kind, long word)
{
	switch (kind)
	{
		case NUMBER: return number_term(allocator, word);
		case CONSTRUCTOR_WITHOUT_FIELDS: return constructor_term(allocator, (TypeIndex)(word >> 16), (ushort)(word & 0xFFFF), {});
		case F64: return f64_term(allocator, bitcast(word, double));
		case TEXT: unreachable("A text is not an element of a stored array");
	}
}

// Whether every entry's reference count equals the nodes in the net that refer
// to it, and every entry no node refers to has been given back. A net without
// such nodes then has an empty store.
fn bool Net.stored_array_references_match(&net)
{
	ArrayStore* store = &net.arrays;
	@pool()
	{
		uint[] found = mem::temp_array(uint, store.array_count);
		found[..] = 0;
		for (uint node = 0; node < net.used; node = net.node_after(node))
		{
			uint entry;
			if (net.node(node).kind == FREE || !net.entry_held(node, &entry)) continue;
			if (entry >= found.len) return false;
			found[entry]++;
		}
		uint in_use = 0;
		foreach (uint array, entry : store.entries())
		{
			if (entry.references != found[array]) return false;
			if (entry.references > 0) in_use++;
		}
		return in_use == store.arrays_in_use;
	};
}
