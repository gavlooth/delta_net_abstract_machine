module mito;
import std::collections::list;
import std::math;

enum Rule
{
	FAN_ANNIHILATION,         // beta reduction
	REPLICATOR_ANNIHILATION,
	ERASER_ANNIHILATION,
	FAN_REPLICATION,          // replicator meets fan
	REPLICATOR_REPLICATION,   // replicators of different level meet
	ERASURE,                  // eraser meets the principal port of a node, or a free variable
	MERGE,
	AUX_FAN_REPLICATION,
	NUMBER_COPY,              // replicator meets number
	OPERATION_REPLICATION,    // replicator meets operation
	OPERAND,                  // operation takes its first operand
	ARITHMETIC,               // operation with both operands gives a number, or a Bool for a comparison
	CONSTRUCTOR_REPLICATION,  // replicator meets constructor
	MATCH_REPLICATION,        // replicator meets match
	SELECTION,                // match meets constructor and its arm takes the fields
	ARGUMENT_TYPE,            // call notes the type of an argument and turns to the next one
	METHOD_SELECTION,         // call has every argument's type and its method's body takes the arguments
	CALL_REPLICATION,         // replicator meets call
	RESULT_ERASURE,           // eraser meets the result of an application, operation, match or call
	REPLICATOR_DECAY,         // unpaired replicator drops its auxiliary ports that end in erasers
	ELEMENT_TYPE,             // array construction notes an element's type and turns to the next one
	ARRAY_CONSTRUCTED,        // array construction has every element and becomes an array
	ARRAY_LENGTH,             // length meets array and gives a number
	INDEX_TAKEN,              // at keeps its index and turns to the array
	ELEMENT_TAKEN,            // at meets array and gives the element at its index
	ARRAY_REPLICATION,        // replicator meets array, array construction, length, at or update
	ARRAY_STORED,             // array construction whose elements are all plain values puts them in the store
	STORED_LENGTH,            // length meets a stored array and gives a number
	STORED_ELEMENT,           // at meets a stored array and gives the element at its index
	STORED_ARRAY_COPY,        // replicator meets a stored array or a text and copies the reference
	STORED_ARRAY_ERASURE,     // eraser meets a stored array or a text, which loses one reference
	TEXT_JOINED,              // a construction that joins texts has every part and becomes a text
	TEXT_LENGTH,              // length meets a text and gives its number of characters
	TEXT_COMPARISON,          // = or < with a text kept meets another text and gives a Bool
	UPDATE_OPERAND,           // update takes its index or its value and turns to the next operand
	ELEMENT_REPLACED,         // update meets an array node: the value takes the element's slot, the old element is erased
	STORED_ELEMENT_WRITTEN,   // update meets a stored array no other node refers to and writes the value's word where it is
	STORED_ARRAY_COPIED_FOR_UPDATE,  // update meets a stored array other nodes refer to: copies its words, then writes the copy
	STORED_ARRAY_TO_NODES,    // update meets a stored array with a value that is not a plain value of its kind: an array node
}

// Rules after which the node that waited for a value stays, holding what it
// took, and the walk goes on from it.
fn bool rule_keeps_the_waiting_node(Rule rule) @inline
{
	return rule == OPERAND || rule == ARGUMENT_TYPE || rule == ELEMENT_TYPE || rule == INDEX_TAKEN || rule == UPDATE_OPERAND;
}

// Equal agents annihilate; any other pair commutes. Only levels tell replicators
// apart: in nets built from terms, replicators of one level that meet are equal.
fn bool annihilates(Node x, Node y) @inline
{
	if (is_data(x.kind)) return false;
	return x.kind == y.kind && (x.kind != REPLICATOR || x.level == y.level);
}

// The result of `operation` on two I64s. A comparison gives 1 for true and
// 0 for false, the tags of True and False. Returns false when there is no
// result: division by zero, or a result that does not fit 64 bits.
fn bool compute(Operation operation, long left, long right, long* result)
{
	switch (operation)
	{
		case ADD:
			long? sum = left.overflow_add(right);
			if (catch sum) return false;
			*result = sum;
		case SUBTRACT:
			long? difference = left.overflow_sub(right);
			if (catch difference) return false;
			*result = difference;
		case MULTIPLY:
			long? product = left.overflow_mul(right);
			if (catch product) return false;
			*result = product;
		case DIVIDE:
			if (right == 0 || (left == long::min && right == -1)) return false;
			*result = left / right;
		case REMAINDER:
			if (right == 0 || (left == long::min && right == -1)) return false;
			*result = left % right;
		case EQUAL:
			*result = left == right ? 1 : 0;
		case LESS:
			*result = left < right ? 1 : 0;
	}
	return true;
}

// The result of `operation` on two F64s, as its bits, or 1 or 0 for a
// comparison, which follows IEEE 754 (a NaN is neither equal to nor less than
// anything). Division follows IEEE 754 too, so dividing by zero gives an
// infinity or a NaN. Returns false for the remainder, which F64s do not have,
// and for an overflow: an infinite result of an addition, a subtraction or a
// multiplication of finite numbers.
fn bool compute_f64(Operation operation, double left, double right, long* result)
{
	double value;
	switch (operation)
	{
		case ADD: value = left + right;
		case SUBTRACT: value = left - right;
		case MULTIPLY: value = left * right;
		case DIVIDE: value = left / right;
		case REMAINDER: return false;
		case EQUAL:
			*result = left == right ? 1 : 0;
			return true;
		case LESS:
			*result = left < right ? 1 : 0;
			return true;
	}
	if (operation != DIVIDE && is_infinite(value) && !is_infinite(left) && !is_infinite(right)) return false;
	*result = bitcast(value, long);
	return true;
}

fn bool is_infinite(double value) @inline => math::is_inf(value);

// `operation` on two numbers given as their value cells; `f64` tells whether
// both are F64s, since an I64 and an F64 have no result together.
fn bool compute_numbers(Operation operation, bool f64, long left, long right, long* result) @inline
{
	return f64 ? compute_f64(operation, bitcast(left, double), bitcast(right, double), result) : compute(operation, left, right, result);
}

