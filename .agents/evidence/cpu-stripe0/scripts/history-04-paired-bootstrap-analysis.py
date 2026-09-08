from collections import defaultdict
def boot_ci(vals,n=20000,seed=7808):
 rng=random.Random(seed); m=len(vals); xs=[]
 for _ in range(n): xs.append(statistics.median(vals[rng.randrange(m)] for _ in range(m)))
 xs.sort(); return [xs[int(.025*n)],xs[min(n-1,int(.975*n))]]
summary={'cli':{},'probe':{},'candidate_vs_baseline_wall':{},'candidate_vs_baseline_throughput':{},'diagnostic_scaling':{}}
for typ,records in [('cli',bench['cli']),('probe',bench['probe'])]:
 groups=defaultdict(list)
 for r in records: groups[(r['family'],r['implementation'],r['mode'])].append(r)
 for key,rs in groups.items():
  vals=[r['wall_ns']/1e6 for r in rs]; ent={'median_wall_ms':statistics.median(vals),'min_wall_ms':min(vals),'max_wall_ms':max(vals)}
  if typ=='probe':
   ds=[fields(r['stdout'])['drive_ns']/1e6 for r in rs]; ent.update({'median_drive_ms':statistics.median(ds),'min_drive_ms':min(ds),'max_drive_ms':max(ds)})
  summary[typ][':'.join(key)]=ent
for family in ['public','diag']:
 modes=['serial','cpu2','cpu4','cpu8'] if family=='public' else ['cpu1','cpu2','cpu4','cpu8']
 for mode in modes:
  wall=[]
  for rnd in range(1,8):
   rr={r['implementation']:r['wall_ns'] for r in bench['cli'] if r['family']==family and r['mode']==mode and r['round']==rnd}
   wall.append(rr['candidate']/rr['baseline'])
  ci=boot_ci(wall,seed=7800+len(summary['candidate_vs_baseline_wall']))
  summary['candidate_vs_baseline_wall'][f'{family}:{mode}']={'ratios':wall,'median_ratio':statistics.median(wall),'bootstrap95_median':ci}
  through=[1/x for x in wall]; summary['candidate_vs_baseline_throughput'][f'{family}:{mode}']={'ratios':through,'median_ratio':statistics.median(through),'bootstrap95_median':boot_ci(through,seed=7900+len(summary['candidate_vs_baseline_throughput']))}
for impl in ['baseline','candidate']:
 for mode in ['cpu2','cpu4','cpu8']:
  ratios=[]
  for rnd in range(1,8):
   rr={r['mode']:r['wall_ns'] for r in bench['cli'] if r['family']=='diag' and r['implementation']==impl and r['round']==rnd}
   ratios.append(rr[mode]/rr['cpu1'])
  summary['diagnostic_scaling'][f'{impl}:{mode}/cpu1']={'ratios':ratios,'median_ratio':statistics.median(ratios),'bootstrap95_median':boot_ci(ratios,seed=8000+len(summary['diagnostic_scaling']))}
(evid/'benchmark-summary.json').write_text(json.dumps(summary,indent=2))
print('medians')
for k,v in summary['cli'].items(): print(k,round(v['median_wall_ms'],3),f"[{v['min_wall_ms']:.3f},{v['max_wall_ms']:.3f}]")
print('candidate/base wall')
for k,v in summary['candidate_vs_baseline_wall'].items(): print(k,round(v['median_ratio'],4),[round(x,4) for x in v['bootstrap95_median']])
print('throughput')
for k,v in summary['candidate_vs_baseline_throughput'].items(): print(k,round(v['median_ratio'],4),[round(x,4) for x in v['bootstrap95_median']])
print('scaling')
for k,v in summary['diagnostic_scaling'].items(): print(k,round(v['median_ratio'],4),[round(x,4) for x in v['bootstrap95_median']])