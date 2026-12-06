module mito;
import std::io;

// Rules compiled to machine code, at run time, for the node shapes a reduction meets.
//
// The rules in rules.c3 and canonicalization.c3 work for any two nodes: they loop
// over auxiliary ports, read each node's kind and arity, and take every copy from
// the allocator. A reduction meets only a handful of shapes (a fan against a
// replicator with one port, two replicators with one port each, ...). Once a shape
// has recurred often enough, this file writes MIR text for exactly that shape and
// MIR compiles it: no loops, every offset a constant, and the two meeting nodes
// reused as the first copies, so a commutation of small nodes allocates little
// or nothing. `Jit.interact` and `Jit.aux_fan_replicate` run the compiled rule
// when there is one and the general rule otherwise.
//
// The compiled code declines, and the general rule runs, when a wire connects two
// ports of the meeting pair or when the net's cell array has no spare room.

// Returns the applied Rule's ordinal plus one, or 0 when it declined.
alias CompiledInteract = fn int(Net* net, uint a, uint b);
// Returns 1 when it applied the rule and 0 when it declined.
alias CompiledAuxFanReplicate = fn int(Net* net, uint replicator, uint fan);

const uint MAX_COMPILED_ARITY = 15;
const uint MAX_COMPILED_SHAPES = 64;
const uint SHAPE_BITS = 7;  // a node's shape: kind in 3 bits, arity in 4
const uint PAIR_SHAPES = 1 << (2 * SHAPE_BITS);

// Header word 0 as the compiled code sees it: kind in byte 0, flags in byte 1, arity in bytes 2-3.
// A copy is entered by no walk yet: its visit flags (visited, visited_in_a_body, on_the_path) are clear.
const uint CLEAR_VISITED = ~(uint)((2 | 16 | 32) << 8);
const uint CLEAR_VISITED_AND_UNPAIRED = ~(uint)((1 | 2 | 16 | 32) << 8);
const uint FAN_HEADER = 4 | (2 << 16);

struct Jit
{
	void* compiler;
	CompiledInteract compiled_interact;
	CompiledAuxFanReplicate compiled_aux_fan_replicate;
	// How often the general rule ran, by shape: PAIR_SHAPES pairs of meeting nodes,
	// then one entry per replicator arity for aux fan replication.
	uint[] times_met;
	ulong met;
	ulong compile_at;
	uint met_often;
	uint generation;
	uint compiled_shapes;
	uint[MAX_COMPILED_SHAPES] compiled;  // the first `compiled_shapes` entries are the shapes in the current code
}

// Shapes are compiled together: first after `first_compile_after` runs of the
// general rules, then each time that count has grown fourfold. Returns false,
// leaving the Jit unusable, when MIR cannot generate code for this machine.
fn bool Jit.init(&self, uint first_compile_after = 2000, bool precompile_common = false)
{
	*self = {};
	if (!net_layout_is_what_compiled_code_expects()) return false;
	self.compiler = delta_rule_compiler_create();
	if (!self.compiler) return false;
	self.times_met = mem::new_array(uint, PAIR_SHAPES + MAX_COMPILED_ARITY + 1);
	self.compile_at = first_compile_after;
	self.met_often = max((uint)1, first_compile_after / 32);
	if (precompile_common) self.precompile_common_shapes();
	return true;
}

// Precompiles the 5 hottest fan/replicator shapes upfront so short runs and
// standalone executables skip the initial interpretation warm-up.
fn void Jit.precompile_common_shapes(&self)
{
	uint fan2 = (uint)Kind.FAN | (2u << 3);
	uint rep2 = (uint)Kind.REPLICATOR | (2u << 3);
	uint[5] common = {
		fan2 | (fan2 << SHAPE_BITS),
		fan2 | (rep2 << SHAPE_BITS),
		rep2 | (fan2 << SHAPE_BITS),
		rep2 | (rep2 << SHAPE_BITS),
		PAIR_SHAPES + 2,
	};
	foreach (shape : common) self.times_met[shape] = self.met_often;
	self.compile_shapes_met_often();
}

