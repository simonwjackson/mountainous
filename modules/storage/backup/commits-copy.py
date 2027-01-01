"""Every 5 minutes: each repository below ROOTS that has a commit no host of HOSTS is known to have, all refs, to a bare one on another machine (commits-copy.nix).
It began as a stopgap on 2026-12-29: 89 commits of one day had no second copy until the night.

Each run looks at every repository, by file times only. Git runs where something moved since the last good push. `git push` sends what is new.
Detached worktrees go as refs/worktree-heads/, stashes as refs/stashes/. A repository's own refs in a name of OURS go as refs/own-NAME/.
A partial or shallow clone cannot be pushed: git lacks what only its remote has. Of those goes one file: the refs, an empty line, and a pack of what lies here. The other side keeps the old tip of what is rewritten or gone (commits-store.sh).
A whole good run says "good" there, one with failures says which; the other side raises the alarm (commits-fresh.sh).
A remote on this machine is no second copy, and neither is one on a host that HOSTS does not name: it can be away, wiped, or gone tomorrow.
Not held: what only a reflog names, and the index. The nightly copy has them.
Wants ROOTS, SKIP (folders that hold only what came from elsewhere), HOSTS, STATE_DIRECTORY, TO (the start of the address, as in ssh://x@y) and SSH."""
import fnmatch,hashlib,json,os,re,subprocess,sys,tempfile,time
E={**os.environ,'GIT_OPTIONAL_LOCKS':'0','GIT_NO_LAZY_FETCH':'1','GIT_TERMINAL_PROMPT':'0','GIT_SSH_COMMAND':os.environ['SSH'],'LC_ALL':'C'}
OURS={'kept','worktree-heads','stashes','top'}   # below refs/ there: the store refuses the first from here, the others are made here
TO=os.environ['TO']; HOSTS=os.environ['HOSTS'].lower().split()
class Bad(Exception): pass
class SkipFile(Bad): pass
class RoomTimeout(SkipFile): pass
class Full(SkipFile): pass
class Oversize(Full): pass
SIZE_TTL = 6 * 3600

def git(store,*a,given=None,ok=(0,)):
    p=subprocess.run(['git','-c','core.fsmonitor=false','-c','core.hooksPath=/dev/null','-c','pack.window=0','-c','pack.threads=2','--git-dir='+store,*a],input=given,capture_output=True,text=True,errors='surrogateescape',env=E,cwd='/')
    if p.returncode not in ok: raise Bad(f'git {a[0]}: '+' '.join([l for l in p.stderr.splitlines() if l.startswith(('fatal','error',' ! '))] or p.stderr.split())[:300])
    return p.stdout
def text(p):
    try: return open(p,errors='surrogateescape').read()
    except (FileNotFoundError,NotADirectoryError): return ''
def stores(roots):
    """Every repository: .git folders, what a worktree's .git file leads to, and bare ones."""
    for r in roots: os.path.isdir(r) or sys.exit(f'NOT WHOLE: {r} is not there')
    skip=[x for d in os.environ.get('SKIP','').split() for x in('-path',d,'-prune','-o')]
    p=subprocess.run(['find',*roots,*skip,'(','-name','.git','-o','-type','d','-name','objects',')','-print0','-prune'],stdout=subprocess.PIPE,stderr=subprocess.DEVNULL)
    if p.returncode not in(0,1): sys.exit(f'NOT WHOLE: find ended with {p.returncode}')
    found=set()
    for x in p.stdout.decode(errors='surrogateescape').split('\0')[:-1]:
        at=os.path.dirname(x) if os.path.basename(x)=='objects' else x
        if os.path.isfile(at):
            to=text(at).strip()
            if not to.startswith('gitdir: '): continue
            at=os.path.join(os.path.dirname(at),to[8:])
        at=os.path.join(at,text(at+'/commondir').strip() or '.')
        if os.path.exists(at+'/HEAD') and os.path.isdir(at+'/objects') and (os.path.isdir(at+'/refs') or os.path.isdir(at+'/reftable')): found.add(os.path.realpath(at))
    return sorted(found)
