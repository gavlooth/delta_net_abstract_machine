module mito;
import std::collections::list;
import std::os::posix;
import std::atomic;

enum Kind : char
{
	FREE, ROOT, VARIABLE, ERASER, FAN, REPLICATOR, NUMBER, OPERATION, CONSTRUCTOR, MATCH, CALL,
	ARRAY, ARRAY_CONSTRUCTION, LENGTH, AT, STORED_ARRAY, TEXT, UPDATE,
}

// What an OPERATION node computes from two numbers of one type, I64 or F64. A
// comparison gives a Bool: the constructor False (tag 0) or True (tag 1).
enum Operation : uint { ADD, SUBTRACT, MULTIPLY, DIVIDE, REMAINDER, EQUAL, LESS }

// One port of one node. Slot 0 is the principal port; 1..arity are the auxiliary ports.
//
// A fan entered through slot 0 is an abstraction: slot 1 is its body, slot 2 its variable.
// A fan entered through slot 1 is an application: slot 0 is its function, slot 2 its argument.
// An operation is shaped like an application: slot 1 is its result, slot 0 its
// first operand and slot 2 its second. Once the first operand is a number the
// operation keeps that number itself, has one auxiliary port left, and slot 0
// leads to the second operand.
// A constructor's principal port is the value; slots 1..arity are its fields.
// A match is shaped like an application too: slot 1 is its result, slot 0 the
// value it inspects, and slots 2..arity its arms, one per constructor tag.
// A call of a generic function with n arguments is shaped like an application
// too and has arity n: slot 1 is its result. It looks at its arguments' types
// left to right, one at a time, through slot 0. Once it has looked at k of them,
// argument i <= k is on slot i + 1, argument k + 1 on slot 0 and argument
// i > k + 1 on slot i.
// An array's principal port is the value; slots 1..n are its elements, each a
// value whose type is a subtype of the array's element type. It may have more
// than 65535 elements (`Node.port_count`).
// A stored array has only its principal port, the value; it refers to an array
// of plain values in Net.arrays, which counts the nodes that refer to it.
// An array construction is shaped like a call: slot 1 is the array it makes,
// and it looks at its elements left to right through slot 0, with the same
// slots as a call's arguments. A construction that joins texts has the same
// shape and makes a text of its parts, texts and numbers.
// A text has only its principal port, the value; it refers to its UTF-8 bytes
// in Net.arrays, which counts the nodes that refer to them as for a stored
// array.
// A length is shaped like an application: slot 1 its result, slot 0 the array.
// An at is shaped like an operation: slot 1 its result, slot 0 the index and
// slot 2 the array. Once the index is a number it keeps it, as an operation
// keeps its first operand, and slot 0 leads to the array.
// An update gives an array with one element changed. It is shaped like a call
// of three operands, the index, the value and the array, which it takes in
// that order through slot 0, with the same slots as a call's arguments: slot 1
// is its result, and after taking k operands, operand i <= k is on slot i + 1,
// operand k + 1 on slot 0 and operand i > k + 1 on slot i. So the array it
// changes is the last to meet its principal port. It keeps the index it took,
// and the value's type and, for a plain value, its word, so that the last rule
// does not read the index and the value, which may be behind a replicator by
// then.
struct Port { uint node; uint slot; }

bitstruct NodeFlags : char
{
	bool unpaired : 0;  // replicator that can never meet an equal replicator
	bool visited : 1;   // set and cleared by whoever is walking the net
	bool f64 : 2;       // a number whose value cell holds an F64's bits, or an operation that keeps such a number
	bool text : 3;      // an operation that keeps a text: its value cell holds the text's entry in Net.arrays
	bool visited_in_a_body : 4;  // with visited: the walk entered the node only in the body of an abstraction nobody applied
	bool on_the_path : 5;        // the node is on the path of the walk that set visited
	bool plain_value : 6;        // an update that took a plain value: it keeps its word and its element kind
}

struct Node
{
	Kind kind;
	NodeFlags flags;
	ushort arity;  // number of auxiliary ports
	union
	{
		uint level;           // REPLICATOR
		uint name;            // VARIABLE: index into Net.names
		uint cell_count;      // FREE
		Operation operation;  // OPERATION
		struct                // CONSTRUCTOR, ARRAY, ARRAY_CONSTRUCTION
		{
			ushort tag;       // CONSTRUCTOR: which constructor of its type
			TypeIndex type;   // index into Definitions.types: a constructor's type, or an array's element type
		}
		uint function;        // CALL: index into Definitions.functions
		uint stored_array;    // STORED_ARRAY and TEXT: index into the entries of Net.arrays
		struct                // UPDATE
		{
			char operands_taken;           // 0 to 2
			StoredElementKind value_kind;  // with the flag plain_value
			TypeIndex value_type;          // once the value is taken
		}
	}
}

