module mito;
import std::collections::list;

// The types and generic functions a net's calls select methods from. They are
// kept outside the net and, like the net, hold indexes and offsets only, never
// memory addresses, so that they can be written to a file and used again at
// another address.

alias TypeIndex = ushort;

// Every Definitions starts with these eight types, at these indexes. Number is
// abstract and the parent of I64 and F64; the others have Any as parent. A
// parent has a lower index than its children, which the walks up the table
// rely on to end, so I64 comes after Number.
const TypeIndex ANY_TYPE = 0;
const TypeIndex NUMBER_TYPE = 1;
const TypeIndex BOOL_TYPE = 2;
const TypeIndex FUNCTION_TYPE = 3;
const TypeIndex ARRAY_TYPE = 4;  // an array whose element type has no instance of Array, nor any of its ancestors
const TypeIndex F64_TYPE = 5;
const TypeIndex TEXT_TYPE = 6;
const TypeIndex I64_TYPE = 7;
const TypeIndex BUILT_IN_TYPE_COUNT = 8;

// The parent of a built-in type.
fn TypeIndex built_in_parent(TypeIndex type) @inline
{
	return type == I64_TYPE || type == F64_TYPE ? NUMBER_TYPE : ANY_TYPE;
}

// The tags of Bool's two constructors, neither of which has fields.
const ushort FALSE_TAG = 0;
const ushort TRUE_TAG = 1;

// A run of characters in Definitions.text.
struct TextSpan { uint start; uint length; }

// A type that takes parameters (`type Box of T`, `type Pair of (A, B)`, and
// Array) has instances `Box of X`, `Pair of (X, Y)`, one entry each, added for
// the arguments a program names. The parent of an instance is its type;
// whether an instance is a subtype of another instance of the same type is
// decided by comparing their arguments one by one (`Definitions.is_subtype`):
// values are immutable, so a `Box of I64` is a `Box of Number`, and a `Pair of
// (I64, Text)` is both a `Pair of (Number, Text)` and a `Pair of (I64, Any)`.
// An instance whose arguments are all Any is the type itself, and a value whose
// arguments are not known (`None`) has the type itself.
struct TypeDefinition
{
	TextSpan name;
	uint first_argument;       // an instance: its arguments are Definitions.type_arguments from here, one per
	                           // parameter of `generic`; any other type: 0
	TypeIndex parent;          // Any is its own parent; every other parent has a lower index and is abstract,
	                           // or, for an instance, the type it is an instance of
	ushort parameter_count;    // a type that has instances: the number of arguments they take; any other type,
	                           // an instance included: 0
	ushort constructor_count;  // tags 0 .. constructor_count - 1; an instance has its type's constructors
	TypeIndex generic;         // an instance `Box of X`: Box; any other type: itself
	TypeIndex array_type;      // the type of an array whose element type is this one: the most specific instance
	                           // `Array of X` with this type a subtype of X, else Array
	TypeIndex first_instance;  // a type that has instances: the instance added last; 0 (Any, never an instance) for none
	TypeIndex next_instance;   // an instance: the instance of the same type added before it; 0 for none
	bool is_abstract;          // an abstract type has subtypes and no constructors
}

struct GenericFunction
{
	TextSpan name;
	uint arity;
	uint last_method;              // the method added last, plus one; 0 for none
	ushort selecting_arguments;    // a call selects its method by the types of its first this many arguments and
	                               // passes the others to the body unreduced; every method has Any for those
	bool ends_the_run;             // a call of it that the walk from the root reaches with its selecting arguments
	                               // taken ends the reduction (see `normalize`); it has no methods
	bool has_instance_parameters;  // a method has an instance as a parameter type, so selecting its method
	                               // compares the arguments of instances; the others walk up parents only
	bool has_type_variables;       // a method has a type variable written more than once in its head, which
	                               // selecting its method checks (`Definitions.type_variables_hold`)
}

// A method's body is a closed term stored as a net: `body_cell_count` cells
// from `first_body_cell` in Definitions.body_cells, encoded at level 0. Ports
// name nodes by their offset from the first of those cells. Offset 0 is a root
// node whose port is wired to the body's top. A STORED_ARRAY or TEXT node of a
// body refers to Definitions.arrays; each one put into a net gets its own copy there.
struct Method
{
	uint function;
	uint first_parameter_type;  // index into Definitions.parameter_types; one type per argument
	uint first_body_cell;
	uint body_cell_count;
	uint previous_method;       // the function's method added before this one, plus one; 0 for none
	uint first_variable_word;   // its type variables written more than once, in Definitions.variable_words
	uint variable_word_count;   // from first_variable_word; 0 for a method without
}

