module mito;
import std::collections::list;
import std::io;
import std::io::file;

// ---- `mito bindgen <header.h> --library <lib> --as <EffectName> [-o <out.mito>]`
//
// Zero-dependency C header scanner that turns standard C function prototypes
// into formatted Mito `foreign library` declarations.

const String BINDGEN_USAGE = `usage: mito bindgen <header.h> --library <lib> --as <EffectName> [-o <out.mito>]

Scans C function prototypes in <header.h> and prints a Mito 'foreign library'
declaration mapping C scalar, string, and pointer types to Mito FFI boundary types.`;

fn bool is_ident_start(char c) @private => (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || c == '_';
fn bool is_ident_char(char c) @private => is_ident_start(c) || (c >= '0' && c <= '9');

// Strips C comments (/* ... */ and // ...) and preprocessor directives (#...\n).
fn String strip_c_header(Allocator allocator, String source) @private
{
	DString out;
	out.init(allocator);
	usz i = 0;
	bool line_start = true;
	// Every iteration advances `i` by at least 1, so the loop terminates.
	while (i < source.len)
	{
		char c = source[i];
		if (line_start && (c == ' ' || c == '\t' || c == '\r'))
		{
			i++;
			continue;
		}
		if (line_start && c == '#')
		{
			usz dir_start = i;
			while (i < source.len)
			{
				if (source[i] == '\\' && i + 1 < source.len && source[i + 1] == '\n')
				{
					i += 2;
					continue;
				}
				if (source[i] == '\n')
				{
					i++;
					break;
				}
				i++;
			}
			// Skip `#ifdef __cplusplus ... #endif` guards (so `extern "C" {` doesn't hide prototypes).
			String dir = source[dir_start:i - dir_start];
			if (dir.contains("__cplusplus"))
			{
				int depth = 1;
				while (i < source.len && depth > 0)
				{
					usz ls = i;
					while (i < source.len && source[i] != '\n') i++;
					if (i < source.len) i++;
					String ln = source[ls:i - ls].trim();
					if (ln.starts_with("#if"))
					{
						depth++;
					}
					else if (ln.starts_with("#endif"))
					{
						depth--;
					}
				}
			}
			out.append_char('\n');
			line_start = true;
			continue;
		}
		if (c == '/' && i + 1 < source.len && source[i + 1] == '/')
		{
			i += 2;
			while (i < source.len && source[i] != '\n') i++;
			continue;
		}
		if (c == '/' && i + 1 < source.len && source[i + 1] == '*')
		{
			i += 2;
			while (i + 1 < source.len && !(source[i] == '*' && source[i + 1] == '/')) i++;
			if (i + 1 < source.len) i += 2;
			out.append_char(' ');
			continue;
		}
		out.append_char(c);
		line_start = (c == '\n');
		i++;
	}
	return out.str_view();
}

// Normalizes whitespace in a C type slice and maps it to a Mito FFI boundary type name.
// Returns empty string if the type is unsupported (e.g. struct-by-value or variadic).
fn String map_c_type_to_mito(String raw, bool is_return) @private
{
	String trimmed = raw.trim();
	if (trimmed.len == 0) return "";
	if (trimmed == "...") return "";

	// Count pointer stars and collect non-qualifier tokens.
	uint stars = 0;
	List{String} tokens;
	tokens.init(tmem);
	usz i = 0;
	while (i < trimmed.len)
	{
		char c = trimmed[i];
		if (c == ' ' || c == '\t' || c == '\n' || c == '\r')
		{
			i++;
			continue;
		}
		if (c == '*')
		{
			stars++;
			i++;
			continue;
		}
		if (is_ident_start(c))
		{
			usz start = i;
			while (i < trimmed.len && is_ident_char(trimmed[i])) i++;
			String tok = trimmed[start:i - start];
			if (tok == "const" || tok == "volatile" || tok == "restrict" || tok == "__restrict"
				|| tok == "extern" || tok == "static" || tok == "inline" || tok == "__inline")
			{
				continue;
			}
			tokens.push(tok);
			continue;
		}
		// Array bracket parameter `T x[]` acts as pointer.
		if (c == '[')
		{
			stars++;
			while (i < trimmed.len && trimmed[i] != ']') i++;
			if (i < trimmed.len) i++;
			continue;
		}
		return "";
	}

	if (tokens.len() == 0) return "";
	DString joined;
	joined.init(tmem);
	foreach (idx, tok : tokens)
	{
		if (idx > 0) joined.append_char(' ');
		joined.append(tok);
	}
	String base = joined.str_view();

	if (stars == 1 && base == "char") return "CString";
	if (stars >= 1) return "ForeignHandle";

	switch (base)
	{
		case "void":               return is_return ? "Void" : "";
		case "int":
		case "signed":
		case "signed int":
		case "int32_t":            return "CInt";
		case "unsigned":
		case "unsigned int":
		case "uint32_t":           return "CUInt";
		case "long":
		case "long int":
		case "long long":
		case "long long int":
		case "int64_t":
		case "ssize_t":
		case "ptrdiff_t":          return "I64";
		case "size_t":
		case "uint64_t":
		case "unsigned long":
		case "unsigned long int":
		case "unsigned long long": return "CSize";
		case "double":             return "F64";
		case "float":              return "F32";
		case "bool":
		case "_Bool":              return "Bool";
		default:                   return "";
	}
}

fn String sanitize_mito_ident(Allocator allocator, String name, usz fallback_index) @private
{
	if (name.len == 0) return string::format(allocator, "arg%d", fallback_index);
	// Mito parameter names must start with a lowercase letter and avoid Mito keywords.
	DString out;
	out.init(allocator);
	if (name[0] >= 'A' && name[0] <= 'Z')
	{
		out.append_char(name[0] + ('a' - 'A'));
		out.append(name[1..]);
	}
	else if (name[0] == '_')
	{
		out.append("p");
		out.append(name);
	}
	else
	{
		out.append(name);
	}
	String res = out.str_view();
	switch (res)
	{
		case "type":
		case "enum":
		case "abstract":
		case "effect":
		case "end":
		case "match":
		case "when":
		case "do":
		case "of":
		case "is":
		case "as":
		case "and":
		case "or":
		case "not":
		case "mod":
		case "in":
		case "to":
		case "with":
		case "handle":
		case "return":
		case "import":
		case "module":
		case "export":
		case "matches":
			return string::format(allocator, "%sVal", res);
		default:
			return res;
	}
}

// Splits a single C parameter like `const char *path` or `double x` into `(type_part, param_name)`.
fn void split_c_param(String raw, String* type_out, String* name_out) @private
{
	String s = raw.trim();
	// Strip trailing array brackets if any (`int arr[]`).
	bool has_brackets = false;
	if (s.ends_with("]"))
	{
		sz open = -1;
		for (sz i = (sz)s.len - 1; i >= 0; i--)
		{
			if (s[i] == '[') { open = i; break; }
		}
		if (open >= 0)
		{
			s = s[:(usz)open].trim();
			has_brackets = true;
		}
	}
	// Find trailing identifier, if preceded by whitespace or '*'.
	usz end = s.len;
	usz start = end;
	while (start > 0 && is_ident_char(s[start - 1])) start--;
	if (start < end && start > 0 && is_ident_start(s[start]))
	{
		String candidate = s[start:end - start];
		String prefix = s[:start].trim();
		// Ensure `candidate` is not part of the type itself (`int`, `long`, `char`, `double`, `float`, `void`, `unsigned`, `signed`, `const`).
		bool is_type_word = candidate == "int" || candidate == "long" || candidate == "short" || candidate == "char"
			|| candidate == "double" || candidate == "float" || candidate == "void" || candidate == "unsigned"
			|| candidate == "signed" || candidate == "const" || candidate == "bool" || candidate == "_Bool"
			|| candidate == "size_t" || candidate == "int64_t" || candidate == "int32_t" || candidate == "uint32_t"
			|| candidate == "uint64_t";
		if (!is_type_word && prefix.len > 0)
		{
			*type_out = has_brackets ? string::tformat("%s *", prefix) : prefix;
			*name_out = candidate;
			return;
		}
	}
	*type_out = has_brackets ? string::tformat("%s *", s) : s;
	*name_out = "";
}

// Generates a formatted Mito `foreign library` block from C header source text.
fn String generate_bindings(Allocator allocator, String header_source, String library_name, String effect_name)
{
	DString out;
	out.init(allocator);
	@pool()
	{
		String cleaned = strip_c_header(tmem, header_source);
		out.appendf("export foreign library \"%s\" as %s:\n", library_name, effect_name);

		// Walk top-level statements separated by `;`, skipping `{ ... }` blocks.
		usz i = 0;
		usz stmt_start = 0;
		int brace_depth = 0;
		uint emitted = 0;
		while (i < cleaned.len)
		{
			char c = cleaned[i];
			if (c == '{')
			{
				brace_depth++;
				i++;
				continue;
			}
			if (c == '}')
			{
				if (brace_depth > 0) brace_depth--;
				i++;
				if (brace_depth == 0) stmt_start = i;
				continue;
			}
			if (c == ';' && brace_depth == 0)
			{
				String stmt = cleaned[stmt_start:i - stmt_start].trim();
				stmt_start = i + 1;
				i++;
				if (stmt.len == 0) continue;
				if (stmt.starts_with("typedef ") || stmt.starts_with("struct ") || stmt.starts_with("enum ") || stmt.starts_with("union "))
				{
					continue;
				}
				// Find outermost '(' and matching ')'.
				sz lparen = -1;
				sz rparen = -1;
				for (usz k = 0; k < stmt.len; k++)
				{
					if (stmt[k] == '(' && lparen < 0) lparen = (sz)k;
					if (stmt[k] == ')') rparen = (sz)k;
				}
				if (lparen <= 0 || rparen <= lparen) continue;
				String before = stmt[:(usz)lparen].trim();
				String params_str = stmt[(usz)lparen + 1:(usz)(rparen - lparen - 1)].trim();

				// Extract function name at the end of `before`.
				usz name_end = before.len;
				usz name_start = name_end;
				while (name_start > 0 && is_ident_char(before[name_start - 1])) name_start--;
				if (name_start == name_end || name_start == 0 || !is_ident_start(before[name_start])) continue;
				String c_name = before[name_start:name_end - name_start];
				String ret_raw = before[:name_start].trim();
				String mito_ret = map_c_type_to_mito(ret_raw, true);
				if (mito_ret.len == 0) continue;

				// Parse comma-separated parameters.
				List{String} param_names;
				List{String} param_types;
				param_names.init(tmem);
				param_types.init(tmem);
				bool ok = true;
				if (params_str.len > 0 && params_str != "void")
				{
					String[] parts = params_str.tsplit(",");
					foreach (pidx, part : parts)
					{
						String ptype_raw;
						String pname_raw;
						split_c_param(part, &ptype_raw, &pname_raw);
						String mito_ptype = map_c_type_to_mito(ptype_raw, false);
						if (mito_ptype.len == 0)
						{
							ok = false;
							break;
						}
						param_names.push(sanitize_mito_ident(tmem, pname_raw, (usz)pidx));
						param_types.push(mito_ptype);
					}
				}
				if (!ok) continue;

				String mito_op = sanitize_mito_ident(tmem, c_name, 0);
				out.appendf("  %s(", mito_op);
				for (sz pi = 0; pi < param_names.len(); pi++)
				{
					if (pi > 0) out.append(", ");
					out.appendf("%s of %s", param_names[pi], param_types[pi]);
				}
				out.append(")");
				if (mito_ret != "Void") out.appendf(" of %s", mito_ret);
				if (mito_op != c_name) out.appendf(" symbol \"%s\"", c_name);
				out.append("\n");
				emitted++;
				continue;
			}
			i++;
		}
		if (emitted == 0) out.append("  # no bindable C prototypes found\n");
		out.append("end\n");
	};
	return out.str_view();
}

fn int bindgen_command(String[] args)
{
	String header_path;
	String library_name;
	String effect_name;
	String output_path;
	for (usz at = 0; at < args.len; at++)
	{
		if (args[at] == "--library" && at + 1 < args.len)
		{
			library_name = args[++at];
		}
		else if (args[at] == "--as" && at + 1 < args.len)
		{
			effect_name = args[++at];
		}
		else if (args[at] == "-o" && at + 1 < args.len)
		{
			output_path = args[++at];
		}
		else if (header_path.len == 0 && !args[at].starts_with("-"))
		{
			header_path = args[at];
		}
		else
		{
			io::eprintn(BINDGEN_USAGE);
			return 2;
		}
	}
	if (header_path.len == 0 || library_name.len == 0 || effect_name.len == 0)
	{
		io::eprintn(BINDGEN_USAGE);
		return 2;
	}
	if (effect_name[0] < 'A' || effect_name[0] > 'Z')
	{
		io::eprintn("`--as` effect name must start with a capital letter, such as `Math` or `Sqlite`");
		return 2;
	}
	@pool()
	{
		char[]? bytes = file::load(tmem, header_path);
		if (catch problem = bytes)
		{
			io::eprintfn("%s: cannot read header (%s)", header_path, problem);
			return 2;
		}
		String generated = generate_bindings(tmem, (String)bytes, library_name, effect_name);
		if (output_path.len > 0)
		{
			if (catch problem = save_atomically(output_path, (char[])generated))
			{
				io::eprintfn("%s: cannot write bindings (%s)", output_path, problem);
				return 2;
			}
		}
		else
		{
			io::print(generated);
		}
	};
	return 0;
}
