#!/usr/bin/env python3
"""A finished worker's folder goes whole to another machine, and comes back by one command.

  forgerie-away list                 which folders fall under the rule now; changes nothing. The rows: ~/.local/state/forgerie-away/list.tsv
  forgerie-away send CHAT/FOLDER...  copies to two machines, compares by sha256, and only then takes it away here. Needs AWAY_YES="automation ID":
                                     one that Simon turned on, that follows room-on-fuji, and that started this chat. Nothing else counts as his yes
  forgerie-away back CHAT/FOLDER     fetches it to the same path, compared; the copy there stays

In the folder's place stays an AGENTS.md with that command: a worker that somebody writes to reads it first. git's entries of its worktrees are
locked, so that no `git worktree prune` throws them away, and a commit that only the worktree had gets a ref in its project.
A folder goes when its worker is done and nobody used it for 3 days, or when it failed or was stopped and nobody used it for 7. Use is a
file that changed, a fetch with `back`, and each run of the worker: also a message to it, an answer and a resume. When several workers had
the folder, the strictest counts. It stays while something waits to land, while the chat is busy or was used in the last 3 days, and while
the work is only paused: Simon stopped the worker, its thread or its chat until his Resume, or a wait of its chat is open. A state that
this program does not know stays, and so does a worker of whom nobody can say when it last ran. Failed and stopped ones go only while the
Forgerie that runs here stops a worker whose folder is away (its runner/src/folder-away.ts), and nothing goes while the clock is not set.
Two at once never work on the same folder.

WHAT A COPY DOES NOT KEEP. These are gone for good once the folder is away:
  ownership                what comes back belongs to the account that fetches it
  extended attributes      also ACLs and file capabilities
  hard links               each name comes back as a file of its own
Everything else goes along, with its contents, names, links, modes and times. Nothing is left out because it could be made again: that
hung on what git said it tracks, and a broken index says nothing and calls it an answer (2027-01-01).
"""
import contextlib,csv,ctypes,fcntl,hashlib,io,json,os,re,shlex,shutil,signal,sqlite3,stat,subprocess,sys,tarfile,time
from collections import Counter

DATA=os.environ.get('AWAY_DATA','/var/lib/forgerie'); W=DATA+'/workspaces'; HOST=os.environ.get('AWAY_HOST','root@unzen'); THERE=os.environ.get('AWAY_THERE','/srv/lakes/towada/forgerie-away')
SECOND=os.environ.get('AWAY_SECOND','')   # HOST:FOLDER of a second copy, on another machine: written and compared too, before anything is taken away here
SSH='ssh -F /dev/null -o BatchMode=yes -o ConnectTimeout=10 -o ServerAliveInterval=15 -o ControlPath=none'.split(); DAYS=3; ME='/run/current-system/sw/bin/forgerie-away'; PLAYBOOK='room-on-fuji'
RESTS={'done':3,'failed':7,'stopped':7}   # the states of a worker that has ended, and the days that nobody used it (Simon, 2026-12-28 and 2027-01-01)
LANDS=('','landed','discarded')   # the only states of landing that may go: one that nobody knows here yet stays
ROOT=os.environ.get('AWAY_ROOT','root@'+os.uname().nodename)   # who sees the processes of all users here
AT=HOST.split('@')[-1]
if SECOND and (not re.fullmatch(r'[\w@.-]+:/[\w./-]+',SECOND) or SECOND.split(':')[0].split('@')[-1]==AT): sys.exit('STOP AWAY_SECOND is HOST:FOLDER on another machine')
if (HOST,THERE)!=('root@unzen','/srv/lakes/towada/forgerie-away'): ME=f'env AWAY_HOST={HOST} AWAY_THERE={THERE} '+ME   # the note says where the folder went, so `back` asks there
BOOK=re.compile(r'(/\.git|\.git|/worktrees/[^/]+)/((.*/)?index(\.lock)?|objects/.*|gc\.log|packed-refs|gitdir|commondir|config)$')
def die(m): sys.exit('STOP '+m)
def git(r,*a,check=False):
    p=subprocess.run(['git','-c','core.fsmonitor=false','-c','core.hooksPath=/dev/null','-c','safe.directory=*','-C',r,*a],capture_output=True,text=True,errors='surrogateescape',env={**{k:v for k,v in os.environ.items() if not re.match('GIT_(DIR|WORK_TREE|COMMON_DIR|INDEX_FILE|OBJECT_DIRECTORY|ALTERNATE|NAMESPACE|SHALLOW_FILE)',k)},'GIT_OPTIONAL_LOCKS':'0'})
    if check and p.returncode: die(f'git {a[:2]} in {r}: {p.stderr.strip()[-200:]}')
    return p
def head(d):
    """The commit of a worktree; '' only for a branch without one."""
    p=git(d,'rev-parse','-q','--verify','HEAD')
    if not p.returncode: return p.stdout.strip()
    b=git(d,'symbolic-ref','-q','HEAD').stdout.strip()
    if not b or git(d,'show-ref','--verify','--quiet',b).returncode!=1: die(f'git cannot say which commit {d} is at: {p.stderr.strip()[-160:]}')
    return ''
