module delta_net_abstract_machine;
import delta_net_abstract_machine::mitos;

struct MutationCredit @private
{
 usz limit;
 usz used;
 usz peak;
 usz last_request;
}

fn bool mutation_test_reserve(usz bytes, void* context) @private
{
 MutationCredit* credit = (MutationCredit*)context;
 credit.last_request = bytes;
 if (credit.used > credit.limit || bytes > credit.limit - credit.used) { return false; }
 credit.used += bytes;
 if (credit.used > credit.peak) { credit.peak = credit.used; }
 return true;
}

fn void mutation_test_release(usz bytes, void* context) @private
{
 MutationCredit* credit = (MutationCredit*)context;
 assert(bytes <= credit.used);
 credit.used -= bytes;
}

struct MutationCapture @private
{
 DeltaMutationJournal* journal;
 DeltaMutationChange[16] accepted;
 usz count;
 bool refuse_after_first;
 bool expect_success;
}

fn bool mutation_test_capture(Net* net, DeltaMutationChange* change, void* context) @private
{
 MutationCapture* capture = (MutationCapture*)context;
 assert(!capture.journal.active && capture.journal.draining);
 assert(change.successful == capture.expect_success);
 assert(validate_net(net), "Notification must follow the whole stable rewrite, not an intermediate splice");
 if (capture.refuse_after_first && capture.count == 1) { return false; }
 assert(capture.count < capture.accepted.len);
 foreach (previous : capture.accepted[:capture.count])
 {
  assert(previous.kind != change.kind || previous.version != change.version
   || previous.before != change.before || previous.after != change.after,
   "Acknowledged mutation delivery must not replay");
 }
 capture.accepted[capture.count++] = *change;
 return true;
}

fn void mutation_test_boundaries(Net* net, NetRef* first, NetRef* second,
 NetRef* third, NetRef* left, NetRef* right) @private
{
 NetRef root = new_interface(net, ROOT, "");
 NetRef other = new_interface(net, RESOURCE_ROOT, "");
 NetRef untouched = new_interface(net, RESOURCE_ROOT, "");
 NetRef a = new_interface(net, FREE_VARIABLE, "a");
 NetRef b = new_interface(net, FREE_VARIABLE, "b");
 NetRef c = new_interface(net, FREE_VARIABLE, "c");
 *first = net.interfaces.get_ref(root).port;
 *second = net.interfaces.get_ref(other).port;
 *third = net.interfaces.get_ref(untouched).port;
 *left = net.interfaces.get_ref(a).port;
 *right = net.interfaces.get_ref(b).port;
 connect(net, *first, *left);
 connect(net, *second, *right);
 connect(net, *third, net.interfaces.get_ref(c).port);
 assert(validate_net(net));
}

