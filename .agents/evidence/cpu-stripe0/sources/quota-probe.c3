module delta_net_abstract_machine;
import delta_net_abstract_machine::mitos;
import std::io;

fn bool quota_parse_usz(String text, usz* result)
{
 if (!text.len) return false;
 usz value = 0;
 foreach (character : text)
 {
  if (character < '0' || character > '9') return false;
  usz digit = (usz)(character - '0');
  if (value > (usz::max - digit) / 10) return false;
  value = value * 10 + digit;
 }
 *result = value;
 return true;
}

fn int main(String[] args)
{
 if (args.len != 4) return 2;
 usz workers;
 usz metadata;
 if (!quota_parse_usz(args[2], &workers) || !quota_parse_usz(args[3], &metadata)) return 2;
 MitosParseResult parsed = mitos::load_source_program(args[1], mem);
 defer parsed.deinit();
 if (!parsed.ok()) return 1;
 DeltaProgramBuildResult lowered = mitos::lower_delta_program(&parsed.program, mem);
 defer lowered.deinit();
 if (!lowered.ok()) return 1;
 DeltaNetCompileResult compiled = compile_delta_nets(&lowered.program, &parsed.program, mem);
 defer compiled.deinit();
 if (!compiled.ok()) return 1;
 DeltaNetExecution execution;
 defer execution.deinit();
 if (!execution.init(&lowered.program, &compiled.image, mem)) return 1;
 execution.config.workers = (uint)workers;
 execution.config.max_steps = 10_000_000;
 execution.config.max_nodes = 2_000_000;
 execution.config.max_metadata_bytes = metadata;
 DeltaReductionStatus status = execution.drive();
 io::printfn("status=%s valid=%s steps=%d nodes_live=%d nodes_high=%d ports_live=%d ports_high=%d wires_live=%d wires_high=%d",status,validate_net(&execution.net),execution.steps,execution.net.nodes.live_count,execution.net.nodes.next_id,execution.net.ports.live_count,execution.net.ports.next_id,execution.net.wires.live_count,execution.net.wires.next_id);
 io::printfn("workers_started=%d workers_used=%d peak=%d batches=%d rewrites=%d stale=%d",execution.reduction.cpu.workers_started,execution.reduction.cpu.workers_used,execution.reduction.cpu.peak_inflight,execution.reduction.cpu.batches,execution.reduction.cpu.rewrites,execution.reduction.cpu.stale_claims);
 return 0;
}
