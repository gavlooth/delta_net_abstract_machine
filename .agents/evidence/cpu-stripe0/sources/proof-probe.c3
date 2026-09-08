module delta_net_abstract_machine;
import delta_net_abstract_machine::mitos;
import std::io;

fn bool proof_parse_usz(String text, usz* result)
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
 if (args.len != 5) return 2;
 usz workers;
 usz batch;
 usz steps;
 if (!proof_parse_usz(args[2], &workers) || !proof_parse_usz(args[3], &batch)
  || !proof_parse_usz(args[4], &steps)) return 2;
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
 execution.config.cpu_batch_size = (uint)batch;
 execution.config.max_steps = (ulong)steps;
 execution.config.max_nodes = 2_000_000;
 execution.config.max_metadata_bytes = 256 * 1024 * 1024;
 DeltaReductionStatus status = execution.drive();
 io::printfn("status=%s valid=%s steps=%d result=%s",status,validate_net(&execution.net),execution.steps,execution.formatted);
 io::printfn("workers_started=%d workers_used=%d peak=%d batches=%d rewrites=%d overlap=%d stale=%d",execution.reduction.cpu.workers_started,execution.reduction.cpu.workers_used,execution.reduction.cpu.peak_inflight,execution.reduction.cpu.batches,execution.reduction.cpu.rewrites,execution.reduction.cpu.overlapping_rewrites,execution.reduction.cpu.stale_claims);
 io::printfn("proof_waves=%d proof_single=%d proof_partial=%d proof_prejoin=%d proof_exact_violations=%d proof_late_inactive=%d",execution.reduction.cpu.proof_waves,execution.reduction.cpu.proof_single_waves,execution.reduction.cpu.proof_partial_waves,execution.reduction.cpu.proof_prejoin_checks,execution.reduction.cpu.proof_exact_once_violations,execution.reduction.cpu.proof_late_inactive_epochs);
 io::printfn("proof_ge8=%d proof_ge16=%d proof_ge32=%d proof_ge64=%d",execution.reduction.cpu.proof_waves_ge8,execution.reduction.cpu.proof_waves_ge16,execution.reduction.cpu.proof_waves_ge32,execution.reduction.cpu.proof_waves_ge64);
 return 0;
}
