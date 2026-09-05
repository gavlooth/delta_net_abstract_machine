#!/usr/bin/env python3
"""Process-isolated Hypothesis assurance harness for the Mitos CLI."""

from __future__ import annotations

import argparse
import hashlib
import os
from pathlib import Path
import threading
import shlex
import signal
import subprocess
import sys
import tempfile
import time
from dataclasses import dataclass
from typing import Any, Callable, Sequence


REPOSITORY = Path(__file__).resolve().parents[2]
DEFAULT_EXECUTABLE = REPOSITORY / "build" / "mitos"
DEFAULT_FAILURE_DIR = Path(tempfile.gettempdir()) / "mitos-fuzz-failures"
EXIT_DISCOVERY = 1
EXIT_MISUSE = 2
ARTIFACT_BYTES = 64 * 1024 * 1024
EXIT_HARNESS = 3
REPORT_BYTES = 64 * 1024
FAILURE_REPORT_BYTES = 4 * 1024 * 1024
MAX_STATEFUL_STEPS = 256
PROGRAM_FAMILIES = (
    "arithmetic",
    "effect_abort",
    "effect_multi",
    "effect_parallel",
    "storage_string",
    "storage_record",
)

SANITIZER_MARKERS = (
    b"AddressSanitizer",
    b"UndefinedBehaviorSanitizer",
    b"MemorySanitizer",
    b"ThreadSanitizer",
    b"LeakSanitizer",
    b"runtime error:",
)

class HarnessError(RuntimeError):
    """An environment or harness problem, rather than a Mitos discovery."""


@dataclass(frozen=True)
class ProgramCase:
    source: str
    parallel: bool
    family: str
    repl: str
    repl_expected: tuple[str, ...]

@dataclass(frozen=True)
class CommandResult:
    command: tuple[str, ...]
    returncode: int | None
    stdout: bytes
    stderr: bytes
    timed_out: bool = False
    output_truncated: bool = False

@dataclass(frozen=True)
class FailureRecord:
    mode: str
    reason: str
    case: ProgramCase
    history: tuple[CommandResult, ...]
    artifact: bytes | None = None


class DiscoveredFailure(AssertionError):
    def __init__(self, record: FailureRecord):
        super().__init__(record.reason)
        self.record = record


@dataclass(frozen=True)
class Options:
    executable: Path
    timeout: float
    memory_mb: int | None
    failure_dir: Path
    seed: int
    max_examples: int
    workers: tuple[int, ...]
    steps: int = 12
    verbose: bool = False


class Executor:
    def __init__(self, options: Options):
        self.options = options

    def invoke(self, *arguments: str, input_data: bytes | None = None) -> CommandResult:
        command = (str(self.options.executable), *arguments)
        preexec_fn = _resource_limiter(self.options.memory_mb)
        process: Any | None = None
        try:
            process = subprocess.Popen(
                command,
                cwd=REPOSITORY,
                stdin=subprocess.PIPE if input_data is not None else subprocess.DEVNULL,
                stdout=subprocess.PIPE,
                stderr=subprocess.PIPE,
                start_new_session=True,
                preexec_fn=preexec_fn,
            )
            if input_data is not None and process.stdin is not None:
                try:
                    process.stdin.write(input_data)
                except (BrokenPipeError, OSError, ValueError):
                    pass
                finally:
                    try:
                        process.stdin.close()
                    except (BrokenPipeError, OSError, ValueError):
                        pass
            stdout, stderr, timed_out, output_truncated = _bounded_communicate(
                process, self.options.timeout
            )
        except (OSError, subprocess.SubprocessError) as error:
            if process is not None:
                _cleanup_process(process)
            raise HarnessError(f"could not start {self.options.executable}: {error}") from error
        except BaseException:
            if process is not None:
                _cleanup_process(process)
            raise
        assert process is not None
        return CommandResult(
            command,
            None if timed_out else process.returncode,
            stdout,
            stderr,
            timed_out=timed_out,
            output_truncated=output_truncated,
        )


def _kill_process(process: Any) -> None:
    try:
        if os.name == "posix":
            os.killpg(process.pid, signal.SIGKILL)
        else:
            process.kill()
    except (OSError, ProcessLookupError):
        pass


def _bounded_communicate(process: Any, timeout: float) -> tuple[bytes, bytes, bool, bool]:
    outputs = [bytearray(), bytearray()]
    truncated = [False]
    finished = [threading.Event(), threading.Event()]
    streams = ((process.stdout, 0), (process.stderr, 1))


    def drain(stream: Any, index: int, done: threading.Event) -> None:
        try:
            while True:
                chunk = stream.read(65536)
                if not chunk:
                    break
                space = REPORT_BYTES - len(outputs[index])
                if len(chunk) > space:
                    truncated[0] = True
                if space > 0:
                    outputs[index].extend(chunk[:space])
        except (OSError, ValueError):
            pass
        finally:
            done.set()

    threads = []
    for stream, index in streams:
        if stream is None:
            finished[index].set()
            continue
        thread = threading.Thread(
            target=drain,
            args=(stream, index, finished[index]),
            daemon=True,
        )
        thread.start()
        threads.append(thread)

    timed_out = False
    deadline = time.monotonic() + timeout
    try:
        while process.poll() is None or not all(done.is_set() for done in finished):
            remaining = deadline - time.monotonic()
            if remaining <= 0:
                timed_out = True
                _kill_process(process)
                break
            time.sleep(min(0.01, remaining))

        if timed_out:
            try:
                process.wait(timeout=1.0)
            except subprocess.TimeoutExpired:
                _kill_process(process)
                process.wait()
        else:
            process.wait()
    except BaseException:
        _kill_process(process)
        try:
            process.wait(timeout=1.0)
        except subprocess.TimeoutExpired:
            process.kill()
            process.wait()
        raise
    finally:
        for thread in threads:
            thread.join(timeout=1.0)
        for stream, _ in streams:
            if stream is not None:
                stream.close()
    return bytes(outputs[0]), bytes(outputs[1]), timed_out, truncated[0]
