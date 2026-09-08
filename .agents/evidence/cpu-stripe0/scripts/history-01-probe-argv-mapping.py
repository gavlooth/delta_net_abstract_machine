source='/tmp/mitos-cpu-cms6-drain-candidate/recursive-scale64-depth16.mitos'
evid=repo/'.agents/evidence/cpu-stripe0'; evid.mkdir(parents=True,exist_ok=True)
probe_bins={
 'baseline_public':'/tmp/mitos-cpu-stripe0-baseline/output/probe',
 'candidate_public':'/tmp/mitos-cpu-stripe0-candidate/output/probe',
 'baseline_diag':'/tmp/mitos-cpu-stripe0-baseline-diagnostic/output/probe',
 'candidate_diag':'/tmp/mitos-cpu-stripe0-candidate-diagnostic/output/probe'}
probe_modes={'baseline_public':['serial','cpu2','cpu4','cpu8'],'candidate_public':['serial','cpu2','cpu4','cpu8'],'baseline_diag':['cpu1','cpu2','cpu4','cpu8'],'candidate_diag':['cpu1','cpu2','cpu4','cpu8']}
probe_once={}
for impl,binary in probe_bins.items():
 for mode in probe_modes[impl]:
  cp=subprocess.run([binary,source,mode],capture_output=True,text=True,timeout=120)
  probe_once[f'{impl}:{mode}']={'returncode':cp.returncode,'stdout':cp.stdout,'stderr':cp.stderr}
  print(impl,mode,cp.returncode,cp.stdout.splitlines()[2] if cp.stdout else cp.stderr[:100])
(evid/'probe-correctness-matrix.json').write_text(json.dumps(probe_once,indent=2))