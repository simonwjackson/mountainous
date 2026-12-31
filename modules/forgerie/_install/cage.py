# What once.py and long.py share: a stand-in for the model, which says what a message tells it to (`@@TRIAL[steps]`), and a server on the copy of the
# store. install.py puts this in front of either, and once.sh runs it in its cage with OLD NEW: no network, nothing of the real store.
import functools; print=functools.partial(print,flush=True)
import http.server,json,os,re,socket,sqlite3,subprocess,sys,threading,time
T='/var/lib/forgerie'; BAD=[]
def text(i): c=i.get('content') or ''; return c if isinstance(c,str) else ''.join(x.get('text','') for x in c)
class Model(http.server.BaseHTTPRequestHandler):
    def log_message(self,*a): pass
    def do_GET(self):
        b=json.dumps({'models':[{'slug':'claude-opus-5-6','supported_reasoning_levels':['low','high'],'context_window':200000,'max_output_tokens':64000}]}).encode(); self.send_response(200); self.send_header('content-type','application/json'); self.send_header('content-length',str(len(b))); self.end_headers(); self.wfile.write(b)
    def do_POST(self):
        q=json.loads(self.rfile.read(int(self.headers['content-length']))); inp=q.get('input') or []; at=max((n for n,i in enumerate(inp) if i.get('role')=='user' and '@@TRIAL[' in text(i)),default=-1); step={'say':'Noted'}; n=-1
        if at>=0 and 'name' not in str(q.get('instructions'))[:22]:
            t=text(inp[at])
            try: steps=json.JSONDecoder().raw_decode(t[t.rindex('@@TRIAL')+7:])[0]
            except ValueError: steps=[]   # a real chat that talks about this very text
            if any(x.get('name')=='wants_change' for x in q.get('tools') or []): steps=[{'tool':'wants_change','args':{}}]
            n=sum(i.get('type')=='function_call_output' for i in inp[at:]); step=steps[n] if n<len(steps) and inp[-1].get('role')!='assistant' else step
            
        self.send_response(200); self.send_header('content-type','text/event-stream'); self.end_headers(); me=f'{time.time_ns()}'; idx={'output_index':0}
        def ev(t,**k): self.wfile.write(f'event: {t}\ndata: {json.dumps(dict(type=t,**k))}\n\n'.encode()); self.wfile.flush()
        try:
            r={'id':'r'+me,'object':'response','status':'in_progress','output':[]}; ev('response.created',response=r)
            if 'tool' in step:
                a=json.dumps(step['args']); it={'type':'function_call','id':'fc'+me,'call_id':'call'+me,'name':step['tool'],'arguments':''}; ev('response.output_item.added',item=it,**idx); ev('response.function_call_arguments.delta',item_id=it['id'],delta=a,**idx); ev('response.function_call_arguments.done',item_id=it['id'],arguments=a,**idx); it={**it,'arguments':a,'status':'completed'}
            else:
                it={'type':'message','id':'m'+me,'role':'assistant','status':'in_progress','content':[]}; w=step['say']+'-DONE'; ev('response.output_item.added',item=it,**idx); ev('response.content_part.added',content_index=0,item_id=it['id'],part={'type':'output_text','text':'','annotations':[]},**idx)
                for c in w[:1],w[1:]: ev('response.output_text.delta',content_index=0,item_id=it['id'],delta=c,**idx); time.sleep(step.get('slow',0)/2)
                it={**it,'status':'completed','content':[{'type':'output_text','text':w,'annotations':[]}]}
            ev('response.output_item.done',item=it,**idx); ev('response.completed',response={**r,'status':'completed','usage':{'input_tokens':10,'output_tokens':10,'total_tokens':20,'input_tokens_details':{'cached_tokens':0}}})
        except OSError: pass   # the restart cut it
srv=http.server.ThreadingHTTPServer(('127.0.0.1',4498),Model); srv.daemon_threads=True; threading.Thread(target=srv.serve_forever,daemon=True).start()
import hashlib,signal
OLD,NEW=sys.argv[1:]; D=T; H='/tmp/h'; os.makedirs(H+'/.config/forgerie-rs'); os.makedirs(H+'/agent'); tok='trialtoken0123456789trialtoken0123456789'; open(H+'/.config/forgerie-rs/token','w').write(tok+'\n'); os.chmod(H+'/.config/forgerie-rs/token',0o600)
json.dump({'baseUrl':'http://127.0.0.1:4498','apiKey':'none'},open(H+'/agent/cliproxyapi.json','w')); json.dump({'models':[{'id':'claude-opus-5-6','reasoning':True}]},open(H+'/agent/cliproxyapi-models.json','w'))
E={'PATH':os.environ['PATH'],'HOME':H,'FORGERIE_LISTEN':'127.0.0.1:4551','FORGERIE_SERVER':'127.0.0.1:4551','FORGERIE_DATA_DIR':D,'FORGERIE_AGENT_DIR':H+'/agent'}
def ok(n,x,more=''): print('  ok:' if x else '  FAILED:',n,more); x or BAD.append(n)
def db(q,*a):
    c=sqlite3.connect(f'file:{D}/server.sqlite?mode=ro',uri=True,timeout=10); c.row_factory=sqlite3.Row
    try: return [dict(r) for r in c.execute(q,a)]
    finally: c.close()
