module delta_net_abstract_machine::mitos;

import std::collections::list;
import std::io::file;

const usz MITOS_MAX_SOURCE_MODULES = 256;
const usz MITOS_MAX_IMPORT_DEPTH = 64;
const usz MITOS_MAX_SOURCE_FILE_BYTES = 16 * 1024 * 1024;
const usz MITOS_MAX_SOURCE_GRAPH_BYTES = 64 * 1024 * 1024;
const usz MITOS_MAX_SOURCE_GRAPH_DECLARATIONS = 8192;
const usz MITOS_MAX_SOURCE_PATH_BYTES = 4096;

extern fn ZString mitos_source_realpath(ZString path, char* resolved) @cname("realpath");
extern fn void mitos_source_libc_free(void* pointer) @cname("free");

/** Internal linkage is deliberately outside the source identifier grammar. */
fn String source_linkage_owner(String name)
{
	if (!name.len || name[0] != '@') return "";
	for (usz end = name.len; end > 1; end--)
	{
		if (name[end - 1] == ':') return name[1:end - 2];
	}
	return "";
}

fn String source_symbol_name(String name)
{
	String owner = source_linkage_owner(name);
	return owner.len ? name[owner.len + 2:name.len - owner.len - 2] : name;
}

fn bool source_linkage_matches(String name, SymbolKey* key)
{
	if (!key) return false;
	if (name == key.name) return true;
	return source_linkage_owner(name) == key.owner.canonical
		&& source_symbol_name(name) == key.name;
}
fn bool source_module_is_known(ModuleKey* owner, ModuleKey* root, ModuleKey[] source_modules)
{
	if (!owner || !owner.canonical.len) return false;
	if (module_key_equal(owner, root) || owner.canonical == MITOS_CORE_MODULE_CANONICAL) return true;
	foreach (&source_module : source_modules)
		if (module_key_equal(owner, source_module)) return true;
	return false;
}


struct SourceModuleNode
{
	String path;
	Program program;
	usz[] dependencies;
	bool visiting;
	bool loaded;
}

struct SourceModuleLoader
{
	Allocator allocator;
	SourceModuleNode[] nodes;
	usz count;
	usz total_bytes;
	usz declarations;
	List{MitosDiagnostic} diagnostics;
}

fn void source_module_error(SourceModuleLoader* loader, String message, MitosSpan span) @private
{
	if (loader.diagnostics.len() >= 256) return;
	MitosDiagnostic diagnostic;
	diagnostic.init(loader.allocator, message, span);
	loader.diagnostics.push(diagnostic);
}

fn String source_canonical_path(String path, Allocator allocator) @private
{
	if (!path.len || path.len > MITOS_MAX_SOURCE_PATH_BYTES) return {};
	foreach (byte : path) if (!byte) return {};
	ZString input = path.zstr_copy(allocator);
	defer alloc::free(allocator, input);
	ZString resolved = mitos_source_realpath(input, null);
	if (!resolved) return {};
	defer mitos_source_libc_free(resolved);
	String canonical = resolved.str_view();
	if (canonical.len > MITOS_MAX_SOURCE_PATH_BYTES) return {};
	return canonical.copy(allocator);
}

fn String source_relative_path(String parent, String relative, Allocator allocator) @private
{
	if (!relative.len || relative[0] == '/' || relative.len > MITOS_MAX_SOURCE_PATH_BYTES) return {};
	usz directory = 0;
	foreach (index, byte : parent) if (byte == '/') directory = (usz)index + 1;
	DString joined;
	joined.init(allocator);
	defer joined.free();
	joined.append_string(parent[:directory]);
	joined.append_string(relative);
	return source_canonical_path(joined.str_view(), allocator);
}