fn void Jit.free(&self)
{
	delta_rule_compiler_destroy(self.compiler);
	mem::free(self.times_met);
	*self = {};
}

fn uint shape_of(Node node) @inline => (uint)node.kind | ((uint)node.arity << 3);

// `a` and `b` are agents whose principal ports are wired together.
fn Rule Jit.interact(&self, Net* net, uint a, uint b, uint selected_method = uint::max)
{
	if (self.compiled_interact)
	{
		assert(net.first_free_node_by_cell_count.len >= FREE_LISTS_FROM_THE_START, "Compiled rules expect at least 64 free lists");
		int applied = self.compiled_interact(net, a, b);
		if (applied > 0) return Rule::from_ordinal(applied - 1);
	}
	Node x = *net.node(a);
	Node y = *net.node(b);
	// Only pairs of fans and replicators are compiled.
	bool compilable = (x.kind == FAN || x.kind == REPLICATOR) && (y.kind == FAN || y.kind == REPLICATOR);
	if (compilable && x.arity <= MAX_COMPILED_ARITY && y.arity <= MAX_COMPILED_ARITY)
	{
		self.note_general_rule_ran(shape_of(x) | (shape_of(y) << SHAPE_BITS));
	}
	return interact(net, a, b, selected_method);
}

// `below` is the application, operation, match or call under the replicator;
// only the application has compiled code.
fn void Jit.aux_fan_replicate(&self, Net* net, uint replicator, uint below)
{
	if (net.node(below).kind != FAN)
	{
		aux_fan_replicate(net, replicator, below);
		return;
	}
	if (self.compiled_aux_fan_replicate)
	{
		assert(net.first_free_node_by_cell_count.len >= FREE_LISTS_FROM_THE_START, "Compiled rules expect at least 64 free lists");
		if (self.compiled_aux_fan_replicate(net, replicator, below)) return;
	}
	uint arity = net.node(replicator).arity;
	if (arity <= MAX_COMPILED_ARITY) self.note_general_rule_ran(PAIR_SHAPES + arity);
	aux_fan_replicate(net, replicator, below);
}

fn void Jit.note_general_rule_ran(&self, uint shape)
{
	self.times_met[shape]++;
	if (++self.met < self.compile_at) return;
	self.compile_at = self.met * 4;
	self.compile_shapes_met_often();
}

fn void Jit.compile_shapes_met_often(&self)
{
	@pool()
	{
		// The shapes met often, the most met first, up to MAX_COMPILED_SHAPES.
		uint[] hot = mem::temp_array(uint, self.times_met.len);
		uint hot_count = 0;
		foreach (uint shape, times : self.times_met)
		{
			if (times >= self.met_often) hot[hot_count++] = shape;
		}
		for (uint rank = 0; rank < hot_count && rank < MAX_COMPILED_SHAPES; rank++)
		{
			uint most = rank;
			for (uint other = rank + 1; other < hot_count; other++)
			{
				if (self.times_met[hot[other]] > self.times_met[hot[most]]) most = other;
			}
			@swap(hot[rank], hot[most]);
		}
		hot_count = min(hot_count, MAX_COMPILED_SHAPES);

		// Compiled shapes also reach the general rules now and then, when the
		// compiled code declines. That alone is no reason to compile again.
		bool has_new_shape = false;
		foreach (shape : hot[:hot_count])
		{
			bool is_compiled = false;
			foreach (compiled : self.compiled[:self.compiled_shapes])
			{
				if (compiled == shape) is_compiled = true;
			}
			if (!is_compiled) has_new_shape = true;
		}
		if (!has_new_shape) return;

		self.generation++;
		ZString interact_name = string::tformat_zstr("interact_%d", self.generation);
		ZString aux_name = string::tformat_zstr("aux_fan_replicate_%d", self.generation);
		RuleText rules;
		rules.text.init(tmem);
		rules.body.init(tmem);
		rules.net_offsets();
		rules.text.appendf("rules_%d: module\n  export %s, %s\n", self.generation, interact_name, aux_name);
		rules.write_interact(interact_name, hot[:hot_count]);
		rules.write_aux_fan_replicate(aux_name, hot[:hot_count]);
		rules.text.append("  endmodule\n");

		void* interact_code;
		void* aux_code;
		if (!delta_rule_compiler_add(self.compiler, rules.text.zstr_view(), interact_name, aux_name, &interact_code, &aux_code))
		{
			// The compiler accepts nothing after an error; the rules compiled so far stay in use.
			io::eprintfn("MIR could not compile the generated rules: %s", delta_rule_compiler_message(self.compiler));
			self.compile_at = ulong::max;
			return;
		}
		self.compiled_interact = (CompiledInteract)interact_code;
		self.compiled_aux_fan_replicate = (CompiledAuxFanReplicate)aux_code;
		self.compiled_shapes = hot_count;
		self.compiled[:hot_count] = hot[:hot_count];
	};
}