// A node that is a value or waits for one: a number, a text, an operation, a
// constructor, a match, a call, an array and the nodes that make, read or change one.
fn bool is_data(Kind kind) @inline
{
	switch (kind)
	{
		case NUMBER:
		case OPERATION:
		case CONSTRUCTOR:
		case MATCH:
		case CALL:
		case ARRAY:
		case ARRAY_CONSTRUCTION:
		case LENGTH:
		case AT:
		case STORED_ARRAY:
		case TEXT:
		case UPDATE:
			return true;
		default:
			return false;
	}
}

// A node that a call, an array construction, a length or an at can take when
// their principal ports meet: a number, a text, a constructor, an array of
// either form, or a fan, which faces such a node with its principal port only
// as an abstraction.
fn bool is_value(Kind kind) @inline
{
	return kind == NUMBER || kind == TEXT || kind == CONSTRUCTOR || is_array(kind) || kind == FAN;
}

fn bool is_array(Kind kind) @inline => kind == ARRAY || kind == STORED_ARRAY;

// How many elements an array of either form has.
fn uint array_length(Net* net, uint array) @inline
{
	Node header = *net.node(array);
	return header.kind == ARRAY ? header.element_count() : net.arrays.arrays[header.stored_array].length;
}

// The type of the value `value`: I64 or F64 for a number, Text for a text,
// Function for an abstraction, a constructor's own type, and for an array the
// instance of Array its element type has (`array_type_of`).
fn TypeIndex type_of_value(Net* net, uint value) @inline
{
	Node header = *net.node(value);
	switch (header.kind)
	{
		case NUMBER: return header.flags.f64 ? F64_TYPE : I64_TYPE;
		case TEXT: return TEXT_TYPE;
		case CONSTRUCTOR: return header.type;
		case ARRAY: return array_type_of(net.definitions, header.type);
		case STORED_ARRAY: return array_type_of(net.definitions, net.arrays.arrays[header.stored_array].element_type);
		default: return FUNCTION_TYPE;
	}
}

// Whether a rule exists for `a` and `b`, whose principal ports are wired
// together. Pairs without one stay in the net: a number applied as a function,
// an operation on a function, a division by zero, a match with no arm for the
// constructor it meets, a call whose arguments no method accepts or for which
// no accepting method is the most specific, an array element whose type is not
// the given element type, a part of a text join that is neither a text nor a
// number, a length of something that is not an array or a text, an at of
// something that is not an array, an index that is not an I64 or is outside
// the array, an update of something that is not an array.
fn bool can_interact(Net* net, uint a, uint b, uint* selected_method = null)
{
	if (selected_method) *selected_method = uint::max;
	Node x = *net.node(a);
	Node y = *net.node(b);
	if (x.kind == OPERATION && (y.kind == NUMBER || y.kind == TEXT)) return operation_can_take(net, a, b);
	if ((x.kind == NUMBER || x.kind == TEXT) && y.kind == OPERATION) return operation_can_take(net, b, a);
	if (x.kind == MATCH && y.kind == CONSTRUCTOR) return (uint)y.tag + 1 < x.arity;
	if (x.kind == CONSTRUCTOR && y.kind == MATCH) return (uint)x.tag + 1 < y.arity;
	if (x.kind == CALL && is_value(y.kind)) return call_can_take(net, a, b, selected_method);
	if (y.kind == CALL && is_value(x.kind)) return call_can_take(net, b, a, selected_method);
	if (x.kind == ARRAY_CONSTRUCTION && is_value(y.kind)) return construction_can_take(net, a, b);
	if (y.kind == ARRAY_CONSTRUCTION && is_value(x.kind)) return construction_can_take(net, b, a);
	if (x.kind == LENGTH && is_value(y.kind)) return is_array(y.kind) || y.kind == TEXT;
	if (y.kind == LENGTH && is_value(x.kind)) return is_array(x.kind) || x.kind == TEXT;
	if (x.kind == AT && is_value(y.kind)) return at_can_take(net, a, b);
	if (y.kind == AT && is_value(x.kind)) return at_can_take(net, b, a);
	if (x.kind == UPDATE && is_value(y.kind)) return update_can_take(net, a, b);
	if (y.kind == UPDATE && is_value(x.kind)) return update_can_take(net, b, a);
	if (is_data(x.kind) && is_data(y.kind)) return false;
	if (x.kind == FAN && is_data(y.kind)) return false;
	if (y.kind == FAN && is_data(x.kind)) return false;
	return true;
}

// Without a given element type every value is taken; with one, only a value of
// that type or a subtype. A join takes texts and numbers, and its last part only
// once every part before it is a text or a number on its slot, not one still
// behind a replicator that copied the join; the walk copies those first. Only
// the kinds and the wires of the parts are read, since they are not locked.
fn bool construction_can_take(Net* net, uint construction, uint value) @private
{
	ArrayConstructionState state = *net.construction_state(construction);
	if (state.joins_text)
	{
		Kind kind = net.kind_of(value);
		if (kind != TEXT && kind != NUMBER) return false;
		if (state.looked_at + 1 < net.node(construction).arity) return true;
		for (uint slot = 2; slot <= state.looked_at + 1; slot++)
		{
			Port part = net.peer({ construction, slot });
			Kind part_kind = net.kind_of(part.node);
			if (part.slot != 0 || (part_kind != TEXT && part_kind != NUMBER)) return false;
		}
		return true;
	}
	if (!state.element_type_given) return true;
	return type_is_subtype(net.definitions, type_of_value(net, value), net.node(construction).type);
}

// First an I64 as the index, then an array that has an element there.
fn bool at_can_take(Net* net, uint at, uint value) @private
{
	Node taken = *net.node(value);
	if (net.node(at).arity == 2) return taken.kind == NUMBER && !taken.flags.f64;
	long index = *net.value(at);
	return is_array(taken.kind) && index >= 0 && index < array_length(net, value);
}