def heads(store):
    """{ref there: commit}: what no ref of the repository names. The HEAD of a detached worktree, and every stash (git names only the newest)."""
    try: names=sorted(os.listdir(store+'/worktrees'))
    except (FileNotFoundError,NotADirectoryError): names=[]
    r={'refs/worktree-heads/'+hashlib.sha256(n.encode(errors='surrogateescape')).hexdigest()[:16]:text(f'{store}/{n}HEAD').strip() for n in ['',*(f'worktrees/{n}/' for n in names)]}
    r|={'refs/stashes/'+l.split()[1][:16]:l.split()[1] for l in text(store+'/logs/refs/stash').splitlines() if len(l.split())>1}
    return {n:s for n,s in r.items() if re.fullmatch('[0-9a-f]{40,64}',s) and set(s)!={'0'}}
def look(store):
    """Changes whenever a ref, a HEAD or a remote does. No process."""
    h=hashlib.sha256(json.dumps(heads(store)).encode())
    def one(p):
        try: s=os.stat(p); h.update(f'{p}\0{s.st_mtime_ns}\0{s.st_size}\0'.encode(errors='surrogateescape'))
        except OSError: pass
    for p in('packed-refs','config','shallow'): one(f'{store}/{p}')
    for top in('refs','reftable'):
        for d,ds,fs in os.walk(f'{store}/{top}'):
            ds.sort(); [one(f'{d}/{f}') for f in sorted(fs)]
    return h.hexdigest()
def alone(store,refs,more):
    """None, or for rev-list what it has that no remote on a host of HOSTS is known to keep. For work done here (branches, worktrees, stashes) that is
    only what the remote's main branch holds: another branch there can be deleted, and git here would not know. For tags any branch of it will do."""
    url={}; to=[]   # every address of a remote has to be one of HOSTS
    for x in git(store,'config','-z','--get-regexp',r'^remote\..*\.(url|pushurl|fetch)$',ok=(0,1)).split('\0')[:-1]:
        k,_,v=x.partition('\n'); n,what=k[7:].rsplit('.',1)
        if what=='fetch': to.append((n,v.partition(':')[2]))
        else: url.setdefault(n,[]).append(v)
    def safe(u):
        m=re.match(r'(?:https?|ssh|git|git\+ssh)://(?:[^/@]*@)?([^/:]+)',u) or re.match(r'(?:[\w.-]+@)?([\w.-]+):(?!//)',u)
        return bool(m) and m[1].lower() in HOSTS
    ok=[d for n,d in to if n in url and all(map(safe,url[n])) and d.startswith('refs/remotes/')]
    away={r:s for s,r in refs if any(fnmatch.fnmatchcase(r,p) for p in ok)}; own=[s for s,r in refs if r not in away and not r.startswith('refs/tags/')]+[*more.values()]; tags=[s for s,r in refs if r.startswith('refs/tags/')]
    main=[next((away[p[:-1]+b] for b in('HEAD','main','master') if p[:-1]+b in away),None) for p in ok if p.endswith('/*')]
    def left(what,but): return bool(what) and bool(git(store,'rev-list','-n1','--stdin',given='\n'.join([*what,*('^'+s for s in but)])+'\n').strip())
    main=[s for s in main if s]; tagged=left(tags,away.values())
    return '\n'.join([*own,*(tags if tagged else []),*('^'+s for s in main)])+'\n' if tagged or left(own,main) else None
def held(store,refs):
    """The refs whose commit is there. A remote-tracking one that lost its commit is no work of anybody here; any other one is."""
    gone={l.split()[0] for l in git(store,'cat-file','--batch-check',given='\n'.join(s for s,_ in refs)+'\n').splitlines() if l.endswith(' missing')}
    lost=[r for s,r in refs if s in gone and not r.startswith('refs/remotes/')]
    if lost: raise Bad(f'{len(lost)} refs name a commit that is not there: '+' '.join(lost)[:200])
    return [(s,r) for s,r in refs if s not in gone]
def place(store): return store.removesuffix('/.git').removesuffix('.git')+'.git'
def there(word,given=None,file=subprocess.DEVNULL):
    """One word to the other side; its answer, or None when that failed."""
    p=subprocess.run([*os.environ['SSH'].split(),TO.removeprefix('ssh://'),word],stdout=subprocess.PIPE,**({'stdin':file} if given is None else {'input':given.encode(errors='surrogateescape')}))
    return None if p.returncode else p.stdout.decode().strip()