def far(g,top):
    """A worktree elsewhere that hangs on the repository g here. Read from its files: git's list leaves out an entry that it cannot read."""
    for x in os.listdir(g+'/worktrees'):
        try: t=open(f'{g}/worktrees/{x}/gitdir',errors='surrogateescape').read().strip()
        except OSError: t=''
        if not t: die(f'nobody can say where the worktree {x} of {g} is')
        t=os.path.dirname(os.path.join(f'{g}/worktrees/{x}',t))
        if os.path.isdir(t) and not (os.path.realpath(t)+'/').startswith(os.path.realpath(top)+'/'): return t
def places(): return [(HOST,THERE)]+([tuple(SECOND.split(':',1))] if SECOND else [])
def machine(host):
    """Which machine answers there: its name can be one of several."""
    p=subprocess.run([*SSH,host,'cat /etc/machine-id'],stdin=subprocess.DEVNULL,capture_output=True,text=True); m=p.stdout.strip()
    if p.returncode or not re.fullmatch('[0-9a-f]{32}',m): die(f'{host} does not say which machine it is: {p.stderr.strip()[-160:]}')
    return m
def two_machines():
    if not SECOND: die('a second place is missing: AWAY_SECOND')
    here=open('/etc/machine-id').read().strip(); ids=[machine(h) for h,_ in places()]
    if here in ids: die(f'{places()[ids.index(here)][0]} is this machine')
    if len(set(ids))<2: die(f'{" and ".join(h for h,_ in places())} are one machine')
def yes():
    """His yes is an automation that he turned on. AWAY_YES names it; the chat is the one that the server gave this command."""
    m=re.fullmatch('automation ([A-Za-z0-9_-]+)',os.environ.get('AWAY_YES','')); chat=os.environ.get('FORGERIE_CHAT','')
    if not m: die('without his yes nothing goes: AWAY_YES="automation ID"')
    c=sqlite3.connect(f'file:{DATA}/server.sqlite?mode=ro',uri=True); row=c.execute('select spec from automations where id=?',(m[1],)).fetchone()
    spec=json.loads(row[0]) if row else die(f'there is no automation {m[1]}')
    if spec.get('enabled') is not True: die(f'automation {m[1]} is not turned on')
    if (spec.get('run') or {}).get('playbook')!=PLAYBOOK: die(f'automation {m[1]} does not follow {PLAYBOOK}')
    if not chat or not c.execute('select 1 from automation_runs where automation=? and session_id=?',(m[1],chat)).fetchone(): die(f'automation {m[1]} did not start this chat')
PY='$(for p in /run/current-system/sw/bin/python3 /nix/store/*-python3-3.1[34]*/bin/python3; do "$p" -c 1 2>/dev/null && echo "$p" && break; done)'
def walk(top):
    """Every file, link and folder in it: all of it goes."""
    out=[]; q=[top]
    while q:
        d=q.pop(); out.append((d,os.lstat(d)))
        for x in sorted(os.scandir(d),key=lambda x:x.name):
            s=x.stat(follow_symlinks=False)
            if stat.S_ISDIR(s.st_mode): q.append(x.path)
            elif stat.S_ISREG(s.st_mode) or stat.S_ISLNK(s.st_mode): out.append((x.path,s))
            else: die(f'neither file nor link: {x.path}')
    return out
def mark(entries): return sorted((p,s.st_mode,s.st_size if not stat.S_ISDIR(s.st_mode) else 0,s.st_mtime_ns if not stat.S_ISDIR(s.st_mode) else 0,s.st_ctime_ns if not stat.S_ISDIR(s.st_mode) else 0,s.st_ino) for p,s in entries)
def repos(entries): return [os.path.dirname(p) for p,s in entries if os.path.basename(p)=='.git']
def homeless(entries):
    """A worktree whose repository is not here: git can say nothing about it, and its history may be nowhere else. Such a folder stays."""
    for p,s in entries:
        if os.path.basename(p)!='.git' or stat.S_ISDIR(s.st_mode): continue
        d=os.path.dirname(p); g=os.path.realpath(p)
        if os.path.isfile(p):
            t=open(p,errors='surrogateescape').read().strip(); g=os.path.join(d,t[8:]) if t.startswith('gitdir: ') else ''
        try: c=os.path.join(g,open(g+'/commondir').read().strip())
        except OSError: c=g
        if not (g and os.path.isfile(g+'/HEAD') and os.path.isdir(c+'/objects')): return d
def used(top,entries,now): return max([0]+[min(s.st_mtime,now) for p,s in entries if not stat.S_ISDIR(s.st_mode) and not BOOK.search(p)])
def fetched(name): return f"{DATA}/.away-locks/{name.replace('/','-')}.back"
def last_fetch(name):
    """When `back` brought this folder here. It gives the files their old times, so nothing in the folder says it."""
    try: return os.stat(fetched(name)).st_mtime
    except FileNotFoundError: return 0
