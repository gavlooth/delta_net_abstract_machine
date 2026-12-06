# Agent notes for mito2

This repository is the kernel of Mito, a small language, written in C3 and compiled with `c3c`. The kernel is a Δ-Nets machine: one array of cells whose ports are named by node and slot, with hot rules compiled through MIR. The folder is named mito2 because `mito` holds the first version.

`docs/DESIGN.md` holds the agreed design. Do not change it without the owner.

## Mandatory rules

- Every build, test or run goes through `scripts/capped.sh`, for example `scripts/capped.sh c3c test`. It applies a memory cap, no swap, a CPU quota and a time limit (falling back to CPU affinity, `nice -n 19`, wall timeout and an RSS watchdog when no user systemd bus is available).
- The owner may explicitly grant an exception to any rule in this file for a given task.
- `MITO_MEMORY` sets the memory cap: 2G unless set, at most 16G per job (for example `MITO_MEMORY=16G` for a thread-sanitizer run over every seed).
- Parallel tests may use about half of this machine's cores, never more: `MITO_CORES=$(( $(nproc) / 2 )) scripts/capped.sh c3c test` (at least 2). `MITO_CORES` (default 1) sets the CPU quota to that many cores, and tests use at most that many threads. Every parallel test has its own limits on interactions, cells and wall time.
- Run one command at a time, in the foreground. Never run builds or tests in the background.
- Never use `ulimit -v`; it breaks c3c.
- Every new loop in a reducer or a test needs an iteration limit, so that it ends.
- Never list, stat or search under `/mnt`.

## Correctness

Correctness is judged by the random differential tests in `test/reduction_test.c3`, which compare the machine with the substitution reducer. A new machine feature must extend those tests.

## Design reservations

Keep these when changing the machine:

- Every node kind meets copying nodes through the one general commutation rule in `src/rules.c3`.
- Readback takes a choice of branch instead of following a fixed path.
- The net and the tables hold offsets and indexes only, never memory addresses.
- Compiled (MIR) rules cover only fans and replicators, unless you extend them deliberately.

## Session reports

Session reports go to `.agents/SESSION_REPORT.md`. That file is git-ignored and never committed. Add new entries at the end of the file.
