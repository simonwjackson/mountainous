"""tailnet-key-end off|on|look NAME...   As root on aka. Switches the end date of a node's key off, or back on, with the fleet's OAuth client.
One call, POST /device/{id}/key: no sign-in, and tag, name and address stay (docs/operations/tailnet-keys.md).
Refuses a name that is not there exactly once, or that has a tag. Prints names and days, never a key or an answer's body."""
import json,sys,urllib.request,urllib.parse,urllib.error
API='https://api.tailscale.com/api/v2'; what,*names=sys.argv[1:] or ['']
if what not in('off','on','look') or not names: sys.exit(__doc__)
def ask(path,data=None,head={}):
    """Stops at the first refusal, and says only its number."""
    try:
        with urllib.request.urlopen(urllib.request.Request(API+path,data=data,headers=head),timeout=30) as r: return r.status,json.loads(r.read() or b'{}')
    except urllib.error.HTTPError as e: sys.exit(f'REFUSED: HTTP {e.code} at {path.split("/")[1]}; stopped')
secret=lambda n: open('/run/secrets/tailscale-oauth-'+n).read().strip()
_,t=ask('/oauth/token',urllib.parse.urlencode({'client_id':secret('id'),'client_secret':secret('secret')}).encode())
print('rights:',t.get('scope','not said')); H={'Authorization':'Bearer '+t['access_token'],'Content-Type':'application/json'}
def nodes(): return ask('/tailnet/-/devices',head=H)[1]['devices']
def one(n):
    d=[x for x in nodes() if x['name'].split('.')[0]==n]
    if len(d)!=1 or d[0].get('tags'): sys.exit(f'STOP {n}: {len(d)} nodes, tagged: {bool(d and d[0].get("tags"))}')
    return d[0]
def show(d): return f'end date {"off" if d.get("keyExpiryDisabled") else "on"}, {d.get("expires","")[:10]}, id {d["id"]}, address {d["addresses"][0]}'
for n in names:
    a=one(n); print(n,'before:',show(a))
    if what=='look': continue
    s,_=ask(f'/device/{a["id"]}/key',json.dumps({'keyExpiryDisabled':what=='off'}).encode(),H); b=one(n)
    same=all(a[k]==b[k] for k in('id','name','addresses','nodeKey')); print(n,'after: ',show(b),'| HTTP',s,'| same node, name, address and key:',same)
    if b.get('keyExpiryDisabled')!=(what=='off') or not same: sys.exit(f'STOP {n}: not as asked')
