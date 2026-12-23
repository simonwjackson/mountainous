# Pyxis federation: unzen and asama

Two Pyxis cores for Simon's `default` account: unzen (x86_64, the live core) and
asama (the phone). Mountainous side: `modules/service-apps/pyxis.nix` (the `pyxis` layer),
`modules/hosts/unzen.nix`, `modules/hosts/asama.nix`, `checks.pyxis`.

Pyxis references are at Pyxis `21a1a23d` (`main`). Shorthand:

- AUTH = `docs/architecture/federation-authority.md`
- PLAN = `work/items/active/20260821123211-pyxis-v2-rewrite/plan.md` (Decision Log)
- CFG = `services/pyxis/src/federation/config.rs`, MCFG = `services/pyxis/src/federation/media/config.rs`
- CTL = `services/pyxis/src/federation/control.rs` (the `pyxis federation` CLI)

## What the change sets

| Setting | unzen | asama | Source |
|---|---|---|---|
| `PYXIS_FEDERATION` | `on` | `on` | CFG `from_env` |
| `PYXIS_FEDERATION_BIND` | `0.0.0.0:4490` | `0.0.0.0:4490` | CFG; AUTH "Operating" |
| `PYXIS_FEDERATION_RELAY` | `disabled` | `disabled` | CFG `Relay`; PLAN D52 |
| UDP 4490 open | `tailscale0` only | `tailscale0` only | `checks.pyxis` |
| `PYXIS_FEDERATION_PAUSE_FILE` | `/var/lib/pyxis/federation-paused` | same | CFG `pause_file`; PLAN D80 |
| `holdsMedia` / `servesMedia` / `streamsFromPeers` | on / on / on | on / on / on | MCFG; PLAN D110, D113 |
| `PYXIS_FEDERATION_MEDIA_LIMIT_BYTES` | none | 64 GiB | MCFG; PLAN D111 |
| Reserve | default: max(10 GiB, 5 %) | default (about 44 GiB of the 886 GiB root) | MCFG `reserve`; PLAN D111 |
| `PYXIS_LAN_BASE_URL` (Sonos) | `http://192.168.1.114:9000` | unset | `output_catalog.rs` `LanUrlRequired`; PLAN D65 |
| Tailnet name | `pyxis` (tsnet sidecar) | none: loopback `127.0.0.1:4488` only | `modules/service-apps/service-apps.nix` `sidecar` |

Unzen's `pyxis.service` changes only in its environment (the seven federation
variables). `serviceConfig`, `ExecStart`, `path` and ordering are byte-identical
to `cairn` (checked with `nix eval`). `pyxis-tsnet.service` gets the same seven
variables, which it ignores; it restarts once on the switch.

## Conventions

Run every command on the named host as root (or with `sudo`). The control
socket is `/var/lib/pyxis/data/federation/control.sock`, mode 0600, owned by
user `pyxis` (CTL `socket_path`, AUTH "Relevant RPCs"). So:

```sh
pf() { sudo -u pyxis /nix/var/nix/profiles/apps/pyxis/bin/pyxis federation --state-dir /var/lib/pyxis/data "$@"; }
```

Every `pf` command prints JSON (`main.rs`: "Operator stdout is JSON only").
`--account` is the local account id on that core: `default` on both (AUTH "Pairing").

## 0. Before you start

1. Confirm unzen's running Pyxis has federation (the mountainous `flake.lock`
   pins Pyxis `4a9a7cd1`, 2026-11-24, which has **no** federation code; the
   updater deploys the `service-apps-unzen` branch tip instead):
   ```sh
   ssh unzen 'sudo cat /var/lib/app-updater/accepted-pyxis.json'
   ```
   Expect `rev` `09a23985…` (`service-apps-unzen` = `21a1a23d` plus `nix/core.nix`) or newer.
   An older rev: stop and run the updater for unzen first.
