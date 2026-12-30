#!/usr/bin/env python3
"""fuji puts new versions of Forgerie in by itself. A timer calls `turn` every five minutes, as the account of Forgerie.

  forgerie-install status      on or off, what runs, what waits, how the last one ended
  forgerie-install off [WHY]   at once: nothing new begins, and an update that still waits for its claim stops. One that already restarts the
                               server goes to its end: to break it off there would be worse
  forgerie-install on
  forgerie-install base SYSTEM MOUNTAINOUS FORGERIE    after a switch by hand: which commits that system is built from. Without it nothing goes in
  forgerie-install turn [--look]   what the timer does; --look: up to the restart, and not further

One turn: the newest commit that passed its landing check (`forgerie-server checked`), if it is newer than what runs. Only Forgerie changes: the
commit of mountainous that runs, with a new pin, never what else waits on main-candidate. `forgerie-back trial` says whether a short trial is
enough; "long", an error or no answer puts nothing in and is written down. Then: the build on aka, one start on a copy of the store, the dry run
with the account's own units, which may name nothing but Forgerie and D-Bus. It waits for the claims and for a moment without a landing, copies
server.sqlite, and leaves the rest to forgerie-update, with its way back. A version that went back is never tried again. At most one restart an
hour, whoever made the last one, and none from 2:50 to 4:15 AM, when the nightly copy runs.

What happens is one JSON line each in events.jsonl beside the state: at, kind (installed, long, error, went-back), from, to, changes, words. Never a
message in a chat: it would stand there as if Simon had written it, and agents take his words for permission. INSTALL_TELL, if set, is a command that
gets the same line on its standard input. An error and a version that went back also go to Simon's phone: the chats may be what is broken.
"""
import json,os,re,sqlite3,subprocess,sys,time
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
def wanted():
    """(what runs, the commit to put in, why a short trial is enough), or Stop."""
    now=U.there(); base=read('base',{}).get(now)
    if not base: raise Trouble('base:'+now,f'I do not know which commits the running system is built from: {now}. After a switch by hand: `forgerie-install base SYSTEM MOUNTAINOUS FORGERIE`.')
    p=server('checked',RS)
    if p.returncode==3: raise Stop('no commit has passed its landing check since that is written down')
    if p.returncode: raise Trouble('checked',f'`forgerie-server checked` ended with {p.returncode}: {p.stderr.strip()[-300:]}')
    c=p.stdout.split()[0]; NOW.update({'from':base['forgerie'],'to':c})
    if not re.fullmatch('[0-9a-f]{40}',c): raise Trouble('checked',f'`forgerie-server checked` said {p.stdout[:100]!r}')
    if within(c,base['forgerie']): raise Stop('what runs is as new as the last commit that passed')
    if not within(base['forgerie'],c): raise Trouble('line:'+base['forgerie'],f'{base["forgerie"][:9]} runs, and it is not on the way to {c[:9]}, the last commit that passed.')
    if c in read('back',{}): raise Stop(f'{c[:9]} went back before: {read("back",{})[c]}')
    p=run('forgerie-back','trial','--from',base['forgerie'],'--to',c,'--repo',RS,timeout=120); why=(p.stdout or p.stderr).strip()[-300:]
    if p.returncode not in(0,3,4): raise Trouble('trial:'+c,f'`forgerie-back trial` for {c[:9]} ended with {p.returncode}, so it is taken as long and not put in: {why}')
    if p.returncode: raise Trouble('long:'+base['forgerie'],f'{c[:9]} is not put in by itself: {why or "forgerie-back gave no answer"}. It needs the long trial, by hand; until that is in, nothing newer goes in either.')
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
        must('forgerie-launch','place','--kind','job','--on','aka','--','nix','build','--no-link',drv+'^out',cwd=w,timeout=5400)
        must(*U.AKA,f"NIX_SSHOPTS='-F /dev/null -o BatchMode=yes' nix copy --no-check-sigs --to ssh-ng://root@fuji {new}",timeout=1800)
        must(*U.ROOT,f'nix-store --realise {new} --add-root {ROOTS}/install-next')
    write('built',{'from':now,'forgerie':c,'system':new,'mountainous':h}); return new,h
