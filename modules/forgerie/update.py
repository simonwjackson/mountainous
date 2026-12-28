#!/usr/bin/env python3
"""A new version of Forgerie on this machine, by one command.

  forgerie-update COMMIT        pins that commit of forgerie-rs in mountainous (a branch of its own), builds the ARM packages and the system on
                                aka, and brings the system here. Restarts nothing.
  forgerie-update COMMIT --go   the same, and then `go`. Tell Simon before.
  forgerie-update go SYSTEM     a unit of the system's own does it at once: server off, a snapshot of the chats, the new system, server on.
                                The launcher is restarted too when it is another one; what it runs goes on.
                                Good is only: the processes that run are the new build, they answer, and the server stays for 2 min
                                (docs/design/server-health-check.md of forgerie-rs). If not, the system before comes back, checked the same way.
                                It holds the claim `server` meanwhile; while another one holds it, it waits, 30 min at most.
  forgerie-update status        where it is, or how it ended
  forgerie-update stop          while it still waits for the claim: it does nothing then

It waits for no quiet moment (docs/adr/0018 of forgerie-rs): a cut turn goes on by itself, a bash call and a process run on beside the server, a cut
model call is asked again. Only a cut edit, write or codemode call comes back to its agent as interrupted, so it looks up to 30 s for a moment without one.

Chats are never put back: the way back changes the program only, so what somebody sent to the new version stays. So the version before has to be able to
read what the new one writes (share/forgerie/formats.json of both). If not, it says so and does not begin. The snapshot is a copy for a person's hands.
However it ends, the server is started again.

The agent that calls `go` does not wait for it: its own turn is cut too, and goes on. The result is in the journal of forgerie-update.
"""
import glob,json,os,re,shutil,signal,sqlite3,subprocess,sys,tempfile,time
E=os.environ.get; DATA=E('UPDATE_DATA','/var/lib/forgerie'); UNIT=E('UPDATE_UNIT','forgerie-rs-server'); LAUNCH=E('UPDATE_LAUNCH','forgerie-launch'); PORT=int(E('UPDATE_PORT','4410')); USER='forgerie'
HOME=E('UPDATE_HOME','/var/lib/agents'); WATCH=float(E('UPDATE_WATCH','120')); PATIENCE=float(E('UPDATE_PATIENCE','180')); HOUR=float(E('UPDATE_HOUR','3600')); LIMIT=float(E('UPDATE_LIMIT','1800')); SNAP=E('UPDATE_SNAPSHOTS','/permafrost/snapshots'); PROFILE='/nix/var/nix/profiles/system'; STOP=E('UPDATE_STOP','/run/forgerie-update.stop')
RS=E('FORGERIE_RS','/var/lib/agents/code/sandbox/forgerie-rs'); MTN=E('MOUNTAINOUS','/var/lib/agents/code/github/simonwjackson/mountainous'); HUB='git@github.com:simonwjackson/mountainous.git'
ROOT=['ssh','-F','/dev/null','-o','BatchMode=yes','-o','ConnectTimeout=10','root@fuji']; AKA=['ssh','-F','/dev/null','-o','BatchMode=yes','-o','ConnectTimeout=10','simon@aka']
def say(*a): print(time.strftime('%-I:%M:%S %p',time.localtime()),*a,flush=True)
def run(*a,**k): return subprocess.run(a,capture_output=True,text=True,**k)
def must(*a,**k):
    p=run(*a,**k)
    if p.returncode: sys.exit(f'STOP {" ".join(a)[:120]}: {(p.stderr or p.stdout).strip()[-400:]}')
    return p.stdout.strip()