// First an I64 as the index, then any value, then an array that has an
// element at the index. Only what the update keeps is read, not its operands
// on the other slots.
fn bool update_can_take(Net* net, uint update, uint value) @private
{
	Node taken = *net.node(value);
	switch (net.node(update).operands_taken)
	{
		case 0: return taken.kind == NUMBER && !taken.flags.f64;
		case 1: return true;
	}
	if (!is_array(taken.kind)) return false;
	long index = *net.update_index(update);
	return index >= 0 && index < array_length(net, value);
}

// Whether the update of `array` turns a stored array into an array node: the
// value it took is not a plain value of the stored array's element kind.
fn bool update_makes_nodes(Net* net, uint update, uint array) @private
{
	Node header = *net.node(array);
	if (header.kind != STORED_ARRAY) return false;
	Node update_header = *net.node(update);
	return !update_header.flags.plain_value || update_header.value_kind != net.arrays.arrays[header.stored_array].element_kind;
}

// Cells an update adds to the net when it takes `value`: none for the index
// or the value; for the array, an eraser for the index and one for a value
// written as a word, which may be behind a replicator, or for the element an
// array node loses; an array node and a node per element, a number at most,
// when a stored array becomes one.
fn ulong cells_added_by_update(Net* net, uint update, uint value)
{
	if (net.node(update).operands_taken < 2) return 0;
	if (!update_makes_nodes(net, update, value)) return 4;
	ulong length = array_length(net, value);
	return 4 + 4 * length;
}

fn bool call_can_take(Net* net, uint call, uint value, uint* selected_method = null) @private
{
	if (net.call_state(call).looked_at + 1 < selecting_arguments(net, call)) return true;
	uint method;
	if (!select_method_for_call(net, call, value, &method)) return false;
	if (selected_method) *selected_method = method;
	return true;
}

// How many of a call's first arguments select its method (see
// `Definitions.add_function`); the call takes the types of those only.
fn uint selecting_arguments(Net* net, uint call) @inline
{
	Definitions* definitions = net.definitions;
	uint function = net.node(call).function;
	if (!definitions || function >= definitions.functions.len()) return net.node(call).arity;
	GenericFunction* generic = &definitions.functions[function];
	return generic.arity == net.node(call).arity ? generic.selecting_arguments : net.node(call).arity;
}

// Whether `call`, whose principal port meets a value, is a call of a function
// that ends the run, at its last selecting argument (see
// `Definitions.add_function`). Such a function has no methods, so no rule
// takes that value.
fn bool call_ends_the_run(Net* net, uint call)
{
	Definitions* definitions = net.definitions;
	Node header = *net.node(call);
	if (!definitions || header.function >= definitions.functions.len()) return false;
	GenericFunction* generic = &definitions.functions[header.function];
	return generic.ends_the_run && generic.arity == header.arity && net.call_state(call).looked_at + 1 >= generic.selecting_arguments;
}

// The method for a call that has looked at every selecting argument but the
// last, which is `last_argument`. The argument types of a call of up to 16
// arguments are gathered on the stack; this runs up to three times per method
// selection.
fn bool select_method_for_call(Net* net, uint call, uint last_argument, uint* method)
{
	if (!net.definitions) return false;
	uint arity = net.node(call).arity;
	TypeIndex[16] few;
	if (arity > few.len)
	{
		@pool()
		{
			TypeIndex[] types = mem::temp_array(TypeIndex, arity);
			argument_types(net, call, last_argument, types);
			return net.definitions.select_method(net.node(call).function, types, method);
		};
	}
	argument_types(net, call, last_argument, few[:arity]);
	return net.definitions.select_method(net.node(call).function, few[:arity], method);
}

// The types of a call's arguments: those it has looked at, then the last
// selecting one's, then Any for the arguments that do not select.
fn void argument_types(Net* net, uint call, uint last_argument, TypeIndex[] types) @inline
{
	TypeIndex* looked_at = net.looked_at_types(call);
	usz selecting = selecting_arguments(net, call);
	for (usz argument = 0; argument + 1 < selecting; argument++) types[argument] = looked_at[argument];
	types[selecting - 1] = type_of_value(net, last_argument);
	for (usz argument = selecting; argument < types.len; argument++) types[argument] = ANY_TYPE;
}

// Cells a call adds to the net when it takes `value`: none until the last
// selecting argument, then its method's body and one application per argument.
fn ulong cells_added_by_call(Net* net, uint call, uint value, uint selected_method = uint::max)
{
	if (net.call_state(call).looked_at + 1 < selecting_arguments(net, call)) return 0;
	uint method = selected_method;
	if (method == uint::max && !select_method_for_call(net, call, value, &method)) return 0;
	return (ulong)net.definitions.methods[method].body_cell_count + (ulong)net.node(call).arity * cells_of_application();
}

fn uint cells_of_application() @inline
{
	Node application = { .kind = FAN, .arity = 2 };
	return application.cell_count_of_node();
}

// The first operand is a number, or a text for = and <; the second must be of
// the same type, and numbers must have a result.
fn bool operation_can_take(Net* net, uint operation, uint operand) @private
{
	Node header = *net.node(operation);
	Node taken = *net.node(operand);
	bool text = taken.kind == TEXT;
	if (header.arity == 2) return !text || is_comparison(header.operation);
	if (header.flags.text != text) return false;
	if (text) return true;
	if (header.flags.f64 != taken.flags.f64) return false;
	long result;
	return compute_numbers(header.operation, header.flags.f64, *net.value(operation), *net.value(operand), &result);
}