def rule(only=None):
    now=time.time(); sec=lambda v:(v or 0)/(1000 if (v or 0)>1e11 else 1); D=DAYS*86400
    c=sqlite3.connect(f'file:{DATA}/server.sqlite?mode=ro',uri=True); act={i:sec(a) for i,a in c.execute('select id,last_activity from sessions')}; rows=[]
    busy={s for s,in c.execute("select session_id from subagents where state in('working','waiting')")}; held,waits=paused(c); guard=None
    had={}   # folder: all the workers that had it
    for chat,i,st,land,ws,since,closed in c.execute("select session_id,id,state,land,workspace,since,closed_at from subagents where workspace!=''"):
        m=re.search(r'/workspaces/([^/]+)/([^/]+)/?$',ws); m and had.setdefault(f'{m[1]}/{m[2]}',[]).append((chat,st or '',land or '',max(sec(since),sec(closed)),i))
    for name,who in had.items():
        top=f'{W}/{name}'; own=name.split('/')[0]; chats={own,*(w[0] for w in who)}; st=' '.join(sorted({w[1] for w in who}))
        if only and name!=only: continue
        if os.path.islink(top) or not os.path.isdir(top): continue
        if os.path.exists(top+'/AGENTS.md') and 'forgerie-away back' in open(top+'/AGENTS.md',errors='replace').read(4000): v='away already'; n=0; b=0; idle=0
        else:
            try: e=walk(top)
            except (SystemExit,OSError) as x: rows.append([name,st,'cannot go: '+str(x).removeprefix('STOP ').replace(top+'/',''),0,0,0,0]); continue
            n=sum(not stat.S_ISDIR(s.st_mode) for _,s in e); b=sum(s.st_size for _,s in e if stat.S_ISREG(s.st_mode)); last=max(used(top,e,now),min(last_fetch(name),now),*(w[3] for w in who)); idle=(now-last)/86400
            t=lent(top); h=homeless(e); states={w[1] for w in who}; lands={w[2] for w in who}-set(LANDS)
            need=max([RESTS.get(x,0) for x in states]); mine={(w[0],w[4]) for w in who}; slow=' and '.join(sorted(x for x in states if RESTS.get(x)==need))
            v=('not finished' if states-set(RESTS) else 'waits to land' if lands=={'ready'} else 'not landed: '+' '.join(sorted(lands)) if lands else 'waits for his Resume' if mine&held else 'a wait of its chat is open' if chats&waits
               else 'a worker of the chat works' if chats&busy else 'the chat worked lately' if now-max(act.get(x,0) for x in chats)<D else f'the folder was used lately ({slow}: {need} days)' if idle<need
               else 'its repository is not here: '+os.path.relpath(h,top) if h else 'shares git objects with another folder' if t else 'goes')
            if v=='goes':   # last, since it reads the journals
                ran=last_run(name,own,Counter(w[0] for w in who)); v='nobody can say when its worker last ran' if ran is None else f'its worker ran lately ({slow}: {need} days)' if now-ran<need*86400 else v; idle=min(idle,(now-(ran or 0))/86400)
            if v=='goes' and states!={'done'}:
                if guard is None: guard=guarded()
                if not guard: v='the Forgerie that runs has no stop for moved folders'
        rows.append([name,st,v,round(b/1e6,2),n,round(idle,1),round((now-act.get(own,0))/86400,1)])
    return sorted(rows,key=lambda r:(r[2]!='goes',-r[3]))
def paused(c):
    """What looks ended and is not: (folders' workers that wait for Simon's Resume, chats with an open wait). A wait names no worker."""
    if not {'held','thread'}<={x[1] for x in c.execute('pragma table_info(subagents)')}: die('the store does not say which workers are paused')
    off={s for s,in c.execute('select session_id from session_flows where stopped_at>0')}; runs=[]
    for s,d in c.execute('select session_id,data from threads'):
        try: d=json.loads(d); d.get('held') and runs.append((s,str(d.get('id','')),set(d.get('workers') or [])))
        except (ValueError,TypeError,AttributeError): off.add(s)   # nobody can say: then the chat counts as stopped, and the others go on
    held={(s,i) for s,i,h,t in c.execute('select session_id,id,held,thread from subagents') if h or s in off or any(s==x and (i in w or t and t==n) for x,n,w in runs)}
    return held,{s for s,in c.execute("select session_id from waits where state='waiting'")}
def last_run(name,own,workers):
    """When a worker of this folder last ran, from the journals of its chats: a message, an answer or a resume begins a run. The server keeps
    no such time: `since` is 0 as soon as a run ends. None: nobody can say. So it is when a journal is missing or odd, when a run has not
    ended or has no proper times, and when the journals know fewer workers of the folder than had it."""
    last=0; now=time.time()*1000
    ok=lambda v: type(v) is int and 1.7e12<v<=now
    for chat in {own,*workers}:
        f=f'{DATA}/sessions/{chat}/state.sqlite'; j=None
        try:
            with open(f,'rb') as h: head=h.read(20)
            if head[18]==2 and not os.path.exists(f+'-wal'): return None   # its newest part lies in that file, which the runner keeps
            j=sqlite3.connect(f'file:{f}?mode=ro',uri=True,timeout=10)
            seen=0
            for w,in j.execute("""select distinct d.owner_id from documents d join document_revisions r on r.document_id=d.id where d.kind='"pi.agent"' and instr(r.content,?)""",(f'/workspaces/{name}"',)).fetchall():
                ran=False
                for st,x in j.execute('select status,record from tasks where conversation_id=?',(w,)):
                    x=json.loads(x)
                    if st!='terminal' or not ok(x.get('startedAt')) or not ok(x.get('endedAt')) or x['endedAt']<x['startedAt']: return None
                    ran=True; last=max(last,x['endedAt']/1000)
                if not ran: return None
                seen+=1
            if seen<workers[chat]: return None
        except Exception: return None   # whatever is odd in one journal keeps its own folders, and no others
        finally: j and j.close()
    return last or None