def user(*a): return run('systemctl','--user','-M',f'{USER}@',*a)
CUT={'edit','write','codemode'}   # a call of these that a restart cuts is not taken up again
def cut(end):
    """The calls of those tools that run now, from the chats' own databases; only chats that wrote something in the last hour."""
    out=[]
    for p in glob.glob(f'{DATA}/sessions/*/state.sqlite'):
        try:
            if time.time()>end: break
            if time.time()-os.stat(p+'-wal').st_mtime>3600: continue
            with sqlite3.connect(f'file:{p}?mode=ro',uri=True,timeout=1) as db:
                for (t,) in db.execute("select record from tasks where status='running' and kind='\"pi.tool\"'").fetchall():
                    i=json.loads(t)['input']; e=db.execute('select record from entries where id=?',(i['assistant'],)).fetchone()
                    out+=[(p.split('/')[-2],n) for n in CUT if e and re.search(r'"id":\s*'+re.escape(json.dumps(i['callId']))+r'\s*,\s*"name":\s*"'+n+'"',e[0])]
        except (OSError,sqlite3.Error,ValueError,KeyError,TypeError): continue   # what cannot be asked holds nothing up
    return out
def gentle():
    end=time.time()+float(E('UPDATE_GENTLE','30')); c=first=cut(end)
    while c and time.time()<end-1:
        time.sleep(1); n=cut(end)
        if time.time()<end: c=n   # a look that ran out of time saw only a part
    if first: say(f'{len(first)} edit, write or codemode calls ran;',f'{len(c)} still do, and the time is up: their agents hear that they were interrupted' if c else 'they are through')
def show(): return dict(l.split('=',1) for l in user('show',UNIT,'-p','MainPID,NRestarts,ActiveState,ExecMainStartTimestampMonotonic').stdout.splitlines() if '=' in l)
def package(path,unit=UNIT,program='forgerie-server'):
    """The package that a system names in its unit: what has to run after the switch to it."""
    m=re.search(rf'^ExecStart=(\S+)/bin/{program}( serve)?\s*$',open(f'{path}/etc/systemd/user/{unit}.service').read(),re.M)
    return m[1] if m else sys.exit(f'STOP {path} names no {program}')
def launcher(path):
    """The launcher of that system runs and answers, or why not. A switch restarts no unit of a user, so an old one would stay."""
    if not os.path.exists(f'{path}/etc/systemd/user/{LAUNCH}.service'): return
    pkg=package(path,LAUNCH,'forgerie-launch')
    def exe():
        try: return os.readlink('/proc/'+(user('show',LAUNCH,'-p','MainPID','--value').stdout.strip() or '0')+'/exe')
        except OSError: return 'none'
    if not exe().startswith(pkg+'/'): p=user('restart',LAUNCH); p.returncode and say('the launcher:',p.stderr.strip()[-200:])
    for _ in range(12):
        x=exe(); ok=x.startswith(pkg+'/')
        if ok and not ask(pkg,'status','--json',program='forgerie-launch').returncode: return
        time.sleep(float(E('UPDATE_LAUNCH_PAUSE','5')))
    return 'the launcher does not answer' if ok else f'another launcher runs: {x}, not {pkg}'
def ask(pkg,*a,program='forgerie-server'):
    """The program itself, as the account that has the token; never as root."""
    uid=run('id','-u',USER).stdout.strip()
    try: return run('timeout','20','runuser','-u',USER,'--','env',f'HOME={HOME}',f'XDG_RUNTIME_DIR=/run/user/{uid}',f'FORGERIE_SERVER=127.0.0.1:{PORT}',f'{pkg}/bin/{program}',*a,cwd='/')
    except OSError as e: return subprocess.CompletedProcess(a,1,'',str(e))
ME='forgerie-update on fuji'
def claim(pkg): return ask(pkg,'claim','server','--for','45m','--as',ME,'--note','a new version of Forgerie goes in')
def release(pkg):
    p=ask(pkg,'release','server','--as',ME); p.returncode and say('the claim `server` was not given back, it ends by itself:',' '.join(p.stderr.split())[:160])
