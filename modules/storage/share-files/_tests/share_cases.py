# share_cases.py SHARE.PY: made-up files in a folder below argv[2] on a btrfs disk
# To see them red on an older share.py: CASES_GO_ON=1.
import fcntl,signal
import os,sys,subprocess,hashlib,json,tempfile,shutil,threading,time,random
S=os.path.abspath(sys.argv[1]); B=tempfile.mkdtemp(dir=sys.argv[2])
def put(p,b): os.makedirs(os.path.dirname(f'{B}/{p}'),exist_ok=True); open(f'{B}/{p}','wb').write(b)
def run(*a,d='.',all=True): 
    p=subprocess.run([sys.executable,S,'--record',B+'.log','--rest','0',*(['--all'] if all else []),*a,f'{B}/{d}'],capture_output=True,text=True); return p,json.loads(p.stdout) if p.stdout.startswith('{') else {}
def look(): return [(p:=os.path.join(r,f),(s:=os.lstat(p)).st_size,s.st_mode,s.st_uid,s.st_mtime_ns,s.st_ctime_ns,s.st_ino,hashlib.sha256(open(p,'rb').read()).hexdigest()) for r,_,fs in os.walk(B) for f in sorted(fs)]
def own(p): return int(subprocess.run(['btrfs','filesystem','du','--raw',f'{B}/{p}'],capture_output=True,text=True).stdout.splitlines()[1].split()[1])
bad=[]
def say(n,ok,*x): print(('ok: ' if ok else 'FAILED: ')+n,*([] if ok else [str(y)[-300:] for y in x]),flush=True); ok or bad.append(n); ok or os.environ.get('CASES_GO_ON') or sys.exit(1)
def patched(a,b):
    """share.py with one line more, where something happens to it."""
    t=open(S).read(); assert t.count(a)==1,(a,t.count(a)); open(B+'.py','w').write(t.replace(a,b)); return B+'.py'
PART="        length = min(size - done, CHUNK)"; WALKED='log["walk_s"] ='
def cmd(src,d,*a): return [sys.executable,src,'--record',B+'.log','--all',*a,f'{B}/{d}']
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
    # the four points of 601a, 2027-01-01
    part=40_000_000; one=R.randbytes(1_000_000)*40; put('l1/v/large',one); put('l2/v/large',one); os.sync(); f=patched(PART,"        time.sleep(1)\n"+PART); t=time.time()
    os.makedirs(B+'/large'); os.rename(B+'/l1',B+'/large/l1'); os.rename(B+'/l2',B+'/large/l2')
    p=subprocess.run(cmd(f,'large','--rest','0','--minutes','0.025'),capture_output=True,text=True); l=json.loads(p.stdout); say('a limit ends it in the middle of a large file',p.returncode==4 and l['end']=='the time is over' and l['shared_bytes']<part,p.returncode,l)
    p=subprocess.run(cmd(S,'large','--dry-run','--minutes','0'),capture_output=True,text=True); say('a limit ends the walk too',p.returncode==4 and json.loads(p.stdout)['end']=='the time is over',p.returncode,p.stdout)
    put('rest/r1/v/large',R.randbytes(1000)+one); put('rest/r2/v/large',open(B+'/rest/r1/v/large','rb').read()); put('rest/r1/v/next',big); put('rest/r2/v/next',big); os.sync(); f=patched(PART,"        time.sleep(0.5)\n"+PART); p=subprocess.run(cmd(f,'rest','--rest','3'),capture_output=True,text=True); l=json.loads(p.stdout); say('the rest follows the work, after a large file too: 1.5 s of work, 4.5 s of rest before the next file',l['seconds']>=6.2 and l['shared_files']==2,l['seconds'])
    put('p/a/v/f',big); put('p/b/v/f',big); put('p/c/v/f',big); os.sync(); f=patched(WALKED,"print('WALKED',file=sys.stderr,flush=True); sys.stdin.readline(); "+WALKED); q=subprocess.Popen(cmd(f,'p','--rest','0'),stdin=subprocess.PIPE,stdout=subprocess.PIPE,stderr=subprocess.PIPE,text=True); q.stderr.readline(); os.unlink(B+'/p/b/v/f'); os.mkfifo(B+'/p/b/v/f')
    try: o=q.communicate('\n',timeout=8)[0]; l=json.loads(o); say('a pipe in the place of a file does not hold it up, and the others are shared',q.returncode==0 and l['shared_files']==1 and l['failed']==1,l)
    except subprocess.TimeoutExpired: q.kill(); q.communicate(); say('a pipe in the place of a file does not hold it up, and the others are shared',False,'it hangs')
    put('k/a/v/f',big[:200000]); put('k/b/v/f',big[:200000]); os.sync(); L=B+'.lock'; h=open(L,'a'); fcntl.flock(h,fcntl.LOCK_EX); p=subprocess.run(cmd(S,'k','--not-beside',L),capture_output=True,text=True); say('while the mover runs it does nothing and ends with 4',p.returncode==4 and own('k/b/v/f')>0 and 'another' in p.stdout,p.returncode,p.stdout,p.stderr); h.close()
    def free():
        x=open(L,'a')
        try: fcntl.flock(x,fcntl.LOCK_EX|fcntl.LOCK_NB); return True
        except OSError: return False
        finally: x.close()
    f=patched(PART,"        time.sleep(3)\n"+PART); q=subprocess.Popen(cmd(f,'k','--not-beside',L),stdout=subprocess.DEVNULL,stderr=subprocess.DEVNULL); time.sleep(1.5); held=not free(); q.kill(); q.wait(); say('it holds the lock of the mover while it works, and a kill lets it go',held and free(),held,free())
    open(B+'.log','wb').write(b'\xff\xfe\x00broken\n7\n"x"\n{"end": "all done"}\n'); p,l=run(all=False); say('a record that is no text, or says something else, does not stop it',p.returncode==0,p.stderr)
    print(f'{len(bad)} FAILED' if bad else 'ALL GOOD')
finally:
    shutil.rmtree(B)
    for x in('.log','.py','.lock'): os.path.exists(B+x) and os.unlink(B+x)
sys.exit(bool(bad))
