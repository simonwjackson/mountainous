#!/usr/bin/env python3
"""A new version of Forgerie on this machine, by one command.

  forgerie-update COMMIT        pins that commit of forgerie-rs in mountainous (a branch of its own), builds the ARM packages and the system on
                                aka, and brings the system here. Restarts nothing.
  forgerie-update COMMIT --go   the same, and then `go`. Tell Simon before.
  forgerie-update go SYSTEM     a unit of the system's own does it at once: server off, a snapshot of the chats, the new system, server on.
                                The launcher is restarted too when it is another one; what it runs goes on.
                                Good is only: the processes that run are the new build, they answer, and the server stays for 2 min
                                (docs/design/server-health-check.md of forgerie-rs). If not, the system before comes back, checked the same way.
                                A system that changes Tailscale, sshd or the network has to have the Forgerie that runs. After it, other machines
                                have to answer over the tailnet, and one of them has to get in here; when none does, the system before comes back.
                                Both systems are kept on aka first (~/fuji-systems), for the day when fuji is lost.
                                It holds the claim `server` meanwhile; while another one holds it, it waits, 30 min at most.
  forgerie-update status        where it is, or how it ended
  forgerie-update stop          while it still waits for the claim: it does nothing then
  forgerie-update finish        goes on with an update that was cut. The machine does it by itself (forgerie-update-finish.service): at every
                                start, and when `go` was killed. It checks the new system, and goes back if needed.

How much to try before `go` (Simon, 2026-12-30): new work must only build and start. So: the system is built, its server starts once on a copy
of the store, and the dry run names nothing unexpected. The long trial, there and back on all chats with `forgerie-install long SYSTEM`, only when something could
be lost for good: when crates/back/formats.json or the server's store code (crates/server/src/store*, without its tests) is another one.
_tests/update-trial.sh is something else: it tries this program, on a made-up store.

It waits for no quiet moment (docs/adr/0018 of forgerie-rs): a cut turn goes on by itself, a bash call and a process run on beside the server, a cut
model call is asked again. Only a cut edit, write or codemode call comes back to its agent as interrupted, so it looks up to 30 s for a moment without one.

Chats are never put back: the way back changes the program only, so what somebody sent to the new version stays. So the version before has to be able to
read what the new one writes (share/forgerie/formats.json of both). If not, it says so and does not begin. The snapshot is a copy for a person's hands.
However it ends, the server is started again. One exception: the machine shuts down. Then it starts nothing more and ends at once; from, to
and the snapshot are on the disk since before the server stopped (STATE), and `finish` goes on after the start.

The agent that calls `go` does not wait for it: its own turn is cut too, and goes on. The result is in the journal of forgerie-update.
"""
import glob,json,os,re,shutil,signal,sqlite3,subprocess,sys,tempfile,time
E=os.environ.get; DATA=E('UPDATE_DATA','/var/lib/forgerie'); UNIT=E('UPDATE_UNIT','forgerie-rs-server'); LAUNCH=E('UPDATE_LAUNCH','forgerie-launch'); PORT=int(E('UPDATE_PORT','4410')); USER='forgerie'
HOME=E('UPDATE_HOME','/var/lib/agents'); WATCH=float(E('UPDATE_WATCH','120')); PATIENCE=float(E('UPDATE_PATIENCE','180')); HOUR=float(E('UPDATE_HOUR','3600')); LIMIT=float(E('UPDATE_LIMIT','1800')); SNAP=E('UPDATE_SNAPSHOTS','/permafrost/snapshots'); PROFILE='/nix/var/nix/profiles/system'; STOP=E('UPDATE_STOP','/run/forgerie-update.stop')
INSTALL='/run/current-system/sw/bin/forgerie-install'
NEAR=E('UPDATE_NEAR','aka yari').split(); REACH=float(E('UPDATE_REACH','240')); SILENT=float(E('UPDATE_SILENT','90'))
STATE=E('UPDATE_STATE',os.path.dirname(SNAP)+'/state/forgerie-update.json')   # / is in memory on fuji; this is on the disk
RS=E('FORGERIE_RS','/var/lib/agents/code/sandbox/forgerie-rs'); MTN=E('MOUNTAINOUS','/var/lib/agents/code/github/simonwjackson/mountainous'); HUB='git@github.com:simonwjackson/mountainous.git'
ROOT=['ssh','-F','/dev/null','-o','BatchMode=yes','-o','ConnectTimeout=10','root@fuji']; AKA=['ssh','-F','/dev/null','-o','BatchMode=yes','-o','ConnectTimeout=10','simon@aka']
def say(*a): print(time.strftime('%-I:%M:%S %p',time.localtime()),*a,flush=True)
def run(*a,**k): return subprocess.run(a,capture_output=True,text=True,**k)
def must(*a,**k):
    p=run(*a,**k)
    if p.returncode: sys.exit(f'STOP {" ".join(a)[:120]}: {(p.stderr or p.stdout).strip()[-400:]}')
    return p.stdout.strip()
