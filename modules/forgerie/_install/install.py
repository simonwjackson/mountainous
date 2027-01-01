#!/usr/bin/env python3
"""fuji puts new versions of Forgerie in by itself. A timer calls `turn` every five minutes, as the account of Forgerie.

  forgerie-install status      on or off, what runs, what waits, how the last one ended
  forgerie-install off [WHY]   at once: nothing new begins, and an update that still waits for its claim stops. One that already restarts the
                               server goes to its end: to break it off there would be worse
  forgerie-install on
  forgerie-install built SYSTEM MOUNTAINOUS FORGERIE   before a switch by hand: what that system is built from. When forgerie-update then says GOOD, it is
                               written down as the one that is to run. `forgerie-update COMMIT` does this by itself
  forgerie-install long SYSTEM  the long trial of a system that `built` knows: what runs and the new one take turns
                               on a snapshot of all chats; each writes, and has to find all words of the other. When it was good, it is written down with its log, and counts for each later commit that is short from it
  forgerie-install base SYSTEM MOUNTAINOUS FORGERIE    the same after the switch. While another system runs than was written down last, nothing goes
                               in, and it says so once: whoever put it in had a reason. Both look whether the system really comes from those commits
  forgerie-install turn [--look]   what the timer does; --look: up to the restart, and not further

One turn: the newest commit that passed its landing check (`forgerie-server checked`), if it is newer than what runs. Only Forgerie changes: the
commit of mountainous that runs, with a new pin, never what else waits on main-candidate. `forgerie-back trial` says whether a short trial is
enough; "long", an error or no answer puts nothing in and is written down. Then: the build on aka, one start on a copy of the store, the dry run
with the account's own units, which may name nothing but Forgerie and D-Bus. It waits for the claims (not for landings), copies
server.sqlite, and leaves the rest to forgerie-update, with its way back. After a version that went back it switches itself off, and that version is
never tried again. After a build or a start that failed it waits an hour, or for another commit. At most one restart an
hour, whoever made the last one, and none from 2:50 to 4:15 AM, when the nightly copy runs.

To go back by hand: `forgerie-install off`, `forgerie-update go OLD-SYSTEM`, then a commit on main-candidate that pins the older Forgerie again (else the
next build of fuji from there brings the newer one back), and `forgerie-install built` before the switch, or `base` after it, with the old system: the version that ran last is then never put in
by itself. `forgerie-install on` when a later one is wanted.
While a version from before store step 53 runs, what he writes in a draft is in the draft alone: an agent that writes over it takes it away unseen.

What happens is one JSON line each in events.jsonl beside the state: at, kind (installed, long, tried, by-hand, error, went-back), from, to, changes, words. Never a
message in a chat: it would stand there as if Simon had written it, and agents take his words for permission. INSTALL_TELL, if set, is a command that
gets the same line on its standard input. An error and a version that went back also go to Simon's phone: the chats may be what is broken.
"""
import fcntl,json,os,re,sqlite3,subprocess,sys,time
import update as U
E=os.environ.get; HERE=os.path.dirname(os.path.abspath(__file__)); S=E('INSTALL_STATE','/permafrost/state/forgerie-install'); KEEP=E('INSTALL_KEEP','/permafrost/keep')
TELL=E('INSTALL_TELL',''); RS=U.RS; MTN=U.MTN; HUB=U.HUB; ROOTS='/nix/var/nix/gcroots/fuji-kept'; HOUR=3600; CLAIMS=['device:fuji','vault-votes']; ME='forgerie-install'
NIX=['nix','--extra-experimental-features','nix-command flakes']; SSH={**os.environ,'NIX_SSHOPTS':'-F /dev/null -o BatchMode=yes'}
MAY={'would reload the following units: dbus-broker.service','would reload the unit of the account: dbus-broker.service','would restart the unit of the account: forgerie-launch.service','would restart the unit of the account: forgerie-rs-server.service',
 # This one's own unit names its programs, and it goes on through the switch that it begins.
 'would NOT restart the following changed units: forgerie-install.service','would NOT stop the following changed units: forgerie-install.service'}
