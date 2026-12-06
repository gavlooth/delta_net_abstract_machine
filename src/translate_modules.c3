module mito;
import std::collections::list;
import std::io::file;

// ---- Modules

// The directory part of `path`, with its last `/`, or an empty string.
fn String directory_of(String path) @private
{
	usz length = 0;
	foreach (index, character : path)
	{
		if (character == '/') length = (usz)index + 1;
	}
	return path[:length];
}

fn String Translator.module_label(&self, uint module_index)
{
	String path = self.modules[module_index].path;
	return path.len > 0 ? path : "the program";
}

fn uint Translator.module_by_canonical(&self, String canonical)
{
	foreach (index, each : self.modules)
	{
		if (each.canonical.len > 0 && each.canonical == canonical) return (uint)index;
	}
	return uint::max;
}

// Makes the file at `path`, whose text is `source`, the next module, and
// loads it. Returns the module.
fn uint? Translator.load_module(&self, String path, String canonical, String source, uint depth)
{
	uint this_module = (uint)self.modules.len();
	self.modules.push({ "", path, canonical });
	self.loading.push(this_module);
	self.load_file(this_module, path, directory_of(path), source, depth)!;
	self.loading.remove_last();
	self.module_order.push(this_module);
	return this_module;
}

// Parses `source` as a file of `this_module` named `path` in errors, then
// loads the files it imports, relative to `directory`; a file imported again is
// the module loaded the first time.
fn void? Translator.load_file(&self, uint this_module, String path, String directory, String source, uint depth)
{
	List{SourceError}* errors = self.program.collecting ? &self.program.errors : null;
	uint root = parse_file(self.allocator, self.tree, path, source, &self.program.error, errors)!;
	self.file_modules.push(this_module);
	self.file_roots.push(root);
	// Imports add nodes to the tree, which can move the children a view shows.
	uint[] declarations = alloc::new_array(self.allocator, uint, self.tree.children_of(root).len);
	declarations[..] = self.tree.children_of(root)[..];
	String name = "";
	if (declarations.len > 0 && self.kind(declarations[0]) == MODULE_HEADER) name = self.name(declarations[0]);
	if (this_module > 0 && name.len == 0)
	{
		self.program.error = { path, 1, 1, "an imported file begins with `module name`" };
		return SOURCE_ERROR~;
	}
	foreach (index, other : self.modules)
	{
		if (name.len == 0 || other.name != name) continue;
		self.fail(declarations[0], string::tformat("the module name `%s` is already the name of %s", name,
			self.module_label((uint)index)))!;
	}
	if (name.len > 0) self.modules[this_module].name = name;
	foreach (declaration : declarations)
	{
		if (self.kind(declaration) != IMPORT) continue;
		String alias_name = self.name(declaration);
		foreach (imported : self.imports)
		{
			if (imported.importer != this_module || imported.alias_name != alias_name) continue;
			self.fail(declaration, string::tformat("`%s` already names another imported module", alias_name))!;
		}
		uint path_node = self.tree.child(declaration, 0);
		String relative = self.name(path_node);
		if (relative.len == 0 || relative[0] == '/')
		{
			self.fail(path_node, "an import names a file relative to the importing file's directory")!;
		}
		String joined = string::format(self.allocator, "%s%s", directory, relative);
		String target_canonical = canonical_path(self.allocator, joined);
		if (target_canonical.len == 0) self.fail(path_node, string::tformat("there is no file %s", joined))!;
		uint target = self.module_by_canonical(target_canonical);
		if (target != uint::max && self.loading.contains(target))
		{
			self.fail(declaration, self.cycle_text(target))!;
		}
		if (target == uint::max)
		{
			if (depth + 1 >= MAX_IMPORT_DEPTH || self.modules.len() >= MAX_MODULES)
			{
				self.fail(declaration, string::tformat("a program has at most %d files, imported at most %d deep",
					MAX_MODULES, MAX_IMPORT_DEPTH))!;
			}
			char[]? read = file::load(self.allocator, target_canonical);
			if (catch read) self.fail(path_node, string::tformat("the file %s cannot be read", joined))!;
			target = self.load_module(joined, target_canonical, (String)read, depth + 1)!;
		}
		self.imports.push({ this_module, alias_name, target, declaration });
	}
}

