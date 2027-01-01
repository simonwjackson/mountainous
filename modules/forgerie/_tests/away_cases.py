# The cases in which work could get lost, found by 8d35 on 2026-12-28 and by 601a on 2027-01-01, each as a check: away_cases.py AWAY.PY.
# No network: ssh is a stand-in, each host a folder. To see them red on an older tool: CASES_GO_ON=1 CASES_YES="Simon said yes".
import json,mmap,re,signal
import os,sys,sqlite3,subprocess,shutil,time,importlib.util,io,contextlib,socket
import tempfile,atexit
B=os.path.realpath(tempfile.mkdtemp()); atexit.register(lambda: subprocess.run(['rm','-rf',B])); SRC=os.path.abspath(sys.argv[1]); os.makedirs(B+'/bin')
open(B+'/bin/ssh','w').write(r'''#!/usr/bin/env bash
# DOWN: these hosts do not answer. DIES, SPOILS, LAG, FULL: what happens to a copy. ids/HOST: the machine-id there.
for a; do case $a in *@*) [ -n "${host:-}" ] || host=${a#*@} ;; esac; last=$a; done
case " ${DOWN:-} " in *" $host "*) echo "ssh: connect to host $host port 22: No route to host" >&2; exit 255 ;; esac
last=${last//\/etc\/machine-id/$IDS/$host}
[ -n "${AS_USER:-}" ] || last=${last//os.geteuid()/0}
case $last in
  *os.listdir*/proc*) exec bash -c "$last" ;;
  *tarfile*) sleep "${LAG:-0}"; [ -z "${SSH_BEFORE:-}" ] || eval "$SSH_BEFORE"
    [ "${DIES:-}" != "$host" ] || { head -c 3000 >/dev/null; echo "Connection to $host closed" >&2; exit 255; }
    [ "${FULL:-}" != "$host" ] || ulimit -f 1
    [ "${SPOILS:-}" != "$host" ] || exec bash -c "$last" < <(sed 's/GOODWORK/BADDWORK/') ;;
  *"tar -cf"*) [ -z "${SSH_BEFORE:-}" ] || eval "$SSH_BEFORE" ;;
esac
exec bash -c "$last"
'''); os.chmod(B+'/bin/ssh',0o755); os.makedirs(B+'/ids')
for i,h in enumerate(('one','two','one.lan')): open(f'{B}/ids/{h}','w').write(f'{i%2+1}'*32+'\n')
open(B+'/ids/here','w').write(open('/etc/machine-id').read()); open(B+'/ids/mute','w').write('')
os.environ.update(PATH=B+'/bin:'+os.environ['PATH'],IDS=B+'/ids',AWAY_HOST='a@one',AWAY_YES=os.environ.get('CASES_YES','automation a7'),FORGERIE_CHAT='s7',GIT_CONFIG_GLOBAL='/dev/null',GIT_AUTHOR_NAME='t',GIT_AUTHOR_EMAIL='t@t',GIT_COMMITTER_NAME='t',GIT_COMMITTER_EMAIL='t@t',XDG_STATE_HOME=B+'/state')
C='s1111111111111'; N=C+'/old-work-1234'
def sh(c,**k): return subprocess.run(c,shell=True,capture_output=True,text=True,**k)
RUN=[]; atexit.register(lambda: [x.kill() for x in RUN])
class T:
    def __init__(s,n):
        s.r=f'{B}/run/{n}'; shutil.rmtree(s.r,ignore_errors=True); os.makedirs(s.r); s.w=f'{s.r}/data/workspaces/{C}'; s.f=s.w+'/old-work-1234'; os.makedirs(s.w); os.makedirs(s.r+'/there'); os.makedirs(s.r+'/there2')
        os.environ['AWAY_DATA']=s.r+'/data'; os.environ['AWAY_THERE']=s.r+'/there'; os.environ['AWAY_SECOND']=f'b@two:{s.r}/there2'; os.environ['AWAY_CODE']=s.r+'/proj'; os.environ.pop('SSH_BEFORE',None)
        c=sqlite3.connect(s.r+'/data/server.sqlite'); c.execute('create table sessions(id,last_activity)'); c.execute("create table subagents(session_id,id,state,land,workspace,since,closed_at,held default 0,thread default '')"); c.execute('create table threads(session_id,data)'); c.execute('create table waits(session_id,owner,state)'); c.execute('create table session_flows(session_id,stopped_at)')
        c.execute('create table automations(id,spec)'); c.execute('create table automation_runs(session_id,automation)'); c.execute("insert into automation_runs values('s7','a7')"); c.execute('insert into automations values(?,?)',('a7',json.dumps({'enabled':True,'run':{'playbook':'room-on-fuji'}}))); c.execute('insert into sessions values(?,1.0)',(C,)); c.execute("insert into subagents(session_id,id,state,land,workspace,since,closed_at) values(?,?,'done','',?,0,0)",(C,'old-work-1234',s.f)); c.commit(); s.c=c; s.ran(5)
        assert sh(f'git init -q -b main {s.r}/proj; cd {s.r}/proj; echo a>a; git add .; git commit -qm 1; git worktree add -q -b w {s.f}; echo new>{s.f}/new; echo ig>{s.f}/.gitignore; echo keep>{s.f}/ig').returncode==0
    def ran(s,days,name=None,chat=C,open_=False,who='',rec=None,status=None):
        """The chat's journal, as the runner keeps it: when this folder's worker last ran."""
        os.makedirs(f'{s.r}/data/sessions/{chat}',exist_ok=True); f=f'{s.r}/data/sessions/{chat}/state.sqlite'; n=name or s.f; j=sqlite3.connect(f)
        j.executescript('create table if not exists documents(id integer primary key,kind,owner_id); create table if not exists document_revisions(document_id,content); create table if not exists tasks(id integer primary key,conversation_id,status,record)')
        i=abs(hash(n+who))%10**6; j.execute('delete from documents where id=?',(i,)); j.execute('delete from document_revisions where document_id=?',(i,)); j.execute('delete from tasks where conversation_id=?',(i,))
        j.execute('insert into documents values(?,?,?)',(i,'"pi.agent"',i)); j.execute('insert into document_revisions values(?,?)',(i,json.dumps({'cwd':n,'instructions':'Your workspace is '+n+': x'},separators=(',',':'))))
        t=int((time.time()-days*86400)*1000); j.execute('insert into tasks(conversation_id,status,record) values(?,?,?)',(i,status or ('running' if open_ else 'terminal'),json.dumps(rec if rec is not None else {'startedAt':t,**({} if open_ else {'endedAt':t+1000})}))); j.commit(); j.close()
    def old(s,days=5):
        sh(f'rm -f {s.r}/data/.away-locks/*.back'); sh(f"find {s.r}/data/workspaces {s.r}/proj -exec touch -h -d '-{days} days' {{}} +")
    def state(s,st,land=''):
        s.c.execute('update subagents set state=?,land=?',(st,land)); s.c.commit(); st in('failed','stopped') and s.guard()
    def guard(s,file=True,wired=True,data=None):
        """A stand-in for Forgerie's runner that runs on this store, with the stop for moved folders or without."""
        d=tempfile.mkdtemp(dir=s.r)+'/lib/node_modules/forgerie-runner/dist'; os.makedirs(d); open(d+'/main.js','w').write('import time; time.sleep(900)'); file and open(d+'/folder-away.js','w').close(); open(d+'/session.js','w').write("import { folderAway } from './folder-away.js';" + ("\nregistry.install(folderAway);" if wired else ''))
        for x in RUN: x.kill(); x.wait()
        RUN[:]=[subprocess.Popen([sys.executable,d+'/main.js'],env={**os.environ,'FORGERIE_DATA_DIR':data or s.r+'/data'},stdin=subprocess.DEVNULL)]; time.sleep(.05)
    def m(s,src=None):
        sp=importlib.util.spec_from_file_location('away',src or SRC); m=importlib.util.module_from_spec(sp); sp.loader.exec_module(m); return m
