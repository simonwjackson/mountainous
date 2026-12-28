# The cases in which work could get lost, found by 8d35 on 2026-12-28, each as a check: away_cases.py AWAY.PY. No network: ssh is a stand-in.
import os,sys,sqlite3,subprocess,shutil,time,importlib.util,io,contextlib,socket
import tempfile,atexit
B=os.path.realpath(tempfile.mkdtemp()); atexit.register(lambda: subprocess.run(['rm','-rf',B])); SRC=os.path.abspath(sys.argv[1]); os.makedirs(B+'/bin')
open(B+'/bin/ssh','w').write('#!/usr/bin/env bash\n[ -z "${SSH_BEFORE:-}" ] || eval "$SSH_BEFORE"\nfor last; do :; done\nexec bash -c "$last"\n'); os.chmod(B+'/bin/ssh',0o755)
os.environ.update(PATH=B+'/bin:'+os.environ['PATH'],AWAY_YES='Simon said yes',GIT_CONFIG_GLOBAL='/dev/null',GIT_AUTHOR_NAME='t',GIT_AUTHOR_EMAIL='t@t',GIT_COMMITTER_NAME='t',GIT_COMMITTER_EMAIL='t@t',XDG_STATE_HOME=B+'/state')
C='s1111111111111'; N=C+'/old-work-1234'
def sh(c,**k): return subprocess.run(c,shell=True,capture_output=True,text=True,**k)
class T:
    def __init__(s,n):
        s.r=f'{B}/run/{n}'; shutil.rmtree(s.r,ignore_errors=True); os.makedirs(s.r); s.w=f'{s.r}/data/workspaces/{C}'; s.f=s.w+'/old-work-1234'; os.makedirs(s.w); os.makedirs(s.r+'/there')
        os.environ['AWAY_DATA']=s.r+'/data'; os.environ['AWAY_THERE']=s.r+'/there'; os.environ['AWAY_CODE']=s.r+'/proj'; os.environ.pop('SSH_BEFORE',None)
        c=sqlite3.connect(s.r+'/data/server.sqlite'); c.execute('create table sessions(id,last_activity)'); c.execute('create table subagents(session_id,id,state,land,workspace,since,closed_at)')
        c.execute('insert into sessions values(?,1.0)',(C,)); c.execute("insert into subagents values(?,?,'done','',?,0,0)",(C,'old-work-1234',s.f)); c.commit(); s.c=c
        assert sh(f'git init -q -b main {s.r}/proj; cd {s.r}/proj; echo a>a; git add .; git commit -qm 1; git worktree add -q -b w {s.f}; echo new>{s.f}/new; echo ig>{s.f}/.gitignore; echo keep>{s.f}/ig').returncode==0
    def old(s): sh(f"find {s.r}/data/workspaces {s.r}/proj -exec touch -h -d '-5 days' {{}} +")
    def m(s):
        sp=importlib.util.spec_from_file_location('away',SRC); m=importlib.util.module_from_spec(sp); sp.loader.exec_module(m); return m
def do(f,*a):
    o=io.StringIO()
    try:
        with contextlib.redirect_stdout(o): f(*a)
        return 'ok'
    except SystemExit as e: return 'STOP: '+str(e)[:150].replace(B,'')
    except Exception as e: return 'CRASH: '+repr(e)[:150].replace(B,'')
def ex(p): return os.path.lexists(p)
def say(n,ok,*x):
    print('ok: '+n if ok else f'FAILED: {n}: '+' '.join(map(str,x)),flush=True)
    if not ok: sys.exit(1)
def last(m,act):   # act runs in the last check, after its look at this folder
    r=m.rule; k=[0]
    def rule(*a):
        k[0]+=1; v=r(*a)
        if k[0]==2: act()
        return v
    m.rule=rule
def anywhere(s,t): return sh(f"grep -rl {t} {s.r} 2>/dev/null").stdout.replace(s.r,'').split() or 'NOWHERE'

s=T('base'); s.old(); m=s.m(); a=do(m.go,m.send,N); l=os.listdir(s.f); b=do(m.go,m.back,N); s.old(); c=do(m.go,m.send,N); d=do(m.go,m.back,N)
say('there and back, and the same once more',[a,l,b,c,d]==['ok',['AGENTS.md'],'ok','ok','ok'] and open(s.f+'/ig').read()=='keep\n',a,l,b,c,d)
for n,act in(('late.txt','LATEWORK'),('new','LATEEDIT')):
    s=T('late'); s.old(); m=s.m(); last(m,lambda:open(f'{s.f}/{n}','w').write(act)); r=do(m.go,m.send,N); say(f'a file written in the last check stays ({n})',r[:4]=='STOP' and act in open(f'{s.f}/{n}').read(),r)