// What a call holds besides its ports. `level` is the level its method's body
// gets when it is put into the net; it changes, as a replicator's level does,
// when the call is copied.
struct CallState
{
	uint level;
	uint looked_at;  // how many arguments the call has seen the type of
}

// What an array construction holds besides its ports. Its header's `type` is
// the given element type, or, when none is given, the most specific type that
// all the elements it has looked at share.
struct ArrayConstructionState
{
	uint looked_at;  // how many elements it has seen the type of
	bool element_type_given;
	bool joins_text;  // it makes a text of its parts instead of an array
}

// A node occupies consecutive cells:
//   [Node] [peer of slot 0 .. peer of slot arity]
// and a replicator, whose auxiliary ports have room for `auxiliary_capacity(arity)`:
//   [Node] [peer of slot 0] [peer of slot 1 .. capacity] [delta of slot 1 .. capacity]
// The spare room lets a replicator take over another one's ports where it is.
// A number is [Node] [peer of slot 0] [value]. An operation and an at always
// have four cells; the last is the peer of slot 2, or the first operand's value
// once the node keeps it.
// A call of arity n is [Node] [peer of slot 0 .. peer of slot n] [CallState]
// [types of the arguments it has looked at, four per cell]; the type of the
// last argument is never kept, so n - 1 types have room.
// An array construction of arity n is [Node] [peer of slot 0 .. peer of slot n]
// [ArrayConstructionState].
// An update is [Node] [peer of slot 0 .. peer of slot 3] [index] [word of the value].
union Cell { Node node; Port peer; int delta; long value; CallState call; ArrayConstructionState construction; }

// The smallest power of two that holds `arity` auxiliary ports.
fn uint auxiliary_capacity(uint arity) @inline
{
	uint capacity = 1;
	while (capacity < arity) capacity *= 2;
	return capacity;
}

// The cell array is one reserved address range that never moves, so that
// several agents can hold addresses into it. Pages become real memory only
// when they are first written.
struct Net
{
	Cell* cells;
	uint used;
	uint capacity;                         // cells reserved; fixed for the net's life
	uint[] first_free_node_by_cell_count;  // 0 means none: node 0 is the root and is never freed
	uint[] free_node_counts;               // the nodes on each of those lists; as long as they are
	uint spare_next;                       // while the walker of several agents works alone: the rest
	uint spare_end;                        // of its stretch, a FREE node, used before new cells at the end
	List{String} names;                    // names of free variables, owned by the net
	Definitions* definitions;              // the types and methods calls select from; null for none
	ArrayStore arrays;                     // the arrays STORED_ARRAY nodes refer to
	Together* together;                    // while several agents reduce the net: their shared state; null otherwise
}

// 2^28 cells reserve 2 GiB of address space.
const uint DEFAULT_RESERVED_CELLS = 1 << 28;

const uint ROOT_NODE = 0;
const Port ROOT_PORT = { ROOT_NODE, 0 };

// The elements of an array node: its arity, with `tag`, which arrays do not
// use otherwise, as the upper 16 bits. A stored array may have up to 2^31
// elements, and an update that puts in a value the store cannot hold makes an
// array node of all of them. Hot paths read `arity` and call this only for an
// array.
fn uint Node.element_count(&self) @inline => (uint)self.arity | (uint)self.tag << 16;

// The auxiliary ports of a node: its arity, or an array's element count.
fn uint Node.port_count(&self) @inline
{
	if (@unlikely(self.kind == ARRAY)) return self.element_count();
	return self.arity;
}

fn uint Node.cell_count_of_node(&self) @inline
{
	if (self.kind == FREE) return self.cell_count;
	if (self.kind == REPLICATOR) return 2 + 2 * auxiliary_capacity(self.arity);
	if (self.kind == NUMBER) return 3;
	if (self.kind == OPERATION || self.kind == AT) return 4;
	if (self.kind == CALL) return 3 + self.arity + call_type_cells(self.arity);
	if (self.kind == ARRAY_CONSTRUCTION) return 3 + self.arity;
	if (self.kind == UPDATE) return 7;
	if (self.kind == ARRAY) return 2 + self.element_count();
	return 2 + self.arity;
}