fn bool net_layout_is_what_compiled_code_expects() @private
{
	if (void*::size != 8 || Kind.FAN.ordinal != 4 || Kind.REPLICATOR.ordinal != 5) return false;
	Cell header;
	header.node = { .kind = REPLICATOR, .arity = 3, .level = 9 };
	header.node.flags.unpaired = true;
	uint* words = (uint*)&header;
	if (Cell::size != 8 || words[0] != (5 | (1 << 8) | (3 << 16)) || words[1] != 9) return false;
	header.node.flags.visited = true;
	if (words[0] != (5 | (3 << 8) | (3 << 16))) return false;
	header.node.flags.visited_in_a_body = true;
	header.node.flags.on_the_path = true;
	if (words[0] != (5 | ((1 | 2 | 16 | 32) << 8) | (3 << 16))) return false;
	Cell port;
	port.peer = { 7, 2 };
	words = (uint*)&port;
	return words[0] == 7 && words[1] == 2;
}

// ---- Writing MIR text ----
//
// Every value is a 64-bit register. A word of the net is the memory operand
// u32:<displacement>(cells, <node register>, 8), since a cell is 8 bytes.
// The registers `net`, `a`, `b`, `cells`, `used`, `capacity` and `free` exist
// in both generated functions; `used` is written back to the net on return
// when the rule added a node.

// A port whose node and slot are registers or numbers in the generated function.
struct RulePort @private { String node; String slot; }

struct RuleText @private
{
	DString text;          // the module so far
	DString body;          // the instructions of the function being written
	uint registers;
	uint first_register;   // the first register of the function being written
	uint labels;
	String declined;       // the label a compiled rule jumps to when the general rule has to run
	bool added_nodes;
	uint used_offset;      // byte offsets of fields in Net
	uint capacity_offset;
	uint free_offset;
	uint free_counts_offset;
}

fn void RuleText.net_offsets(&self)
{
	Net probe;
	assert((uptr)&probe.cells == (uptr)&probe, "Compiled code loads the cell array from the start of Net");
	self.used_offset = (uint)((uptr)&probe.used - (uptr)&probe);
	self.capacity_offset = (uint)((uptr)&probe.capacity - (uptr)&probe);
	self.free_offset = (uint)((uptr)&probe.first_free_node_by_cell_count - (uptr)&probe);
	self.free_counts_offset = (uint)((uptr)&probe.free_node_counts - (uptr)&probe);
}

fn void RuleText.line(&self, String instruction)
{
	self.body.appendf("  %s\n", instruction);
}

// A new register. MIR wants registers declared before the first label, so
// `function_end` declares them all ahead of the body.
fn String RuleText.register(&self) => string::tformat("t%d", self.registers++);

fn String RuleText.new_label(&self) => string::tformat("L%d", self.labels++);

fn void RuleText.label(&self, String name)
{
	self.body.appendf("%s:\n", name);
}

