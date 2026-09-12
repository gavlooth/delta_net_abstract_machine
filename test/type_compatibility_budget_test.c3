module delta_net_abstract_machine::type_compatibility_budget_test;

import delta_net_abstract_machine;
import delta_net_abstract_machine::mitos;

struct CompatibilityQuota
{
	usz limit;
	usz used;
	usz peak;
}

fn bool reserve_compatibility_workspace(usz bytes, void* context)
{
	CompatibilityQuota* quota = (CompatibilityQuota*)context;
	if (bytes > quota.limit - quota.used) return false;
	quota.used += bytes;
	if (quota.used > quota.peak) quota.peak = quota.used;
	return true;
}

fn void release_compatibility_workspace(usz bytes, void* context)
{
	CompatibilityQuota* quota = (CompatibilityQuota*)context;
	assert(bytes <= quota.used);
	quota.used -= bytes;
}

fn void function_subtyping_honors_workspace_budget() @test
{
	MitosParseResult parsed = mitos::parse_program("main():\n  1\nend\n", mem);
	defer parsed.deinit();
	assert(parsed.ok());
	mitos::TypeRegistryBuildResult types = mitos::build_type_registry(&parsed.program, mem);
	defer types.deinit();
	assert(types.ok());
	mitos::EffectRegistryBuildResult effects = mitos::build_effect_registry(
		&parsed.program, &types.registry, mem
	);
	defer effects.deinit();
	assert(effects.ok());

	mitos::TypeId candidate = mitos::TYPE_ID_NEVER;
	mitos::TypeId expected = mitos::TYPE_ID_I64;
	for (usz depth = 0; depth < 2; depth++)
	{
		mitos::TypeId[1] candidate_parameters = { mitos::TYPE_ID_I64 };
		mitos::TypeId[1] expected_parameters = { mitos::TYPE_ID_I64 };
		mitos::TypeId next_candidate;
		mitos::TypeId next_expected;
		assert(mitos::intern_function_type(
			&types.registry, &effects.registry, candidate_parameters[..], candidate,
			null, &next_candidate
		));
		assert(mitos::intern_function_type(
			&types.registry, &effects.registry, expected_parameters[..], expected,
			null, &next_expected
		));
		candidate = next_candidate;
		expected = next_expected;
	}

	CompatibilityQuota quota = { .limit = usz::max };
	mitos::TypeCompatibilityBudget admitted = mitos::type_compatibility_budget(
		&types.registry, &reserve_compatibility_workspace,
		&release_compatibility_workspace, &quota);
	assert(mitos::type_is_subtype(&types.registry, candidate, expected, &admitted)
		== mitos::TypeCompatibilityResult.TYPE_COMPATIBLE);
	assert(quota.used == 0);

	// Refuse the observed peak without pinning frame sizes or allocation counts.
	// An implementation that proves this relation without workspace need not
	// manufacture an allocation merely to exercise the refusal path.
	if (quota.peak)
	{
		quota.limit = quota.peak - 1;
		mitos::TypeCompatibilityBudget constrained = mitos::type_compatibility_budget(
			&types.registry, &reserve_compatibility_workspace,
			&release_compatibility_workspace, &quota);
		assert(mitos::type_is_subtype(&types.registry, candidate, expected, &constrained)
			== mitos::TypeCompatibilityResult.TYPE_RESOURCE_EXHAUSTED);
		assert(quota.used == 0);
	}

	mitos::TypeCompatibilityBudget no_work = { .remaining = 0 };
	assert(mitos::type_is_subtype(&types.registry, candidate, expected, &no_work)
		== mitos::TypeCompatibilityResult.TYPE_RESOURCE_EXHAUSTED);
	assert(mitos::type_is_subtype(&types.registry, (mitos::TypeId)uint::max,
		mitos::TYPE_ID_I64, &no_work)
		== mitos::TypeCompatibilityResult.TYPE_INVALID_METADATA);

	// Scalar identity and disjointness do not need traversal admission.
	assert(mitos::type_is_subtype(&types.registry, mitos::TYPE_ID_I64,
		mitos::TYPE_ID_I64, &no_work) == mitos::TypeCompatibilityResult.TYPE_COMPATIBLE);
	assert(mitos::type_is_subtype(&types.registry, mitos::TYPE_ID_I64,
		mitos::TYPE_ID_BOOL, &no_work) == mitos::TypeCompatibilityResult.TYPE_MISMATCH);
}
