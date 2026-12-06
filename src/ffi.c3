module mito;
import std::collections::list;
import std::io;
import libc;

// ---- Foreign Function Interface (FFI)
//
// Foreign libraries and host bindings are declared as first-class Mito effects:
//
//   foreign library "m" as Math:
//     cos(x of F64) of F64
//   end
//
//   foreign host Host:
//     greet(name of Text) of Text
//   end
//
// Unhandled calls reach `OutsideWorld` in source order (never from worker
// threads), where `ForeignWorld` dispatches them via MIR-compiled C-ABI
// trampolines (`csource/ffi_mir.c`, zero libffi dependency) or host callbacks.
// Any program can mock, trace or sandbox any foreign library in 3 lines with
// `handle ...: Math.cos(_): resume(1.0) end`.
//
// Boundary errors (missing library/symbol, integer range overflow, NUL byte in
// CString, closed/null handle, or `--no-ffi`) are answered with the prelude's
// `ForeignError.failed(operation, reason)` request, handled via `AnswerChecked`.
// Foreign handles are stored as generational `(id, gen)` pairs in Mito and
// live in `ForeignWorld.handles` — zero raw pointers ever enter the net or
// `.mitoimg` files, and live handles with a `closed by` symbol are cleaned up
// deterministically when `ForeignWorld.free()` runs.

const int MITO_ABI_VOID = 0;
const int MITO_ABI_I64  = 1;
const int MITO_ABI_I32  = 2;
const int MITO_ABI_U32  = 3;
const int MITO_ABI_U64  = 4;
const int MITO_ABI_F64  = 5;
const int MITO_ABI_F32  = 6;
const int MITO_ABI_PTR  = 7;

const usz FFI_MAX_C_ARGS = 16;
const usz FFI_MAX_CSTRING_RETURN = 16 * 1024 * 1024;

alias MitoFfiTrampoline = fn void(void* fn_ptr, ulong* args, ulong* ret);
alias MitoFfiCloseFn = fn void(void* ptr);

extern fn void* mito_ffi_compiler_create();
extern fn void mito_ffi_compiler_destroy(void* compiler);
extern fn ZString mito_ffi_compiler_message(void* compiler);
extern fn MitoFfiTrampoline mito_ffi_compile_trampoline(void* compiler, CInt ret_type, CInt arg_count, CInt* arg_types);
extern fn void* mito_ffi_open(ZString lib_name, char* err_buf, usz err_cap);
extern fn void mito_ffi_close(void* lib);
extern fn void* mito_ffi_sym(void* lib, ZString sym, char* err_buf, usz err_cap);
extern fn CInt mito_ffi_last_errno();
extern fn void mito_ffi_clear_errno();
extern fn usz mito_ffi_cstr_len(char* s, usz max_len);

enum FfiType : char
{
	VOID,
	I64,
	CINT,
	CUINT,
	CSIZE,
	F64,
	F32,
	BOOL,
	CSTRING,
	TEXT,
	SLICE_I64,
	SLICE_F64,
	HANDLE,
	ANY,
}

struct ForeignParam
{
	FfiType type;
	TypeIndex handle_type;
}

struct ForeignBinding
{
	uint operation;            // index in Program.operations (Request tag)
	String effect_name;
	String op_name;
	String library_name;       // empty when is_host == true
	String c_symbol;
	bool is_host;
	bool is_pure;
	bool closes_first_handle;  // true if param 0 is a HANDLE whose closer matches c_symbol
	String return_close_sym;   // C closer symbol for a HANDLE return value, or empty
	FfiType return_type;
	TypeIndex return_handle_type;
	ForeignParam[] params;
}

// Per-world host callback for `foreign host` operations.
alias MitoHostCallback = fn Term*(Program* program, Allocator allocator, Term*[] args, void* user_data, String* err_out);

// C-ABI host callback registered via `mito_register_host` (include/mito.h).
// Receives arguments as printed strings (or raw text) and returns a malloc'd C string
// (freed by Mito) or writes an error into `err_out`.
alias MitoCHostCallback = fn char*(CInt argc, ZString* argv, void* user_data, char* err_buf, usz err_cap);

struct LoadedLibrary
{
	String name;
	void* handle;
}

struct ResolvedSymbol
{
	String lib_name;
	String symbol;
	void* ptr;
}

struct CompiledTrampoline
{
	CInt ret_abi;
	CInt arg_count;
	CInt[FFI_MAX_C_ARGS] arg_abis;
	MitoFfiTrampoline code;
}

struct ForeignHandleSlot
{
	void* ptr;
	long generation;
	MitoFfiCloseFn close_fn;
	TypeIndex handle_type;
	bool alive;
}