say=U.say
if os.getuid(): U.user=lambda *a: run('systemctl','--user',*a)   # as the account itself
class Stop(Exception): pass            # nothing goes in now; a later turn may
class Trouble(Exception): pass         # nothing goes in, and somebody has to know. (key, words): each key is told once
def run(*a,**k): return subprocess.run(a,capture_output=True,text=True,stdin=subprocess.DEVNULL,**k)
def must(*a,**k):
    p=run(*a,**k)
    if p.returncode: raise Trouble(f'step:{a[0]} {a[1] if len(a)>1 else ""}',f'`{" ".join(a)[:160]}` ended with {p.returncode}: {(p.stderr or p.stdout).strip()[-400:]}')
    return p.stdout.strip()
def read(name,other):
    try: return json.load(open(f'{S}/{name}.json'))
    except FileNotFoundError: return other
def write(name,what): t=f'{S}/{name}.json.new'; json.dump(what,open(t,'w'),indent=1); os.replace(t,f'{S}/{name}.json')
def is_off(): return os.path.exists(S+'/off')
def server(*a): return run(U.package(U.there())+'/bin/forgerie-server',*a,env={**os.environ,'FORGERIE_SERVER':f'127.0.0.1:{U.PORT}','FORGERIE_DATA_DIR':U.DATA},timeout=60)
def night(): return '02:30'<=time.strftime('%H:%M')<'04:15'   # a turn takes up to 20 minutes, so none begins shortly before 2:50 either
def git(*a,at=RS): return must('git','-C',at,*a)
def within(a,b): return not run('git','-C',RS,'merge-base','--is-ancestor',a,b).returncode
def since_start():
    m=int(U.show().get('ExecMainStartTimestampMonotonic') or 0)/1e6; return time.monotonic()-m if m else 0
def asked(what):
    """Yes or no from root. No answer is neither."""
    p=run(*U.ROOT,what)
    if p.returncode not in(0,1): raise Stop(f'root does not answer: {p.stderr.strip()[-200:]}')
    return p.returncode==0
def busy(): return asked(f'systemctl is-active -q forgerie-update || [ -e {U.STATE} ]')
def began(at): return asked(f"journalctl -u forgerie-update -o cat --no-pager --since=@{at} | grep -qE 'the server stops|an update was cut'")   # the second: a power cut can take the last lines away
def trial(a,b):
    """(0 for a short trial, 3 or 4 for a long one; why)."""
    if a==b: return 0,'the same commit'
    p=run('forgerie-back','trial','--from',a,'--to',b,'--repo',RS,timeout=120); why=(p.stdout or p.stderr).strip()[-300:]
    if p.returncode not in(0,3,4): raise Trouble('trial:'+b,f'`forgerie-back trial` for {b[:9]} ended with {p.returncode}, so it is taken as long and not put in: {why}')
    return p.returncode,why
def long_tried(runs,c):
    """The commit whose long trial by hand counts for c: it was tried from what runs, or from one that is short of it, there and back; and c is short from it."""
    t=read('tried',{})
    if t and within(t['from'],runs) and within(runs,t['to']) and within(t['to'],c) and not trial(t['from'],runs)[0] and not trial(t['to'],c)[0]: return t['to']
def wanted():
    """(what runs, its commits, the commit to put in, why a short trial is enough), or Stop."""
    now=U.there(); base=read('base',{})
    if base.get('system')!=now: raise Trouble('by-hand:'+now,f'Another system runs than the one written down last ({base.get("system","none")}): {now}. Nothing goes in by itself until somebody says which commits it is built from: `forgerie-install base SYSTEM MOUNTAINOUS FORGERIE`.')
    if (d:=U.declared(now)) and d['server']!=U.linked()['server']: raise Trouble('by-hand:'+U.linked()['server'],f'Another Forgerie runs than the system was made for: {U.linked()["server"]}. Nothing goes in by itself until a system that names it is in.')
    p=server('checked',RS)
    if p.returncode==3: raise Stop('no commit has passed its landing check since that is written down')
    if p.returncode: raise Trouble('checked',f'`forgerie-server checked` ended with {p.returncode}: {p.stderr.strip()[-300:]}')
    c=p.stdout.split()[0]; NOW.update({'from':base['forgerie'],'to':c})
    if not re.fullmatch('[0-9a-f]{40}',c): raise Trouble('checked',f'`forgerie-server checked` said {p.stdout[:100]!r}')
    if within(c,base['forgerie']): raise Stop('what runs is as new as the last commit that passed')
    if not within(base['forgerie'],c): raise Trouble('line:'+base['forgerie'],f'{base["forgerie"][:9]} runs, and it is not on the way to {c[:9]}, the last commit that passed.')
    if c in read('back',{}): raise Stop(f'{c[:9]} went back before: {read("back",{})[c]}')
    f=read('failed',{})
    if f.get('commit')==c and time.time()-f['at']<HOUR: raise Stop(f'{c[:9]} failed {(time.time()-f["at"])/60:.0f} min ago; again after an hour, or with another commit')
    code,why=trial(base['forgerie'],c)
    if code and (t:=long_tried(base['forgerie'],c)): code,why=0,f'short since {t[:9]}, whose long trial was good'
    if code: raise Trouble('long:'+base['forgerie'],f'{c[:9]} is not put in by itself: {why or "forgerie-back gave no answer"}. It needs the long trial, by hand, `forgerie-install long SYSTEM`; until that is in, nothing newer goes in either.')
    return now,base,c,why
