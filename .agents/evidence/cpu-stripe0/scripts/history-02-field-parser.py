def fields(text):
 lines=text.strip().splitlines(); out={}
 for line in lines[:3]:
  for k,v in re.findall(r'([a-z_]+)=([0-9]+)',line): out[k]=int(v)
 out['formatted']=lines[3] if len(lines)>3 else ''
 return out
semantic_keys=['steps','beta','practical','kernel_dispatches','device_parallel','device_rounds','device_peak','nodes_live','nodes_high','ports_high','wires_high']
for family in ['public','diag']:
 modes=['serial','cpu2','cpu4','cpu8'] if family=='public' else ['cpu1','cpu2','cpu4','cpu8']
 for m in modes:
  a=fields(probe_once[f'baseline_{family}:{m}']['stdout']); b=fields(probe_once[f'candidate_{family}:{m}']['stdout'])
  print(family,m,{k:(a[k],b[k]) for k in semantic_keys if a[k]!=b[k]},a['formatted']==b['formatted'])