def journal(*a): return run('journalctl','-q','-o','cat','--no-pager',*a).stdout
def pressed():
    try: return any(float(re.search(r'some avg10=\S+ avg60=(\S+)',open('/proc/pressure/'+f).read())[1])>=n for f,n in(('memory',5),('cpu',60)))
    except (OSError,TypeError): return False
NOT_ITS_FAULT='No space left on device|database or disk is full|Disk quota exceeded|Read-only file system|Address already in use|Cannot assign requested address|Cannot allocate memory|Too many open files'
def outside(since):
    m=re.search(NOT_ITS_FAULT,'\n'.join(journal(f'_SYSTEMD_USER_UNIT={UNIT}.service',f'--since=@{int(since)}').splitlines()[-40:]))
    return m[0] if m else 'the kernel ended it for memory' if journal('-k',f'--since=@{int(since)}','-g',r'Killed process \d+ \(\.?forgerie-serv') else None
def answers(pkg,pid,began):
    p=ask(pkg,'ready')
    if p.returncode==2: return ask(pkg,'claims').returncode==0   # a build from before `ready`
    if p.returncode: return False
    l=journal(f'_PID={pid}',f'--since=@{int(began)}','-g','the runner (is ready|ended)')
    return 'the runner is ready' in l and l.count('the runner ended')<3
def healthy(path,stopped):
    """None when the server of that system runs, answers and stays; else (why, whether the build is to blame). `stopped`: the monotonic time at
    which the one before was off. An old process that nobody restarted answers every question well, so who runs is asked first."""
    pkg=package(path); first=clock=since=time.time(); base=0; slow=False; calm=None; told=set()
    while True:
        u=show(); now=time.time(); pid=int(u.get('MainPID') or 0); start=int(u.get('ExecMainStartTimestampMonotonic') or 0)/1e6; began=now-(time.monotonic()-start); slow=slow or pressed(); why=None
        if pid:
            try: exe=os.readlink(f'/proc/{pid}/exe')
            except OSError: exe=''
            if start<stopped: return 'the process from before still runs: nobody restarted it',True
            if exe.startswith(pkg+'/'):
                if calm and calm[0]!=pid: calm=None
                if (calm is None or now-calm[1]>=WATCH) and answers(pkg,pid,began):
                    if show().get('MainPID')==str(pid):
                        if calm: return None
                        calm=(pid,time.time()); say('it is the right build, and it answers; it has to stay now')
                elif calm and now-calm[1]>=WATCH: calm=None; clock=time.time(); say('it stayed, but it did not answer this time; I ask again')
            elif exe.endswith('/.forgerie-server-wrapped') or exe and now-began>15: return f'another build runs: {exe}, not {pkg}',True   # the first moments are the shell that starts it
        else: calm=None
        if int(u.get('NRestarts') or 0)-base>=2: why='it died twice'
        elif calm is None and now-max(clock,began if pid else 0)>(PATIENCE if not slow else max(PATIENCE,600)): why='it did not get ready in time'
        elif now-since>4*max(PATIENCE,600): why='it never stayed'
        if why:
            c=outside(since)
            if not c: return why,True
            if now-first>HOUR: return f'{why}, and not by its own fault: {c}',False
            if c not in told: say(f'{why}, but not by its own fault: {c}. It stays, and I look on'); told.add(c)
            base=int(u.get('NRestarts') or 0); clock=since=now; claim(pkg)
        time.sleep(min(5,WATCH/3))
def writers():
    """Programs that have a chat's or the server's database open for writing. The -wal says nothing: SQLite opens it so for a reader too."""
    out=set()
    for f in glob.glob('/proc/[0-9]*/fd/*'):
        try:
            t=os.readlink(f)
            if t.startswith(DATA+'/') and re.search(r'/(server|state)\.sqlite$',t) and int(re.search(r'flags:\s*(\d+)',open(f.replace('/fd/','/fdinfo/')).read())[1],8)&3: out.add(f.split('/')[2]+' '+open(f'/proc/{f.split("/")[2]}/comm').read().strip())
        except (OSError,TypeError): pass
    return sorted(out)
