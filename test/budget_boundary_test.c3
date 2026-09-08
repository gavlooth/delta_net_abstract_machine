module delta_net_abstract_machine;

import delta_net_abstract_machine::mitos_storage;

fn void stable_slot_budget_boundary_counts_inline_and_ledger_once() @test
{
	Net net;
	net.init();
	defer net.free();
	usz storage_bytes;
	assert(mitos_storage::retained_bytes(&net.storage, &storage_bytes) == STORAGE_OK);
	NetLifecycleSnapshot before = net.lifecycle_snapshot();
	usz budget_before;
	assert(replicator_net_owned_bytes(&net, &budget_before));
	assert(budget_before == before.retained_bytes
		+ before.arena_inline_bytes + storage_bytes);

	ulong execution = 0xB0D6E7;
	usz ledger_bytes = (usz)StableSlotReservationLedger{InterfacePort}::size
		+ 2 * (usz)StableSlotReservationEntry{InterfacePort}::size;
	assert(!net.interfaces.reservation_ledger_init(execution, 2, ledger_bytes - 1));
	usz failed_budget;
	assert(replicator_net_owned_bytes(&net, &failed_budget));
	assert(failed_budget == budget_before);
	NetLifecycleSnapshot failed = net.lifecycle_snapshot();
	assert(failed.reservation_ledger_bytes == 0);
	assert(net.interfaces.reservation_ledger_init(execution, 2, ledger_bytes));
	usz budget_after;
	assert(replicator_net_owned_bytes(&net, &budget_after));
	assert(budget_after == budget_before + ledger_bytes);
	NetLifecycleSnapshot enabled = net.lifecycle_snapshot();
	assert(enabled.arena_inline_bytes == before.arena_inline_bytes);
	assert(enabled.reservation_ledger_bytes == ledger_bytes);
	assert(net.interfaces.reservation_ledger_free());
}
