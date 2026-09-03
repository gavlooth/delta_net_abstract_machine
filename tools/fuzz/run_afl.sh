#!/usr/bin/env bash
set -euo pipefail

readonly SCRIPT_DIR="$(CDPATH= cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)"
readonly REPO_ROOT="$(CDPATH= cd -- "${SCRIPT_DIR}/../.." && pwd -P)"
readonly DEFAULT_MITOS_BIN="${REPO_ROOT}/build/mitos"
readonly DEFAULT_SEED="${REPO_ROOT}/examples/native_math.mitos"

usage() {
  cat <<'EOF'
Usage:
  tools/fuzz/run_afl.sh source [OPTIONS]
  tools/fuzz/run_afl.sh aot [OPTIONS]
  tools/fuzz/run_afl.sh --help

Modes:
  source  Fuzz the file-oriented parser/compiler boundary: mitos check @@.
          A tiny valid source seed is copied from examples/native_math.mitos.
  aot     First create a temporary valid artifact with mitos aot, then fuzz
          the artifact loader/executor boundary: mitos aot-run @@.

Options:
  -o, --output DIR       AFL++ campaign output directory. It must not exist;
                         this script never resumes or overwrites a campaign.
  --duration SECONDS     Total campaign duration passed to afl-fuzz -V
                         (default: 3600).
  --timeout MILLISECONDS Per-execution timeout passed to afl-fuzz -t
                         (default: 1000).
  --memory MEGABYTES     Per-execution memory limit passed to afl-fuzz -m
                         (default: 512).
  --target-mode MODE     qemu (default) or instrumented. qemu adds -Q for
                         binary-only coverage. instrumented omits -Q and must
                         only be used with a future AFL-instrumented target.
  --mitos PATH           Target executable (default: build/mitos).
  --dry-run              Print corpus preparation and afl-fuzz commands only;
                         neither Mitos nor AFL++ needs to be installed.
  -h, --help             Show this help and exit.

Environment overrides:
  MITOS_BIN              Default for --mitos.
  AFL_FUZZ               afl-fuzz executable name or path (default: afl-fuzz).
  AFL_OUTPUT_DIR         Default for --output. Without it, output is placed in
                         a unique mitos-afl-MODE-* directory under TMPDIR.
  AFL_DURATION           Default campaign duration in seconds.
  AFL_TIMEOUT_MS         Default target timeout in milliseconds.
  AFL_MEMORY_MB          Default target memory limit in megabytes.
  AFL_TARGET_MODE        Default target mode: qemu or instrumented.
  TMPDIR                 Parent for temporary seed data and default output.

Dependencies and behavior:
  A built Mitos CLI is expected at build/mitos unless overridden. AFL++ with
  QEMU support is required for the default binary-only mode; native c3c AFL
  instrumentation is not assumed. Only temporary input corpora are removed on
  exit. The selected campaign output directory is always retained.
EOF
}

die() {
  printf 'run_afl.sh: %s\n' "$*" >&2
  exit 2
}

require_positive_integer() {
  local label="$1"
  local value="$2"
  [[ "$value" =~ ^[1-9][0-9]*$ ]] || die "${label} must be a positive integer (got '${value}')"
}

print_command() {
  printf '  '
  printf '%q ' "$@"
  printf '\n'
}

if [[ "${1:-}" == "-h" || "${1:-}" == "--help" ]]; then
  usage
  exit 0
fi

[[ $# -gt 0 ]] || {
  usage >&2
  exit 2
}

mode="$1"
shift
case "$mode" in
  source|aot) ;;
  *) die "unknown mode '${mode}'; expected 'source' or 'aot'" ;;
esac

mitos_bin="${MITOS_BIN:-${DEFAULT_MITOS_BIN}}"
afl_fuzz="${AFL_FUZZ:-afl-fuzz}"
output_dir="${AFL_OUTPUT_DIR:-}"
duration="${AFL_DURATION:-3600}"
timeout_ms="${AFL_TIMEOUT_MS:-1000}"
memory_mb="${AFL_MEMORY_MB:-512}"
target_mode="${AFL_TARGET_MODE:-qemu}"
dry_run=0