// "import cycle: a.mito imports b.mito, which imports a.mito", for an import
// of `target`, which is being loaded, by the module being loaded last.
fn String Translator.cycle_text(&self, uint target)
{
	DString text;
	text.init(self.allocator);
	text.append("import cycle: ");
	uint named = 0;
	foreach (each : self.loading)
	{
		if (each == target) named = 1;
		if (named == 0) continue;
		if (named > 1) text.append(named == 2 ? " imports " : ", which imports ");
		text.append(self.module_label(each));
		named++;
	}
	text.append(named == 2 ? " imports " : ", which imports ");
	text.append(self.module_label(target));
	return text.str_view();
}

fn uint Translator.module_of(&self, uint node) @inline => self.file_modules[self.tree.node(node).file];

fn bool Translator.is_qualified(&self, uint node) @inline => self.tree.node(node).qualifier_length > 0;

// Whether `this_module` has an `import ... as alias_name`.
fn bool Translator.has_import_alias(&self, uint this_module, String alias_name)
{
	foreach (imported : self.imports)
	{
		if (imported.importer == this_module && imported.alias_name == alias_name) return true;
	}
	return false;
}

// Whether a qualified NAME node `a.b` refers to dot syntax on a local variable `a`
// (i.e. `a` is in scope and is not an imported module alias).
fn bool Translator.is_dot_name(&self, uint node)
{
	if (self.kind(node) != NAME || !self.is_qualified(node)) return false;
	String alias_name = self.tree.qualifier(node);
	if (self.has_import_alias(self.module_of(node), alias_name)) return false;
	return self.lookup(alias_name) != null;
}

// Finds an unqualified function named `name` with `arity` parameters visible from `node`'s module
// (its own module or the exported prelude).
fn FunctionInfo* Translator.find_unqualified_function(&self, uint node, String name, uint arity)
{
	uint this_module = self.module_of(node);
	foreach (&function : self.program.functions)
	{
		if (function.declared_in == this_module && function.name == name && function.arity == arity && !function.variadic) return function;
	}
	if (self.has_prelude && this_module != self.prelude_module)
	{
		foreach (&function : self.program.functions)
		{
			if (function.declared_in == self.prelude_module && function.exported && function.name == name && function.arity == arity && !function.variadic)
			{
				return function;
			}
		}
	}
	return null;
}

// Finds the most specific variadic function (`rest...`) matching `name` and accepting `arg_count` arguments.
fn FunctionInfo*? Translator.find_variadic_function(&self, uint node, String name, uint arg_count, bool dot_call)
{
	uint target = dot_call ? self.module_of(node) : self.resolve_target(node)!;
	bool qualified = !dot_call && self.is_qualified(node);
	FunctionInfo* best = null;
	foreach (&function : self.program.functions)
	{
		if (!function.variadic || function.name != name || arg_count + 1 < function.arity) continue;
		if (function.declared_in == target && (!qualified || function.exported))
		{
			if (!best || function.arity > best.arity) best = function;
		}
	}
	if (best) return best;
	if (!qualified && self.has_prelude && target != self.prelude_module)
	{
		foreach (&function : self.program.functions)
		{
			if (!function.variadic || function.name != name || arg_count + 1 < function.arity) continue;
			if (function.declared_in == self.prelude_module && function.exported)
			{
				if (!best || function.arity > best.arity) best = function;
			}
		}
	}
	return best;
}

// The module whose declarations `node` names: its alias's module, or its own
// module without an alias. Returns false when no import has the alias.
fn bool Translator.find_target(&self, uint node, uint* target)
{
	uint this_module = self.module_of(node);
	*target = this_module;
	if (!self.is_qualified(node)) return true;
	String alias_name = self.tree.qualifier(node);
	foreach (imported : self.imports)
	{
		if (imported.importer != this_module || imported.alias_name != alias_name) continue;
		*target = imported.imported_module;
		return true;
	}
	return false;
}

