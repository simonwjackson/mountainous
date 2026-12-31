# The long trial, there and back, twice: the version that runs, the new one, the one that runs, the new one, and once more the one that runs. After cage.py.
# Each writes in a chat of before and in the chats that the others made, and has to find all words of the others: in the journals, in what the
# server tells, and in every table of the database, so that a table of a new store step is looked at too.
# Tables that hold nothing of what somebody said: they come and go by themselves.
PASSING={'claims','deleting','watch','trigger_claims','trigger_marks','land_waits','needs_aside','deploy_marks','deploys','notifiers','automation_checks','processes','sqlite_sequence'}
WAY={'said','queued'}   # his messages on their way: a row goes once the chat's journal has the message, and not before. A `wake` is Forgerie's own; its run keeps it
MAY={'sessions.outcome','waits.state','exchanges.due'}   # they tell where a thing stands (`due`: the id of the chat that has to answer), never what somebody said
NUMBERS={'session_flows':('archived_at','snoozed','pin','group_id','placed')}   # what he did with a chat, though it is no text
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
            k=tuple(r[x] for x in key or ['rowid_']); out[t][k]={p:w for c,v in r.items() if c not in key for p,w in leaves(str(v or '') if c in NUMBERS.get(t,()) else v,c).items()}
    return out
class Before: pass
def files():
    """What he and the agents gave: names and sizes."""
    return {os.path.join(d,n)[len(D):]:os.path.getsize(os.path.join(d,n)) for k in('attachments','kept') for d,_,x in os.walk(f'{D}/{k}') for n in x}
def carried(chat,text,given=''):
    """Is this message of his in the queue, on its way, or in the journal: all of it as he wrote it, with its files?"""
    ids=re.findall(r'"id": ?"([^"]+)"',given)
    for r in db("select text,files from queued where session_id=? union all select json_extract(command,'$.text'),command from said where session_id=? and command<>''",chat,chat):
        if r['text']==text and all(i in r['files'] for i in ids): return True
    with sqlite3.connect(f'file:{D}/sessions/{chat}/state.sqlite?mode=ro',uri=True,timeout=10) as d:
        for (x,) in d.execute('select record from entries order by rowid desc limit 400'):
            if '"pi.user"' not in x: continue
            for m in json.loads(x).get('model') or []:
                c=m.get('content'); said=[c] if isinstance(c,str) else [q.get('text') for q in c or []]
                if (text in said or ids and any((q or '').startswith(text+'\n') for q in said)) and all(i in x for i in ids): return True
def differ(b,a):
    """The entries that are not told as before: chat, place, letters before and now. One that says more counts too."""
    return [(c,i,w[0],v[0]) for c,x in b.items() for i,w in enumerate(x) for v in [a[c][i] if i<len(a.get(c,[])) else (0,b'')] if v!=w]
def compare(name,b,a):
    """Is all that was there (b) still there, and does it say the same (a)?"""
    same(name,b.count,a.count)
    kept=lambda h,g: g and h[0]==g[0] and (not h[1] or not g[1] or h[1]==g[1]); n=[(c,i) for c,x in b.journals.items() for i,h in x.items() if not kept(h,a.journals.get(c,{}).get(i))]; ok('each entry is kept as it was',not n,str(n[:4]) if n else f'{sum(map(len,b.journals.values()))} entries')
    n=differ(b.says,a.says); ok('and says what it said',not n,f'{len(n)} say something else: {n[:4]}' if n else f'{sum(w[0] for x in b.says.values() for w in x)} letters')
    gone={}; other={}; may={}; lost=[]
    for t,x in b.tables.items():
        for k,y in x.items():
            z=a.tables.get(t,{}).get(k,{})
            if t in WAY: lost+=[(t,y.get('session_id') or k[0],w[:60]) for p,w in y.items() if p.split('.')[-1]=='text' and y.get('command.type')!='wake' and z!=y and not carried(y.get('session_id') or k[0],w,y.get('files') or y.get('command.files') or '')]; continue
            if t=='session_flows' and 'snoozed' in y and int(y['snoozed'])<=time.time(): y={**y}; y.pop('snoozed')   # its time came
            if t=='doc_words':   # it follows its file; his lines have to stay in it, but where an agent wrote over them
                n=[w for w in json.loads(y.get('words.wrote','[]')) if w not in z.get('text','')]; n and k[0] not in {d['b'] for d in DRAFTS if d['over']} and gone.setdefault('doc_words',[]).append((k,n)); continue
            for p,w in y.items():
                if z.get(p)!=w: (may if f'{t}.{p}' in MAY else other if p in z else gone).setdefault(f'{t}.{p}',[]).append((k,w[:50],z.get(p,'')[:50]))
    print('   changed where it may:',{p:len(v) for p,v in may.items()} or 'nowhere')
    tell=lambda d: str({p:(len(v),v[0]) for p,v in d.items()})[:1500]
    ok('no words are gone from the database',not gone,tell(gone) if gone else f'{len(b.tables)} tables, {sum(len(y) for x in b.tables.values() for y in x.values())} places'); ok('and none say something else',not other,tell(other) if other else '')
    ok('his messages on their way are in the queue or in their journal',not lost,str(lost[:4]) if lost else f'{sum(len(b.tables.get(t,{})) for t in WAY)} rows')
    n=[(f,v,a.files.get(f)) for f,v in b.files.items() if a.files.get(f)!=v]; ok('all files are there, with their sizes',not n,str(n[:4]) if n else f'{len(b.files)} files')
