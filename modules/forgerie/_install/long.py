# The long trial: every chat, read by the version that runs, by the new one, by the one that runs again, and by the new one again. On a snapshot, in
# the cage of once.sh: no network, no other machine, nothing of the real store. long.py OLD NEW; its last line is ALL GOOD, or NOT GOOD and why.
import json,os,re,signal,socket,sqlite3,subprocess,sys,time
OLD,NEW=sys.argv[1:]; D='/var/lib/forgerie'; H='/tmp/h'; TOKEN='trialtoken0123456789trialtoken0123456789'; BAD=[]
os.makedirs(H+'/.config/forgerie-rs'); os.makedirs(H+'/agent'); open(H+'/.config/forgerie-rs/token','w').write(TOKEN+'\n'); os.chmod(H+'/.config/forgerie-rs/token',0o600)
json.dump({'baseUrl':'http://127.0.0.1:9','apiKey':'none'},open(H+'/agent/cliproxyapi.json','w')); json.dump({'models':[{'id':'claude-opus-5-6','reasoning':True}]},open(H+'/agent/cliproxyapi-models.json','w'))
E={'PATH':os.environ['PATH'],'HOME':H,'FORGERIE_LISTEN':'127.0.0.1:4551','FORGERIE_SERVER':'127.0.0.1:4551','FORGERIE_DATA_DIR':D,'FORGERIE_AGENT_DIR':H+'/agent'}
net=[l.split(':')[0].strip() for l in open('/proc/net/dev') if ':' in l]
if net!=['lo'] or os.path.exists('/var/lib/agents'): sys.exit(f'NOT GOOD: the cage is open: {net}')
def db(q):
    c=sqlite3.connect(f'file:{D}/server.sqlite?mode=ro',uri=True,timeout=5); r=c.execute(q).fetchall(); c.close(); return r
def go(pkg,name):
    """How many entries each chat has, as this version tells it."""
    t=time.time(); step=db('pragma user_version')[0][0]; log='/tmp/log-'+name.replace(' ','-'); got={}
    p=subprocess.Popen([pkg+'/bin/forgerie-server'],env=E,stdout=open(log,'w'),stderr=subprocess.STDOUT,start_new_session=True)
    while time.time()-t<150 and subprocess.run([pkg+'/bin/forgerie-server','ready'],env=E,capture_output=True).returncode and p.poll() is None: time.sleep(.2)
    took=time.time()-t
    try:
        c=socket.create_connection(('127.0.0.1',4551),5); c.settimeout(60); f=c.makefile('rwb')
        def send(m): f.write((json.dumps(m)+'\n').encode()); f.flush()
        send({'type':'hello','version':26,'token':TOKEN})
        for l in f:
            m=json.loads(l)
            if m['type']=='error': BAD.append(f'{name}: {l[:200]}')
            if m['type'] in('chats','error'): break
        for s in sorted(r[0] for r in db('select id from sessions')):
            send({'type':'history','sessionId':s,'limit':4294967295,'whole':True})
            for l in f:
                m=json.loads(l); e=m.get('event',m)
                if e.get('sessionId')==s and e.get('type') in('history','error'):
                    if e['type']=='history': got[s]=e.get('total')
                    break
    except (OSError,ValueError) as x: BAD.append(f'{name}: no answer: {x}')
    alive=p.poll() is None; alive and os.killpg(p.pid,signal.SIGTERM); p.wait(90); chats=[r[0] for r in db('select id from sessions')]; whole=db('pragma quick_check')[0][0]
    odd=[q[:160] for q in open(log).read().splitlines() if re.search('panic|corrupt|malformed',q)]; lost=[s for s in chats if not isinstance(got.get(s),int)]
    print(f'{name}: ready after {took:.1f} s, step {step} -> {db("pragma user_version")[0][0]}, database {whole}, {len(got)} of {len(chats)} chats read, {sum(v or 0 for v in got.values())} entries',flush=True)
    for bad,why in((not alive,'it fell'),(whole!='ok','the database is not whole'),(lost,f'not read: {lost[:5]}'),(odd,f'its log: {odd[:3]}')): bad and BAD.append(f'{name}: {why}')
    return got
first=go(OLD,'the old one'); before=first
for pkg,name in((NEW,'the new one'),(OLD,'the old one again'),(NEW,'the new one again')):
    now=go(pkg,name); less=[s for s,n in before.items() if not isinstance(now.get(s),int) or now[s]<(n or 0)]; less and BAD.append(f'{name}: {len(less)} chats with fewer entries: {less[:5]}'); before=now
first or BAD.append('no chat was there')
print('NOT GOOD: '+' | '.join(BAD) if BAD else 'ALL GOOD',flush=True)