// `find_target`, with an error for an alias that no import has, or that a name in scope hides.
fn uint? Translator.resolve_target(&self, uint node)
{
	if (!self.is_qualified(node)) return self.module_of(node);
	String alias_name = self.tree.qualifier(node);
	if (self.lookup(alias_name))
	{
		self.fail(node, string::tformat("`%s` is a name in scope here, which hides the imported module `%s`", alias_name, alias_name))!;
	}
	uint target;
	if (!self.find_target(node, &target))
	{
		self.fail(node, string::tformat("unknown module `%s`: no import of this file is named so", alias_name))!;
	}
	return target;
}

// Whether `node`, naming a declaration of `target`, can name one of `owner`
// that is `exported`: its own module's, an imported module's that is exported
// after the alias, or one every module sees without an alias.
fn bool Translator.can_name(&self, uint node, uint target, uint owner, bool exported)
{
	bool qualified = self.is_qualified(node);
	if (owner == EVERY_MODULE) return !qualified;
	return owner == target && (!qualified || exported);
}

// The type `node` names in `target`; `hidden` is set when `target` has one of
// that name that is not exported.
fn bool Translator.type_in(&self, uint node, uint target, TypeIndex* type, bool* hidden)
{
	String name = self.name(node);
	foreach (index, owner : self.program.type_owners)
	{
		if (self.program.type_name((TypeIndex)index) != name) continue;
		if (self.can_name(node, target, owner.declared_in, owner.exported))
		{
			*type = (TypeIndex)index;
			return true;
		}
		if (owner.declared_in == target) *hidden = true;
	}
	if (!self.sees_prelude(node, target)) return false;
	foreach (index, owner : self.program.type_owners)
	{
		if (owner.declared_in != self.prelude_module || !owner.exported || self.program.type_name((TypeIndex)index) != name) continue;
		*type = (TypeIndex)index;
		return true;
	}
	return false;
}

// Whether an unqualified name of a module other than the prelude may name an
// exported declaration of the prelude, when its own module has none.
fn bool Translator.sees_prelude(&self, uint node, uint target)
{
	return self.has_prelude && !self.is_qualified(node) && target != self.prelude_module;
}

// The argument nodes of a type reference: `I64` of `Option of I64`, `I64` and
// `Text` of `Pair of (I64, Text)`; none for a type written without arguments.
fn uint[] Translator.type_arguments_of(&self, uint node)
{
	uint[] children = self.tree.children_of(node);
	if (children.len == 0 || self.kind(children[0]) != TYPE_ARGUMENT) return {};
	return children;
}

// The type `node` names, `Shape`, `alias.Shape`, `Option of I64` or `Pair of
// (I64, T)`, or false; for nodes already checked. A type variable stands for
// Any at its place.
fn bool Translator.lookup_type(&self, uint node, TypeIndex* type)
{
	uint target;
	bool hidden;
	if (!self.find_target(node, &target) || !self.type_in(node, target, type, &hidden)) return false;
	uint[] argument_nodes = self.type_arguments_of(node);
	if (argument_nodes.len == 0) return true;
	TypeIndex[] arguments = alloc::new_array(self.allocator, TypeIndex, argument_nodes.len);
	foreach (index, argument_node : argument_nodes)
	{
		if (!self.lookup_type(argument_node, &arguments[index])) arguments[index] = ANY_TYPE;
	}
	return self.program.definitions.find_instance(*type, arguments, type);
}