fn sz source_load_module(SourceModuleLoader* loader, String canonical, usz depth, MitosSpan import_span) @private
{
	foreach (index, &node : loader.nodes[:loader.count])
	{
		if (node.path != canonical) continue;
		if (node.visiting)
		{
			source_module_error(loader, "import cycle detected", import_span);
			return -1;
		}
		return node.loaded ? (sz)index : -1;
	}
	if (depth >= MITOS_MAX_IMPORT_DEPTH || loader.count >= MITOS_MAX_SOURCE_MODULES)
	{
		source_module_error(loader, "source module graph exceeds its module or nesting limit", import_span);
		return -1;
	}
	usz index = loader.count++;
	SourceModuleNode* node = &loader.nodes[index];
	node.path = canonical.copy(loader.allocator);
	node.visiting = true;
	MitosSpan file_span = { .source_id = (uint)index + 1 };
	long? size_result = file::get_size(canonical);
	if (catch err = size_result)
	{
		(void)err;
		source_module_error(loader, "unable to inspect source file", file_span);
		return -1;
	}
	long size = size_result;
	if (size < 0 || (ulong)size > (ulong)MITOS_MAX_SOURCE_FILE_BYTES
		|| (usz)size > MITOS_MAX_SOURCE_GRAPH_BYTES - loader.total_bytes)
	{
		source_module_error(loader, "source exceeds the 16 MiB file or 64 MiB graph limit", file_span);
		return -1;
	}
	char[] buffer = alloc::new_array(loader.allocator, char, (usz)size + 1);
	defer alloc::free(loader.allocator, buffer);
	char[]? loaded = file::load_buffer(canonical, buffer);
	if (catch err = loaded)
	{
		(void)err;
		source_module_error(loader, "unable to read bounded source file", file_span);
		return -1;
	}
	char[] source = loaded;
	if (source.len > (usz)size)
	{
		source_module_error(loader, "source file grew while loading", file_span);
		return -1;
	}
	loader.total_bytes += source.len;
	MitosParseResult parsed = parse_module_source((String)source, loader.allocator, null, true);
	node.program = parsed.program;
	parsed.program = { };
	foreach (&diagnostic : parsed.diagnostics)
	{
		diagnostic.span.source_id = (uint)index + 1;
		source_module_error(loader, diagnostic.message, diagnostic.span);
	}
	bool parsed_ok = parsed.ok();
	parsed.deinit();
	if (!parsed_ok) return -1;
	if (index && !node.program.module_name.len)
	{
		source_module_error(loader, "imported source requires a module header", file_span);
		return -1;
	}
	for (usz other = 0; other < index; other++)
	{
		if (module_key_equal(&node.program.module_key, &loader.nodes[other].program.module_key))
		{
			source_module_error(loader, "distinct source files declare the same canonical module identity", file_span);
			return -1;
		}
	}
	usz declarations = node.program.enums.len + node.program.types.len + node.program.effects.len + node.program.functions.len;
	if (declarations > MITOS_MAX_SOURCE_GRAPH_DECLARATIONS - loader.declarations)
	{
		source_module_error(loader, "source graph exceeds 8192 declarations", file_span);
		return -1;
	}
	loader.declarations += declarations;
	node.dependencies = alloc::new_array(loader.allocator, usz, node.program.imports.len);
	foreach (dependency_index, &dependency : node.program.imports)
	{
		dependency.span.source_id = (uint)index + 1;
		String target = source_relative_path(canonical, dependency.path, loader.allocator);
		defer alloc::free(loader.allocator, target);
		if (!target.len)
		{
			source_module_error(loader, "unable to resolve relative import path", dependency.span);
			return -1;
		}
		sz child = source_load_module(loader, target, depth + 1, dependency.span);
		if (child < 0) return -1;
		node.dependencies[dependency_index] = (usz)child;
	}
	node.visiting = false;
	node.loaded = true;
	return (sz)index;
}

enum SourceNamespace : char
{
	SOURCE_VALUE,
	SOURCE_TYPE,
	SOURCE_EFFECT,
	SOURCE_GENERIC,
	SOURCE_CONSTRUCTOR,
}

struct SourceLexicalScope
{
	SourceLexicalScope* parent;
	String[] names;
 uint type_variables;
}

