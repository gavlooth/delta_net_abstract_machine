time_bin='/usr/bin/time'
cli_bins={'baseline_public':'/tmp/mitos-cpu-stripe0-baseline/output/mitos','candidate_public':'/tmp/mitos-cpu-stripe0-candidate/output/mitos','baseline_diag':'/tmp/mitos-cpu-stripe0-baseline-diagnostic/output/mitos','candidate_diag':'/tmp/mitos-cpu-stripe0-candidate-diagnostic/output/mitos'}
modes_threads={'serial':1,'cpu1':1,'cpu2':2,'cpu4':4,'cpu8':8}
def timed(binary,args):
 tf=Path('/tmp/cpu-stripe-time.txt')
 if tf.exists(): tf.unlink()
 t0=time.perf_counter_ns()
 cp=subprocess.run([time_bin,'-f','elapsed_s=%e user_s=%U sys_s=%S maxrss_kb=%M','-o',str(tf),binary,*args],capture_output=True,text=True,timeout=120)
 return {'returncode':cp.returncode,'wall_ns':time.perf_counter_ns()-t0,'timing':tf.read_text().strip() if tf.exists() else '', 'stdout':cp.stdout,'stderr':cp.stderr}
def probe_timed(binary,mode):
 t0=time.perf_counter_ns(); cp=subprocess.run([binary,source,mode],capture_output=True,text=True,timeout=120)
 return {'returncode':cp.returncode,'wall_ns':time.perf_counter_ns()-t0,'stdout':cp.stdout,'stderr':cp.stderr}
for family in ['public','diag']:
 modes=['serial','cpu2','cpu4','cpu8'] if family=='public' else ['cpu1','cpu2','cpu4','cpu8']
 for mode in modes:
  for impl in ['baseline','candidate']:
   key=f'{impl}_{family}'; r=timed(cli_bins[key],['run',source,'--threads',str(modes_threads[mode])]); assert r['returncode']==0,(key,mode,r)
   pr=probe_timed(probe_bins[key],mode); assert pr['returncode']==0,(key,mode,pr)
print('warm complete')
bench={'metadata':{'source':source,'source_sha256':hashlib.sha256(Path(source).read_bytes()).hexdigest(),'rounds':7,'affinity':sorted(os.sched_getaffinity(0)),'loadavg_before':Path('/proc/loadavg').read_text().strip()},'cli':[],'probe':[]}
for rnd in range(7):
 for family in ['public','diag']:
  base_modes=['serial','cpu2','cpu4','cpu8'] if family=='public' else ['cpu1','cpu2','cpu4','cpu8']; shift=rnd%4; order=base_modes[shift:]+base_modes[:shift]
  for mode in order:
   for impl in (['baseline','candidate'] if rnd%2==0 else ['candidate','baseline']):
    key=f'{impl}_{family}'; r=timed(cli_bins[key],['run',source,'--threads',str(modes_threads[mode])]); r.update({'round':rnd+1,'family':family,'implementation':impl,'mode':mode}); bench['cli'].append(r)
 for family in ['public','diag']:
  base_modes=['serial','cpu2','cpu4','cpu8'] if family=='public' else ['cpu1','cpu2','cpu4','cpu8']; shift=rnd%4; order=base_modes[shift:]+base_modes[:shift]
  for mode in order:
   for impl in (['candidate','baseline'] if rnd%2==0 else ['baseline','candidate']):
    key=f'{impl}_{family}'; r=probe_timed(probe_bins[key],mode); r.update({'round':rnd+1,'family':family,'implementation':impl,'mode':mode}); bench['probe'].append(r)
 print('round',rnd+1)
bench['metadata']['loadavg_after']=Path('/proc/loadavg').read_text().strip()
(evid/'benchmark-raw.json').write_text(json.dumps(bench,indent=2))
print('saved',len(bench['cli']),len(bench['probe']))