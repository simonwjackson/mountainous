#!/usr/bin/env python3
"""A new version of Forgerie on this machine, by one command.

  forgerie-update COMMIT        pins that commit of forgerie-rs in mountainous (a branch of its own), builds the ARM packages and the system on
                                aka, and brings the system here. Restarts nothing.
  forgerie-update COMMIT --go   the same, and then `go`. Tell Simon before.
  forgerie-update go SYSTEM     a unit of the system's own waits until no turn runs (12 h at most), then: server off, a snapshot of the chats,
                                the new system, server on. When it does not answer in 90 s or falls within a minute, the system before comes
                                back, with the databases as they were; what the new one had written is put aside, not deleted.
  forgerie-update status        what it waits for, or how it ended
  forgerie-update stop          while it still waits: it does nothing then

The agent that calls `go` does not wait for it: its own turn is one of those that would be cut. The result is in the journal of forgerie-update.
"""
import glob,json,os,re,shutil,socket,sqlite3,subprocess,sys,tempfile,time
E=os.environ.get; DATA=E('UPDATE_DATA','/var/lib/forgerie'); UNIT=E('UPDATE_UNIT','forgerie-rs-server'); PORT=int(E('UPDATE_PORT','4410')); USER='forgerie'
TOKEN=E('UPDATE_TOKEN','/var/lib/agents/.config/forgerie-rs/token'); LIMIT=float(E('UPDATE_LIMIT',12*3600)); SNAP=E('UPDATE_SNAPSHOTS','/permafrost/snapshots'); PROFILE='/nix/var/nix/profiles/system'
RS=E('FORGERIE_RS','/var/lib/agents/code/sandbox/forgerie-rs'); MTN=E('MOUNTAINOUS','/var/lib/agents/code/github/simonwjackson/mountainous'); HUB='git@github.com:simonwjackson/mountainous.git'
ROOT=['ssh','-F','/dev/null','-o','BatchMode=yes','-o','ConnectTimeout=10','root@fuji']; AKA=['ssh','-F','/dev/null','-o','BatchMode=yes','-o','ConnectTimeout=10','simon@aka']
def say(*a): print(time.strftime('%-I:%M:%S %p',time.localtime()),*a,flush=True)
def run(*a,**k): return subprocess.run(a,capture_output=True,text=True,**k)
def must(*a,**k):
    p=run(*a,**k)
    if p.returncode: sys.exit(f'STOP {" ".join(a)[:120]}: {(p.stderr or p.stdout).strip()[-400:]}')
    return p.stdout.strip()
def user(*a): return run('systemctl','--user','-M',f'{USER}@',*a)
def hello(wait=5):
    """The list of chats, as an app gets it; None when the server does not answer."""
    try:
        t=open(TOKEN).read().strip()
        for v in range(40,20,-1):
            s=socket.create_connection(('127.0.0.1',PORT),wait); s.settimeout(wait); f=s.makefile('rwb'); f.write((json.dumps({'type':'hello','version':v,'token':t})+'\n').encode()); f.flush()
            for l in f:
                m=json.loads(l)
                if m.get('type')=='chats': return m['chats']
                if m.get('type')=='error': break
            s.close()
    except (OSError,ValueError): pass
def busy():
    """Whose turn a restart would cut. No answer of the server counts as busy: nobody restarts what cannot be asked."""
    c=hello()
    if c is None: return ['the server does not answer']
    out=[f"chat {x['id']}" for x in c if x.get('busy') or x.get('compacting')]
    with sqlite3.connect(f'file:{DATA}/server.sqlite?mode=ro',uri=True) as db: out+=[f'worker {i} of {s}' for s,i in db.execute("select session_id,id from subagents where state='working'")]
    return out
def quiet(end):
    last=None; n=0
    while time.time()<end:
        b=busy(); n=n+1 if not b else 0
        if n>=3: return True   # three looks in a row: no gap between two turns of one chat
        w=f'{len(b)} at work, for example {b[0]}' if b else None
        if w and (last is None or time.time()-last>600): say('waits:',w); last=time.time()
        time.sleep(2 if n else 10)
def good():
    end=time.time()+90
    while hello(3) is None:
        if time.time()>end: return 'it did not answer within 90 s'
        time.sleep(1)
    n=user('show',UNIT,'-p','NRestarts,MainPID','--value').stdout; time.sleep(float(E('UPDATE_WATCH','60')))
    if user('show',UNIT,'-p','NRestarts,MainPID','--value').stdout!=n or hello() is None: return 'it answered, and then fell'