// Word `word` (0 or 1) of the cell `offset` cells after `node`, as a memory operand.
fn String word(String node, uint offset, uint word) @private
{
	return string::tformat("u32:%d(cells, %s, 8)", 8 * offset + 4 * word, node);
}

// A replicator's delta is the one signed word.
fn String delta_word(String node, uint offset) @private
{
	return string::tformat("i32:%d(cells, %s, 8)", 8 * offset, node);
}

fn String number(uint value) @private => string::tformat("%d", value);

fn String RuleText.load(&self, String operand)
{
	String value = self.register();
	self.line(string::tformat("mov %s, %s", value, operand));
	return value;
}

fn void RuleText.store(&self, String value, String operand)
{
	self.line(string::tformat("mov %s, %s", operand, value));
}

// The port wired to slot `slot` of `node`.
fn RulePort RuleText.peer(&self, String node, uint slot)
{
	return { self.load(word(node, 1 + slot, 0)), self.load(word(node, 1 + slot, 1)) };
}

// Writes into slot `slot` of `node` that it is wired to `peer`. One direction only.
fn void RuleText.set_peer(&self, String node, uint slot, RulePort peer)
{
	self.store(peer.node, word(node, 1 + slot, 0));
	self.store(peer.slot, word(node, 1 + slot, 1));
}

// Writes into the port `port`, whose slot is only known when the code runs, that it is wired to `peer`.
fn void RuleText.set_peer_of(&self, RulePort port, RulePort peer)
{
	String cell = self.register();
	self.line(string::tformat("add %s, %s, %s", cell, port.node, port.slot));
	self.store(peer.node, word(cell, 1, 0));
	self.store(peer.slot, word(cell, 1, 1));
}

// Wires slot `slot` of `node` to `outside`.
fn void RuleText.link_to_outside(&self, String node, uint slot, RulePort outside)
{
	self.set_peer(node, slot, outside);
	self.set_peer_of(outside, { node, number(slot) });
}

fn void RuleText.link(&self, String a_node, uint a_slot, String b_node, uint b_slot)
{
	self.set_peer(a_node, a_slot, { b_node, number(b_slot) });
	self.set_peer(b_node, b_slot, { a_node, number(a_slot) });
}

fn String free_list(uint cell_count) @private => string::tformat("u32:%d(free)", 4 * cell_count);
fn String free_count(uint cell_count) @private => string::tformat("u32:%d(free_counts)", 4 * cell_count);

// A node of `cell_count` cells: the first free one of that size, or new cells at the end.
fn String RuleText.add_node(&self, uint cell_count)
{
	String node = self.load(free_list(cell_count));
	String reuse = self.new_label();
	String done = self.new_label();
	self.line(string::tformat("bne %s, %s, 0", reuse, node));
	self.line(string::tformat("mov %s, used", node));
	self.line(string::tformat("add used, used, %d", cell_count));
	self.line(string::tformat("jmp %s", done));
	self.label(reuse);
	self.store(self.load(word(node, 1, 0)), free_list(cell_count));
	String count = self.load(free_count(cell_count));
	self.line(string::tformat("sub %s, %s, 1", count, count));
	self.store(count, free_count(cell_count));
	self.label(done);
	self.added_nodes = true;
	return node;
}

fn void RuleText.remove_node(&self, String node, uint cell_count)
{
	self.store("0", word(node, 0, 0));
	self.store(number(cell_count), word(node, 0, 1));
	self.store(self.load(free_list(cell_count)), word(node, 1, 0));
	self.store(node, free_list(cell_count));
	String count = self.load(free_count(cell_count));
	self.line(string::tformat("add %s, %s, 1", count, count));
	self.store(count, free_count(cell_count));
}

fn void RuleText.return_value(&self, uint value)
{
	if (self.added_nodes) self.line(string::tformat("mov u32:%d(net), used", self.used_offset));
	self.line(string::tformat("ret %d", value));
}

// Declines unless the cell array has room for `new_cells` more cells.
fn void RuleText.need_room(&self, uint new_cells)
{
	if (new_cells == 0) return;
	String needed = self.register();
	self.line(string::tformat("add %s, used, %d", needed, new_cells));
	self.line(string::tformat("ubgt %s, %s, capacity", self.declined, needed));
}