def user(*a): return run('systemctl','--user','-M',f'{USER}@',*a)
def keep(**k):
    """What `finish` needs, on the disk for good before this returns."""
    d=os.path.dirname(STATE); os.makedirs(d,exist_ok=True)
    with open(STATE+'.new','w') as f: json.dump(k,f); f.flush(); os.fsync(f.fileno())
    os.replace(STATE+'.new',STATE); fd=os.open(d,os.O_RDONLY); os.fsync(fd); os.close(fd)
def note(**k):
    try: keep(**k)
    except OSError as e: say('not written down, and I go on:',e)   # the one before is still there: at worst `finish` checks the new version once more
def kept():
    try: return json.load(open(STATE))
    except FileNotFoundError: return None
def forget():
    if os.path.exists(STATE): os.remove(STATE)
class Leave(BaseException): """The machine shuts down: start nothing more, and end."""
LEFT=[]; SWITCHING=[]
def stopping():
    try: return run('systemctl','is-system-running',timeout=5).stdout.strip()=='stopping'
    except (OSError,subprocess.SubprocessError): return False
def term(*_):
    """On SIGTERM, and every 5 s after it: a stop by hand changes nothing, but the machine can shut down later, and no second SIGTERM comes.
    A switch that runs gets 60 s to end by itself: it may be writing the boot files."""
    if LEFT or stopping():
        LEFT or LEFT.append(time.monotonic())
        if not SWITCHING or time.monotonic()-LEFT[0]>60: signal.setitimer(signal.ITIMER_REAL,0); raise Leave
    signal.setitimer(signal.ITIMER_REAL,1 if LEFT else 5)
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
MUTE='the launcher does not answer'
def launcher(path,looks=12):
    """The launcher of that system runs and answers, or why not. A switch restarts a unit of a user only when its text changed, so an old one could stay."""
    if not os.path.exists(f'{path}/etc/systemd/user/{LAUNCH}.service'): return
    pkg=package(path,LAUNCH,'forgerie-launch')
    def exe():
        try: return os.readlink('/proc/'+(user('show',LAUNCH,'-p','MainPID','--value').stdout.strip() or '0')+'/exe')
        except OSError: return 'none'
    if not exe().startswith(pkg+'/'): p=user('restart',LAUNCH); p.returncode and say('the launcher:',p.stderr.strip()[-200:])
    for _ in range(looks):
        x=exe(); ok=x.startswith(pkg+'/')
        if ok and not ask(pkg,'status','--json',program='forgerie-launch').returncode: return
        time.sleep(float(E('UPDATE_LAUNCH_PAUSE','5')))
    return MUTE if ok else f'another launcher runs: {x}, not {pkg}'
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
def healthy(path,stopped,base=0):
    """None when the server of that system runs, answers and stays; else (why, whether the build is to blame). `stopped`: the monotonic time at
    which the one before was off; `base`: its restarts that do not count. An old process that nobody restarted answers every question well, so who runs is asked first."""
    pkg=package(path); first=clock=since=time.time(); slow=False; calm=None; told=set()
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
NET=['tailscale*.service','sshd.service','sshd@.service','sshd.socket','systemd-networkd.service','systemd-resolved.service','NetworkManager.service','dhcpcd.service','firewall.service','nftables.service','network-setup.service','network-addresses-*.service']
def of_the_network(old,new):
    """What of the way into this machine is another one in the new system."""
    def text(x):
        out={}
        for what in ['systemd/system/'+n for n in NET]+['ssh/sshd_config','systemd/network/*','systemd/resolved.conf']:
            for f in glob.glob(f'{x}/etc/{what}')+glob.glob(f'{x}/etc/{what}.d/*'):
                if os.path.isfile(f): out[f[len(x)+5:]]=open(f,errors='replace').read()
        return out
    a,b=text(old),text(new)
    return sorted({re.sub(r'\.d/.*','',f).split('/')[-1] for f in a.keys()|b.keys() if a.get(f)!=b.get(f)})
