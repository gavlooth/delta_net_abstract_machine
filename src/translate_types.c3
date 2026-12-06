module mito;
import std::collections::list;

// ---- Types

const String[*] BUILT_IN_NAMES = { "length", "at", "with", "text" };

fn void? Translator.check_new_type_name(&self, uint node, uint this_module)
{
	String name = self.name(node);
	foreach (index, owner : self.program.type_owners)
	{
		if (self.program.type_name((TypeIndex)index) != name) continue;
		if (owner.declared_in == this_module || owner.declared_in == EVERY_MODULE)
		{
			self.fail(node, string::tformat("the type `%s` is already defined", name))!;
		}
	}
	foreach (constructor : self.program.constructors)
	{
		if (constructor.name != name || (constructor.declared_in != this_module && constructor.declared_in != EVERY_MODULE)) continue;
		self.fail(node, string::tformat("`%s` is already the name of a constructor", name))!;
	}
	foreach (effect : self.program.effects)
	{
		if (effect.name != name || effect.declared_in != this_module) continue;
		self.fail(node, string::tformat("the effect `%s` is already defined", name))!;
	}
}

// The parent named by a PARENT child of `node`, or Any.
fn TypeIndex? Translator.parent_of(&self, uint node)
{
	foreach (child : self.tree.children_of(node))
	{
		if (self.kind(child) != PARENT) continue;
		TypeIndex parent;
		if (!self.find_type(child, &parent)!)
		{
			self.fail(child, string::tformat("the parent `%s` must be defined above this type", self.name(child)))!;
		}
		if (!self.program.definitions.types[parent].is_abstract)
		{
			self.fail(child, string::tformat("`%s` is not abstract, and only an abstract type can be a parent", self.name(child)))!;
		}
		return parent;
	}
	return ANY_TYPE;
}

// `parameters` are the parameters of the constructor's type, `T` of `enum
// Option of T`, `A` and `B` of `type Pair of (A, B)`; none for most types.
fn void? Translator.add_constructor(&self, uint node, TypeIndex type, ushort tag, uint this_module, bool exported,
	String[] parameters)
{
	String name = self.name(node);
	foreach (constructor : self.program.constructors)
	{
		if (constructor.name != name || (constructor.declared_in != this_module && constructor.declared_in != EVERY_MODULE)) continue;
		self.fail(node, string::tformat("the constructor `%s` is already defined", name))!;
	}
	foreach (index, owner : self.program.type_owners)
	{
		if (index == type || owner.declared_in != this_module || self.program.type_name((TypeIndex)index) != name)
		{
			continue;
		}
		self.fail(node, string::tformat("`%s` is already the name of a type", name))!;
	}
	foreach (effect : self.program.effects)
	{
		if (effect.name != name || effect.declared_in != this_module) continue;
		self.fail(node, string::tformat("`%s` is already the name of an effect", name))!;
	}
	List{String} fields;
	fields.init(self.allocator);
	List{uint} field_types;
	field_types.init(self.allocator);
	List{uint} parameter_fields;
	parameter_fields.init(self.allocator);
	List{uint} parameter_positions;
	parameter_positions.init(self.allocator);
	bool typed = false;
	foreach (child : self.tree.children_of(node))
	{
		if (self.kind(child) != FIELD) continue;
		foreach (earlier : fields)
		{
			if (earlier == self.name(child)) self.fail(child, string::tformat("the field `%s` is named twice", earlier))!;
		}
		bool has_type = self.tree.node(child).child_count > 0;
		uint field_type = has_type ? self.tree.child(child, 0) : 0;
		if (has_type && !self.is_qualified(field_type) && self.type_arguments_of(field_type).len == 0)
		{
			foreach (position, parameter : parameters)
			{
				if (self.name(field_type) != parameter) continue;
				parameter_fields.push((uint)fields.len());
				parameter_positions.push((uint)position);
				has_type = false;
			}
		}
		fields.push(self.name(child).copy(self.allocator));
		field_types.push(has_type ? field_type + 1 : 0);
		typed = typed || has_type;
	}
	if (fields.len() > ushort::max) self.fail(node, "a constructor has at most 65535 fields")!;
	self.program.constructors.push({ name.copy(self.allocator), type, tag, (uint)fields.len(), this_module, exported,
		fields.array_view(), typed ? field_types.array_view() : (uint[]){}, parameter_fields.array_view(),
		parameter_positions.array_view() });
}