def do(f,*a):
    o=io.StringIO()
    try:
        with contextlib.redirect_stdout(o): f(*a)
        return 'ok'
    except SystemExit as e: return 'STOP: '+str(e)[:1500].replace(B,'')
    except Exception as e: return 'CRASH: '+repr(e)[:150].replace(B,'')
def ex(p): return os.path.lexists(p)
def say(n,ok,*x):
    print('ok: '+n if ok else f'FAILED: {n}: '+' '.join(map(str,x)),flush=True)
    if not ok and not os.environ.get('CASES_GO_ON'): sys.exit(1)
    bad.append(n) if not ok else None
bad=[]
def patched(a,b):
    """The tool with one line more, where something happens to it."""
    t=open(SRC).read(); assert t.count(a)==1,(a,t.count(a)); f=f'{B}/patched.py'; open(f,'w').write(t.replace(a,b)); return f
def whole(s): return ex(s.f+'/new') and ex(s.f+'/a') and sh(f'git -C {s.f} status --short').returncode==0 and not ex(s.w+'/.leaving-old-work-1234')
def locks(s): return sh(f'git -C {s.r}/proj worktree list --porcelain').stdout.count('locked')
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
t=lambda w: any('/there/' in x for x in anywhere(s,w)); say('all of target and node_modules goes along, tracked or not, to both places',r=='ok' and t('OWNPATCH') and t('OWNPROOF') and t('PROGRAM') and t('PLAINTARGET') and t('DEPS') and t('FREE') and all(any('/there2/' in x for x in anywhere(s,w)) for w in('DEPS','FREE','OWNPATCH')) and 'bare.git' in sh(f'find {s.r}/there -name bare.git').stdout,r,{w:anywhere(s,w) for w in('OWNPATCH','OWNPROOF','PROGRAM','PLAINTARGET','DEPS','FREE')})
s=T('backrace'); s.old(); m=s.m(); do(m.go,m.send,N); os.environ['SSH_BEFORE']=f'echo WORKERNEW > {s.f}/fresh.txt'; b=do(m.go,m.back,N); os.environ.pop('SSH_BEFORE'); say('a file written while back fetches stays',b[:4]=='STOP' and open(s.f+'/fresh.txt').read()=='WORKERNEW\n',b)
os.unlink(s.f+'/fresh.txt'); b=do(m.go,m.back,N); say('and after it is gone, back works',b=='ok' and ex(s.f+'/new'),b)
s=T('note'); s.old(); m=s.m(); do(m.go,m.send,N); open(s.f+'/AGENTS.md','a').write('OWNLINE\n'); b=do(m.go,m.back,N); say('a line of his own in the note stays',b[:4]=='STOP' and 'OWNLINE' in open(s.f+'/AGENTS.md').read(),b)
s=T('oldnote'); s.old(); m=s.m(); do(m.go,m.send,N); m=s.m(); m.note=lambda n:'a later version says forgerie-away back otherwise'; b=do(m.go,m.back,N); say('a later version of this program fetches what an older one sent',b=='ok' and ex(s.f+'/new'),b)
s=T('killed'); s.old(); m=s.m(); do(m.go,m.send,N); os.rename(s.f,s.w+'/.was-old-work-1234'); b=do(m.go,m.back,N); say('a back that was killed in between goes on',b=='ok' and ex(s.f+'/new'),b); s.old(); do(m.go,m.send,N); os.makedirs(s.w+'/.was-old-work-1234'); sh(f'cp {s.f}/AGENTS.md {s.w}/.was-old-work-1234/'); b=do(m.go,m.back,N); say('and with both there too',b=='ok' and not ex(s.w+'/.was-old-work-1234'),b)
s=T('sock'); os.makedirs(s.w+'/zz-1'); x=socket.socket(socket.AF_UNIX); os.chdir(s.w+'/zz-1'); x.bind('s'); os.chdir(B); s.c.execute("insert into subagents(session_id,id,state,land,workspace,since,closed_at) values(?,?,'done','',?,0,0)",(C,'zz-1',s.w+'/zz-1')); s.c.commit(); s.old(); m=s.m(); v={r[0]:r[2] for r in m.rule()}; r=do(m.go,m.send,N); say('a socket in another folder: named in the list, and the others go',v[N]=='goes' and v[C+'/zz-1'].startswith('cannot go') and r=='ok',v,r)
s=T('sub'); sh(f'git init -q {s.r}/sm; cd {s.r}/sm; echo q>q; git add .; git commit -qm q; cd {s.f}; git -c protocol.file.allow=always submodule add -q {s.r}/sm sm; git commit -qm sm'); s.old(); m=s.m(); r=do(m.go,m.send,N); b=do(m.go,m.back,N); say('a submodule goes along and works after',r==b=='ok' and sh(f'git -C {s.f}/sm log --oneline').returncode==0,r,b)
s=T('inside'); s.old(); m=s.m(); do(m.go,m.send,N); p=subprocess.run([sys.executable,SRC,'back',N],cwd=s.f,capture_output=True,text=True); say('back works from inside the folder, where its worker stands',p.returncode==0 and whole(s),p.stderr[-300:])
s=T('two'); s.old(); m=s.m(); do(m.go,m.send,N); os.environ['SSH_BEFORE']='sleep 1'; ps=[subprocess.Popen([sys.executable,SRC,'back',N],stdout=subprocess.PIPE,stderr=subprocess.STDOUT,text=True) for _ in(1,2)]; o=[p.communicate()[0] for p in ps]; os.environ.pop('SSH_BEFORE'); say('two backs at once: one works, one is told',sum('BACK' in x for x in o)==1 and sum('another one works on it' in x for x in o)==1 and ex(s.f+'/new'),o)
s=T('stash'); sh(f'cd {s.f}; echo STASHED>a; git stash -q; echo STAGEDONLY>st; git add st; echo x>st'); s.old(); m=s.m(); do(m.go,m.send,N); do(m.go,m.back,N); o=sh(f'git -C {s.f} stash list; git -C {s.f} show :st').stdout; say('stash and staged things are there after it','stash@{0}' in o and 'STAGEDONLY' in o,o)
say('odd names are refused',all(do(m.go,f,nm)[:4]=='STOP' for f in(m.go,m.send,m.back) for nm in('../x','s1/../../x','s1/a/b',C+'/',C+'/.leaving-x',N+'\n')))
# --- 601a's second look, 2027-01-01: an index that names nothing, a folder that was just fetched, root's look, the put-back
def patch_modules(s,how,staged=False):
    sh(f'cd {s.f}; git add a; git commit -qm x; mkdir -p node_modules/p target/debug/.fingerprint target/debug/deps; echo a>node_modules/p/i.js; echo D>target/debug/deps/d; git add -f node_modules; '+('' if staged else 'git commit -qm y; echo OWNPATCH>node_modules/p/i.js; ')+('echo OWNPATCH>node_modules/p/i.js; git add -f node_modules; ' if staged else '')+how+' $(git rev-parse --path-format=absolute --git-path index)')