def pin(tree,commit):
    f=tree+'/flake.nix'; s=open(f).read(); n,k=re.subn(r'(forgerie-rs\.url = "[^"]*rev=)[0-9a-f]{40}"',rf'\g<1>{commit}"',s)
    if k!=1: raise Trouble('pin','flake.nix of mountainous has no forgerie-rs with a commit')
    open(f,'w').write(n); must(*NIX,'flake','lock',cwd=tree)
    git('-c','user.name=Simon W. Jackson','-c','user.email=simon@simonwjackson.io','commit','-qam',f'fuji: Forgerie at {commit[:8]}','--no-verify',at=tree); return git('rev-parse','HEAD',at=tree)
class Tree:
    """A work tree of mountainous at a commit, gone afterwards."""
    def __init__(s,name,at): s.path=f'{S}/{name}'; s.at=at
    def drop(s): run('git','-C',MTN,'worktree','remove','--force',s.path); run('rm','-rf',s.path); run('git','-C',MTN,'worktree','prune')
    def __enter__(s): s.drop(); git('worktree','add','-q','--detach',s.path,s.at,at=MTN); return s.path
    def __exit__(s,*_): s.drop()
def build(now,base,c):
    """The running system with that Forgerie: (its path, its commit of mountainous). Built once, however long it then waits."""
    b=read('built',{})
    if b.get('from')==now and b.get('forgerie')==c and os.path.exists(b['system']+'/init'): return b['system'],b['mountainous']
    with Tree('tree',base['mountainous']) as w:
        h=pin(w,c); git('push','-q','--force',HUB,f'{h}:refs/heads/fuji-next',at=w); say('builds',c[:9],'as',h[:9])
        a='.#nixosConfigurations.fuji.config.system.build.toplevel'; drv=must(*NIX,'eval','--raw',a+'.drvPath',cwd=w); new=must(*NIX,'eval','--raw',a+'.outPath',cwd=w)
        must(*NIX,'copy','--derivation','--no-check-sigs','--to','ssh-ng://root@aka',drv,env=SSH)
        p=run('forgerie-launch','place','--kind','job','--on','aka','--','nix','build','--no-link',drv+'^out',cwd=w,timeout=5400)
        if p.returncode==79: raise Stop('the build goes on; a later turn takes it up')
        if p.returncode: raise Trouble('build:'+c,f'{c[:9]} does not build: {(p.stderr or p.stdout).strip()[-500:]}')
        must(*U.AKA,f"NIX_SSHOPTS='-F /dev/null -o BatchMode=yes' nix copy --no-check-sigs --to ssh-ng://root@fuji {new}",timeout=1800)
        must(*U.ROOT,f'nix-store --realise {new} --add-root {ROOTS}/install-next')
    write('builds',dict([*read('builds',{}).items(),(new,{'mountainous':h,'forgerie':c})][-20:])); write('built',{'from':now,'forgerie':c,'system':new,'mountainous':h}); return new,h
