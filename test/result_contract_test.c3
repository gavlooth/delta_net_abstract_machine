module delta_net_abstract_machine::result_contract_test;

import delta_net_abstract_machine;
import delta_net_abstract_machine::mitos;

fn void assert_result_rejected_at(String source, sz row) @private
{
	MitosParseResult parsed = mitos::parse_program(source, mem);
	defer parsed.deinit();
	assert(parsed.ok());
	DeltaProgramBuildResult lowered = mitos::lower_delta_program(&parsed.program, mem);
	defer lowered.deinit();
	assert(!lowered.ok());
	assert(lowered.diagnostics.len == 1);
	assert(lowered.diagnostics[0].span.start.row == row);
	assert(lowered.diagnostics[0].span.end.offset > lowered.diagnostics[0].span.start.offset);
}

fn void assert_result_execution(String source, bool succeeds, String expected = "") @private
{
	MitosParseResult parsed = mitos::parse_program(source, mem);
	defer parsed.deinit();
	assert(parsed.ok());
	DeltaProgramBuildResult lowered = mitos::lower_delta_program(&parsed.program, mem);
	defer lowered.deinit();
	assert(lowered.ok());
	DeltaRuntime runtime;
	runtime.init(1);
	defer runtime.free();
	TypedDeltaExecutionResult result = runtime.run(&lowered.program);
	defer result.deinit();
	if (succeeds)
	{
		assert(result.status == TYPED_DELTA_COMPLETE);
		assert(result.formatted == expected);
	}
	else
	{
		assert(result.status == TYPED_DELTA_FAILED);
		assert(result.diagnostics.len == 1);
	}
}

fn void declared_function_and_lambda_results_reject_known_contradictions() @test
{
	assert_result_rejected_at(
		`main() of I64:
  "wrong"
end
`, 2
	);
	assert_result_rejected_at(
		`main():
  f := do() of I64:
    "wrong"
  end
  f()
end
`, 3
	);
}

fn void result_proofs_follow_terminal_bindings_and_scalar_match_arms() @test
{
	assert_result_rejected_at(
		`main() of I64:
  value := "wrong"
  alias := value
  alias
end
`, 2
	);
	assert_result_rejected_at(
		`main() of I64:
  parallel:
    value := "wrong"
    zero := 0
    value
  end
end
`, 3
	);
	assert_result_rejected_at(
		`enum Choice:
  A
  B
end
main() of I64:
  match A():
    A: "wrong"
    B: 42
  end
end
`, 7
	);
}

fn void result_proofs_preserve_nominal_subtyping_and_declared_single_letter_types() @test
{
	assert_result_execution(
		`abstract A
type Child is A
main() of A:
  Child()
end
`, true, "Child"
	);
	assert_result_rejected_at(
		`abstract A
main() of A:
  "wrong"
end
`, 3
	);
	assert_result_rejected_at(
		`type Box:
  value of I64
end
main() of I64:
  Box(42)
end
`, 5
	);
}

fn void unknown_and_generic_results_still_fail_at_runtime() @test
{
	assert_result_execution(
		`bad(value) of I64:
  value
end
main():
  bad("wrong")
end
`, false
	);
	assert_result_execution(
		`bad(value of T) of T:
  "wrong"
end
main():
  bad(42)
end
`, false
	);
	assert_result_execution(
		`main():
  f := do(value) of I64:
    value
  end
  f("wrong")
end
`, false
	);
}

fn void result_proofs_do_not_treat_lifted_static_types_as_scalar_values() @test
{
	assert_result_execution(
		`type Box:
  value of I64
end
main() of Spread of Box:
  Box(spread(1, 2))
end
`, true, "spread(Box(1), Box(2))"
	);
	assert_result_execution(
		`enum Choice:
  A
  B
end
main() of Spread of I64:
  match spread(A(), B()):
    A: 41
    B: 42
  end
end
`, true, "spread(41, 42)"
	);
	assert_result_execution(
		`main() of Spread of I64:
  spread(1, 2) + 40
end
`, true, "spread(41, 42)"
	);
}

fn void result_proofs_respect_match_binder_shadowing() @test
{
	assert_result_execution(
		`enum Wrapped:
  Box(value of I64)
end
main() of I64:
  value := "outer"
  match Box(42):
    Box(value): value
  end
end
`, true, "42"
	);
}