// The type variables written more than once in a method's head, as words of
// Definitions.variable_words, one group per variable: the number of places it
// is written, then each place: the argument, the number of steps, and the
// steps. A place without steps is an argument's whole type (`key of K`); each
// step is a position among the arguments of an instance (`m of Map of (K,
// V)` writes K at the argument m, one step, position 0). See
// `Definitions.type_variables_hold` for what selection checks.

struct Definitions
{
	List{char} text;  // the names of types and functions, one after another
	List{TypeDefinition} types;
	List{GenericFunction} functions;
	List{Method} methods;
	List{TypeIndex} parameter_types;
	List{TypeIndex} type_arguments;  // the arguments of instances, from each one's first_argument
	List{ushort} variable_words;     // the type variables of methods, from each one's first_variable_word
	List{Cell} body_cells;
	ArrayStore arrays;  // the arrays method bodies refer to; each holds one reference per body node
	Net* scratch;       // reused small net for encoding method bodies; never serialized
}

fn void Definitions.init(&self)
{
	*self = {};
	self.text.init(mem);
	self.types.init(mem);
	self.functions.init(mem);
	self.methods.init(mem);
	self.parameter_types.init(mem);
	self.type_arguments.init(mem);
	self.variable_words.init(mem);
	self.body_cells.init(mem);
	self.arrays.init();
	self.add_type_definition("Any", ANY_TYPE, true, 0);
	self.add_type_definition("Number", ANY_TYPE, true, 0);
	self.add_type_definition("Bool", ANY_TYPE, false, 2);
	self.add_type_definition("Function", ANY_TYPE, false, 0);
	self.add_type_definition("Array", ANY_TYPE, false, 0, 1);
	self.add_type_definition("F64", NUMBER_TYPE, false, 0);
	self.add_type_definition("Text", ANY_TYPE, false, 0);
	self.add_type_definition("I64", NUMBER_TYPE, false, 0);
}

fn void Definitions.free(&self)
{
	self.text.free();
	self.types.free();
	self.functions.free();
	self.methods.free();
	self.parameter_types.free();
	self.type_arguments.free();
	self.variable_words.free();
	self.body_cells.free();
	self.arrays.free();
	if (self.scratch)
	{
		self.scratch.free();
		mem::free(self.scratch);
	}
	*self = {};
}

fn TextSpan Definitions.add_text(&self, String text)
{
	TextSpan span = { (uint)self.text.len(), (uint)text.len };
	foreach (c : text) self.text.push(c);
	return span;
}

fn String Definitions.text_of(&self, TextSpan span) => (String)self.text.array_view()[span.start:span.length];

fn TypeIndex Definitions.add_type_definition(&self, String name, TypeIndex parent, bool is_abstract, ushort constructor_count,
	ushort parameter_count = 0)
{
	assert(self.types.len() <= ushort::max, "There are at most 65536 types");
	TypeIndex index = (TypeIndex)self.types.len();
	assert(index == ANY_TYPE || (parent < index && self.types[parent].is_abstract), "A parent is an abstract type defined earlier");
	// The instances of Array above a type that is not an instance are those above its parent.
	TypeIndex array_type = index == ANY_TYPE ? ARRAY_TYPE : self.types[parent].array_type;
	self.types.push({ .name = self.add_text(name), .parent = parent, .parameter_count = parameter_count,
		.constructor_count = constructor_count, .generic = index, .array_type = array_type, .is_abstract = is_abstract });
	return index;
}

fn TypeIndex Definitions.add_abstract_type(&self, String name, TypeIndex parent = ANY_TYPE)
{
	return self.add_type_definition(name, parent, true, 0);
}

// A type whose values are made by `constructor_count` constructors, tags 0 and
// up, and that has instances of `parameter_count` arguments when that is above 0.
fn TypeIndex Definitions.add_type(&self, String name, ushort constructor_count, TypeIndex parent = ANY_TYPE,
	ushort parameter_count = 0)
{
	return self.add_type_definition(name, parent, false, constructor_count, parameter_count);
}

fn bool Definitions.is_instance(&self, TypeIndex type) @inline => self.types[type].generic != type;

