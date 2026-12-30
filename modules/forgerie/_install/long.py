# The long trial, there and back, twice: the version that runs, the new one, the one that runs, the new one, and once more the one that runs. After cage.py.
# Each writes in a chat of before and in the chats that the others made, and has to find all words of the others: in the journals, in what the
# server tells, and in every table of the database, so that a table of a new store step is looked at too.
PASSING={'said','claims','deleting','queued','watch','trigger_claims','trigger_marks','land_waits','needs_aside','deploy_marks','deploys','notifiers','automation_checks','processes','sqlite_sequence'}   # these come and go by themselves; `said` until the journal has his message
PLACES={'exchanges.due'}   # so does a time that is over
def journals():
    """Each entry of each chat, as it is kept: its size, and what is in it where the chat is under 30 MB. All of them together are over 10 GB."""
    out={}
    for c in (r['id'] for r in db('select id from sessions')):
        f=f'{D}/sessions/{c}/state.sqlite'; small=os.path.getsize(f)<30<<20
        with sqlite3.connect(f'file:{f}?mode=ro',uri=True,timeout=10) as d: out[c]={i:(n,small and hashlib.md5(str(x).encode()).digest()[:8]) for i,n,x in d.execute(f'select rowid,octet_length(record),{"record" if small else "0"} from entries')}
    return out
def leaves(v,at=''):
    """Where words stand in a value: a column's text, or each text in its JSON. Lists count as one place."""
    if isinstance(v,str) and v[:1] in('{','['):
        try: v=json.loads(v)
        except ValueError: pass
    if isinstance(v,dict): return {p:w for k,x in v.items() for p,w in leaves(x,f'{at}.{k}').items()}
    if isinstance(v,list): return {at:json.dumps(v)} if v else {}
    return {at:v} if isinstance(v,str) and v else {}
def tables():
    out={}
    for t in (r['name'] for r in db("select name from sqlite_master where type='table'")):
        if t in PASSING: continue
        key=[r['name'] for r in db(f'pragma table_info("{t}")') if r['pk']]; out[t]={}
        for r in db(f'select {"rowid as rowid_," if not key else ""}* from "{t}"'):
            k=tuple(r[x] for x in key or ['rowid_']); out[t][k]={p:w for c,v in r.items() if c not in key for p,w in leaves(v,c).items()}
    return out
class Before: pass
def look(s,b):
    """What this version finds of what was there before it began."""
    a=Before(); a.count=s.read(); a.says=s.says; a.journals=journals(); a.tables=tables()
    ok('every chat is read',all(isinstance(v,int) for v in a.count.values()),f'{len(a.count)} chats, {sum(v for v in a.count.values() if isinstance(v,int))} entries')
    if not b: return a
    same(s.name,b.count,a.count)
    kept=lambda h,g: g and h[0]==g[0] and (not h[1] or not g[1] or h[1]==g[1]); n=[(c,i) for c,x in b.journals.items() for i,h in x.items() if not kept(h,a.journals.get(c,{}).get(i))]; ok('each entry is kept as it was',not n,str(n[:4]) if n else f'{sum(map(len,b.journals.values()))} entries')
    n=[]; more=0
    for c,x in b.says.items():
        for i,w in enumerate(x):
            v=a.says.get(c,[])[i] if i<len(a.says.get(c,[])) else (0,b'')
            if v[0]>w[0]: more+=1   # another version may add to what it tells
            elif v!=w: n.append((c,i,w[0],v[0]))
    ok('and says what it said',not n,f'{len(n)} say less or something else: {n[:4]}' if n else f'{sum(w[0] for x in b.says.values() for w in x)} letters, {more} entries say more')
    n=[(t,k,p) for t,x in b.tables.items() for k,y in x.items() for p in y if p not in a.tables.get(t,{}).get(k,{}) and f'{t}.{p}' not in PLACES]; by={}; [by.setdefault(f'{t}.{p}',[]).append(k) for t,k,p in n]; ok('no words are gone from the database',not n,str({p:(len(k),k[0]) for p,k in by.items()})[:700] if n else f'{len(b.tables)} tables, {sum(len(y) for x in b.tables.values() for y in x.values())} places')
    return a
def doc(c):
    p=db('select cwd from sessions where id=?',c)[0]['cwd']+'/trial.txt'; open(p,'w').write('one\ntwo\nthree\nfour\n'); return p
def steps(tag,*a): return f'#{tag}\n@@TRIAL{json.dumps([*a,{"say":tag}])}'
def new(s,tag,*a):
    r=s.tell(type='create_session',text=steps(tag,*a),model='cliproxyapi/claude-opus-5-6',thinking=''); i=(r.get('outcome') or {}).get('sessionId'); ok(f'a new chat, {tag}',i and until(lambda:tag+'-DONE' in entries(i),60),str(r)[:200] if not i else ''); return i
def write(s,tag):
    """What this version writes: a turn in a chat of before and in each made one, a chat with a thread, a question at a line, a snoozed and an archived chat."""
    for c in [x,*MADE]: turn(s,f'{tag}in{([x,*MADE]).index(c)}',c)
    th=lambda **a:{'tool':'thread','args':a}; c=new(s,tag,th(action='create',name=f'Trial {tag}',purpose='For the trial',status='Begun',left=[f'Colour of {tag}\nWhat explains {tag}','Size'],settled=[f'{tag} is agreed'])); t=until(lambda:[r for r in db('select data from threads where session_id=?',c)],20); ok('its thread is kept',t and f'Colour of {tag}' in t[0]['data'])
    r=s.tell(type='ask_line',sessionId=c,file={'path':doc(c)},place={'first':2,'last':3,'text':'two\nthree'},words=f'#line{tag}\n@@TRIAL[{{"say":"line{tag}"}}]'); ok('a question at a line has its answer',until(lambda:[q for q in db('select * from talk_turns where session_id=?',c) if q['state']=='done'],90),str(r)[:200])
    z=new(s,tag+'snoozed'); s.tell(type='snooze_chat',sessionId=z,until=FAR); ok('a chat is snoozed',flow(z).get('snoozed')==FAR); q=new(s,tag+'archived'); s.tell(type='archive',sessionId=q); ok('a chat is archived',until(lambda:flow(q).get('archived_at'),20)); MADE.append(c); SNOOZED.append(z); ARCHIVED.append(q)
def left():
    ok('what was snoozed still is',all(flow(c).get('snoozed')==FAR for c in SNOOZED)); ok('what was archived still is',all(flow(c).get('archived_at') for c in ARCHIVED))
MADE=[]; SNOOZED=[]; ARCHIVED=[]; FAR=int(time.time())+86400*3; b=None
x=db("select s.id from sessions s join session_flows f on f.session_id=s.id where f.archived_at=0 and f.snoozed=0 ")
x=min((r['id'] for r in x if len(entries(r['id']))>4000),key=lambda c:os.path.getsize(f'{D}/sessions/{c}/state.sqlite'))   # a chat of before, a small one
for pkg,name in((OLD,'the old one'),(NEW,'the new one'),(OLD,'back: the old one'),(NEW,'forward: the new one'),(OLD,'back once more')):
    s=Server(pkg,name); time.sleep(5); look(s,b); left(); write(s,'r'+str(len(MADE))); time.sleep(3); b=look(s,None); s.off()
r=[c for c in ARCHIVED if not isinstance(b.count.get(c),int)]; ok('the archived chats are whole',not r)
print('ALL GOOD' if not BAD else f'NOT GOOD: {BAD}')
