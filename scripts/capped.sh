#!/usr/bin/env bash
# Runs its arguments in a user systemd scope capped at 2 GB of memory unless MITO_MEMORY says otherwise
# (at most 16G, written as <n>M or <n>G), with no swap,
# MITO_CORES CPUs' worth of time (default 1), lowest priority and a time limit (MITO_TIMEOUT, default 170 s).
# An uncapped test run once used 22 GB and froze this desktop.
# Parallel tests may use at most half of this machine's cores: MITO_CORES=$(( $(nproc) / 2 )).
set -euo pipefail

if [ "$#" -eq 0 ]; then
  echo "usage: scripts/capped.sh <command> [args...]" >&2
  echo "  env: MITO_TIMEOUT=<seconds> (default 170), MITO_MEMORY=<n>M or <n>G (default 2G, at most 16G), MITO_CORES=<n> (default 1)" >&2
  exit 2
fi

cores="${MITO_CORES:-1}"
half=$(( $(nproc) / 2 ))
if [ "$half" -lt 2 ]; then half=2; fi
if ! [[ "$cores" =~ ^[1-9][0-9]*$ ]] || [ "$cores" -lt 1 ] || [ "$cores" -gt "$half" ]; then
  echo "MITO_CORES must be from 1 to $half, half of this machine's cores" >&2
  exit 2
fi

memory="${MITO_MEMORY:-2G}"
if ! [[ "$memory" =~ ^([1-9][0-9]*)([MG])$ ]]; then
  echo "MITO_MEMORY must be <n>M or <n>G" >&2
  exit 2
fi
megabytes="${BASH_REMATCH[1]}"
if [ "${BASH_REMATCH[2]}" = G ]; then megabytes=$(( megabytes * 1024 )); fi
if [ "$megabytes" -lt 1 ] || [ "$megabytes" -gt $(( 16 * 1024 )) ]; then
  echo "MITO_MEMORY must be from 1M to 16G" >&2
  exit 2
fi

timeout_sec="${MITO_TIMEOUT:-170}"
if ! [[ "$timeout_sec" =~ ^[1-9][0-9]*$ ]]; then
  echo "MITO_TIMEOUT must be a positive integer number of seconds" >&2
  exit 2
fi

if command -v systemd-run >/dev/null 2>&1 && { [ -n "${DBUS_SESSION_BUS_ADDRESS:-}" ] || [ -S "${XDG_RUNTIME_DIR:-/run/user/$(id -u)}/bus" ]; }; then
  exec systemd-run --user --scope -q -p "MemoryMax=$memory" -p MemorySwapMax=0 -p "CPUQuota=$(( cores * 100 ))%" \
    env MITO_CORES="$cores" nice -n 19 timeout "$timeout_sec" "$@"
fi

# Fallback when no user systemd D-Bus session is available (sandbox/CI/container):
# enforces CPU core count (taskset), lowest priority (nice -n 19), wall timeout,
# and a process-group RSS cap (without ulimit -v, which breaks c3c).
exec python3 - "$cores" "$megabytes" "$timeout_sec" "$@" <<'PY'
import os, signal, subprocess, sys, time

cores = int(sys.argv[1])
limit_kb = int(sys.argv[2]) * 1024
timeout_s = int(sys.argv[3])
cmd = sys.argv[4:]

env = os.environ.copy()
env["MITO_CORES"] = str(cores)

def preexec():
    os.setsid()
    try:
        os.nice(19)
    except OSError:
        pass
    try:
        avail = sorted(os.sched_getaffinity(0))
        os.sched_setaffinity(0, set(avail[:cores]))
    except (AttributeError, OSError):
        pass

proc = subprocess.Popen(cmd, env=env, preexec_fn=preexec)
pgid = proc.pid
deadline = time.monotonic() + timeout_s

def kill_group(sig):
    try:
        os.killpg(pgid, sig)
    except ProcessLookupError:
        pass

def forward_signal(signum, _frame):
    kill_group(signum)
    sys.exit(128 + signum)

signal.signal(signal.SIGINT, forward_signal)
signal.signal(signal.SIGTERM, forward_signal)

def group_rss_kb():
    total = 0
    try:
        entries = os.listdir("/proc")
    except OSError:
        return 0
    for name in entries:
        if not name.isdigit():
            continue
        pid = int(name)
        try:
            if os.getpgid(pid) != pgid:
                continue
            with open(f"/proc/{pid}/status", "r", encoding="utf-8", errors="ignore") as f:
                for line in f:
                    if line.startswith("VmRSS:"):
                        total += int(line.split()[1])
                        break
        except (OSError, ValueError):
            continue
    return total

while True:
    rc = proc.poll()
    if rc is not None:
        sys.exit(rc)
    if group_rss_kb() > limit_kb:
        kill_group(signal.SIGKILL)
        proc.wait()
        sys.stderr.write(f"capped.sh: killed process group after exceeding {limit_kb // 1024}M RSS\n")
        sys.exit(137)
    if time.monotonic() >= deadline:
        kill_group(signal.SIGTERM)
        try:
            proc.wait(timeout=2)
        except subprocess.TimeoutExpired:
            kill_group(signal.SIGKILL)
            proc.wait()
        sys.stderr.write(f"capped.sh: timed out after {timeout_s}s\n")
        sys.exit(124)
    time.sleep(0.05)
PY