// Cells that hold the types a call of arity `arity` has looked at: four per cell, for all arguments but the last.
fn uint call_type_cells(uint arity) @inline => (arity + 2) / 4;

// Free lists for nodes of up to this many cells exist from the start, which is
// every size the compiled rules of jit.c3 use.
const uint FREE_LISTS_FROM_THE_START = 64;

// Free lists are indexed directly up to this cell count; larger freed nodes
// (e.g. huge non-plain ARRAY nodes) stay unlinked rather than allocating an
// unbounded dense table scanned on every alone<->shared transition.
const uint MAX_INDEXED_FREE_LIST = 4096;

fn void Net.init(&net, uint reserved_cells = DEFAULT_RESERVED_CELLS)
{
	*net = {};
	void* range = posix::mmap(null, (usz)reserved_cells * Cell::size, posix::PROT_READ | posix::PROT_WRITE,
		posix::MAP_PRIVATE | posix::MAP_ANONYMOUS, -1, 0);
	if (range == (void*)(uptr)-1) abort("Could not reserve address space for %d cells", reserved_cells);
	net.cells = range;
	net.capacity = reserved_cells;
	net.names.init(mem);
	net.arrays.init();
	net.first_free_node_by_cell_count = mem::new_array(uint, FREE_LISTS_FROM_THE_START);
	net.free_node_counts = mem::new_array(uint, FREE_LISTS_FROM_THE_START);
	net.add(ROOT);
	net.link(ROOT_PORT, ROOT_PORT);  // an empty net: the root is wired to itself
}

fn void Net.reset(&net)
{
	foreach (name : net.names) name.free(mem);
	net.names.clear();
	net.first_free_node_by_cell_count[..] = 0;
	net.free_node_counts[..] = 0;
	net.arrays.reset();
	net.used = 0;
	net.add(ROOT);
	net.link(ROOT_PORT, ROOT_PORT);
}

fn void Net.free(&net)
{
	foreach (name : net.names) name.free(mem);
	net.names.free();
	if (net.cells) posix::munmap(net.cells, (usz)net.capacity * Cell::size);
	mem::free(net.first_free_node_by_cell_count);
	mem::free(net.free_node_counts);
	net.arrays.free();
	*net = {};
}

fn Node* Net.node(&net, uint node) @inline => &net.cells[node].node;

// A node's header word is written whole when the node is added or removed, and
// its arity is written alone when a rule changes it, both atomically, so that
// an agent can read the kind and the arity of a node another agent changes
// without a lock and see the old value or the new one. The other header fields
// are read under the node's lock.
fn void Net.write_header(&net, uint node, Node header) @inline
{
	@atomic_store(*(ulong*)&net.cells[node], bitcast(header, ulong), RELAXED);
}

fn Node Net.read_header(&net, uint node) @inline
{
	return bitcast(@atomic_load(*(ulong*)&net.cells[node], RELAXED), Node);
}

fn Kind Net.kind_of(&net, uint node) @inline => (Kind)@atomic_load(*(char*)&net.cells[node], RELAXED);

fn ushort Net.arity_of(&net, uint node) @inline => @atomic_load(net.cells[node].node.arity, ACQUIRE);

fn void Net.set_arity(&net, uint node, uint arity) @inline
{
	@atomic_store(net.cells[node].node.arity, (ushort)arity, RELEASE);
}

fn void Net.write_cell(&net, uint index, long value) @inline
{
	@atomic_store(*(ulong*)&net.cells[index], bitcast(value, ulong), RELAXED);
}

// A free node's link to the next free node of its size sits in its first port
// cell, which an agent with an old reference may still read as a port; it is
// written whole and atomically, as ports are.
fn void Net.write_free_link(&net, uint node, uint next) @inline
{
	@atomic_store(*(ulong*)&net.cells[node + 1], bitcast((Port){ next, 0 }, ulong), RELAXED);
}

// A port cell is one 64-bit word, read and written whole, so that an agent can
// read a wire that another agent is relinking and see one end or the other.
fn Port Net.peer(&net, Port port) @inline
{
	ulong word = @atomic_load(*(ulong*)&net.cells[port.node + 1 + port.slot], RELAXED);
	return bitcast(word, Port);
}

fn int* Net.delta(&net, Port auxiliary) @inline
{
	uint capacity = auxiliary_capacity(net.node(auxiliary.node).arity);
	return &net.cells[auxiliary.node + 1 + capacity + auxiliary.slot].delta;
}