def guarded():
    """Whether the Forgerie that runs on this store stops a worker whose folder is away. Seen on its runner's process: the command names the
    package it came from, which nobody changes. One without it is enough for a no, and so is none at all."""
    found=[]
    for p in os.listdir('/proc'):
        if not p.isdigit(): continue
        try: a=open(f'/proc/{p}/cmdline','rb').read().split(b'\0'); e=open(f'/proc/{p}/environ','rb').read().split(b'\0')
        except OSError: continue
        for x in a[:6]:
            if x.endswith(b'/forgerie-runner/dist/main.js') and b'FORGERIE_DATA_DIR='+os.fsencode(DATA) in e:
                d=os.path.dirname(os.fsdecode(x))
                try: found.append(os.path.isfile(d+'/folder-away.js') and 'registry.install(folderAway)' in open(d+'/session.js').read())
                except OSError: found.append(False)
    return bool(found) and all(found)
def synchronised():
    """Whether the kernel's clock is set by a time server: all the days of the rule hang on it."""
    b=ctypes.create_string_buffer(512); return ctypes.CDLL(None,use_errno=True).adjtimex(b) not in(-1,5)
def awake(name):
    """After rename, check for a resume, including one that already ended."""
    own=name.split('/')[0]
    with contextlib.closing(sqlite3.connect(f'file:{DATA}/server.sqlite?mode=ro',uri=True)) as c:
        held,waits=paused(c)
        all_workers=c.execute('select session_id,id,state,land,workspace from subagents').fetchall()
    who=[(k,i,st,land) for k,i,st,land,w in all_workers if w.rstrip('/').endswith('/workspaces/'+name)]
    counts=Counter(k for k,_,_,_ in who); chats={own,*counts}
    if not who or chats&waits: return True
    if any(st not in RESTS or (land or '') not in LANDS or (k,i) in held for k,i,st,land in who): return True
    if any(k in chats and st in ('working','waiting') for k,_,st,_,_ in all_workers): return True
    ran=last_run(name,own,counts)
    return ran is None or time.time()-ran<max(RESTS[st] for _,_,st,_ in who)*86400

@contextlib.contextmanager
def alone(name):
    d=DATA+'/.away-locks'; os.makedirs(d,exist_ok=True)
    with open(f"{d}/{name.replace('/','-')}",'w') as f:
        try: fcntl.flock(f,fcntl.LOCK_EX|fcntl.LOCK_NB)
        except OSError: die(f'{name}: another one works on it')
        yield
LENT=None
def lent(top):
    """A repository elsewhere borrows objects of one in here (git clone --shared) or is a worktree of it, or one in here hangs so on another
    worker's folder: then neither is whole without the other, and both stay. Hanging on a project is fine: that one stays here and has copies
    of its own. Read from the files, not asked of git; a search that could not look everywhere is no answer."""
    global LENT
    if LENT is None:
        LENT=[]
        for c in [DATA,*os.environ.get('AWAY_CODE','/var/lib/agents:/tmp').split(':')]:
            if not os.path.isdir(c): continue
            p=subprocess.run(['find',c,*(['!','-readable','-prune','-o'] if c=='/tmp' else []),   # there lie closed folders of other accounts
                '(','-path','*/objects/info/alternates','-o','-type','f','-name','.git','-o','-type','l','(','-name','objects','-o','-name','.git',')',')','-print0'],capture_output=True,env={**os.environ,'LC_ALL':'C'})
            bad=[l for l in p.stderr.decode(errors='replace').splitlines() if not l.endswith('No such file or directory')]   # gone meanwhile
            if bad or p.returncode not in(0,1): die(f'the search for shared git objects could not look everywhere: {(bad or [p.returncode])[0]}')
            for f in map(os.fsdecode,filter(None,p.stdout.split(b'\0'))):
                here=os.path.realpath(os.path.dirname(f)); link=os.path.islink(f)
                if link: LENT.append((here,os.path.realpath(f))); continue
                try: lines=open(f,errors='surrogateescape').read().splitlines()
                except FileNotFoundError: continue
                if os.path.basename(f)=='.git':
                    LENT.extend((here,os.path.realpath(os.path.join(here,l[8:].strip()))) for l in lines if l.startswith('gitdir: ')); continue
                for l in lines:
                    if l[:1]=='"': l=os.fsdecode(l[1:-1].encode('utf-8','surrogateescape').decode('unicode_escape').encode('latin-1'))
                    if l.strip() and l[0]!='#': LENT.append((here,os.path.realpath(os.path.join(os.path.dirname(os.path.dirname(f)),l))))
    t=os.path.realpath(top)+'/'; w=os.path.realpath(W)+'/'
    for f,to in LENT:
        a=(f+'/').startswith(t); b=(to+'/').startswith(t)
        if b and not a: return f'a repository elsewhere hangs on one in here: {f}'
        if a and not b and to.startswith(w): return f'it hangs on a repository in another folder: {to}'
