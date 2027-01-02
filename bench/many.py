from bench import *
b=sys.argv[1];samples=int(sys.argv[2]);files=int(sys.argv[3]);print(b,samples,files,os.getloadavg())
for k in sys.argv[4:]:
 path=k+'/Chain.swift';first=Path(path).read_bytes().index(b'print(b')+6
 for workers in [1,4,8]:
  data=defaultdict(list);modes=['poolParse','poolEmit','poolActual']
  for i in range(samples):
   for mode in list(__import__('itertools').permutations(modes))[i%6]:
    lines=subprocess.check_output(['./'+b,path,'4','1024',mode,str(workers),str(first),str(files)],text=True).splitlines();assert len(lines)==8,lines
    for j in range(4):
     _,w,f,n,cpu,wall,avg=lines[2*j].split();n=int(n);assert n==files*1024 and int(w)==workers
     ins,cy=map(int,lines[2*j+1].split()[-2:]);data[mode].append([ins/n,cy/n,1e3*n/int(wall),float(avg),100*float(avg)/8,n,int(wall),int(cpu)])
  print('pool',workers,k,os.getloadavg())
  for mode in modes:
   d=data[mode];print(mode,'ins/link,cycles/link,Mlink/s,cpu,util%',*(stats([r[c] for r in d]) for c in range(5)))
   print('sum links, seconds, CPU seconds, aggregate Mlinks/s, cores',sum(x[5] for x in d),*(round(x,4) for x in [sum(x[6] for x in d)*1e-9,sum(x[7] for x in d)*1e-9,1e3*sum(x[5] for x in d)/sum(x[6] for x in d),sum(x[7] for x in d)/sum(x[6] for x in d)]))
  def val(z,c):return median([x[c] for x in data[z]])
  print('useful throughput actual/emit %.2f%%, cycles emit/actual %.2f%%'%(100*val('poolActual',2)/val('poolEmit',2),100*val('poolEmit',1)/val('poolActual',1)))