def off():
    """Stops the server. (the monotonic time, None) when it is off and nobody can write to the databases any more; else (None, why)."""
    p=user('stop',UNIT); u=show()
    if p.returncode: return None,'the stop failed: '+p.stderr.strip()[-200:]
    if u.get('MainPID')!='0' or u.get('ActiveState') not in('inactive','failed'): return None,'the server did not stop'
    w=writers()
    if w: time.sleep(3); w=writers()
    return (None,'this can still write to the databases: '+', '.join(w[:4])) if w else (time.monotonic(),None)
def no_way_back(new,old):
    """Why the build before could not read what the new one writes; None when it can."""
    try:
        n,o=(json.load(open(f'{package(x)}/share/forgerie/formats.json')) for x in(new,old))
        for w in 'server','launcher':
            for k in n.get(w,{}):
                if k not in o.get(w,{}):
                    if n[w][k]['readBy']>1: return f'the build of now does not know its {k} ({w})'   # a first format of something new: the build before leaves it alone
                elif n[w][k]['readBy']>o[w][k]['writes']: return f'the build of now cannot read its {k} ({w})'
    except (OSError,ValueError,KeyError,TypeError): return 'the builds do not say what they can read'
def there(): return os.path.realpath(E('UPDATE_NOW','/run/current-system'))
def system(path):
    """Puts a system in; whether it is in then. An error code alone says little: it also comes when some other unit did not start."""
    for a in([E('UPDATE_SWITCH').split()+[path]] if E('UPDATE_SWITCH') else [['nix-env','-p',PROFILE,'--set',path],[path+'/bin/switch-to-configuration','switch']]):
        try: p=run(*a,timeout=900)
        except (OSError,subprocess.SubprocessError) as e: say('the switch:',str(e)[-300:]); continue
        if p.returncode: say(f'the switch ended with {p.returncode}:',' '.join((p.stderr or p.stdout).split())[-300:])
    return there()==path
def mine(end,pkg):
    held=''
    while (p:=claim(pkg)).returncode:
        if os.path.exists(STOP): return False
        w=(p.stderr or p.stdout).strip()[-200:]
        if p.returncode!=3: say('no claim, and I go on without it, as the deploy scripts do:',w); return True   # a server that is down has to be replaceable too
        if w!=held: say('waits for the claim `server`:',w); held=w
        if time.time()>end: return False
        time.sleep(5)
    return True
def go(new):
    """The exit code."""
    if os.getuid(): sys.exit('as root')
    signal.signal(signal.SIGTERM,lambda *_: sys.exit('stopped; nothing was changed'))
    old=there(); prof=os.path.realpath(PROFILE); pkg=package(old); package(new); say('from',old,'to',new)
    if w:=no_way_back(new,old): say(f'STOP: there would be no way back: {w}. Nothing was changed'); return 1
    try:
        if not mine(time.time()+LIMIT,pkg): say('stopped; nothing was changed' if os.path.exists(STOP) else 'STOP: another one holds the claim `server` for longer than I wait; nothing was changed'); return 1
        gentle()
        for x in(signal.SIGTERM,signal.SIGINT,signal.SIGHUP): signal.signal(x,signal.SIG_IGN)   # from here on it goes to its end
        if os.path.exists(STOP): say('stopped; nothing was changed'); return 1
        if there()!=old or os.path.realpath(PROFILE)!=prof: say(f'STOP: somebody installed another system meanwhile, {there()}; nothing was changed'); return 1
        try: return change(old,new)
        except BaseException as e: return again(f'ALARM: it ended early: {type(e).__name__} {e}')
    finally: release(package(there()))