LOOK=r'''
import os,sys
top=sys.argv[1]
if os.geteuid(): sys.exit('this look does not run as root')
if not os.path.isdir(top): sys.exit('there is no such folder on this machine')
inside=lambda t: t==top or t.startswith(top+'/')
for p in os.listdir('/proc'):
    if not p.isdigit() or int(p)==os.getpid(): continue
    see=['cwd','root','exe']
    try: see+=['fd/'+x for x in os.listdir(f'/proc/{p}/fd')]
    except OSError: pass
    for l in see:
        try: t=os.readlink(f'/proc/{p}/{l}')
        except OSError: continue
        if inside(t): sys.exit(print(p,l))
    try: maps=open(f'/proc/{p}/maps',errors='surrogateescape').read().splitlines()
    except OSError: continue
    for l in maps:
        if inside((l.split(None,5)+['']*6)[5]): sys.exit(print(p,'maps'))
print('-')
'''
def open_in(top):
    """The process that works in this folder, runs a program from it or has a file of it mapped. An account sees only its own processes,
    so root here looks (ROOT, over ssh). When it does not answer, nobody knows, and nothing goes."""
    look=[sys.executable,'-c',LOOK,os.path.realpath(top)]
    p=subprocess.run(look if not os.getuid() else [*SSH,ROOT,shlex.join(look)],stdin=subprocess.DEVNULL,capture_output=True,text=True); said=p.stdout.split()
    if p.returncode or not said: die(f'{ROOT} cannot look which processes use {top}: {p.stderr.strip()[-160:]}')
    return None if said[0]=='-' else said[0]
def sha(f):
    with open(f,'rb') as h: return hashlib.file_digest(h,'sha256').hexdigest()
def manifest(top,e):
    m=[]
    for p,s in sorted(e,key=lambda x:x[0]):
        k='d' if stat.S_ISDIR(s.st_mode) else 'l' if stat.S_ISLNK(s.st_mode) else 'f'
        m.append([k,oct(stat.S_IMODE(s.st_mode)),s.st_mtime_ns,s.st_size if k=='f' else 0,sha(p) if k=='f' else hashlib.sha256(os.fsencode(os.readlink(p))).hexdigest() if k=='l' else '-',os.path.relpath(p,top)])
    return m
TAKE=r'''
import sys,os,tarfile,json,hashlib
d=sys.argv[1]; os.umask(0o077); n=d+'.new'
import shutil,time
if os.path.lexists(n): shutil.rmtree(n)
os.makedirs(n); t=tarfile.open(fileobj=sys.stdin.buffer,mode='r|',errors='surrogateescape'); t.extraction_filter=(lambda m,p:m); t.extractall(n)
def check(top,m):
    have=set(); [have.add(os.path.relpath(os.path.join(r,x),top)) for r,ds,fs in os.walk(top) for x in ds+fs]; have.add('.')
    want={x[5] for x in m}; bad=[x for x in want^have]
    for k,mode,mt,size,h,p in m:
        f=os.path.join(top,p)
        if k=='f' and (os.path.getsize(f)!=size or hashlib.file_digest(open(f,'rb'),'sha256').hexdigest()!=h): bad.append(p)
        if k=='l' and hashlib.sha256(os.fsencode(os.readlink(f))).hexdigest()!=h: bad.append(p)
    return bad
os.sync(); m=json.load(open(n+'/manifest.json',errors='surrogateescape')); bad=check(n+'/files',m)
if bad: sys.exit(f'DIFFERS: {len(bad)}, first {bad[0]!r}')
os.path.lexists(d) and os.rename(d,d+'.'+str(time.time_ns())); os.rename(n,d); os.sync(); print('SAME',sum(x[0]!='d' for x in m),'files,',sum(x[3] for x in m),'bytes, manifest',hashlib.sha256(open(d+'/manifest.json','rb').read()).hexdigest())
'''
def check(top,m):
    ns={}; src=TAKE[TAKE.index('def check'):TAKE.index('os.sync(); m=')]; exec('import os,hashlib\n'+src,ns); return ns['check'](top,m)
def note(name): return f'''# This folder is on {AT}, not here

The worker of this folder had ended, and nobody had used it for days ({', '.join(f'{k}: {v}' for k,v in RESTS.items())}), so all of it was copied to {AT}, compared, and taken away here ({time.strftime('%Y-%m-%d')}).{f' A second copy, compared too, lies on {SECOND}.' if SECOND else ''}
**Before you do anything in this folder, fetch it back** to this same path:

    {ME} back {name}
{chr(10)+'When '+AT+' does not answer, from the second copy:'+chr(10)+chr(10)+'    env AWAY_HOST='+SECOND.split(':')[0]+' AWAY_THERE='+SECOND.split(':',1)[1]+' '+ME.split()[-1]+' back '+name+chr(10) if SECOND else ''}
Do not make files here before that: then it is not fetched.
Not kept: ownership, extended attributes, and hard links (each name is a file of its own).
'''
def wipe(d):
    os.path.islink(d) and die(f'{d} is a link')
    for r,_,_ in os.walk(d): os.chmod(r,0o700)
    shutil.rmtree(d)
def deaf():
    for s in(signal.SIGINT,signal.SIGTERM,signal.SIGHUP): signal.signal(s,signal.SIG_IGN)
def unmake(top):
    """Takes away the empty folder or the note that a send made in its place. What somebody else put there makes rmdir fail, and stays."""
    if os.path.lexists(top):
        if os.path.lexists(top+'/AGENTS.md'): os.unlink(top+'/AGENTS.md')
        os.rmdir(top)
