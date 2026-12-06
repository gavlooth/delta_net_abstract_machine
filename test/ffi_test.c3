module mito;
import std::io;
import std::io::file;
import libc;

// Runs `source` through `reduce_with_the_outside_world` (optionally with `agents > 1`,
// `no_ffi`, or a custom host callback registered) and returns the printed result.
fn String run_ffi_program(Allocator allocator, String source, uint agents = 1, bool no_ffi = false,
	String host_eff = "", String host_op = "", MitoHostCallback host_cb = null, void* host_ud = null) @private
{
	Program program;
	if (catch program.translate(allocator, source))
	{
		unreachable("translate failed: %s", program.error.describe(allocator));
	}
	defer program.free();
	Term* main_call = program.call_without_arguments(allocator, "main");
	assert(main_call != null, "missing main()");
	Net net;
	net.init();
	defer net.free();
	net.definitions = &program.definitions;
	encode(&net, main_call);

	DString sink;
	sink.init(allocator);
	OutsideWorld world = { .output = &sink, .input = io::stdin() };
	world.foreign.disabled = no_ffi;
	if (host_cb != null) world.foreign.register_host(host_eff, host_op, host_cb, host_ud);
	defer world.free();

	Jit jit;
	bool use_jit = jit.init(2000, agents > 1);
	defer if (use_jit) jit.free();

	Reduction r;
	if (agents > 1)
	{
		Workers workers;
		workers.init(agents);
		defer workers.free();
		r = program.reduce_with_the_outside_world(&net, &world, 10_000_000, DEFAULT_MAX_CELLS, use_jit ? &jit : null, &workers);
	}
	else
	{
		r = program.reduce_with_the_outside_world(&net, &world, 10_000_000, DEFAULT_MAX_CELLS, use_jit ? &jit : null);
	}
	assert(world.stopped.len() == 0, "world stopped unexpectedly: %s", world.stopped.str_view());
	assert(r.outcome == NORMAL_FORM, "expected NORMAL_FORM, got %s", r.outcome);
	Term* result = readback(allocator, &net);
	assert(result != null, "readback failed");
	DString printed;
	printed.init(allocator);
	assert(program.print_result(&printed, result, true), "result is not a value");
	return printed.str_view();
}

fn void ffi_calls_libm_and_libc() @test
{
	@pool()
	{
		String source = `
foreign pure library "m" as Math:
  cos(x of F64) of F64
  pow(x of F64, y of F64) of F64
  sqrt(x of F64) of F64
end

foreign library "c" as Sys:
  abs(x of CInt) of CInt
  strlen(s of CString) of CSize
  getpid() of CInt
end

main():
  c := Math.cos(0.0)
  p := Math.pow(2.0, 10.0)
  s := Math.sqrt(81.0)
  a := Sys.abs(-42)
  n := Sys.strlen("hello mito")
  pidOk := Sys.getpid() > 0
  (c, p, s, a, n, pidOk)
end
`;
		String single = run_ffi_program(tmem, source, 1);
		assert(single == "(1.0, 1024.0, 9.0, 42, 10, True)", "unexpected FFI result: %s", single);

		// Multi-agent execution must produce the exact same result in source order.
		String parallel = run_ffi_program(tmem, source, 2);
		assert(parallel == single, "parallel FFI diverged: %s vs %s", parallel, single);

		// Image round-trip (.mitoimg) must preserve foreign bindings and execute them cleanly.
		String img_path = "build/test-images/ffi_math.mitoimg";
		(void)file::delete(img_path);
		Program built;
		built.translate(tmem, source)!!;
		defer built.free();
		built.write_program_image(img_path)!!;
		defer (void)file::delete(img_path);

		Program loaded;
		loaded.init(tmem);
		defer loaded.free();
		Net net;
		load_program_image(&loaded, &net, img_path)!!;
		defer net.free();
		DString sink;
		sink.init(tmem);
		OutsideWorld world = { .output = &sink, .input = io::stdin() };
		defer world.free();
		Reduction r = loaded.reduce_with_the_outside_world(&net, &world, 10_000_000, DEFAULT_MAX_CELLS);
		assert(r.outcome == NORMAL_FORM, "image FFI did not reach NORMAL_FORM");
		Term* res = readback(tmem, &net);
		DString printed;
		printed.init(tmem);
		assert(loaded.print_result(&printed, res, true), "image FFI result is not a value");
		assert(printed.str_view() == single, "image FFI diverged: %s", printed.str_view());
	};
}