struct HostCallbackEntry
{
	String effect_name;
	String op_name;
	MitoHostCallback callback;
	void* user_data;
}

struct GlobalCHostEntry
{
	String effect_name;
	String op_name;
	MitoCHostCallback callback;
	void* user_data;
}

List{GlobalCHostEntry} global_c_hosts;
bool global_c_hosts_initialized = false;

fn void register_global_c_host(String effect_name, String op_name, MitoCHostCallback callback, void* user_data)
{
	if (!global_c_hosts_initialized)
	{
		global_c_hosts.init(mem);
		global_c_hosts_initialized = true;
	}
	foreach (&entry : global_c_hosts)
	{
		if (entry.effect_name == effect_name && entry.op_name == op_name)
		{
			entry.callback = callback;
			entry.user_data = user_data;
			return;
		}
	}
	global_c_hosts.push({ effect_name.copy(mem), op_name.copy(mem), callback, user_data });
}

fn void unregister_global_c_host(String effect_name, String op_name)
{
	if (!global_c_hosts_initialized) return;
	for (sz i = global_c_hosts.len() - 1; i >= 0; i--)
	{
		if (global_c_hosts[i].effect_name == effect_name && global_c_hosts[i].op_name == op_name)
		{
			mem::free(global_c_hosts[i].effect_name.ptr);
			mem::free(global_c_hosts[i].op_name.ptr);
			global_c_hosts.remove_at(i);
		}
	}
	if (global_c_hosts.len() == 0)
	{
		global_c_hosts.free();
		global_c_hosts_initialized = false;
	}
}

struct ForeignWorld
{
	bool disabled;             // `--no-ffi` sandbox mode
	bool initialized;
	void* mir_compiler;
	List{LoadedLibrary} libraries;
	List{ResolvedSymbol} symbols;
	List{CompiledTrampoline} trampolines;
	List{ForeignHandleSlot} handles;
	List{HostCallbackEntry} hosts;
}

fn void ForeignWorld.ensure_init(&self)
{
	if (self.initialized) return;
	self.libraries.init(mem);
	self.symbols.init(mem);
	self.trampolines.init(mem);
	self.handles.init(mem);
	self.hosts.init(mem);
	self.initialized = true;
}

fn void ForeignWorld.register_host(&self, String effect_name, String op_name, MitoHostCallback callback, void* user_data = null)
{
	self.ensure_init();
	foreach (&entry : self.hosts)
	{
		if (entry.effect_name == effect_name && entry.op_name == op_name)
		{
			entry.callback = callback;
			entry.user_data = user_data;
			return;
		}
	}
	self.hosts.push({ effect_name.copy(mem), op_name.copy(mem), callback, user_data });
}

fn void ForeignWorld.free(&self)
{
	if (!self.initialized) return;
	// Deterministically close all live foreign handles with a registered closer.
	foreach (&slot : self.handles)
	{
		if (slot.alive && slot.ptr != null && slot.close_fn != null)
		{
			slot.alive = false;
			slot.close_fn(slot.ptr);
			slot.ptr = null;
		}
	}
	self.handles.free();
	if (self.mir_compiler != null)
	{
		mito_ffi_compiler_destroy(self.mir_compiler);
		self.mir_compiler = null;
	}
	foreach (lib : self.libraries)
	{
		if (lib.name.len > 0 && lib.name != "self" && lib.handle != null)
		{
			mito_ffi_close(lib.handle);
		}
		mem::free(lib.name.ptr);
	}
	self.libraries.free();
	foreach (sym : self.symbols)
	{
		mem::free(sym.lib_name.ptr);
		mem::free(sym.symbol.ptr);
	}
	self.symbols.free();
	self.trampolines.free();
	foreach (host : self.hosts)
	{
		mem::free(host.effect_name.ptr);
		mem::free(host.op_name.ptr);
	}
	self.hosts.free();
	self.initialized = false;
}

fn void* ForeignWorld.open_library(&self, String lib_name, String* err_out)
{
	self.ensure_init();
	foreach (lib : self.libraries)
	{
		if (lib.name == lib_name) return lib.handle;
	}
	char[256] err_buf;
	void* handle = mito_ffi_open(lib_name.zstr_tcopy(), &err_buf[0], err_buf.len);
	if (handle == null)
	{
		ZString msg = (ZString)&err_buf[0];
		*err_out = string::tformat("cannot load library `%s`: %s", lib_name, msg.str_view());
		return null;
	}
	self.libraries.push({ lib_name.copy(mem), handle });
	return handle;
}