while [[ $# -gt 0 ]]; do
  case "$1" in
    -o|--output)
      [[ $# -ge 2 ]] || die "$1 requires a directory"
      output_dir="$2"
      shift 2
      ;;
    --duration)
      [[ $# -ge 2 ]] || die "$1 requires seconds"
      duration="$2"
      shift 2
      ;;
    --timeout)
      [[ $# -ge 2 ]] || die "$1 requires milliseconds"
      timeout_ms="$2"
      shift 2
      ;;
    --memory)
      [[ $# -ge 2 ]] || die "$1 requires megabytes"
      memory_mb="$2"
      shift 2
      ;;
    --target-mode)
      [[ $# -ge 2 ]] || die "$1 requires qemu or instrumented"
      target_mode="$2"
      shift 2
      ;;
    --mitos)
      [[ $# -ge 2 ]] || die "$1 requires an executable path"
      mitos_bin="$2"
      shift 2
      ;;
    --dry-run)
      dry_run=1
      shift
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    --)
      shift
      [[ $# -eq 0 ]] || die "unexpected positional argument '$1'"
      ;;
    *) die "unknown option '$1'" ;;
  esac
done

require_positive_integer "duration" "$duration"
require_positive_integer "timeout" "$timeout_ms"
require_positive_integer "memory" "$memory_mb"
case "$target_mode" in
  qemu|instrumented) ;;
  *) die "target mode must be 'qemu' or 'instrumented' (got '${target_mode}')" ;;
esac

if [[ -z "$output_dir" ]]; then
  output_dir="${TMPDIR:-/tmp}/mitos-afl-${mode}-$(date +%Y%m%d-%H%M%S)-$$"
fi
[[ ! -e "$output_dir" && ! -L "$output_dir" ]] || \
  die "output campaign already exists: ${output_dir}; choose a new directory"

input_dir="${TMPDIR:-/tmp}/mitos-afl.dry-run/corpus"
source_seed="${input_dir}/seed.mitos"
artifact_seed="${input_dir}/seed.mita"

afl_args=(
  "$afl_fuzz"
  -i "$input_dir"
  -o "$output_dir"
  -V "$duration"
  -t "$timeout_ms"
  -m "$memory_mb"
)
if [[ "$target_mode" == "qemu" ]]; then
  afl_args+=( -Q )
fi
afl_args+=( -- "$mitos_bin" )
if [[ "$mode" == "source" ]]; then
  afl_args+=( check '@@' )
else
  afl_args+=( aot-run '@@' )
fi

if (( dry_run )); then
  printf 'Temporary corpus preparation:\n'
  if [[ "$mode" == "source" ]]; then
    print_command cp -- "$DEFAULT_SEED" "$source_seed"
  else
    print_command "$mitos_bin" aot "$DEFAULT_SEED" "$artifact_seed"
  fi
  printf 'AFL++ campaign command:\n'
  print_command "${afl_args[@]}"
  exit 0
fi

[[ -x "$mitos_bin" ]] || \
  die "Mitos executable is missing or not executable: ${mitos_bin}; build it first or set MITOS_BIN"
[[ -f "$DEFAULT_SEED" ]] || \
  die "valid source seed is missing: ${DEFAULT_SEED}"
command -v "$afl_fuzz" >/dev/null 2>&1 || \
  die "afl-fuzz was not found: install AFL++ or set AFL_FUZZ to its executable"

work_dir="$(mktemp -d "${TMPDIR:-/tmp}/mitos-afl.XXXXXXXX")"
child_pid=
cleanup() {
  rm -rf -- "$work_dir"
}
wait_child() {
  local status
  if wait "$child_pid"; then
    status=0
  else
    status=$?
  fi
  child_pid=
  return "$status"
}
run_child() {
  "$@" &
  child_pid=$!
  wait_child
}
forward_signal() {
  local signal_name="$1"
  local exit_code="$2"
  if [[ -n "$child_pid" ]]; then
    kill "-${signal_name}" "$child_pid" 2>/dev/null || true
    wait "$child_pid" 2>/dev/null || true
    child_pid=
  fi
  exit "$exit_code"
}
trap cleanup EXIT
trap 'forward_signal HUP 129' HUP
trap 'forward_signal INT 130' INT
trap 'forward_signal TERM 143' TERM

input_dir="${work_dir}/corpus"
mkdir -p -- "$input_dir"
mkdir -p -- "$(dirname -- "$output_dir")"

if [[ "$mode" == "source" ]]; then
  cp -- "$DEFAULT_SEED" "${input_dir}/seed.mitos"
else
  run_child "$mitos_bin" aot "$DEFAULT_SEED" "${input_dir}/seed.mita"
fi

afl_args=(
  "$afl_fuzz"
  -i "$input_dir"
  -o "$output_dir"
  -V "$duration"
  -t "$timeout_ms"
  -m "$memory_mb"
)
if [[ "$target_mode" == "qemu" ]]; then
  afl_args+=( -Q )
fi
afl_args+=( -- "$mitos_bin" )
if [[ "$mode" == "source" ]]; then
  afl_args+=( check '@@' )
else
  afl_args+=( aot-run '@@' )
fi

printf 'Starting AFL++ %s campaign in %s (%s target mode).\n' \
  "$mode" "$output_dir" "$target_mode"
child_pid=
"${afl_args[@]}" &
child_pid=$!
wait_child
