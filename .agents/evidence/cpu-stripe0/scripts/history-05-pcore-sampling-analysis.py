aff='0-11'; affinity={'metadata':{'cpuset':aff,'classification':'P-core logical CPUs; lscpu cores0-5 CPUs0-11 max4.8-5.1GHz','rounds':7},'cli':[]}
for mode in ['cpu1','cpu2','cpu4','cpu8']:
 for impl in ['baseline','candidate']:
  r=timed('/usr/bin/taskset',['-c',aff,cli_bins[f'{impl}_diag'],'run',source,'--threads',str(modes_threads[mode])]); assert r['returncode']==0,(impl,mode,r)
for rnd in range(7):
 modes=['cpu1','cpu2','cpu4','cpu8']; shift=rnd%4; order=modes[shift:]+modes[:shift]
 for mode in order:
  for impl in (['baseline','candidate'] if rnd%2==0 else ['candidate','baseline']):
   r=timed('/usr/bin/taskset',['-c',aff,cli_bins[f'{impl}_diag'],'run',source,'--threads',str(modes_threads[mode])]); r.update({'round':rnd+1,'implementation':impl,'mode':mode}); affinity['cli'].append(r)
 print('affinity round',rnd+1)
(evid/'affinity-pcore-raw.json').write_text(json.dumps(affinity,indent=2))
aff_summary={}
for impl in ['baseline','candidate']:
 vals={m:{r['round']:r['wall_ns'] for r in affinity['cli'] if r['implementation']==impl and r['mode']==m} for m in ['cpu1','cpu2','cpu4','cpu8']}
 for m in vals:
  xs=[x/1e6 for x in vals[m].values()]; aff_summary[f'{impl}:{m}']={'median_wall_ms':statistics.median(xs),'min_wall_ms':min(xs),'max_wall_ms':max(xs)}
 for m in ['cpu2','cpu4','cpu8']:
  rs=[vals[m][i]/vals['cpu1'][i] for i in range(1,8)]; aff_summary[f'{impl}:{m}/cpu1']={'ratios':rs,'median_ratio':statistics.median(rs),'bootstrap95_median':boot_ci(rs,seed=8100+len(aff_summary))}
(evid/'affinity-pcore-summary.json').write_text(json.dumps(aff_summary,indent=2))
for k,v in aff_summary.items(): print(k,{x:(round(y,4) if isinstance(y,float) else y) for x,y in v.items() if x!='ratios'})