def look(now,new):
    """The dry run may name nothing but Forgerie and D-Bus, and Forgerie has to be able to go back."""
    if w:=U.no_way_back(new,now): raise Trouble('back:'+new,f'there would be no way back: {w}')
    if n:=U.of_the_network(now,new): raise Trouble('net:'+new,f'the new system changes the way into the machine: {", ".join(n)}')
    said=must(*U.ROOT,f'o=$({new}/bin/switch-to-configuration dry-activate 2>&1) || {{ echo "$o" >&2; exit 1; }}; echo "$o"').splitlines()
    out=[l for l in said if l.startswith('would') and not l.startswith('would activate the configuration')]+U.of_the_account(now,new)
    if more:=[l for l in out if l.strip() not in MAY]: raise Trouble('dry:'+new,'the dry run names more than Forgerie: '+' | '.join(more)[:600])
    say('the dry run names only Forgerie and D-Bus')
def cage(program,now,new):
    return subprocess.run([*U.ROOT,f'bash {HERE}/once.sh {U.package(now)} {U.package(new)}'],input=''.join(open(f'{HERE}/{x}').read() for x in('cage.py',program)),capture_output=True,text=True,timeout=3000)
def once(now,new):
    p=cage('once.py',now,new)
    if p.returncode or 'ALL GOOD' not in p.stdout.splitlines(): raise Trouble('once:'+new,'the new version did not start well on a copy of the chats: '+' | '.join([l.strip() for l in p.stdout.splitlines() if 'FAILED' in l or 'NOT GOOD' in l] or [p.stderr.strip()[-300:]])[:600])
    say('it started once on a copy of the chats, and answered')
def long(new):
    """The long trial, from what runs to that system and back. Only this writes `tried`: nobody's word does."""
    new=os.path.realpath(new); now=U.there(); base=read('base',{}); k=read('builds',{}).get(new)
    if base.get('system')!=now: sys.exit('nobody said what the running system is built from: forgerie-install base')
    if not k: sys.exit('nobody said what that system is built from: forgerie-install built')
    f,t=base['forgerie'],k['forgerie']; v=os.statvfs('/nix')
    if f==t or not within(f,t): sys.exit(f'{t[:9]} does not come after {f[:9]}')
    if v.f_bavail*v.f_frsize<25<<30: sys.exit('less than 25 GB are free')
    if night(): sys.exit('the nightly copy comes first')
    hold(); log=f'{S}/long-{t[:9]}-{time.strftime("%Y%m%dT%H%M%S")}.log'; say('the long trial of',t[:9],'from',f[:9]); p=cage('long.py',now,new); good=p.returncode==0 and p.stdout.splitlines()[-1:]==['ALL GOOD']
    open(log,'w').write(f'from {f} {U.package(now)}\nto {t} {U.package(new)}\n{p.stdout}{p.stderr[-2000:]}'); print(p.stdout,end='')
    if not good:
        if read('tried',{}).get('to')==t: write('tried',{})   # what was good once is not any more
        sys.exit(f'NOT GOOD, and not written down: {p.stderr.strip()[-300:]} The log: {log}')
    write('tried',{'from':f,'to':t,'at':int(time.time()),'log':log}); NOW.update({'from':f,'to':t}); tell('tried','tried:'+t,f'The long trial of {t[:9]} from {f[:9]} was good: {log}')
def held():
    p=server('claims')
    if p.returncode: raise Stop('the server does not say who holds what')
    return [l.split()[0] for l in p.stdout.splitlines() if l.split()[0] in ['server',*CLAIMS] and ME not in l]
def free(minutes=20):
    """Waits until nobody holds one of the claims, and takes ours. A landing holds nothing up: its check goes on over the restart."""
    end=time.time()+60*minutes; last=None
    while True:
        if is_off(): raise Stop('switched off')
        if night(): raise Stop('the nightly copy comes first')
        w=held()
        if not w:
            got=[]
            for c in CLAIMS:
                if server('claim',c,'--for','60m','--as',ME,'--note','a new version of Forgerie goes in').returncode: break
                got.append(c)
            if len(got)==len(CLAIMS): return
            give(got)
        if w!=last: say('waits for:',', '.join(w)); last=w
        if time.time()>end: raise Stop('no free moment in 20 minutes; the next turn tries again')
        time.sleep(3)
def give(names=CLAIMS):
    for c in names: server('release',c,'--as',ME)