def _cleanup_process(process: Any) -> None:
    _kill_process(process)
    try:
        process.wait()
    except BaseException:
        pass
    for stream in (process.stdin, process.stdout, process.stderr):
        if stream is not None:
            try:
                stream.close()
            except BaseException:
                pass


def _resource_limiter(memory_mb: int | None) -> Callable[[], None] | None:
    if memory_mb is None or os.name != "posix":
        return None
    try:
        import resource
    except ImportError:
        return None

    limit = memory_mb * 1024 * 1024

    def apply_limits() -> None:
        resource.setrlimit(resource.RLIMIT_AS, (limit, limit))
        resource.setrlimit(resource.RLIMIT_CORE, (0, 0))

    return apply_limits


def _load_hypothesis() -> dict[str, Any]:
    try:
        from hypothesis import HealthCheck, given, seed, settings, strategies
        from hypothesis.stateful import (
            RuleBasedStateMachine,
            initialize,
            precondition,
            rule,
            run_state_machine_as_test,
        )
    except ImportError as error:
        raise HarnessError(
            "Hypothesis is required; install tools/fuzz/requirements.txt in an isolated Python environment"
        ) from error
    return {
        "HealthCheck": HealthCheck,
        "given": given,
        "seed": seed,
        "settings": settings,
        "st": strategies,
        "RuleBasedStateMachine": RuleBasedStateMachine,
        "initialize": initialize,
        "precondition": precondition,
        "rule": rule,
        "run_state_machine_as_test": run_state_machine_as_test,
    }


def _render_expression(node: int | tuple[str, Any, Any]) -> str:
    if isinstance(node, int):
        return str(node)
    operator, left, right = node
    return f"({_render_expression(left)} {operator} {_render_expression(right)})"


def _mitos_string(value: str) -> str:
    escaped = (
        value.replace("\\", "\\\\")
        .replace('"', '\\"')
        .replace("\n", "\\n")
        .replace("\r", "\\r")
        .replace("\t", "\\t")
    )
    return f'"{escaped}"'


def _numeric_repl(first: int, second: int) -> str:
    return (
        f"x of I64 := {first}\n"
        "x\n"
        ":clear\n"
        f"x of I64 := {second}\n"
        "x\n"
        ":quit\n"
    )

def _numeric_repl_expected(first: int, second: int) -> tuple[str, ...]:
    return (str(first), str(first), str(second), str(second))


