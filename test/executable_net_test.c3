module delta_net_abstract_machine::executable_net_test;

import delta_net_abstract_machine;
import delta_net_abstract_machine::mitos;
import std::io;

fn void assert_net_result(String source, String expected,
 DeltaReductionStatus expected_status = DELTA_REDUCTION_DONE) @private
{
 mitos::MitosParseResult parsed = mitos::parse_program(source, mem);
 defer parsed.deinit();
 assert(parsed.ok());
 mitos::DeltaProgramBuildResult lowered = mitos::lower_delta_program(&parsed.program, mem);
 defer lowered.deinit();
 assert(lowered.ok());
 DeltaNetCompileResult compiled = delta_net_abstract_machine::compile_delta_nets(&lowered.program, &parsed.program, mem);
 defer compiled.deinit();
 foreach (diagnostic : compiled.diagnostics) { io::eprintfn("net compile: %s", diagnostic.message); }
 assert(compiled.ok());
 DeltaNetExecution execution;
 defer execution.deinit();
 bool initialized = execution.init(&lowered.program, &compiled.image, mem);
 if (!initialized) { io::eprintfn("net initialization: %s", execution.runtime.diagnostic.message); }
 assert(initialized);
 DeltaReductionStatus status = execution.drive();
 if (status != expected_status)
 {
  io::eprintfn("net reduction: %s; %s", execution.reduction.diagnostic, execution.runtime.diagnostic.message);
 }
 assert(status == expected_status);
 if (status != DELTA_REDUCTION_DONE) { return; }
 if (execution.formatted != expected) { io::eprintfn("net result: %s; expected: %s", execution.formatted, expected); }
 assert(execution.formatted == expected);
 // This is an architectural execution contract: calling a source method must
 // perform substitution in the graph, not evaluate a body and reify its value.
 assert(execution.reduction.counters.beta > 0);
}

fn void source_calls_compute_by_fan_substitution() @test
{
 assert_net_result("double(value of I64) of I64:\n value + value\nend\nmain() of I64:\n double(21)\nend\n", "42");
}

fn void closed_lambda_captures_keep_spread_correlation() @test
{
 assert_net_result("main():\n shared := spread(1, 2)\n action := do(delta): shared + delta end\n gather(action(20) + action(20))\nend\n", "[42, 44]");
}

fn void dynamic_result_failure_releases_execution_safely() @test
{
 assert_net_result("bad(value) of I64:\n value\nend\nmain():\n bad(\"wrong\")\nend\n",
  "", DELTA_REDUCTION_RULE_ERROR);
}

fn void handler_return_binds_complete_effectful_spread() @test
{
 assert_net_result(`effect Reader:
 read() of I64
end
main():
 action := do(value of I64) of I64 effect Reader:
  Reader.read() + value
 end
 handle action(spread(1, 2)):
  Reader.read(): resume(40)
  return(value of Spread of I64): value
 end
end
`, "spread(41, 42)");
}
