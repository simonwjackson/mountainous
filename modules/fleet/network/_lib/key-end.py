"""tailnet-key-end off|on|look NAME... [--ends-now]   As root on aka. Switches the end date of a node's key off, or back on, with the fleet's OAuth client.
One call, POST /device/{id}/key: no sign-in, and tag, name and address stay (docs/operations/tailnet-keys.md).
All names are looked up before the first change. Refuses a name that is not there exactly once, or that has a tag; and `on` for a node whose
old day is over, since it would drop off the tailnet at once: --ends-now does it all the same. Prints names and days, never a key or an answer's body."""
from datetime import datetime,timezone
import json,os,sys,urllib.request,urllib.parse,urllib.error
API=os.environ.get('KEY_END_API','https://api.tailscale.com/api/v2'); SECRETS=os.environ.get('KEY_END_SECRETS','/run/secrets')   # others only in the test
what,*names=sys.argv[1:] or ['']; now='--ends-now' in names; names=[n for n in names if n!='--ends-now']
if what not in('off','on','look') or not names or any(n.startswith('-') for n in names) or now and what!='on': sys.exit(__doc__)
def ask(path,data=None,head={}):
    """Stops at the first refusal, and says only its number."""
    try:
        with urllib.request.urlopen(urllib.request.Request(API+path,data=data,headers=head),timeout=30) as r: return r.status,json.loads(r.read() or b'{}')
    except urllib.error.HTTPError as e: sys.exit(f'REFUSED: HTTP {e.code} at {path.split("/")[1]}; stopped')
secret=lambda n: open(f'{SECRETS}/tailscale-oauth-{n}').read().strip()
_,t=ask('/oauth/token',urllib.parse.urlencode({'client_id':secret('id'),'client_secret':secret('secret')}).encode())
print('rights:',t.get('scope','not said')); H={'Authorization':'Bearer '+t['access_token'],'Content-Type':'application/json'}
def nodes(): return ask('/tailnet/-/devices',head=H)[1]['devices']
def one(n,all_):
    d=[x for x in all_ if x['name'].split('.')[0]==n]
    if len(d)!=1 or d[0].get('tags'): sys.exit(f'STOP {n}: {len(d)} nodes, tagged: {bool(d and d[0].get("tags"))}')
    return d[0]
def over(d):
    """Also when no day is known: then nobody can say that it would stay."""
    try: return datetime.fromisoformat(d['expires'].replace('Z','+00:00'))<=datetime.now(timezone.utc)
    except (KeyError,ValueError): return True
def show(d): return f'end date {"off" if d.get("keyExpiryDisabled") else "on"}, {d.get("expires","")[:10]}, id {d["id"]}, address {d["addresses"][0]}'
all_=nodes(); before={n:one(n,all_) for n in names}
for n,a in before.items(): print(n,'before:',show(a))
if what=='look': sys.exit()
if what=='on' and not now and (late:=[n for n,a in before.items() if over(a)]):
    sys.exit(f'STOP {" ".join(late)}: the old day is over, so it would drop off the tailnet at once and have to sign in anew. Nothing was changed. If that is wanted: --ends-now')
for n,a in before.items():
    s,_=ask(f'/device/{a["id"]}/key',json.dumps({'keyExpiryDisabled':what=='off'}).encode(),H); b=one(n,nodes())
    same=all(a[k]==b[k] for k in('id','name','addresses','nodeKey')); print(n,'after: ',show(b),'| HTTP',s,'| same node, name, address and key:',same)
    if b.get('keyExpiryDisabled',False)!=(what=='off') or not same: sys.exit(f'STOP {n}: not as asked')