// Declines when one of `ports` belongs to `a` or `b`: the code after it reads
// every outside wire before writing any, which is only the same as the general
// rule when no wire runs between two ports of the pair.
fn void RuleText.need_outside_ports(&self, RulePort[] ports)
{
	foreach (port : ports)
	{
		self.line(string::tformat("beq %s, %s, a", self.declined, port.node));
		self.line(string::tformat("beq %s, %s, b", self.declined, port.node));
	}
}

// The start of a generated function and what both functions load first.
fn void RuleText.function_start(&self, ZString name)
{
	self.text.appendf("%s: func i32, p:net, u32:a, u32:b\n", name);
	self.body.clear();
	self.declined = self.new_label();
	self.first_register = self.registers;
	self.line("local i64:cells, i64:used, i64:capacity, i64:free, i64:free_counts");
	self.line("mov cells, i64:(net)");
	self.line(string::tformat("mov used, u32:%d(net)", self.used_offset));
	self.line(string::tformat("mov capacity, u32:%d(net)", self.capacity_offset));
	self.line(string::tformat("mov free, i64:%d(net)", self.free_offset));
	self.line(string::tformat("mov free_counts, i64:%d(net)", self.free_counts_offset));
}

fn void RuleText.function_end(&self)
{
	self.label(self.declined);
	self.line("ret 0");
	for (uint register = self.first_register; register < self.registers; register++)
	{
		self.text.appendf("  local i64:t%d\n", register);
	}
	self.text.append(self.body.str_view());
	self.text.append("  endfunc\n");
}

fn uint cells_of(Kind kind, uint arity) @private
{
	Node node = { .kind = kind, .arity = (ushort)arity };
	return node.cell_count_of_node();
}

// One function for every hot pair of shapes. The pairs are tried in order, the most met first.
fn void RuleText.write_interact(&self, ZString name, uint[] hot)
{
	self.function_start(name);
	self.line("local i64:header_a, i64:header_b, i64:level_a, i64:level_b");
	self.line("local i64:arity_a, i64:arity_b, i64:shape_a, i64:shape_b, i64:pair");
	self.line(string::tformat("mov header_a, %s", word("a", 0, 0)));
	self.line(string::tformat("mov header_b, %s", word("b", 0, 0)));
	self.line(string::tformat("mov level_a, %s", word("a", 0, 1)));
	self.line(string::tformat("mov level_b, %s", word("b", 0, 1)));
	self.line("ursh arity_a, header_a, 16");
	self.line("ursh arity_b, header_b, 16");
	self.line(string::tformat("ubgt %s, arity_a, %d", self.declined, MAX_COMPILED_ARITY));
	self.line(string::tformat("ubgt %s, arity_b, %d", self.declined, MAX_COMPILED_ARITY));
	// A shape has three bits for the kind; only fans and replicators are compiled.
	self.line("and shape_a, header_a, 255");
	self.line(string::tformat("ubgt %s, shape_a, %d", self.declined, Kind.REPLICATOR.ordinal));
	self.line("lsh arity_a, arity_a, 3");
	self.line("or shape_a, shape_a, arity_a");
	self.line("and shape_b, header_b, 255");
	self.line(string::tformat("ubgt %s, shape_b, %d", self.declined, Kind.REPLICATOR.ordinal));
	self.line("lsh arity_b, arity_b, 3");
	self.line("or shape_b, shape_b, arity_b");
	self.line(string::tformat("lsh shape_b, shape_b, %d", SHAPE_BITS));
	self.line("or pair, shape_a, shape_b");
	foreach (shape : hot)
	{
		if (shape < PAIR_SHAPES) self.line(string::tformat("beq pair%d, pair, %d", shape, shape));
	}
	self.line(string::tformat("jmp %s", self.declined));

	foreach (shape : hot)
	{
		if (shape >= PAIR_SHAPES) continue;
		Kind kind_a = Kind::from_ordinal(shape & 7);
		Kind kind_b = Kind::from_ordinal((shape >> SHAPE_BITS) & 7);
		uint arity_a = (shape >> 3) & 15;
		uint arity_b = (shape >> (SHAPE_BITS + 3)) & 15;
		self.label(string::tformat("pair%d", shape));
		self.added_nodes = false;
		if (kind_a != kind_b)
		{
			self.write_commutation(kind_a, arity_a, kind_b, arity_b);
			self.return_value(Rule.FAN_REPLICATION.ordinal + 1);
			continue;
		}
		if (kind_a == FAN)
		{
			self.write_annihilation(2, cells_of(FAN, 2));
			self.return_value(Rule.FAN_ANNIHILATION.ordinal + 1);
			continue;
		}
		String levels_differ = self.new_label();
		self.line(string::tformat("bne %s, level_a, level_b", levels_differ));
		if (arity_a == arity_b)
		{
			self.write_annihilation(arity_a, cells_of(REPLICATOR, arity_a));
			self.return_value(Rule.REPLICATOR_ANNIHILATION.ordinal + 1);
		}
		else
		{
			self.line(string::tformat("jmp %s", self.declined));
		}
		self.label(levels_differ);
		self.write_commutation(kind_a, arity_a, kind_b, arity_b);
		self.return_value(Rule.REPLICATOR_REPLICATION.ordinal + 1);
	}
	self.function_end();
}