def look(s,b):
    """What this version finds of what was there before it began."""
    a=Before(); a.count=s.read(); a.says=s.says; a.told=s.told; a.journals=journals(); a.tables=tables(); a.files=files()
    ok('every chat is read',all(isinstance(v,int) for v in a.count.values()),f'{len(a.count)} chats, {sum(v for v in a.count.values() if isinstance(v,int))} entries')
    if b: compare(s.name,b,a)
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
def save(s,chat,p,more):
    """He opens the file on its page, writes a line below and saves."""
    c,f=s.link(); f.write((json.dumps({'type':'open_doc','watch':'w','path':p,'sessionId':chat})+'\n').encode()); f.flush(); r={}
    for l in f:
        m=json.loads(l)
        if m['type']=='doc': f.write((json.dumps({'type':'save_doc','clientId':f'e{time.time_ns()}','path':p,'revision':m['doc']['revision'] if 'doc' in m else m['revision'],'text':open(p).read()+more+'\n'})+'\n').encode()); f.flush(); break
        if m['type']=='error': r=m; break
    for l in f:
        r=json.loads(l)
        if r['type'] in('ack','error'): break
    c.close(); until(lambda:more in open(p).read(),10); return str(r)[:300]
def edit(s,tag):
    """An edit of his in a project's file that is in no commit."""
    p=f'{PROJECT}/{tag}.md'; open(p,'w').write('of the project\n'); [subprocess.run(['git','-C',PROJECT,*a],check=True,capture_output=True) for a in(('add',p),('-c','user.name=t','-c','user.email=t@t','commit','-qm',tag,'--',p))]
    r=save(s,x,p,f'his words, {tag}'); ok('an edit of his is kept, in no commit',until(lambda:[e for e in db('select * from doc_edits where path=?',p) if tag in e['text']],20),r if not db('select 1 from doc_edits where path=?',p) else ''); EDITS.append((p,tag))
def drafts(s,tag):
    """His words in drafts of a chat's own folder, on pages that are closed again. In one that the other version made he writes on; over another an
    agent writes what it had read before: then his words have to come back beside it."""
    for d in DRAFTS:
        if d['made']!=s.name.split(': ')[-1] and not d['seen']: d['seen']=True; save(s,d['chat'],d['a'],f'more of his, {tag}'); d['words'].append(f'more of his, {tag}'); open(d['b'],'w').write('of the agent\n'); d['over']=True
    chat=MADE[-1]; at=db('select cwd from sessions where id=?',chat)[0]['cwd']; d={'chat':chat,'a':f'{at}/{tag}a.md','b':f'{at}/{tag}b.md','words':[f'his line a, {tag}'],'lost':f'his line b, {tag}','over':False,'back':False,'seen':False,'made':s.name.split(': ')[-1],'row':STEP}
    for p,w in((d['a'],d['words'][0]),(d['b'],d['lost'])): open(p,'w').write('of the agent\n'); r=save(s,chat,p,w); ok('his words are in a draft'+(', and known' if STEP and s.name.endswith('the new one') else ''),w in open(p).read() and (not(STEP and s.name.endswith('the new one')) or until(lambda:w in db('select text from doc_words where path=?',p)[0]['text'],20)),r if w not in open(p).read() else '')
    DRAFTS.append(d)
def aside(d):
    """Is what an agent wrote over beside it for him: on a card of the chat, or in a file of its own, in the chat's folder or in the store's `unsaved`?"""
    if any(d['lost'] in w for t,x in tables().items() if t!='doc_words' for y in x.values() for w in y.values()): return True
    return any(d['lost'] in open(os.path.join(a,n),errors='replace').read() for top in(os.path.dirname(d['b']),D+'/unsaved') for a,_,b in os.walk(top) for n in b if n.endswith('.md') and os.path.join(a,n)!=d['b'])