fn void Net.link(&net, Port a, Port b) @inline
{
	@atomic_store(*(ulong*)&net.cells[a.node + 1 + a.slot], bitcast(b, ulong), RELAXED);
	@atomic_store(*(ulong*)&net.cells[b.node + 1 + b.slot], bitcast(a, ulong), RELAXED);
}

// The node that follows `node` in the cell array, for walking every node including free ones.
fn uint Net.node_after(&net, uint node) @inline => node + net.node(node).cell_count_of_node();

// A node of `kind`. Inlined, so that where `kind` is known its size is too.
fn uint Net.add(&net, Kind kind, uint arity = 0, uint level = 0) @inline
{
	Node header = { .kind = kind, .arity = (ushort)arity, .level = level };
	if (@unlikely(kind == ARRAY))
	{
		assert(arity <= 1u << 31, "An array node has at most 2^31 elements");
		header.tag = (ushort)(arity >> 16);
		return net.add_header(header, 2 + arity);
	}
	assert(arity <= ushort::max, "A node other than an array has at most 65535 auxiliary ports");
	return net.add_header(header, header.cell_count_of_node());
}

// A node with `header` in `count` cells that a removed node of the same size
// left, or else in the spare stretch, or else in new cells at the end. While
// several agents reduce the net, each takes cells from its own free lists and
// its own stretch of the array, and the new node is locked by it until its
// rule ends.
fn uint Net.add_header(&net, Node header, uint count)
{
	uint node;
	if (net.together)
	{
		node = current_agent.take_cells(count);
	}
	else if (count < net.first_free_node_by_cell_count.len && net.first_free_node_by_cell_count[count])
	{
		node = net.first_free_node_by_cell_count[count];
		net.first_free_node_by_cell_count[count] = net.cells[node + 1].peer.node;
		net.free_node_counts[count]--;
	}
	else if (net.spare_end - net.spare_next >= count)
	{
		node = net.spare_next;
		net.set_spare(node + count, net.spare_end);
	}
	else
	{
		if ((ulong)net.used + count > net.capacity) abort("The net is full: %d cells are reserved", net.capacity);
		node = net.used;
		net.used += count;
	}
	net.write_header(node, header);
	return node;
}

// Makes the cells from `next` to `end` the spare stretch, written as one FREE
// node so that a walk over every node of the array steps over it.
fn void Net.set_spare(&net, uint next, uint end)
{
	net.spare_next = next;
	net.spare_end = end;
	if (next < end) net.write_header(next, { .kind = FREE, .cell_count = end - next });
}

// Puts the spare stretch on the free lists, as a node of its size, and leaves
// none. One cell has no room for the link of a free list; it stays out of them.
fn void Net.free_the_spare(&net)
{
	uint count = net.spare_end - net.spare_next;
	if (count > 1) net.push_free_node(net.spare_next, count);
	net.spare_next = net.spare_end = 0;
}

fn uint Net.add_variable(&net, String name)
{
	net.names.push(name.copy(mem));
	return net.add(VARIABLE, 0, (uint)net.names.len() - 1);
}

// A node that refers to something outside the net gives its reference back:
// for a stored array or a text, this is how an eraser, a rule that consumes the
// node and the final erasure lower the entry's count.
fn void Net.remove(&net, uint node)
{
	Node header = *net.node(node);
	uint entry;
	if (net.entry_held(node, &entry)) net.arrays.change_references(entry, -1);
	uint count = header.cell_count_of_node();
	net.write_header(node, { .kind = FREE, .cell_count = count });
	if (net.together)
	{
		current_agent.give_back(node);
		return;
	}
	net.push_free_node(node, count);
}

// Puts the FREE node `node` of `count` cells on the free list for its size.
fn void Net.push_free_node(&net, uint node, uint count)
{
	if (count > MAX_INDEXED_FREE_LIST) return;
	net.have_free_lists_for(count);
	net.write_free_link(node, net.first_free_node_by_cell_count[count]);
	net.first_free_node_by_cell_count[count] = node;
	net.free_node_counts[count]++;
}

