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
