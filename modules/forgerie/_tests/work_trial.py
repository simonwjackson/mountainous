# Work under way while forgerie-update puts a version in: work_trial.py UPDATE.PY TRIAL-FOLDER STORE SYSTEM WANTED-CODE. Called by update-trial.sh, as root.
# A made-up model (Responses API, port 4498) makes the agents do the steps that a prompt names in its line "@@<json>"; each command writes down that it ran.
import http.server,json,os,re,socket,sqlite3,subprocess,sys,threading,time
SRC,R,T,KIND,CODE=sys.argv[1:]; OUT=f'{T}/ran-{KIND}'; os.makedirs(OUT); os.chmod(OUT,0o777); ASKED=[]; BAD=[]
def text(i): c=i.get('content') or ''; return c if isinstance(c,str) else ''.join(x.get('text','') for x in c)
class Model(http.server.BaseHTTPRequestHandler):
    def log_message(self,*a): pass
    def do_GET(self):
        b=json.dumps({'models':[{'slug':'claude-opus-5-6','supported_reasoning_levels':['low','high'],'context_window':200000,'max_output_tokens':64000}]}).encode(); self.send_response(200); self.send_header('content-type','application/json'); self.send_header('content-length',str(len(b))); self.end_headers(); self.wfile.write(b)
    def do_POST(self):
        q=json.loads(self.rfile.read(int(self.headers['content-length']))); inp=q.get('input') or []; at=max((n for n,i in enumerate(inp) if i.get('role')=='user' and '@@' in text(i)),default=-1); step={'say':'Noted'}; n=-1
        if at>=0 and 'name' not in str(q.get('instructions'))[:22]:
            steps=json.loads(re.search(r'@@(\[.*\])',text(inp[at]))[1]); n=sum(i.get('type')=='function_call_output' for i in inp[at:]); step=steps[n] if n<len(steps) and inp[-1].get('role')!='assistant' else step
            tag=re.search(r'#(\w+)',text(inp[at]))[1]; ASKED.append((tag,n)); 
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
def tell(tag,steps):
    """A new chat with that prompt, as an app makes it; its id, once the server says that it has it."""
    s=socket.create_connection(('127.0.0.1',4499),5); s.settimeout(20); f=s.makefile('rwb')
    for m in({'type':'hello','version':25,'token':open(T+'/home/.config/forgerie-rs/token').read().strip()},{'type':'create_session','clientId':f'{KIND}-{tag}','text':f'#{tag}\n@@{json.dumps(steps)}','model':'cliproxyapi/claude-opus-5-6','thinking':''}): f.write((json.dumps(m)+'\n').encode())
    f.flush()
    for l in f:
        m=json.loads(l)
        if m['type'] in('ack','error'): s.close(); return m['outcome']['sessionId'] if m.get('outcome',{}).get('sessionId') else sys.exit(f'{tag}: {l[:300]}')
def lines(n):
    try: return open(f'{OUT}/{n}').read().split()
    except OSError: return []
def rows(db,q,*a):
    try:
        with sqlite3.connect(f'file:{T}/{db}?mode=ro',uri=True,timeout=5) as c: return c.execute(q,a).fetchall()
    except sqlite3.Error as e: return []
def said(chat,w): return sum(f'{w}-DONE' in r[0] and '"assistant"' in r[0] for r in rows(f'sessions/{chat}/state.sqlite','select record from entries'))
def until(what,f,s=90):
    e=time.time()+s
    while not f() and time.time()<e: time.sleep(.5)
    return check(what,f())
def check(what,ok,more=''): print('  ok: '+what if ok else f'  FAILED: {what} {more}',flush=True); ok or BAD.append(what); return ok
def bash(n,s): return {'tool':'bash','args':{'command':f'echo start $$ >>{OUT}/{n}; sleep {s}; echo end >>{OUT}/{n}; echo {n}-OUT'}}
C={'model':tell('model',[bash('before',0),{'say':'model','slow':50}]),'bash':tell('bash',[bash('long',50),{'say':'bash'}]),
   'process':tell('process',[{'tool':'process','args':{'action':'start','name':'ticks','command':f'echo start $$ >>{OUT}/proc; for i in $(seq 300); do echo $i >>{OUT}/ticks; sleep 1; done'}},{'say':'process'}]),
   'worker':tell('worker',[{'tool':'subagent','args':{'action':'spawn','title':'Trial worker','task':'#inner\n@@'+json.dumps([bash('inner',50),{'say':'inner'}])}},{'say':'worker'}])}
until('all four are at work: the model call, the bash call, the process, the worker',lambda:('model',1) in ASKED and lines('long') and lines('ticks') and lines('inner'),60); time.sleep(2)
pid=lines('proc')[1:2]; OWNER=rows('server.sqlite','select id,owner from processes where session_id=?',C['process']); p=subprocess.Popen([sys.executable,SRC,'run',f'{R}/{KIND}'],stdout=subprocess.PIPE,stderr=subprocess.STDOUT,text=True); log=[]; late=None
for l in p.stdout:
    print('    '+l.rstrip()[:300],flush=True); log.append(l)
    if late is None and 'it answers; it has to stay now' in l: late=tell('late',[bash('late',1),{'say':'late'}])
check('the update ends as it should',p.wait()==int(CODE),p.returncode)
until('the turn in the model call goes on to its end',lambda:said(C['model'],'model')); check('and its bash call from before did not run again',lines('before').count('start')==1,lines('before')); check('the cut model call was asked again',ASKED.count(('model',1))>1,ASKED)
until('the turn with the long bash call goes on to its end',lambda:said(C['bash'],'bash')); check('its command ran once, from start to end',(lines('long').count('start'),lines('long').count('end'))==(1,1),lines('long')); check('its agent got the output, not an interruption',any('long-OUT' in r[0] and 'toolResult' in r[0] and 'interrupted' not in r[0] for r in rows(f"sessions/{C['bash']}/state.sqlite",'select record from entries')))
until('the worker goes on to its end',lambda:said(C['worker'],'inner')); check('its command ran once, from start to end',(lines('inner').count('start'),lines('inner').count('end'))==(1,1),lines('inner')); until('and is done for the chat',lambda:[r[0] for r in rows('server.sqlite','select state from subagents where session_id=?',C['worker'])]==['done'])
t=[int(x) for x in lines('ticks')]; time.sleep(3); u=[int(x) for x in lines('ticks')]; check('the process runs on, the same one, without a gap',lines('proc').count('start')==1 and u==list(range(1,len(u)+1)) and len(u)>len(t) and os.path.exists('/proc/'+pid[0]),(lines('proc'),u[-3:])); check('and the server lists it as running',[r[0] for r in rows('server.sqlite','select state from processes where session_id=?',C['process'])]==['running'],rows('server.sqlite','select state from processes'))
check('and it has the owner that it had',rows('server.sqlite','select id,owner from processes where session_id=?',C['process'])==OWNER and OWNER,OWNER)
until('a message sent to the new version is there after it, and gets its answer',lambda:late and said(late,'late')); check('and what it asked for ran once',lines('late').count('start')==1,lines('late'))
for n,c in {**C,'late':late}.items():
    w='inner' if n=='worker' else n; k=said(c,w) if c else 0; check(f'{n}: one answer, not two',k==1,k)
subprocess.run(['pkill','-u','forgerie','-f',f'{OUT}/tick[s]']); sys.exit(1 if BAD else 0)