// Makes the free lists, and their counts, reach nodes of `count` cells.
fn void Net.have_free_lists_for(&net, uint count)
{
	if (count < net.first_free_node_by_cell_count.len) return;
	usz next = net.first_free_node_by_cell_count.len;
	if (next < FREE_LISTS_FROM_THE_START) next = FREE_LISTS_FROM_THE_START;
	while (next <= count) next *= 2;
	if (next > MAX_INDEXED_FREE_LIST + 1 && count <= MAX_INDEXED_FREE_LIST) next = MAX_INDEXED_FREE_LIST + 1;
	uint[] heads = mem::new_array(uint, (sz)next);
	uint[] counts = mem::new_array(uint, (sz)next);
	heads[:net.first_free_node_by_cell_count.len] = net.first_free_node_by_cell_count[..];
	counts[:net.free_node_counts.len] = net.free_node_counts[..];
	mem::free(net.first_free_node_by_cell_count);
	mem::free(net.free_node_counts);
	net.first_free_node_by_cell_count = heads;
	net.free_node_counts = counts;
}

// Whether every free list holds as many nodes as its count says, each a FREE
// node of that list's size. Walks every list; for tests.
fn bool Net.free_lists_match_their_counts(&net)
{
	foreach (uint count, head : net.first_free_node_by_cell_count)
	{
		uint nodes = 0;
		for (uint node = head; node != 0; node = net.cells[node + 1].peer.node)
		{
			Node header = *net.node(node);
			if (header.kind != FREE || header.cell_count != count || ++nodes > net.used) return false;
		}
		if (nodes != net.free_node_counts[count]) return false;
	}
	return true;
}

// A number's value, or the first operand an operation or the index an at keeps.
// For an F64 it holds the number's bits.
fn long* Net.value(&net, uint node) @inline
{
	return &net.cells[node + (net.node(node).kind == NUMBER ? 2 : 3)].value;
}

fn void Net.set_value(&net, uint node, long value) @inline
{
	net.write_cell(node + (net.node(node).kind == NUMBER ? 2 : 3), value);
}

fn uint Net.add_number(&net, long value)
{
	uint node = net.add(NUMBER);
	net.write_cell(node + 2, value);
	return node;
}

fn uint Net.add_f64(&net, double value)
{
	uint node = net.add(NUMBER);
	net.node(node).flags.f64 = true;
	net.write_cell(node + 2, bitcast(value, long));
	return node;
}

fn double Net.f64_value(&net, uint node) @inline => bitcast(*net.value(node), double);

fn uint Net.add_constructor(&net, TypeIndex type, ushort tag, uint field_count)
{
	uint node = net.add(CONSTRUCTOR, field_count);
	net.node(node).type = type;
	net.node(node).tag = tag;
	return node;
}

// A call of `function` with `arity` arguments, none of them looked at yet.
fn uint Net.add_call(&net, uint function, uint arity, uint level)
{
	assert(arity > 0, "A call has at least one argument");
	uint node = net.add(CALL, arity, function);
	*net.call_state(node) = { .level = level, .looked_at = 0 };
	for (uint cell = 0; cell < call_type_cells(arity); cell++) net.cells[node + 3 + arity + cell].value = 0;
	return node;
}

fn uint Net.add_array(&net, TypeIndex element_type, uint element_count)
{
	uint node = net.add(ARRAY, element_count);
	net.node(node).type = element_type;
	return node;
}

// A construction of an array of `element_count` elements, none looked at yet.
// Without a given element type, `element_type` is not read.
fn uint Net.add_array_construction(&net, TypeIndex element_type, bool element_type_given, uint element_count)
{
	assert(element_count > 0, "An array without elements needs no construction");
	uint node = net.add(ARRAY_CONSTRUCTION, element_count);
	net.node(node).type = element_type;
	*net.construction_state(node) = { .looked_at = 0, .element_type_given = element_type_given };
	return node;
}

// A construction that joins `part_count` parts, texts and numbers, into one text.
fn uint Net.add_text_join(&net, uint part_count)
{
	uint node = net.add_array_construction(ANY_TYPE, false, part_count);
	net.construction_state(node).joins_text = true;
	return node;
}

// An update that has taken none of its operands yet.
fn uint Net.add_update(&net)
{
	uint node = net.add(UPDATE, 3);
	*net.update_index(node) = 0;
	*net.update_word(node) = 0;
	return node;
}

fn ArrayConstructionState* Net.construction_state(&net, uint construction) @inline
{
	return &net.cells[construction + 2 + net.node(construction).arity].construction;
}

// A node that refers to `array` in Net.arrays, which counts the reference.
fn uint Net.add_stored_array(&net, uint array)
{
	uint node = net.add(STORED_ARRAY, 0, array);
	net.arrays.change_references(array, 1);
	return node;
}