fn bool source_scope_contains(SourceLexicalScope* scope, String name) @private
{
	for (; scope; scope = scope.parent)
	{
		foreach (binding : scope.names) if (binding == name) return true;
  if (name.len == 1 && name[0] >= 'A' && name[0] <= 'Z'
   && (scope.type_variables & ((uint)1 << (name[0] - 'A')))) return true;
	}
	return false;
}

fn bool source_builtin_type(String name) @private
{
	return name == "Any" || name == "Never" || name == "Type" || name == "I64"
		|| name == "Bool" || name == "Unit" || name == "String" || name == "Array"
		|| name == "Function" || name == "Spread" || name == "Cell";
}

fn bool source_builtin_value(String name) @private
{
	return source_builtin_type(name) || name == "spread" || name == "gather"
		|| name == "arrayOf" || name == "length" || name == "at" || name == "forEach"
		|| name == "$forEach" || name == "typeOf" || name == "assertType";
}

fn SymbolKey* source_lookup_declaration(Program* program, String name, SourceNamespace space, bool* exported) @private
{
	if (space == SOURCE_VALUE || space == SOURCE_GENERIC)
	{
		foreach (&function : program.functions)
		{
			if (function.generic_key.name != name
				|| !module_key_equal(&function.generic_key.owner, &program.module_key)) continue;
			*exported = function.exported;
			return &function.generic_key;
		}
	}
	if (space == SOURCE_EFFECT)
	{
		foreach (&effect : program.effects)
			if (effect.key.name == name) { *exported = effect.exported; return &effect.key; }
		return null;
	}
	if (space == SOURCE_VALUE || space == SOURCE_TYPE || space == SOURCE_CONSTRUCTOR)
	{
		foreach (&type_decl : program.types)
			if (type_decl.key.name == name && (space != SOURCE_CONSTRUCTOR || type_decl.kind == TYPE_DECL_CONCRETE))
				{ *exported = type_decl.exported; return &type_decl.key; }
		foreach (&enum_decl : program.enums)
		{
			if (space != SOURCE_CONSTRUCTOR && enum_decl.key.name == name)
				{ *exported = enum_decl.exported; return &enum_decl.key; }
			if (space == SOURCE_TYPE) continue;
			foreach (&variant : enum_decl.variants)
				if (variant.key.name == name) { *exported = enum_decl.exported; return &variant.key; }
		}
	}
	return null;
}

fn String source_linkage_name(SourceModuleLoader* loader, usz module_index, SymbolKey* key) @private
{
	(void)module_index;
	// Redeclarations describe the core type, not a module-local nominal identity.
	if (key.kind == SYMBOL_TYPE && source_builtin_type(key.name))
	{
		return key.name.copy(loader.allocator);
	}
	if (module_key_equal(&key.owner, &loader.nodes[0].program.module_key)) return key.name.copy(loader.allocator);
	DString name;
	name.init(loader.allocator);
	defer name.free();
	name.append_char('@');
	name.append_string(key.owner.canonical);
	name.append_char(':');
	name.append_string(key.name);
	return name.copy_str(loader.allocator);
}