// The arguments of an instance, one per parameter of its type; none for any other type.
fn TypeIndex[] Definitions.arguments_of(&self, TypeIndex type)
{
	TypeDefinition* each = &self.types[type];
	if (each.generic == type) return {};
	return self.type_arguments.array_view()[each.first_argument:self.types[each.generic].parameter_count];
}

// The instance `generic of arguments`, when the table has it; the type itself
// when every argument is Any. The search walks the instances of `generic`.
fn bool Definitions.find_instance(&self, TypeIndex generic, TypeIndex[] arguments, TypeIndex* instance)
{
	bool all_any = true;
	foreach (argument : arguments) all_any = all_any && argument == ANY_TYPE;
	if (all_any)
	{
		*instance = generic;
		return true;
	}
	for (TypeIndex each = self.types[generic].first_instance; each != 0; each = self.types[each].next_instance)
	{
		TypeIndex[] others = self.arguments_of(each);
		bool same = true;
		foreach (index, argument : arguments) same = same && others[index] == argument;
		if (!same) continue;
		*instance = each;
		return true;
	}
	return false;
}

// Whether every type of `types` is a subtype of the one at the same place of `ancestors`.
fn bool Definitions.are_subtypes(&self, TypeIndex[] types, TypeIndex[] ancestors)
{
	foreach (index, type : types)
	{
		if (!self.is_subtype(type, ancestors[index])) return false;
	}
	return true;
}

// The type of a value of `generic` whose arguments are of the types
// `arguments`: the most specific instance of `generic` whose arguments are
// supertypes of those, or `generic` itself when no instance is. The instances
// a program names are closed under meets (`add_meets_of_instances`), so of
// the instances that take `arguments` one is a subtype of every other, and the
// walk ends at it.
fn TypeIndex Definitions.nearest_instance(&self, TypeIndex generic, TypeIndex[] arguments)
{
	TypeIndex found = generic;
	for (TypeIndex each = self.types[generic].first_instance; each != 0; each = self.types[each].next_instance)
	{
		if (!self.are_subtypes(arguments, self.arguments_of(each))) continue;
		if (found == generic || self.is_subtype(each, found)) found = each;
	}
	return found;
}

// The most specific instance of the type `a` is an instance of that both `a`
// and `b` are subtypes of, or that type itself when no instance is; as
// `nearest_instance`, without making the list of the arguments' common types.
fn TypeIndex Definitions.nearest_common_instance(&self, TypeIndex a, TypeIndex b)
{
	TypeIndex generic = self.types[a].generic;
	TypeIndex found = generic;
	for (TypeIndex each = self.types[generic].first_instance; each != 0; each = self.types[each].next_instance)
	{
		if (!self.is_subtype(a, each) || !self.is_subtype(b, each)) continue;
		if (found == generic || self.is_subtype(each, found)) found = each;
	}
	return found;
}

// Adds the instance `generic of arguments`, or gives the one the table has;
// with every argument Any, that is `generic` itself. Adding `Array of X`
// changes what arrays of X and of its subtypes are for dispatch.
fn TypeIndex Definitions.add_instance(&self, TypeIndex generic, TypeIndex[] arguments, bool update_arrays = true)
{
	assert(self.types[generic].parameter_count == arguments.len, "An instance has one argument per parameter of its type");
	foreach (argument : arguments) assert(argument < self.types.len(), "An instance's arguments are in the table");
	TypeIndex instance;
	if (self.find_instance(generic, arguments, &instance)) return instance;
	assert(self.types.len() <= ushort::max, "There are at most 65536 types");
	instance = (TypeIndex)self.types.len();
	TypeDefinition of_generic = self.types[generic];
	TextSpan name;
	@pool()
	{
		DString written;
		written.init(tmem);
		written.appendf("%s of ", self.text_of(of_generic.name));
		if (arguments.len > 1) written.append("(");
		foreach (index, argument : arguments)
		{
			if (index > 0) written.append(", ");
			written.append(self.text_of(self.types[argument].name));
		}
		if (arguments.len > 1) written.append(")");
		name = self.add_text(written.str_view());
	};
	uint first_argument = (uint)self.type_arguments.len();
	foreach (argument : arguments) self.type_arguments.push(argument);
	self.types.push({ .name = name, .first_argument = first_argument, .parent = generic,
		.constructor_count = of_generic.constructor_count, .generic = generic, .array_type = ARRAY_TYPE,
		.next_instance = of_generic.first_instance, .is_abstract = of_generic.is_abstract });
	self.types[generic].first_instance = instance;
	if (update_arrays)
	{
		if (generic == ARRAY_TYPE)
		{
			self.recompute_array_types();
		}
		else
		{
			self.types[instance].array_type = self.nearest_instance(ARRAY_TYPE, { instance });
		}
	}
	return instance;
}