def unlock(ws):
    for f,a in ws:
        if os.path.exists(a+'/locked') and 'forgerie-away back' in open(a+'/locked').read(): git(os.path.normpath(f),'worktree','unlock',os.path.normpath(f))
def isnote(top): return os.listdir(top)==['AGENTS.md'] and 'forgerie-away back' in open(top+'/AGENTS.md',errors='replace').read()
def cut_off():
    """The folders that a send left half done, each with the command that puts it right."""
    out=[]
    for c in sorted(os.listdir(W)):
        for x in(os.listdir(f'{W}/{c}') if os.path.isdir(f'{W}/{c}') else []):
            if not x.startswith('.leaving-'): continue
            n=f'{c}/{x[9:]}'; cmd=f'{ME} back {n}'   # without a note nothing was deleted yet, and back asks nobody
            try: cmd=next((l.strip() for l in open(f'{W}/{n}/AGENTS.md',errors='replace') if l.startswith('    ') and 'forgerie-away back '+n in l),cmd)
            except OSError: pass
            out.append((n,cmd))
    return out
def settle(name):
    """What a run that was killed left half done. True: the folder is here, whole."""
    chat,x=name.split('/'); top=f'{W}/{name}'; gone=f'{W}/{chat}/.leaving-{x}'; new=f'{W}/{chat}/.coming-{x}'
    if os.path.isdir(gone):
        bare=not os.path.lexists(top) or os.path.isdir(top) and (os.listdir(top)==[] or os.listdir(top)==['AGENTS.md'] and os.path.getsize(top+'/AGENTS.md')==0)
        if bare:  # nothing was deleted yet: the note comes before that
            try: unmake(top)
            except OSError: die(f'{name}: somebody makes files in its place. The old folder is {gone}')
            os.rename(gone,top); unlock([(os.path.dirname(p),git(os.path.dirname(p),'rev-parse','--path-format=absolute','--git-dir').stdout.strip()) for p,_ in walk(top) if os.path.basename(p)=='.git' and os.path.isfile(p)]); print('PUT BACK',name,': a send was killed before it deleted anything'); return True
        if isnote(top): wipe(gone)
        else: die(f'{name}: a send was killed, and somebody made files in its place. The old folder is {gone}')
    if os.path.isdir(new) and not os.path.lexists(new+'/files') and os.path.exists(new+'/about.json') and os.path.isdir(top) and not isnote(top):
        unlock([(f'{top}/{d}',a) for d,a,h in json.load(open(new+'/about.json'))['worktrees']]); wipe(new); print('BACK',name,': the rest of a run that was killed'); return True
def check_egress():
    if check := os.environ.get('FORGERIE_AWAY_EGRESS_CHECK'):
        try: subprocess.run([check], check=True, timeout=5)
        except (OSError, subprocess.SubprocessError): die('monthly egress check did not allow sending')