s=T('woke'); s.old(); m=s.m(); last(m,lambda:(s.c.execute("update subagents set state='working'"),s.c.commit())); r=do(m.go,m.send,N); say('a worker that wakes in the last check keeps its folder',r[:4]=='STOP' and ex(s.f+'/new'),r)
s=T('mid'); s.old(); m=s.m(); os.environ['SSH_BEFORE']=f'echo MIDEDIT > {s.f}/new'; r=do(m.go,m.send,N); os.environ.pop('SSH_BEFORE'); s.old(); q=do(m.go,m.send,N); say('changed while it is copied: it stays, and goes later',r[:4]=='STOP' and q=='ok' and 'there' in str(anywhere(s,'MIDEDIT')),r,q)
for nm,push,wt in(('pushed',1,'other-5678'),('unpushed',0,'other-5678'),('its name begins the same',0,'old-work-1234-b')):
    s=T('far'); sh(f'git clone -q {s.r}/proj {s.f}/clone; cd {s.f}/clone; git worktree add -q -b x {s.w}/{wt}'+('' if push else '; echo c>c; git add .; git commit -qm c')); s.old(); m=s.m(); r=do(m.go,m.send,N); say(f'a worktree elsewhere hangs on a clone in here ({nm})',r[:4]=='STOP' and sh(f'git -C {s.w}/{wt} status --short').returncode==0,r)