def _program_strategy(
    st: Any,
    seed_salt: int = 0,
    family_name: str | None = None,
) -> Any:
    offset = seed_salt % 41
    atom = st.integers(min_value=-20, max_value=20).map(
        lambda value: ((value + 20 + offset) % 41) - 20
    )
    expression = st.recursive(
        atom,
        lambda inner: st.one_of(
            st.tuples(st.sampled_from(("+", "-")), inner, inner),
            st.tuples(st.just("*"), atom, atom),
        ),
        max_leaves=8,
    )
    text = st.sampled_from(("alpha", "beta", "gamma", "left", "right", "line\n"))
    if family_name is None:
        family = st.sampled_from(PROGRAM_FAMILIES)
    else:
        if family_name not in PROGRAM_FAMILIES:
            raise ValueError(f"unknown program family: {family_name}")
        family = st.just(family_name)

    @st.composite
    def programs(draw: Any) -> ProgramCase:
        selected = draw(family)
        first = draw(atom)
        second = draw(atom)
        if selected == "effect_abort":
            source = "\n".join(
                (
                    "effect Abort:",
                    "  abort(message of String) of I64",
                    "end",
                    "",
                    "main():",
                    f'  handle Abort.abort("abort") + ({first}):',
                    f"    Abort.abort(message of String): {second}",
                    "    return(value of I64): value",
                    "  end",
                    "end",
                    "",
                )
            )
            repl = "\n".join(
                (
                    "effect Abort:",
                    "  abort(message of String) of I64",
                    "end",
                    f'x of I64 := handle Abort.abort("abort") + ({first}):',
                    f"  Abort.abort(message of String): {second}",
                    "  return(value of I64): value",
                    "end",
                    "x",
                    ":clear",
                    "effect Abort:",
                    "  abort(message of String) of I64",
                    "end",
                    f'y of I64 := handle Abort.abort("again") + ({second}):',
                    f"  Abort.abort(message of String): {first}",
                    "  return(value of I64): value",
                    "end",
                    "y",
                    ":quit",
                    "",
                )
            )
            return ProgramCase(
                source,
                False,
                selected,
                repl,
                (str(second), str(second), str(first), str(first)),
            )
        if selected == "effect_multi":
            source = "\n".join(
                (
                    "effect Choice:",
                    "  multi choose(label of String) of I64",
                    "end",
                    "",
                    "main():",
                    '  handle Choice.choose("choice"):',
                    f"    Choice.choose(label of String): resume({first}) + resume({second})",
                    "    return(value of I64): value",
                    "  end",
                    "end",
                    "",
                )
            )
            repl = "\n".join(
                (
                    "effect Choice:",
                    "  multi choose(label of String) of I64",
                    "end",
                    'x of I64 := handle Choice.choose("choice"):',
                    f"  Choice.choose(label of String): resume({first}) + resume({second})",
                    "  return(value of I64): value",
                    "end",
                    "x",
                    ":clear",
                    "effect Choice:",
                    "  multi choose(label of String) of I64",
                    "end",
                    'y of I64 := handle Choice.choose("again"):',
                    f"  Choice.choose(label of String): resume({second}) + resume({first})",
                    "  return(value of I64): value",
                    "end",
                    "y",
                    ":quit",
                    "",
                )
            )
            total = first + second
            return ProgramCase(
                source,
                False,
                selected,
                repl,
                (str(total), str(total), str(total), str(total)),
            )
        if selected == "effect_parallel":
            source = "\n".join(
                (
                    "effect Reader:",
                    "  read() of I64",
                    "end",
                    "",
                    "main():",
                    "  handle parallel:",
                    "    left := Reader.read()",
                    "    right := Reader.read()",
                    "    left + right",
                    "  end:",
                    f"    Reader.read(): resume({first})",
                    "    return(value of I64): value",
                    "  end",
                    "end",
                    "",
                )
            )
            repl = "\n".join(
                (
                    "effect Reader:",
                    "  read() of I64",
                    "end",
                    'x of I64 := handle parallel:',
                    "  left := Reader.read()",
                    "  right := Reader.read()",
                    "  left + right",
                    "end:",
                    f"  Reader.read(): resume({first})",
                    "  return(value of I64): value",
                    "end",
                    "x",
                    ":clear",
                    "effect Reader:",
                    "  read() of I64",
                    "end",
                    'y of I64 := handle parallel:',
                    "  left := Reader.read()",
                    "  right := Reader.read()",
                    "  left + right",
                    "end:",
                    f"  Reader.read(): resume({second})",
                    "  return(value of I64): value",
                    "end",
                    "y",
                    ":quit",
                    "",
                )
            )
            return ProgramCase(
                source,
                True,
                selected,
                repl,
                (str(first * 2), str(first * 2), str(second * 2), str(second * 2)),
            )
        if selected == "storage_string":
            values = draw(st.lists(text, min_size=2, max_size=4, unique=True))
            literals = ", ".join(_mitos_string(value) for value in values)
            source = "\n".join(("main():", f"  gather(spread({literals}))", "end", ""))
            repl = (
                f"value := {_mitos_string(values[0])}\n"
                "value\n"
                ":clear\n"
                f"value := {_mitos_string(values[-1])}\n"
                "value\n"
                ":quit\n"
            )
            return ProgramCase(
                source,
                False,
                selected,
                repl,
                (
                    _mitos_string(values[0]),
                    _mitos_string(values[0]),
                    _mitos_string(values[-1]),
                    _mitos_string(values[-1]),
                ),
            )
        if selected == "storage_record":
            values = draw(st.lists(text, min_size=2, max_size=4, unique=True))
            literals = ", ".join(f"Item({_mitos_string(value)})" for value in values)
            declaration = "\n".join(("enum Box:", "  Item(value of String)", "end"))
            source = "\n".join(
                (declaration, "", "main():", f"  gather(spread({literals}))", "end", "")
            )
            repl = "\n".join(
                (
                    declaration,
                    f"value := Item({_mitos_string(values[0])})",
                    "value",
                    ":clear",
                    declaration,
                    f"value := Item({_mitos_string(values[-1])})",
                    "value",
                    ":quit",
                    "",
                )
            )
            return ProgramCase(
                source,
                False,
                selected,
                repl,
                (
                    f"Item({_mitos_string(values[0])})",
                    f"Item({_mitos_string(values[0])})",
                    f"Item({_mitos_string(values[-1])})",
                    f"Item({_mitos_string(values[-1])})",
                ),
            )

        parallel = draw(st.booleans())
        pairs = draw(st.lists(st.tuples(expression, expression), min_size=2, max_size=4))
        lines = [
            "combine(left of I64, right of I64) of I64:",
            "  left + right",
            "end",
            "",
            "main():",
        ]
        if parallel:
            lines.append("  parallel:")
            for index, (left, right) in enumerate(pairs):
                lines.append(
                    f"    value{index} := combine({_render_expression(left)}, {_render_expression(right)})"
                )
            result = " + ".join(f"value{index}" for index in range(len(pairs)))
            lines.extend((f"    {result}", "  end", "end", ""))
        else:
            left, right = pairs[0]
            other_left, other_right = pairs[1]
            lines.extend(
                (
                    f"  left := combine({_render_expression(left)}, {_render_expression(right)})",
                    f"  right := combine({_render_expression(other_left)}, {_render_expression(other_right)})",
                    "  combine(left, right)",
                    "end",
                    "",
                )
            )
        return ProgramCase(
            "\n".join(lines),
            parallel,
            selected,
            _numeric_repl(first, second),
            _numeric_repl_expected(first, second),
        )

    return programs()


def _normalized_output(result: CommandResult) -> bytes:
    return result.stdout.rstrip(b"\r\n")