def drafts_left(s):
    new=s.name.endswith('the new one')
    for d in DRAFTS:
        text=open(d['a']).read(); ok('all his words are in the draft',all(w in text for w in d['words']),d['a'] if not all(w in text for w in d['words']) else '')
        if not d['row'] or d['made']!='the new one': continue
        q=lambda p:(db('select text from doc_words where path=?',p) or [{'text':''}])[0]['text']
        ok('and in the row',until(lambda:all(w in q(d['a']) for w in (d['words'] if new else d['words'][:1])),20))
        if not d['over']: ok('the other draft has its row',d['lost'] in q(d['b']))
        elif new or d['back']: d['back']=True; ok('what an agent wrote over is put aside for him',until(lambda:aside(d),30))   # the row may go then
        else: ok('the row keeps what an agent wrote over',d['lost'] in q(d['b']))
def queue(s,tag):
    """A message that waits while a turn runs, as the server stops."""
    c=s.tell(type='create_session',text=f'#{tag}busy\n@@TRIAL'+json.dumps([{'tool':'bash','args':{'command':'sleep 40'}},{'say':tag+'busy'}]),model='cliproxyapi/claude-opus-5-6',thinking='')['outcome']['sessionId']; until(lambda:'sleep 40' in entries(c),30)
    s.tell(type='upload',sessionId=c,id=tag+'file',name=tag+'.txt',mime='text/plain',data='aGlz'); r=s.tell(type='queue',sessionId=c,text=steps(tag+'queued'),files=[tag+'file']); ok('a message waits in the queue',until(lambda:db('select 1 from queued where session_id=?',c),10),str(r)[:200]); QUEUED.append((c,tag+'queued'))
def left(s):
    drafts_left(s)
    for c,t in QUEUED: ok(f'the message that waited is said with its file and answered, {t}',until(lambda:t+'-DONE' in entries(c) and carried(c,steps(t),'"id":"'+t.replace('queued','file')+'"'),150))
    n=[p for p,t in EDITS if t not in open(p).read() or not any(t in e['text'] for e in db('select * from doc_edits where path=?',p))]; ok('his edits are in their files, and known',not n,str(n) if n else '')
    ok('what was snoozed still is',all(flow(c).get('snoozed')==FAR for c in SNOOZED)); ok('what was archived still is',all(flow(c).get('archived_at') for c in ARCHIVED))
MADE=[]; SNOOZED=[]; ARCHIVED=[]; QUEUED=[]; EDITS=[]; DRAFTS=[]; PROJECT='/tmp/trial-project'; os.makedirs(PROJECT); subprocess.run(['git','init','-q','-b','main',PROJECT],check=True)
with sqlite3.connect(f'{D}/server.sqlite') as d: v=json.loads(d.execute('select value from settings').fetchone()[0]); v['projects'].append({'name':'trial','path':PROJECT,'base':'main','problem':'','playbook':''}); d.execute('update settings set value=?',(json.dumps(v),))
d.close(); FAR=int(time.time())+86400*3; b=None; TOLD={}
x=db("select s.id from sessions s join session_flows f on f.session_id=s.id where f.archived_at=0 and f.snoozed=0 ")
x=min((r['id'] for r in x if len(entries(r['id']))>4000),key=lambda c:os.path.getsize(f'{D}/sessions/{c}/state.sqlite'))   # a chat of before, a small one
for pkg,name in((OLD,'the old one'),(NEW,'the new one'),(OLD,'back: the old one'),(NEW,'forward: the new one'),(OLD,'back once more')):
    s=Server(pkg,name); time.sleep(5); STEP=has('doc_words'); a=look(s,b); left(s)
    if pkg in TOLD: n=differ(TOLD[pkg],a.told); ok('it tells to the letter what it told when it ran before',not n,f'{len(n)} differ: {n[:4]}' if n else f'{sum(map(len,TOLD[pkg].values()))} entries')
    t='r'+str(len(MADE)); write(s,t); edit(s,t); drafts(s,t); time.sleep(3); b=look(s,None); TOLD[pkg]=b.told; queue(s,t); b.tables=tables(); s.off()
r=[c for c in ARCHIVED if not isinstance(b.count.get(c),int)]; ok('the archived chats are whole',not r)
print('ALL GOOD' if not BAD else f'NOT GOOD: {BAD}')