def safe(s): return any(x.startswith('/data/workspaces') for x in anywhere(s,'OWNPATCH')) or {x.split('/')[1] for x in anywhere(s,'OWNPATCH') if 'there' in x}=={'there','there2'}
for n,how,staged in(('removed','rm',False),('cut to 0 bytes','truncate -s0',False),('cut to 40 bytes','truncate -s40',False),('cut in the middle, where git still names some files','truncate -s100',False),('removed, and the file was staged but never committed','rm',True)):
    s=T('noindex'); patch_modules(s,how,staged); s.old(); m=s.m(); r=do(m.go,m.send,N); say(f"git's index {n}: an own change in node_modules is not lost",safe(s),r,anywhere(s,'OWNPATCH'))
s=T('noindex2'); patch_modules(s,'rm'); s.old(); m=s.m(); r=do(m.go,m.send,N); say('  and then nothing is left out, Cargo output neither',r=='ok' and ex(f'{s.r}/there/{N}/files/target/debug/deps/d'),r)
s=T('nested'); sh(f'cd {s.f}; git add .; git commit -qm x; mkdir -p node_modules/free in/node_modules/p; echo FREE>node_modules/free/i; git init -q in; cd in; echo a>node_modules/p/i.js; git add -f .; git commit -qm y; echo OWNPATCH>node_modules/p/i.js; rm .git/index'); s.old(); m=s.m(); r=do(m.go,m.send,N); c=f'{s.r}/there/{N}/files'; say('a repository in another one goes whole, and so does the outer one',r=='ok' and ex(c+'/in/node_modules/p/i.js') and ex(c+'/node_modules/free/i'),r)
s=T('again'); s.old(); m=s.m(); a=do(m.go,m.send,N); b=do(m.go,m.back,N); m=s.m(); v=m.rule()[0][2]; r=do(m.go,m.send,N); say('a folder that was just fetched stays',a==b=='ok' and v.startswith('the folder was used lately') and r[:4]=='STOP' and whole(s),a,b,v,r)
s.old(); m=s.m(); r=do(m.go,m.send,N); say('  and goes again when it has rested',r=='ok',r)
s=T('user'); s.old(); os.environ['AS_USER']='1'; m=s.m(); r=do(m.go,m.send,N); os.environ.pop('AS_USER'); say('the look does not run as root: it stays',r[:4]=='STOP' and whole(s),r)
s=T('elsewhere'); s.old(); m=s.m(); r=do(lambda: m.open_in(s.r+'/not-there')); say('root looks on a machine that does not have the folder: that is no answer',r[:4]=='STOP',r)
x=open(SRC).read(); old='shutil.rmtree(top); os.rename(gone,top)' in x; take='shutil.rmtree(top); os.rename(gone,top)' if old else 'unmake(top); os.rename(gone,top)'
s=T('late'); s.old(); f=f'{B}/patched.py'; note_="with open(top+'/AGENTS.md','x') as f: f.write(text)"; assert x.count(take)==1 and x.count(note_)==1; open(f,'w').write(x.replace(note_,"raise OSError(28,'No space left on device')").replace(take,take.replace(take.split('(')[0]+'(top)',"(open(top+'/late','w').write('LATEWORK'),"+take.split('(')[0]+"(top))"))); p=subprocess.run([sys.executable,f,'send',N],capture_output=True,text=True); say('a file made in its place while the folder is put back is not deleted',p.returncode!=0 and anywhere(s,'LATEWORK')!='NOWHERE' and ex(s.w+'/.leaving-old-work-1234/new'),p.stderr[-200:],sorted(os.listdir(s.w)))
# --- what git or the search for shared objects says, wrong or in part
s=T('entry'); sh(f'git clone -q {s.r}/proj {s.f}/clone; git -C {s.f}/clone worktree add -q -b x {s.w}/other-5678; rm {s.f}/clone/.git/worktrees/other-5678/gitdir'); s.old(); m=s.m(); r=do(m.go,m.send,N); say('a worktree elsewhere that git no longer lists: the folder with its repository stays',r[:4]=='STOP' and ex(s.f+'/clone/.git/HEAD'),r)
s=T('wtother'); sh(f'git clone -q {s.r}/proj {s.w}/other-5678; git -C {s.w}/other-5678 worktree add -q -b x {s.f}/wt'); s.old(); m=s.m(); r=do(m.go,m.send,N); say("a worktree in here of a repository in another worker's folder: it stays",r[:4]=='STOP' and ex(s.f+'/wt/a'),r)
s=T('noentry'); g=sh(f'git -C {s.f} rev-parse --path-format=absolute --git-dir').stdout.strip(); os.unlink(g+'/gitdir'); s.old(); m=s.m(); r=do(m.go,m.send,N); say('its own entry in the project is broken, so a prune would take it: it stays',r[:4]=='STOP' and ex(s.f+'/new'),r)
s=T('nested2'); sh(f'mkdir -p {s.f}/node_modules; git clone -q {s.r}/proj {s.f}/clone; mkdir -p {s.w}/other-5678/node_modules; git clone -q --shared {s.f}/clone {s.w}/other-5678/node_modules/q'); s.old(); m=s.m(); r=do(m.go,m.send,N); say('a repository that borrows from in here lies in a node_modules: it stays',r[:4]=='STOP' and ex(s.f+'/new'),r)
s=T('closed'); os.makedirs(s.r+'/proj/closed'); s.old(); os.chmod(s.r+'/proj/closed',0); m=s.m(); r=do(m.go,m.send,N); os.chmod(s.r+'/proj/closed',0o700); say('the search for shared objects could not look everywhere: it stays',r[:4]=='STOP' and whole(s),r)
s=T('lone'); sh(f'cd {s.f}; git checkout -q --detach; git add .; git commit -qm lone; git branch -qD w'); h=sh(f'git -C {s.f} rev-parse HEAD').stdout.strip(); sh(f'git -C {s.r}/proj update-ref refs/away/now {h}'); s.old(); m=s.m(); r=do(m.go,m.send,N); say('a commit that only a leftover of a killed run still names gets a ref of its own',r=='ok' and 'kept-worktrees' in sh(f'git -C {s.r}/proj for-each-ref --contains {h}').stdout,r)
s=T('gitdir'); os.environ['GIT_DIR']=s.r+'/proj/.git'; s.old(); m=s.m(); r=do(m.go,m.send,N); os.environ.pop('GIT_DIR'); say('GIT_DIR in the environment changes no answer',r=='ok' and locks(s)==1,r,locks(s))
s=T('oldform'); s.old(); m=s.m(); do(m.go,m.send,N); c=f'{s.r}/there/{N}'; i=json.load(open(c+'/about.json')); i['left_out']=['node_modules','target/debug/deps']; json.dump(i,open(c+'/about.json','w'),indent=1); m=s.m(); o=io.StringIO()
with contextlib.redirect_stdout(o): m.go(m.back,N)
say('a copy of an older version, with a list of what it left out, comes back and says so',whole(s) and 'node_modules, target/debug/deps' in o.getvalue(),o.getvalue())
# --- 601a, 2027-01-01: git that fails, workers and landings, two machines, what cuts a send off, who uses the folder, his yes
s=T('index'); sh(f'cd {s.f}; mkdir -p node_modules/p; echo a>node_modules/p/i.js; git add -f node_modules; git commit -qm x; echo OWNPATCH>node_modules/p/i.js'); i=sh(f'git -C {s.f} rev-parse --path-format=absolute --git-path index').stdout.strip(); open(i,'wb').write(b'garbage'); s.old(); m=s.m(); v=m.rule()[0][2]; r=do(m.go,m.send,N)
say('git cannot read its index at all: an own change in node_modules is not lost',safe(s),v,r)
s=T('nogit'); shutil.rmtree(s.f); sh(f'git -C {s.r}/proj worktree prune'); os.makedirs(s.f+'/node_modules/q'); open(s.f+'/new','w').write('x'); s.old(); m=s.m(); r=do(m.go,m.send,N); say('a folder that belongs to no repository still goes',r=='ok',r)
s=T('head'); h=sh(f'git -C {s.f} rev-parse --path-format=absolute --git-path HEAD').stdout.strip(); sh(f'cd {s.f}; git add .; git commit -qm lone; git checkout -q --detach; git branch -qD w'); open(h,'w').write('0'*39+'\n'); s.old(); m=s.m(); r=do(m.go,m.send,N); say('git cannot say at which commit a worktree is: it stays',r[:4]=='STOP' and ex(s.f+'/new'),r)
for st,l in(('waiting',''),('working',''),('held',''),('paused',''),('parked',''),('done','ready'),('done','landing'),('done','conflict'),('done','queued')):
    s=T('state'); s.state(st,l); s.old(); m=s.m(); v=m.rule()[0][2]; r=do(m.go,m.send,N); say(f'a worker that is {st!r}, landing {l!r}, stays',r[:4]=='STOP' and whole(s) and v!='goes' and os.listdir(s.r+'/there')==[],v,r)