def _missing_repl_value(output: bytes, expected: Sequence[str]) -> str | None:
    cursor = 0
    for value in expected:
        marker = value.encode("utf-8") + b"\n"
        position = output.find(marker, cursor)
        if position < 0:
            return value
        cursor = position + len(marker)
    return None
def _signal_reason(result: CommandResult) -> str | None:
    if result.returncode is not None and result.returncode < 0:
        number = -result.returncode
        try:
            name = signal.Signals(number).name
        except ValueError:
            name = f"signal {number}"
        return f"{shlex.join(result.command)} terminated by {name}"
    return None


def _sanitizer_reason(result: CommandResult) -> str | None:
    for marker in SANITIZER_MARKERS:
        if marker in result.stderr:
            return (
                f"{shlex.join(result.command)} reported "
                f"{marker.decode(errors='replace')}"
            )
    return None




def _bounded_read(path: Path, limit: int) -> bytes | None:
    try:
        with path.open("rb") as stream:
            data = stream.read(limit + 1)
    except OSError:
        return None
    return data if len(data) <= limit else None


def _snapshot(path: Path | None) -> bytes | None:
    if path is None or not path.is_file():
        return None
    return _bounded_read(path, ARTIFACT_BYTES)


def _raise_failure(
    mode: str,
    reason: str,
    case: ProgramCase,
    history: Sequence[CommandResult],
    artifact: Path | None = None,
) -> None:
    raise DiscoveredFailure(
        FailureRecord(mode, reason, case, tuple(history), _snapshot(artifact))
    )


def _require_success(
    mode: str,
    label: str,
    result: CommandResult,
    case: ProgramCase,
    history: Sequence[CommandResult],
    artifact: Path | None = None,
) -> bytes:
    if result.output_truncated:
        _raise_failure(
            mode,
            f"{label} emitted more than the {REPORT_BYTES}-byte capture limit",
            case,
            history,
            artifact,
        )
    if result.timed_out:
        _raise_failure(
            mode,
            f"{label} exceeded the configured per-command timeout",
            case,
            history,
            artifact,
        )
    signalled = _signal_reason(result)
    if signalled is not None:
        _raise_failure(mode, f"{label}: {signalled}", case, history, artifact)
    sanitizer = _sanitizer_reason(result)
    if sanitizer is not None:
        _raise_failure(mode, f"{label}: {sanitizer}", case, history, artifact)
    if result.returncode != 0:
        _raise_failure(
            mode,
            f"{label} rejected a generated valid program with exit {result.returncode}",
            case,
            history,
            artifact,
        )
    return _normalized_output(result)

def _require_repl_success(
    mode: str,
    label: str,
    result: CommandResult,
    case: ProgramCase,
    history: Sequence[CommandResult],
    artifact: Path | None = None,
    expected: Sequence[str] = (),
) -> bytes:
    output = _require_success(mode, label, result, case, history, artifact)
    if result.stderr.strip():
        _raise_failure(mode, f"{label} emitted REPL diagnostics", case, history, artifact)
    missing = _missing_repl_value(output, expected)
    if missing is not None:
        _raise_failure(mode, f"{label} omitted expected value {missing!r}", case, history, artifact)
    return output


def _differential_case(case: ProgramCase, executor: Executor) -> None:
    history: list[CommandResult] = []
    with tempfile.TemporaryDirectory(prefix="mitos-hypothesis-") as temporary:
        root = Path(temporary)
        source = root / "case.mitos"
        artifact = root / "case.aot"
        source.write_text(case.source, encoding="utf-8")

        checked = executor.invoke("check", str(source))
        history.append(checked)
        _require_success("differential", "check", checked, case, history)

        observed: list[tuple[str, bytes]] = []
        workers = executor.options.workers if case.parallel else executor.options.workers[:1]
        for worker_count in workers:
            result = executor.invoke("run", str(source), "--threads", str(worker_count))
            history.append(result)
            output = _require_success(
                "differential", f"generic Delta ({worker_count} workers)", result, case, history
            )
            observed.append((f"generic Delta ({worker_count} workers)", output))
            if case.parallel:
                replay = executor.invoke("run", str(source), "--threads", str(worker_count))
                history.append(replay)
                replay_output = _require_success(
                    "differential",
                    f"parallel replay ({worker_count} workers)",
                    replay,
                    case,
                    history,
                )
                if replay_output != output:
                    _raise_failure(
                        "differential",
                        f"parallel replay mismatch at {worker_count} workers",
                        case,
                        history,
                        artifact,
                    )

        jit = executor.invoke("jit", str(source))
        history.append(jit)
        observed.append(("MIR JIT", _require_success("differential", "MIR JIT", jit, case, history)))

        created = executor.invoke("aot", str(source), str(artifact))
        history.append(created)
        _require_success("differential", "AOT creation", created, case, history, artifact)

        if _bounded_read(artifact, ARTIFACT_BYTES) is None:
            _raise_failure(
                "differential",
                f"AOT creation did not retain an artifact within {ARTIFACT_BYTES} bytes",
                case,
                history,
                artifact,
            )

        aot = executor.invoke("aot-run", str(artifact))
        history.append(aot)
        observed.append(
            ("AOT round-trip", _require_success("differential", "AOT execution", aot, case, history, artifact))
        )

        repl_outputs: list[bytes] = []
        for attempt in range(2):
            repl = executor.invoke("repl", input_data=case.repl.encode("utf-8"))
            history.append(repl)
            repl_outputs.append(
                _require_repl_success(
                    "differential",
                    f"REPL lifecycle replay {attempt + 1}",
                    repl,
                    case,
                    history,
                    artifact,
                    case.repl_expected,
                )
            )
        if repl_outputs[0] != repl_outputs[1]:
            _raise_failure(
                "differential",
                "REPL lifecycle replay was nondeterministic",
                case,
                history,
                artifact,
            )

        reference_label, reference = observed[0]
        for label, output in observed[1:]:
            if output != reference:
                _raise_failure(
                    "differential",
                    f"backend mismatch: {reference_label} produced {reference!r}, {label} produced {output!r}",
                    case,
                    history,
                    artifact,
                )