fn void* ForeignWorld.resolve_symbol(&self, String lib_name, String sym_name, String* err_out)
{
	self.ensure_init();
	foreach (sym : self.symbols)
	{
		if (sym.lib_name == lib_name && sym.symbol == sym_name) return sym.ptr;
	}
	void* lib = self.open_library(lib_name, err_out);
	if (lib == null) return null;
	char[256] err_buf;
	void* ptr = mito_ffi_sym(lib, sym_name.zstr_tcopy(), &err_buf[0], err_buf.len);
	if (ptr == null)
	{
		ZString msg = (ZString)&err_buf[0];
		*err_out = string::tformat("cannot resolve symbol `%s` in `%s`: %s", sym_name, lib_name, msg.str_view());
		return null;
	}
	self.symbols.push({ lib_name.copy(mem), sym_name.copy(mem), ptr });
	return ptr;
}

fn MitoFfiTrampoline ForeignWorld.get_trampoline(&self, CInt ret_abi, CInt arg_count, CInt* arg_abis, String* err_out)
{
	self.ensure_init();
	foreach (&entry : self.trampolines)
	{
		if (entry.ret_abi != ret_abi || entry.arg_count != arg_count) continue;
		bool same = true;
		for (CInt i = 0; i < arg_count; i++)
		{
			if (entry.arg_abis[i] != arg_abis[i])
			{
				same = false;
				break;
			}
		}
		if (same) return entry.code;
	}
	if (self.mir_compiler == null)
	{
		self.mir_compiler = mito_ffi_compiler_create();
		if (self.mir_compiler == null)
		{
			*err_out = "failed to initialize MIR FFI trampoline compiler";
			return null;
		}
	}
	MitoFfiTrampoline code = mito_ffi_compile_trampoline(self.mir_compiler, ret_abi, arg_count, arg_abis);
	if (code == null)
	{
		*err_out = string::tformat("failed to compile FFI trampoline: %s", mito_ffi_compiler_message(self.mir_compiler).str_view());
		return null;
	}
	CompiledTrampoline record = { .ret_abi = ret_abi, .arg_count = arg_count, .code = code };
	for (CInt i = 0; i < arg_count; i++) record.arg_abis[i] = arg_abis[i];
	self.trampolines.push(record);
	return code;
}

fn Term* ForeignWorld.alloc_handle(&self, TypeIndex handle_type, void* ptr, MitoFfiCloseFn close_fn)
{
	self.ensure_init();
	for (sz i = 0; i < self.handles.len(); i++)
	{
		if (!self.handles[i].alive)
		{
			self.handles[i].ptr = ptr;
			self.handles[i].generation++;
			self.handles[i].close_fn = close_fn;
			self.handles[i].handle_type = handle_type;
			self.handles[i].alive = true;
			return constructor_term(tmem, handle_type, 0, terms_in_tmem({
				number_term(tmem, (long)i),
				number_term(tmem, self.handles[i].generation),
			}));
		}
	}
	long id = (long)self.handles.len();
	long gen = 1;
	self.handles.push({ ptr, gen, close_fn, handle_type, true });
	return constructor_term(tmem, handle_type, 0, terms_in_tmem({
		number_term(tmem, id),
		number_term(tmem, gen),
	}));
}

fn bool ForeignWorld.lookup_handle(&self, Term* term, TypeIndex expected_type, bool close_slot, void** ptr_out, String* err_out)
{
	if (!term || term.kind != CONSTRUCTOR || term.tag != 0 || term.fields.len != 2
		|| term.fields[0].kind != NUMBER || term.fields[1].kind != NUMBER)
	{
		*err_out = "expected a foreign handle value";
		return false;
	}
	if (expected_type != 0 && term.type != expected_type)
	{
		*err_out = "foreign handle has the wrong handle type";
		return false;
	}
	long id = term.fields[0].number;
	long gen = term.fields[1].number;
	if (!self.initialized || id < 0 || (sz)id >= self.handles.len())
	{
		*err_out = "unknown foreign handle";
		return false;
	}
	ForeignHandleSlot* slot = &self.handles[(usz)id];
	if (!slot.alive || slot.generation != gen)
	{
		*err_out = "foreign handle was already closed";
		return false;
	}
	*ptr_out = slot.ptr;
	if (close_slot)
	{
		slot.alive = false;
		slot.generation++;
		slot.ptr = null;
		slot.close_fn = null;
	}
	return true;
}

// ---- Translator support for `foreign library` and `foreign host`

struct DeclaredHandle @private
{
	String name;
	TypeIndex type;
	String close_sym;
}

