module delta_net_abstract_machine;
import delta_net_abstract_machine::mitos;
import std::io;
import std::io::file;
import std::time::clock;
fn int main(String[] args)
{
 if (args.len != 3 && args.len != 4) { return 2; }
 Clock phase = clock::now();
 MitosParseResult parsed = mitos::load_source_program(args[1], mem);
 defer parsed.deinit();
 if (!parsed.ok()) { io::eprintn("parse failure"); return 1; }
 long parse_ns = (long)phase.mark();
 DeltaProgramBuildResult lowered = mitos::lower_delta_program(&parsed.program, mem);
 defer lowered.deinit();
 if (!lowered.ok()) { io::eprintn("lowering failure"); return 1; }
 long lower_ns = (long)phase.mark();
 DeltaNetCompileResult compiled = compile_delta_nets(&lowered.program, &parsed.program, mem);
 defer compiled.deinit();
 if (!compiled.ok()) { io::eprintn("compile failure"); return 1; }
 long compile_ns = (long)phase.mark();
 char[] shader;
 defer alloc::free(mem, shader);
 if (args.len == 4) { shader = file::load(mem, args[3])!!; }
 DeltaNetExecution execution;
 defer execution.deinit();
 if (!execution.init(&lowered.program, &compiled.image, mem)) { return 1; }
 long instantiate_ns = (long)phase.mark();
 execution.config.workers = (args[2] == "serial" || args[2] == "cpu1") ? 1 : args[2] == "cpu2" ? 2 : args[2] == "cpu8" ? 8 : 4;
 if (shader.len && !execution.init_vulkan(((uint*)shader.ptr)[:(usz)shader.len / 4])) { io::eprintn(execution.runtime.diagnostic.message); return 1; }
 long device_init_ns = (long)phase.mark();
 DeltaReductionStatus status = execution.drive();
 long drive_ns = (long)phase.mark();
 if (status != DELTA_REDUCTION_DONE) { io::eprintfn("status=%s runtime=%s reduction=%s",status,execution.runtime.diagnostic.message,execution.reduction.diagnostic); return 1; }
 io::printfn("parse_ns=%d lower_ns=%d compile_ns=%d instantiate_ns=%d device_init_ns=%d drive_ns=%d",parse_ns,lower_ns,compile_ns,instantiate_ns,device_init_ns,drive_ns);
 io::printfn("steps=%d beta=%d practical=%d kernel_dispatches=%d device_parallel=%d device_rounds=%d device_peak=%d nodes_live=%d nodes_high=%d ports_high=%d wires_high=%d",execution.steps,execution.reduction.counters.beta,execution.reduction.counters.practical,execution.vulkan.kernel_dispatches,execution.vulkan.parallel_steps,execution.vulkan.parallel_rounds,execution.vulkan.peak_rewrites,execution.net.nodes.live_count,execution.net.nodes.next_id,execution.net.ports.next_id,execution.net.wires.next_id);
 io::printfn("cpu_workers_used=%d cpu_peak=%d cpu_batches=%d cpu_rewrites=%d cpu_overlaps=%d cpu_conflicts=%d cpu_preparations=%d",execution.reduction.cpu.workers_used,execution.reduction.cpu.peak_inflight,execution.reduction.cpu.batches,execution.reduction.cpu.rewrites,execution.reduction.cpu.overlapping_rewrites,execution.reduction.cpu.footprint_conflicts,execution.reduction.cpu.coordinator_preparations);
 io::printfn("cms6_core_commits=%d cms6_core_continues=%d cms6_leaf_commits=%d cms6_leaf_continues=%d",execution.reduction.cms6_core_commits,execution.reduction.cms6_core_continues,execution.reduction.cms6_leaf_commits,execution.reduction.cms6_leaf_continues);
 io::printn(execution.formatted);
 return 0;
}