def look(now,new):
    """The dry run may name nothing but Forgerie and D-Bus, and Forgerie has to be able to go back."""
    if w:=U.no_way_back(new,now): raise Trouble('back:'+new,f'there would be no way back: {w}')
    if n:=U.of_the_network(now,new): raise Trouble('net:'+new,f'the new system changes the way into the machine: {", ".join(n)}')
    out=must(*U.ROOT,f'{new}/bin/switch-to-configuration dry-activate 2>&1 | grep "^would" | grep -v "would activate the configuration" || true').splitlines()+U.of_the_account(now,new)
    if more:=[l for l in out if l.strip() not in MAY]: raise Trouble('dry:'+new,'the dry run names more than Forgerie: '+' | '.join(more)[:600])
    say('the dry run names only Forgerie and D-Bus')
def once(now,new):
    p=subprocess.run([*U.ROOT,f'bash {HERE}/once.sh {U.package(now)} {U.package(new)}'],stdin=open(HERE+'/once.py'),capture_output=True,text=True,timeout=1500)
    if p.returncode or 'ALL GOOD' not in p.stdout.splitlines(): raise Trouble('once:'+new,'the new version did not start well on a copy of the chats: '+' | '.join([l.strip() for l in p.stdout.splitlines() if 'FAILED' in l or 'NOT GOOD' in l] or [p.stderr.strip()[-300:]])[:600])
    say('it started once on a copy of the chats, and answered')
def landings():
    c=sqlite3.connect(f'file:{U.DATA}/server.sqlite?mode=ro',uri=True,timeout=10); r=[x[0] for x in c.execute("select id from subagents where land='landing'")]; c.close(); return r
def held():
    p=server('claims')
    if p.returncode: raise Stop('the server does not say who holds what')
    return [l.split()[0] for l in p.stdout.splitlines() if l.split()[0] in ['server',*CLAIMS] and ME not in l]
def free(minutes=20):
    """Waits for a moment in which nobody lands and nobody holds one of the claims, and takes ours."""
    end=time.time()+60*minutes; last=None
    while True:
        if is_off(): raise Stop('switched off')
        if night(): raise Stop('the nightly copy comes first')
        w=[*held(),*('landing '+x for x in landings())]
        if not w:
            got=[]
            for c in CLAIMS:
                if server('claim',c,'--for','30m','--as',ME,'--note','a new version of Forgerie goes in').returncode: break
                got.append(c)
            if len(got)==len(CLAIMS) and not landings(): return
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
def go(new):
    """The last words of forgerie-update: GOOD, BACK, STOP or ALARM."""
    t=int(time.time()); U.protect(new,U.there()); must(*U.ROOT,'systemctl is-active -q forgerie-update && exit 1; '+U.unit(new)); out=''
    for _ in range(720):
        time.sleep(5); p=run(*U.ROOT,f'systemctl is-active forgerie-update; journalctl -u forgerie-update -o cat --no-pager --since=@{t}')
        if p.returncode==255 or not p.stdout: continue
        state,_,out=p.stdout.partition('\n'); ends=[l for l in out.splitlines() if re.search(r'\b(GOOD|BACK|STOP|ALARM):?\b',l) and 'NOT GOOD' not in l]
        if state not in('active','activating','deactivating') and ends: return re.sub(r'^\d+:\d\d:\d\d [AP]M ','',ends[-1])
    return 'ALARM: no end was seen in an hour: '+out[-300:]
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
    """Once for each key."""
    told=read('told',{}); say(words)
    if key in told: return
    line=json.dumps({'at':time.strftime('%Y-%m-%dT%H:%M:%SZ',time.gmtime()),'kind':kind,**NOW,'words':words})
    with open(S+'/events.jsonl','a') as f: f.write(line+'\n'); f.flush(); os.fsync(f.fileno())
    told[key]=int(time.time()); write('told',dict(sorted(told.items(),key=lambda x:x[1])[-200:])); bad=[]
    if kind in('error','went-back'):
        head='A new Forgerie went back' if kind=='went-back' else 'Forgerie does not update itself'
        p=run('notify','send','--name','forgerie-install-'+kind,'--summary',head,'--body',f'{words[:600]} On fuji: forgerie-install status.',timeout=120); p.returncode and bad.append('the push: '+p.stderr.strip()[-200:])
    if TELL:
        p=subprocess.run([TELL],input=line+'\n',capture_output=True,text=True,timeout=60); p.returncode and bad.append(f'{TELL}: {p.stderr.strip()[-200:]}')
    if bad: say('IT WAS WRITTEN DOWN, BUT NOT TOLD:',' | '.join(bad)); sys.exit(1)
