module delta_net_abstract_machine;

fn void stable_slot_budget_boundary_counts_sidecar_once() @test
{
	Net net;
	net.init();
	defer net.free();
	StableSlotReservationService{InterfacePort} service;
	usz table_bytes = 4 * (usz)StableSlotReservationRecord{InterfacePort}::size;
	usz ledger_bytes = 2 * (usz)StableSlotReservationEntry{InterfacePort}::size;
	assert(service.init(mem, 4, table_bytes + ledger_bytes));
	assert(service.metadata_bytes == table_bytes);
	StableSlotReservationBinding{InterfacePort} binding;
	assert(!service.bind_arena(&net.interfaces, 2, ledger_bytes - 1, &binding));
	assert(binding.service == null && service.metadata_bytes == table_bytes);
	assert(service.bind_arena(&net.interfaces, 2, ledger_bytes, &binding));
	assert(service.metadata_bytes == table_bytes + ledger_bytes);
	usz reserved;
	usz reported_ledger_bytes;
	assert(service.lifecycle(&binding, &reserved, &reported_ledger_bytes));
	assert(reserved == 0 && reported_ledger_bytes == ledger_bytes);
	assert(service.unbind_arena(&binding));
	assert(service.metadata_bytes == table_bytes);
	service.free();
}

fn void stable_slot_execution_budget_is_shared_across_lazy_services() @test
{
	DeltaNetExecution execution;
	execution.allocator = mem;
	execution.net.init();
	defer execution.net.free();
	usz graph_storage_bytes;
	assert(replicator_net_owned_bytes(&execution.net, &graph_storage_bytes));
	usz table_bytes = (usz)StableSlotReservationService{Port}::size
		+ 4 * (usz)StableSlotReservationRecord{Port}::size;
	usz entry_bytes = (usz)StableSlotReservationEntry{Port}::size;
	execution.config.max_metadata_bytes = graph_storage_bytes + table_bytes + entry_bytes;
	StableSlotReservationBinding{Port} port_binding;
	assert(execution.bind_port_reservation(&execution.net.ports, 1, &port_binding));
	assert(execution.reservation_metadata_committed == table_bytes + entry_bytes);
	usz committed_before_wire = execution.reservation_metadata_committed;
	assert(execution.wire_reservations == null);
	assert(execution.reservation_metadata_committed == committed_before_wire);
	assert(!execution.ensure_wire_reservations());
	assert(execution.wire_reservations == null);
	usz graph_storage_after;
	assert(replicator_net_owned_bytes(&execution.net, &graph_storage_after));
	assert(graph_storage_after == graph_storage_bytes);
	assert(execution.reservation_metadata_committed == committed_before_wire);
	assert(execution.unbind_port_reservation(&port_binding));
	assert(execution.reservation_metadata_committed == table_bytes);
	StableSlotReservationBinding{Port} reused;
	assert(execution.bind_port_reservation(&execution.net.ports, 1, &reused));
	assert(execution.unbind_port_reservation(&reused));
	execution.port_reservations.free();
	alloc::free(mem, execution.port_reservations);
	execution.port_reservations = null;
	execution.release_reservation_budget(table_bytes);
	assert(execution.ensure_wire_reservations());
	execution.wire_reservations.free();
	alloc::free(mem, execution.wire_reservations);
	execution.wire_reservations = null;
	execution.release_reservation_budget(table_bytes);
}

fn void stable_slot_execution_budget_includes_host_retained_bytes() @test
{
	DeltaNetExecution execution;
	execution.allocator = mem;
	execution.net.init();
	defer execution.net.free();
	if (catch execution.host.mutex.init()) { assert(false); }
	execution.host.owner = &execution.host;
	execution.host.initialized = true;
	defer execution.host.mutex.destroy();
	usz host_bytes = execution.host.retained_bytes();
	assert(host_bytes > 0);
	usz graph_storage_bytes;
	assert(replicator_net_owned_bytes(&execution.net, &graph_storage_bytes));
	usz table_bytes = (usz)StableSlotReservationService{Port}::size
		+ 4 * (usz)StableSlotReservationRecord{Port}::size;
	usz entry_bytes = (usz)StableSlotReservationEntry{Port}::size;
	execution.config.max_metadata_bytes = graph_storage_bytes + table_bytes + entry_bytes;
	StableSlotReservationBinding{Port} binding;
	assert(!execution.bind_port_reservation(&execution.net.ports, 1, &binding));
	assert(binding.service == null && execution.port_reservations == null);
	assert(execution.reservation_metadata_committed == 0);
	usz graph_storage_after;
	assert(replicator_net_owned_bytes(&execution.net, &graph_storage_after));
	assert(graph_storage_after == graph_storage_bytes);
}