// `a` and `b` are nodes whose principal ports are wired together and for which
// `can_interact` holds. Annihilation and commutation are all six rules of the
// paper's Figure 4: a fan counts as level 0 with zero deltas, an eraser as
// arity 0. Numbers, operations, constructors, matches, calls, arrays and the
// nodes that make, read or change arrays are copied and erased by the same
// commutation; only an operation meeting a number, a match meeting a
// constructor, and a call, an array construction, a length, an at or an update
// meeting a value have rules of their own.
fn Rule interact(Net* net, uint a, uint b, uint selected_method = uint::max)
{
	Node x = *net.node(a);
	Node y = *net.node(b);
	if (x.kind == OPERATION && (y.kind == NUMBER || y.kind == TEXT)) return take_operand(net, a, b);
	if ((x.kind == NUMBER || x.kind == TEXT) && y.kind == OPERATION) return take_operand(net, b, a);
	if (x.kind == MATCH && y.kind == CONSTRUCTOR) return select_arm(net, a, b);
	if (x.kind == CONSTRUCTOR && y.kind == MATCH) return select_arm(net, b, a);
	if (x.kind == CALL && is_value(y.kind)) return take_argument(net, a, b, selected_method);
	if (y.kind == CALL && is_value(x.kind)) return take_argument(net, b, a, selected_method);
	if (x.kind == ARRAY_CONSTRUCTION && is_value(y.kind)) return take_element(net, a, b);
	if (y.kind == ARRAY_CONSTRUCTION && is_value(x.kind)) return take_element(net, b, a);
	if (x.kind == LENGTH && is_value(y.kind)) return take_length(net, a, b);
	if (y.kind == LENGTH && is_value(x.kind)) return take_length(net, b, a);
	if (x.kind == AT && is_value(y.kind)) return x.arity == 2 ? take_index(net, a, b) : take_element_at(net, a, b);
	if (y.kind == AT && is_value(x.kind)) return y.arity == 2 ? take_index(net, b, a) : take_element_at(net, b, a);
	if (x.kind == UPDATE && is_value(y.kind)) return take_update_operand(net, a, b);
	if (y.kind == UPDATE && is_value(x.kind)) return take_update_operand(net, b, a);
	if (annihilates(x, y))
	{
		assert(x.arity == y.arity, "Equal replicators must have the same number of auxiliary ports");
		annihilate(net, a, b);
		switch (x.kind)
		{
			case FAN: return FAN_ANNIHILATION;
			case REPLICATOR: return REPLICATOR_ANNIHILATION;
			default: return ERASER_ANNIHILATION;
		}
	}
	commute(net, a, b);
	if (x.kind == ERASER || y.kind == ERASER)
	{
		return refers_to_store(x.kind) || refers_to_store(y.kind) ? Rule.STORED_ARRAY_ERASURE : Rule.ERASURE;
	}
	if (x.kind == NUMBER || y.kind == NUMBER) return NUMBER_COPY;
	if (x.kind == OPERATION || y.kind == OPERATION) return OPERATION_REPLICATION;
	if (x.kind == CONSTRUCTOR || y.kind == CONSTRUCTOR) return CONSTRUCTOR_REPLICATION;
	if (x.kind == MATCH || y.kind == MATCH) return MATCH_REPLICATION;
	if (x.kind == CALL || y.kind == CALL) return CALL_REPLICATION;
	if (refers_to_store(x.kind) || refers_to_store(y.kind)) return STORED_ARRAY_COPY;
	if (is_data(x.kind) || is_data(y.kind)) return ARRAY_REPLICATION;
	return x.kind == y.kind ? Rule.REPLICATOR_REPLICATION : Rule.FAN_REPLICATION;
}

// The operation's principal port has reached a number or a text. The first
// time, the operation keeps it (a text by its entry in the store, with the
// reference the text node had) and turns its principal port to the second
// operand. The second time, it is replaced by the result: a number, or the
// Bool constructor True or False for a comparison.
fn Rule take_operand(Net* net, uint operation, uint operand) @private
{
	Node taken = *net.node(operand);
	if (net.node(operation).arity == 2)
	{
		Port second_operand = net.peer({ operation, 2 });
		net.set_arity(operation, 1);
		if (taken.kind == TEXT)
		{
			net.arrays.change_references(taken.stored_array, 1);
			net.set_value(operation, taken.stored_array);
			net.node(operation).flags.text = true;
		}
		else
		{
			net.set_value(operation, *net.value(operand));
			net.node(operation).flags.f64 = taken.flags.f64;
		}
		net.link({ operation, 0 }, second_operand);
		net.remove(operand);
		return OPERAND;
	}
	Operation computed_operation = net.node(operation).operation;
	Port above = net.peer({ operation, 1 });
	if (taken.kind == TEXT)
	{
		int order = compare_texts(net.arrays.text((uint)*net.value(operation)), net.arrays.text(taken.stored_array));
		bool holds = computed_operation == EQUAL ? order == 0 : order < 0;
		net.link({ net.add_constructor(BOOL_TYPE, holds ? TRUE_TAG : FALSE_TAG, 0), 0 }, above);
		net.remove(operand);
		net.remove(operation);
		return TEXT_COMPARISON;
	}
	long result;
	bool computed = compute_numbers(computed_operation, taken.flags.f64, *net.value(operation), *net.value(operand), &result);
	assert(computed, "can_interact lets only computable operations through");
	if (is_comparison(computed_operation))
	{
		net.link({ net.add_constructor(BOOL_TYPE, (ushort)result, 0), 0 }, above);
		net.remove(operand);
	}
	else
	{
		*net.value(operand) = result;
		net.link({ operand, 0 }, above);
	}
	net.remove(operation);
	return ARITHMETIC;
}

fn bool is_comparison(Operation operation) @inline => operation == EQUAL || operation == LESS;