// Slot by slot, as the general rule does: each pair of wires is read after the
// previous pair was joined, so wires between ports of `a` and `b` come out right.
fn void RuleText.write_annihilation(&self, uint arity, uint cell_count)
{
	for (uint slot = 1; slot <= arity; slot++)
	{
		RulePort of_a = self.peer("a", slot);
		RulePort of_b = self.peer("b", slot);
		self.set_peer_of(of_a, of_b);
		self.set_peer_of(of_b, of_a);
	}
	self.remove_node("a", cell_count);
	self.remove_node("b", cell_count);
}

// Declines when an abstraction's variable, wired to `port`, is erased in the
// sense of `variable_is_erased`: an eraser, or a replicator whose principal
// port an eraser waits at.
fn void RuleText.decline_if_the_variable_is_erased(&self, RulePort port)
{
	String through_a_replicator = self.new_label();
	String done = self.new_label();
	self.line(string::tformat("bne %s, %s, 0", through_a_replicator, port.slot));
	String kind = self.load(word(port.node, 0, 0));
	self.line(string::tformat("and %s, %s, 255", kind, kind));
	self.line(string::tformat("beq %s, %s, %d", self.declined, kind, (uint)Kind.ERASER.ordinal));
	self.line(string::tformat("jmp %s", done));
	self.label(through_a_replicator);
	String replicator_kind = self.load(word(port.node, 0, 0));
	self.line(string::tformat("and %s, %s, 255", replicator_kind, replicator_kind));
	self.line(string::tformat("bne %s, %s, %d", done, replicator_kind, (uint)Kind.REPLICATOR.ordinal));
	RulePort waiting = self.peer(port.node, 0);
	self.line(string::tformat("bne %s, %s, 0", done, waiting.slot));
	String waiting_kind = self.load(word(waiting.node, 0, 0));
	self.line(string::tformat("and %s, %s, 255", waiting_kind, waiting_kind));
	self.line(string::tformat("beq %s, %s, %d", self.declined, waiting_kind, (uint)Kind.ERASER.ordinal));
	self.label(done);
}