def dbs(root): return [p for g in('server.sqlite*','sessions/*/state.sqlite*') for p in glob.glob(f'{root}/{g}') if not p.endswith('.bak') and '.bak' not in os.path.basename(p)]
def system(path):
    if E('UPDATE_SWITCH'): return must(*E('UPDATE_SWITCH').split(),path)
    must('nix-env','-p',PROFILE,'--set',path); must(path+'/bin/switch-to-configuration','switch')
def go(new):
    if os.getuid(): sys.exit('as root')
    old=os.path.realpath(E('UPDATE_NOW','/run/current-system'))
    if not os.path.exists(new+'/init') and not E('UPDATE_SWITCH'): sys.exit('no such system: '+new)
    say('from',old,'to',new)
    if not quiet(time.time()+LIMIT): sys.exit('no quiet moment within the time; nothing was changed')
    t=time.strftime('%Y%m%dT%H%M%S',time.gmtime()); snap=f'{SNAP}/before-update.{t}'; t0=time.time()
    say('quiet: the server stops'); user('stop',UNIT)
    must('btrfs','subvolume','snapshot','-r',DATA,snap)
    try: system(new); why=None
    except SystemExit as e: why=f'the switch failed: {e}'
    if not why: user('daemon-reload'); user('start',UNIT); why=good()
    if not why:
        say(f'GOOD: the new version answers and stays; it was away for {time.time()-t0-float(E("UPDATE_WATCH","60")):.0f} s')
        for s in sorted(glob.glob(f'{SNAP}/before-update.*'))[:-2]: run('btrfs','subvolume','delete',s)
        return
    say('NOT GOOD:',why,'- the version before comes back'); user('stop',UNIT); aside=f'{DATA}/.failed-update-{t}'; os.mkdir(aside,0o700)
    for p in dbs(DATA): q=f'{aside}/{os.path.relpath(p,DATA)}'; os.makedirs(os.path.dirname(q),exist_ok=True); os.rename(p,q)
    for p in dbs(snap): must('cp','-a','--reflink=auto',p,f'{DATA}/{os.path.relpath(p,snap)}')
    system(old); user('daemon-reload'); user('start',UNIT); w=good()
    say('BACK: the version before answers' if not w else f'ALARM: the version before is not good either: {w}',f'| what the new one had written: {aside}'); sys.exit(1)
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
        new=p.stdout.strip().splitlines()[-1]; say(f'built and here, {time.time()-t0:.0f} s: {new}')
        print(must(*ROOT,f'nix store diff-closures /run/current-system {new} 2>/dev/null | head -20; {new}/bin/switch-to-configuration dry-activate 2>&1 | grep -E "would (stop|restart|start)" || true')); print(f'\nNothing is restarted yet. After a second agent read {h}: forgerie-update go {new}\nLand {h} on main-candidate when it runs.'); return new
    finally: run('git','-C',MTN,'worktree','remove','--force',w); shutil.rmtree(d,ignore_errors=True)
def start(new):
    if not re.fullmatch(r'/nix/store/[a-z0-9]{32}-nixos-system-fuji-[0-9A-Za-z.]+',new): sys.exit('not a system of fuji: '+new)
    me=sys.argv[0] if sys.argv[0].startswith('/nix/store') else os.path.realpath(__file__)
    print(must(*ROOT,f'systemctl is-active -q forgerie-update && {{ echo "one waits already" >&2; exit 1; }}; systemctl reset-failed forgerie-update 2>/dev/null; systemd-run --quiet --collect --unit=forgerie-update -p RuntimeMaxSec={int(LIMIT+1800)} -E TZ=America/Denver -E PATH=/run/current-system/sw/bin python3 {me} run {new}') or 'It waits for a quiet moment now. `forgerie-update status` says how it goes.')
if __name__=='__main__':
    a=sys.argv[1:]
    if len(a)==2 and a[0]=='run': go(a[1])
    elif len(a)==2 and a[0]=='go': start(a[1])
    elif a==['status']: print(must(*ROOT,'systemctl is-active forgerie-update; journalctl -u forgerie-update -o cat --no-pager -n 12; readlink -f /run/current-system'))
    elif a==['stop']: print(must(*ROOT,'journalctl -u forgerie-update -o cat --no-pager -n 3 | grep -q "server stops" && { echo "too late: it is at it" >&2; exit 1; }; systemctl stop forgerie-update; echo stopped'))
    elif len(a) in(1,2) and re.fullmatch(r'[0-9a-f]{7,40}|main',a[0]) and a[1:] in([],['--go']):
        n=prepare(a[0]); a[1:] and start(n)
    else: sys.exit(__doc__)