2. Make sure no updater run is active: `ssh unzen systemctl is-active app-update-pyxis.service` → `inactive`.
   Do steps 1–4 in one sitting, well before 05:15 UTC (the updater timer): after
   step 2 the updater also targets asama (`appUpdates.pyxis.hosts = [ "asama" "unzen" ]`).
3. Have a token for unzen's `default` account in `$PYXIS_TOKEN` (any existing
   `pyx_dev_`/`pyx_api_` with `library:read`, for example the one your agents
   use with pyxis-mcp). The checks below use it.

## 1. Back up unzen's state

The core holds an instance lock and ProseQL writes; copy it stopped
(`main.rs` `InstanceLock::acquire`). Unzen's root is bcachefs, so a reflink
copy is fast and shares blocks.

```sh
ssh unzen
sudo pyxis-service-control stop              # stops pyxis-tsnet and pyxis
sudo cp -a --reflink=auto /var/lib/pyxis /var/lib/pyxis.bak-$(date +%Y%m%d)
sudo du -sh --apparent-size /var/lib/pyxis /var/lib/pyxis.bak-*   # sizes match
sudo pyxis-service-control start
curl -fsS http://127.0.0.1:4488/healthz && echo ok
```

The copy holds `data/` (ProseQL store, `media/` with the operator imports and
Soulseek downloads, `credentials.key`, plugin state) and `state/tsnet`
(the `pyxis` tailnet identity). Do not start a second core from the copy: two
processes with one tsnet identity collide (`docs/service-apps.md`).

## 2. Deploy unzen with federation on

From a checkout of this branch on unzen (skill `mountainous`, step 5):

```sh
NIX_SSHOPTS='-F /dev/null' nixos-rebuild switch --flake .#unzen --target-host simon@unzen --use-remote-sudo
```

The switch restarts `pyxis.service` with the new environment.

Confirm it serves as before (from zao or aka):

```sh
U=https://pyxis.hummingbird-lake.ts.net
H=(-H 'content-type: application/json' -H 'x-pyxis-contract: pyxis-rpc-v4' -H "authorization: Bearer $PYXIS_TOKEN")
curl -fsS $U/healthz && echo healthz-ok
curl -fsS -X POST $U/rpc "${H[@]}" -d '{"_tag":"library.albums.list","payload":{}}' \
  | jq '.outcome.status, (.outcome.value | length)'          # "ready", 370 (as before)
T=$(curl -fsS -X POST $U/rpc "${H[@]}" -d '{"_tag":"library.albums.list","payload":{}}' | jq -r '.outcome.value[0].tracks[0].id')
curl -sS -o /dev/null -D - -H "authorization: Bearer $PYXIS_TOKEN" -H 'range: bytes=0-65535' "$U/stream/$T" \
  | grep -iE '^HTTP|x-pyxis-candidate-id|content-type'        # HTTP/2 206, a candidate id
```

Backed by: `docs/api/README.md` (`/healthz`, `/rpc`, `/stream/:trackId` with a
range → 206), `rpc/contract/library.rs` `AlbumListOutcome::Ready(Vec<…>)`.

Confirm federation started (it starts in the background; serving never waits, AUTH rule 1):

```sh
ssh unzen; pf status
```

Expect `node` (a 64-hex id), `addrs` with unzen's tailnet address `100.x.y.z:4490`
(and LAN/other addresses), `bindings: []`, `joins: []` (`engine.rs` `status`).
`journalctl -u pyxis | grep 'federation endpoint bound'` shows the bind
(`network.rs` `run`). If instead it logs `federation configuration is invalid`
or `federation network did not start`, the core serves without federation;
see Rollback.

Also check Sonos still plays from the console: unzen keeps `PYXIS_LAN_BASE_URL`.

## 3. Deploy asama