fn void? Translator.declare_types(&self)
{
	Definitions* definitions = &self.program.definitions;
	List{uint} declarations;
	declarations.init(self.allocator);
	defer declarations.free();
	foreach (this_module : self.module_order)
	{
		declarations.clear();
		self.collect_declarations(this_module, &declarations);
		foreach (declaration : declarations)
		{
			SyntaxKind kind = self.kind(declaration);
			// The prelude's effects come last, so that the program's operations
			// have the lowest indexes, which handlers' matches go up to.
			bool prelude = self.has_prelude && this_module == self.prelude_module;
			if (kind == EFFECT_DECLARATION && !prelude) self.declare_effect(declaration, this_module)!;
			if (kind == FOREIGN_DECLARATION && !prelude) self.declare_foreign(declaration, this_module)!;
			if (kind != ABSTRACT_TYPE && kind != CONCRETE_TYPE && kind != ENUM_TYPE) continue;
			self.check_new_type_name(declaration, this_module)!;
			TypeIndex parent = self.parent_of(declaration)!;
			if (definitions.types.len() > ushort::max) self.fail(declaration, "a program has at most 65536 types")!;
			String name = self.name(declaration);
			bool exported = self.tree.node(declaration).exported;
			String[] parameters = self.type_parameters_of(declaration)!;
			switch (kind)
			{
				case ABSTRACT_TYPE:
					definitions.add_abstract_type(name, parent);
					self.program.type_owners.push({ this_module, exported });
				case CONCRETE_TYPE:
					TypeIndex type = definitions.add_type(name, 1, parent, (ushort)parameters.len);
					self.program.type_owners.push({ this_module, exported });
					self.add_constructor(declaration, type, 0, this_module, exported, parameters)!;
				case ENUM_TYPE:
					uint count = 0;
					foreach (child : self.tree.children_of(declaration))
					{
						if (self.kind(child) == CONSTRUCTOR_DECLARATION) count++;
					}
					if (count > ushort::max) self.fail(declaration, "an enum has at most 65535 constructors")!;
					TypeIndex type = definitions.add_type(name, (ushort)count, parent, (ushort)parameters.len);
					self.program.type_owners.push({ this_module, exported });
					ushort tag = 0;
					foreach (child : self.tree.children_of(declaration))
					{
						if (self.kind(child) != CONSTRUCTOR_DECLARATION) continue;
						self.add_constructor(child, type, tag++, this_module, exported, parameters)!;
					}
				default:
					unreachable();
			}
		}
	}
	if (self.has_prelude)
	{
		declarations.clear();
		self.collect_declarations(self.prelude_module, &declarations);
		foreach (declaration : declarations)
		{
			if (self.kind(declaration) == EFFECT_DECLARATION) self.declare_effect(declaration, self.prelude_module)!;
		}
	}
	// Every type is declared now: a parameter names none of them, the instances
	// named are added, and the types of fields must be among the types.
	foreach (index, node : self.tree.nodes)
	{
		if (node.kind != TYPE_PARAMETER) continue;
		TypeIndex type;
		if (self.find_named_type((uint)index, &type)!)
		{
			self.fail((uint)index, string::tformat("`%s` is a type; a type's parameter is a letter that names none", self.name((uint)index)))!;
		}
	}
	self.add_named_instances()!;
	self.find_outside_operations();
	foreach (constructor : self.program.constructors)
	{
		foreach (field_type : constructor.field_types)
		{
			if (field_type) self.resolve_type(field_type - 1)!;
		}
	}
}

// The parameters of a type's declaration, `T` of `type Box of T`, `A` and `B`
// of `type Pair of (A, B)`; none when it takes none. Each is one capital letter,
// so a type takes at most 26.
fn String[]? Translator.type_parameters_of(&self, uint declaration)
{
	List{String} parameters;
	parameters.init(self.allocator);
	foreach (child : self.tree.children_of(declaration))
	{
		if (self.kind(child) != TYPE_PARAMETER) break;
		String parameter = self.name(child);
		if (parameter.len != 1) self.fail(child, "a type's parameter is one capital letter, such as `T`")!;
		foreach (earlier : parameters)
		{
			if (earlier == parameter) self.fail(child, string::tformat("the parameter `%s` is written twice", parameter))!;
		}
		parameters.push(parameter);
	}
	return parameters.array_view();
}