// Each node is copied once per auxiliary port of the other. `a` and `b` themselves
// become the first copies; only further copies are new nodes.
fn void RuleText.write_commutation(&self, Kind kind_a, uint arity_a, Kind kind_b, uint arity_b)
{
	uint cells_a = cells_of(kind_a, arity_a);
	uint cells_b = cells_of(kind_b, arity_b);
	uint deltas_of_a = 1 + auxiliary_capacity(arity_a);  // cell offset of a replicator's delta 0
	uint deltas_of_b = 1 + auxiliary_capacity(arity_b);
	self.need_room((arity_b - 1) * cells_a + (arity_a - 1) * cells_b);

	RulePort[] outside = mem::temp_array(RulePort, (sz)arity_a + arity_b);
	RulePort[] outside_a = outside[:arity_a];
	RulePort[] outside_b = outside[arity_a..];
	for (uint slot = 1; slot <= arity_a; slot++) outside_a[slot - 1] = self.peer("a", slot);
	for (uint slot = 1; slot <= arity_b; slot++) outside_b[slot - 1] = self.peer("b", slot);
	self.need_outside_ports(outside);
	// A replicator copied into the body of an abstraction whose variable is
	// erased stays unpaired (see `copy_leaving`); the general rule does that.
	if (kind_a == REPLICATOR && kind_b == FAN) self.decline_if_the_variable_is_erased(outside_b[1]);
	if (kind_b == REPLICATOR && kind_a == FAN) self.decline_if_the_variable_is_erased(outside_a[1]);

	String[] delta_a = mem::temp_array(String, arity_a);
	String[] delta_b = mem::temp_array(String, arity_b);
	if (kind_a == REPLICATOR)
	{
		for (uint slot = 1; slot <= arity_a; slot++) delta_a[slot - 1] = self.load(delta_word("a", deltas_of_a + slot));
	}
	if (kind_b == REPLICATOR)
	{
		for (uint slot = 1; slot <= arity_b; slot++) delta_b[slot - 1] = self.load(delta_word("b", deltas_of_b + slot));
	}

	// A copy of the higher replicator gets the delta of the port it leaves by added to its level.
	bool both_replicators = kind_a == REPLICATOR && kind_b == REPLICATOR;
	String[] level_a = mem::temp_array(String, arity_b);
	String[] level_b = mem::temp_array(String, arity_a);
	for (uint exit = 1; exit <= arity_b; exit++)
	{
		level_a[exit - 1] = "level_a";
		if (!both_replicators) continue;
		String level = self.load("level_a");
		String keep = self.new_label();
		self.line(string::tformat("uble %s, level_a, level_b", keep));
		self.line(string::tformat("add %s, level_a, %s", level, delta_b[exit - 1]));
		self.label(keep);
		level_a[exit - 1] = level;
	}
	for (uint exit = 1; exit <= arity_a; exit++)
	{
		level_b[exit - 1] = "level_b";
		if (!both_replicators) continue;
		String level = self.load("level_b");
		String keep = self.new_label();
		self.line(string::tformat("ubgt %s, level_a, level_b", keep));
		self.line(string::tformat("add %s, level_b, %s", level, delta_a[exit - 1]));
		self.label(keep);
		level_b[exit - 1] = level;
	}

	String[] copy_a = mem::temp_array(String, arity_b);
	String[] copy_b = mem::temp_array(String, arity_a);
	copy_a[0] = "a";
	copy_b[0] = "b";
	for (uint exit = 2; exit <= arity_b; exit++) copy_a[exit - 1] = self.add_node(cells_a);
	for (uint exit = 2; exit <= arity_a; exit++) copy_b[exit - 1] = self.add_node(cells_b);

	// A copy is never visited, and a replicator that passed a fan is no longer known to be unpaired.
	String header_a = number(FAN_HEADER);
	String header_b = header_a;
	if (kind_a == REPLICATOR)
	{
		header_a = self.register();
		self.line(string::tformat("and %s, header_a, %d", header_a, kind_b == FAN ? CLEAR_VISITED_AND_UNPAIRED : CLEAR_VISITED));
	}
	if (kind_b == REPLICATOR)
	{
		header_b = self.register();
		self.line(string::tformat("and %s, header_b, %d", header_b, kind_a == FAN ? CLEAR_VISITED_AND_UNPAIRED : CLEAR_VISITED));
	}
	for (uint exit = 1; exit <= arity_b; exit++)
	{
		String copy = copy_a[exit - 1];
		self.store(header_a, word(copy, 0, 0));
		self.store(level_a[exit - 1], word(copy, 0, 1));
		if (kind_a == REPLICATOR && exit > 1)
		{
			for (uint slot = 1; slot <= arity_a; slot++) self.store(delta_a[slot - 1], delta_word(copy, deltas_of_a + slot));
		}
		self.link_to_outside(copy, 0, outside_b[exit - 1]);
	}
	for (uint exit = 1; exit <= arity_a; exit++)
	{
		String copy = copy_b[exit - 1];
		self.store(header_b, word(copy, 0, 0));
		self.store(level_b[exit - 1], word(copy, 0, 1));
		if (kind_b == REPLICATOR && exit > 1)
		{
			for (uint slot = 1; slot <= arity_b; slot++) self.store(delta_b[slot - 1], delta_word(copy, deltas_of_b + slot));
		}
		self.link_to_outside(copy, 0, outside_a[exit - 1]);
	}
	for (uint i = 1; i <= arity_a; i++)
	{
		for (uint j = 1; j <= arity_b; j++) self.link(copy_a[j - 1], i, copy_b[i - 1], j);
	}
}

