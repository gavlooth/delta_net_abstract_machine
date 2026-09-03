#!/usr/bin/env bash
set -euo pipefail

readonly SCRIPT_DIR="$(CDPATH= cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)"
readonly REPO_ROOT="$(CDPATH= cd -- "${SCRIPT_DIR}/.." && pwd -P)"
readonly HARNESS="${REPO_ROOT}/tools/fuzz/mitos_fuzz.py"

c3c_bin="${MITOS_C3C:-c3c}"
if [[ -n "${MITOS_PYTHON:-}" ]]; then
  python_bin="${MITOS_PYTHON}"
elif [[ -x "${REPO_ROOT}/.venv/bin/python" ]]; then
  python_bin="${REPO_ROOT}/.venv/bin/python"
else
  python_bin="python3"
fi
mitos_bin="${MITOS_BIN:-${REPO_ROOT}/build/mitos}"
max_examples="${MITOS_FUZZ_MAX_EXAMPLES:-10}"
steps="${MITOS_FUZZ_STEPS:-12}"
timeout_seconds="${MITOS_FUZZ_TIMEOUT:-20}"
workers="${MITOS_FUZZ_WORKERS:-1,2}"
differential_seed="${MITOS_FUZZ_SEED:-79}"
stateful_seed="${MITOS_FUZZ_STATEFUL_SEED:-83}"
failure_dir="${MITOS_FUZZ_FAILURE_DIR:-}"
child_pid=""

usage() {
  cat <<'EOF'
Usage: scripts/run-assurance.sh

Runs the build, complete C3 regression suite, bounded Hypothesis differential
campaign, and bounded stateful campaign. The stateful campaign includes its
mandatory per-family lifecycle coverage and prints the covered family list.

Environment overrides:
  MITOS_C3C                 C3 compiler command (default: c3c)
  MITOS_PYTHON              Python command (default: .venv/bin/python when present, otherwise python3)
  MITOS_BIN                 Mitos executable (default: build/mitos)
  MITOS_FUZZ_MAX_EXAMPLES   Random Hypothesis examples (default: 10)
  MITOS_FUZZ_STEPS         Random stateful steps per example (default: 12)
  MITOS_FUZZ_TIMEOUT        Per-command timeout in seconds (default: 20)
  MITOS_FUZZ_WORKERS        Worker counts, comma-separated (default: 1,2)
  MITOS_FUZZ_SEED          Differential seed (default: 79)
  MITOS_FUZZ_STATEFUL_SEED Stateful seed (default: 83)
  MITOS_FUZZ_FAILURE_DIR   Optional retained-failure directory
EOF
}

die() {
  printf 'run-assurance.sh: %s\n' "$*" >&2
  exit 2
}

if [[ "${1:-}" == "-h" || "${1:-}" == "--help" ]]; then
  usage
  exit 0
fi
[[ $# -eq 0 ]] || die "unexpected argument '$1'"

require_command() {
  command -v "$1" >/dev/null 2>&1 || die "required command not found: $1"
}

require_positive_integer() {
  local label="$1"
  local value="$2"
  [[ "$value" =~ ^[1-9][0-9]*$ ]] || die "${label} must be a positive integer (got '${value}')"
}

require_timeout() {
  [[ "$1" =~ ^[1-9][0-9]*(\.[0-9]+)?$ ]] || die "MITOS_FUZZ_TIMEOUT must be a positive number (got '$1')"
}

require_workers() {
  [[ "$1" =~ ^[1-9][0-9]*(,[1-9][0-9]*)*$ ]] || die "MITOS_FUZZ_WORKERS must be comma-separated positive integers (got '$1')"
}

forward_signal() {
  local signal_name="$1"
  if [[ -n "$child_pid" ]]; then
    kill "-${signal_name}" "$child_pid" 2>/dev/null || true
  fi
}

run_child() {
  "$@" &
  child_pid=$!
  local status
  if wait "$child_pid"; then
    status=0
  else
    status=$?
  fi
  child_pid=""
  return "$status"
}

trap 'forward_signal HUP' HUP
trap 'forward_signal INT' INT
trap 'forward_signal TERM' TERM

require_command "$c3c_bin"
require_command "$python_bin"
[[ -f "$HARNESS" ]] || die "harness does not exist: $HARNESS"
require_positive_integer MITOS_FUZZ_MAX_EXAMPLES "$max_examples"
require_positive_integer MITOS_FUZZ_STEPS "$steps"
require_timeout "$timeout_seconds"
require_workers "$workers"

if ! "$python_bin" -c 'import hypothesis' >/dev/null 2>&1; then
  die "Hypothesis is unavailable; install tools/fuzz/requirements.txt"
fi

CDPATH= cd -- "$REPO_ROOT"

printf 'assurance: build\n'
run_child "$c3c_bin" build mitos
printf 'assurance: C3 regression suite\n'
run_child "$c3c_bin" test

common_args=(
  --executable "$mitos_bin"
  --max-examples "$max_examples"
  --timeout "$timeout_seconds"
  --workers "$workers"
)
if [[ -n "$failure_dir" ]]; then
  common_args+=(--failure-dir "$failure_dir")
fi

printf 'assurance: differential campaign\n'
run_child "$python_bin" "$HARNESS" differential \
  "${common_args[@]}" \
  --seed "$differential_seed"

printf 'assurance: stateful campaign\n'
run_child "$python_bin" "$HARNESS" stateful \
  "${common_args[@]}" \
  --seed "$stateful_seed" \
  --steps "$steps" \
  --verbose

printf 'assurance: all checks passed\n'