fn void ffi_slices_and_all_abi_types() @test
{
	@pool()
	{
		String source = `
foreign library "self" as Native:
  sumI64(xs of SliceI64) of I64 symbol "mito_ffi_test_sum_i64"
  dotF64(a of SliceF64, b of SliceF64) of F64 symbol "mito_ffi_test_dot_f64"
  addF32(a of F32, b of F32) of F32 symbol "mito_ffi_test_add_f32"
  addU32(a of CUInt, b of CUInt) of CUInt symbol "mito_ffi_test_add_u32"
  negBool(b of Bool) of Bool symbol "mito_ffi_test_neg_bool"
end

main():
  s := Native.sumI64(Array(10 20 30 40))
  d := Native.dotF64(Array(1.5 2.0 3.0), Array(2.0 4.0 5.0))
  f := Native.addF32(1.25, 2.5)
  u := Native.addU32(100, 250)
  b := Native.negBool(True)
  (s, d, f, u, b)
end
`;
		String result = run_ffi_program(tmem, source);
		assert(result == "(100, 26.0, 3.75, 350, False)", "unexpected ABI result: %s", result);
	};
}

fn void ffi_mocking_as_algebraic_effect() @test
{
	@pool()
	{
		String source = `
foreign library "c" as Sys:
  strlen(s of CString) of CSize
end

measureTwice(s):
  Sys.strlen(s) + Sys.strlen(s)
end

main():
  real := measureTwice("abc")
  mocked := handle measureTwice("anything"):
    Sys.strlen(_): resume(50)
  end
  (real, mocked)
end
`;
		String result = run_ffi_program(tmem, source);
		assert(result == "(6, 100)", "unexpected mocked FFI result: %s", result);
	};
}

fn void ffi_generational_handles_and_double_close_protection() @test
{
	@pool()
	{
		String source = `
foreign library "c" as Mem:
  handle RawBuf closed by free
  alloc(bytes of CSize) of RawBuf symbol "malloc"
  release(buf of RawBuf) symbol "free"
end

releaseAndOk(buf):
  done := Mem.release(buf)
  "ok"
end

main():
  b1 := Mem.alloc(64)
  b2 := Mem.alloc(32)
  # Release b1 explicitly, leave b2 live (ForeignWorld.free() must clean up b2 deterministically).
  done := Mem.release(b1)
  # Attempting to release b1 a second time must be caught cleanly via ForeignError.
  second := handle releaseAndOk(b1):
    ForeignError.failed(_, reason): reason
  end
  second
end
`;
		String result = run_ffi_program(tmem, source);
		assert(result == "foreign handle was already closed", "unexpected double-close result: %s", result);
	};
}

fn void ffi_boundary_errors_and_no_ffi_sandbox() @test
{
	@pool()
	{
		String overflow_src = `
foreign library "c" as Sys:
  abs(x of CInt) of CInt
end

main():
  handle Sys.abs(999999999999):
    ForeignError.failed(op, reason): text(op, ": ", reason)
  end
end
`;
		String overflow_res = run_ffi_program(tmem, overflow_src);
		assert(overflow_res.contains("Sys.abs") && overflow_res.contains("CInt range"), "unexpected overflow error: %s", overflow_res);

		String missing_sym_src = `
foreign library "c" as Sys:
  nope() of CInt symbol "mito_definitely_nonexistent_c_symbol_12345"
end

main():
  handle Sys.nope():
    ForeignError.failed(op, _): op
  end
end
`;
		String missing_res = run_ffi_program(tmem, missing_sym_src);
		assert(missing_res == "Sys.nope", "unexpected missing symbol result: %s", missing_res);

		// `--no-ffi` denies foreign calls cleanly via ForeignError.
		String sandbox_src = `
foreign library "c" as Sys:
  abs(x of CInt) of CInt
end

main():
  handle Sys.abs(-5):
    ForeignError.failed(_, reason): reason
  end
end
`;
		String denied = run_ffi_program(tmem, sandbox_src, 1, true);
		assert(denied.contains("--no-ffi"), "unexpected --no-ffi result: %s", denied);
	};
}

fn Term* test_host_greet(Program* program, Allocator allocator, Term*[] args, void* user_data, String* err_out) @private
{
	(void)program;
	(void)user_data;
	if (args.len != 1 || args[0].kind != TEXT)
	{
		*err_out = "expected a Text argument";
		return null;
	}
	return text_term(allocator, string::format(allocator, "Hello, %s!", args[0].text));
}

fn char* test_c_host_add(CInt argc, ZString* argv, void* user_data, char* err_buf, usz err_cap) @private
{
	(void)user_data;
	if (argc != 2)
	{
		if (err_cap > 0) libc::snprintf(err_buf, err_cap, "expected 2 arguments");
		return null;
	}
	long? a = argv[0].str_view().to_long();
	long? b = argv[1].str_view().to_long();
	if (catch a)
	{
		if (err_cap > 0) libc::snprintf(err_buf, err_cap, "bad int a");
		return null;
	}
	if (catch b)
	{
		if (err_cap > 0) libc::snprintf(err_buf, err_cap, "bad int b");
		return null;
	}
	String s = string::tformat("%d", a + b);
	char* out = (char*)libc::malloc(s.len + 1);
	libc::memcpy(out, s.ptr, s.len);
	out[s.len] = 0;
	return out;
}

