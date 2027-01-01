"""Exercise uncertain journal coverage and a run that ends during the rename."""
from pathlib import Path

head = Path(__file__).with_name('away_cases.py').read_text()
exec(compile(head[:head.index("s=T('base')")], 'away_cases.py', 'exec'))


def journal(s, chat=C):
    return sqlite3.connect(f'{s.r}/data/sessions/{chat}/state.sqlite', isolation_level=None)


def keeps(s, name):
    s.c.commit()
    s.old(9)
    m = s.m()
    r = do(m.go, m.send, N)
    say(name, r.startswith('STOP') and whole(s), r)


s = T('reversed')
s.state('failed')
t = int((time.time() - 9 * 86400) * 1000)
s.ran(9, rec={'startedAt': t + 1000, 'endedAt': t})
keeps(s, 'a run that ended before it started keeps the folder')

s = T('no-tasks')
s.state('failed')
s.ran(9)
s.ran(9, who='second')
s.c.execute("insert into subagents(session_id,id,state,land,workspace,since,closed_at) values(?,'second','failed','',?,0,0)", (C, s.f))
with journal(s) as j:
    j.execute('delete from tasks where id=(select max(id) from tasks)')
keeps(s, 'a second worker document without runs does not prove its age')

s = T('wrong-journal')
s.state('failed')
s.ran(9)
s.ran(9, who='historical')
other = 's2222222222222'
s.c.execute('insert into sessions values(?,1)', (other,))
s.c.execute("insert into subagents(session_id,id,state,land,workspace,since,closed_at) values(?,'second','failed','',?,0,0)", (other, s.f))
s.ran(9, name=s.w+'/other-2', chat=other)
keeps(s, 'extra workers in one journal cannot cover a missing worker in another')

s = T('late-terminal')
s.state('failed')
s.ran(9)
s.old(9)
add = "j=sqlite3.connect(f'{DATA}/sessions/{name.split(chr(47))[0]}/state.sqlite',isolation_level=None); t=int(time.time()*1000); j.execute('insert into tasks(conversation_id,status,record) select conversation_id,status,? from tasks limit 1',(json.dumps({'startedAt':t,'endedAt':t}),)); j.close()"
m = s.m(patched('rel=lambda M,t:', add + '; rel=lambda M,t:'))
r = do(m.go, m.send, N)
say('a run that starts and ends during the rename keeps the folder', r.startswith('STOP') and whole(s), r)

s = T('guard-import-only')
s.state('failed')
s.ran(9)
s.guard(wired=False)
keeps(s, 'a running package that imports but does not install the guard keeps the folder')

sys.exit(bool(bad))
