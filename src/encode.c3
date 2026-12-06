module mito;
import std::collections::list;

// The paper's translation of a term into a canonical net (Figure 5).
// The outermost term has level 0, an application's argument has the
// application's level plus one, and the replicator that shares an
// abstraction's variable has the abstraction's level plus one.

struct Occurrence @private
{
	Port parent;    // the port the variable hangs from
	uint level;
	uint previous;  // earlier occurrence of the same binder in Encoder.occurrences, plus one; 0 for none
}

struct Encoder @private
{
	Net* net;
	List{Occurrence} occurrences;
	List{uint} last_occurrence_by_binder;  // one entry per enclosing abstraction: index into occurrences plus one
}

// Fills an initialized, empty net with the encoding of `term`.
fn void encode(Net* net, Term* term) => encode_at(net, term, ROOT_PORT, 0);

// Builds `term` at `level` and wires its top to `parent`; the net may hold
// other nodes. A term with free variables gets a variable node for each.
fn void encode_at(Net* net, Term* term, Port parent, uint level)
{
	Encoder encoder = { .net = net };
	encoder.occurrences.init(mem);
	encoder.last_occurrence_by_binder.init(mem);
	defer encoder.occurrences.free();
	defer encoder.last_occurrence_by_binder.free();
	encoder.emit(term, parent, level);
}

// Builds `term` and wires its top to `parent`.
fn void Encoder.emit(&self, Term* term, Port parent, uint level)
{
	Net* net = self.net;
	switch (term.kind)
	{
		case FREE_VARIABLE:
			net.link(parent, { net.add_variable(term.name), 0 });
		case BOUND_VARIABLE:
			assert(term.index < self.last_occurrence_by_binder.len(), "Bound variable index exceeds enclosing binders");
			sz binder = self.last_occurrence_by_binder.len() - 1 - term.index;
			self.occurrences.push({ parent, level, self.last_occurrence_by_binder[binder] });
			self.last_occurrence_by_binder[binder] = (uint)self.occurrences.len();
		case APPLICATION:
			uint fan = net.add(FAN, 2);
			net.link(parent, { fan, 1 });
			self.emit(term.function, { fan, 0 }, level);
			self.emit(term.argument, { fan, 2 }, level + 1);
		case NUMBER:
			net.link(parent, { net.add_number(term.number), 0 });
		case F64:
			net.link(parent, { net.add_f64(term.f64_number), 0 });
		case OPERATION:
			// Both operands are at the operation's own level: neither is an argument.
			uint operation = net.add(OPERATION, 2, (uint)term.operation.ordinal);
			net.link(parent, { operation, 1 });
			self.emit(term.left, { operation, 0 }, level);
			self.emit(term.right, { operation, 2 }, level);
		case CONSTRUCTOR:
			// A field is one level deeper, like an argument: the arm it is given to
			// receives it through an application.
			uint constructor = net.add_constructor(term.type, term.tag, (uint)term.fields.len);
			net.link(parent, { constructor, 0 });
			foreach (uint index, field : term.fields) self.emit(field, { constructor, index + 1 }, level + 1);
		case MATCH:
			// An arm ends up as the function of an application at the match's level.
			uint match = net.add(MATCH, (uint)term.arms.len + 1);
			net.link(parent, { match, 1 });
			self.emit(term.inspected, { match, 0 }, level);
			foreach (uint index, arm : term.arms) self.emit(arm, { match, index + 2 }, level);
		case CALL:
			// The method's body comes in at the call's level and is applied to the
			// arguments, so an argument is one level deeper, like a field.
			uint call = net.add_call(term.function_index, (uint)term.arguments.len, level);
			net.link(parent, { call, 1 });
			foreach (uint index, argument : term.arguments)
			{
				self.emit(argument, { call, index == 0 ? 0 : index + 1 }, level + 1);
			}
		case ARRAY:
			// An element is at the array's own level: `at` gives it as its result
			// at the at's level, as a beta reduction gives an abstraction's body.
			uint element_count = (uint)term.elements.len;
			if (self.emit_stored_array(term, parent)) break;
			if (term.constructed)
			{
				uint array = net.add_array(term.element_type, element_count);
				net.link(parent, { array, 0 });
				foreach (uint index, element : term.elements) self.emit(element, { array, index + 1 }, level);
			}
			else
			{
				uint construction = net.add_array_construction(term.element_type, term.element_type_given, element_count);
				net.link(parent, { construction, 1 });
				foreach (uint index, element : term.elements)
				{
					self.emit(element, { construction, index == 0 ? 0 : index + 1 }, level);
				}
			}
		case LENGTH:
			uint length = net.add(LENGTH, 1);
			net.link(parent, { length, 1 });
			self.emit(term.array, { length, 0 }, level);
		case AT:
			// The index comes first, on the principal port; both are at the at's level.
			uint at = net.add(AT, 2);
			net.link(parent, { at, 1 });
			self.emit(term.position, { at, 0 }, level);
			self.emit(term.array, { at, 2 }, level);
		case UPDATE:
			// Its operands come in the order it takes them, the index on the
			// principal port, and all at the update's level, as an array's elements
			// are at the array's: the value becomes one of them.
			uint update = net.add_update();
			net.link(parent, { update, 1 });
			self.emit(term.position, { update, 0 }, level);
			self.emit(term.value, { update, 2 }, level);
			self.emit(term.array, { update, 3 }, level);
		case TEXT:
			net.link(parent, { net.add_text(net.arrays.add_text(term.text)), 0 });
		case TEXT_JOIN:
			// Like an array construction: every part at the join's own level.
			if (term.parts.len == 0)
			{
				net.link(parent, { net.add_text(net.arrays.add_text({})), 0 });
				break;
			}
			uint join = net.add_text_join((uint)term.parts.len);
			net.link(parent, { join, 1 });
			foreach (uint index, part : term.parts) self.emit(part, { join, index == 0 ? 0 : index + 1 }, level);
		case ABSTRACTION:
			uint fan = net.add(FAN, 2);
			net.link(parent, { fan, 0 });
			self.last_occurrence_by_binder.push(0);
			self.emit(term.body, { fan, 1 }, level);
			self.share_variable({ fan, 2 }, level + 1, self.last_occurrence_by_binder.pop()!!);
	}
}