fn void mutation_journal_rewire_retains_boundaries_and_pending_delivery() @test
{
 Net net;
 net.init();
 defer net.free();
 NetRef first, second, third, left, right;
 mutation_test_boundaries(&net, &first, &second, &third, &left, &right);
 TrackingAllocator tracker;
 tracker.init(mem);
 defer tracker.free();
 MutationCredit credit = { .limit = usz::max };
 DeltaMutationJournal journal;
 assert(journal.init(&net, &tracker, &mutation_test_reserve, &mutation_test_release, &credit));
 assert(journal.bytes == credit.used && (usz)tracker.allocated() == credit.used);
 NetRef old_wire = net.ports.get_ref(first).wire_id;
 ulong unchanged;
 assert(journal.stamp(MUTATION_PORT, third, &unchanged));
 sz allocations = tracker.total_allocation_count();
 assert(journal.begin());
 disconnect(&net, net.ports.get_ref(first).wire_id);
 disconnect(&net, net.ports.get_ref(second).wire_id);
 connect(&net, first, right);
 connect(&net, second, left);
 NetRef new_wire = net.ports.get_ref(first).wire_id;
 assert(old_wire != new_wire);
 assert(journal.finish(true));
 assert(journal.pending_count == 6, "Only four changed ports and two reused wire slots belong to this batch");
 MutationCapture capture = { .journal = &journal, .refuse_after_first = true, .expect_success = true };
 assert(!journal.drain(&mutation_test_capture, &capture));
 assert(capture.count == 1 && journal.pending_count == 5);
 assert(!journal.begin() && !journal.active && journal.pending_count == 5);
 credit.limit = credit.used;
 capture.refuse_after_first = false;
 assert(journal.drain(&mutation_test_capture, &capture));
 assert(capture.count == 6 && journal.pending_count == 0);
 assert(tracker.total_allocation_count() == allocations,
  "Recording, publication and retrying delivery must not allocate");
 bool root_boundary = false;
 bool wire_reused = false;
 foreach (change : capture.accepted[:capture.count])
 {
  assert(change.version > change.before_version);
  if (change.kind == MUTATION_PORT && change.after == first)
  {
   assert(change.before == first && change.before_a == INVALID_NET_REF && change.after_a == INVALID_NET_REF);
   assert(change.before_b == old_wire && change.after_b == new_wire);
   root_boundary = true;
  }
  if (change.kind == MUTATION_WIRE && change.before != INVALID_NET_REF && change.after != INVALID_NET_REF)
  {
   assert(change.before.id == change.after.id && change.before.generation != change.after.generation);
   wire_reused = true;
  }
 }
 assert(root_boundary && wire_reused);
 ulong current;
 assert(journal.stamp(MUTATION_PORT, third, &current) && current == unchanged,
  "A batch epoch must not invalidate an untouched boundary");
 assert(journal.deinit() && journal.deinit());
 assert(credit.used == 0 && tracker.allocated() == 0 && tracker.allocation_count() == 0);
}

fn void mutation_journal_abort_exhaustion_and_replacement_peak() @test
{
 Net net;
 net.init();
 defer net.free();
 NetRef first, second, third, left, right;
 mutation_test_boundaries(&net, &first, &second, &third, &left, &right);
 // Keep an existing node array backing so growing it has an old-plus-new peak.
 NetRef root = new_interface(&net, RESOURCE_ROOT, "");
 NetRef eraser = new_eraser(&net, PARENT);
 connect(&net, net.interfaces.get_ref(root).port, net.nodes.get_ref(eraser).agent.eraser.principal);
 TrackingAllocator tracker;
 tracker.init(mem);
 defer tracker.free();
 MutationCredit credit = { .limit = usz::max };
 DeltaMutationJournal journal;
 assert(journal.init(&net, &tracker, &mutation_test_reserve, &mutation_test_release, &credit));
 usz bytes = journal.bytes;
 sz allocations = tracker.total_allocation_count();
 credit.limit = credit.used;
 assert(!journal.grow((usz)net.nodes.next_id + 1, (usz)net.ports.next_id,
  (usz)net.wires.next_id, (usz)net.interfaces.next_id));
 usz new_backing = credit.last_request;
 assert(new_backing > 0 && credit.used == bytes && journal.bytes == bytes);
 credit.limit = bytes + new_backing - 1;
 assert(!journal.grow((usz)net.nodes.next_id + 1, (usz)net.ports.next_id,
  (usz)net.wires.next_id, (usz)net.interfaces.next_id));
 assert(tracker.total_allocation_count() == allocations && credit.used == bytes);
 credit.limit++;
 assert(journal.grow((usz)net.nodes.next_id + 1, (usz)net.ports.next_id,
  (usz)net.wires.next_id, (usz)net.interfaces.next_id));
 assert(credit.peak == bytes + new_backing
  && credit.used == journal.bytes && (usz)tracker.allocated() == journal.bytes);
 credit.limit = usz::max;
 ulong unchanged;
 assert(journal.stamp(MUTATION_PORT, third, &unchanged));
 assert(journal.begin());
 assert(net_mutation_reserve_growth(&net, 1, 1, 0));
 NetRef private_node = new_eraser(&net);
 assert(destroy_node(&net, private_node));
 assert(journal.finish(false));
 MutationCapture capture = { .journal = &journal, .expect_success = false };
 assert(journal.drain(&mutation_test_capture, &capture));
 assert(capture.count == 0 && journal.pending_count == 0,
  "A wholly private birth and abort must not publish runnable work");
 ulong current;
 assert(journal.stamp(MUTATION_PORT, third, &current) && current == unchanged);
 assert(journal.begin());
 disconnect(&net, net.ports.get_ref(first).wire_id);
 disconnect(&net, net.ports.get_ref(second).wire_id);
 connect(&net, first, right);
 connect(&net, second, left);
 assert(journal.finish(false));
 assert(journal.drain(&mutation_test_capture, &capture));
 assert(capture.count == 6, "A failed published rewrite is not a rolled-back private abort");
 journal.epoch = ulong::max;
 allocations = tracker.total_allocation_count();
 assert(!journal.begin() && !journal.active && net.mutations == null);
 assert(journal.failure == DELTA_REDUCTION_METADATA_LIMIT
  && tracker.total_allocation_count() == allocations);
 assert(journal.deinit());
 assert(credit.used == 0 && tracker.allocated() == 0);
}