def near():
    """The address of this machine in the tailnet, and the other machines that answer now, by address: names may be gone after the switch."""
    me=(run('tailscale','ip','-4').stdout.split() or [''])[0] if shutil.which('tailscale') else ''
    all={n:(run('getent','ahostsv4',n).stdout.split() or [''])[0] for n in NEAR}
    net={'me':me,'others':{n:a for n,a in all.items() if a and pings(a)}}
    return {**net,'inside':gets_in(net) is True}   # who could look from outside before has to be able to after it, too
def pings(at): return not run('ping','-c','1','-W','4',at).returncode
def gets_in(net):
    """Whether one of them gets to the server's port and to sshd here. None: nobody could be asked."""
    said=None
    for at in net['others'].values() if net['me'] else ():
        c=f"for p in {PORT} 22; do timeout 5 bash -c \"exec 3<>/dev/tcp/{net['me']}/$p\" 2>/dev/null || exit 7; done"
        try: p=run('runuser','-u',USER,'--','env','HOME='+HOME,'ssh','-F','/dev/null','-o','BatchMode=yes','-o','ConnectTimeout=5','-o','StrictHostKeyChecking=accept-new','simon@'+at,c,timeout=25,stdin=subprocess.DEVNULL)
        except subprocess.TimeoutExpired: continue
        if p.returncode==0: return True
        if p.returncode==7: said=False
    return said
def cut_off(net):
    """None when others are there for `REACH` seconds and get in; else why not. The server's own port says nothing about this: it answers on a machine that nobody reaches."""
    if not net: return
    first=last=time.time(); said=False
    while True:
        out=any(pings(a) for a in net['others'].values()); inside=gets_in(net) if out else None; now=time.time()
        if out and (inside or inside is None and not net.get('inside')):
            last=now
            if not said: say('others answer over the tailnet'+(', and get in here' if inside else ', but none could say whether it gets in here')+'; that has to stay'); said=True
            if now-first>=REACH: return
        elif now-last>=SILENT: return 'no other machine answers over the tailnet' if not out else 'other machines answer, but none of them gets in here' if inside is False else 'other machines answer, but none can say any more whether it gets in here'
        time.sleep(5)
def of_the_account(old,new):
    """What a switch does to the account's own units that run. It restarts each one that changed, and its dry run does not name them (2026-12-29)."""
    def text(path,unit):
        d=f'{path}/etc/systemd/user/'; names={unit,re.sub(r'@.*(\.\w+)$',r'@\1',unit)}
        return ''.join(open(f).read() for n in sorted(names) for f in [d+n,*sorted(glob.glob(glob.escape(d+n)+'.d/*'))] if os.path.exists(f))
    p=user('list-units','--state=active,activating','--plain','--no-legend','--full'); out=[]
    if p.returncode: return ['I could not ask which units of the account run: look yourself what the switch restarts']
    for u in sorted(l.split()[0] for l in p.stdout.splitlines() if l.strip()):
        if u.endswith(('.slice','.path','.target','.scope','.device')): continue
        a,b=text(old,u),text(new,u)
        if not a or a==b: continue
        no=lambda k: re.search(rf'^{k}=(false|no|0)$',b,re.M)
        if not b: out.append(f'would stop the unit of the account: {u}')
        elif re.search(r'^X-ReloadIfChanged=(true|yes|1)$',b,re.M): out.append(f'would reload the unit of the account: {u}')
        elif not no('X-RestartIfChanged'): out.append(f'would restart the unit of the account: {u}')
    return out
