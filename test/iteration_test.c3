module delta_net_abstract_machine::runtime_contract_test;

import delta_net_abstract_machine;
import delta_net_abstract_machine::mitos;
import delta_net_abstract_machine::mitos_jit;
import delta_net_abstract_machine::mitos_mir;

fn void typed_empty_array_skips_callback_and_retains_element_type() @test
{
	assert_generic_and_jit_result(
		`main():
  items := arrayOf(I64)
  ignored := forEach(items, do(item of I64):
    1 / 0
  end)
  length(items)
end
`, "0"
	);
}

fn void foreach_large_pure_loop_has_bounded_stack_and_preserves_captures() @test
{
	DString source;
	source.init(mem);
	defer source.free();
	source.append_string("main():\n  bias := 42\n  items := arrayOf(I64");
	for (usz index = 0; index < 2048; index++) source.append_string(", 1");
	source.append_string(
		")\n  ignored := forEach(items, do(item of I64): item + bias end)\n  length(items)\nend\n"
	);
	assert_generic_and_jit_result(source.str_view(), "2048");
}

fn void array_access_preserves_order_and_checks_both_index_boundaries() @test
{
	assert_generic_and_jit_result(
		`main():
  items := arrayOf(I64, 7, 3, 9)
  length(items) * 1000 + at(items, 0) * 100 + at(items, 1) * 10 + at(items, 2)
end
`, "3739"
	);
	assert_generic_and_jit_failure_status(
		"main():\n  at(arrayOf(I64, 7), 0 - 1)\nend\n"
	);
	assert_generic_and_jit_failure_status(
		"main():\n  at(arrayOf(I64, 7), 1)\nend\n"
	);
}

fn void foreach_stateful_resume_preserves_iteration_order_and_remaining_work() @test
{
	assert_generic_only_result(
		`type Unit
effect Accumulate:
  digit(value of I64) of Unit
end
main():
  prefix := forEach(arrayOf(I64), do(item of I64): item end)
  handle forEach(arrayOf(I64, 1, 2, 3), do(item of I64) effect Accumulate:
    Accumulate.digit(item)
  end) with state := 0:
    Accumulate.digit(value of I64): resumeWithState(Unit(), state * 10 + value)
    return(value of Unit): state
  end
end
`, "123", mitos::DELTA_FEATURE_HANDLER_STATE
	);
}

fn void foreach_abort_discards_remaining_iterations() @test
{
	String source = `type Unit
effect Stop:
  item(value of I64) of Unit
end
main():
  handle forEach(arrayOf(I64, 7, 8, 9), do(item of I64) effect Stop:
    Stop.item(item)
  end):
    Stop.item(value of I64): value
    return(value of Unit): 0
  end
end
`;
	MitosParseResult parsed = mitos::parse_program(source, mem);
	defer parsed.deinit();
	assert(parsed.ok());
	DeltaProgramBuildResult lowered = mitos::lower_delta_program(&parsed.program, mem);
	defer lowered.deinit();
	assert(lowered.ok());
	DeltaRuntime runtime;
	runtime.init(1);
	TypedDeltaExecutionResult result = runtime.run(&lowered.program);
	assert(result.status == TYPED_DELTA_COMPLETE);
	assert(result.formatted == "7");
	result.deinit();
	assert(runtime.free());
}

fn void foreach_external_suspensions_resume_without_repeating_completed_elements() @test
{
	String source = `effect Console:
  item(value of I64) of I64
end
main():
  ignored := forEach(arrayOf(I64, 10, 20, 30), do(item of I64) effect Console:
    Console.item(item)
  end)
  42
end
`;
	MitosParseResult parsed = mitos::parse_program(source, mem);
	defer parsed.deinit();
	assert(parsed.ok());
	DeltaProgramBuildResult lowered = mitos::lower_delta_program(&parsed.program, mem);
	defer lowered.deinit();
	assert(lowered.ok());
	require_suspension(&lowered.program);
	SuspendHostContext host = {
		.effect = lowered.program.effects.operations[0].effect,
		.operation = lowered.program.effects.operations[0].id,
		.argument_count = 1,
		.expects_i64 = true,
		.expected_i64 = 10,
	};
	DeltaRuntime runtime;
	runtime.init(1);
	assert(runtime.register_host_handler(&lowered.program, 0, &suspend_host, &host));
	TypedDeltaExecutionResult current = runtime.run(&lowered.program);
	for (usz index = 0; index < 3; index++)
	{
		assert(current.status == TYPED_DELTA_SUSPENDED);
		assert(current.request.arguments[0].integer == (long)(index + 1) * 10);
		host.expected_i64 = (long)(index + 2) * 10;
		TypedDeltaExecutionResult next = runtime.resume(current.token, {
			.kind = HOST_VALUE_I64,
			.type_id = mitos::TYPE_ID_I64,
			.integer = (long)(index + 1) * 10,
		});
		current.deinit();
		current = next;
	}
	assert(current.status == TYPED_DELTA_COMPLETE);
	assert(current.formatted == "42");
	assert(host.calls == 3);
	current.deinit();
	assert(runtime.free());
}
