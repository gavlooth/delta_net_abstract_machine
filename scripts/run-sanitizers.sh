#!/bin/sh
set -eu

usage() {
  cat <<'EOF'
Usage: scripts/run-sanitizers.sh [--output-dir DIR] address|memory|thread|all

Build and exercise a dedicated Mitos C3 sanitizer target.

Modes:
  address  Full C3 test suite, generic, pattern/effect parallel, JIT host
           boundary, and AOT round-trip
  memory   Full C3 test suite, generic, pattern/effect parallel, and AOT
           serialization
  thread   Full C3 test suite, generic, pattern/effect parallel, and AOT
           serialization
  all      Run address, memory, and thread in that order

Options:
  --output-dir DIR  Override c3c's output directory. The directory and its
                    sanitizer executables are preserved after the run.
  -h, --help        Show this help.

  MIR-generated JIT code is not compiled with C3's memory or thread
  instrumentation. Memory and thread modes nevertheless run the full C3 suite
  after instrumenting the MIR backend and bridge; generated MIR loads and
  stores remain outside the direct MSan/TSan instrumentation claim. The
  POSIX bridge uses pthread synchronization so TSan observes worker ownership
  barriers. Address mode exercises the JIT and AOT commands as sanitized
  host/runtime boundaries, not as instrumented MIR code.
  Sanitizer shadow memory requires a large virtual address space, so this
  launcher applies a time limit but no virtual-memory ulimit.
  UndefinedBehaviorSanitizer is intentionally absent: C3 project targets
  document only address, memory, and thread sanitizers.

Environment:
  C3C                         c3c executable (default: c3c)
  MITOS_MEMORY_CC              Clang compiler for memory mode. When unset, the
                              script selects a Clang with the MSan runtime.
  MITOS_SANITIZER_TIMEOUT     seconds per invocation (default: 60; thread and
                              all default to 1800 for the full TSan suite)
  ASAN_OPTIONS, MSAN_OPTIONS, TSAN_OPTIONS
                              preserved when already set
  GNU coreutils timeout       required for bounded sanitizer invocations
EOF
}

fail() {
  printf 'run-sanitizers: %s\n' "$*" >&2
  exit 2
}

mode=
output_dir=
while [ "$#" -gt 0 ]; do
  case "$1" in
    -h|--help)
      usage
      exit 0
      ;;
    --output-dir)
      [ "$#" -ge 2 ] || fail "--output-dir requires a directory"
      [ -n "$2" ] || fail "--output-dir requires a non-empty directory"
      output_dir=$2
      shift 2
      ;;
    address|memory|thread|all)
      [ -z "$mode" ] || fail "choose exactly one sanitizer mode"
      mode=$1
      shift
      ;;
    *)
      fail "unknown argument '$1' (try --help)"
      ;;
  esac
done
[ -n "$mode" ] || fail "missing sanitizer mode (try --help)"

script_dir=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
repo_root=$(CDPATH= cd -- "$script_dir/.." && pwd)
c3c=${C3C:-c3c}
command -v timeout >/dev/null 2>&1 || fail "the 'timeout' command is required to bound sanitizer runs"
timeout --foreground 1 true >/dev/null 2>&1 || fail "GNU coreutils timeout with --foreground is required"

machine=$(uname -m 2>/dev/null || printf 'unknown')
[ "$machine" = arm64 ] && machine=aarch64
memory_runtime=libclang_rt.msan-$machine.a

memory_cc=
if [ "$mode" = memory ] || [ "$mode" = all ]; then
  memory_cc=${MITOS_MEMORY_CC:-}
  if [ -z "$memory_cc" ]; then
    for candidate in clang-22 clang-21 clang-20 clang-19 clang-18 clang-17 clang; do
      if ! command -v "$candidate" >/dev/null 2>&1; then
        continue
      fi
      runtime=$("$candidate" -print-file-name="$memory_runtime" 2>/dev/null || :)
      if [ -f "$runtime" ]; then
        memory_cc=$candidate
        break
      fi
    done
  fi
  [ -n "$memory_cc" ] || fail "a Clang compiler with the MSan runtime is required for memory mode (set MITOS_MEMORY_CC)"
  command -v "$memory_cc" >/dev/null 2>&1 || fail "memory sanitizer compiler '$memory_cc' was not found in PATH"
fi

if [ -n "$memory_cc" ]; then
  runtime=$("$memory_cc" -print-file-name="$memory_runtime" 2>/dev/null || :)
  [ -f "$runtime" ] || fail "memory sanitizer compiler '$memory_cc' has no $memory_runtime (set MITOS_MEMORY_CC)"
fi
default_timeout=60
if [ "$mode" = thread ] || [ "$mode" = all ]; then
  default_timeout=1800
