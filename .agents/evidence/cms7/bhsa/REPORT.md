# CMS-7 K8 bounded host-stage attribution (BHSA)

## Scope and provenance

This is an attribution experiment, not an optimization. It ran only the existing ordinary closure source at K8, with the retained shader, quota/result path, and semantic work unchanged. Temporary timing instrumentation existed only in `/tmp/mitos-bhsa/iso`; the production runtime source tree was not changed.

- Source checkpoint at publication: `da3a044a4e812d5dc7f50947900b1226b9696dd5`.
- Closure SHA-256: `73b01e4222703fda9b19dd90cf3f8e889824cb151f371188edffab49e3e545b1`.
- Shader SHA-256: `383ed2158567f028ffc2cfd12e5669998ec834eca20372955ccdad3a5b14aa15`.
- Instrumented isolated executable SHA-256: `70e0496d7aafd85e18c7e455c30f5fd418d9a7847236da6e64c406fca07d05ec`.
- Uninstrumented control executable SHA-256: `4f5db7d17f551b6385b08335fda48b8b88b796c5c7b5b5250d5f19a21d03fd8c`.

The raw command harness, patch, hashes, stdout, and stderr are retained beside this report. The harness executed one warm-up, three serial timed public CLI processes with `BHSA_TIMING=1`, then one uninstrumented public CLI process. No new cold run, Tree workload, shader, or optimization was introduced.

Control-provenance qualification: post-run review verified that the executable actually invoked at `/tmp/mitos-bhsa/mitos` has the same `4f5db7…` hash as the contemporaneous `build/mitos`, and its shader hash is `383ed215…`. The archived old-control record has the invocation and hashes, but not its build transcript, source-tree identity, compiler identity, or flags. It therefore proves the observed same stdout and zero exit status only; it does **not** establish semantic/work equivalence or a same-source/same-flags control. Its hash differs from the earlier retained K8 artifact hash, which does not itself establish a source difference. A clean, unbuilt control workspace is retained for a separately granted provenance-repair run.

## Correctness and parity

Every warm-up, measured, and control process exited `0` and printed `[42, 42, 42, 42, 42, 42, 42, 42]`; this is stdout/status parity only. Each timed measured run reported `clock_ok=1` and identical retained semantic/counter values:

| field | value |
| --- | ---: |
| steps | 6631 |
| practical | 1548 |
| parallel | 311 |
| rounds | 49 |
| peak claims | 2 |
| conflicts | 0 |
| checkpoints / submits / waits | 104 / 104 / 104 |
| kernels | 832 |
| terminal state | 1 |

## Host-wall attribution (three measured warm processes)

All figures below are monotonic host-thread elapsed time. `wait` is the time in existing `vkWaitForFences`: it includes outstanding device work plus driver, fence, and OS scheduling wait. It is neither fence overhead nor GPU elapsed time. No timestamp queries were used, so neither `wait` nor any residual is GPU kernel time.

| bucket | median | range |
| --- | ---: | ---: |
| session creation | 727.389 ms | 723.286–740.250 ms |
| drive | 1839.138 ms | 1786.618–1850.479 ms |
| buffer setup/upload | 61.111 ms | 60.270–61.613 ms |
| submit | 9.908 ms | 9.682–10.060 ms |
| wait | 1714.902 ms | 1666.533–1727.733 ms |
| cache maintenance | 0.262 ms | 0.220–0.277 ms |
| host housekeeping | 0.168 ms | 0.161–0.177 ms |
| readback | 8.049 ms | 7.344–9.416 ms |
| indexed export | 1.218 ms | 1.080–2.297 ms |
| export validation | 0.095 ms | 0.089–0.212 ms |
| import | 1.342 ms | 1.041–1.370 ms |
| owned teardown | 2.758 ms | 1.792–4.142 ms |
| CLI lower | 1.321 ms | 1.254–2.099 ms |
| CLI compile | 1.538 ms | 1.400–1.688 ms |

The `drive` clock starts immediately before `execution.drive()` and therefore excludes session creation. The `CLI dispatch` clock includes session, drive, output handling, and owned teardown; its median was 2575.922 ms. The full known sequential CLI accounting (`lower + compile + dispatch`) was 2579.560 ms median (2520.130–2586.831 ms). Source parsing before the existing `process_parsed_source` boundary, CLI/process setup, and the resolution difference to external wall remain explicitly unaccounted.

### Disjoint closure invariants

For each measured process, the nine disjoint in-drive components (`indexed_export`, `export_validate`, `buffer_setup`, `submit`, `wait`, `cache_maint`, `host_house`, `readback`, `import`) summed exactly with an explicit `drive_residual` to `drive`.

- In-drive component sum: 1799.921 ms median (1747.509–1809.199 ms).
- Explicit in-drive residual: 39.217 ms median (39.109–41.279 ms).
- `CLI dispatch - (session + drive + teardown)`: 0.365 ms median (0.356–0.647 ms), the explicit small dispatch remainder.
- `wait / drive`: 0.932787 median, range 0.932449–0.933668.

This is host-bucket closure, not device-time closure. The external `/usr/bin/time -v` wall values are rounded to 0.01 s, so they are used only for the whole-process comparison; no exact residual to that rounded number is asserted.

## Unprovenanced uninstrumented comparison

Timed instrumented external wall values were 2.59, 2.58, and 2.52 s (median 2.58 s; range 2.52–2.59 s). The old uninstrumented process recorded 2.52 s. `/usr/bin/time -v` reports these values at 0.01 s resolution. Because the control lacks the required source/flags/compiler/work provenance and there is only one control process, this comparison cannot bound observer effect, establish overhead, or support any speed claim. The values are retained as raw observations only.

The 2.51 s warm-up is recorded only as the prescribed warm-up observation. Earlier isolated instrumentation verification had already exercised the driver/shader state, so it must not be described as a cold-cache result.

## Evidence-backed next source-grounded step

The evidence establishes that the existing serialized checkpoint path is wait-dominant on the host: `mitos_vulkan_dispatch.inc` increments `fence_wait_calls` and calls `vkWaitForFences` once per checkpoint, and this workload retained 104 such calls. It does not establish why that host wait occurs or how much is GPU execution.

If real device-time attribution is required before choosing an optimization, the next bounded step is a separately gated timestamp-query experiment around the existing command-buffer work. It must first validate `timestampValidBits`, `timestampPeriod`, availability/result ordering, query reset/order, wrap handling, and the query path's overhead against a matched no-query control. It must retain the same K8 source/shader/result/counters and must report unavailable or invalid timestamps rather than infer GPU time from `wait` or host residual. No fence or kernel optimization follows from this BHSA evidence alone.