// The array construction's principal port has reached a value. Before the last
// element, it notes the value's type (keeping the most specific type all the
// elements share when no element type is given), moves the value to the slot of
// the elements it has looked at, and turns its principal port to the next
// element. At the last element it becomes an array of the elements in order:
// a stored array when they are all plain values of one element kind, an array
// node otherwise.
fn Rule take_element(Net* net, uint construction, uint value) @private
{
	uint arity = net.node(construction).arity;
	ArrayConstructionState state = *net.construction_state(construction);
	TypeIndex element_type = net.node(construction).type;
	if (!state.element_type_given && !state.joins_text)
	{
		TypeIndex type = type_of_value(net, value);
		element_type = state.looked_at == 0 ? type : common_type(net.definitions, element_type, type);
	}
	if (state.looked_at + 1 < arity)
	{
		uint looked_at_slot = state.looked_at + 2;
		Port next_element = net.peer({ construction, looked_at_slot });
		net.link({ construction, looked_at_slot }, { value, 0 });
		net.link({ construction, 0 }, next_element);
		net.node(construction).type = element_type;
		net.construction_state(construction).looked_at++;
		return ELEMENT_TYPE;
	}
	if (state.joins_text) return join_text(net, construction, value);
	if (store_plain_elements(net, construction, value, element_type)) return ARRAY_STORED;
	uint array = net.add_array(element_type, arity);
	for (uint element = 1; element <= arity; element++)
	{
		net.link({ array, element }, element < arity ? net.peer({ construction, element + 1 }) : (Port){ value, 0 });
	}
	net.link({ array, 0 }, net.peer({ construction, 1 }));
	net.remove(construction);
	return ARRAY_CONSTRUCTED;
}

// `construction` has looked at every element but the last, `value`. When all
// its elements are plain values of one kind, puts them in the store, replaces
// them and the construction by a reference to the stored array, and returns
// true. An element still behind a replicator is not plain here.
fn bool store_plain_elements(Net* net, uint construction, uint value, TypeIndex element_type) @private
{
	uint element_count = net.node(construction).arity;
	StoredElementKind first_kind;
	for (uint element = 1; element <= element_count; element++)
	{
		Port taken = element < element_count ? net.peer({ construction, element + 1 }) : (Port){ value, 0 };
		StoredElementKind kind;
		long word;
		if (!net.plain_word(taken, &kind, &word)) return false;
		if (element == 1) first_kind = kind;
		if (kind != first_kind) return false;
	}
	uint array = net.arrays.add(element_type, first_kind, element_count);
	for (uint element = 1; element <= element_count; element++)
	{
		Port taken = element < element_count ? net.peer({ construction, element + 1 }) : (Port){ value, 0 };
		StoredElementKind kind;
		net.plain_word(taken, &kind, net.arrays.word(array, element - 1));
		net.remove(taken.node);
	}
	net.link({ net.add_stored_array(array), 0 }, net.peer({ construction, 1 }));
	net.remove(construction);
	return true;
}

// The length's principal port has reached an array or a text. The result is
// the number of elements, or of characters. An array node's elements end in
// erasers; a stored array or a text is only one reference fewer.
fn Rule take_length(Net* net, uint length, uint array) @private
{
	Kind kind = net.node(array).kind;
	uint count = kind == TEXT ? characters_in(net.arrays.text(net.node(array).stored_array)) : array_length(net, array);
	net.link({ net.add_number(count), 0 }, net.peer({ length, 1 }));
	if (kind == ARRAY)
	{
		for (uint element = 1; element <= count; element++) net.link({ net.add(ERASER), 0 }, net.peer({ array, element }));
	}
	net.remove(length);
	net.remove(array);
	switch (kind)
	{
		case TEXT: return TEXT_LENGTH;
		case STORED_ARRAY: return STORED_LENGTH;
		default: return ARRAY_LENGTH;
	}
}

// A join has looked at every part but the last, `value`, and every part is a
// text or a number (see `construction_can_take`): it becomes one text of the
// parts in order, a number written as `append_number_text` writes it.
fn Rule join_text(Net* net, uint construction, uint value) @private
{
	uint part_count = net.node(construction).arity;
	if (part_count == 1 && net.node(value).kind == TEXT)
	{
		net.link({ value, 0 }, net.peer({ construction, 1 }));
		net.remove(construction);
		return TEXT_JOINED;
	}
	@pool()
	{
		DString joined;
		joined.init(tmem);
		for (uint part = 1; part <= part_count; part++)
		{
			uint node = part < part_count ? net.peer({ construction, part + 1 }).node : value;
			Node header = *net.node(node);
			if (header.kind == TEXT)
			{
				joined.append(net.arrays.text(header.stored_array));
			}
			else
			{
				append_number_text(&joined, header.flags.f64, *net.value(node));
			}
			net.remove(node);
		}
		uint text = net.arrays.add_text(joined.str_view());
		net.link({ net.add_text(text), 0 }, net.peer({ construction, 1 }));
	};
	net.remove(construction);
	return TEXT_JOINED;
}

// A number as `text(...)` and a join of texts write it: an I64 in decimal; an
// F64 as a printed result does (`append_f64_value`).
fn void append_number_text(DString* out, bool f64, long value)
{
	if (f64)
	{
		append_f64_value(out, bitcast(value, double));
		return;
	}
	out.appendf("%d", value);
}

// The characters of UTF-8 bytes: every byte that does not continue a character.
fn uint characters_in(String bytes)
{
	uint count = 0;
	foreach (byte : bytes)
	{
		if ((byte & 0xC0) != 0x80) count++;
	}
	return count;
}

// Byte order of UTF-8, which is the order of the characters' code points; a
// text before every longer text that it begins.
fn int compare_texts(String a, String b)
{
	sz common = min(a.len, b.len);
	for (sz index = 0; index < common; index++)
	{
		if (a[index] != b[index]) return a[index] < b[index] ? -1 : 1;
	}
	return a.len < b.len ? -1 : a.len > b.len ? 1 : 0;
}

// The at's principal port has reached its index: the at keeps the number and
// turns its principal port to the array.
fn Rule take_index(Net* net, uint at, uint number) @private
{
	Port array = net.peer({ at, 2 });
	net.set_arity(at, 1);
	net.set_value(at, *net.value(number));
	net.link({ at, 0 }, array);
	net.remove(number);
	return INDEX_TAKEN;
}