fn SymbolKey* source_resolve_name(SourceModuleLoader* loader, usz module_index, String* name, SourceNamespace space, SourceLexicalScope* scope, MitosSpan span) @private
{
	String original = *name;
	if (space == SOURCE_VALUE && source_scope_contains(scope, original)) return null;
	usz dot = original.len;
	foreach (index, byte : original) if (byte == '.') { dot = (usz)index; break; }
	bool qualified = dot < original.len;
	usz target = module_index;
	String member = original;
	if (qualified)
	{
		String import_alias = original[:dot];
		if (source_scope_contains(scope, import_alias))
		{
			source_module_error(loader, "lexical binding shadows the import alias", span);
			return null;
		}
		SourceModuleNode* node = &loader.nodes[module_index];
		bool found = false;
		foreach (index, &dependency : node.program.imports)
			if (dependency.import_alias == import_alias) { target = node.dependencies[index]; found = true; break; }
		if (!found) { source_module_error(loader, "unknown import alias", span); return null; }
		member = original[dot + 1:original.len - dot - 1];
	}
	bool exported;
	SymbolKey* key = source_lookup_declaration(&loader.nodes[target].program, member, space, &exported);
	if (!key)
	{
		if (!qualified && ((space == SOURCE_VALUE && source_builtin_value(member))
			|| (space == SOURCE_TYPE && (source_builtin_type(member)
				|| (member.len == 1 && member[0] >= 'A' && member[0] <= 'Z'))))) return null;
		source_module_error(loader, "name is not declared in this module namespace", span);
		return null;
	}
	if (qualified && !exported)
	{
		source_module_error(loader, "imported declaration is private", span);
		return null;
	}
	String resolved = source_linkage_name(loader, target, key);
	alloc::free(loader.allocator, original);
	*name = resolved;
	return key;
}

fn void source_resolve_type(SourceModuleLoader* loader, usz index, TypeExpr* expression, TypeParameterDecl[] parameters, bool effect = false, uint* type_variables = null) @private
{
	if (!expression) return;
	expression.span.source_id = (uint)index + 1;
	bool variable = false;
	foreach (&parameter : parameters) if (parameter.name == expression.name) variable = true;
 if (!variable)
 {
  SymbolKey* key = source_resolve_name(loader, index, &expression.name, effect ? SOURCE_EFFECT : SOURCE_TYPE, null, expression.span);
  if (!key && !effect && type_variables && expression.name.len == 1
   && expression.name[0] >= 'A' && expression.name[0] <= 'Z')
  { *type_variables |= (uint)1 << (expression.name[0] - 'A'); }
 }
	foreach (&argument : expression.arguments)
	{
		argument.span.source_id = (uint)index + 1;
  source_resolve_type(loader, index, argument.value, parameters, false, type_variables);
	}
}

fn void source_resolve_annotation(SourceModuleLoader* loader, usz index, TypeAnnotation* annotation, TypeParameterDecl[] parameters = {}, uint* type_variables = null) @private
{
	annotation.span.source_id = (uint)index + 1;
 source_resolve_type(loader, index, annotation.value, parameters, false, type_variables);
}

fn void source_resolve_row(SourceModuleLoader* loader, usz index, EffectRow* row) @private
{
	if (!row) return;
	row.span.source_id = (uint)index + 1;
	foreach (effect : row.effects) source_resolve_type(loader, index, effect, {}, true);
}