struct MutationRuntimeObserver @private
{
 DeltaNetExecution* execution;
 NetRef root_port;
 NetRef[16] holders;
 usz holder_count;
 usz accepted;
 bool root_rewired;
 bool holder_converted;
 bool checked_reentrancy;
 bool refuse;
}

fn bool mutation_runtime_sink(Net* net, DeltaMutationChange* change, void* context) @private
{
 MutationRuntimeObserver* observer = (MutationRuntimeObserver*)context;
 assert(!observer.execution.mutations.active && observer.execution.mutations.draining);
 if (!observer.checked_reentrancy)
 {
  assert(!observer.execution.deinit(), "A sink cannot tear down its borrowed mutation owner");
  assert(observer.execution.drive(false) == DELTA_REDUCTION_RULE_ERROR);
  observer.checked_reentrancy = true;
 }
 if (change.successful) { assert(validate_net(net), "Runtime observer saw a half-published graph"); }
 if (observer.refuse) { return false; }
 if (change.after != INVALID_NET_REF)
 {
  ulong version;
  assert(observer.execution.mutations.stamp(change.kind, change.after, &version)
   && version == change.version);
 }
 if (change.kind == MUTATION_PORT && change.before == observer.root_port
  && change.after == observer.root_port && change.before_b != change.after_b)
 { observer.root_rewired = true; }
 if (change.kind == MUTATION_NODE && change.after == INVALID_NET_REF)
 {
  foreach (holder : observer.holders[:observer.holder_count])
  { if (holder == change.before) { observer.holder_converted = true; } }
 }
 if (change.kind == MUTATION_NODE && change.after != INVALID_NET_REF)
 {
  Node* node = net.nodes.get_ref(change.after);
  if (node.type == NET_CELL_AGENT && node.agent.practical.auxiliaries.len == 1)
  {
   bool known = false;
   foreach (holder : observer.holders[:observer.holder_count])
   { if (holder == change.after) { known = true; } }
   if (!known)
   {
    assert(observer.holder_count < observer.holders.len);
    observer.holders[observer.holder_count++] = change.after;
   }
  }
  if (node.type == ERASER && change.before == change.after)
  {
   foreach (holder : observer.holders[:observer.holder_count])
   { if (holder == change.after) { observer.holder_converted = true; } }
  }
 }
 observer.accepted++;
 return true;
}