fn bool resolve_ffi_type(String name, DeclaredHandle[] handles, TypeIndex foreign_handle_type, FfiType* out_type,
	TypeIndex* out_handle_type, String* out_close_sym) @private
{
	*out_handle_type = 0;
	*out_close_sym = "";
	switch (name)
	{
		case "Void":      *out_type = VOID; return true;
		case "I64":       *out_type = I64; return true;
		case "CInt":      *out_type = CINT; return true;
		case "CUInt":     *out_type = CUINT; return true;
		case "CSize":     *out_type = CSIZE; return true;
		case "F64":       *out_type = F64; return true;
		case "F32":       *out_type = F32; return true;
		case "Bool":      *out_type = BOOL; return true;
		case "CString":   *out_type = CSTRING; return true;
		case "Text":      *out_type = TEXT; return true;
		case "SliceI64":  *out_type = SLICE_I64; return true;
		case "SliceF64":  *out_type = SLICE_F64; return true;
		case "Any":       *out_type = ANY; return true;
		case "ForeignHandle":
			*out_type = HANDLE;
			*out_handle_type = foreign_handle_type;
			return true;
		default:
			foreach (h : handles)
			{
				if (h.name == name)
				{
					*out_type = HANDLE;
					*out_handle_type = h.type;
					*out_close_sym = h.close_sym;
					return true;
				}
			}
			return false;
	}
}