1. The system (asama does not build; its builders do, `docs/asama.md`):
   ```sh
   NIX_SSHOPTS='-F /dev/null' nixos-rebuild switch --flake .#asama --target-host simon@asama --use-remote-sudo
   ```
   This adds the `pyxis` account, `/var/lib/pyxis/{data,state}` (0700),
   `pyxis.service` gated on `/nix/var/nix/profiles/apps/pyxis/bin/pyxis`,
   the controller `pyxis-service-control`, and UDP 4490 on `tailscale0`. Nothing
   starts yet: there is no app profile (`modules/service-apps/service-apps.nix` `ConditionPathExists`).
2. The app profile. Use the updater, not a bare `deploy .#asama.pyxis`: the bare
   deploy would install the locked `4a9a7cd1`, which has no federation and could
   not sync with unzen (sync ALPN `pyxis/federation/sync/2`, PLAN D120). The
   updater builds the current `service-apps-unzen` tip for both systems (aarch64 on
   yari) and deploys both hosts (`scripts/app-update.py`).
   - Bring the updater checkout to this branch's commit (it refuses a dirty tree):
     `sudo git -C /var/lib/app-updater/repository fetch origin && sudo git -C /var/lib/app-updater/repository checkout --detach <SHA>`
     (I do not know your usual way to move it; use that if it differs.)
   - Build first, deploy nothing: `sudo $(systemctl cat app-update-pyxis | sed -n 's/^ExecStart=//p') --check-only`.
     Expect `checks-passed` with `builds: {x86_64-linux: checked, aarch64-linux: checked}` in the receipt under `/var/lib/app-updater/receipts/`.
     The aarch64 build runs Pyxis's full test suite on yari (`doCheck = true` on that branch); allow an hour.
   - Deploy: `sudo systemctl start app-update-pyxis.service` (if `/var/lib/app-updater/enabled-pyxis` exists; otherwise run the ExecStart line without `--check-only`).
     Expect `deployed`. It also restarts unzen's core once (same build).
3. Check on asama: `systemctl is-active pyxis` → `active`; `curl -fsS http://127.0.0.1:4488/healthz`; `pf status` shows a `node` and `addrs` with asama's `100.x` address.
4. Claim a principal on asama's fresh core at once. `invite` and `join` refuse an
   account with no device or API token (AUTH "Auto-claim guard", PLAN D49), and a
   fresh core gives `default` to the first caller (`docs/api/authentication.md`).
   Loopback only, so no other device can race it:
   ```sh
   curl -fsS -X POST http://127.0.0.1:4488/rpc -H 'content-type: application/json' -H 'x-pyxis-contract: pyxis-rpc-v4' \
     -d '{"_tag":"auth.device.claim","payload":{"name":"asama"}}' | jq '.outcome.status, .outcome.value.account.id'
   ```
   Expect `"ready"`, `"default"`. Keep `.outcome.value.bearerToken` (shown once): it is the
   phone's own token for this core. Configure no Soulseek and no Pandora credentials
   here: the fidelity upgrader then stays idle (`fidelity_upgrades.rs` `run_once`
   skips an account without `soulseek` credentials).

## 4. Pair asama to unzen for `default` (invite, then join, then admit)

AUTH "Pairing"; code in `federation/pairing.rs`. The ticket lives 10 minutes
(`PYXIS_FEDERATION_INVITE_SECONDS`, max 600, CFG). Do 1–3 inside that window.

1. unzen, inviter:
   ```sh
   pf invite --account default
   ```
   Prints `{"ticket": "…", "account": "<64 hex>", "expiresAt": …}`. The first invite
   creates the binding and writes the auto-claim marker
   `federation/bound/<hex>` (after it, `auth.device.claim` answers `pairingRequired`
   on unzen; new devices pair with a code, AUTH "Auto-claim guard"). The ticket is a
   secret until used. Copy it to asama without logging it (an SSH pipe, not chat).
2. asama, joiner:
   ```sh
   pf join --account default --ticket '<ticket>' --label asama
   ```
   Prints `{"phase": "waiting", "code": "123456", "host": "<unzen node>"}`.
   `asking` means no answer yet: run `pf join-status --account default` until `waiting`.
   `expired` or `refused`: start again at 1.