// The type `node` names, or false when there is none; an unknown alias and a
// type that is not exported are errors. With arguments, `Option of I64`, it is
// the instance, which `add_named_instances` added; a type variable as an
// argument stands for Any there, so `Option of T` and `Pair of (A, B)` are the
// types themselves, which every instance of them is a subtype of.
fn bool? Translator.find_type(&self, uint node, TypeIndex* type)
{
	if (!self.find_named_type(node, type)!) return false;
	uint[] argument_nodes = self.type_arguments_of(node);
	if (argument_nodes.len == 0) return true;
	self.check_parameter_count(node, *type, argument_nodes.len)!;
	TypeIndex[] arguments = alloc::new_array(self.allocator, TypeIndex, argument_nodes.len);
	foreach (index, argument_node : argument_nodes)
	{
		arguments[index] = self.is_type_variable(argument_node)! ? ANY_TYPE : self.resolve_type(argument_node)!;
	}
	bool added = self.program.definitions.find_instance(*type, arguments, type);
	assert(added, "An instance of %s was not added", self.program.type_name(*type));
	return true;
}

// The type `node` names without its arguments, or false when there is none; an
// unknown alias and a type that is not exported are errors.
fn bool? Translator.find_named_type(&self, uint node, TypeIndex* type)
{
	uint target = self.resolve_target(node)!;
	bool hidden = false;
	if (self.type_in(node, target, type, &hidden)) return true;
	if (hidden)
	{
		self.fail(node, string::tformat("`%s` is not exported by %s", self.name(node), self.module_label(target)))!;
	}
	return false;
}

fn TypeIndex? Translator.resolve_type(&self, uint node)
{
	TypeIndex type;
	if (self.find_type(node, &type)!) return type;
	self.fail(node, string::tformat("unknown type `%s`", self.name(node)))!;
	unreachable();
}

// The type an annotation in a method's head, in a pattern or after a method's
// parameters names. There a type variable, one capital letter that names no
// type, may stand alone (`same(a of T, b of T)`), and stands for Any.
fn TypeIndex? Translator.resolve_annotation(&self, uint node)
{
	if (self.is_type_variable(node)!) return ANY_TYPE;
	return self.resolve_type(node);
}

// `type`, written at `node` with `count` arguments, takes that many parameters.
fn void? Translator.check_parameter_count(&self, uint node, TypeIndex type, usz count)
{
	ushort parameters = self.program.definitions.types[type].parameter_count;
	if (parameters == count) return;
	if (parameters == 0) self.fail(node, string::tformat("`%s` takes no parameter", self.name(node)))!;
	self.fail(node, string::tformat("`%s` takes %d parameter%s, not %d", self.name(node), parameters, parameters == 1 ? "" : "s",
		count))!;
}

// Whether `node`, the argument of a type, is a type variable: one capital
// letter that names no type, as `T` in `Option of T`. It stands for any
// argument.
fn bool? Translator.is_type_variable(&self, uint node)
{
	String name = self.name(node);
	if (self.is_qualified(node) || self.type_arguments_of(node).len > 0 || name.len != 1 || name[0] < 'A' || name[0] > 'Z') return false;
	TypeIndex type;
	return !self.find_named_type(node, &type)!;
}

fn ConstructorInfo* Translator.constructor_in(&self, uint node, uint target, bool* hidden)
{
	String name = self.name(node);
	foreach (&constructor : self.program.constructors)
	{
		if (constructor.name != name) continue;
		if (self.can_name(node, target, constructor.declared_in, constructor.exported)) return constructor;
		if (constructor.declared_in == target) *hidden = true;
	}
	if (!self.sees_prelude(node, target)) return null;
	foreach (&constructor : self.program.constructors)
	{
		if (constructor.name == name && constructor.declared_in == self.prelude_module && constructor.exported) return constructor;
	}
	return null;
}

// The constructor `node` names, `Circle` or `alias.Circle`, or null; for nodes already checked.
fn ConstructorInfo* Translator.lookup_constructor(&self, uint node)
{
	uint target;
	bool hidden;
	if (!self.find_target(node, &target)) return null;
	return self.constructor_in(node, target, &hidden);
}