fn void? Translator.declare_foreign(&self, uint declaration, uint this_module)
{
	self.check_new_type_name(declaration, this_module)!;
	foreach (effect : self.program.effects)
	{
		if (effect.name != self.name(declaration) || (effect.declared_in != this_module && effect.declared_in != EVERY_MODULE)) continue;
		self.fail(declaration, string::tformat("the effect `%s` is already defined", effect.name))!;
	}
	SyntaxNode* decl_node = self.tree.node(declaration);
	bool is_host = (decl_node.number & 1) != 0;
	bool block_pure = (decl_node.number & 2) != 0;
	bool exported = decl_node.exported;
	String effect_name = self.name(declaration).copy(self.allocator);
	uint[] children = self.tree.children_of(declaration);
	usz cursor = 0;
	String library_name = "";
	if (!is_host)
	{
		library_name = unescape_text(self.name(children[0])).copy(self.allocator);
		cursor = 1;
	}

	// Look up prelude's ForeignHandle type if present.
	TypeIndex foreign_handle_type = 0;
	for (sz ti = 0; ti < self.program.definitions.types.len(); ti++)
	{
		if (self.program.type_name((TypeIndex)ti) == "ForeignHandle")
		{
			foreign_handle_type = (TypeIndex)ti;
			break;
		}
	}

	// Pass 1: declare any `handle TypeName [closed by sym]` concrete types.
	List{DeclaredHandle} handles;
	handles.init(self.allocator);
	uint op_count = 0;
	for (usz ci = cursor; ci < children.len; ci++)
	{
		uint child = children[ci];
		if (self.kind(child) == FOREIGN_HANDLE)
		{
			self.check_new_type_name(child, this_module)!;
			if (self.program.definitions.types.len() > ushort::max)
			{
				self.fail(child, "a program has at most 65536 types")!;
			}
			String hname = self.name(child).copy(self.allocator);
			TypeIndex htype = self.program.definitions.add_type(hname, 1, ANY_TYPE, 0);
			self.program.type_owners.push({ this_module, exported });
			String[] hfields = alloc::new_array(self.allocator, String, 2);
			hfields[0] = "handleId";
			hfields[1] = "handleGen";
			self.program.constructors.push({ hname, htype, 0, 2, this_module, exported, hfields, {}, {}, {} });
			String closer = "";
			uint[] hchildren = self.tree.children_of(child);
			if (hchildren.len > 0) closer = self.name(hchildren[0]).copy(self.allocator);
			handles.push({ hname, htype, closer });
		}
		else if (self.kind(child) == FOREIGN_OPERATION)
		{
			op_count++;
		}
	}

	if (self.program.operations.len() + op_count > ushort::max)
	{
		self.fail(declaration, "a program has at most 65535 operations")!;
	}
	uint effect_index = (uint)self.program.effects.len();
	uint first_op = (uint)self.program.operations.len();
	self.program.effects.push({ effect_name, this_module, exported, first_op, op_count });

	// Pass 2: declare each foreign operation and record its ForeignBinding.
	List{String} seen_ops;
	seen_ops.init(tmem);
	for (usz ci = cursor; ci < children.len; ci++)
	{
		uint child = children[ci];
		if (self.kind(child) != FOREIGN_OPERATION) continue;
		String op_name = self.name(child).copy(self.allocator);
		foreach (earlier : seen_ops)
		{
			if (earlier == op_name)
			{
				self.fail(child, string::tformat("the operation `%s` is already in `%s`", op_name, effect_name))!;
			}
		}
		seen_ops.push(op_name);

		uint[] op_children = self.tree.children_of(child);
		usz param_count = 0;
		while (param_count < op_children.len && (self.kind(op_children[param_count]) == NAME_PATTERN || self.kind(op_children[param_count]) == WILDCARD))
		{
			param_count++;
		}
		String[] fields = alloc::new_array(self.allocator, String, (sz)param_count);
		ForeignParam[] params = alloc::new_array(self.allocator, ForeignParam, (sz)param_count);
		usz c_arg_slots = 0;
		String first_handle_close_sym = "";
		for (usz pi = 0; pi < param_count; pi++)
		{
			uint pnode = op_children[pi];
			fields[pi] = self.kind(pnode) == NAME_PATTERN ? self.name(pnode).copy(self.allocator) : "_";
			uint[] pchildren = self.tree.children_of(pnode);
			if (pchildren.len == 0)
			{
				if (is_host)
				{
					params[pi] = { ANY, 0 };
				}
				else
				{
					self.fail(pnode, "a foreign library parameter needs a boundary type, such as `x of F64`")!;
				}
			}
			else
			{
				uint type_node = pchildren[0];
				FfiType ftype;
				TypeIndex htype;
				String close_sym;
				if (!resolve_ffi_type(self.name(type_node), handles.array_view(), foreign_handle_type, &ftype, &htype, &close_sym))
				{
					self.fail(type_node, string::tformat("unknown foreign boundary type `%s`", self.name(type_node)))!;
				}
				if (!is_host && ftype == ANY)
				{
					self.fail(type_node, "`Any` is only supported in `foreign host` declarations")!;
				}
				params[pi] = { ftype, htype };
				if (pi == 0 && ftype == HANDLE) first_handle_close_sym = close_sym;
				c_arg_slots += (ftype == SLICE_I64 || ftype == SLICE_F64) ? 2 : 1;
			}
		}
		if (!is_host && c_arg_slots > FFI_MAX_C_ARGS)
		{
			self.fail(child, string::tformat("foreign C calls support at most %d ABI arguments", FFI_MAX_C_ARGS))!;
		}

		FfiType ret_type = is_host ? ANY : VOID;
		TypeIndex ret_handle_type = 0;
		String ret_close_sym = "";
		String c_symbol = op_name;
		for (usz oi = param_count; oi < op_children.len; oi++)
		{
			uint sub = op_children[oi];
			if (self.kind(sub) == RESULT_TYPE)
			{
				if (!resolve_ffi_type(self.name(sub), handles.array_view(), foreign_handle_type, &ret_type, &ret_handle_type, &ret_close_sym))
				{
					self.fail(sub, string::tformat("unknown foreign return type `%s`", self.name(sub)))!;
				}
				if (ret_type == SLICE_I64 || ret_type == SLICE_F64)
				{
					self.fail(sub, "foreign functions cannot return a Slice directly; return a handle or scalar")!;
				}
			}
			else if (self.kind(sub) == TEXT_LITERAL)
			{
				c_symbol = unescape_text(self.name(sub)).copy(self.allocator);
			}
		}

		uint op_index = (uint)self.program.operations.len();
		self.program.operations.push({ op_name, effect_index, (uint)param_count, fields });
		bool is_pure = block_pure || (self.tree.node(child).number != 0);
		bool closes_first = !is_host && first_handle_close_sym.len > 0 && first_handle_close_sym == c_symbol;
		self.program.foreign_bindings.push({
			.operation = op_index,
			.effect_name = effect_name,
			.op_name = op_name,
			.library_name = library_name,
			.c_symbol = c_symbol,
			.is_host = is_host,
			.is_pure = is_pure,
			.closes_first_handle = closes_first,
			.return_close_sym = ret_close_sym,
			.return_type = ret_type,
			.return_handle_type = ret_handle_type,
			.params = params,
		});
	}
}

fn ForeignBinding* Program.find_foreign_binding(&self, uint operation)
{
	foreach (&binding : self.foreign_bindings)
	{
		if (binding.operation == operation) return binding;
	}
	return null;
}

// ---- Runtime execution in OutsideWorld

fn CInt ffi_type_to_c_abi(FfiType t) @private
{
	switch (t)
	{
		case VOID:      return MITO_ABI_VOID;
		case I64:       return MITO_ABI_I64;
		case CINT:      return MITO_ABI_I32;
		case CUINT:     return MITO_ABI_U32;
		case CSIZE:     return MITO_ABI_U64;
		case F64:       return MITO_ABI_F64;
		case F32:       return MITO_ABI_F32;
		case BOOL:      return MITO_ABI_I32;
		case CSTRING:
		case TEXT:
		case HANDLE:    return MITO_ABI_PTR;
		default:        return MITO_ABI_I64;
	}
}