def copy(c):
    must(*U.ROOT,f'install -d -m 0700 -o {U.USER} -g users {KEEP}'); f=f'{KEEP}/server-before-{c[:9]}.sqlite'
    a=sqlite3.connect(f'file:{U.DATA}/server.sqlite?mode=ro',uri=True,timeout=20); b=sqlite3.connect(f); a.backup(b); ok=b.execute('pragma quick_check').fetchone()[0]; b.close(); a.close()
    if ok!='ok': raise Trouble('copy','the copy of server.sqlite is not whole: '+ok)
    for old in sorted((os.path.join(KEEP,x) for x in os.listdir(KEEP) if re.fullmatch(r'server-before-[0-9a-f]{9}\.sqlite',x)),key=os.path.getmtime)[:-3]: os.remove(old)
def go(now,new):
    """(the last words of forgerie-update, whether it stopped the server)."""
    t=int(time.time()); U.protect(new,now)
    # In one command of root's: nobody can switch this off, or put another system in, between the look and the start.
    p=run(*U.ROOT,f'[ ! -e {S}/off ] || {{ echo "switched off" >&2; exit 9; }}; [ "$(readlink -f {U.E("UPDATE_NOW","/run/current-system")})" = {now} ] || {{ echo "somebody installed another system meanwhile" >&2; exit 9; }}; ! systemctl is-active -q forgerie-update || {{ echo "an update is under way" >&2; exit 9; }}; '+U.unit(new,U.OTHER)+f' && {{ [ ! -e {S}/off ] || touch {U.STOP}; }}')
    if p.returncode==9: raise Stop(p.stderr.strip())
    if p.returncode: raise Trouble('begin:'+new,f'forgerie-update did not start: {p.stderr.strip()[-300:]}')
    for _ in range(720):
        time.sleep(5); p=run(*U.ROOT,f'systemctl is-active forgerie-update; journalctl -u forgerie-update -o cat --no-pager --since=@{t}')
        if p.returncode==255 or not p.stdout: continue
        state,_,out=p.stdout.partition('\n')
        if state in('active','activating','deactivating'): continue
        ends=[l for l in out.splitlines() if re.search(r'\b(GOOD:|BACK:|STOP:|ALARM:|stopped; nothing was changed)',l)]
        if ends: return re.sub(r'^\d+:\d\d:\d\d [AP]M ','',ends[-1]),'the server stops' in out
        break
    raise Trouble('end:unseen','forgerie-update ended without its last words, or none came in an hour: '+p.stdout[-300:])
def settle(l,end,stopped=True):
    """What came out of the update that `last` tells of. Its end is written there last, so that a turn that is cut in here is done again."""
    c=l['commit']; NOW.update({'from':l['from'],'to':c,'changes':l['changes']})
    if end.startswith('stopped') or end.startswith('STOP') and not stopped:
        write('failed',{'commit':c,'at':int(time.time())}); write('last',{**l,'end':end})
        if end.startswith('stopped'): raise Stop('switched off while it waited; nothing was changed')
        raise Trouble('stopped:'+c,f'{c[:9]} did not go in, and nothing was changed: {end}')
    if not end.startswith('GOOD'):
        if c not in read('back',{}) and not is_off(): open(S+'/off','w').write(f'{time.strftime("%Y-%m-%d %-I:%M %p")} by itself: {c[:9]} went back\n')   # only the first time: a person may have said `on` since
        write('back',{**read('back',{}),c:end[:300]})
        tell('went-back','went-back:'+c,f'{c[:9]} did not go in well: {end[:300]} It is not tried again, and new versions are switched off until somebody says `forgerie-install on`.')
        write('last',{**l,'end':end}); return
    write('base',{'system':l['new'],'mountainous':l['mountainous'],'forgerie':c})
    run(*U.ROOT,f'nix-store --realise {l["old"]} --add-root {ROOTS}/install-before; nix-store --realise {l["new"]} --add-root {ROOTS}/install-now')
    server('deployed','forgerie-rs','fuji',c); run('git','-C',MTN,'push','-q','--force',HUB,f'{l["mountainous"]}:refs/heads/fuji-installed')
    tell('installed','good:'+c,f'{c[:9]} runs since {time.strftime("%-I:%M %p")}, {len(l["changes"])} changes since {l["from"][:9]}; {land(c)}.')
    write('told',{k:v for k,v in read('told',{}).items() if k.startswith('good:')}); write('last',{**l,'end':end})   # an old trouble that comes again is news
