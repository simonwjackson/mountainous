# away_regular_cases.py AWAY.PY AWAY_REGULAR.PY: what stops the regular run, with made-up folders. No network: ssh is the stand-in of
# away_cases.py, each host a folder. To see them red on older ones: CASES_GO_ON=1 CASES_YES="Simon said yes".
import os, sys
here = os.path.dirname(os.path.abspath(__file__))
SRC_, regular = map(os.path.abspath, sys.argv[1:3])
head = open(here + "/away_cases.py").read()
sys.argv = ["x", SRC_]
exec(compile(head[: head.index("s=T('base')")], "away_cases.py", "exec"))
NOW = {"quietFrom": "00:00", "quietTo": "00:00"}
def setup(name, places=("a@one", "b@two"), **conf):
    s = T(name); open(s.f + "/work", "w").write("GOODWORK\n"); s.old()
    s.at = {h: f"{s.r}/there-{h}" for h in ("one", "two")}; [os.makedirs(d) for d in s.at.values()]
    where = lambda p: f"{p}:{s.at['two' if 'two' in p or 'here' in p else 'one']}"
    s.ran(5); json.dump({"places": [where(p) for p in places], "disk": B, "stopBelowGb": 0, "leaveThereGb": 0, **NOW, **conf}, open(s.r + "/conf", "w")); return s
def start(s, tool=None, **env):
    return subprocess.Popen([sys.executable, regular, "run"], stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True,
        env={**os.environ, "HOME": s.r, "FORGERIE_AWAY_TOOL": tool or SRC, "FORGERIE_AWAY_SETTINGS": s.r + "/conf", **env})
def run(s, tool=None, **env):
    p = start(s, tool, **env); p.said = p.communicate()[0].replace(B, ""); return p
def stays(s): return whole(s) and open(s.f + "/work").read() == "GOODWORK\n" and not [x for x in os.listdir(s.r + "/data") if x.startswith(".away-") and x != ".away-locks"]
def copies(s): return [h for h in s.at if ex(f"{s.at[h]}/{N}/files/work")]
def case(name, code, s, tool=None, **env):
    p = run(s, tool, **env); say(f"{name}: exit {code}, " + ("it goes" if code == 0 else "it stays"), p.returncode == code and (stays(s) if code else copies(s) == ["one", "two"] and os.listdir(s.f) == ["AGENTS.md"]), p.returncode, p.said[-400:]); return p

case("both places good", 0, setup("good"))
case("the second place does not answer", 5, setup("down"), DOWN="two")
case("only one place is set", 5, setup("single", places=("a@one",)))
case("one machine under two names", 5, setup("alias", places=("a@one", "a@one.lan")))
case("the second place is this machine", 5, setup("self", places=("a@one", "a@here")))
case("a place does not say which machine it is", 5, setup("mute", places=("a@one", "a@mute")))
case("too little room there", 5, setup("room", leaveThereGb=10**9))
s = setup("big", leaveThereGb=(os.statvfs(B).f_bavail * os.statvfs(B).f_frsize - 5e9) / 1e9); os.makedirs(s.f + "/node_modules"); open(s.f + "/node_modules/big", "w").truncate(10**10); s.old(); case("node_modules counts for the room that is needed there", 5, s)
case("the second copy has a wrong hash", 6, setup("spoils2"), SPOILS="two")
case("the first copy has a wrong hash", 6, setup("spoils1"), SPOILS="one")
case("the second place dies in the middle of a copy", 6, setup("dies"), DIES="two")
s = setup("full"); open(s.f + "/big", "wb").write(os.urandom(300000)); s.old(); case("the second place is full", 6, s, FULL="two")
case("while the nightly copy runs", 4, setup("night", quietTo="24:00"))
case("without his yes", 7, setup("yes"), AWAY_YES="")
case("another chat's yes", 7, setup("yes2"), FORGERIE_CHAT="s8")
for st, l in (("failed", ""), ("done", "landing"), ("done", "conflict")): s = setup("state"); s.state(st, l); case(f"a worker that is {st!r}, landing {l!r}", 3, s)
s = setup("shared"); s.c.execute("insert into subagents(session_id,id,state,land,workspace,since,closed_at) values(?,'second','failed','',?,0,0)", (C, s.f)); os.makedirs(s.w + "/small-1"); open(s.w + "/small-1/x", "w").write("x"); s.c.execute("insert into subagents(session_id,id,state,land,workspace,since,closed_at) values(?,'small-1','done','',?,0,0)", (C, s.w + "/small-1")); s.c.commit(); s.ran(5, name=s.w + "/small-1"); s.old()
p = run(s); say("a folder of two workers, one failed, stays, and does not hold up the others", p.returncode == 0 and stays(s) and copies(s) == [] and os.listdir(s.w + "/small-1") == ["AGENTS.md"], p.returncode, p.said[-300:])
for sig in (2, 15, 1):
    s = setup("stop"); p = start(s, LAG="3"); time.sleep(2.5); p.send_signal(sig); said = p.communicate()[0]; after = copies(s), stays(s)
    left = [l for l in sh("ps -eo pid,args").stdout.splitlines() if f"{SRC} send" in l]; time.sleep(7)
    say(f"signal {sig} in the middle of a copy: the send ends with the run, and the folder stays", p.returncode == 8 and not left and after[1] and stays(s), p.returncode, after, left, stays(s), said.replace(B, "")[-300:])
    for l in left: sh("kill -9 " + l.split()[0])
s = setup("stoplate"); f = patched("rel=lambda M,t:", "import time as _t; open(DATA+'/renamed','w').close(); _t.sleep(3); rel=lambda M,t:"); p = start(s, f)
while p.poll() is None and not ex(s.r + "/data/renamed"): time.sleep(.05)
p.send_signal(15); said = p.communicate()[0]; time.sleep(4); say("TERM after the rename: it waits until the folder is back", p.returncode == 8 and stays(s), p.returncode, sorted(os.listdir(s.w)), said.replace(B, "")[-300:])
s = setup("cut"); f = patched("wipe(gone); print('AWAY'", "os.unlink(gone+'/work'); os.kill(os.getpid(),9); wipe(gone); print('AWAY'")
p = run(s, f); say("a send that is killed while it takes away: CUT OFF is said, with its command, and the exit is 6", p.returncode == 6 and "CUT OFF: " + N in p.said and "AWAY_HOST=a@one" in p.said, p.returncode, p.said[-300:])
p = run(s); say("the next run says it again and does not end as if all were well", p.returncode == 6 and "CUT OFF: " + N in p.said, p.returncode, p.said[-300:])
p = sh(f"{sys.executable} {regular} probe", env={**os.environ, "HOME": s.r, "FORGERIE_AWAY_TOOL": SRC, "FORGERIE_AWAY_SETTINGS": s.r + "/conf", "DOWN": "fuji"}); say("the probe asks no other machine and says nothing of the cache", "cache" not in open(regular).read(), p.stderr[-200:])
print(f"{len(bad)} FAILED" if bad else "ALL GOOD"); sys.exit(bool(bad))