def send(name):
    global LENT
    yes()
    check_egress()
    synchronised() or die('the clock of this machine is not synchronised: nobody can count days')
    if not re.fullmatch(r's\d+/[a-z0-9-]+',name): die('not CHAT/FOLDER: '+name)
    top=f'{W}/{name}'; r=rule(name)
    if not r or r[0][2]!='goes': die(f'{name} does not fall under the rule: {r[0][2] if r else "no worker has it"}')
    if homeless(walk(top)): die(f'{name}: its repository is not here')
    p=open_in(top); p and die(f'process {p} works in {name}')
    two_machines()
    LENT=None; f=lent(top); f and die(f'{name}: {f}')
    e=walk(top); before=mark(e); m=manifest(top,e); extra={}; locks=[]
    names={p for p,_ in e}
    for d,x in e:   # every repository in here: a clone, a bare one, one of a submodule
        if stat.S_ISDIR(x.st_mode) and {d+'/HEAD',d+'/objects',d+'/worktrees'}<=names: x=far(d,top); x and die(f'{name}: a worktree elsewhere hangs on its repository: {x}')
    for d in repos(e):
        if os.path.isdir(d+'/.git'): continue
        a=git(d,'rev-parse','--path-format=absolute','--git-dir',check=True).stdout.strip(); c=git(d,'rev-parse','--path-format=absolute','--git-common-dir',check=True).stdout.strip()
        if os.path.realpath(c).startswith(os.path.realpath(top)+'/') or a==c: continue  # its repository goes along whole, or stays here whole
        if not os.path.isfile(a+'/gitdir'): die(f'{name}: git has no whole entry for the worktree {d}')
        locks.append((a,c,d,head(d)))
    tmp=f'{DATA}/.away-{os.getpid()}'; os.makedirs(tmp,0o700)
    try:
        for i,(a,c,d,h) in enumerate(locks):
            if h: git(c,'update-ref',f'refs/kept-worktrees/{name}/{i}',h,check=True)   # always: whether another ref has it is no question to hang a commit on
            if h and git(c,'rev-list','--count',h,'--not','--remotes',check=True).stdout.strip()!='0':
                b=f'{tmp}/{i}.bundle'; git(c,'update-ref','refs/away/now',h,check=True)
                try: git(c,'bundle','create',b,'refs/away/now','--not','--remotes',check=True); git(c,'bundle','verify',b,check=True)
                finally: git(c,'update-ref','-d','refs/away/now')
                extra[f'bundles/{i}.bundle']=b
        text=note(name); info={'name':name,'note':text,'sent':time.time(),'worktrees':[[os.path.relpath(d,top),a,h] for a,c,d,h in locks]}
        for host,place in places():   # each copy is read from the disk here and compared there by itself
            check_egress()
            t=subprocess.Popen([*SSH,host,f"umask 077; cd {place} && mkdir -p {name.split('/')[0]} && exec {PY} -c '{TAKE.replace(chr(39),chr(39)+chr(92)+chr(39)+chr(39))}' {place}/{name}"],stdin=subprocess.PIPE,stdout=subprocess.PIPE,text=False)
            with tarfile.open(fileobj=t.stdin,mode='w|',format=tarfile.PAX_FORMAT,errors='surrogateescape',bufsize=1<<20) as o:
                def add(n,b): i=tarfile.TarInfo(n); i.size=len(b); i.mode=0o600; o.addfile(i,io.BytesIO(b))
                add('manifest.json',json.dumps(m).encode()); add('about.json',json.dumps(info,indent=1).encode())
                for n,f in extra.items(): o.add(f,n)
                for p,s in sorted(e,key=lambda x:x[0]):
                    i=o.gettarinfo(p,'files/'+os.path.relpath(p,top)); 
                    if i.islnk(): i.type=tarfile.REGTYPE; i.size=s.st_size
                    if i.isdir(): i.mode|=0o700
                    o.addfile(i,open(p,'rb') if i.isreg() else None)
            t.stdin.close(); said=t.stdout.read().decode().strip(); 
            if t.wait() or not said.startswith('SAME') or said.split()[-1]!=hashlib.sha256(json.dumps(m).encode()).hexdigest(): die(f'{name}: the copy on {host} is not good: {said}')
        # Compared there. Here nothing may have changed meanwhile, and nobody may be in it.
        LENT=None
        if mark(walk(top))!=before or open_in(top) or [x[2] for x in rule(name)]!=['goes']: die(f'{name}: somebody used it meanwhile; it stays here, and the copy there is of before')
        gone=f"{W}/{name.split('/')[0]}/.leaving-{name.split('/')[1]}"; noted=False
        try:
            for a,c,d,h in locks:
                if not os.path.exists(a+'/locked'): git(c,'worktree','lock','--reason',f'away on {HOST}: {ME} back {name}',d,check=True)
            os.rename(top,gone)
            rel=lambda M,t:[(os.path.relpath(x[0],t),*x[1:]) for x in M]
            if sorted(rel(mark(walk(gone)),gone))!=sorted(rel(before,top)) or open_in(gone): die(f'{name}: somebody used it at the last moment; it stays here')
            try: os.mkdir(top,0o755)
            except FileExistsError: die(f'{name}: somebody made it anew at the last moment. All of the old one is in {gone}, and there')
            with open(top+'/AGENTS.md','x') as f: f.write(text)
            if awake(name): die(f'{name}: somebody used it at the last moment; it stays here')
            os.sync(); deaf(); noted=True
        except BaseException:   # also an interrupt: the folder goes back to its place, whole, before anything else
            deaf()
            if not noted:
                if os.path.isdir(gone):
                    try: mine=not os.path.lexists(top) or os.listdir(top)==[] or os.listdir(top)==['AGENTS.md'] and text.startswith(open(top+'/AGENTS.md').read())
                    except OSError: mine=False
                    try:
                        if mine: unmake(top); os.rename(gone,top)
                    except OSError: pass   # somebody was faster: both stay, and `list` says CUT OFF
                if not os.path.lexists(gone): unlock([(d,a) for a,c,d,h in locks])
            raise
        # The note is there and both copies are good: from here it goes to its end, also when somebody interrupts.
        wipe(gone); print('AWAY',name,said,f'{len(extra)} bundles, {len(locks)} worktrees locked, on','and'.join(' '+h+' ' for h,_ in places()).strip(),flush=True)
    finally: shutil.rmtree(tmp,ignore_errors=True)
def missing(f,a,h,now,name,i):
    """What git lacks for a worktree that came back, and how to get it."""
    P=a.split('/worktrees/')[0]; there=not git(P,'cat-file','-e',h+'^{commit}').returncode; B=f'{THERE}/{name}/bundles/{i}.bundle'; t=f'- {f} was at commit {h}.'
    if not there: t+=f"\n  The project {P} no longer has that commit. If it was on no remote, it lies beside the copy. Fetch it first:\n    ssh {HOST} 'cat {B}' > /tmp/{h[:12]}.bundle && git -C {P} fetch /tmp/{h[:12]}.bundle refs/away/now:refs/heads/back-{h[:12]}\n  If that file is not there, a remote had the commit: git -C {P} fetch --all"
    if now: return t+f'\n  Now it is at {now}: somebody moved its branch. Its files are those of the old commit. Look with: git -C {f} diff {h}'
    if not os.path.isdir(a): t+=f'\n  Its entry in the project is gone, and with it what was staged. Make a new one:\n    git -C {P} worktree add --detach --no-checkout {f}.entry {h} && mv {f}.entry/.git {f}/.git && rmdir {f}.entry && git -C {f} worktree repair && git -C {f} reset -q'
    else: t+=f'\n  Then: git -C {f} update-ref HEAD {h}'
    return t
