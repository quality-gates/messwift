from bench import *
from itertools import permutations
b=sys.argv[1];samples=int(sys.argv[2]);n=int(sys.argv[3]);print(b,samples,n,'loads',os.getloadavg())
for k in sys.argv[4:]:
 size=int(re.search('[0-9]+',k)[0]);lines=subprocess.check_output(['/bin/bash','-c','ulimit -s 65000; exec "$@"','bash','./'+b,k+'/Chain.swift',str(samples),str(size),'within',str(n)],text=True).splitlines();assert len(lines)==6*samples;data=defaultdict(list)
 for j in range(samples*3):
  name,i,links,cpu,wall=lines[2*j].split();links=int(links);assert int(i)==j//3 and links==n*size
  ins,cy=map(int,lines[2*j+1].split()[-2:]);data[name].append([ins/links,cy/links,cy/int(cpu),int(cpu)/int(wall),ins/cy])
 print(k,os.getloadavg(),'links/phase',samples*n*size)
 for col,unit in enumerate(['instructions','cycles','cycles/CPU-ns','active','IPC']):
  a=[[x[col] for x in data[m]] for m in ['parse','emit','actual']];print(unit,*(stats(x) for x in a), 'med ratio %.2f%%'%(100*median(a[1])/median(a[2])), 'paired ratios',stats([100*y/z for y,z in zip(a[1],a[2])]))
 Path(b+'-'+k+'-'+sys.argv[2]+'.samples').write_text('\n'.join(lines)+'\n')