def _run_differential(options: Options, hypothesis: dict[str, Any]) -> FailureRecord | None:
    failures: list[FailureRecord] = []
    executor = Executor(options)

    def property_test(case: ProgramCase) -> None:
        try:
            _differential_case(case, executor)
        except DiscoveredFailure as failure:
            failures[:] = [failure.record]
            raise

    test = hypothesis["given"](case=_program_strategy(hypothesis["st"]))(property_test)
    test = hypothesis["settings"](
        max_examples=options.max_examples,
        deadline=None,
        database=None,
        suppress_health_check=(hypothesis["HealthCheck"].too_slow,),
    )(test)
    test = hypothesis["seed"](options.seed)(test)
    try:
        test()
    except BaseException as error:
        if failures:
            return failures[-1]
        raise HarnessError(f"Hypothesis differential run failed internally: {error}") from error
    return None


def _make_state_machine(
    options: Options,
    hypothesis: dict[str, Any],
    failures: list[FailureRecord],
    family_name: str | None = None,
) -> type[Any]:
    st = hypothesis["st"]
    RuleBasedStateMachine = hypothesis["RuleBasedStateMachine"]
    initialize = hypothesis["initialize"]
    precondition = hypothesis["precondition"]
    rule = hypothesis["rule"]
    cases = _program_strategy(st, options.seed, family_name)
    worker_counts = st.sampled_from(options.workers)

    class MitosStateMachine(RuleBasedStateMachine):
        def __init__(self) -> None:
            super().__init__()
            self.options = options
            self.temporary = tempfile.TemporaryDirectory(prefix="mitos-stateful-")
            self.root = Path(self.temporary.name)
            self.source_path = self.root / "case.mitos"
            self.artifact_path = self.root / "case.aot"
            self.case: ProgramCase | None = None
            self.history: list[CommandResult] = []
            self.reference: tuple[str, bytes] | None = None
            self.has_artifact = False
            self.artifact_mutated = False
            self.executor = Executor(options)

        def teardown(self) -> None:
            self.temporary.cleanup()

        def fail(self, reason: str) -> None:
            assert self.case is not None
            record = FailureRecord(
                "stateful",
                reason,
                self.case,
                tuple(self.history),
                _snapshot(self.artifact_path if self.has_artifact else None),
            )
            failures[:] = [record]
            raise DiscoveredFailure(record)

        def command(
            self,
            label: str,
            *arguments: str,
            valid: bool = True,
            input_data: bytes | None = None,
        ) -> CommandResult:
            result = self.executor.invoke(*arguments, input_data=input_data)
            self.history.append(result)
            if result.output_truncated:
                self.fail(f"{label} exceeded the {REPORT_BYTES}-byte capture limit")
            if result.timed_out:
                self.fail(f"{label} exceeded the configured subprocess timeout")
            signalled = _signal_reason(result)
            if signalled is not None:
                self.fail(f"{label}: {signalled}")
            sanitizer = _sanitizer_reason(result)
            if sanitizer is not None:
                self.fail(f"{label}: {sanitizer}")
            if valid and result.returncode != 0:
                self.fail(f"{label} failed with exit {result.returncode}")
            return result

        def observe(self, label: str, result: CommandResult) -> None:
            output = _normalized_output(result)
            if self.reference is None:
                self.reference = (label, output)
                return
            reference_label, reference = self.reference
            if output != reference:
                self.fail(
                    f"backend mismatch: {reference_label} produced {reference!r}, "
                    f"{label} produced {output!r}"
                )

        def cover_required_lifecycle(self) -> None:
            assert self.case is not None
            self.check()
            workers = self.options.workers if self.case.parallel else self.options.workers[:1]
            for worker_count in workers:
                self.run(worker_count)
                if self.case.parallel:
                    self.replay_parallel(worker_count)
            self.jit()
            self.create_aot()
            self.execute_aot()
            self.repl_lifecycle()
            self.mutate_and_execute("flip", 0, 1)
            self.recreate_aot()
            self.execute_aot()
            self.mutate_and_execute("obsolete-major", 0, 0)
            self.recreate_aot()
            self.execute_aot()


        @initialize(case=cases)
        def create_source(self, case: ProgramCase) -> None:
            self.case = case
            self.source_path.write_text(case.source, encoding="utf-8")
            self.cover_required_lifecycle()

        @rule()
        def check(self) -> None:
            self.command("check", "check", str(self.source_path))

        @rule(workers=worker_counts)
        def run(self, workers: int) -> None:
            result = self.command(
                f"generic Delta ({workers} workers)",
                "run",
                str(self.source_path),
                "--threads",
                str(workers),
            )
            self.observe(f"generic Delta ({workers} workers)", result)

        @precondition(lambda self: self.case is not None and self.case.parallel)
        @rule(workers=worker_counts)
        def replay_parallel(self, workers: int) -> None:
            outputs = []
            for attempt in range(2):
                result = self.command(
                    f"parallel replay {attempt + 1} ({workers} workers)",
                    "run",
                    str(self.source_path),
                    "--threads",
                    str(workers),
                )
                outputs.append(_normalized_output(result))
            if outputs[0] != outputs[1]:
                self.fail(f"parallel replay was nondeterministic at {workers} workers")
            self.observe(f"parallel replay ({workers} workers)", result)

        @rule()
        def repl_lifecycle(self) -> None:
            assert self.case is not None
            outputs = []
            for attempt in range(2):
                result = self.command(
                    f"REPL lifecycle replay {attempt + 1}",
                    "repl",
                    input_data=self.case.repl.encode("utf-8"),
                )
                if result.stderr.strip():
                    self.fail(f"REPL lifecycle replay {attempt + 1} emitted diagnostics")
                missing = _missing_repl_value(_normalized_output(result), self.case.repl_expected)
                if missing is not None:
                    self.fail(
                        f"REPL lifecycle replay {attempt + 1} omitted expected value {missing!r}"
                    )
                outputs.append(_normalized_output(result))
            if outputs[0] != outputs[1]:
                self.fail("REPL lifecycle replay was nondeterministic")

        @rule()
        def jit(self) -> None:
            result = self.command("MIR JIT", "jit", str(self.source_path))
            self.observe("MIR JIT", result)

        @rule()
        def create_aot(self) -> None:
            self.command("AOT creation", "aot", str(self.source_path), str(self.artifact_path))
            if _bounded_read(self.artifact_path, ARTIFACT_BYTES) is None:
                self.fail(f"AOT creation did not retain an artifact within {ARTIFACT_BYTES} bytes")
            self.has_artifact = True
            self.artifact_mutated = False

        @precondition(lambda self: self.has_artifact)
        @rule()
        def recreate_aot(self) -> None:
            self.command("AOT recreation", "aot", str(self.source_path), str(self.artifact_path))
            if _bounded_read(self.artifact_path, ARTIFACT_BYTES) is None:
                self.fail(f"AOT recreation did not retain an artifact within {ARTIFACT_BYTES} bytes")
            self.artifact_mutated = False

        @precondition(lambda self: self.has_artifact)
        @rule()
        def execute_aot(self) -> None:
            result = self.command(
                "AOT execution",
                "aot-run",
                str(self.artifact_path),
                valid=not self.artifact_mutated,
            )
            if not self.artifact_mutated:
                self.observe("AOT round-trip", result)

        @precondition(lambda self: self.has_artifact)
        @rule(
            kind=st.sampled_from(("flip", "truncate", "append", "zero", "obsolete-major")),
            index=st.integers(min_value=0, max_value=ARTIFACT_BYTES - 1),
            value=st.integers(min_value=0, max_value=255),
        )
        def mutate_and_execute(self, kind: str, index: int, value: int) -> None:
            raw = _bounded_read(self.artifact_path, ARTIFACT_BYTES)
            if raw is None:
                self.fail(f"AOT artifact is missing or exceeds {ARTIFACT_BYTES} bytes")
            if self.reference is None:
                baseline = self.command(
                    "baseline before AOT mutation",
                    "run",
                    str(self.source_path),
                    "--threads",
                    "1",
                )
                self.observe("baseline before AOT mutation", baseline)
            assert self.reference is not None
            expected_output = self.reference[1]
            data = bytearray(raw)
            if kind == "obsolete-major":
                data[8:12] = (4).to_bytes(4, "little")
            elif kind == "append" or not data:
                data.extend(bytes((value,)) * (index % 8 + 1))
            elif kind == "truncate":
                del data[-(index % min(len(data), 32) + 1) :]
            elif kind == "zero":
                start = index % len(data)
                stop = min(len(data), start + value % 8 + 1)
                data[start:stop] = b"\0" * (stop - start)
            else:
                data[index % len(data)] ^= 1 << (value % 8)
            self.artifact_path.write_bytes(data)
            self.artifact_mutated = True
            result = self.command(
                f"AOT execution after {kind} mutation",
                "aot-run",
                str(self.artifact_path),
                valid=False,
            )
            if kind == "obsolete-major" and result.returncode == 0:
                self.fail("AOT artifact with obsolete container major 4 was accepted")
            if result.returncode == 0 and _normalized_output(result) != expected_output:
                self.fail(f"AOT mutation {kind} was accepted with changed output")

    return MitosStateMachine