def back(name):
    if not re.fullmatch(r's\d+/[a-z0-9-]+',name): die('not CHAT/FOLDER: '+name)
    top=f'{W}/{name}'; new=f"{W}/{name.split('/')[0]}/.coming-{name.split('/')[1]}"
    if os.path.isdir(top) and (os.listdir(top)!=['AGENTS.md'] or 'forgerie-away back' not in open(top+'/AGENTS.md').read()): die(f'{top} has files of its own; nothing is fetched over them')
    if os.path.lexists(new): wipe(new)
    os.mkdir(new,0o700)
    p=subprocess.Popen([*SSH,HOST,f'cd {THERE}/{name} && exec tar -cf - manifest.json about.json files'],stdout=subprocess.PIPE,stdin=subprocess.DEVNULL)
    with tarfile.open(fileobj=p.stdout,mode='r|',errors='surrogateescape') as t: t.extraction_filter=lambda m,q:m.replace(uid=os.getuid(),gid=os.getgid(),uname='',gname='',deep=False); t.extractall(new)
    if p.wait(): die('it is not there, or the way broke off')
    m=json.load(open(new+'/manifest.json')); about=json.load(open(new+'/about.json')); bad=check(new+'/files',m)
    if bad: die(f'what came differs: {bad[0]!r}')
    for k,mode,mt,size,h,q in sorted(m,key=lambda x:-len(x[5])):
        f=os.path.normpath(f'{new}/files/{q}')
        if k!='l': os.chmod(f,int(mode,8))
        os.utime(f,ns=(mt,mt),follow_symlinks=False)
    was=f"{W}/{name.split('/')[0]}/.was-{name.split('/')[1]}"; mine=lambda d: os.listdir(d)==['AGENTS.md'] and open(d+'/AGENTS.md').read()==about['note']
    if os.path.isdir(was) and mine(was): shutil.rmtree(was)  # of a run that was killed right here
    if os.path.isdir(top):
        os.rename(top,was)
        if not mine(was): os.rename(was,top); die(f'{top} has files of its own by now; nothing is fetched over them')
        os.unlink(was+'/AGENTS.md'); os.rmdir(was)
    with open(fetched(name),'w') as f: f.write(time.strftime('%Y-%m-%d %H:%M:%S\n'))   # before it is in its place: then no run takes it at once
    try: os.rename(new+'/files',top)
    except OSError: die(f'{top}: somebody made files there at the last moment; what was fetched is in {new}/files')
    wrong=[]
    for d,a,h in about['worktrees']:
        f=os.path.normpath(f'{top}/{d}'); c=git(f,'rev-parse','--path-format=absolute','--git-common-dir').stdout.strip()
        lock=a+'/locked'
        if os.path.exists(lock) and 'forgerie-away back' in open(lock).read(): git(c,'worktree','unlock',f)
        if not h: continue   # its branch had no commit
        now=git(f,'rev-parse','-q','--verify','HEAD').stdout.strip()
        if not now and not git(f,'cat-file','-e',h+'^{commit}').returncode: git(f,'update-ref','HEAD',h); now=git(f,'rev-parse','-q','--verify','HEAD').stdout.strip()   # its branch was deleted meanwhile
        if now!=h: wrong.append(missing(f,a,h,now,name,about['worktrees'].index([d,a,h])))
    wipe(new)
    print('BACK',name,sum(x[0]!='d' for x in m),'files: contents, modes and times as they were. The copy there stays.'+(' An older version left out, to be made again: '+', '.join(about['left_out']) if about.get('left_out') else ''))
    wrong and die('ALL FILES ARE BACK, BUT NOT ALL OF GIT:\n'+'\n'.join(wrong))
def go(what,name):
    if not re.fullmatch(r's\d+/[a-z0-9-]+',name): die('not CHAT/FOLDER: '+name)
    def stop(*_): raise KeyboardInterrupt
    was={s:signal.signal(s,stop) for s in(signal.SIGINT,signal.SIGTERM,signal.SIGHUP)}
    try:
        with alone(name):
            if settle(name) and what is back: return
            what(name)
    except KeyboardInterrupt: die(f'{name}: interrupted')
    finally:
        for s,f in was.items(): signal.signal(s,f)
if __name__=='__main__':
    os.umask(0o022); a=sys.argv[1:]
    if a==['list']:
        for n,cmd in cut_off(): print(f'CUT OFF: {n}. `{cmd}` puts it right')   # its folder is not in its place, and nothing else says so
        R=rule(); d=os.environ.get('XDG_STATE_HOME') or os.path.expanduser('~/.local/state'); os.makedirs(d+'/forgerie-away',exist_ok=True)
        w=csv.writer(open(d+'/forgerie-away/list.tsv','w'),delimiter='\t'); w.writerow('folder state verdict mb files idle_days chat_idle_days'.split()); w.writerows(R)
        for v in dict.fromkeys(r[2] for r in R): print(f'{v:30}{sum(r[2]==v for r in R):5}{sum(r[3] for r in R if r[2]==v)/1e3:8.1f} GB')
    elif len(a)>1 and a[0]=='send': [go(send,n) for n in a[1:]]
    elif len(a)==2 and a[0]=='back': go(back,a[1])
    else: sys.exit(__doc__)
