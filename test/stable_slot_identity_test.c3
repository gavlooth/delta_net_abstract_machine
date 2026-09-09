module delta_net_abstract_machine::stable_slot_arena;
import std::atomic::types;

fn void stable_slot_c08_identity_exhaustion_never_wraps_or_reuses() @test
{
	// Exercise the real issuer with local state, never the process-global counter.
	Atomic{ulong} issuer;
	issuer.store(ulong::max - 2);
	ulong final_identity = stable_slot_unique_identity_from(&issuer);
	assert(final_identity == ulong::max - 1);
	assert(issuer.load() == final_identity);
	for (usz attempt = 0; attempt < 4; attempt++)
	{
		assert(stable_slot_unique_identity_from(&issuer) == 0);
		assert(issuer.load() == final_identity,
			"Identity exhaustion must stay exhausted without wrapping or reusing an identity");
	}

	Atomic{ulong} max_issuer;
	max_issuer.store(ulong::max);
	for (usz attempt = 0; attempt < 4; attempt++)
	{
		assert(stable_slot_unique_identity_from(&max_issuer) == 0);
		assert(max_issuer.load() == ulong::max,
			"An issuer already at maximum must conservatively refuse without wrapping");
	}
}