for l in('','landed','discarded'): s=T('state'); s.state('done',l); s.old(); m=s.m(); r=do(m.go,m.send,N); say(f'done, landing {l!r}, goes',r=='ok',r)
# --- Simon, 2027-01-01: failed and stopped workers' folders go too, after 7 days; done ones after 3
def rest(name,goes,st,days,ran=None,land='',act=None):
    s=T('rest'); s.state(st,land); s.ran(days if ran is None else ran); act and act(s); s.c.commit(); s.old(days); m=s.m()
    try: v=[x[2] for x in m.rule()]
    except BaseException as x: v=['CRASH '+repr(x)[:80]]
    r=do(m.go,m.send,N)
    say(name+(': it goes' if goes else ': it stays'),(r=='ok' and os.listdir(s.f)==['AGENTS.md']) if goes else (r[:4]=='STOP' and whole(s) and v!=['goes'] and os.listdir(s.r+'/there')==[]),v,r); return s
for st in('failed','stopped'):
    rest(f'{st} 6 days ago',False,st,6); rest(f'{st} 8 days ago',True,st,8)
    for l in('ready','landing','conflict','queued'): rest(f'{st} 8 days ago, landing {l!r}',False,st,8,land=l)
    rest(f'{st}, files of 8 days ago, but a message or a resume 6 days ago',False,st,8,ran=6)
    rest(f'{st} 8 days ago, and Simon stopped it until his Resume',False,st,8,act=lambda s: s.c.execute('update subagents set held=1'))
    rest(f'{st} 8 days ago, in a thread that he stopped',False,st,8,act=lambda s: s.c.execute('insert into threads values(?,?)',(C,json.dumps({'held':True,'workers':['old-work-1234']}))))
    rest(f'{st} 8 days ago, in a chat that he stopped',False,st,8,act=lambda s: s.c.execute('insert into session_flows values(?,5)',(C,)))
    rest(f'{st} 8 days ago, and a wait of its chat is open',False,st,8,act=lambda s: s.c.execute("insert into waits values(?,'','waiting')",(C,)))