3. unzen: check that the code matches the one asama printed, then:
   ```sh
   pf status                                         # bindings[0].pending lists asama's node
   pf admit --account default --code 123456          # {"node": "<asama node>", "admitted": true}
   ```
   A wrong code writes nothing (AUTH "Pairing", last paragraph).
4. asama: `pf join-status --account default` → `{"phase": "joined", "account": "<same 64 hex>"}`.
5. Both: `pf status` → one binding, `member: true`, `members` lists both nodes, the
   `records` count grows.

## 5. Watch the first sync and readiness

Records first (listens, 370 albums, playlists, settings, device facts, sessions), then
media bytes. Unzen's first export of the library projects every key once (PLAN D92, D93).

On asama:

```sh
watch -n 10 "sudo -u pyxis /nix/var/nix/profiles/apps/pyxis/bin/pyxis federation --state-dir /var/lib/pyxis/data status | jq '.bindings[0].records'"
curl -fsS -X POST http://127.0.0.1:4488/rpc -H 'content-type: application/json' -H 'x-pyxis-contract: pyxis-rpc-v4' \
  -H "authorization: Bearer $ASAMA_TOKEN" -d '{"_tag":"library.albums.list","payload":{}}' | jq '.outcome.value | length'
```

Expect the album count to climb to unzen's (370) within minutes: a round sends up to
512 records each way every 2 s (CFG defaults).

Media, on asama:

```sh
pf media --account default | jq '{own, wanted: (.wanted|length), transfers: .transfers | {published, noSpace, short, refused, partials: (.partials|length)}}'
```

Expected: `own` = `{holdsMedia: true, servesMedia: true, streamsFromPeers: true}`;
`wanted` falls as `transfers.published` rises; `short` and `noSpace` stay 0 until
copies reach 64 GiB; then the versions that do not fit are listed in `short` with the
bytes they lack (AUTH "Placement", `media/state.rs` `describe_transfers`). Up to 256 MiB
per pass every 2 s (`PYXIS_FEDERATION_MEDIA_TURN_BYTES`), so about 50 GiB takes hours on Wi‑Fi.
Only permitted files copy: `operatorImport` and `providerDownload` (PLAN D89); `unknown`
rows stay on unzen until `media-permit` (PLAN D70, D78).

Readiness answers "what would be lost if this core were switched off" (AUTH
"Readiness before retiring a core"; PLAN D90, D135). It is evidence, not a lock.

```sh
pf readiness --account default | jq '{ready, blockers: [.blockers[]?.check], summary}'
```

| Core | Expected after the record sync | Why |
|---|---|---|
| asama | `ready: true`, no blockers | it originates no media and its writes reached unzen |
| unzen | `ready: false`, blocker `unreplicatedPermittedBytes` until asama holds every permitted file; with the 64 GiB cap it can stay `false` | unzen holds originals no other member holds (D76, D114). Harmless: unzen is not being retired |

`unsentWrites` on either core should go to empty within a few rounds; it needs the
peer live (D135).

Conflicts: `pf conflicts --account default` → `{"conflicts": [], "postRemoval": [], "equivocations": []}`
on both (AUTH "Records"; `engine.rs` `conflicts`).

Pins (optional): `pf media-pin --account default --kind album --id <album id>` keeps an
album on the phone first and never evicts it (PLAN D112).

## Rollback

Two levels. Neither deletes `federation/` or any row; nothing recorded on unzen is lost.

### Level 1: pause (no deploy, seconds)

```sh
sudo touch /var/lib/pyxis/federation-paused     # on one or both hosts
sudo rm /var/lib/pyxis/federation-paused        # resume
```

While the file exists the core starts no sync round or media pass and refuses incoming
ones; it keeps serving and keeps capturing local edits (CFG `pause_file`, PLAN D80).
Use it for a misbehaving sync, battery, or cellular data.