// One instance a program names at `node`: `Option of I64` is Option and I64,
// `Pair of (I64, T)` is Pair, I64 and Any.
struct NamedInstance @private
{
	TypeIndex generic;
	TypeIndex[] arguments;
	uint node;
}

// Adds the instances the program names, `Option of I64`, `Pair of (I64,
// Text)` and `Array of Option of I64`, then the meets of every two instances
// of one type (Definitions.add_meets_of_instances). An instance needs its
// arguments in the table first: each turn adds the instances whose arguments
// the table has, first those of declared types, then those of the instances
// the turn before added. Each turn adds the instances of one more level of
// `of`, and a turn that adds none ends the pass, so there are at most as many
// turns as nodes.
fn void? Translator.add_named_instances(&self)
{
	Definitions* definitions = &self.program.definitions;
	List{NamedInstance} named;
	named.init(self.allocator);
	defer named.free();
	sz node_count = self.tree.nodes.len();
	for (sz turn = 0; turn <= node_count; turn++)
	{
		named.clear();
		for (sz index = 0; index < node_count; index++)
		{
			SyntaxKind kind = self.tree.nodes[index].kind;
			if (kind != TYPE_ANNOTATION && kind != RESULT_TYPE && kind != TYPE_ARGUMENT) continue;
			NamedInstance instance;
			if (!self.named_instance((uint)index, &instance)!) continue;
			TypeIndex existing;
			if (definitions.find_instance(instance.generic, instance.arguments, &existing)) continue;
			named.push(instance);
		}
		if (named.len() == 0) break;
		foreach (instance : named)
		{
			if (definitions.types.len() > ushort::max) self.fail(instance.node, "a program has at most 65536 types and instances")!;
			sz type_count = definitions.types.len();
			definitions.add_instance(instance.generic, instance.arguments);
			if (definitions.types.len() > type_count) self.program.type_owners.push({ ADDED_BY_TRANSLATION, false });
		}
	}
	bool fits = definitions.add_meets_of_instances();
	while (self.program.type_owners.len() < definitions.types.len()) self.program.type_owners.push({ ADDED_BY_TRANSLATION, false });
	if (!fits) self.fail(0, "a program has at most 65536 types and instances, the meets of its instances included")!;
}

// The instance `node` names when its arguments are types the table has
// already: false for a type without arguments, with type variables as all its
// arguments (`Option of T`), or with an argument that is an instance not added
// yet. A type given another number of arguments than it takes is an error.
fn bool? Translator.named_instance(&self, uint node, NamedInstance* instance)
{
	uint[] argument_nodes = self.type_arguments_of(node);
	if (argument_nodes.len == 0) return false;
	TypeIndex generic = self.type_taking_parameters(node, argument_nodes.len)!;
	TypeIndex[] arguments = alloc::new_array(self.allocator, TypeIndex, argument_nodes.len);
	bool all_variables = true;
	foreach (index, argument_node : argument_nodes)
	{
		if (self.is_type_variable(argument_node)!)
		{
			arguments[index] = ANY_TYPE;
			continue;
		}
		all_variables = false;
		if (!self.type_added_so_far(argument_node, &arguments[index])!) return false;
	}
	if (all_variables) return false;
	*instance = { generic, arguments, node };
	return true;
}

// The type `node` names, when the table has it already: false for an instance
// not added yet. `Option of T` is Option.
fn bool? Translator.type_added_so_far(&self, uint node, TypeIndex* type)
{
	uint[] argument_nodes = self.type_arguments_of(node);
	if (argument_nodes.len == 0)
	{
		*type = self.resolve_type(node)!;
		return true;
	}
	TypeIndex generic = self.type_taking_parameters(node, argument_nodes.len)!;
	TypeIndex[] arguments = alloc::new_array(self.allocator, TypeIndex, argument_nodes.len);
	foreach (index, argument_node : argument_nodes)
	{
		if (self.is_type_variable(argument_node)!)
		{
			arguments[index] = ANY_TYPE;
		}
		else if (!self.type_added_so_far(argument_node, &arguments[index])!)
		{
			return false;
		}
	}
	return self.program.definitions.find_instance(generic, arguments, type);
}

// The type `node` names without its arguments, which must take `count` parameters.
fn TypeIndex? Translator.type_taking_parameters(&self, uint node, usz count)
{
	TypeIndex generic;
	if (!self.find_named_type(node, &generic)!) self.fail(node, string::tformat("unknown type `%s`", self.name(node)))!;
	self.check_parameter_count(node, generic, count)!;
	return generic;
}