// The at's principal port has reached an array with an element at its index.
// That element is wired to the at's result in one step, whatever the length of
// the array: an array node's element itself, while its other elements end in
// erasers, or a new node for the stored word, while the stored array loses only
// this reference.
fn Rule take_element_at(Net* net, uint at, uint array) @private
{
	uint index = (uint)*net.value(at);
	if (net.node(array).kind == STORED_ARRAY)
	{
		uint stored = net.node(array).stored_array;
		StoredElementKind kind = net.arrays.arrays[stored].element_kind;
		net.link({ net.add_plain_value(kind, *net.arrays.word(stored, index)), 0 }, net.peer({ at, 1 }));
		net.remove(at);
		net.remove(array);
		return STORED_ELEMENT;
	}
	uint taken = index + 1;
	net.link(net.peer({ array, taken }), net.peer({ at, 1 }));
	uint length = net.node(array).element_count();
	for (uint element = 1; element <= length; element++)
	{
		if (element != taken) net.link({ net.add(ERASER), 0 }, net.peer({ array, element }));
	}
	net.remove(at);
	net.remove(array);
	return ELEMENT_TAKEN;
}

// The update's principal port has reached a value. The index, then the value,
// moves to the slot of the operands it has taken, and its principal port turns
// to the next operand; the update keeps the index, and the value's type and
// word. The last operand, the array, is changed (`update_element`).
fn Rule take_update_operand(Net* net, uint update, uint value) @private
{
	uint taken = net.node(update).operands_taken;
	if (taken == 2) return update_element(net, update, value);
	if (taken == 0)
	{
		*net.update_index(update) = *net.value(value);
	}
	else
	{
		Node* header = net.node(update);
		header.value_type = type_of_value(net, value);
		StoredElementKind kind;
		header.flags.plain_value = net.plain_word({ value, 0 }, &kind, net.update_word(update));
		header.value_kind = kind;
	}
	uint taken_slot = taken + 2;
	Port next_operand = net.peer({ update, taken_slot });
	net.link({ update, taken_slot }, { value, 0 });
	net.link({ update, 0 }, next_operand);
	net.node(update).operands_taken = (char)(taken + 1);
	return UPDATE_OPERAND;
}

// The update's principal port has reached an array with an element at the
// index it keeps. The result is the array with the value as its element at
// the index, and as its element type the most specific type that its element
// type and the value's type share, as an array construction finds one
// without a given type:
// - an array node: the value takes the element's slot, and the element it
//   replaces ends in an eraser;
// - a stored array, with a plain value of its element kind: the value's word
//   is written where the array is when this reference is the only one, and
//   into a copy of the words otherwise, so that no other holder sees the change
//   (see `ArrayStore.has_one_reference`);
// - a stored array with another value: an array node of its elements as
//   nodes, the value among them, while the stored array loses this reference.
// The value on slot 3 is wired where it goes, or dropped when its word is
// written, and the index on slot 2 is dropped (`drop_kept_operand`).
fn Rule update_element(Net* net, uint update, uint array) @private
{
	Node kept = *net.node(update);
	uint index = (uint)*net.update_index(update);
	Port value = net.peer({ update, 3 });
	Port result = net.peer({ update, 1 });
	Node header = *net.node(array);
	Rule rule;
	if (header.kind == ARRAY)
	{
		Port replaced = net.peer({ array, index + 1 });
		net.link({ array, index + 1 }, value);
		net.link({ net.add(ERASER), 0 }, replaced);
		net.node(array).type = common_type(net.definitions, header.type, kept.value_type);
		net.link({ array, 0 }, result);
		rule = ELEMENT_REPLACED;
	}
	else
	{
		// Only the entry's fields that do not change while it is in use are
		// read, not its count, which other agents change.
		uint stored = header.stored_array;
		StoredArray* entry = &net.arrays.arrays[stored];
		TypeIndex element_type = common_type(net.definitions, entry.element_type, kept.value_type);
		if (update_makes_nodes(net, update, array))
		{
			uint length = entry.length;
			uint nodes = net.add_array(element_type, length);
			for (uint element = 0; element < length; element++)
			{
				Port taken = element == index ? value : (Port){ net.add_plain_value(entry.element_kind, *net.arrays.word(stored, element)), 0 };
				net.link({ nodes, element + 1 }, taken);
			}
			net.link({ nodes, 0 }, result);
			net.remove(array);
			rule = STORED_ARRAY_TO_NODES;
		}
		else
		{
			rule = STORED_ELEMENT_WRITTEN;
			if (!net.arrays.has_one_reference(stored))
			{
				uint copy = net.arrays.copy_from(&net.arrays, stored);
				net.arrays.change_references(copy, 1);
				net.arrays.change_references(stored, -1);
				net.node(array).stored_array = copy;
				stored = copy;
				rule = STORED_ARRAY_COPIED_FOR_UPDATE;
			}
			*net.arrays.word(stored, index) = *net.update_word(update);
			net.arrays.arrays[stored].element_type = element_type;
			net.link({ array, 0 }, result);
			drop_kept_operand(net, value);
		}
	}
	drop_kept_operand(net, net.peer({ update, 2 }));
	net.remove(update);
	return rule;
}

// Drops an operand an update took and keeps no more: the plain value itself
// when it is still on the update's slot, or else, behind the replicator that
// copied the update, an eraser.
fn void drop_kept_operand(Net* net, Port operand) @private
{
	Node header = *net.node(operand.node);
	if (operand.slot == 0 && (header.kind == NUMBER || (header.kind == CONSTRUCTOR && header.arity == 0)))
	{
		net.remove(operand.node);
		return;
	}
	net.link({ net.add(ERASER), 0 }, operand);
}