rest('done 2 days ago',False,'done',2); rest('done 4 days ago',True,'done',4); rest('done, files of 4 days ago, but a message 2 days ago',False,'done',4,ran=2)
rest('done 8 days ago, and Simon stopped it until his Resume',False,'done',8,act=lambda s: s.c.execute('update subagents set held=1'))
rest('done 8 days ago, in a chat that was used yesterday',False,'done',8,act=lambda s: s.c.execute('update sessions set last_activity=?',(time.time()-86400,)))
rest('nobody can say when it last ran: no journal',False,'failed',9,act=lambda s: shutil.rmtree(s.r+'/data/sessions'))
rest('nobody can say when it last ran: a journal without this folder',False,'failed',9,act=lambda s: s.ran(9,name=s.w+'/another-1') or sqlite3.connect(f'{s.r}/data/sessions/{C}/state.sqlite',isolation_level=None).execute("delete from document_revisions where content like '%old-work-1234\"%'"))
rest('nobody can say when it last ran: a broken journal',False,'done',9,act=lambda s: open(f'{s.r}/data/sessions/{C}/state.sqlite','w').write('garbage'*900))
rest('a run that is still open, begun 6 days ago',False,'failed',9,act=lambda s: s.ran(6,open_=True))
for a_,b_,days,goes in(('done','failed',5,False),('done','stopped',6,False),('failed','stopped',8,True),('done','failed',8,True)):
    rest(f'two workers had it, {a_} and {b_}, {days} days ago',goes,a_,days,act=lambda s: s.guard() or s.ran(days,who='second') or s.c.execute("insert into subagents(session_id,id,state,land,workspace,since,closed_at) values(?,'second',?,'',?,0,0)",(C,b_,s.f)))