def _run_stateful(options: Options, hypothesis: dict[str, Any]) -> FailureRecord | None:
    failures: list[FailureRecord] = []
    covered_families: set[str] = set()

    def run_machine(machine: type[Any], max_examples: int) -> FailureRecord | None:
        configured = hypothesis["settings"](
            max_examples=max_examples,
            stateful_step_count=options.steps,
            deadline=None,
            derandomize=True,
            database=None,
            suppress_health_check=(hypothesis["HealthCheck"].too_slow,),
        )
        try:
            hypothesis["run_state_machine_as_test"](machine, settings=configured)
        except BaseException as error:
            if failures:
                return failures[-1]
            raise HarnessError(f"Hypothesis stateful run failed internally: {error}") from error
        return None

    for index, family_name in enumerate(PROGRAM_FAMILIES):
        machine = hypothesis["seed"](options.seed + index)(
            _make_state_machine(options, hypothesis, failures, family_name)
        )
        failure = run_machine(machine, 1)
        if failure is not None:
            return failure
        covered_families.add(family_name)

    missing = set(PROGRAM_FAMILIES) - covered_families
    if missing:
        raise HarnessError(f"mandatory stateful families were not covered: {sorted(missing)}")
    if options.verbose:
        print(
            "stateful mandatory coverage: "
            + ", ".join(PROGRAM_FAMILIES),
            file=sys.stderr,
        )

    machine = hypothesis["seed"](options.seed)(
        _make_state_machine(options, hypothesis, failures)
    )
    return run_machine(machine, options.max_examples)