fn void source_resolve_expression(SourceModuleLoader* loader, usz index, SurfaceExpr* expression, SourceLexicalScope* scope) @private
{
	if (!expression) return;
	expression.span.source_id = (uint)index + 1;
	switch (expression.kind)
	{
		case SURFACE_VARIABLE:
			(void)source_resolve_name(loader, index, &expression.data.variable.name, SOURCE_VALUE, scope, expression.span);
		case SURFACE_INTEGER:
		case SURFACE_STRING:
			break;
		case SURFACE_APPLICATION:
			source_resolve_expression(loader, index, expression.data.application.callee, scope);
			foreach (argument : expression.data.application.arguments) source_resolve_expression(loader, index, argument, scope);
		case SURFACE_BINARY:
			source_resolve_expression(loader, index, expression.data.binary.left, scope);
			source_resolve_expression(loader, index, expression.data.binary.right, scope);
		case SURFACE_EFFECT_OPERATION:
			(void)source_resolve_name(loader, index, &expression.data.effect_operation.effect_name, SOURCE_EFFECT, scope, expression.span);
			foreach (argument : expression.data.effect_operation.arguments) source_resolve_expression(loader, index, argument, scope);
		case SURFACE_LAMBDA:
			LambdaExpr* lambda = &expression.data.lambda;
   uint type_variables = 0;
   foreach (&annotation : lambda.parameter_annotations) source_resolve_annotation(loader, index, annotation, {}, &type_variables);
   source_resolve_annotation(loader, index, &lambda.result, {}, &type_variables);
			source_resolve_row(loader, index, lambda.effect_row);
   SourceLexicalScope nested = { .parent = scope, .names = lambda.parameters, .type_variables = type_variables };
			source_resolve_expression(loader, index, lambda.body, &nested);
		case SURFACE_DEFINITION:
			DefinitionExpr* definition = &expression.data.definition;
			source_resolve_annotation(loader, index, &definition.annotation);
			source_resolve_expression(loader, index, definition.value, scope);
			String[1] name = { definition.name };
			SourceLexicalScope nested = { .parent = scope, .names = name[..] };
			source_resolve_expression(loader, index, definition.body, &nested);
		case SURFACE_PARALLEL:
			ParallelExpr* parallel = &expression.data.parallel;
			String[] names = alloc::new_array(loader.allocator, String, parallel.bindings.len);
			defer alloc::free(loader.allocator, names);
			foreach (binding_index, &binding : parallel.bindings)
			{
				binding.span.source_id = (uint)index + 1;
				source_resolve_annotation(loader, index, &binding.annotation);
				source_resolve_expression(loader, index, binding.value, scope);
				names[binding_index] = binding.name;
			}
			SourceLexicalScope nested = { .parent = scope, .names = names };
			source_resolve_expression(loader, index, parallel.result, &nested);
		case SURFACE_MATCH:
			source_resolve_expression(loader, index, expression.data.match_expr.scrutinee, scope);
			foreach (&arm : expression.data.match_expr.arms)
			{
				arm.span.source_id = (uint)index + 1;
				arm.pattern.span.source_id = (uint)index + 1;
				if (arm.pattern.kind == PATTERN_CONSTRUCTOR)
				{
					(void)source_resolve_name(loader, index, &arm.pattern.constructor, SOURCE_CONSTRUCTOR, null, arm.pattern.span);
				}
				SourceLexicalScope nested = { .parent = scope, .names = arm.pattern.bindings };
				source_resolve_expression(loader, index, arm.body, &nested);
			}
		case SURFACE_HANDLER:
			HandlerExpr* handler = &expression.data.handler;
			source_resolve_expression(loader, index, handler.handled, scope);
			source_resolve_expression(loader, index, handler.initial_state, scope);
			String[1] state = { handler.state_name };
			SourceLexicalScope state_scope = { .parent = scope, .names = handler.state_name.len ? state[..] : (String[]){ } };
			foreach (&clause : handler.clauses)
			{
				clause.span.source_id = (uint)index + 1;
				(void)source_resolve_name(loader, index, &clause.effect_name, SOURCE_EFFECT, scope, clause.span);
				foreach (&annotation : clause.parameter_annotations) source_resolve_annotation(loader, index, annotation);
				SourceLexicalScope nested = { .parent = &state_scope, .names = clause.parameters };
				source_resolve_expression(loader, index, clause.body, &nested);
			}
			handler.return_clause.span.source_id = (uint)index + 1;
			source_resolve_annotation(loader, index, &handler.return_clause.annotation);
			String[1] returned = { handler.return_clause.parameter };
			SourceLexicalScope nested = { .parent = &state_scope, .names = returned[..] };
			source_resolve_expression(loader, index, handler.return_clause.body, &nested);
		case SURFACE_RESUME:
			source_resolve_expression(loader, index, expression.data.resume.value, scope);
			source_resolve_expression(loader, index, expression.data.resume.next_state, scope);
	}
}