def turn(only_look=False):
    if is_off() and not only_look: raise Stop('switched off')
    if night(): raise Stop('the nightly copy comes first')
    now,base,c,why=wanted()
    if (s:=since_start())<HOUR and not only_look: raise Stop(f'{c[:9]} waits: the server started {s/60:.0f} min ago, and it is restarted at most once an hour')
    NOW['changes']=news=git('log','--no-merges','--format=%s',f'{base["forgerie"]}..{c}').splitlines()[:100]
    say(f'{base["forgerie"][:9]} runs, {c[:9]} passed: {why}'); new,h=build(now,base,c); look(now,new); once(now,new)
    if only_look: say(f'ready, and nothing more, as asked: {new}'); return
    free()
    try:
        if U.there()!=now: raise Stop('somebody installed another system meanwhile')
        copy(c)
        if is_off(): raise Stop('switched off')
        write('last',{'at':int(time.time()),'commit':c,'end':'began'}); end=go(new); write('last',{'at':int(time.time()),'commit':c,'end':end})
        if not end.startswith('GOOD'):
            if end.startswith('STOP'): raise Trouble('stopped:'+c,f'{c[:9]} did not go in, and nothing was changed: {end}')
            write('back',{**read('back',{}),c:end[:300]})
            raise Trouble('end:'+c,f'{c[:9]} did not go in well: {end}. It is not tried again.')
        write('base',{**dict(list(read('base',{}).items())[-20:]),new:{'mountainous':h,'forgerie':c}}); must(*U.ROOT,f'nix-store --realise {now} --add-root {ROOTS}/install-before && nix-store --realise {new} --add-root {ROOTS}/install-now')
        server('deployed','forgerie-rs','fuji',c); git('push','-q','--force',HUB,f'{h}:refs/heads/fuji-installed',at=MTN)
    finally: give()
    tell('installed','good:'+c,f'{c[:9]} runs since {time.strftime("%-I:%M %p")}, {len(news)} changes since {base["forgerie"][:9]}; {land(c)}.')
def status():
    now=U.there(); b=read('base',{}).get(now); print('off: '+open(S+'/off').read().strip() if is_off() else 'on'); print('runs:',now,b or 'its commits are not known')
    print('last:',read('last',{}) or 'none yet'); print('went back:',read('back',{}) or 'none')
    try: _,_,c,why=wanted(); print('waits:',c,why)
    except (Stop,Trouble) as e: print('waits: nothing,',e.args[-1])
def main(a):
    os.umask(0o022)
    if a[:1]==['off']:
        open(S+'/off','w').write(f'{time.strftime("%Y-%m-%d %-I:%M %p")} {" ".join(a[1:])}\n'); print('off. '+(run(*U.ROOT,f'systemctl is-active -q forgerie-update && touch {U.STOP} && echo "An update is under way: it stops if it still waits, else it goes to its end."').stdout.strip()))
    elif a==['on']: os.path.exists(S+'/off') and os.remove(S+'/off'); print('on')
    elif a==['status']: status()
    elif len(a)==4 and a[0]=='base':
        if not os.path.exists(a[1]+'/init'): sys.exit('no system: '+a[1])
        write('base',{**read('base',{}),os.path.realpath(a[1]):{'mountainous':git('rev-parse','--verify',a[2]+'^{commit}',at=MTN),'forgerie':git('rev-parse','--verify',a[3]+'^{commit}')}}); print('written')
    elif a[:1]==['turn'] and a[1:] in([],['--look']):
        try: turn(bool(a[1:]))
        except Stop as e: say('nothing goes in:',*e.args)
        except Trouble as e:
            k=e.args[0].split(':')[0]; tell({'long':'long','end':'went-back'}.get(k,'error'),*e.args)
        except (OSError,subprocess.SubprocessError,sqlite3.Error,ValueError,KeyError) as e: tell('error',f'fault:{type(e).__name__}',f'the installer itself failed: {type(e).__name__} {str(e)[:300]}')
    else: sys.exit(__doc__)
if __name__=='__main__': main(sys.argv[1:])