def cut():
    """The turn before was cut, by a restart of the machine or a kill, after it had begun the update: how did that end? True when there was one."""
    l=read('last',{})
    if l.get('end')!='began': return False
    if busy(): raise Stop('an update is under way')
    now=U.there(); give()
    if now==l['old'] and not began(l['at']): write('last',{**l,'end':'not begun'}); return False   # cut before forgerie-update did anything
    if now==l['new']: settle(l,'GOOD: the turn was cut, and forgerie-update finished it')
    elif now==l['old']: settle(l,'BACK: the turn was cut, and the version before runs.')
    else: write('last',{**l,'end':'cut, and another system runs'}); return False
    return True
def land(c):
    """The pin on main-candidate, on top of what waits there. The words for the report."""
    for _ in range(3):
        git('fetch','-q',HUB,'main-candidate',at=MTN); tip=git('rev-parse','FETCH_HEAD',at=MTN); m=re.search(r'forgerie-rs\.url = "[^"]*rev=([0-9a-f]{40})',git('show',tip+':flake.nix',at=MTN))
        if m and within(c,m[1]): return f'main-candidate pins {m[1][:9]} already'
        with Tree('land',tip) as w:
            h=pin(w,c)
            if not run('git','-C',w,'push','-q',HUB,f'{h}:refs/heads/main-candidate').returncode: return f'the pin is on main-candidate as {h[:9]}'
    raise Trouble('land:'+c,f'{c[:9]} runs, but its pin did not get onto main-candidate in three tries. A build of fuji from there would go back to an older Forgerie.')
NOW={'from':'','to':'','changes':[]}   # what this turn is about
def tell(kind,key,words):
    """Once for each key. A push that did not go out is tried again at the next turn, and only that."""
    told=read('told',{}); say(words); line=json.dumps({'at':time.strftime('%Y-%m-%dT%H:%M:%SZ',time.gmtime()),'kind':kind,**NOW,'words':words}); bad=[]
    def done(k): told[k]=int(time.time()); write('told',dict(sorted(told.items(),key=lambda x:x[1])[-200:]))
    if key not in told:
        with open(S+'/events.jsonl','a') as f: f.write(line+'\n'); f.flush(); os.fsync(f.fileno())
        done(key)
    if kind in PUSHED and key+' push' not in told:
        p=run('notify','send','--name','forgerie-install-'+kind,'--summary',PUSHED[kind],'--body',f'{words[:600]} On fuji: forgerie-install status.',timeout=120)
        if p.returncode: bad.append('the push: '+p.stderr.strip()[-200:])
        else: done(key+' push')
    if TELL and key+' tell' not in told:
        p=subprocess.run([TELL],input=line+'\n',capture_output=True,text=True,timeout=60)
        if p.returncode: bad.append(f'{TELL}: {p.stderr.strip()[-200:]}')
        else: done(key+' tell')
    if bad: say('IT WAS WRITTEN DOWN, BUT NOT TOLD:',' | '.join(bad)); sys.exit(1)
PUSHED={'went-back':'A new Forgerie went back','error':'Forgerie does not update itself','by-hand':'Forgerie does not update itself: another system runs'}
def hold():
    global LOCK; LOCK=open(S+'/lock','w')
    try: fcntl.flock(LOCK,fcntl.LOCK_EX|fcntl.LOCK_NB)
    except BlockingIOError: raise Stop('another turn is at it')
def turn(only_look=False):
    hold()
    if not only_look and cut(): return
    if is_off() and not only_look: raise Stop('switched off')
    if night(): raise Stop('the nightly copy comes first')
    now,base,c,why=wanted()
    if not only_look:
        if busy(): raise Stop('an update is under way')
        if (s:=since_start())<HOUR: raise Stop(f'{c[:9]} waits: the server started {s/60:.0f} min ago, and it is restarted at most once an hour')
    NOW['changes']=news=git('log','--no-merges','--format=%s',f'{base["forgerie"]}..{c}').splitlines()[:100]
    say(f'{base["forgerie"][:9]} runs, {c[:9]} passed: {why}')
    try:
        new,h=build(now,base,c)
        if not (b:=read('built',{})).get('tried'): look(now,new); once(now,new); write('built',{**b,'tried':True})
    except (Trouble,OSError,subprocess.SubprocessError): write('failed',{'commit':c,'at':int(time.time())}); raise
    if only_look: say(f'ready, and nothing more, as asked: {new}'); return
    free()
    try:
        copy(c); l={'at':int(time.time()),'commit':c,'from':base['forgerie'],'old':now,'new':new,'mountainous':h,'changes':news,'end':'began'}; write('last',l)
        try: end,stopped=go(now,new)
        except Stop: write('last',{**l,'end':'not begun'}); raise
        settle(l,end,stopped)
    finally: give()