fn void source_resolve_extensions(SourceModuleLoader* loader, usz index) @private
{
	Program* program = &loader.nodes[index].program;
	foreach (&function : program.functions)
	{
		bool qualified = false;
		foreach (byte : function.name) if (byte == '.') qualified = true;
		if (!qualified) continue;
		function.span.source_id = (uint)index + 1;
		SymbolKey* target = source_resolve_name(loader, index, &function.name, SOURCE_GENERIC, null, function.span);
		if (!target) continue;
		SymbolKey generic = symbol_key(&target.owner, SYMBOL_GENERIC, target.name, function.parameters.len, "", loader.allocator);
		bool declared = false;
		foreach (&node : loader.nodes[:loader.count])
			foreach (&candidate : node.program.functions)
				if (symbol_key_equal(&candidate.generic_key, &generic)) declared = true;
		if (!declared)
		{
			source_module_error(loader, "imported generic has no declaration with this arity", function.span);
			generic.deinit(loader.allocator);
			continue;
		}
		if (function.exported)
		{
			source_module_error(loader, "export the owning generic rather than an imported method contribution", function.span);
		}
		function.generic_key.deinit(loader.allocator);
		function.generic_key = generic;
		alloc::free(loader.allocator, function.key.name);
		function.key.name = generic.name.copy(loader.allocator);
	}
	foreach (&dependency : program.imports)
	{
		bool exported;
		if (source_lookup_declaration(program, dependency.import_alias, SOURCE_VALUE, &exported)
			|| source_lookup_declaration(program, dependency.import_alias, SOURCE_EFFECT, &exported))
		{
			source_module_error(loader, "import alias collides with a local declaration", dependency.span);
		}
	}
	foreach (left_index, &left : program.functions)
		foreach (right_index, &right : program.functions)
			if (right_index > left_index && left.generic_key.name == right.generic_key.name
				&& module_key_equal(&left.generic_key.owner, &right.generic_key.owner)
				&& left.exported != right.exported)
			{
				source_module_error(loader, "all declarations of a generic must agree on export visibility", left.span);
			}
}

fn void source_resolve_module(SourceModuleLoader* loader, usz index) @private
{
	Program* program = &loader.nodes[index].program;
	foreach (&declaration : program.types)
	{
		declaration.span.source_id = (uint)index + 1;
		source_resolve_type(loader, index, declaration.supertype, declaration.parameters);
		foreach (&field : declaration.fields)
		{
			field.span.source_id = (uint)index + 1;
			source_resolve_annotation(loader, index, &field.annotation, declaration.parameters);
		}
	}
	foreach (&declaration : program.enums)
	{
		declaration.span.source_id = (uint)index + 1;
		foreach (&variant : declaration.variants)
		{
			variant.span.source_id = (uint)index + 1;
			foreach (&annotation : variant.parameter_annotations) source_resolve_annotation(loader, index, annotation, declaration.parameters);
		}
	}
	foreach (&declaration : program.effects)
	{
		declaration.span.source_id = (uint)index + 1;
		foreach (&operation : declaration.operations)
		{
			operation.span.source_id = (uint)index + 1;
			foreach (&annotation : operation.parameter_annotations) source_resolve_annotation(loader, index, annotation, declaration.parameters);
			source_resolve_annotation(loader, index, &operation.result, declaration.parameters);
		}
	}
	foreach (&function : program.functions)
	{
		function.span.source_id = (uint)index + 1;
  uint type_variables = 0;
  foreach (&annotation : function.parameter_annotations) source_resolve_annotation(loader, index, annotation, {}, &type_variables);
  source_resolve_annotation(loader, index, &function.result, {}, &type_variables);
		source_resolve_row(loader, index, function.effect_row);
  SourceLexicalScope scope = { .names = function.parameters, .type_variables = type_variables };
		source_resolve_expression(loader, index, function.body, &scope);
	}
}

fn void source_rename(String* name, SourceModuleLoader* loader, usz index, SymbolKey* key) @private
{
	String renamed = source_linkage_name(loader, index, key);
	alloc::free(loader.allocator, *name);
	*name = renamed;
}