def _printable(data: bytes) -> str:
    clipped = data[:REPORT_BYTES]
    text = clipped.decode("utf-8", errors="backslashreplace")
    if len(data) > REPORT_BYTES:
        text += f"\n... {len(data) - REPORT_BYTES} bytes omitted"
    return text


def _persist_failure(record: FailureRecord, options: Options) -> Path:
    try:
        options.failure_dir.mkdir(parents=True, exist_ok=True)
    except OSError as error:
        raise HarnessError(f"cannot create failure directory {options.failure_dir}: {error}") from error
    digest = hashlib.sha256()
    digest.update(record.mode.encode())
    digest.update(b"\0")
    digest.update(record.reason.encode(errors="replace"))
    digest.update(b"\0")
    digest.update(record.case.source.encode())
    digest.update(b"\0")
    digest.update(record.case.repl.encode())
    if record.artifact is not None:
        digest.update(record.artifact)
    stem = f"{record.mode}-{digest.hexdigest()[:16]}"
    destination = options.failure_dir / stem
    suffix = 1
    while True:
        try:
            destination.mkdir(mode=0o700)
            break
        except FileExistsError:
            destination = options.failure_dir / f"{stem}-{suffix}"
            suffix += 1
        except OSError as error:
            raise HarnessError(f"cannot retain failure in {options.failure_dir}: {error}") from error

    try:
        (destination / "reproducer.mitos").write_text(record.case.source, encoding="utf-8")
        (destination / "reproducer.repl").write_text(record.case.repl, encoding="utf-8")
        if record.artifact is not None:
            (destination / "reproducer.aot").write_bytes(record.artifact)
        report = [
            f"mode: {record.mode}",
            f"family: {record.case.family}",
            f"parallel: {record.case.parallel}",
            f"seed: {options.seed}",
            f"reason: {record.reason}",
            f"executable: {options.executable}",
            f"timeout: {options.timeout}",
            f"memory_mb: {options.memory_mb}",
            "repl_input: reproducer.repl",
            "",
        ]
        report_size = sum(len(line.encode("utf-8")) + 1 for line in report)
        for index, result in enumerate(record.history, 1):
            status = "timeout" if result.timed_out else f"exit {result.returncode}"
            entry = (
                f"command {index}: {shlex.join(result.command)}",
                f"status {index}: {status}",
                f"stdout {index}:\n{_printable(result.stdout)}",
                f"stderr {index}:\n{_printable(result.stderr)}",
                "",
            )
            entry_size = len("\n".join(entry).encode("utf-8")) + 1
            if report_size + entry_size > FAILURE_REPORT_BYTES:
                marker = (
                    f"history output omitted after reaching the {FAILURE_REPORT_BYTES}-byte report limit"
                )
                if report_size + len(marker.encode("utf-8")) + 1 <= FAILURE_REPORT_BYTES:
                    report.append(marker)
                break
            report.extend(entry)
            report_size += entry_size
        (destination / "report.txt").write_text("\n".join(report), encoding="utf-8")
    except OSError as error:
        raise HarnessError(f"could not write retained failure {destination}: {error}") from error
    return destination


def _workers(value: str) -> tuple[int, ...]:
    try:
        workers = tuple(dict.fromkeys(int(part) for part in value.split(",")))
    except ValueError as error:
        raise argparse.ArgumentTypeError("workers must be comma-separated integers") from error
    if not workers or any(worker < 1 or worker > 256 for worker in workers):
        raise argparse.ArgumentTypeError("worker counts must be between 1 and 256")
    return workers


def _positive_int(value: str) -> int:
    try:
        parsed = int(value)
    except ValueError as error:
        raise argparse.ArgumentTypeError("must be an integer") from error
    if parsed <= 0:
        raise argparse.ArgumentTypeError("must be greater than zero")
    return parsed

def _stateful_steps(value: str) -> int:
    parsed = _positive_int(value)
    if parsed > MAX_STATEFUL_STEPS:
        raise argparse.ArgumentTypeError(f"must be at most {MAX_STATEFUL_STEPS}")
    return parsed


def _positive_float(value: str) -> float:
    try:
        parsed = float(value)
    except ValueError as error:
        raise argparse.ArgumentTypeError("must be a number") from error
    if not 0 < parsed < float("inf"):
        raise argparse.ArgumentTypeError("must be a finite number greater than zero")
    return parsed