def again(words,look=True):
    """An early end: the server runs again, with the system that is in, and it is looked at, unless that was just done."""
    user('daemon-reload'); user('reset-failed',UNIT); p=user('start',UNIT)
    if not look: say(words); return 1
    bad=(p.stderr.strip()[-200:],) if p.returncode else healthy(there(),0); say(words,'| the server runs again' if not bad else f'| ALARM: and the server is not good: {bad[0]}'); return 1
def change(old,new):
    snap=f'{SNAP}/before-update.{time.strftime("%Y%m%dT%H%M%S",time.gmtime())}'; t0=time.time(); say('the server stops'); stopped,why=off()
    if why: return again(f'STOP: {why}; nothing was changed')
    p=run('btrfs','subvolume','snapshot','-r',DATA,snap)
    if p.returncode: return again(f'STOP: no snapshot, so nothing was changed: {p.stderr.strip()[-200:]}')
    def on(x):
        if not system(x): return 'the system is not in',True
        user('daemon-reload'); user('reset-failed',UNIT); p=user('start',UNIT)
        if p.returncode: say('the start:',p.stderr.strip()[-200:])
        l=launcher(x); return (l,True) if l else healthy(x,stopped)
    bad=on(new)
    if not bad:
        say(f'GOOD: the new version runs, answers and stays, {time.time()-t0:.0f} s after the stop')
        for s in sorted(glob.glob(f'{SNAP}/before-update.*'))[:-2]: run('btrfs','subvolume','delete',s)
        return 0
    why,blame=bad; hands=f'A person has to look; a copy of the chats from before is {snap}'
    if not blame: return again(f'ALARM: {why}. The new version stays in. {hands}',False)
    if there() not in(new,old): return again(f'ALARM: {why}, and somebody installed another system meanwhile, {there()}; I leave it. {hands}')
    say('NOT GOOD:',why,'- the version before comes back, the chats stay as they are'); stopped,w=off()
    if w: return again(f'ALARM: no way back: {w}. {hands}')
    bad=on(old)
    if bad: return again(f'ALARM: the version before is not good either: {bad[0]}. I stop here. {hands}',there()!=old)
    say('BACK: the version before runs, answers and stays, with all chats as they are'); return 1