# --- 601a's look at the 7 days, 2027-01-01
COLS='subagents(session_id,id,state,land,workspace,since,closed_at)'; ago=lambda d: int((time.time()-d*86400)*1000)
rest('done 8 days ago, in a thread that he stopped',False,'done',8,act=lambda s: s.c.execute('insert into threads values(?,?)',(C,json.dumps({'id':'t9','held':True,'workers':['old-work-1234']}))))
rest('done 8 days ago, in a chat that he stopped',False,'done',8,act=lambda s: s.c.execute('insert into session_flows values(?,5)',(C,)))
rest('done 8 days ago, and a wait of its chat is open',False,'done',8,act=lambda s: s.c.execute("insert into waits values(?,'','waiting')",(C,)))
rest('done 8 days ago, a wait of its chat has fired',True,'done',8,act=lambda s: s.c.execute("insert into waits values(?,'','fired')",(C,)))
rest('done 8 days ago, a wait of another chat is open',True,'done',8,act=lambda s: s.c.execute("insert into waits values('s5','','waiting')"))
rest('a thread in a form that nobody knows',False,'done',8,act=lambda s: s.c.execute("insert into threads values(?,'not json')",(C,)))
for n_,rec_,status_ in(('a run still open, begun 9 days ago',{'startedAt':ago(9)},'running'),('a run that waits, begun 9 days ago',{'startedAt':ago(9)},'waiting'),('a run without times',{'state':{}},'pending'),('an ended run without times',{'state':{}},'terminal'),('times under other names',{'started':ago(1),'ended':ago(1)},'terminal'),('times in seconds',{'startedAt':ago(1)//1000,'endedAt':ago(1)//1000},'terminal'),('times as text',{'startedAt':'2026-12-31T10:00:00Z','endedAt':'2026-12-31T10:01:00Z'},'terminal'),('a record that is a list',[1],'terminal')):
    rest('journal: '+n_,False,'failed',9,act=lambda s: s.ran(9,rec=rec_,status=status_))
def journal(s,chat=C): return sqlite3.connect(f'{s.r}/data/sessions/{chat}/state.sqlite',isolation_level=None)
def wal(s,cut):
    f=f'{s.r}/data/sessions/{C}/state.sqlite'; j=journal(s); j.execute('pragma journal_mode=wal'); j.execute('pragma wal_autocheckpoint=0'); j.execute("insert into tasks(conversation_id,status,record) select conversation_id,'terminal',? from tasks limit 1",(json.dumps({'startedAt':ago(2),'endedAt':ago(2)}),)); s.keep=j
    if cut: shutil.copy(f,f+'.c'); j.close(); [os.path.exists(f+x) and os.unlink(f+x) for x in('-wal','-shm')]; os.rename(f+'.c',f)
rest('journal: a message of 2 days ago is only in its newest part',False,'failed',9,act=lambda s: wal(s,False))
rest('journal: that newest part is missing',False,'failed',9,act=lambda s: wal(s,True))
def second(s,chat=C): s.c.execute(f"insert into {COLS} values(?,'second','failed','',?,0,0)",(chat,s.f))
rest('two workers had it, and the journal knows one',False,'failed',9,act=second)
rest('two chats had it, and the journal of one is missing',False,'failed',9,act=lambda s: (s.c.execute("insert into sessions values('s2222222222222',1)"),second(s,'s2222222222222')))
# The stop for moved folders in the Forgerie that runs: without it a worker that is resumed works in the empty folder.
def guard(**k): return lambda s: s.guard(**k)
for st in('failed','stopped'):
    rest(f'{st} 8 days ago, and the Forgerie that runs has no stop for moved folders',False,st,8,act=guard(file=False,wired=False))
    rest(f'{st} 8 days ago, that stop is there and nothing uses it',False,st,8,act=guard(wired=False))
    rest(f'{st} 8 days ago, only the Forgerie of another store has it',False,st,8,act=guard(data='/elsewhere'))
    rest(f'{st} 8 days ago, no Forgerie runs',False,st,8,act=lambda s: [x.kill() or x.wait() for x in RUN])
rest('done 8 days ago, without that stop, as before',True,'done',8,act=guard(file=False,wired=False))
# The form of the note's command lines is read by another program: runner/src/folder-away.ts in forgerie-rs (COMMAND there, the same as here).
# It stops a worker whose folder is away by exactly these lines. With another form it finds none, and stops nobody, without a word.
# So change them only together.
COMMAND=re.compile(r'^ {4}((?:env AWAY_HOST=[\w@.-]+ AWAY_THERE=[\w./-]+ )?/[\w./-]*/forgerie-away back ([a-z0-9]+/[a-z0-9-]+))$',re.M)
s=T('form'); s.old(); m=s.m(); do(m.go,m.send,N); t=open(s.f+'/AGENTS.md').read(); l=COMMAND.findall(t); say('the note has both its commands in the form that Forgerie reads, for this folder, and it is alone there',[x[1] for x in l]==[N,N] and [x[0].split()[1] for x in l]==['AWAY_HOST=a@one','AWAY_HOST=b@two'] and t.count('forgerie-away back')==2 and os.listdir(s.f)==['AGENTS.md'],t)
s=T('odd'); g=s.w+'/good-1'; os.makedirs(g); open(g+'/x','w').write('x'); O='s3333333333333'; o=f'{s.r}/data/workspaces/{O}/odd-1'; os.makedirs(o); open(o+'/x','w').write('x'); s.c.execute("insert into sessions values(?,1.0)",(O,)); s.c.execute(f"insert into {COLS} values(?,'good-1','done','',?,0,0)",(C,g)); s.c.execute(f"insert into {COLS} values(?,'odd-1','done','',?,0,0)",(O,o)); s.c.commit(); s.ran(5,name=g); os.makedirs(f'{s.r}/data/sessions/{O}'); open(f'{s.r}/data/sessions/{O}/state.sqlite','w').write('garbage'*999); s.old(); m=s.m()
try: v={r_[0].split('/')[1]:r_[2] for r_ in m.rule()}
except BaseException as x: v={'crash':repr(x)[:80]}
say('one odd journal keeps its own folder, and the others go',v.get('good-1')=='goes' and v.get('old-work-1234')=='goes' and v.get('odd-1','').startswith('nobody can say'),v)
s=T('clock'); s.old(); x=open(SRC).read(); f=f'{B}/patched.py'; open(f,'w').write(re.sub(r'(def synchronised\(\):)',r'\1 return False\ndef _synchronised():',x)); m=s.m(f); r=do(m.go,m.send,N); say("the clock here is not synchronised: nothing goes",'def synchronised' in x and r[:4]=='STOP' and 'clock' in r and whole(s),r)
# back, after somebody removed things in the project meanwhile
for harm in('branch','branch+gc','entry','entry+branch+gc'):
    label='undone-'+harm.replace('+','-'); s=T(label); sh(f"cd {s.f}; git add -A; git commit -qm one; echo two>two; git add two; git commit -qm two; echo staged>st; git add st; echo mod>>a; echo un>un"); h=sh(f'git -C {s.f} rev-parse HEAD').stdout.strip(); s.state('stopped'); s.ran(9); s.old(9); m=s.m(); a=do(m.go,m.send,N); P=s.r+'/proj'
    was=sh(f'ls {P}/.git/worktrees').stdout.strip()
    if 'entry' in harm: shutil.rmtree(f'{P}/.git/worktrees/{was}')
    if 'branch' in harm: sh(f'git -C {P} update-ref -d refs/heads/w')
    if 'gc' in harm: sh(f'for x in $(git -C {P} for-each-ref --format="%(refname)" refs/kept-worktrees); do git -C {P} update-ref -d $x; done; git -C {P} worktree unlock {s.f}; rm -f {P}/.git/worktrees/{was}/logs/HEAD; git -C {P} reflog expire --expire=now --expire-unreachable=now --all; git -C {P} gc -q --prune=now')
    o=io.StringIO()
    with contextlib.redirect_stdout(o):
        try: m.go(m.back,N); b='ok'
        except SystemExit as e: b=str(e).replace(B,'')  # run all recovery instructions, without do()'s diagnostic truncation
    files=all(ex(f'{s.f}/{y}') for y in('two','un','st','new')) and open(s.f+'/a').read()=='a\nmod\n'; now=sh(f'git -C {s.f} rev-parse HEAD').stdout.strip()
    if harm=='branch': say('back: its branch was deleted meanwhile, and it is at its commit again',a==b=='ok' and now==h and files and sh(f'git -C {s.f} show :st').stdout=='staged\n',a,b,now)
    else:
        say(f'back: {harm} gone meanwhile: the files are there, and it does not end as if all were well',a=='ok' and b[:4]=='STOP' and files and h in b,a,b,o.getvalue())
        out=[(l,sh(l.replace('/run/'+label,s.r))) for l in re.findall(r'^ {4}(\S.*)$|(?:Then: )(git .*)$',b,re.M) for l in l if l]; now=sh(f'git -C {s.f} rev-parse HEAD').stdout.strip(); left=sh(f'git -C {s.f} status --porcelain').stdout.split('\n')[:-1]
        say(f'back: {harm} gone meanwhile: the commands that it names bring git back too',now==h and out and sorted(x[3:] for x in left)==['a','st','un'] and open(s.f+'/a').read()=='a\nmod\n',now,left,[(l,x.returncode,x.stderr[-200:]) for l,x in out])
s=T('shared2'); s.ran(5,who='second'); s.c.execute("insert into subagents(session_id,id,state,land,workspace,since,closed_at) values(?,'second','done','landed',?,0,0)",(C,s.f)); s.c.commit(); s.old(); m=s.m(); r=do(m.go,m.send,N); say('two workers had it, both are done: it goes',r=='ok' and len(m.rule())==1,r)
for n,second in(('one machine under two names','b@one.lan'),('the second place is this machine','b@here'),('a place does not say which machine it is','b@mute')):
    s=T('machine'); os.environ['AWAY_SECOND']=f'{second}:{s.r}/there2'; s.old(); m=s.m(); r=do(m.go,m.send,N); say(n+': nothing goes, nothing is copied',r[:4]=='STOP' and whole(s) and os.listdir(s.r+'/there')==[],r)
s=T('onlyone'); os.environ['AWAY_SECOND']=''; s.old(); m=s.m(); r=do(m.go,m.send,N); say('without a second place nothing goes',r[:4]=='STOP' and whole(s),r)
for n,act in(('an interrupt','os.kill(os.getpid(),2)'),('a TERM','os.kill(os.getpid(),15)'),('a full disk',"raise OSError(28,'No space left on device')")):
    s=T('cutlast'); s.old(); f=patched('rel=lambda M,t:',act+'; rel=lambda M,t:'); p=subprocess.run([sys.executable,f,'send',N],capture_output=True,text=True); say(f'{n} after the rename: the folder is back in its place, whole and not locked',p.returncode!=0 and whole(s) and locks(s)==0,p.returncode,sorted(os.listdir(s.w)),locks(s))
    s.old(); m=s.m(); r=do(m.go,m.send,N); say('  and it goes the next time',r=='ok',r)
s=T('cutnote'); s.old(); f=patched("os.sync(); deaf(); noted=True" if 'noted=True' in open(SRC).read() else "open(top+'/AGENTS.md','w').write(text); os.sync()","open(top+'/AGENTS.md','w').write(text[:40]); raise OSError(28,'No space left on device')"); p=subprocess.run([sys.executable,f,'send',N],capture_output=True,text=True); say('half a note: the folder is back',p.returncode!=0 and whole(s),sorted(os.listdir(s.w)))
for sig in(2,15): s=T('cutwipe'); s.old(); f=patched("wipe(gone); print('AWAY'",f"os.unlink(gone+'/new'); os.kill(os.getpid(),{sig}); wipe(gone); print('AWAY'"); p=subprocess.run([sys.executable,f,'send',N],capture_output=True,text=True); say(f'signal {sig} while it is taken away, with both copies good: it goes to its end',p.returncode==0 and os.listdir(s.w)==['old-work-1234'] and os.listdir(s.f)==['AGENTS.md'],p.returncode,sorted(os.listdir(s.w)))
s=T('killwipe'); s.old(); f=patched("wipe(gone); print('AWAY'","os.unlink(gone+'/new'); os.kill(os.getpid(),9); wipe(gone); print('AWAY'"); subprocess.run([sys.executable,f,'send',N],capture_output=True); clean={k:v for k,v in os.environ.items() if k not in('AWAY_HOST','AWAY_THERE','AWAY_SECOND')}
l=subprocess.run([sys.executable,SRC,'list'],capture_output=True,text=True,env=clean).stdout.splitlines()[0]; cmd=l.split('`')[1].replace('/run/current-system/sw/bin/forgerie-away',f'{sys.executable} {SRC}').replace('`',''); cmd=cmd if SRC in cmd else cmd.replace('forgerie-away',f'{sys.executable} {SRC}',1); p=subprocess.run(cmd,shell=True,capture_output=True,text=True,env=clean); say('killed while it is taken away: the command that list prints brings all of it back, without any setting',p.returncode==0 and ex(s.f+'/new') and not ex(s.w+'/.leaving-old-work-1234'),l.replace(B,''),p.stderr[-200:])
s=T('exe'); shutil.copy(os.path.realpath(shutil.which('bash')),s.f+'/prog'); s.old(); x=subprocess.Popen([s.f+'/prog','-c','while :; do read -t 1 </dev/zero; done'],cwd='/',stdin=subprocess.DEVNULL); time.sleep(.4); m=s.m(); r=do(m.go,m.send,N); x.kill(); x.wait(); say('a program from the folder runs, and its folder is another one: it stays',r[:4]=='STOP' and 'process' in r and whole(s),r)
s=T('map'); open(s.f+'/lib','w').write('x'*9000); s.old(); x=subprocess.Popen([sys.executable,'-c',f"import ctypes,os,time\nl=ctypes.CDLL(None); l.mmap.restype=ctypes.c_void_p; l.mmap.argtypes=[ctypes.c_void_p,ctypes.c_size_t]+[ctypes.c_int]*3+[ctypes.c_long]\nf=os.open({s.f+'/lib'!r},os.O_RDONLY); l.mmap(None,8192,1,2,f,0); os.close(f); print(1,flush=True); time.sleep(60)"],cwd='/',stdout=subprocess.PIPE); x.stdout.readline(); m=s.m(); r=do(m.go,m.send,N); x.kill(); x.wait(); say('a file of the folder is mapped and no longer open: it stays',r[:4]=='STOP' and 'process' in r and whole(s),r)
s=T('noroot'); s.old(); os.environ['DOWN']=os.uname().nodename; m=s.m(); r=do(m.go,m.send,N); os.environ.pop('DOWN'); say('nobody can look at the processes of other accounts: it stays',r[:4]=='STOP' and whole(s),r)
good=os.environ['AWAY_YES']
for n,y,spec,chat in(('a fixed text','Simon said yes' if good.startswith('auto') else 'x',None,'s7'),('an automation that is not there','automation a8',None,'s7'),('one that is off','automation a7',{'enabled':False,'run':{'playbook':'room-on-fuji'}},'s7'),('one with another playbook','automation a7',{'enabled':True,'run':{'playbook':'other'}},'s7'),('one that did not start this chat','automation a7',None,'s8'),('no chat','automation a7',None,'')):
    s=T('yes'); spec and (s.c.execute('update automations set spec=?',(json.dumps(spec),)),s.c.commit()); s.old(); os.environ.update(AWAY_YES=y,FORGERIE_CHAT=chat); m=s.m(); r=do(m.go,m.send,N); os.environ.update(AWAY_YES=good,FORGERIE_CHAT='s7'); say(f'his yes: {n} is none',r[:4]=='STOP' and whole(s),r)
s=T('kept'); t=sh(f'{sys.executable} {SRC} help').stderr; s.old(); m=s.m(); do(m.go,m.send,N); n=open(s.f+'/AGENTS.md').read(); say('the help and the note say what a copy does not keep, and nothing of node_modules or Cargo',all(w in x for x in(t,n) for w in('ownership','xtended attributes','ard links')) and not any(w in x for x in(t,n) for w in('node_modules','Cargo')),t[-300:])
print(f'{len(bad)} FAILED: '+'; '.join(bad) if bad else 'ALL GOOD'); sys.exit(bool(bad))
