# share_cases.py SHARE.PY: made-up files in a folder below argv[2] on a btrfs disk
import os,sys,subprocess,hashlib,json,tempfile,shutil,threading,time,random
S=os.path.abspath(sys.argv[1]); B=tempfile.mkdtemp(dir=sys.argv[2])
def put(p,b): os.makedirs(os.path.dirname(f'{B}/{p}'),exist_ok=True); open(f'{B}/{p}','wb').write(b)
def run(*a,d='.',all=True): 
    p=subprocess.run([sys.executable,S,'--record',B+'.log','--rest','0',*(['--all'] if all else []),*a,f'{B}/{d}'],capture_output=True,text=True); return p,json.loads(p.stdout) if p.stdout.startswith('{') else {}
def look(): return [(p:=os.path.join(r,f),(s:=os.lstat(p)).st_size,s.st_mode,s.st_uid,s.st_mtime_ns,s.st_ctime_ns,s.st_ino,hashlib.sha256(open(p,'rb').read()).hexdigest()) for r,_,fs in os.walk(B) for f in sorted(fs)]
def own(p): return int(subprocess.run(['btrfs','filesystem','du','--raw',f'{B}/{p}'],capture_output=True,text=True).stdout.splitlines()[1].split()[1])
def say(n,ok,*x): print(('ok: ' if ok else 'FAILED: ')+n,*([] if ok else x),flush=True); ok or sys.exit(1)
try:
    R=random.Random(1); big=R.randbytes(700001); big2=bytearray(big); big2[600000]^=1
    for d in('one','two','three'): put(d+'/x/same.bin',big)
    put('four/x/same.bin',bytes(big2)); put('one/x/small.txt',b'a'*900); put('two/x/small.txt',b'a'*900); os.chmod(B+'/two/x/same.bin',0o440); os.utime(B+'/three/x/same.bin',(1,1)); os.sync()
    was=look(); p,l=run('--min-kib','0'); say('identical files share their blocks, and nothing else of any file changes',p.returncode==0 and l['shared_files']==2 and own('two/x/same.bin')==own('three/x/same.bin')==0 and look()==was,p.stdout,p.stderr)
    say('a file with one other byte is not shared whole, and small ones are left',l['differ']==1 and l['small']>=1 and own('four/x/same.bin')>0,l)
    p,l=run(); say('a second time there is nothing to do',l['already']==2 and l['shared_files']==0,l)
    open(B+'/two/x/extra','w').close(); os.chmod(B+'/two/x/same.bin',0o640); f=open(B+'/two/x/same.bin','r+b'); f.seek(300000); f.write(b'EDIT'); f.close(); h=lambda d: hashlib.sha256(open(f'{B}/{d}/x/same.bin','rb').read()).digest(); say('an edit of one leaves the others alone',h('one')==h('three')==hashlib.sha256(big).digest()!=h('two'))
    # a file that somebody writes all the time while it is shared
    n=4<<20; base=R.randbytes(n); put('w1/y/live.bin',base); put('w2/y/live.bin',base); os.sync(); want=bytearray(base); stop=False; c=0
    def write():
        global c
        r=random.Random(2); f=os.open(B+'/w2/y/live.bin',os.O_RDWR)
        while not stop:
            o=r.randrange(n-4096); x=r.randbytes(r.randrange(1,4096)) if r.random()<.5 else base[o:o+2048]; os.pwrite(f,x,o); want[o:o+len(x)]=x; c+=1
        os.close(f)
    t=threading.Thread(target=write); t.start(); k=0; e=time.time()+8
    while time.time()<e: run('--min-kib','1000'); k+=1
    stop=True; t.join(); os.sync(); say(f'a file that is written meanwhile ({c} writes, {k} passes) has every write, and the other one none of them',open(B+'/w2/y/live.bin','rb').read()==bytes(want) and open(B+'/w1/y/live.bin','rb').read()==base and c>1000)
    p,l=run('--minutes','0'); say('the time limit ends it with 4',p.returncode==4 and l['end']=='the time is over',p.returncode,l)
    for n,x,why in(('little room in no chunk',['--unallocated-gib','999999'],'little unallocated'),('metadata that grows',['--metadata-grows-mib','-1'],'the metadata grows'),('a server that does not answer',['--ask','127.0.0.1:1'],'the server is slow')):
        p,l=run('--look-every','0',*x); say(n+' ends it with 4',p.returncode==4 and l['end']==why,p.returncode,l)
    run(); p,l=run(all=False); say('the next night it has nothing to look at',l['candidates']==0,l)
    time.sleep(1); put('n1/z/new.bin',big[:300000]); put('n2/z/new.bin',big[:300000]); os.sync(); p,l=run('--minutes','0',all=False); q,m=run(all=False); say('what came since is taken, also when a limit cut the night before',p.returncode==4 and m['candidates']==1 and m['shared_files']==1,l,m)
    open(B+'.log','a').write('{"began": 1, "en'); p,l=run(all=False); say('a record that was cut off does not stop it',p.returncode==0,p.stderr)
    print('ALL GOOD')
finally: shutil.rmtree(B); os.path.exists(B+'.log') and os.unlink(B+'.log')
