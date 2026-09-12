module delta_net_abstract_machine;
import delta_net_abstract_machine::mitos;

fn NetRef admission_ready_generic(DeltaNetExecution* execution, String name) @private
{
 ulong limit = execution.config.max_steps;
 defer execution.config.max_steps = limit;
 while (execution.steps < limit)
 {
  for (SlotId id = 0; id < execution.net.nodes.next_id; id++)
  {
   if (!execution.net.nodes.contains_id(id)) { continue; }
   Node* node = execution.net.nodes.get_ref_id(id);
   if (node.type != NET_OPERATION_AGENT) { continue; }
   DeltaNetOperation* operation = &execution.runtime.image.operations[node.agent.practical.descriptor];
   if (operation.kind != NET_GENERIC_CALL || operation.internal
    || execution.runtime.program.methods.generics[(sz)operation.target].name != name) { continue; }
   bool ready = true;
   foreach (port : node.agent.practical.auxiliaries[:operation.arity])
   {
    if (delta_net_ready(&execution.runtime, delta_net_value_at(&execution.net, port)) != DELTA_NET_READY)
    { ready = false; break; }
   }
   if (ready) { return execution.net.nodes.generation_ref(id); }
  }
  execution.config.max_steps = execution.steps + 1;
  assert(execution.drive(false) == DELTA_REDUCTION_STEP_LIMIT);
 }
 unreachable("Ordinary generic call did not reach its ready boundary");
}

fn void runtime_generic_dispatch_probes_do_not_allocate() @test
{
 mitos::MitosParseResult parsed = mitos::parse_program(
  "identity(value of T) of T: value end\nmain(): identity(42) end", mem);
 defer parsed.deinit();
 assert(parsed.ok());
 mitos::DeltaProgramBuildResult lowered = mitos::lower_delta_program(&parsed.program, mem);
 defer lowered.deinit();
 assert(lowered.ok());
 DeltaNetCompileResult compiled = compile_delta_nets(&lowered.program, &parsed.program, mem);
 defer compiled.deinit();
 assert(compiled.ok());
 TrackingAllocator tracker;
 tracker.init(mem);
 defer tracker.free();
 DeltaNetExecution execution;
 assert(execution.init(&lowered.program, &compiled.image, &tracker));
 NetRef operation = admission_ready_generic(&execution, "identity");
 usz graph;
 assert(replicator_net_owned_bytes(&execution.net, &graph));
 usz available = (usz)execution.metadata_available_bytes.load();
 assert(execution.try_charge_native_metadata(available));
 sz allocations = tracker.total_allocation_count();
 for (usz probe = 0; probe < 4; probe++)
 {
  DeltaLeafResult selected = delta_net_generic_rule(&execution.runtime, operation, false);
  assert(selected.status == DELTA_LEAF_REWRITE && !execution.runtime.failed);
  assert(delta_net_prepare_leaf(&execution.net,
   execution.net.nodes.get_ref(operation).agent.practical.principal, &execution.runtime));
  assert(tracker.total_allocation_count() == allocations,
   "Generic preflight must not allocate bindings or diagnostics that its caller never consumes");
  assert(execution.metadata_available_bytes.load() == 0);
 }
 usz after;
 assert(replicator_net_owned_bytes(&execution.net, &after) && after == graph);
 execution.release_metadata_charge(available);
 assert(execution.drive() == DELTA_REDUCTION_DONE && execution.formatted == "42");
 assert(execution.deinit());
 assert(tracker.allocated() == 0 && tracker.allocation_count() == 0);
}