### Level 2: federation off (deploy)

1. Make sure asama holds nothing unzen lacks. On asama: `pf readiness --account default`
   must show no `unsentWrites` blocker. The phone's player writes to unzen's core, so
   asama normally has nothing of its own; this check proves it.
2. Stop asama's core: `sudo pyxis-service-control stop` on asama. Keep `/var/lib/pyxis`.
3. Revert this branch's commit (or remove `"pyxis"` from asama's layers and set
   `PYXIS_FEDERATION = "off"` for unzen) and redeploy both hosts (step 2 and 3.1 commands).
   With federation off the core opens no endpoint and answers every RPC as before (AUTH rule 2).
4. Verify unzen as in step 2 (healthz, 370 albums, a 206 stream).

What stays: every ProseQL row, including the rows projected from asama; the auto-claim
marker (new devices on unzen pair with a code); `federation/state.json` and `node.key`.
What it costs (PLAN D130): library edits made on unzen while federation is off carry no
captured basis. If you turn federation on again later, those edits stay on unzen but do
not reach asama. Do not toggle federation off to simulate a partition; use the pause file.
A full restore from step 1's copy is the last resort: it loses everything recorded on
unzen since the copy.

## Known open defects (accepted)

Seeds 2061 and 6262: an aliased copy plays under the old track id. Seeds 6119 and 9288: a
provider failure does not fall back to the local copy. No data loss. The second matters
more on the phone, offline: see Risks.

## Risks

| Risk | What can happen | Mitigation here | Left open |
|---|---|---|---|
| Two cores write one account at once | Concurrent edits of one album or setting are a listed conflict; tags merge; listens count once (AUTH "Authority per collection", D53–D58) | Nothing silent: `pf conflicts` and `account.conflicts.list` show each | A person resolves each listed conflict (`pf resolve`) |
| Version skew between cores | Cores of different sync protocol versions refuse each other (D120); a failed yari build leaves asama behind (`partial-failure`) | One updater run builds and deploys both | Sync stops until both match; nothing is lost |
| First sync: 370 albums, about 50 GiB | Hours of transfer; up to 64 GiB on the phone; Wi‑Fi and CPU load | Cap 64 GiB, default reserve, pause file | Run the first sync on Wi‑Fi and the charger |
| Phone battery and network | Rounds every 2 s and media passes keep radios awake; on cellular (T‑Mobile `rmnet_data0`) the mirror uses mobile data | Pause file; `servesMedia` costs only when unzen lacks a file | No metered-network switch in Pyxis; a NetworkManager dispatcher that touches the pause file on cellular is a follow-up (it would also pause listens) |
| Phone sleep | A suspended phone misses rounds; asama `docs/asama.md` notes resume failures | Sync resumes from durable summaries (AUTH "Sync") | — |
| Sonos ownership | Two cores driving one speaker (limit E) | Only unzen has `PYXIS_LAN_BASE_URL`; asama refuses `output.lanUrlRequired`; `checks.pyxis` fails if a second host sets it | The Sonos plugin binary still ships on asama (same package); it has no avahi and no LAN URL |
| Offline playback on the phone | A track whose best candidate is a ytmusic stream waits up to 30 s, and with seeds 6119/9288 may not fall back to the local copy | — | Accepted defect |
| Fresh-core claim race | The first caller of a fresh core owns `default` | No tailnet name on asama; claim on loopback (step 3.4) | — |
| unzen refetches evicted downloads (inferred, not verified) | D145 evicts Soulseek downloads on unzen; asama still holds a copy, so unzen's mirror may copy it back outside the 50 GiB budget | — | Watch unzen's disk; if it happens, set `mountainous.features.pyxis.media.serves = false` on asama |
| Updater checkout | The updater evaluates its own checkout; if it lacks this commit, asama's build fails | Step 3.2 moves it | — |