// A node that refers to the text `entry` in Net.arrays, which counts the reference.
fn uint Net.add_text(&net, uint entry)
{
	uint node = net.add(TEXT, 0, entry);
	net.arrays.change_references(entry, 1);
	return node;
}

// Whether the node's header refers to an entry of Net.arrays.
fn bool refers_to_store(Kind kind) @inline => kind == STORED_ARRAY || kind == TEXT;

// The entry of Net.arrays that `node` holds a counted reference to: a stored
// array's or a text's, or the text an operation keeps as its first operand.
fn bool Net.entry_held(&net, uint node, uint* entry)
{
	Node header = *net.node(node);
	if (refers_to_store(header.kind))
	{
		*entry = header.stored_array;
		return true;
	}
	if (header.kind != OPERATION || header.arity != 1 || !header.flags.text) return false;
	*entry = (uint)*net.value(node);
	return true;
}

fn CallState* Net.call_state(&net, uint call) @inline => &net.cells[call + 2 + net.node(call).arity].call;

// The types of the arguments the call has looked at, in argument order.
fn TypeIndex* Net.looked_at_types(&net, uint call) @inline
{
	return (TypeIndex*)&net.cells[call + 3 + net.node(call).arity];
}

// The index an update has taken, and the word of the plain value it has taken.
fn long* Net.update_index(&net, uint update) @inline => &net.cells[update + 5].value;
fn long* Net.update_word(&net, uint update) @inline => &net.cells[update + 6].value;

// Copies what a node holds besides its ports: a number's value and whether it
// is an F64, the operand an operation or the index an at keeps, a call's state
// and the types it has looked at, an array construction's state, the index
// and the value's word an update keeps. A copy of a node that refers to an
// entry of Net.arrays is one more reference to it. A replicator's deltas are
// not copied here, nor what the rest of the header holds, which `Net.add`
// copies as the level.
fn void Net.copy_held_values(&net, uint from, uint to)
{
	Node header = *net.node(from);
	switch (header.kind)
	{
		case NUMBER:
			*net.value(to) = *net.value(from);
			net.node(to).flags.f64 = header.flags.f64;
		case OPERATION:
		case AT:
			if (header.arity == 1) *net.value(to) = *net.value(from);
			net.node(to).flags.f64 = header.flags.f64;
			net.node(to).flags.text = header.flags.text;
		case UPDATE:
			net.node(to).flags.plain_value = header.flags.plain_value;
			nextcase CALL;
		case CALL:
		case ARRAY_CONSTRUCTION:
			uint first = 2 + header.arity;
			for (uint cell = first; cell < header.cell_count_of_node(); cell++) net.cells[to + cell] = net.cells[from + cell];
		default:
			break;
	}
	uint entry;
	if (net.entry_held(from, &entry)) net.arrays.change_references(entry, 1);
}

// Whether the node takes part in interactions through its principal port.
fn bool Net.is_agent(&net, uint node) @inline
{
	Kind kind = net.kind_of(node);
	return kind != FREE && kind != ROOT && kind != VARIABLE && kind != ERASER;
}

// A node whose slot 1 is its result and whose other ports lead down to what it
// needs: an application, an operation, a match, a call, an array construction, a
// length, an at, an update. `kind` is not enough to tell an application from an
// abstraction; the slot a walk enters by decides that.
fn bool is_application_like(Kind kind) @inline
{
	switch (kind)
	{
		case FAN:
		case OPERATION:
		case MATCH:
		case CALL:
		case ARRAY_CONSTRUCTION:
		case LENGTH:
		case AT:
		case UPDATE:
			return true;
		default:
			return false;
	}
}

fn uint Net.live_node_count(&net)
{
	uint count = 0;
	for (uint node = 0; node < net.used; node = net.node_after(node))
	{
		if (net.node(node).kind != FREE) count++;
	}
	return count;
}

// Every port of every live node is wired to a port that is wired back to it.
fn bool Net.every_wire_is_mutual(&net)
{
	for (uint node = 0; node < net.used; node = net.node_after(node))
	{
		Node header = *net.node(node);
		if (header.kind == FREE) continue;
		for (uint slot = 0; slot <= header.port_count(); slot++)
		{
			Port peer = net.peer({ node, slot });
			if (peer.node >= net.used || net.node(peer.node).kind == FREE) return false;
			if (peer.slot > net.node(peer.node).port_count()) return false;
			Port back = net.peer(peer);
			if (back.node != node || back.slot != slot) return false;
		}
	}
	return true;
}