def _parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(
        description=(
            "Generate small valid Mitos programs covering arithmetic, effects, "
            "parallel execution, and storage-backed values; compare isolated "
            "generic Delta, MIR JIT, AOT, and REPL lifecycle paths."
        ),
        epilog=(
            f"Exit status: 0 clean run, {EXIT_DISCOVERY} Mitos discovery, "
            f"{EXIT_MISUSE} command misuse, {EXIT_HARNESS} harness/environment error."
        ),
    )
    common = argparse.ArgumentParser(add_help=False)
    common.add_argument("--seed", type=int, default=0, help="deterministic Hypothesis seed (default: 0)")
    common.add_argument(
        "--verbose",
        action="store_true",
        help="report mandatory stateful family coverage",
    )
    common.add_argument(
        "--max-examples",
        type=_positive_int,
        default=100,
        help="maximum generated examples (default: 100)",
    )
    common.add_argument(
        "--executable",
        type=Path,
        default=DEFAULT_EXECUTABLE,
        metavar="PATH",
        help=f"Mitos executable (default: {DEFAULT_EXECUTABLE})",
    )
    common.add_argument(
        "--timeout",
        type=_positive_float,
        default=5.0,
        metavar="SECONDS",
        help="timeout for each Mitos command (default: 5)",
    )
    common.add_argument(
        "--memory-mb",
        type=_positive_int,
        default=1024,
        metavar="MIB",
        help="per-command address-space limit on POSIX (default: 1024)",
    )
    common.add_argument(
        "--no-memory-limit",
        action="store_true",
        help="do not set POSIX RLIMIT_AS (required for ASAN shadow memory)",
    )
    common.add_argument(
        "--failure-dir",
        type=Path,
        default=DEFAULT_FAILURE_DIR,
        metavar="PATH",
        help=f"directory for minimized reproducers (default: {DEFAULT_FAILURE_DIR})",
    )
    common.add_argument(
        "--workers",
        type=_workers,
        default=(1, 2, 4),
        metavar="N[,N...]",
        help="generic Delta worker counts for parallel cases (default: 1,2,4)",
    )

    commands = parser.add_subparsers(dest="mode", required=True)
    commands.add_parser(
        "differential",
        parents=(common,),
        help="compare generated effects, storage-backed values, backends, and replay",
        description=(
            "Generate valid arithmetic, effect, and storage-backed String/Array/"
            "constructor programs; compare generic Delta, MIR JIT, AOT round-trip, "
            "REPL lifecycle replay, and deterministic parallel replay output."
        ),
    )
    stateful = commands.add_parser(
        "stateful",
        parents=(common,),
        help="exercise backend, REPL, artifact lifecycle, and bounded mutations",
        description=(
            "Run one mandatory lifecycle sequence for each generated family, "
            "then use a Hypothesis rule-based state machine to explore and shrink "
            "additional source checks, backend executions, REPL sessions, AOT "
            "recreation/execution, and bounded mutations."
        ),
    )
    stateful.add_argument(
        "--steps",
        type=_stateful_steps,
        default=12,
        help=f"maximum state-machine steps per example (default: 12, max: {MAX_STATEFUL_STEPS})",
    )
    return parser


def _options(namespace: argparse.Namespace, parser: argparse.ArgumentParser) -> Options:
    executable = namespace.executable.expanduser()
    if not executable.is_absolute():
        executable = (Path.cwd() / executable).resolve()
    else:
        executable = executable.resolve()
    if not executable.is_file():
        parser.error(f"Mitos executable does not exist: {executable}")
    if not os.access(executable, os.X_OK):
        parser.error(f"Mitos executable is not executable: {executable}")

    failure_dir = namespace.failure_dir.expanduser()
    if not failure_dir.is_absolute():
        failure_dir = (Path.cwd() / failure_dir).resolve()
    else:
        failure_dir = failure_dir.resolve()
    if failure_dir.exists() and not failure_dir.is_dir():
        parser.error(f"failure directory is not a directory: {failure_dir}")

    return Options(
        executable=executable,
        timeout=namespace.timeout,
        memory_mb=None if namespace.no_memory_limit else namespace.memory_mb,
        failure_dir=failure_dir,
        seed=namespace.seed,
        max_examples=namespace.max_examples,
        workers=namespace.workers,
        steps=getattr(namespace, "steps", 12),
        verbose=namespace.verbose,
    )


def _interrupt_handler(signum: int, frame: Any) -> None:
    raise KeyboardInterrupt


def main(argv: Sequence[str] | None = None) -> int:
    parser = _parser()
    namespace = parser.parse_args(argv)
    options = _options(namespace, parser)
    if os.name == "posix":
        signal.signal(signal.SIGHUP, _interrupt_handler)
        signal.signal(signal.SIGTERM, _interrupt_handler)
    try:
        hypothesis = _load_hypothesis()
        if namespace.mode == "differential":
            failure = _run_differential(options, hypothesis)
        else:
            failure = _run_stateful(options, hypothesis)
        if failure is None:
            return 0
        location = _persist_failure(failure, options)
        print(f"MITOS FUZZ DISCOVERY: {failure.reason}", file=sys.stderr)
        print(f"minimized reproducer retained at: {location}", file=sys.stderr)
        return EXIT_DISCOVERY
    except HarnessError as error:
        print(f"MITOS FUZZ HARNESS ERROR: {error}", file=sys.stderr)
        return EXIT_HARNESS
    except KeyboardInterrupt:
        print("MITOS FUZZ HARNESS ERROR: interrupted", file=sys.stderr)
        return EXIT_HARNESS


if __name__ == "__main__":
    raise SystemExit(main())