// The call's principal port has reached a value. Before the last selecting
// argument, the call notes the value's type, moves the value to the slot of the
// arguments it has looked at, and turns its principal port to the next
// argument. At the last selecting argument it selects its method, whose body,
// put into the net at the call's level, is applied to the arguments, one
// application each; the result of the last application is the result of the
// call. The arguments after the selecting ones go to the body as they are.
fn Rule take_argument(Net* net, uint call, uint value, uint selected_method = uint::max) @private
{
	uint arity = net.node(call).arity;
	uint selecting = selecting_arguments(net, call);
	CallState state = *net.call_state(call);
	if (state.looked_at + 1 < selecting)
	{
		uint looked_at_slot = state.looked_at + 2;
		net.looked_at_types(call)[state.looked_at] = type_of_value(net, value);
		Port next_argument = net.peer({ call, looked_at_slot });
		net.link({ call, looked_at_slot }, { value, 0 });
		net.link({ call, 0 }, next_argument);
		net.call_state(call).looked_at++;
		return ARGUMENT_TYPE;
	}
	uint method = selected_method;
	if (method == uint::max)
	{
		bool selected = select_method_for_call(net, call, value, &method);
		assert(selected, "can_interact lets only calls with a method through");
	}
	Port function = instantiate_body(net, method, state.level);
	for (uint argument = 1; argument <= arity; argument++)
	{
		uint application = net.add(FAN, 2);
		net.link({ application, 0 }, function);
		// Looked-at arguments sit one slot up; the ones after the selecting ones on their own slot.
		Port given = argument < selecting ? net.peer({ call, argument + 1 })
			: argument == selecting ? (Port){ value, 0 } : net.peer({ call, argument });
		net.link({ application, 2 }, given);
		function = { application, 1 };
	}
	net.link(function, net.peer({ call, 1 }));
	net.remove(call);
	return METHOD_SELECTION;
}

// Puts a copy of the method's stored body into the net, every replicator and
// call in it `level` levels deeper than stored, and returns the port that is the
// body's top. That port is not wired yet. Each node is added on its own, so the
// cells of nodes removed earlier are used again. A stored array or a text of
// the body is copied from the definitions' store into the net's. On the shared
// net an agent with an old reference may read a reused node's kind, arity and
// ports without a lock, so the header is written whole and every other cell
// as one atomic word, as `Net.write_header` and `Net.link` do. (Plain stores
// when the walker works alone were measured to cost more, not less.)
fn Port instantiate_body(Net* net, uint method, uint level) @private
{
	Definitions* definitions = net.definitions;
	Method stored = definitions.methods[method];
	Cell[] body = definitions.body_cells.array_view()[stored.first_body_cell:stored.body_cell_count];
	uint first = body[ROOT_NODE].node.cell_count_of_node();
	Port top;
	@pool()
	{
		uint[] node_at = mem::temp_array(uint, body.len);  // the net node made for the stored node at each offset
		for (uint at = first; at < body.len; at += body[at].node.cell_count_of_node())
		{
			Node header = body[at].node;
			uint node = net.add(header.kind, header.port_count());
			uint cell_count = header.cell_count_of_node();
			// Skip port cells (1 .. 1 + port_count()): Loop 2 writes every port immediately below.
			uint first_data_cell = 2 + header.port_count();
			for (uint cell = first_data_cell; cell < cell_count; cell++)
			{
				@atomic_store(*(ulong*)&net.cells[node + cell], bitcast(body[at + cell], ulong), RELAXED);
			}
			if (header.kind == REPLICATOR) header.level += level;
			if (header.kind == CALL)
			{
				CallState state = body[at + 2 + header.arity].call;
				state.level += level;
				@atomic_store(*(ulong*)&net.cells[node + 2 + header.arity], bitcast(state, ulong), RELAXED);
			}
			if (refers_to_store(header.kind))
			{
				header.stored_array = net.arrays.copy_from(&definitions.arrays, header.stored_array);
				net.arrays.change_references(header.stored_array, 1);
			}
			net.write_header(node, header);
			node_at[at] = node;
		}
		for (uint at = first; at < body.len; at += body[at].node.cell_count_of_node())
		{
			uint last = body[at].node.port_count();
			for (uint slot = 0; slot <= last; slot++)
			{
				Port peer = body[at + 1 + slot].peer;
				if (peer.node == ROOT_NODE)
				{
					top = { node_at[at], slot };
					continue;
				}
				Port port = { node_at[peer.node], peer.slot };
				@atomic_store(*(ulong*)&net.cells[node_at[at] + 1 + slot], bitcast(port, ulong), RELAXED);
			}
		}
	};
	return top;
}

// The match's principal port has reached a constructor. The arm for the
// constructor's tag is applied to the fields, one application per field, and
// the result of the last application is the result of the match. The other
// arms end in erasers, which the reducer applies at once.
fn Rule select_arm(Net* net, uint match, uint constructor) @private
{
	uint arms = net.node(match).arity - 1;
	uint tag = net.node(constructor).tag;
	Port function = net.peer({ match, 2 + tag });
	for (uint field = 1; field <= net.node(constructor).arity; field++)
	{
		uint application = net.add(FAN, 2);
		net.link({ application, 0 }, function);
		net.link({ application, 2 }, net.peer({ constructor, field }));
		function = { application, 1 };
	}
	net.link(function, net.peer({ match, 1 }));
	for (uint arm = 0; arm < arms; arm++)
	{
		if (arm != tag) net.link({ net.add(ERASER), 0 }, net.peer({ match, 2 + arm }));
	}
	net.remove(match);
	net.remove(constructor);
	return SELECTION;
}

// `eraser` faces slot 1 of `node`, an application, operation, match or call:
// nothing uses the node's result. Slot 1 is the only port through which an
// application-like node gives anything; its other ports lead to what it would
// have consumed, and no rule reaches the node through them except an
// interaction at its principal port, whose result would also go out through
// slot 1. So nothing can observe the node: it is removed without being reduced,
// and like the general commutation with an eraser, each of its other ports gets
// a copy of the eraser, which is pushed to `erasers_made`.
//
// A fan's slot 1 is an abstraction's body when the fan is entered by slot 0.
// An eraser comes to an abstraction's body only from inside a subnet that is
// already being erased, which holds the abstraction too, so the same rule
// applies to it.
fn void erase_unused_result(Net* net, uint eraser, uint node, List{uint}* erasers_made)
{
	uint arity = net.node(node).arity;
	for (uint slot = 0; slot <= arity; slot++)
	{
		if (slot != 1) erasers_made.push(copy_leaving(net, eraser, { node, slot }));
	}
	net.remove(eraser);
	net.remove(node);
}