fn void Definitions.recompute_array_types(&self)
{
	for (sz type = 0; type < self.types.len(); type++)
	{
		self.types[type].array_type = self.nearest_instance(ARRAY_TYPE, { (TypeIndex)type });
	}
}

// The most specific type that both `a` and `b` are subtypes of, when one is:
// the one that is a subtype of the other, or, for two instances of one type,
// the instance of the meets of their arguments when the table has it.
fn bool Definitions.meet(&self, TypeIndex a, TypeIndex b, TypeIndex* meet)
{
	if (self.is_subtype(a, b))
	{
		*meet = a;
		return true;
	}
	if (self.is_subtype(b, a))
	{
		*meet = b;
		return true;
	}
	if (!self.is_instance(a) || !self.is_instance(b) || self.types[a].generic != self.types[b].generic) return false;
	@pool()
	{
		TypeIndex[] arguments = mem::temp_array(TypeIndex, self.types[self.types[a].generic].parameter_count);
		if (!self.meet_arguments(a, b, arguments)) return false;
		return self.find_instance(self.types[a].generic, arguments, meet);
	};
}

// The meets of the arguments of the instances `a` and `b` of one type, place by place, when each has one.
fn bool Definitions.meet_arguments(&self, TypeIndex a, TypeIndex b, TypeIndex[] meets)
{
	TypeIndex[] others = self.arguments_of(b);
	foreach (index, argument : self.arguments_of(a))
	{
		if (!self.meet(argument, others[index], &meets[index])) return false;
	}
	return true;
}

// Adds, for every two instances of one type of which neither is a subtype of
// the other, the instance of the meets of their arguments when each pair of
// arguments has a meet: `Pair of (I64, Text)` for `Pair of (Number, Text)`
// and `Pair of (I64, Any)`. Then of the instances a value or an instance is a
// subtype of, one is a subtype of every other, and the type a value's fields
// give, a method's selection and an array's type are each one type. Returns
// false when the table is full before every meet is in it.
fn bool Definitions.add_meets_of_instances(&self)
{
	bool added_any = true;
	bool array_added = false;
	for (uint round = 0; round < ushort::max && added_any; round++)
	{
		added_any = false;
		for (sz type = 0; type < self.types.len(); type++)
		{
			ushort parameter_count = self.types[type].parameter_count;
			if (parameter_count == 0) continue;
			@pool()
			{
				TypeIndex[] meets = mem::temp_array(TypeIndex, parameter_count);
				bool added_for_type = true;
				for (uint iter = 0; iter < ushort::max && added_for_type; iter++)
				{
					added_for_type = false;
					for (TypeIndex a = self.types[type].first_instance; a != 0; a = self.types[a].next_instance)
					{
						for (TypeIndex b = self.types[a].next_instance; b != 0; b = self.types[b].next_instance)
						{
							if (self.is_subtype(a, b) || self.is_subtype(b, a) || !self.meet_arguments(a, b, meets)) continue;
							TypeIndex found;
							if (self.find_instance((TypeIndex)type, meets, &found)) continue;
							if (self.types.len() > ushort::max)
							{
								if (array_added) self.recompute_array_types();
								return false;
							}
							self.add_instance((TypeIndex)type, meets, false);
							if (type == ARRAY_TYPE) array_added = true;
							added_for_type = true;
							added_any = true;
							break;
						}
						if (added_for_type) break;
					}
				}
			};
		}
	}
	if (array_added)
	{
		self.recompute_array_types();
	}
	else
	{
		for (sz type = 0; type < self.types.len(); type++)
		{
			if (self.types[type].array_type == ARRAY_TYPE && self.is_instance((TypeIndex)type))
			{
				self.types[type].array_type = self.nearest_instance(ARRAY_TYPE, { (TypeIndex)type });
			}
		}
	}
	return true;
}

// The type of an array whose element type is `element_type`, as dispatch sees
// it: `Definitions.array_type`, and Array without Definitions or for a type
// the table does not have.
fn TypeIndex array_type_of(Definitions* definitions, TypeIndex element_type) @inline
{
	if (!definitions || element_type >= definitions.types.len()) return ARRAY_TYPE;
	return definitions.types[element_type].array_type;
}