def proven(system,mountainous,forgerie):
    """The commits in full, when that system is what they make."""
    x=os.path.realpath(system); m=git('rev-parse','--verify',mountainous+'^{commit}',at=MTN); f=git('rev-parse','--verify',forgerie+'^{commit}')
    if not re.search(r'forgerie-rs\.url = "[^"]*rev='+f,git('show',m+':flake.nix',at=MTN)): raise Trouble('base',f'{m[:9]} of mountainous does not pin {f[:9]}')
    with Tree('proof',m) as w: made=must(*NIX,'eval','--raw','.#nixosConfigurations.fuji.config.system.build.toplevel.outPath',cwd=w)
    if made!=x: raise Trouble('base',f'{m[:9]} makes {made}, not {x}')
    return x,{'mountainous':m,'forgerie':f}
def runs(x,k):
    """That system is the one that is to run. The version that a person left for an older one is not put in again by itself."""
    was=read('base',{}).get('forgerie'); was and was!=k['forgerie'] and within(k['forgerie'],was) and write('back',{**read('back',{}),was:'a person went back from it'}); write('base',{'system':x,**k})
def status():
    now=U.there(); b=read('base',{}); print('off: '+open(S+'/off').read().strip() if is_off() else 'on'); print('runs:',now,'' if b.get('system')==now else f'BUT WRITTEN DOWN IS {b.get("system")}',{k:v for k,v in b.items() if k!='system'})
    print('last:',{k:v for k,v in read('last',{}).items() if k!='changes'} or 'none yet'); print('went back:',read('back',{}) or 'none'); print('long trial:',read('tried',{}) or 'none')
    try: _,_,c,why=wanted(); print('waits:',c,why)
    except (Stop,Trouble) as e: print('waits: nothing,',e.args[-1])
def main(a):
    os.umask(0o022)
    if a[:1]==['off']:
        open(S+'/off','w').write(f'{time.strftime("%Y-%m-%d %-I:%M %p")} {" ".join(a[1:])}\n'); print('off. '+(run(*U.ROOT,f'systemctl is-active -q forgerie-update && touch {U.STOP} && echo "An update is under way: it stops if it still waits, else it goes to its end."').stdout.strip()))
    elif a==['on']: os.path.exists(S+'/off') and os.remove(S+'/off'); print('on')
    elif a==['status']: status()
    elif len(a)==4 and a[0] in('built','base'):
        try: x,k=proven(*a[1:])
        except Trouble as e: sys.exit(e.args[1])
        write('builds',dict([*read('builds',{}).items(),(x,k)][-20:])); a[0]=='base' and runs(x,k); print('written')
    elif len(a)==2 and a[0]=='long':
        try: long(a[1])
        except Stop as e: sys.exit(e.args[0])
    elif len(a)==2 and a[0]=='ran':   # forgerie-update, after its GOOD
        if k:=read('builds',{}).get(a[1]): runs(a[1],k)
    elif len(a)==2 and a[0]=='fell':   # forgerie-update, after it went back from that system. A turn of this program's own sees to it in `settle`
        k=read('builds',{}).get(a[1]); l=read('last',{})
        if k and not (l.get('end')=='began' and l.get('new')==a[1]): write('back',{**read('back',{}),k['forgerie']:'it went back after a switch by hand'})
    elif a[:1]==['turn'] and a[1:] in([],['--look']):
        try: turn(bool(a[1:]))
        except Stop as e: say('nothing goes in:',*e.args)
        except Trouble as e:
            k=e.args[0].split(':')[0]; tell(k if k in('long','by-hand','went-back') else 'error',*e.args)
        except (OSError,subprocess.SubprocessError,sqlite3.Error,ValueError,KeyError) as e: tell('error',f'fault:{type(e).__name__}',f'the installer itself failed: {type(e).__name__} {str(e)[:300]}')
    else: sys.exit(__doc__)
if __name__=='__main__': main(sys.argv[1:])