/** Loads, checks visibility, and links an entire bounded source graph. */
fn MitosParseResult load_source_program(String path, Allocator allocator = mem)
{
	MitosParseResult result = { .allocator = allocator, .program = { .allocator = allocator } };
	SourceModuleLoader loader = { .allocator = allocator, .nodes = alloc::new_array(allocator, SourceModuleNode, MITOS_MAX_SOURCE_MODULES) };
	loader.diagnostics.init(allocator);
	defer {
		foreach (&node : loader.nodes[:loader.count])
		{
			alloc::free(allocator, node.path);
			alloc::free(allocator, node.dependencies);
			node.program.deinit();
		}
		alloc::free(allocator, loader.nodes);
		loader.diagnostics.free();
	}
	String canonical = source_canonical_path(path, allocator);
	defer alloc::free(allocator, canonical);
	if (!canonical.len)
	{
		source_module_error(&loader, "unable to canonicalize source file path", {});
	}
	else
	{
		(void)source_load_module(&loader, canonical, 0, {});
	}
	result.program.source_names = alloc::new_array(allocator, String, (sz)loader.count);
	result.program.source_modules = alloc::new_array(allocator, ModuleKey, (sz)loader.count);
	foreach (index, &node : loader.nodes[:loader.count])
		result.program.source_modules[index] = clone_module_key(&node.program.module_key, allocator);
	foreach (index, &node : loader.nodes[:loader.count]) result.program.source_names[index] = node.path.copy(allocator);
	if (!loader.diagnostics.len())
	{
		for (usz index = 0; index < loader.count; index++) source_resolve_extensions(&loader, index);
		for (usz index = 0; index < loader.count; index++) source_resolve_module(&loader, index);
	}
	if (!loader.diagnostics.len())
	{
		List{EnumDecl} enums; enums.init(allocator);
		List{TypeDecl} types; types.init(allocator);
		List{EffectDecl} effects; effects.init(allocator);
		List{FunctionDecl} functions; functions.init(allocator);
		defer { enums.free(); types.free(); effects.free(); functions.free(); }
		foreach (index, &node : loader.nodes[:loader.count])
		{
			foreach (&declaration : node.program.enums)
			{
				source_rename(&declaration.name, &loader, (usz)index, &declaration.key);
				foreach (&variant : declaration.variants) source_rename(&variant.name, &loader, (usz)index, &variant.key);
				enums.push(*declaration);
			}
			foreach (&declaration : node.program.types) { source_rename(&declaration.name, &loader, (usz)index, &declaration.key); types.push(*declaration); }
			foreach (&declaration : node.program.effects) { source_rename(&declaration.name, &loader, (usz)index, &declaration.key); effects.push(*declaration); }
			foreach (&function : node.program.functions)
			{
				source_rename(&function.name, &loader, (usz)index, &function.generic_key);
				functions.push(*function);
			}
			alloc::free(allocator, node.program.enums); node.program.enums = {};
			alloc::free(allocator, node.program.types); node.program.types = {};
			alloc::free(allocator, node.program.effects); node.program.effects = {};
			alloc::free(allocator, node.program.functions); node.program.functions = {};
		}
		result.program.module_key = clone_module_key(&loader.nodes[0].program.module_key, allocator);
		result.program.module_name = loader.nodes[0].program.module_name.copy(allocator);
		result.program.feature_manifest = loader.nodes[0].program.feature_manifest;
		result.program.enums = enums.to_array(allocator);
		result.program.types = types.to_array(allocator);
		result.program.effects = effects.to_array(allocator);
		result.program.functions = functions.to_array(allocator);
		foreach (&function : result.program.functions)
		{
			String signature = mitos_method_identity_signature(&result.program, &function.key.owner, function, allocator);
			alloc::free(allocator, function.key.canonical_signature);
			function.key.canonical_signature = signature;
		}
		MitosDiagnostic[] validation = validate_program(&result.program, allocator);
		foreach (diagnostic : validation) loader.diagnostics.push(diagnostic);
		alloc::free(allocator, validation);
	}
	result.diagnostics = loader.diagnostics.to_array(allocator);
	return result;
}