def answers():
    """The store's id. A busy one gets some time: 20, 40 and 60 s. None: it does not answer."""
    for wait in [*map(int,os.environ.get('WAITS','20 40 60').split()),None]:
        at=there('id')
        if at or wait is None: return at
        print(f'the store does not answer; again in {wait} s',flush=True); time.sleep(wait)
def file_command(word, file=subprocess.DEVNULL, timeout=None):
    return subprocess.run([*os.environ['SSH'].split(),TO.removeprefix('ssh://'),word],stdin=file,capture_output=True,timeout=timeout)

def room(store):
    p=file_command(f"room '{place(store)}'",timeout=15)
    if p.stderr: return None
    if p.returncode==3 and p.stdout==b'room 0\n': return 0
    if p.returncode==0 and re.fullmatch(rb'room [1-9][0-9]{0,18}\n',p.stdout): return int(p.stdout[5:])
    return None

def send_file(store,refs,more,want,free,previous,missing='allow-promisor'):
    header=''.join(f'{s} {r}\n' for s,r in [*sorted(refs),*((s,n) for n,s in sorted(more.items())),*((s,'shallow') for s in text(store+'/shallow').split())]).encode(errors='surrogateescape')+b'\n'
    # The header names the refs; want also names the remote tips that Git subtracts.
    digest=hashlib.sha256(header+want.encode()+b'\0'+missing.encode()).hexdigest()
    size=previous[1] if previous and previous[0]==digest else None
    if free==0: raise Full('store files over the limit')
    if free is not None and size is not None and free<size: raise Oversize(size,digest,previous[2])
    with tempfile.TemporaryFile(dir=os.environ['STATE_DIRECTORY']) as f:
        f.write(header); f.flush()
        p=subprocess.run(['git','-c','core.fsmonitor=false','-c','pack.threads=1','--git-dir='+store,'pack-objects','--revs','--stdout','--quiet','--window=0','--missing='+missing],input=want.encode(),stdout=f,stderr=subprocess.PIPE,env=E,cwd='/')
        if p.returncode: raise Bad('git pack-objects: '+p.stderr.decode(errors='replace')[:300])
        size=f.tell()
        if free is not None and size>free: raise Oversize(size,digest,time.time())
        f.seek(0); name=hashlib.file_digest(f,'sha256').hexdigest(); f.seek(0)
        suffix='' if free is None else f' {size}'
        p=file_command(f"file '{place(store)}' {name}{suffix}",file=f)
        if free is not None and p.returncode==3 and p.stdout==b'file too large\n' and not p.stderr: raise Oversize(size,digest,time.time())
        if p.returncode: raise Bad('store file upload failed: '+p.stderr.decode(errors='replace').strip()[:300])
def send(store,refs,more):
    tops={r.split('/')[1] for _,r in refs if r.count('/')>1}|{'heads','tags','remotes'}
    git(store,'push','--quiet','--no-verify','--force','--prune',TO+place(store),*(f'+refs/{t}/*:refs/{"own-"*(t in OURS)+t}/*' for t in sorted(tops)))
    if more: git(store,'push','--quiet','--no-verify','--force',TO+place(store),*(f'+{s}:{n}' for n,s in more.items()))
def load(path):
    try:
        state=json.loads(text(path) or '{}')
        if not isinstance(state,dict): return {}
        seen,lost,sizes=(state.get(k,v) for k,v in [('seen',{}),('lost',[]),('sizes',{})])
        if not isinstance(seen,dict) or not all(isinstance(v,str) for v in seen.values()): return {}
        if not isinstance(lost,list) or not all(isinstance(v,str) for v in lost): return {}
        if not isinstance(sizes,dict) or not all(isinstance(v,list) and len(v)==5 and all(type(n) is int and n>=0 for n in (v[0],v[1],v[3])) and isinstance(v[2],str) and type(v[4]) in (int,float) for v in sizes.values()): return {}
        return state
    except (OSError,ValueError): return {}