fi
timeout_seconds=${MITOS_SANITIZER_TIMEOUT:-$default_timeout}
case "$timeout_seconds" in
  ''|*[!0-9]*) fail "MITOS_SANITIZER_TIMEOUT must be a positive integer" ;;
  0) fail "MITOS_SANITIZER_TIMEOUT must be greater than zero" ;;
esac

if [ -n "$output_dir" ]; then
  case "$output_dir" in
    /*) ;;
    *) output_dir=$PWD/$output_dir ;;
  esac
  binary_dir=$output_dir
else
  binary_dir=$repo_root/build
fi

temp_dir=$(mktemp -d "${TMPDIR:-/tmp}/mitos-sanitizers.XXXXXX") || fail "could not create a temporary directory"
child_pid=
cleanup() {
  rm -rf -- "$temp_dir"
}
wait_child() {
  child_status=0
  if wait "$child_pid"; then
    :
  else
    child_status=$?
  fi
  child_pid=
  return "$child_status"
}
forward_signal() {
  signal_name=$1
  exit_code=$2
  if [ -n "$child_pid" ]; then
    kill "-$signal_name" "$child_pid" 2>/dev/null || :
    wait "$child_pid" 2>/dev/null || :
    child_pid=
  fi
  exit "$exit_code"
}
trap cleanup EXIT
trap 'forward_signal HUP 129' HUP
trap 'forward_signal INT 130' INT
trap 'forward_signal TERM 143' TERM

run_bounded() {
  timeout --foreground "${timeout_seconds}s" "$@" &
  child_pid=$!
  wait_child
}

build_target() {
  target=$1
  if [ "$target" = mitos-memory ]; then
    if [ -n "$output_dir" ]; then
      (cd "$repo_root" && "$c3c" --cc "$memory_cc" --output-dir "$output_dir" build "$target") &
    else
      (cd "$repo_root" && "$c3c" --cc "$memory_cc" build "$target") &
    fi
  elif [ -n "$output_dir" ]; then
    (cd "$repo_root" && "$c3c" --output-dir "$output_dir" build "$target") &
  else
    (cd "$repo_root" && "$c3c" build "$target") &
  fi
  child_pid=$!
  wait_child
}


run_sanitized_tests() {
  test_target=$1
  test_cwd=$PWD
  cd "$repo_root"
  if [ "$test_target" = mitos-memory ]; then
    if [ -n "$output_dir" ]; then
      run_bounded "$c3c" --cc "$memory_cc" --output-dir "$output_dir" test "$test_target"
    else
      run_bounded "$c3c" --cc "$memory_cc" test "$test_target"
    fi
  elif [ -n "$output_dir" ]; then
    run_bounded "$c3c" --output-dir "$output_dir" test "$test_target"
  else
    run_bounded "$c3c" test "$test_target"
  fi
  cd "$test_cwd"
}


exercise_mode() {
  sanitizer=$1
  executable=$2
  test_target=$3
  generic_program=$repo_root/examples/typed_dispatch.mitos
  parallel_program=$repo_root/examples/parallel_match.mitos
  effect_parallel_program=$repo_root/examples/effects_parallel.mitos
  artifact=$temp_dir/typed-dispatch-$sanitizer.aot

  case "$sanitizer" in
    address)
      ASAN_OPTIONS=${ASAN_OPTIONS:-halt_on_error=1:abort_on_error=1}
      export ASAN_OPTIONS
      run_sanitized_tests "$test_target"
      ;;
    memory)
      MSAN_OPTIONS=${MSAN_OPTIONS:-halt_on_error=1:exit_code=86}
      export MSAN_OPTIONS
      run_sanitized_tests "$test_target"
      ;;
    thread)
      TSAN_OPTIONS=${TSAN_OPTIONS:-halt_on_error=1:exitcode=86}
      export TSAN_OPTIONS
      run_sanitized_tests "$test_target"
      ;;
  esac

  run_bounded "$executable" run "$generic_program"
  run_bounded "$executable" run "$parallel_program" --threads 2
  run_bounded "$executable" run "$effect_parallel_program" --threads 2
  run_bounded "$executable" aot "$generic_program" "$artifact"

  if [ "$sanitizer" = address ]; then
    run_bounded "$executable" jit "$generic_program"
    run_bounded "$executable" aot-run "$artifact"
  fi
}

run_mode() {
  sanitizer=$1
  target=mitos-$sanitizer
  executable=$binary_dir/$target

  printf '==> building %s\n' "$target"
  build_target "$target"
  [ -x "$executable" ] || fail "c3c did not produce executable '$executable'"

  exercise_mode "$sanitizer" "$executable" "$target"
}

case "$mode" in
  all)
    run_mode address
    run_mode memory
    run_mode thread
    ;;
  *)
    run_mode "$mode"
    ;;
esac