def has(t): return bool(db("select 1 from sqlite_master where type='table' and name=?",t))
def until(f,s):
    e=time.time()+s
    while time.time()<e:
        try:
            if (r:=f()): return r
        except (OSError,sqlite3.Error,ValueError,IndexError,KeyError): pass
        time.sleep(.5)
def said(x):
    """All words of an entry, whatever its shape."""
    return ' '.join(said(v) for v in x.values()) if isinstance(x,dict) else ' '.join(map(said,x)) if isinstance(x,list) else x if isinstance(x,str) else ''
def old_time(e):
    """A tool line whose `meta` is a running time and nothing else, with it as versions before 7da31eb3d write it: "1 min 9 s" is "1m 09s", "1 h 5 min" is "1h 05m"."""
    m=e.get('kind')=='tool' and isinstance(e.get('meta'),str) and re.fullmatch(r'([0-9]+) (min|h) ([0-9]{1,2}) (s|min)',e['meta'])
    return {**e,'meta':f'{m[1]}{m[2][0]} {int(m[3]):02}{m[4][0]}'} if m and (m[2],m[4]) in(('min','s'),('h','min')) else e
def mark(e): w=said(e); return len(w),hashlib.md5(w.encode()).digest()[:8]
class Server:
    def __init__(s,pkg,name):
        s.name=name; s.log='/tmp/log-'+name.replace(' ','-'); t=time.time(); b=db('pragma user_version')[0]['user_version']; print(f'== {name}'); s.p=subprocess.Popen([pkg+'/bin/forgerie-server'],env=E,stdout=open(s.log,'w'),stderr=subprocess.STDOUT,start_new_session=True)
        while time.time()-t<300 and subprocess.run([pkg+'/bin/forgerie-server','ready'],env=E,capture_output=True).returncode and s.p.poll() is None: time.sleep(.2)
        ok('it starts on the store',s.p.poll() is None,f'after {time.time()-t:.1f} s, step {b} -> {db("pragma user_version")[0]["user_version"]}'); 
        if s.p.poll() is not None: print(open(s.log).read()[-900:]); sys.exit('NOT GOOD')
        ok('the database is whole',db('pragma quick_check')[0]['quick_check']=='ok' and not db('pragma foreign_key_check'))
    def link(s):
        c=socket.create_connection(('127.0.0.1',4551),5); c.settimeout(300); f=c.makefile('rwb'); f.write((json.dumps({'type':'hello','version':26,'token':tok})+'\n').encode()); f.flush(); return c,f
    def tell(s,**m):
        c,f=s.link(); m={'clientId':f'c{time.time_ns()}',**m}; f.write((json.dumps(m)+'\n').encode()); f.flush()
        for l in f:
            r=json.loads(l)
            if r['type'] in('ack','error'): c.close(); return r
    def read(s):
        c,f=s.link(); got={}; s.says={}; s.told={}   # told: to the letter; says: with a running time in one form
        for i in sorted(r['id'] for r in db('select id from sessions')):
            f.write((json.dumps({'type':'history','sessionId':i,'limit':4294967295,'whole':True})+'\n').encode()); f.flush()
            for l in f:
                m=json.loads(l); e=m.get('event',m)
                if e.get('type')=='history' and e.get('sessionId')==i: got[i]=e.get('total'); x=e.get('entries') or []; s.told[i]=[*map(mark,x)]; s.says[i]=[mark(old_time(y)) for y in x]; break
                if e.get('type')=='error' and e.get('sessionId')==i: got[i]=str(e)[:100]; break
        c.close(); return got
    def off(s):
        ok('it is still up',s.p.poll() is None); os.kill(s.p.pid,signal.SIGTERM); s.p.wait(90); bad=[l[:200] for l in open(s.log) if re.search('panic|corrupt|malformed|no such column|no such table',l)]; ok('no bad line in its log',not bad,str(bad[:3]))
def same(name,a,b): less={k:(a[k],b.get(k)) for k in a if not isinstance(b.get(k),int) or b[k]<a[k]}; ok(f'{name}: {len(b)} chats, {sum(v for v in b.values() if isinstance(v,int))} entries, none with fewer than before',not less,str(list(less.items())[:4]))
def entries(c):
    with sqlite3.connect(f'file:{D}/sessions/{c}/state.sqlite?mode=ro',uri=True,timeout=5) as d: return ' '.join(r[0] for r in d.execute('select record from entries order by rowid desc limit 40'))   # a journal can have 3 GB
def flow(c): return (db('select * from session_flows where session_id=?',c) or [{}])[0]
def turn(s,tag,c=None):
    t=f'#{tag}\n@@TRIAL{json.dumps([{"say":tag}])}'; r=s.tell(type='create_session',text=t,model='cliproxyapi/claude-opus-5-6',thinking='') if not c else s.tell(type='prompt',sessionId=c,text=t); i=c or (r.get('outcome') or {}).get('sessionId'); ok(f'a turn, {tag}',i and r.get('type')=='ack' and (r.get('outcome') or {}).get('kind')!='refused' and until(lambda:tag+'-DONE' in entries(i),60),'' if r.get('type')=='ack' else str(r)[:200]); return i
