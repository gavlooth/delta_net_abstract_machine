module delta_net_abstract_machine;

import std::io;
import libc;

fn int main(String[] args)
{
 if (args.len != 3) { io::eprintn("usage: indexed-export SOURCE OUTPUT"); return 2; }
 MitosParseResult parsed = mitos::load_source_program(args[1], mem);
 defer parsed.deinit();
 if (!parsed.ok()) { io::eprintn("parse failed"); return 1; }
 DeltaProgramBuildResult lowered = mitos::lower_delta_program(&parsed.program, mem);
 defer lowered.deinit();
 if (!lowered.ok()) { io::eprintn("lower failed"); return 1; }
 DeltaNetCompileResult compiled = compile_delta_nets(&lowered.program, &parsed.program, mem);
 defer compiled.deinit();
 if (!compiled.ok()) { io::eprintn("compile failed"); return 1; }
 DeltaNetExecution execution;
 defer execution.deinit();
 if (!execution.init(&lowered.program, &compiled.image, mem)) { io::eprintn("execution init failed"); return 1; }
 execution.config.max_steps = 128;
 execution.config.max_nodes = 10000;
 execution.config.max_metadata_bytes = 64 * 1024 * 1024;
 DeltaReductionResult exported = { .allocator = mem };
 uint[] words = delta_vk_export(&execution.runtime, execution.root, execution.config, &exported);
 defer mitos_vulkan_net_free(words.ptr);
 if (!words.len) { io::eprintn(exported.diagnostic); return 1; }
 String output = args[2].copy(mem);
 defer alloc::free(mem, output);
 CFile stream = libc::fopen(output.zstr_tcopy(), "wb");
 if (!stream) { io::eprintn("open failed"); return 1; }
 usz written = libc::fwrite(words.ptr, 4, words.len, stream);
 bool closed = libc::fclose(stream) == 0;
 if (written != words.len || !closed) { io::eprintn("write failed"); return 1; }
 io::printfn("indexed_words=%d", (long)words.len);
 return 0;
}