fn void ffi_host_callbacks_and_c_embedding_api() @test
{
	@pool()
	{
		// Per-world host callback + mocking.
		String host_src = `
foreign host Greeter:
  greet(name of Text) of Text
end

main():
  real := Greeter.greet("Mito")
  mocked := handle Greeter.greet("Mito"):
    Greeter.greet(who): resume(text("Mock(", who, ")"))
  end
  (real, mocked)
end
`;
		String host_res = run_ffi_program(tmem, host_src, 1, false, "Greeter", "greet", &test_host_greet, null);
		assert(host_res == `("Hello, Mito!", "Mock(Mito)")`, "unexpected host callback result: %s", host_res);

		// C embedding API: mito_register_host + mito_eval_source + mito_free_string.
		mito_c_register_host("Calc", "add", &test_c_host_add, null);
		defer mito_c_unregister_host("Calc", "add");
		String embed_src = `
foreign host Calc:
  add(a of I64, b of I64) of I64
end

main():
  Calc.add(19, 23) * 2
end
`;
		CInt status = -1;
		char* eval_res = mito_c_eval_source(embed_src.zstr_tcopy(), 1, 1, &status);
		assert(eval_res != null, "mito_eval_source returned null");
		defer mito_c_free_string(eval_res);
		assert(status == 0, "mito_eval_source failed with status %d: %s", status, ((ZString)eval_res).str_view());
		assert(((ZString)eval_res).str_view() == "84", "expected 84, got %s", ((ZString)eval_res).str_view());
	};
}

fn void ffi_bindgen_and_formatter_round_trip() @test
{
	@pool()
	{
		String header = `
#ifndef DEMO_H
#define DEMO_H
#include <stddef.h>
/* Math functions */
extern double cos(double x);
double pow(double base, double exp);
int abs(int x);
size_t strlen(const char *s);
void *malloc(size_t size);
void free(void *ptr);
#endif
`;
		String generated = generate_bindings(tmem, header, "m", "Demo");
		assert(generated.contains("export foreign library \"m\" as Demo:"), "missing header: %s", generated);
		assert(generated.contains("cos(x of F64) of F64"), "missing cos: %s", generated);
		assert(generated.contains("pow(base of F64, exp of F64) of F64"), "missing pow: %s", generated);
		assert(generated.contains("strlen(s of CString) of CSize"), "missing strlen: %s", generated);
		assert(generated.contains("malloc(size of CSize) of ForeignHandle"), "missing malloc: %s", generated);
		assert(generated.contains("free(ptr of ForeignHandle)"), "missing free: %s", generated);

		// Generated bindings must parse, format cleanly, and run!
		String full = string::tformat("%s\nmain(): Demo.cos(0.0) end\n", generated);
		SourceError fmt_err;
		String formatted = format_source(tmem, "demo.mito", full, &fmt_err)!!;
		String formatted_again = format_source(tmem, "demo.mito", formatted, &fmt_err)!!;
		assert(formatted == formatted_again, "foreign formatting is not idempotent:\n%s\n---\n%s", formatted, formatted_again);
		String res = run_ffi_program(tmem, formatted);
		assert(res == "1.0", "expected 1.0 from bindgen output, got %s", res);
	};
}

fn void standalone_executable_embeds_and_runs_ffi_image() @test
{
	@pool()
	{
		String source = `
foreign library "m" as Math:
  sqrt(x of F64) of F64
end

main(): Math.sqrt(144.0) end
`;
		String exe_path = "build/test-images/ffi_sqrt_bin";
		(void)file::delete(exe_path);
		Program built;
		built.translate(tmem, source)!!;
		defer built.free();
		built.write_standalone_executable(exe_path)!!;
		defer (void)file::delete(exe_path);

		ulong off = 0;
		ulong len = 0;
		assert(find_embedded_image(exe_path, &off, &len), "embedded image footer not found");
		assert(off > 0 && len > 0, "invalid embedded image range");

		Program loaded;
		loaded.init(tmem);
		defer loaded.free();
		Net net;
		load_program_image_at_offset(&loaded, &net, exe_path, off, len)!!;
		defer net.free();
		DString sink;
		sink.init(tmem);
		OutsideWorld world = { .output = &sink, .input = io::stdin() };
		defer world.free();
		Reduction r = loaded.reduce_with_the_outside_world(&net, &world, 10_000_000, DEFAULT_MAX_CELLS);
		assert(r.outcome == NORMAL_FORM, "embedded executable did not reach NORMAL_FORM");
		Term* res = readback(tmem, &net);
		DString printed;
		printed.init(tmem);
		assert(loaded.print_result(&printed, res, true), "embedded result is not a value");
		assert(printed.str_view() == "12.0", "expected 12.0, got %s", printed.str_view());
	};
}
