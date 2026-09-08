module delta_net_abstract_machine;
import delta_net_abstract_machine::mitos;
import delta_net_abstract_machine::mitos_storage;
import std::io;

struct Cms6CancelState
{
 ulong calls;
 ulong cancel_at;
}

fn bool cms6_cancel(void* context)
{
 Cms6CancelState* state = (Cms6CancelState*)context;
 state.calls++;
 return state.calls == state.cancel_at;
}

fn DeltaLeafResult cms6_foreign_leaf(Net* net, NetRef port, bool commit, void* context)
{
 return { .status = DELTA_LEAF_DONE };
}

fn bool cms6_foreign_prepare(Net* net, NetRef port, void* context)
{
 return false;
}

fn bool cms6_parse_usz(String text, usz* result)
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
 usz value;
 if (!cms6_parse_usz(args[3], &value)) return 2;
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
 execution.config.workers = 1;
 Cms6CancelState cancellation = { .cancel_at = (ulong)value };
 switch (args[2])
 {
  case "max_steps": execution.config.max_steps = (ulong)value;
  case "max_nodes": execution.config.max_nodes = value;
  case "max_metadata": execution.config.max_metadata_bytes = value;
  case "cancel":
   execution.config.cancelled = &cms6_cancel;
   execution.config.cancellation_context = &cancellation;
  case "untrusted":
   execution.config.trusted_leaf = null;
   execution.config.trusted_prepare = null;
  case "mismatch":
   execution.config.trusted_leaf = &cms6_foreign_leaf;
   execution.config.trusted_prepare = &cms6_foreign_prepare;
  case "default":
  default: return 2;
 }
 usz initial_storage;
 if (mitos_storage::retained_bytes(&execution.net.storage, &initial_storage) != STORAGE_OK) return 1;
 io::printfn("initial nodes_live=%d nodes_high=%d ports_live=%d ports_high=%d wires_live=%d wires_high=%d interfaces_live=%d interfaces_high=%d payload_bytes=%d storage_bytes=%d",execution.net.nodes.live_count,execution.net.nodes.next_id,execution.net.ports.live_count,execution.net.ports.next_id,execution.net.wires.live_count,execution.net.wires.next_id,execution.net.interfaces.live_count,execution.net.interfaces.next_id,execution.net.node_payload_bytes,initial_storage);
 DeltaReductionStatus status = execution.drive();
 usz final_storage;
 if (mitos_storage::retained_bytes(&execution.net.storage, &final_storage) != STORAGE_OK) return 1;
 io::printfn("status=%s execution_steps=%d reduction_steps=%d cancel_calls=%d requests=%d",status,execution.steps,execution.reduction.steps,cancellation.calls,delta_net_request_count(&execution.runtime));
 io::printfn("beta=%d fan_replication=%d auxiliary_fan_replication=%d replicator_annihilation=%d replicator_commutation=%d eraser_eraser=%d fan_erasure=%d replicator_erasure=%d unpaired_merge=%d unpaired_decay=%d reachability_erasure=%d erased_nodes=%d practical=%d phase_changes=%d pairing_certifications=%d",execution.reduction.counters.beta,execution.reduction.counters.fan_replication,execution.reduction.counters.auxiliary_fan_replication,execution.reduction.counters.replicator_annihilation,execution.reduction.counters.replicator_commutation,execution.reduction.counters.eraser_eraser,execution.reduction.counters.fan_erasure,execution.reduction.counters.replicator_erasure,execution.reduction.counters.unpaired_merge,execution.reduction.counters.unpaired_decay,execution.reduction.counters.reachability_erasure,execution.reduction.counters.erased_nodes,execution.reduction.counters.practical,execution.reduction.counters.phase_changes,execution.reduction.counters.pairing_certifications);
 io::printfn("final nodes_live=%d nodes_high=%d ports_live=%d ports_high=%d wires_live=%d wires_high=%d interfaces_live=%d interfaces_high=%d payload_bytes=%d storage_bytes=%d",execution.net.nodes.live_count,execution.net.nodes.next_id,execution.net.ports.live_count,execution.net.ports.next_id,execution.net.wires.live_count,execution.net.wires.next_id,execution.net.interfaces.live_count,execution.net.interfaces.next_id,execution.net.node_payload_bytes,final_storage);
 io::printfn("result=%s",execution.formatted);
 return 0;
}