def main():
    f=os.environ['STATE_DIRECTORY']+'/seen.json'; S=load(f); t=time.time(); all_=stores(os.environ['ROOTS'].split()); known=set(all_); bad=[]; moved=sent=0; gone=False   # gone: it waited for the store once and in vain, so not again for each repository
    # What was sent counts only for the store it went to: another one, or an empty one, has another id and gets everything.
    at=answers() or sys.exit('NOTHING WAS COPIED: the store does not answer'); seen=S.get('seen',{}) if S.get('id')==at else {}; lost=set(S.get('lost',[])) if S.get('id')==at else set()
    room_timeouts=0
    sizes=S.get('sizes',{}) if S.get('id')==at else {}
    def keep():
        with open(f+'.new','w') as o: json.dump({'id':at,'seen':{s:v for s,v in seen.items() if s in known},'lost':sorted(lost&known),'sizes':{s:v for s,v in sizes.items() if s in known}},o)
        os.replace(f+'.new',f)
    # Once a week each is sent again, not all on one day: the store could have lost one of them and still be the same store. Then a push finds nothing to do.
    week=lambda s: str(int((t+int(hashlib.sha256(s.encode(errors='surrogateescape')).hexdigest()[:8],16)%604800)//604800))
    news=[(s,n) for s in all_ for n in[look(s)+' '+week(s)] if seen.get(s)!=n]
    for s,now in sorted(news,key=lambda x:x[0] not in seen):   # those that were sent before go first: a big new one holds up none of them
        moved+=1
        try:
            saved=sizes.pop(s,None)
            st=os.stat(s); identity=[st.st_dev,st.st_ino]
            previous=saved[2:] if saved and saved[:2]==identity and 0<=t-saved[4]<SIZE_TTL else None
            refs=[l.split(' ',1) for l in git(s,'for-each-ref','--format=%(objectname) %(refname)').splitlines()]; more=heads(s)|{'refs/top/'+r[5:]:c for c,r in refs if r.count('/')==1}   # refs/keepme: git takes no such name in a push
            refs=held(s,refs); want=alone(s,refs,more)
            if want:
                if re.search(r"[\x00-\x1f\x7f]",s): raise Bad('repository path contains a control character; the store cannot accept it')
                if "'" in s: raise Bad('repository path contains a single quote; the store cannot accept it')
                part=os.path.exists(s+'/shallow') or git(s,'config','--get-regexp',r'^(remote\..*\.promisor|extensions\.partialclone)$',ok=(0,1))
                asked=False
                def file_copy(missing='allow-promisor'):
                    nonlocal asked,free,room_timeouts
                    if not asked:
                        if room_timeouts>=2: raise RoomTimeout('store room check skipped after two timeouts in this run')
                        asked=True
                        try: free=room(s)
                        except subprocess.TimeoutExpired:
                            room_timeouts+=1
                            raise RoomTimeout('store room check timed out after 15 seconds') from None
                    return send_file(s,refs,more,want,free,previous,missing)
                free=None
                go=file_copy if part else lambda: send(s,refs,more)
                try:
                    try: go()
                    except SkipFile: raise
                    except Bad:   # the store, or this repository?
                        if gone: raise
                        if not answers(): gone=True; raise
                        go()
                    lost.discard(s)   # whole again: the next time is told again
                except SkipFile: raise
                except Bad as e:   # an old object is lost here, or the push is refused: all that is there goes as a file
                    file_copy('allow-any')
                    if s not in lost:   # told once
                        print(f'COULD NOT BE PUSHED, sent as a file with what is there: {s}: {e}')
                        if there('lost',s.replace('\n','?')+'\n') is not None: lost.add(s)
                sent+=1
            seen[s]=now; keep()   # a run that is cut keeps what it had
        except (Bad,OSError) as e:
            if not os.path.exists(s+'/HEAD'): print('gone meanwhile:',s); continue
            if isinstance(e,Oversize): sizes[s]=[*identity,e.args[1],e.args[0],e.args[2]]
            elif isinstance(e,Full) and previous is not None: sizes[s]=[*identity,*previous]
            if isinstance(e,Oversize): e=f'last pack needs {e.args[0]} bytes; store reports {free} free'
            bad.append(s); seen.pop(s,None); keep(); print(f'ITS COMMITS ARE NOT COPIED: {s.replace(chr(10), chr(92)+'n')}: {e}',file=sys.stderr)
    keep(); print(f'{len(all_)} repositories, {moved} had news, {sent} sent, {len(bad)} bad, {time.time()-t:.0f} s')
    if bad: there('bad',''.join(s.replace('\n','?')+'\n' for s in bad)); return 1
    return not answers() or there('good') is None
sys.exit(main())