fn void mutation_runtime_observes_stable_cells_spreads_and_cpu_waves() @test
{
 String[3] sources = {
  `effect Cells of T:
  create(initial of T) of Cell of T
  read(cell of Cell of T) of T
  write(cell of Cell of T, value of T) of Unit
  freeze(cell of Cell of T) of T
end
main() of I64 effect Cells of I64:
  cell := Cells.create(1)
  ignored := Cells.write(cell, 42)
  observed := Cells.read(cell)
  Cells.freeze(cell) + observed
end`,
  "main():\n values := spread(1, 2)\n gather(values * 10 + values)\nend",
  "main() of I64: (1 + 2) * (3 + 4) + (5 + 6) * (7 + 8) end",
 };
 String[3] expected = { "84", "[11, 22]", "186" };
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
  for (usz mode = 0; mode < 2; mode++)
  {
   TrackingAllocator tracker;
   tracker.init(mem);
   defer tracker.free();
   DeltaNetExecution execution;
   assert(execution.init(&lowered.program, &compiled.image, &tracker));
   execution.config.workers = mode ? 4 : 1;
   MutationRuntimeObserver observer = {
    .execution = &execution, .root_port = execution.net.interfaces.get_ref(execution.root).port,
   };
   execution.config.mutation_sink = &mutation_runtime_sink;
   execution.config.mutation_context = &observer;
   assert(execution.drive() == DELTA_REDUCTION_DONE);
   assert(execution.formatted == expected[scenario]);
   assert(observer.root_rewired && observer.checked_reentrancy);
   if (scenario == 0) { assert(observer.holder_converted, "Cell holder retirement must invalidate its published node"); }
   assert(execution.mutations.pending_count == 0 && !execution.mutations.active);
   assert(execution.deinit());
   assert(tracker.allocated() == 0 && tracker.allocation_count() == 0);
  }
 }
}

struct MutationSuspendedHost @private
{
 DeltaNetRequestToken token;
 usz calls;
}

fn DeltaHostDisposition mutation_suspend_host(DeltaHostCall* call, void* context) @private
{
 MutationSuspendedHost* host = (MutationSuspendedHost*)context;
 host.token = call.token;
 host.calls++;
 return DELTA_HOST_SUSPEND;
}

fn void mutation_runtime_native_resume_retains_refused_delivery_without_replay() @test
{
 mitos::MitosParseResult parsed = mitos::parse_program(
  "effect IO: wait() of I64 end\nmain(): IO.wait() end", mem);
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
 MutationSuspendedHost host;
 assert(execution.host.register_handler(0, &mutation_suspend_host,
  { .callbacks = HOST_COMPLETION_CALLBACK, .lifetime = HOST_RETAINED_COMPLETION }, &host));
 MutationRuntimeObserver observer = {
  .execution = &execution, .root_port = execution.net.interfaces.get_ref(execution.root).port,
 };
 execution.config.mutation_sink = &mutation_runtime_sink;
 execution.config.mutation_context = &observer;
 execution.config.workers = 4;
 assert(execution.drive() == DELTA_REDUCTION_BLOCKED && host.calls == 1);
 ulong epoch = execution.mutations.epoch;
 usz delivered = observer.accepted;
 assert(execution.host.complete(host.token,
  { .kind = HOST_I64, .type_id = mitos::TYPE_ID_I64, .integer = 42 }));
 assert(execution.mutations.epoch == epoch && observer.accepted == delivered,
  "Native completion publishes service state, not graph changes from the callback");
 observer.refuse = true;
 assert(execution.drive() == DELTA_REDUCTION_BLOCKED);
 assert(execution.mutations.pending_count != 0 && !execution.mutations.active && host.calls == 1);
 assert(!execution.drain_mutations() && observer.accepted == delivered);
 observer.refuse = false;
 assert(execution.drive() == DELTA_REDUCTION_DONE && execution.formatted == "42");
 assert(host.calls == 1 && execution.mutations.pending_count == 0 && observer.root_rewired);
 assert(execution.deinit());
 assert(tracker.allocated() == 0 && tracker.allocation_count() == 0);
}
