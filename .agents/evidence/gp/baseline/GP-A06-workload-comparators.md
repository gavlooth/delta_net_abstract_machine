# GP-A06 — Honest workload comparators (frozen fixtures + controls)

Plan ref: GP-A06. Fixtures pinned by hash; NO reruns here; NO new larger workloads; no quota expansion.

## CPU comparator: 64 × depth-16
- Fixture: .agents/evidence/cms6/sources/recursive-scale64-depth16.mitos
  f2c830c156c30973452a74c70d41a595fdf6585e15e2401ad5529bcb7c640cec
  (byte-identical copy in cpu-stripe0/sources/).
- Prior observation (historical, NOT current proof): one-worker control 1.131–1.167 s vs
  2/4/8 workers 1.156–1.225 s — concurrency observed, no scaling (plan §104-107).
- Required controls: serial + one-worker scheduler + CPU2/4/8 on same binary/shader/flags.

## GPU comparator: 6,631-step closure witness (DISTINCT fixture, not the CPU one)
- Fixture: .agents/evidence/cms7/recursive_nat_closure.mitos
  73b01e4222703fda9b19dd90cf3f8e889824cb151f371188edffab49e3e545b1
- Prior observation (historical): 6,631 steps, 311 parallel, peak claims 2, 104 submits/832 kernels
  (K8) vs 475/475 (K1); PUBLIC-CLI end-to-end wall medians K1 2.61935 s → K8 2.51333 s
  (final_measurements.json warm_public_cli: Python perf_counter enclosing the COMPLETE public
  CLI process, NOT drive-only); cold init ~185/190 s + ~4.5 GiB RSS each. Gate UNACCEPTED
  because same-job CPU median was ~0.0254 s (~98.9x faster) — failure_basis ibid. No K1-comparison
  rerun is required by the gate.
- Required controls: serial + low-width CPU + K1/K8 device on same shader 383ed215….

## Comparator hygiene (GP-A06 check)
- Claimed width ≠ intrinsic parallelism: report peak claims/parallel steps/rounds alongside wall time.
- No repeat of failed long Tree run; no quota-expanded substitute (shared-storage quota
  counterexample, plan §175-183, explicitly blocks representation swaps).
- New larger workloads, if ever proposed, must be ordinary source fixed BEFORE tuning.

## Missing
- Current-tree measurements for both comparators: NOT DONE (runtime-owner lease, forbidden to me).