fn Term* Program.foreign_failure(&self, ForeignBinding* binding, OutsideWorld* world, String reason)
{
	String full_op = string::tformat("%s.%s", binding.effect_name, binding.op_name);
	if (self.outside.foreign_failed != NO_OPERATION)
	{
		return self.file_failure(self.outside.foreign_failed, text_term(tmem, full_op), reason);
	}
	world.stop_with(string::tformat("%s: %s", full_op, reason));
	return null;
}

fn bool Program.perform_foreign(&self, ForeignBinding* binding, Term* request, OutsideWorld* world, Term** answer_out)
{
	if (world.foreign.disabled)
	{
		*answer_out = self.foreign_failure(binding, world, "foreign calls are disabled (--no-ffi)");
		return *answer_out != null;
	}
	if (request.fields.len != binding.params.len)
	{
		*answer_out = self.foreign_failure(binding, world, "argument count mismatch");
		return *answer_out != null;
	}
	if (binding.is_host)
	{
		return self.perform_foreign_host(binding, request.fields, world, answer_out);
	}
	return self.perform_foreign_c(binding, request.fields, world, answer_out);
}

fn bool Program.perform_foreign_host(&self, ForeignBinding* binding, Term*[] args, OutsideWorld* world, Term** answer_out)
{
	// 1. Check per-world C3 host callbacks.
	if (world.foreign.initialized)
	{
		foreach (entry : world.foreign.hosts)
		{
			if (entry.effect_name == binding.effect_name && entry.op_name == binding.op_name && entry.callback != null)
			{
				String err = "";
				Term* res = entry.callback(self, tmem, args, entry.user_data, &err);
				if (err.len > 0 || res == null)
				{
					*answer_out = self.foreign_failure(binding, world, err.len > 0 ? err : "host callback failed");
					return *answer_out != null;
				}
				*answer_out = res;
				return true;
			}
		}
	}
	// 2. Check global C-ABI host callbacks (registered via `mito_register_host`).
	if (global_c_hosts_initialized)
	{
		foreach (entry : global_c_hosts)
		{
			if (entry.effect_name == binding.effect_name && entry.op_name == binding.op_name && entry.callback != null)
			{
				ZString[] c_argv = mem::temp_array(ZString, args.len);
				foreach (i, arg : args)
				{
					DString printed;
					printed.init(tmem);
					if (!self.print_result(&printed, arg, true)) printed.append(arg.to_string(tmem));
					c_argv[i] = printed.str_view().zstr_tcopy();
				}
				char[256] err_buf;
				err_buf[0] = 0;
				char* raw_ret = entry.callback((CInt)args.len, c_argv.len > 0 ? c_argv.ptr : null, entry.user_data, &err_buf[0], err_buf.len);
				if (err_buf[0] != 0)
				{
					if (raw_ret != null) libc::free(raw_ret);
					*answer_out = self.foreign_failure(binding, world, ((ZString)&err_buf[0]).str_view());
					return *answer_out != null;
				}
				if (raw_ret == null)
				{
					*answer_out = number_term(tmem, 0);
					return true;
				}
				defer libc::free(raw_ret);
				String ret_str = ((ZString)raw_ret).str_view();
				switch (binding.return_type)
				{
					case I64:
					case CINT:
					case CUINT:
					case CSIZE:
						long? n = ret_str.to_long();
						if (catch n)
						{
							*answer_out = self.foreign_failure(binding, world, "host callback did not return an integer");
							return *answer_out != null;
						}
						*answer_out = number_term(tmem, n);
					case F64:
					case F32:
						double? d = ret_str.to_double();
						if (catch d)
						{
							*answer_out = self.foreign_failure(binding, world, "host callback did not return a number");
							return *answer_out != null;
						}
						*answer_out = f64_term(tmem, d);
					case BOOL:
						bool b = ret_str == "True" || ret_str == "true" || ret_str == "1";
						*answer_out = constructor_term(tmem, BOOL_TYPE, b ? TRUE_TAG : FALSE_TAG, {});
					case VOID:
						*answer_out = number_term(tmem, 0);
					default:
						*answer_out = text_term(tmem, ret_str.copy(tmem));
				}
				return true;
			}
		}
	}
	*answer_out = self.foreign_failure(binding, world, "no host callback is registered for this operation");
	return *answer_out != null;
}