def there(): return os.path.realpath(E('UPDATE_NOW','/run/current-system'))
def system(path):
    """Puts a system in; whether it is in then. An error code alone says little: it also comes when some other unit did not start."""
    for a in([E('UPDATE_SWITCH').split()+[path]] if E('UPDATE_SWITCH') else [['nix-env','-p',PROFILE,'--set',path],[path+'/bin/switch-to-configuration','switch']]):
        SWITCHING.append(1)
        try: p=run(*a,timeout=900)
        except (OSError,subprocess.SubprocessError) as e: say('the switch:',str(e)[-300:]); continue
        finally: SWITCHING.clear()
        if LEFT: signal.setitimer(signal.ITIMER_REAL,0); raise Leave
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
    if kept(): say('STOP: an update from before is not finished: `forgerie-update finish`. Nothing was changed'); return 1
    if w:=no_way_back(new,old): say(f'STOP: there would be no way back: {w}. Nothing was changed'); return 1
    net=None
    if parts:=of_the_network(old,new):
        if package(new)!=pkg: say(f'STOP: it changes the way into this machine ({", ".join(parts)}) and Forgerie too. Each needs a switch of its own: after going back an older server would have newer chats. Nothing was changed'); return 1
        net=near()
        if not net['others']: say(f'STOP: it changes the way into this machine ({", ".join(parts)}), and none of {", ".join(NEAR)} answers now, so I could not tell whether it still can be reached. Nothing was changed'); return 1
        say('it changes the way into this machine:',', '.join(parts)+'. These answer now:',', '.join(net['others'])+('; they get in here' if net['inside'] else '; none could say whether it gets in here'))
    on_the_way=False
    try:
        if not mine(time.time()+LIMIT,pkg): say('stopped; nothing was changed' if os.path.exists(STOP) else 'STOP: another one holds the claim `server` for longer than I wait; nothing was changed'); return 1
        gentle()
        if os.path.exists(STOP): say('stopped; nothing was changed'); return 1
        if there()!=old or os.path.realpath(PROFILE)!=prof: say(f'STOP: somebody installed another system meanwhile, {there()}; nothing was changed'); return 1
        on_the_way=True
    finally: on_the_way or release(pkg)
    return to_the_end(lambda: change(old,new,net))
def to_the_end(what):
    """From here on only the machine's own shutdown stops it, and then what `finish` needs stays on the disk."""
    for x in(signal.SIGINT,signal.SIGHUP): signal.signal(x,signal.SIG_IGN)
    for x in(signal.SIGTERM,signal.SIGALRM): signal.signal(x,term)
    try:
        try: code=what()
        except Leave: raise
        except BaseException as e: code=again(f'ALARM: it ended early: {type(e).__name__} {e}')
        release(package(there())); forget(); return code
    except Leave: signal.signal(signal.SIGTERM,signal.SIG_IGN); say('the machine shuts down: I start nothing more. After the start forgerie-update-finish goes on'); return 1
def finish():
    """An update that was cut, by a restart of the machine or a kill: goes on from what is on the disk. The exit code."""
    if os.getuid(): sys.exit('as root')
    s=kept()
    if not s: say('nothing to finish'); return 0
    old,new,snap=s['old'],s['new'],s['snap']; now=there(); hands=f'A person has to look; a copy of the chats from before is {snap}'
    say(f'an update was cut, from {old} to {new}'+(', on its way back' if s['back'] else '')+f'; {now} is in')
    def rest():
        for _ in range(60):   # after a start of the machine, the account's services come a little later
            if 'MainPID' in show(): break
            time.sleep(1)
        if now not in(old,new): return again(f'ALARM: somebody installed another system meanwhile, {now}; I leave it. {hands}')
        if s['tries']>=3: return again(f'ALARM: it was cut {s["tries"]+1} times; I stop here. {hands}')
        note(**{**s,'tries':s['tries']+1}); claim(package(now))
        if now==new and s['back']: return back(old,new,snap,'it was on its way back when it was cut')
        if now==new: return judge(old,new,snap,on(new,0) or lost(s.get('net')),'after it was cut')
        if bad:=on(old,0): return again(f'ALARM: the version before is not good either: {bad[0]}. I stop here. {hands}',False)
        say('BACK: the update was cut; the version before runs, answers and stays, with all chats as they are'+also()); return 1
    code=to_the_end(rest)
    if LEFT and (k:=kept()): note(**{**k,'tries':s['tries']})   # a shutdown does not count as a try
    return code
