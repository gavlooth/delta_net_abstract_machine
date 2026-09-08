from pathlib import Path
import json, shutil, hashlib, difflib, subprocess, os, time, statistics, re, random
repo=Path('/home/heefoo/Documents/code/c3-experiments/mito')
stripe=Path('/tmp/mitos-cpu-stripe0-candidate')
# Current-production diagnostic controls: only remove CPU N1 guard and route N1 into scheduler.
base_cpu=(repo/'src/delta_cpu.c3').read_text()
assert base_cpu.count(' if (workers == 1) return delta_reduce_net(net, root_interface, config, allocator);')==1
base_diag_cpu=base_cpu.replace(' if (workers == 1) return delta_reduce_net(net, root_interface, config, allocator);\n','',1).replace('CPU workers must be 2..256 and batch size must be 2..256','CPU workers must be 1..256 and batch size must be 2..256',1)
(stripe/'baseline_delta_cpu_diagnostic.c3').write_text(base_diag_cpu)
base_runtime=(repo/'src/mitos_net_runtime.c3').read_text()
old='''   self.reduction = config.workers == 1\n    ? delta_reduce_net(&self.net, self.root, config, self.allocator)\n    : delta_reduce_net_cpu(&self.net, self.root, config, self.allocator);'''
new='''   // Diagnostic-only: exercise the CPU scheduler at one requested worker.\n   self.reduction = delta_reduce_net_cpu(&self.net, self.root, config, self.allocator);'''
assert base_runtime.count(old)==1
(stripe/'baseline_runtime_diagnostic.c3').write_text(base_runtime.replace(old,new))
print('diagnostic baselines prepared')