fn bool Program.perform_foreign_c(&self, ForeignBinding* binding, Term*[] args, OutsideWorld* world, Term** answer_out)
{
	String err = "";
	void* fn_ptr = world.foreign.resolve_symbol(binding.library_name, binding.c_symbol, &err);
	if (fn_ptr == null)
	{
		*answer_out = self.foreign_failure(binding, world, err);
		return *answer_out != null;
	}

	CInt[FFI_MAX_C_ARGS] c_abis;
	ulong[FFI_MAX_C_ARGS] c_args;
	CInt c_argc = 0;
	static long empty_slice_anchor = 0;

	for (usz i = 0; i < binding.params.len; i++)
	{
		ForeignParam p = binding.params[i];
		Term* arg = args[i];
		switch (p.type)
		{
			case I64:
				if (arg.kind != NUMBER)
				{
					*answer_out = self.foreign_failure(binding, world, string::tformat("argument %d must be I64", i + 1));
					return *answer_out != null;
				}
				c_abis[c_argc] = MITO_ABI_I64;
				c_args[c_argc++] = (ulong)arg.number;
			case CINT:
				if (arg.kind != NUMBER || arg.number < (long)int::min || arg.number > (long)int::max)
				{
					*answer_out = self.foreign_failure(binding, world, string::tformat("argument %d out of CInt range", i + 1));
					return *answer_out != null;
				}
				c_abis[c_argc] = MITO_ABI_I32;
				c_args[c_argc++] = (ulong)(long)(int)arg.number;
			case CUINT:
				if (arg.kind != NUMBER || arg.number < 0 || arg.number > (long)uint::max)
				{
					*answer_out = self.foreign_failure(binding, world, string::tformat("argument %d out of CUInt range", i + 1));
					return *answer_out != null;
				}
				c_abis[c_argc] = MITO_ABI_U32;
				c_args[c_argc++] = (ulong)(uint)arg.number;
			case CSIZE:
				if (arg.kind != NUMBER || arg.number < 0)
				{
					*answer_out = self.foreign_failure(binding, world, string::tformat("argument %d must be a non-negative CSize", i + 1));
					return *answer_out != null;
				}
				c_abis[c_argc] = MITO_ABI_U64;
				c_args[c_argc++] = (ulong)arg.number;
			case F64:
				if (arg.kind != F64)
				{
					*answer_out = self.foreign_failure(binding, world, string::tformat("argument %d must be F64", i + 1));
					return *answer_out != null;
				}
				c_abis[c_argc] = MITO_ABI_F64;
				c_args[c_argc++] = bitcast(arg.f64_number, ulong);
			case F32:
				if (arg.kind != F64)
				{
					*answer_out = self.foreign_failure(binding, world, string::tformat("argument %d must be F64 for F32 conversion", i + 1));
					return *answer_out != null;
				}
				float fv = (float)arg.f64_number;
				c_abis[c_argc] = MITO_ABI_F32;
				c_args[c_argc++] = (ulong)bitcast(fv, uint);
			case BOOL:
				if (arg.kind != CONSTRUCTOR || arg.type != BOOL_TYPE)
				{
					*answer_out = self.foreign_failure(binding, world, string::tformat("argument %d must be Bool", i + 1));
					return *answer_out != null;
				}
				c_abis[c_argc] = MITO_ABI_I32;
				c_args[c_argc++] = arg.tag == TRUE_TAG ? 1 : 0;
			case CSTRING:
			case TEXT:
				if (arg.kind != TEXT)
				{
					*answer_out = self.foreign_failure(binding, world, string::tformat("argument %d must be Text for CString", i + 1));
					return *answer_out != null;
				}
				// Reject embedded NUL bytes so C functions never silently truncate strings.
				foreach (ch : arg.text)
				{
					if (ch == 0)
					{
						*answer_out = self.foreign_failure(binding, world, string::tformat("argument %d contains an embedded NUL byte", i + 1));
						return *answer_out != null;
					}
				}
				ZString z = arg.text.zstr_tcopy();
				c_abis[c_argc] = MITO_ABI_PTR;
				c_args[c_argc++] = (ulong)(uptr)z;
			case SLICE_I64:
				if (arg.kind != ARRAY)
				{
					*answer_out = self.foreign_failure(binding, world, string::tformat("argument %d must be an Array for SliceI64", i + 1));
					return *answer_out != null;
				}
				long* ptr = &empty_slice_anchor;
				if (arg.elements.len > 0)
				{
					long[] buf = mem::temp_array(long, arg.elements.len);
					for (usz k = 0; k < arg.elements.len; k++)
					{
						if (arg.elements[k].kind != NUMBER)
						{
							*answer_out = self.foreign_failure(binding, world, string::tformat("SliceI64 element %d is not I64", k));
							return *answer_out != null;
						}
						buf[k] = arg.elements[k].number;
					}
					ptr = buf.ptr;
				}
				c_abis[c_argc] = MITO_ABI_PTR;
				c_args[c_argc++] = (ulong)(uptr)ptr;
				c_abis[c_argc] = MITO_ABI_U64;
				c_args[c_argc++] = (ulong)arg.elements.len;
			case SLICE_F64:
				if (arg.kind != ARRAY)
				{
					*answer_out = self.foreign_failure(binding, world, string::tformat("argument %d must be an Array for SliceF64", i + 1));
					return *answer_out != null;
				}
				double* fptr = (double*)&empty_slice_anchor;
				if (arg.elements.len > 0)
				{
					double[] buf = mem::temp_array(double, arg.elements.len);
					for (usz k = 0; k < arg.elements.len; k++)
					{
						if (arg.elements[k].kind != F64)
						{
							*answer_out = self.foreign_failure(binding, world, string::tformat("SliceF64 element %d is not F64", k));
							return *answer_out != null;
						}
						buf[k] = arg.elements[k].f64_number;
					}
					fptr = buf.ptr;
				}
				c_abis[c_argc] = MITO_ABI_PTR;
				c_args[c_argc++] = (ulong)(uptr)fptr;
				c_abis[c_argc] = MITO_ABI_U64;
				c_args[c_argc++] = (ulong)arg.elements.len;
			case HANDLE:
				void* raw_handle = null;
				bool should_close = (i == 0 && binding.closes_first_handle);
				if (!world.foreign.lookup_handle(arg, p.handle_type, should_close, &raw_handle, &err))
				{
					*answer_out = self.foreign_failure(binding, world, err);
					return *answer_out != null;
				}
				c_abis[c_argc] = MITO_ABI_PTR;
				c_args[c_argc++] = (ulong)(uptr)raw_handle;
			default:
				*answer_out = self.foreign_failure(binding, world, "unsupported foreign parameter type");
				return *answer_out != null;
		}
	}

	CInt ret_abi = ffi_type_to_c_abi(binding.return_type);
	MitoFfiTrampoline trampoline = world.foreign.get_trampoline(ret_abi, c_argc, &c_abis[0], &err);
	if (trampoline == null)
	{
		*answer_out = self.foreign_failure(binding, world, err);
		return *answer_out != null;
	}

	// Pre-resolve the handle closer (if any) before invoking the C call.
	MitoFfiCloseFn close_fn = null;
	if (binding.return_type == HANDLE && binding.return_close_sym.len > 0)
	{
		void* close_ptr = world.foreign.resolve_symbol(binding.library_name, binding.return_close_sym, &err);
		if (close_ptr == null)
		{
			*answer_out = self.foreign_failure(binding, world, err);
			return *answer_out != null;
		}
		close_fn = (MitoFfiCloseFn)close_ptr;
	}

	mito_ffi_clear_errno();
	ulong raw_ret = 0;
	trampoline(fn_ptr, &c_args[0], &raw_ret);

	switch (binding.return_type)
	{
		case VOID:
			*answer_out = number_term(tmem, 0);
		case I64:
		case CINT:
			*answer_out = number_term(tmem, (long)raw_ret);
		case CUINT:
		case CSIZE:
			if (raw_ret > (ulong)long::max)
			{
				*answer_out = self.foreign_failure(binding, world, "unsigned return value exceeds I64::max");
				return *answer_out != null;
			}
			*answer_out = number_term(tmem, (long)raw_ret);
		case F64:
		case F32:
			*answer_out = f64_term(tmem, bitcast(raw_ret, double));
		case BOOL:
			*answer_out = constructor_term(tmem, BOOL_TYPE, raw_ret != 0 ? TRUE_TAG : FALSE_TAG, {});
		case CSTRING:
		case TEXT:
			char* cstr = (char*)(uptr)raw_ret;
			if (cstr == null)
			{
				*answer_out = self.foreign_failure(binding, world, "foreign call returned a null CString");
				return *answer_out != null;
			}
			usz slen = mito_ffi_cstr_len(cstr, FFI_MAX_CSTRING_RETURN);
			String copied = ((String)cstr[:slen]).copy(tmem);
			*answer_out = text_term(tmem, copied);
		case HANDLE:
			void* ptr = (void*)(uptr)raw_ret;
			if (ptr == null)
			{
				*answer_out = self.foreign_failure(binding, world, "foreign call returned a null handle");
				return *answer_out != null;
			}
			TypeIndex htype = binding.return_handle_type;
			if (htype == 0) htype = self.outside.foreign_handle_type;
			*answer_out = world.foreign.alloc_handle(htype, ptr, close_fn);
		default:
			*answer_out = number_term(tmem, 0);
	}
	return true;
}