// Whether `type` is `ancestor` or one of its descendants. A type the table does
// not have is a subtype of nothing. An instance is a subtype of another
// instance of its type when each of its arguments is a subtype of the other's
// at the same place; the walk up from an instance meets its type and that
// type's ancestors only, so the arguments are compared only after the walk up
// missed `ancestor`.
fn bool Definitions.is_subtype(&self, TypeIndex type, TypeIndex ancestor)
{
	return self.is_below_by_parents(type, ancestor) || self.is_instance_under(type, ancestor);
}

// Whether `ancestor` is `type` or one of the parents above it. Parents have
// lower indexes than their children, so the walk up ends.
fn bool Definitions.is_below_by_parents(&self, TypeIndex type, TypeIndex ancestor)
{
	if (type >= self.types.len()) return false;
	while (type != ancestor)
	{
		if (type == ANY_TYPE) return false;
		type = self.types[type].parent;
	}
	return true;
}

// Whether `type` and `ancestor` are instances of one type and each argument of
// `type` is a subtype of the argument of `ancestor` at the same place.
// Arguments have lower indexes than their instance, so the comparison ends.
fn bool Definitions.is_instance_under(&self, TypeIndex type, TypeIndex ancestor) @noinline
{
	if (type >= self.types.len() || ancestor >= self.types.len() || !self.is_instance(ancestor) || !self.is_instance(type)
		|| self.types[type].generic != self.types[ancestor].generic) return false;
	return self.are_subtypes(self.arguments_of(type), self.arguments_of(ancestor));
}

// `Definitions.is_subtype`, where no Definitions means the built-in types only.
fn bool type_is_subtype(Definitions* definitions, TypeIndex type, TypeIndex ancestor)
{
	if (definitions) return definitions.is_subtype(type, ancestor);
	if (type >= BUILT_IN_TYPE_COUNT) return false;
	return type == ancestor || ancestor == ANY_TYPE || built_in_parent(type) == ancestor;
}

// The most specific type that both `a` and `b` are subtypes of: `a` itself when
// they are equal; for two instances of one type, the nearest common instance;
// otherwise the first of `a` (or the type `a` is an instance of) and its
// ancestors that `b` is a subtype of, and Any when `a` is not in the table.
// Parents have lower indexes than their children, so the walk up ends.
fn TypeIndex common_type(Definitions* definitions, TypeIndex a, TypeIndex b)
{
	if (a == b) return a;
	uint type_count = definitions ? (uint)definitions.types.len() : BUILT_IN_TYPE_COUNT;
	if (a >= type_count) return ANY_TYPE;
	if (definitions && definitions.is_instance(a))
	{
		if (b < type_count && definitions.types[b].generic == definitions.types[a].generic) return definitions.nearest_common_instance(a, b);
		a = definitions.types[a].generic;
	}
	TypeIndex candidate = a;
	while (candidate != ANY_TYPE && !type_is_subtype(definitions, b, candidate))
	{
		candidate = definitions ? definitions.types[candidate].parent : built_in_parent(candidate);
	}
	return candidate;
}

// The dispatch prefix is part of the function's calling convention, not a
// property inferred from its current methods. Zero (the default) selects on
// all arguments; a shorter prefix passes the remaining arguments on unreduced.
// A function that `ends_the_run` has no methods: the walk from the root that
// reaches a call of it with its selecting arguments taken ends the reduction
// there, and a task that reaches one leaves it as it is.
fn uint Definitions.add_function(&self, String name, uint arity, uint selecting_arguments = 0, bool ends_the_run = false)
{
	assert(arity > 0 && arity <= ushort::max, "A generic function takes 1 to 65535 arguments");
	if (selecting_arguments == 0) selecting_arguments = arity;
	assert(selecting_arguments <= arity, "A call selects its method by at most all its arguments");
	self.functions.push({ self.add_text(name), arity, 0, (ushort)selecting_arguments, ends_the_run, false, false });
	return (uint)self.functions.len() - 1;
}

fn bool Definitions.has_a_function_that_ends_the_run(&self)
{
	foreach (function : self.functions)
	{
		if (function.ends_the_run) return true;
	}
	return false;
}

fn TypeIndex[] Definitions.parameters_of(&self, uint method)
{
	Method stored = self.methods[method];
	return self.parameter_types.array_view()[stored.first_parameter_type:self.functions[stored.function].arity];
}

fn ushort[] Definitions.variables_of(&self, uint method)
{
	Method stored = self.methods[method];
	return self.variable_words.array_view()[stored.first_variable_word:stored.variable_word_count];
}