// One function for every hot replicator arity, where `a` is the replicator and
// `b` the application below it. The application becomes the first copy and the
// replicator the one that shares the function.
fn void RuleText.write_aux_fan_replicate(&self, ZString name, uint[] hot)
{
	self.function_start(name);
	self.line("local i64:header_a, i64:level_a, i64:arity_a");
	self.line(string::tformat("mov header_a, %s", word("a", 0, 0)));
	self.line(string::tformat("mov level_a, %s", word("a", 0, 1)));
	self.line("ursh arity_a, header_a, 16");
	foreach (shape : hot)
	{
		if (shape >= PAIR_SHAPES) self.line(string::tformat("beq arity%d, arity_a, %d", shape - PAIR_SHAPES, shape - PAIR_SHAPES));
	}
	self.line(string::tformat("jmp %s", self.declined));

	foreach (shape : hot)
	{
		if (shape < PAIR_SHAPES) continue;
		uint arity = shape - PAIR_SHAPES;
		uint replicator_cells = cells_of(REPLICATOR, arity);
		uint fan_cells = cells_of(FAN, 2);
		uint deltas = 1 + auxiliary_capacity(arity);
		self.label(string::tformat("arity%d", arity));
		self.added_nodes = false;
		self.need_room(replicator_cells + (arity - 1) * fan_cells);

		RulePort[] outside = mem::temp_array(RulePort, (sz)arity + 2);
		for (uint slot = 1; slot <= arity; slot++) outside[slot - 1] = self.peer("a", slot);
		outside[arity] = self.peer("b", 0);
		outside[arity + 1] = self.peer("b", 2);
		self.need_outside_ports(outside);

		String shares_function = "a";
		String shares_argument = self.add_node(replicator_cells);
		String header = self.register();
		self.line(string::tformat("and %s, header_a, %d", header, CLEAR_VISITED));
		self.store(header, word(shares_function, 0, 0));
		self.store(header, word(shares_argument, 0, 0));
		self.store("level_a", word(shares_argument, 0, 1));
		for (uint slot = 1; slot <= arity; slot++)
		{
			self.store(self.load(delta_word("a", deltas + slot)), delta_word(shares_argument, deltas + slot));
		}
		for (uint slot = 1; slot <= arity; slot++)
		{
			String application = slot == 1 ? (String)"b" : self.add_node(fan_cells);
			self.store(number(FAN_HEADER), word(application, 0, 0));
			self.store("0", word(application, 0, 1));
			self.link_to_outside(application, 1, outside[slot - 1]);
			self.link(application, 0, shares_function, slot);
			self.link(application, 2, shares_argument, slot);
		}
		self.link_to_outside(shares_function, 0, outside[arity]);
		self.link_to_outside(shares_argument, 0, outside[arity + 1]);
		self.return_value(1);
	}
	self.function_end();
}
