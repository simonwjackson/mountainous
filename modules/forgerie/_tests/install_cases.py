# When does forgerie-install put a new version in, and when does it not? The git repositories are real; the server, the build and the switch are stand-ins.
import json,os,subprocess,sys,tempfile,types
T=tempfile.mkdtemp(); os.environ.update(INSTALL_STATE=T+'/state',INSTALL_KEEP=T+'/keep',FORGERIE_RS=T+'/rs',MOUNTAINOUS=T+'/mtn',GIT_AUTHOR_NAME='t',GIT_AUTHOR_EMAIL='t@t',GIT_COMMITTER_NAME='t',GIT_COMMITTER_EMAIL='t@t'); os.makedirs(T+'/state')
import install as I, update as U
def git(at,*a): return subprocess.run(['git','-C',at,*a],check=True,capture_output=True,text=True).stdout.strip()
for d in('rs','mtn'): os.makedirs(f'{T}/{d}'); git(f'{T}/{d}','init','-q','-b','main')
def commit(at,name,words): open(f'{at}/{name}','a').write(words+'\n'); git(at,'add','-A'); git(at,'commit','-qm',words); return git(at,'rev-parse','HEAD')
A,B,C,D=(commit(T+'/rs','a',w) for w in('one','two','three','four'))
M=commit(T+'/mtn','flake.nix',f'forgerie-rs.url = "git+ssh://x?ref=main&rev={A}";'); subprocess.run(['git','clone','-q','--bare',T+'/mtn',T+'/hub.git'],check=True); I.HUB=T+'/hub.git'; git(T+'/mtn','push','-q',I.HUB,'main:main-candidate')
os.makedirs(T+'/bin'); open(T+'/bin/nix','w').write('#!/bin/sh\nexit 0\n'); open(T+'/bin/notify','w').write(f'#!/bin/sh\necho "$*" >>{T}/pushed\n'); [os.chmod(f'{T}/bin/{n}',0o755) for n in('nix','notify')]; os.environ['PATH']=T+'/bin:'+os.environ['PATH']
W=types.SimpleNamespace(now='/sys-a',checked=A,trial=0,age=99999,held=[],landing=[],end='GOOD: it runs',night=False,went=[],claims=[],each=None)
P=lambda code=0,out='',err='': subprocess.CompletedProcess([],code,out,err)
def server(*a):
    if a[0]=='checked': return P(0,f'{W.checked} 2026-12-30T12:00:00Z\n') if W.checked else P(3)
    if a[0]=='claims': return P(0,''.join(f'{h}\tsomebody\tuntil 1\n' for h in W.held))
    if a[0]=='claim': W.claims.append(a[1])
    if a[0]=='release': W.claims.remove(a[1])
    return P()
real=I.run
def run(*a,**k): return P(W.trial,'the store changed' if W.trial else 'short: no store code') if a[0]=='forgerie-back' else P() if a[0]=='ssh' else real(*a,**k)
def go(new):
    W.went.append(new); assert sorted(W.claims)==sorted(I.CLAIMS)
    if W.end.startswith('GOOD'): W.now=new
    return W.end
def sleep(_): W.each and W.each()
I.server=server; I.run=run; I.go=go; I.night=lambda:W.night; I.since_start=lambda:W.age; I.landings=lambda:W.landing; I.copy=lambda c:None; I.once=lambda *_:None; I.look=lambda *_:None; I.time.sleep=sleep; U.there=lambda:W.now
I.build=lambda now,base,c:('/sys-'+c[:4],M)
def events(): return [json.loads(l) for l in open(T+'/state/events.jsonl')] if os.path.exists(T+'/state/events.jsonl') else []
def pushed(): return open(T+'/pushed').read().count('--name') if os.path.exists(T+'/pushed') else 0
def turn(name,went,kinds,push=0):
    n,e,p=len(W.went),len(events()),pushed(); print('==',name); I.main(['turn']); got=(len(W.went)-n,[x['kind'] for x in events()[e:]],pushed()-p); assert got==(went,kinds,push),(name,got); assert not W.claims,W.claims
W.checked=B; turn('nobody said what the running system is made of',0,['error'],1); turn('and it is told once',0,[])
I.write('base',{'/sys-a':{'mountainous':M,'forgerie':A}})
W.checked=None; turn('no commit passed',0,[])
W.checked=A; turn('what runs is the newest',0,[])
W.checked=B; W.age=600; turn('the server started 10 minutes ago',0,[]); W.age=99999
W.night=True; turn('the nightly copy',0,[]); W.night=False
W.trial=3; turn('a long trial is needed',0,['long']); W.checked=C; turn('said once, also when more lands',0,[]); W.trial=1; turn('forgerie-back fails: nothing goes in',0,['error'],1); W.trial=0
I.main(['off','test']); turn('switched off',0,[]); I.main(['on'])
W.held=['device:fuji']; W.each=lambda:I.main(['off']); turn('switched off while it waits for a claim',0,[]); I.main(['on'])
W.each=lambda:W.held.clear(); turn('it waits for the claim, and then goes in',1,['installed']); W.each=None
e=events()[-1]; assert (e['from'],e['to'],e['changes'])==(A,C,['three','two']),e
assert C in git(T+'/hub.git','show','main-candidate:flake.nix') and I.read('base',{})['/sys-'+C[:4]]['forgerie']==C
turn('nothing more to do',0,[])
W.checked=D; W.end='STOP: another one holds the claim'; turn('it stops before anything changed',1,['error'],1); assert D not in I.read('back',{})
W.end='BACK: the version before runs'; W.landing=['x']; W.each=lambda:W.landing.clear(); turn('it waits for a landing; the new one goes back',1,['went-back'],1); W.each=None
turn('a version that went back is not tried again',0,[]); assert C in git(T+'/hub.git','show','main-candidate:flake.nix')
W.end='GOOD: it runs'; W.checked=commit(T+'/rs','a','five'); turn('the next one goes in',1,['installed']); I.main(['status']); print('ALL GOOD')