// Adds a method of `function` for arguments of `parameter_types` and with the
// type variables `variables` (words as in Definitions.variable_words), or gives
// a new body to the method that already has exactly those.
// `body` must be closed; it is applied to the arguments, one application each.
fn uint Definitions.add_method(&self, uint function, TypeIndex[] parameter_types, Term* body, ushort[] variables = {})
{
	assert(parameter_types.len == self.functions[function].arity, "A method has one parameter type per argument");
	always_assert(!self.functions[function].ends_the_run, "A function that ends the run has no methods");
	foreach (parameter : parameter_types[self.functions[function].selecting_arguments..])
	{
		always_assert(parameter == ANY_TYPE, "Arguments that do not select the method have Any as parameter type");
	}
	@pool()
	{
		List{String} free_names;
		free_names.init(tmem);
		body.collect_free_names(&free_names);
		assert(free_names.len() == 0, "A method's body must be closed");
	};

	if (!self.scratch)
	{
		self.scratch = mem::new(Net);
		self.scratch.init(1 << 22);
	}
	else
	{
		self.scratch.reset();
	}
	Net* scratch = self.scratch;
	encode(scratch, body);
	uint first_body_cell = (uint)self.body_cells.len();
	for (uint cell = 0; cell < scratch.used; cell++) self.body_cells.push(scratch.cells[cell]);
	uint body_cell_count = scratch.used;
	// Stored arrays and texts move from the scratch net's store to this one; the
	// body holds the one reference to each. A replaced body's entries stay here unused.
	for (uint node = 0; node < scratch.used; node = scratch.node_after(node))
	{
		Node header = *scratch.node(node);
		if (!refers_to_store(header.kind)) continue;
		uint array = self.arrays.copy_from(&scratch.arrays, header.stored_array);
		self.arrays.change_references(array, 1);
		self.body_cells[(sz)first_body_cell + node].node.stored_array = array;
	}

	// A replaced body's cells stay in body_cells unused.
	for (uint at = self.functions[function].last_method; at != 0; at = self.earlier_method(at))
	{
		if (!self.has_parameters(at - 1, parameter_types) || !same_words(self.variables_of(at - 1), variables)) continue;
		Method* replaced = &self.methods[(sz)at - 1];
		replaced.first_body_cell = first_body_cell;
		replaced.body_cell_count = body_cell_count;
		return at - 1;
	}
	uint first_parameter_type = (uint)self.parameter_types.len();
	foreach (type : parameter_types)
	{
		self.parameter_types.push(type);
		if (self.is_instance(type)) self.functions[function].has_instance_parameters = true;
	}
	uint first_variable_word = (uint)self.variable_words.len();
	foreach (word : variables) self.variable_words.push(word);
	if (variables.len > 0) self.functions[function].has_type_variables = true;
	self.methods.push({ function, first_parameter_type, first_body_cell, body_cell_count, self.functions[function].last_method,
		first_variable_word, (uint)variables.len });
	self.functions[function].last_method = (uint)self.methods.len();
	return (uint)self.methods.len() - 1;
}

fn bool same_words(ushort[] these, ushort[] those)
{
	if (these.len != those.len) return false;
	foreach (index, word : these)
	{
		if (word != those[index]) return false;
	}
	return true;
}

// The length in words of the place `words` starts with: the argument, the number of steps, the steps.
fn usz place_length(ushort[] words) @inline => 2 + (usz)words[1];

// The type at `place` of `types`: the type at the place's argument, then, step
// by step, the argument of its instance at the step's position; Any once a
// type on the way is not an instance (the type itself has Any for every argument).
fn TypeIndex Definitions.type_at(&self, TypeIndex[] types, ushort[] place)
{
	TypeIndex type = types[place[0]];
	foreach (step : place[2:place[1]])
	{
		TypeIndex[] arguments = self.arguments_of(type);
		if (arguments.len <= step) return ANY_TYPE;
		type = arguments[step];
	}
	return type;
}