fn void runtime_formatted_diagnostics_require_exact_credit() @test
{
 String[3] sources = {
  "only(value of I64) of I64: value end\nmain(): only(\"wrong\") end",
  "choose(left of I64, right of Any) of I64: 1 end\nchoose(left of Any, right of I64) of I64: 2 end\nmain(): choose(1, 2) end",
  "main() of I64: 42 end",
 };
 foreach (scenario, source : sources)
 {
  mitos::MitosParseResult parsed = mitos::parse_program(source, mem);
  defer parsed.deinit();
  assert(parsed.ok());
  mitos::DeltaProgramBuildResult lowered = mitos::lower_delta_program(&parsed.program, mem);
  defer lowered.deinit();
  assert(lowered.ok());
  DeltaNetCompileResult compiled = compile_delta_nets(&lowered.program, &parsed.program, mem);
  defer compiled.deinit();
  assert(compiled.ok());
  TrackingAllocator tracker;
  tracker.init(mem);
  defer tracker.free();
  DeltaNetExecution execution;
  assert(execution.init(&lowered.program, &compiled.image, &tracker));
  NetRef operation = scenario < 2
   ? admission_ready_generic(&execution, scenario == 0 ? "only" : "choose") : INVALID_NET_REF;
  mitos::MitosTextWriter measured;
  mitos::DispatchSelection selected;
  mitos::TypeId[2] actual = { mitos::TYPE_ID_I64, mitos::TYPE_ID_I64 };
  mitos::GenericFunction* generic;
  usz arity;
  if (scenario < 2)
  {
   DeltaNetOperation* metadata = &execution.runtime.image.operations[
    execution.net.nodes.get_ref(operation).agent.practical.descriptor];
   generic = &execution.runtime.program.methods.generics[(sz)metadata.target];
   arity = metadata.arity;
   if (scenario == 0) { actual[0] = mitos::TYPE_ID_STRING; }
   selected = mitos::select_method(&execution.runtime.program.methods,
    &execution.runtime.program.types, actual[:arity], &generic.key);
   assert(selected.status == (scenario == 0 ? mitos::DispatchSelectionStatus.DISPATCH_NO_METHOD
    : mitos::DispatchSelectionStatus.DISPATCH_AMBIGUOUS));
   mitos::append_dispatch_diagnostic(&execution.runtime.program.methods, &execution.runtime.program.types,
    generic.name, actual[:arity], &selected, &measured);
  }
  else
  {
   mitos::append_runtime_annotation_diagnostic(&execution.runtime.program.types,
    &measured, mitos::TYPE_ID_STRING, mitos::TYPE_ID_I64);
  }
  assert(!measured.failed && measured.length > 1);
  // Obtain the existing allocating API's diagnostic as a semantic oracle,
  // outside the measured execution allocator and admission lifetime.
  mitos::DispatchResult oracle;
  mitos::MitosDiagnostic annotation;
  if (scenario < 2)
  {
   oracle = mitos::dispatch_method(&execution.runtime.program.methods, &execution.runtime.program.types,
    generic.name, actual[:arity], mem, {}, &generic.key);
   assert(!oracle.matched);
  }
  else
  {
   mitos::TypeCompatibilityBudget compatibility_budget =
    mitos::type_compatibility_budget(&execution.runtime.program.types);
   assert(mitos::validate_runtime_annotation(&execution.runtime.program.types,
    mitos::TYPE_ID_STRING, mitos::TYPE_ID_I64, &annotation,
    {}, &compatibility_budget) == mitos::TypeCompatibilityResult.TYPE_MISMATCH);
  }
  defer oracle.deinit();
  defer annotation.deinit();
  String expected = scenario < 2 ? oracle.diagnostic.message : annotation.message;
  assert(measured.length == expected.len);
  usz graph;
  assert(replicator_net_owned_bytes(&execution.net, &graph));
  usz available = (usz)execution.metadata_available_bytes.load();
  ulong dynamic = execution.metadata_dynamic_bytes.load();
  usz competing = available - measured.length + 1;
  assert(execution.try_charge_native_metadata(competing));
  sz allocations = tracker.total_allocation_count();
  if (scenario < 2)
  { assert(delta_net_generic_rule(&execution.runtime, operation, true).status == DELTA_LEAF_ERROR); }
  else
  { assert(!delta_net_assert_type(&execution.runtime, mitos::TYPE_ID_STRING, mitos::TYPE_ID_I64)); }
  assert(execution.runtime.failed && execution.runtime.diagnostic.message.len
   && execution.runtime.diagnostic.message != expected);
  assert(tracker.total_allocation_count() == allocations,
   "A one-short diagnostic must not allocate unadmitted formatting scratch");
  assert(execution.metadata_available_bytes.load() == measured.length - 1
   && execution.metadata_dynamic_bytes.load() == dynamic + competing);
  execution.runtime.diagnostic.deinit();
  execution.runtime.failed = false;
  execution.release_metadata_charge(1);
  competing--;
  if (scenario < 2)
  { assert(delta_net_generic_rule(&execution.runtime, operation, true).status == DELTA_LEAF_ERROR); }
  else
  { assert(!delta_net_assert_type(&execution.runtime, mitos::TYPE_ID_STRING, mitos::TYPE_ID_I64)); }
  assert(execution.runtime.diagnostic.message == expected && execution.metadata_available_bytes.load() == 0);
  assert(tracker.total_allocation_count() == allocations + 1,
   "Exact diagnostic admission must render directly into its only retained allocation");
  usz after;
  assert(replicator_net_owned_bytes(&execution.net, &after) && after == graph);
  execution.runtime.diagnostic.deinit();
  assert(execution.metadata_available_bytes.load() == measured.length);
  execution.release_metadata_charge(competing);
  assert(execution.metadata_available_bytes.load() == available);
  oracle.deinit();
  annotation.deinit();
  assert(execution.deinit());
  assert(tracker.allocated() == 0 && tracker.allocation_count() == 0);
 }
}