// Wires an abstraction's variable port to its occurrences: an eraser for none,
// a plain wire for a single occurrence at the replicator's own level, and a
// replicator otherwise.
fn void Encoder.share_variable(&self, Port variable, uint replicator_level, uint last_occurrence)
{
	Net* net = self.net;
	uint count = 0;
	for (uint at = last_occurrence; at != 0; at = self.occurrences[(sz)at - 1].previous) count++;
	if (count == 0)
	{
		net.link(variable, { net.add(ERASER), 0 });
		return;
	}
	Occurrence last = self.occurrences[(sz)last_occurrence - 1];
	if (count == 1 && last.level == replicator_level)
	{
		net.link(variable, last.parent);
		return;
	}
	uint replicator = net.add(REPLICATOR, count, replicator_level);
	net.node(replicator).flags.unpaired = true;
	net.link(variable, { replicator, 0 });
	uint slot = count;
	for (uint at = last_occurrence; at != 0; at = self.occurrences[(sz)at - 1].previous)
	{
		Occurrence occurrence = self.occurrences[(sz)at - 1];
		*net.delta({ replicator, slot }) = (int)occurrence.level - (int)replicator_level;
		net.link(occurrence.parent, { replicator, slot });
		slot--;
	}
}

// Puts `term` into the store and wires a reference to it to `parent` when it is
// an array that needs no construction to be stored: an empty array, a
// constructed array of plain values of one kind, or an array written with
// numbers of one type only whose element type, if given, is that type or Any.
// Returns false otherwise.
fn bool Encoder.emit_stored_array(&self, Term* term, Port parent)
{
	assert(term.element_type_given || term.elements.len > 0, "An array without elements needs its element type");
	StoredElementKind kind = NUMBER;
	foreach (index, element : term.elements)
	{
		StoredElementKind element_kind;
		long word;
		if (!plain_term_word(element, &element_kind, &word)) return false;
		if (index == 0) kind = element_kind;
		if (element_kind != kind) return false;
	}
	TypeIndex element_type = term.element_type;
	if (!term.constructed && term.elements.len > 0)
	{
		if (kind != NUMBER && kind != F64) return false;
		TypeIndex number_type = kind == F64 ? F64_TYPE : I64_TYPE;
		if (!term.element_type_given) element_type = number_type;
		if (!type_is_subtype(self.net.definitions, number_type, element_type)) return false;
	}
	Net* net = self.net;
	uint array = net.arrays.add(element_type, kind, (uint)term.elements.len);
	foreach (uint index, element : term.elements)
	{
		StoredElementKind element_kind;
		plain_term_word(element, &element_kind, net.arrays.word(array, index));
	}
	net.link(parent, { net.add_stored_array(array), 0 });
	return true;
}

// The word for a term that is a plain value: a number, or a constructor without fields.
fn bool plain_term_word(Term* term, StoredElementKind* kind, long* word) @private
{
	if (term.kind == NUMBER)
	{
		*kind = NUMBER;
		*word = term.number;
		return true;
	}
	if (term.kind == F64)
	{
		*kind = F64;
		*word = bitcast(term.f64_number, long);
		return true;
	}
	if (term.kind != CONSTRUCTOR || term.fields.len != 0) return false;
	*kind = CONSTRUCTOR_WITHOUT_FIELDS;
	*word = (long)term.type << 16 | term.tag;
	return true;
}