// Whether arguments of `types` meet the type variables `variables`. A
// variable written as an argument of an instance (`m of Map of (K, V)`)
// stands for the first such argument of the arguments' instances that is not
// Any, and every other one written so must be the same or Any: a value of the
// type itself, whose instance is not known, leaves the variable open; an
// argument where it is written as the whole type (`key of K`) must be of that
// type. A variable written as whole types only (`same(a of T, b of T)`) stands
// for the first argument's type, and every other argument must be of that type
// exactly. Each turn of the loops takes words, so they end.
fn bool Definitions.type_variables_hold(&self, TypeIndex[] types, ushort[] variables)
{
	usz at = 0;
	while (at < variables.len)
	{
		usz count = variables[at++];
		usz first = at;
		TypeIndex bound = ANY_TYPE;
		bool known = false;
		bool in_an_instance = false;
		for (usz place = 0; place < count; place++)
		{
			ushort[] words = variables[at..];
			at += place_length(words);
			if (words[1] == 0) continue;
			in_an_instance = true;
			TypeIndex type = self.type_at(types, words);
			if (type == ANY_TYPE) continue;
			if (known && type != bound) return false;
			bound = type;
			known = true;
		}
		at = first;
		for (usz place = 0; place < count; place++)
		{
			ushort[] words = variables[at..];
			at += place_length(words);
			if (words[1] > 0) continue;
			TypeIndex type = self.type_at(types, words);
			if (in_an_instance)
			{
				if (!self.is_subtype(type, bound)) return false;
				continue;
			}
			if (known && type != bound) return false;
			bound = type;
			known = true;
		}
	}
	return true;
}

// Whether every argument a method of the parameter types `types` and the
// type variables `variables` accepts meets the type variables `others`: each
// variable of `others` has its places among those of one variable of
// `variables`, or the same type at all of them in `types` that has no
// subtype, so that an accepted argument there is of that type.
fn bool Definitions.type_variables_implied(&self, TypeIndex[] types, ushort[] variables, ushort[] others)
{
	usz at = 0;
	while (at < others.len)
	{
		usz count = others[at++];
		usz first = at;
		for (usz place = 0; place < count; place++) at += place_length(others[at..]);
		ushort[] group = others[first:at - first];
		if (!self.places_written_by_one_variable(group, count, variables) && !self.places_of_one_type_without_subtypes(types, group, count))
		{
			return false;
		}
	}
	return true;
}

// Whether one variable of `variables` is written at each of the `count` places of `group`.
// When `group` has no place inside an instance, it enforces exact type equality, so a
// matching variable in `variables` must also have no place inside an instance (which only
// enforces subtyping against the instance argument).
fn bool Definitions.places_written_by_one_variable(&self, ushort[] group, usz count, ushort[] variables)
{
	bool group_in_an_instance = false;
	usz check_group = 0;
	for (usz place = 0; place < count; place++)
	{
		if (group[check_group + 1] > 0) group_in_an_instance = true;
		check_group += place_length(group[check_group..]);
	}
	usz at = 0;
	while (at < variables.len)
	{
		usz places = variables[at++];
		usz first = at;
		bool candidate_in_an_instance = false;
		for (usz place = 0; place < places; place++)
		{
			if (variables[at + 1] > 0) candidate_in_an_instance = true;
			at += place_length(variables[at..]);
		}
		if (!group_in_an_instance && candidate_in_an_instance) continue;
		ushort[] candidate = variables[first:at - first];
		bool all_found = true;
		usz in_group = 0;
		for (usz place = 0; place < count; place++)
		{
			ushort[] wanted = group[in_group:place_length(group[in_group..])];
			in_group += wanted.len;
			bool found = false;
			usz in_candidate = 0;
			for (usz other = 0; other < places; other++)
			{
				usz length = place_length(candidate[in_candidate..]);
				found = found || same_words(candidate[in_candidate:length], wanted);
				in_candidate += length;
			}
			all_found = all_found && found;
		}
		if (all_found) return true;
	}
	return false;
}

// Whether the `count` places of `group` all have one type in `types` that has no subtype.
fn bool Definitions.places_of_one_type_without_subtypes(&self, TypeIndex[] types, ushort[] group, usz count)
{
	TypeIndex first = self.type_at(types, group);
	if (!self.has_no_subtype(first)) return false;
	usz at = 0;
	for (usz place = 0; place < count; place++)
	{
		ushort[] words = group[at..];
		at += place_length(words);
		if (self.type_at(types, words) != first) return false;
	}
	return true;
}

// A type that is not abstract, has no instances and, if it is an instance,
// whose arguments have no subtype either, has no subtype: only abstract types
// are parents.
fn bool Definitions.has_no_subtype(&self, TypeIndex type)
{
	TypeDefinition* each = &self.types[type];
	if (each.is_abstract || each.parameter_count > 0) return false;
	foreach (argument : self.arguments_of(type))
	{
		if (!self.has_no_subtype(argument)) return false;
	}
	return true;
}

