#!/bin/bash
# BHSA bounded measurement harness. Approved scope only:
# K8 isolated binary, same closure source/shader/quotas, 1 warmup + 3 warm measured + matched uninstrumented overhead control.
ISO=/tmp/mitos-bhsa/iso-out/mitos
SRC=/home/heefoo/Documents/code/c3-experiments/mito/.agents/evidence/cms7/recursive_nat_closure.mitos
SHD=/tmp/mitos-bhsa/iso-out/delta_net.spv
OUT=/tmp/mitos-bhsa/runs
mkdir -p "$OUT"
sha256sum "$ISO" "$SHD" "$SRC" | tee "$OUT/provenance.sha256"
echo "--- warmup (timed binary, BHSA on; cache-miss reported as warmup observation only) ---"
BHSA_TIMING=1 /usr/bin/time -v "$ISO" vulkan "$SRC" "$SHD" >"$OUT/warmup.out" 2>"$OUT/warmup.err"; echo "warmup exit=$?" | tee -a "$OUT/warmup.err"
tail -n 3 "$OUT/warmup.err"
for i in 1 2 3; do
  echo "--- measured $i ---"
  BHSA_TIMING=1 /usr/bin/time -v "$ISO" vulkan "$SRC" "$SHD" >"$OUT/measured_$i.out" 2>"$OUT/measured_$i.err"; echo "exit=$?"
  grep -h "BHSA" "$OUT/measured_$i.err"
done
echo "--- overhead control: pristine current-tree release binary, same job, BHSA unset ---"
sha256sum /home/heefoo/Documents/code/c3-experiments/mito/build/mitos | tee "$OUT/control.provenance"
/usr/bin/time -v /tmp/mitos-bhsa/mitos vulkan "$SRC" /tmp/mitos-bhsa/delta_net.spv >"$OUT/control.out" 2>"$OUT/control.err"; echo "exit=$?"
grep -E "Elapsed|Maximum resident" "$OUT/control.err"
for i in 1 2 3; do grep -E "Elapsed|Maximum resident" "$OUT/measured_$i.err"; done
