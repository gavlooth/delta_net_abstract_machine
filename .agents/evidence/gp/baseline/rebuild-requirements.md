# Rebuild requirements (for runtime owner; I MUST NOT build)

Because /tmp/mitos-cms5/* fixtures and current build/* binaries predate this plan and their
flag provenance is unverified, the runtime owner must before any GP-A comparison:

1. Rebuild `build/mitos` from the pinned tree (hashes in GP-A01) with the documented flags
   `-O2 --safe=yes --single-module=yes`, recording exact command, c3c version
   (0.8.2 / git 9516a396…), and resulting binary hash.
2. Recompile `build/delta_net.spv` from shaders/delta_net.comp (79aa56be…) if the shader or
   toolchain changed; confirm hash 383ed215… or record the new one with reason.
3. Restore /tmp/mitos-cms5 fixtures (cell-tail-008.mitos, foreign-tail-008.mitos, resource_probe.c3,
   project.json, run_matrix.py, run_aot_matrix.py) into the repo or evidence dir if /tmp was cycled;
   cms5 hashes: probe dbe00d0a…, project 44845eed…, cell 0e96b159…, foreign 3783cdbd….
4. Re-hash sanitizer binaries (mitos-address/thread/memory) or rebuild them; do not cite their
   current bytes as current-tree evidence.
5. Preserve the `jj` stack below the plan commit (mmntuuow/mqpqryuw) so comparisons name the exact tree.