def again(words,look=True):
    """An early end: the server runs again, with the system that is in, and it is looked at, unless that was just done."""
    user('daemon-reload'); user('reset-failed',UNIT); p=user('start',UNIT)
    if not look: say(words); return 1
    bad=(p.stderr.strip()[-200:],) if p.returncode else healthy(there(),0); say(words,'| the server runs again' if not bad else f'| ALARM: and the server is not good: {bad[0]}'); return 1
def on(x,stopped):
    """That system in, and its server on: None when it is good, else as `healthy`. `stopped`: 0 when nobody stopped the server before."""
    ALSO.clear()
    if not system(x): return 'the system is not in',True
    user('daemon-reload'); user('reset-failed',UNIT); p=user('start',UNIT)
    if p.returncode: say('the start:',p.stderr.strip()[-200:])
    base=0 if stopped else int(show().get('NRestarts') or 0); l=launcher(x)
    if l and l!=MUTE: return l,True
    if bad:=healthy(x,stopped,base): return bad
    if l and (l:=launcher(x,1)): ALSO.append(l)   # no reason to take a good server back, and the version before may have the same trouble
ALSO=[]
def also(): return f'. BUT {ALSO[0]}, so no build can start: a person has to look' if ALSO else ''
def change(old,new,net=None):
    snap=f'{SNAP}/before-update.{time.strftime("%Y%m%dT%H%M%S",time.gmtime())}'; t0=time.time()
    try: keep(old=old,new=new,snap=snap,back=False,tries=0,net=net)
    except OSError as e: say(f'STOP: I cannot write down what a restart of the machine would need: {e}; nothing was changed'); return 1
    say('the server stops'); stopped,why=off()
    if why: return again(f'STOP: {why}; nothing was changed')
    p=run('btrfs','subvolume','snapshot','-r',DATA,snap)
    if p.returncode: return again(f'STOP: no snapshot, so nothing was changed: {p.stderr.strip()[-200:]}')
    bad=on(new,stopped) or lost(net); return judge(old,new,snap,bad,f'{time.time()-t0:.0f} s after the stop')
def lost(net): return (w,True) if (w:=cut_off(net)) else None
def told(word,path):
    """forgerie-install has to know what is to run, and what went back."""
    try: run('runuser','-u',USER,'--','env','HOME='+HOME,INSTALL,word,path,timeout=60)
    except (OSError,subprocess.SubprocessError): pass
def judge(old,new,snap,bad,when):
    if not bad:
        say(f'GOOD: the new version runs, answers and stays, {when}{also()}')
        told('ran',new)
        for s in sorted(glob.glob(f'{SNAP}/before-update.*'))[:-2]: run('btrfs','subvolume','delete',s)
        return 0
    why,blame=bad; hands=f'A person has to look; a copy of the chats from before is {snap}'
    if not blame: return again(f'ALARM: {why}. The new version stays in. {hands}',False)
    if there() not in(new,old): return again(f'ALARM: {why}, and somebody installed another system meanwhile, {there()}; I leave it. {hands}')
    return back(old,new,snap,why)
def back(old,new,snap,why):
    hands=f'A person has to look; a copy of the chats from before is {snap}'
    say('NOT GOOD:',why,'- the version before comes back, the chats stay as they are')
    net=(kept() or {}).get('net'); note(old=old,new=new,snap=snap,back=True,tries=(kept() or {}).get('tries',0),net=net)
    stopped,w=off()
    if w: return again(f'ALARM: no way back: {w}. {hands}')
    bad=on(old,stopped); told('fell',new)
    if bad: return again(f'ALARM: the version before is not good either: {bad[0]}. I stop here. {hands}',there()!=old)
    if w:=cut_off(net): say(f'ALARM: the version before is in and its server is good, but {w}. A person has to look, from outside'); return 1
    say('BACK: the version before runs, answers and stays, with all chats as they are'+also()); return 1
def after():
    """The unit's last step, however the script ended. While the machine shuts down: nothing."""
    if stopping(): return
    user('start',UNIT)
    if os.path.exists(STATE): run('systemctl','start','--no-block','forgerie-update-finish')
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
        new=p.stdout.strip().splitlines()[-1]; w=no_way_back(new,there()); w and say(f'NO WAY BACK with this one: {w}. `go` will refuse it'); say(f'built and here, {time.time()-t0:.0f} s: {new}'); os.path.exists(INSTALL) and run(INSTALL,'built',new,h,c)
        print(must(*ROOT,f'nix store diff-closures /run/current-system {new} 2>/dev/null | head -20; {new}/bin/switch-to-configuration dry-activate 2>&1 | grep -E "would (stop|restart|start)" || true')); print(*of_the_account(there(),new),sep='\n'); print(f'\nNothing is restarted yet. After a second agent read {h}: forgerie-update go {new}\nLand {h} on main-candidate when it runs.'); return new
    finally: run('git','-C',MTN,'worktree','remove','--force',w); shutil.rmtree(d,ignore_errors=True)