s=T('farbare'); sh(f'git clone -q --bare {s.r}/proj {s.f}/fresh.git; git -C {s.f}/fresh.git worktree add -q -b x {s.w}/other-5678'); s.old(); m=s.m(); r=do(m.go,m.send,N); say('a worktree elsewhere hangs on a bare repository in here',r[:4]=='STOP' and sh(f'git -C {s.w}/other-5678 status --short').returncode==0,r)
s=T('lent'); sh(f'git clone -q {s.r}/proj {s.f}/clone; git clone -q --shared {s.f}/clone {s.w}/other-5678'); s.old(); m=s.m(); r=do(m.go,m.send,N); say('a repository elsewhere borrows objects of one in here',r[:4]=='STOP' and 'shares git' in r,r)
s=T('borrows'); sh(f'git clone -q {s.r}/proj {s.w}/other-5678; git clone -q --shared {s.w}/other-5678 {s.f}/clone'); s.old(); m=s.m(); r=do(m.go,m.send,N); say('one in here borrows from another folder',r[:4]=='STOP' and 'shares git' in r,r)
s=T('borrowsproj'); sh(f'git clone -q --shared {s.r}/proj {s.f}/clone'); s.old(); m=s.m(); r=do(m.go,m.send,N); b=do(m.go,m.back,N); say('one in here that borrows from a project goes, and works after',r==b=='ok' and sh(f'git -C {s.f}/clone log --oneline').returncode==0,r,b)
s=T('made'); f=s.f; sh(f'mkdir -p {f}/lib/node_modules/p {f}/free/node_modules/q {f}/target/proof {f}/target/bare.git {f}/x/target {f}/target/debug/{{.fingerprint,deps,build,incremental}}; echo orig>{f}/lib/node_modules/p/i.js; cd {f}; git add -f lib; git commit -qm nm; echo OWNPATCH>lib/node_modules/p/i.js; echo TAG>target/CACHEDIR.TAG; echo OWNPROOF>target/proof/p; echo PROGRAM>target/debug/prog; echo DEPS>target/debug/deps/d; echo FREE>free/node_modules/q/i; git init -q --bare target/bare.git; echo PLAINTARGET>x/target/notes'); s.old(); m=s.m(); r=do(m.go,m.send,N)
t=lambda w: any('/there/' in x for x in anywhere(s,w)); say('of target and node_modules only what is made again stays out',r=='ok' and t('OWNPATCH') and t('OWNPROOF') and t('PROGRAM') and t('PLAINTARGET') and not t('DEPS') and not t('FREE') and 'bare.git' in sh(f'find {s.r}/there -name bare.git').stdout,r,{w:anywhere(s,w) for w in('OWNPATCH','OWNPROOF','PROGRAM','PLAINTARGET','DEPS','FREE')})
s=T('backrace'); s.old(); m=s.m(); do(m.go,m.send,N); os.environ['SSH_BEFORE']=f'echo WORKERNEW > {s.f}/fresh.txt'; b=do(m.go,m.back,N); os.environ.pop('SSH_BEFORE'); say('a file written while back fetches stays',b[:4]=='STOP' and open(s.f+'/fresh.txt').read()=='WORKERNEW\n',b)
os.unlink(s.f+'/fresh.txt'); b=do(m.go,m.back,N); say('and after it is gone, back works',b=='ok' and ex(s.f+'/new'),b)
s=T('note'); s.old(); m=s.m(); do(m.go,m.send,N); open(s.f+'/AGENTS.md','a').write('OWNLINE\n'); b=do(m.go,m.back,N); say('a line of his own in the note stays',b[:4]=='STOP' and 'OWNLINE' in open(s.f+'/AGENTS.md').read(),b)
s=T('oldnote'); s.old(); m=s.m(); do(m.go,m.send,N); m=s.m(); m.note=lambda n:'a later version says forgerie-away back otherwise'; b=do(m.go,m.back,N); say('a later version of this program fetches what an older one sent',b=='ok' and ex(s.f+'/new'),b)
s=T('killed'); s.old(); m=s.m(); do(m.go,m.send,N); os.rename(s.f,s.w+'/.was-old-work-1234'); b=do(m.go,m.back,N); say('a back that was killed in between goes on',b=='ok' and ex(s.f+'/new'),b); s.old(); do(m.go,m.send,N); os.makedirs(s.w+'/.was-old-work-1234'); sh(f'cp {s.f}/AGENTS.md {s.w}/.was-old-work-1234/'); b=do(m.go,m.back,N); say('and with both there too',b=='ok' and not ex(s.w+'/.was-old-work-1234'),b)
s=T('sock'); os.makedirs(s.w+'/zz-1'); x=socket.socket(socket.AF_UNIX); os.chdir(s.w+'/zz-1'); x.bind('s'); os.chdir(B); s.c.execute("insert into subagents values(?,?,'done','',?,0,0)",(C,'zz-1',s.w+'/zz-1')); s.c.commit(); s.old(); m=s.m(); v={r[0]:r[2] for r in m.rule()}; r=do(m.go,m.send,N); say('a socket in another folder: named in the list, and the others go',v[N]=='goes' and v[C+'/zz-1'].startswith('cannot go') and r=='ok',v,r)
s=T('sub'); sh(f'git init -q {s.r}/sm; cd {s.r}/sm; echo q>q; git add .; git commit -qm q; cd {s.f}; git -c protocol.file.allow=always submodule add -q {s.r}/sm sm; git commit -qm sm'); s.old(); m=s.m(); r=do(m.go,m.send,N); b=do(m.go,m.back,N); say('a submodule goes along and works after',r==b=='ok' and sh(f'git -C {s.f}/sm log --oneline').returncode==0,r,b)
s=T('two'); s.old(); m=s.m(); do(m.go,m.send,N); os.environ['SSH_BEFORE']='sleep 1'; ps=[subprocess.Popen([sys.executable,SRC,'back',N],stdout=subprocess.PIPE,stderr=subprocess.STDOUT,text=True) for _ in(1,2)]; o=[p.communicate()[0] for p in ps]; os.environ.pop('SSH_BEFORE'); say('two backs at once: one works, one is told',sum('BACK' in x for x in o)==1 and sum('another one works on it' in x for x in o)==1 and ex(s.f+'/new'),o)
s=T('stash'); sh(f'cd {s.f}; echo STASHED>a; git stash -q; echo STAGEDONLY>st; git add st; echo x>st'); s.old(); m=s.m(); do(m.go,m.send,N); do(m.go,m.back,N); o=sh(f'git -C {s.f} stash list; git -C {s.f} show :st').stdout; say('stash and staged things are there after it','stash@{0}' in o and 'STAGEDONLY' in o,o)
say('odd names are refused',all(do(m.go,f,nm)[:4]=='STOP' for f in(m.go,m.send,m.back) for nm in('../x','s1/../../x','s1/a/b',C+'/',C+'/.leaving-x',N+'\n')))
print('ALL GOOD')