// The constructor `node` names, or null when there is none; an unknown alias
// and a constructor that is not exported are errors.
fn ConstructorInfo*? Translator.find_constructor(&self, uint node)
{
	uint target = self.resolve_target(node)!;
	bool hidden = false;
	ConstructorInfo* constructor = self.constructor_in(node, target, &hidden);
	if (!constructor && hidden)
	{
		self.fail(node, string::tformat("`%s` is not exported by %s", self.name(node), self.module_label(target)))!;
	}
	return constructor;
}

// The constructor of a type the translation adds, or null before its first use.
fn ConstructorInfo* Program.added_constructor(&self, String name, usz field_count)
{
	foreach (&constructor : self.constructors)
	{
		if (constructor.declared_in == ADDED_BY_TRANSLATION && constructor.name == name && constructor.field_count == field_count)
		{
			return constructor;
		}
	}
	return null;
}

// The constructor `name` of `field_count` fields of a type the translation
// adds on the first use, which is `node`: the type `type_name` with that one
// constructor.
fn ConstructorInfo*? Translator.added_type(&self, uint node, String type_name, String name, usz field_count)
{
	ConstructorInfo* existing = self.program.added_constructor(name, field_count);
	if (existing) return existing;
	Definitions* definitions = &self.program.definitions;
	if (definitions.types.len() > ushort::max) self.fail(node, "a program has at most 65536 types")!;
	TypeIndex type = definitions.add_type(type_name, 1);
	self.program.type_owners.push({ ADDED_BY_TRANSLATION, false });
	self.program.constructors.push({ name, type, 0, (uint)field_count, ADDED_BY_TRANSLATION, false, {}, {}, {}, {} });
	return &self.program.constructors[^1];
}

// The constructor of the tuples of `size` parts. Each size has its own type,
// `Tuple2`, `Tuple3` and so on, whose constructor has an empty name, so that a
// tuple prints as `(3, 4)`.
fn ConstructorInfo*? Translator.tuple_constructor(&self, uint node, usz size)
{
	if (size > ushort::max) self.fail(node, "a tuple has at most 65535 parts")!;
	return self.added_type(node, string::tformat("Tuple%d", size), "", size);
}

// The constructor of ranges `a to b`, of the type `Range`; a range prints as `1 to 9`.
fn ConstructorInfo*? Translator.range_constructor(&self, uint node)
{
	if (self.has_prelude)
	{
		foreach (&constructor : self.program.constructors)
		{
			if (constructor.declared_in == self.prelude_module && constructor.exported
				&& constructor.name == "Range" && constructor.field_count == 2)
			{
				return constructor;
			}
		}
	}
	return self.added_type(node, "Range", "Range", 2);
}

// The constructor a constructor or tuple pattern takes apart; for patterns already checked.
fn ConstructorInfo* Translator.pattern_constructor(&self, uint pattern)
{
	switch (self.kind(pattern))
	{
		case TUPLE_PATTERN:
			return self.program.added_constructor("", self.tree.node(pattern).child_count);
		case OPERATION_PATTERN:
			if (try operation = self.find_operation(pattern, self.pattern_fields(pattern).len))
			{
				return self.operation_constructor(operation);
			}
			return null;
		default:
			return self.lookup_constructor(pattern);
	}
}

// The patterns of the fields of a constructor, tuple or operation pattern.
fn uint[] Translator.pattern_fields(&self, uint pattern)
{
	uint[] children = self.tree.children_of(pattern);
	return self.kind(pattern) == OPERATION_PATTERN ? children[1..] : children;
}

// The function `node` names with `arity` parameters, or null when there is
// none; an unknown alias and a function that is not exported are errors.
fn FunctionInfo*? Translator.find_function(&self, uint node, uint arity)
{
	uint target = self.resolve_target(node)!;
	FunctionInfo* function = self.program.function_in(target, self.name(node), arity);
	if (!function && self.sees_prelude(node, target))
	{
		function = self.program.function_in(self.prelude_module, self.name(node), arity);
		if (function && !function.exported) function = null;
	}
	if (function && self.is_qualified(node) && !function.exported)
	{
		self.fail(node, string::tformat("`%s` is not exported by %s", self.name(node), self.module_label(target)))!;
	}
	return function;
}