def unit(*a):
    """The words that begin it in a unit of the system's own, which no switch knows and so none stops."""
    py=f'/run/current-system/sw/bin/python3 {os.path.realpath(__file__)}'   # this file, whoever imported it (forgerie-install does)
    return f'systemctl reset-failed forgerie-update 2>/dev/null; rm -f {STOP}; systemd-run --quiet --unit=forgerie-update -p KillMode=mixed -p TimeoutStopSec=900 -p "ExecStopPost={py} after" -E TZ=America/Denver -E TZDIR=/etc/zoneinfo -E PATH=/run/current-system/sw/bin {py} run {" ".join(a)}'
def protect(new,old):
    """A lost fuji is set up again from aka: there the new system and the one before are kept from a clean-up. It never holds an update up."""
    for name,path in(('before',old),('new',new)):
        try:
          p=run('nix','--extra-experimental-features','nix-command','copy','--no-check-sigs','--to','ssh-ng://root@aka',path,timeout=float(E('UPDATE_KEEP','120')),env={**os.environ,'NIX_SSHOPTS':'-F /dev/null -o BatchMode=yes -o ConnectTimeout=10'})
          p=p if p.returncode else run(*AKA,f'mkdir -p ~/fuji-systems && nix-store --realise {path} --add-root ~/fuji-systems/{name} >/dev/null && [ "$(readlink ~/fuji-systems/{name})" = {path} ]',timeout=30)
        except (OSError,subprocess.SubprocessError) as e: say(f'NOT KEPT ON AKA, {name} {path}: {str(e)[-200:]}. The update goes on'); continue
        say(f'{name}: kept on aka' if not p.returncode else f'NOT KEPT ON AKA, {name} {path}: {p.stderr.strip()[-200:]}. The update goes on')
def start(new):
    if not re.fullmatch(r'/nix/store/[a-z0-9]{32}-nixos-system-fuji-[0-9A-Za-z.]+',new): sys.exit('not a system of fuji: '+new)
    protect(new,there())
    print(must(*ROOT,'systemctl is-active -q forgerie-update && { echo "one waits already" >&2; exit 1; }; '+unit(new)) or 'It is at it now. Your turn is cut and goes on by itself; then `forgerie-update status` says how it went.')
def start_finish():
    """By the machine itself as root, or by an agent. While an update runs there is nothing to finish; one that just ended is waited for."""
    print(must(*(ROOT if os.getuid() else ['/bin/sh','-c']),'for i in $(seq 90); do case $(systemctl show forgerie-update -p ActiveState --value) in active|activating) echo "one is at it"; exit 0;; deactivating) sleep 1;; *) break;; esac; done; '+unit('finish')))
if __name__=='__main__':
    a=sys.argv[1:]
    if a==['run','finish']: sys.exit(finish())
    elif len(a)==2 and a[0]=='run': sys.exit(go(a[1]))
    elif a==['after']: after()
    elif a==['finish']: start_finish()
    elif len(a)==2 and a[0]=='go': start(a[1])
    elif a==['status']: print(must(*ROOT,'systemctl is-active forgerie-update || true; journalctl -u forgerie-update -o cat --no-pager -n 12; readlink -f /run/current-system'))
    elif a==['stop']: print(must(*ROOT,f'systemctl is-active -q forgerie-update || {{ echo "nothing waits" >&2; exit 1; }}; touch {STOP}; for i in $(seq 40); do systemctl is-active -q forgerie-update || break; sleep 1; done; journalctl -u forgerie-update -o cat --no-pager -n 2'))
    elif len(a) in(1,2) and re.fullmatch(r'[0-9a-f]{7,40}|main',a[0]) and a[1:] in([],['--go']):
        n=prepare(a[0]); a[1:] and start(n)
    else: sys.exit(__doc__)