// The method before the one at `at` in the chain of one function's methods; both are indexes plus one.
fn uint Definitions.earlier_method(&self, uint at) @inline => self.methods[(sz)at - 1].previous_method;

fn bool Definitions.has_parameters(&self, uint method, TypeIndex[] parameter_types)
{
	foreach (index, parameter : self.parameters_of(method))
	{
		if (parameter != parameter_types[index]) return false;
	}
	return true;
}

// A parameter type of a method takes an argument type. Only an instance is a
// subtype of an instance, so for a function without a method for an instance
// the walk up parents decides, and selection there never compares instance
// arguments; nor does it look at type variables when no method has them.
macro bool Definitions.@takes(&self, TypeIndex parameter, TypeIndex argument, bool $full)
{
	$if $full:
		return self.is_subtype(argument, parameter);
	$else
		return self.is_below_by_parents(argument, parameter);
	$endif
}

macro bool Definitions.@accepts(&self, uint method, TypeIndex[] argument_types, bool $full)
{
	foreach (index, parameter : self.parameters_of(method))
	{
		if (!self.@takes(parameter, argument_types[index], $full)) return false;
	}
	$if $full:
		if (self.methods[method].variable_word_count > 0 && !self.type_variables_hold(argument_types, self.variables_of(method))) return false;
	$endif
	return true;
}

// Whether every parameter type of `method` is a subtype of the same parameter
// of `other`, and every argument `method` accepts meets the type variables of `other`.
macro bool Definitions.@is_as_specific(&self, uint method, uint other, bool $full)
{
	TypeIndex[] others = self.parameters_of(other);
	foreach (index, parameter : self.parameters_of(method))
	{
		if (!self.@takes(others[index], parameter, $full)) return false;
	}
	$if $full:
		if (self.methods[other].variable_word_count > 0
			&& !self.type_variables_implied(self.parameters_of(method), self.variables_of(method), self.variables_of(other))) return false;
	$endif
	return true;
}

fn bool Definitions.accepts(&self, uint method, TypeIndex[] argument_types) => self.@accepts(method, argument_types, true);

fn bool Definitions.is_as_specific(&self, uint method, uint other) => self.@is_as_specific(method, other, true);

// The method of `function` that runs for arguments of `argument_types`: of the
// methods that accept them, the one that is as specific as every other, as in
// Julia. Returns false when no method accepts them, and when no accepting method
// is as specific as all the others. Only a function with a method for an
// instance or with type variables pays for comparing instance arguments and
// checking variables.
fn bool Definitions.select_method(&self, uint function, TypeIndex[] argument_types, uint* selected)
{
	if (function >= self.functions.len() || argument_types.len != self.functions[function].arity) return false;
	GenericFunction* generic = &self.functions[function];
	if (generic.has_instance_parameters || generic.has_type_variables) return self.@select_method(function, argument_types, selected, true);
	return self.@select_method(function, argument_types, selected, false);
}

macro bool Definitions.@select_method(&self, uint function, TypeIndex[] argument_types, uint* selected, bool $full)
{
	uint first_method = self.functions[function].last_method;
	// Two methods never have the same parameter types and type variables, so
	// the most specific method, when there is one, becomes the best when it is
	// reached and no later method replaces it.
	uint[32] accepted;
	uint accepted_count = 0;
	uint best = 0;  // plus one
	for (uint at = first_method; at != 0; at = self.earlier_method(at))
	{
		if (!self.@accepts(at - 1, argument_types, $full)) continue;
		if (accepted_count < accepted.len) accepted[accepted_count] = at;
		accepted_count++;
		if (best == 0 || self.@is_as_specific(at - 1, best - 1, $full)) best = at;
	}
	if (best == 0) return false;
	if (accepted_count == 1)
	{
		*selected = best - 1;
		return true;
	}
	if (accepted_count <= accepted.len)
	{
		for (uint i = 0; i < accepted_count; i++)
		{
			uint at = accepted[i];
			if (at == best) continue;
			if (!self.@is_as_specific(best - 1, at - 1, $full)) return false;
		}
	}
	else
	{
		for (uint at = first_method; at != 0; at = self.earlier_method(at))
		{
			if (at == best || !self.@accepts(at - 1, argument_types, $full)) continue;
			if (!self.@is_as_specific(best - 1, at - 1, $full)) return false;
		}
	}
	*selected = best - 1;
	return true;
}