// Reading each peer only when it is linked makes wires that run between
// two ports of the dying pair come out right without special cases.
fn void annihilate(Net* net, uint a, uint b)
{
	uint arity = net.node(a).arity;
	if (arity == 2)
	{
		net.link(net.peer({ a, 1 }), net.peer({ b, 1 }));
		net.link(net.peer({ a, 2 }), net.peer({ b, 2 }));
	}
	else
	{
		for (uint slot = 1; slot <= arity; slot++)
		{
			net.link(net.peer({ a, slot }), net.peer({ b, slot }));
		}
	}
	net.remove(a);
	net.remove(b);
}

// Each node is copied once per auxiliary port of the other. When
// `copies_of_a_made` is given, the copies of `a` are pushed to it.
fn void commute(Net* net, uint a, uint b, List{uint}* copies_of_a_made = null)
{
	uint a_arity = net.node(a).port_count();
	uint b_arity = net.node(b).port_count();
	@pool()
	{
		uint[] copies_of_a = mem::temp_array(uint, b_arity);
		uint[] copies_of_b = mem::temp_array(uint, a_arity);
		for (uint slot = 1; slot <= b_arity; slot++) copies_of_a[slot - 1] = copy_leaving(net, a, { b, slot });
		for (uint slot = 1; slot <= a_arity; slot++) copies_of_b[slot - 1] = copy_leaving(net, b, { a, slot });
		for (uint i = 1; i <= a_arity; i++)
		{
			for (uint j = 1; j <= b_arity; j++)
			{
				net.link({ copies_of_a[j - 1], i }, { copies_of_b[i - 1], j });
			}
		}
		if (copies_of_a_made) foreach (copy : copies_of_a) copies_of_a_made.push(copy);
	};
	net.remove(a);
	net.remove(b);
}

// A copy of `node` that has passed through another node and left by that node's port `exit`.
// Its principal port takes over the wire that was on `exit`.
fn uint copy_leaving(Net* net, uint node, Port exit) @private
{
	Node original = *net.node(node);
	Node passed = *net.node(exit.node);
	uint level = original.level;
	if (original.kind == REPLICATOR && passed.kind == REPLICATOR && passed.level < original.level)
	{
		long replica_level = (long)original.level + *net.delta(exit);
		assert(replica_level >= 0, "A replica's level went below zero");
		level = (uint)replica_level;
	}
	uint copy = net.add(original.kind, original.port_count(), level);
	// A replicator that has passed a fan, or a node that waits for values (an
	// operation, a match, a call, ...), may have a partner now: some of its
	// copies face the way values come from. One that has passed a constructor or
	// an array has not: its copies sit on the fields or elements and face them,
	// as the replicator faced the value, so it stays unpaired. Otherwise every
	// function that takes a list apart and recurses on the tail would leave one
	// more replicator on the tail per step, which can neither merge nor
	// annihilate, and copy every later element once per replicator.
	//
	// Passing an abstraction, the copy that goes into the body has as partner
	// the copy that goes to the variable. When the variable is unused, its port
	// ends in an eraser, which takes that copy at once: the copy in the body
	// stays unpaired (see `variable_is_erased`). Otherwise a loop that makes,
	// each turn, an abstraction whose body does not use its parameter and is
	// reduced before the abstraction is applied would leave one more
	// level-shifting replicator on its result per turn.
	bool value_passed = passed.kind == CONSTRUCTOR || passed.kind == ARRAY;
	bool partner_erased = passed.kind == FAN && exit.slot == 1 && variable_is_erased(net, net.peer({ exit.node, 2 }));
	net.node(copy).flags.unpaired = original.flags.unpaired
		&& (partner_erased || (passed.kind != FAN && (value_passed || !is_data(passed.kind))));
	if (original.kind == REPLICATOR)
	{
		for (uint slot = 1; slot <= original.arity; slot++)
		{
			*net.delta({ copy, slot }) = *net.delta({ node, slot });
		}
	}
	net.copy_held_values(node, copy);
	if (original.kind == CALL && passed.kind == REPLICATOR) move_call_past_replicator(net, copy, passed.level, *net.delta(exit));
	net.link({ copy, 0 }, net.peer(exit));
	return copy;
}

// Whether the variable port of an abstraction, wired to `variable`, ends in an
// eraser. An abstraction copied by a replicator has a copy of that replicator
// on its variable port, and the eraser of an unused variable takes that copy
// and leaves erasers on the copies' variable ports. On one thread that happens
// at once, before any other rule. With several agents the eraser may still wait
// at the replicator's principal port when another agent copies one of those
// copies again; the rule that asks holds the abstraction's neighbours locked,
// that replicator among them, so the eraser can only take it, and erase the
// variable, after the rule. Counted as erased, so that whether the copy in the
// body is unpaired does not depend on which agent got there first.
fn bool variable_is_erased(Net* net, Port variable) @private
{
	if (variable.slot == 0) return net.kind_of(variable.node) == ERASER;
	if (net.kind_of(variable.node) != REPLICATOR) return false;
	Port waiting = net.peer({ variable.node, 0 });
	return waiting.slot == 0 && net.kind_of(waiting.node) == ERASER;
}

// A copy of a call that a replicator of level `replicator_level` has passed,
// through an auxiliary port of delta `delta`. The call's method body is not in
// the net yet, but the copy must put it where that replicator would have moved
// it: every replicator of a stored body is deeper than the body's top, so all of
// them move by `delta` when the replicator is not deeper than the call. A
// replicator deeper than the call would move only some of them, and does not
// reach a call in nets built from terms.
fn void move_call_past_replicator(Net* net, uint call, uint replicator_level, int delta)
{
	CallState* state = net.call_state(call);
	assert(replicator_level <= state.level, "A replicator deeper than a call reached it");
	long level = (long)state.level + delta;
	assert(level >= 0, "A call's level went below zero");
	state.level = (uint)level;
}