def prepare(commit):
    c=must('git','-C',RS,'rev-parse','--verify',commit+'^{commit}'); b=f'forgerie-{c[:8]}'; d=tempfile.mkdtemp(prefix='forgerie-update-'); w=d+'/m'
    if run('git','-C',RS,'merge-base','--is-ancestor',c,'main').returncode: sys.exit('STOP that commit is not on main of forgerie-rs')
    must('git','-C',MTN,'fetch','-q',HUB,'main-candidate'); base=must('git','-C',MTN,'rev-parse','FETCH_HEAD'); must('git','-C',MTN,'worktree','add','-q','--detach',w,base)
    try:
        s=open(w+'/flake.nix').read(); n,k=re.subn(r'(forgerie-rs\.url = ")[^"]*"',rf'\g<1>git+ssh://forgerie@fuji.hummingbird-lake.ts.net{RS}?ref=main&rev={c}"',s)
        if k!=1: sys.exit('STOP flake.nix has no forgerie-rs')
        open(w+'/flake.nix','w').write(n); must('nix','--extra-experimental-features','nix-command flakes','flake','lock',cwd=w)
        if run('git','-C',w,'diff','--quiet').returncode: must('git','-C',w,'-c','user.name=Simon W. Jackson','-c','user.email=simon@simonwjackson.io','commit','-qam',f'fuji: Forgerie at {c[:8]}','--no-verify')
        h=must('git','-C',w,'rev-parse','HEAD'); say('pinned:',h,'on',b); must('git','-C',w,'push','-q','--force',HUB,f'{h}:refs/heads/{b}')
        src=must('nix','--extra-experimental-features','nix-command flakes','eval','--raw','--impure','--expr',f'(builtins.getFlake "git+file://{w}").inputs.forgerie-rs.outPath'); must('nix','--extra-experimental-features','nix-command flakes','copy','--no-check-sigs','--to','ssh-ng://root@aka',src,env={**os.environ,'NIX_SSHOPTS':'-F /dev/null'})
        t0=time.time(); say('builds on aka'); a=subprocess.Popen(['git','-C',w,'archive',h],stdout=subprocess.PIPE)
        p=subprocess.run([*AKA,f'''set -e; d=$(mktemp -d); trap 'rm -rf "$d"' EXIT; tar -xf - -C "$d"; mkdir -p ~/cf1f-kernel; nix-store --realise {src} --add-root ~/cf1f-kernel/forgerie-source-{c[:8]} >/dev/null
          nix build --out-link ~/cf1f-kernel/fuji-{c[:8]} "path:$d#nixosConfigurations.fuji.config.system.build.toplevel" >&2; readlink ~/cf1f-kernel/fuji-{c[:8]}
          NIX_SSHOPTS="-F /dev/null -o BatchMode=yes" nix copy --no-check-sigs --to ssh-ng://root@fuji "$(readlink ~/cf1f-kernel/fuji-{c[:8]})" >&2'''],stdin=a.stdout,capture_output=True,text=True)
        if p.returncode: sys.exit('STOP the build: '+'\n'.join(p.stderr.splitlines()[-14:]))
        new=p.stdout.strip().splitlines()[-1]; w=no_way_back(new,there()); w and say(f'NO WAY BACK with this one: {w}. `go` will refuse it'); say(f'built and here, {time.time()-t0:.0f} s: {new}')
        print(must(*ROOT,f'nix store diff-closures /run/current-system {new} 2>/dev/null | head -20; {new}/bin/switch-to-configuration dry-activate 2>&1 | grep -E "would (stop|restart|start)" || true')); print(f'\nNothing is restarted yet. After a second agent read {h}: forgerie-update go {new}\nLand {h} on main-candidate when it runs.'); return new
    finally: run('git','-C',MTN,'worktree','remove','--force',w); shutil.rmtree(d,ignore_errors=True)
def start(new):
    if not re.fullmatch(r'/nix/store/[a-z0-9]{32}-nixos-system-fuji-[0-9A-Za-z.]+',new): sys.exit('not a system of fuji: '+new)
    me=sys.argv[0] if sys.argv[0].startswith('/nix/store') else os.path.realpath(__file__)
    print(must(*ROOT,f'systemctl is-active -q forgerie-update && {{ echo "one waits already" >&2; exit 1; }}; systemctl reset-failed forgerie-update 2>/dev/null; rm -f {STOP}; systemd-run --quiet --unit=forgerie-update -p KillMode=mixed -p TimeoutStopSec=900 -p "ExecStopPost=/run/current-system/sw/bin/systemctl --user -M {USER}@ start {UNIT}" -E TZ=America/Denver -E PATH=/run/current-system/sw/bin python3 {me} run {new}') or 'It is at it now. Your turn is cut and goes on by itself; then `forgerie-update status` says how it went.')
if __name__=='__main__':
    a=sys.argv[1:]
    if len(a)==2 and a[0]=='run': sys.exit(go(a[1]))
    elif len(a)==2 and a[0]=='go': start(a[1])
    elif a==['status']: print(must(*ROOT,'systemctl is-active forgerie-update || true; journalctl -u forgerie-update -o cat --no-pager -n 12; readlink -f /run/current-system'))
    elif a==['stop']: print(must(*ROOT,f'systemctl is-active -q forgerie-update || {{ echo "nothing waits" >&2; exit 1; }}; touch {STOP}; for i in $(seq 40); do systemctl is-active -q forgerie-update || break; sleep 1; done; journalctl -u forgerie-update -o cat --no-pager -n 2'))
    elif len(a) in(1,2) and re.fullmatch(r'[0-9a-f]{7,40}|main',a[0]) and a[1:] in([],['--go']):
        n=prepare(a[0]); a[1:] and start(n)
    else: sys.exit(__doc__)
