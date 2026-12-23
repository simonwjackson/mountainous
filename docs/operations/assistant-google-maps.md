# Assistant Google and maps services

Only Simon's personal instance on Rakku has these apps. Laure and Household
do not receive Google credentials or these MCP servers. The application profile
at `/nix/var/nix/profiles/per-user/pi-assistant/application` supplies the apps;
mountainous supplies their units and credentials.

| Service | Loopback port | State | Read-only tools |
|---|---|---|---|
| google | 3171 | `/var/lib/pi-assistant-simon/apps/google` | calendar_busy, family_calendar_events, mail_list, mail_read, mail_not_mine, mail_proposals |
| maps | 3172 | none | travel_time |

Google runs as `pi-simon`. HOME is its app folder. The file keyring and gog
configuration persist under `.config/gogcli` there. `GOG_BIN` pins official
0.11.0. `TZ=America/Denver` follows `pi-assistant.homePlace`. Maps uses the
existing Valhalla service, `https://valhalla.hummingbird-lake.ts.net`, on Unzen.
The retired todo-board's state remains as a backup; Atlas replaced that app.

## Desktop client and keyring

`secrets/hosts/rakku.yaml` contains `google-oauth-client-id` and
`google-oauth-client-secret`, encrypted for Rakku and Simon's master key. These
are the Desktop client created on 2026-11-10. Change them with `sops set` and
the converted master identity, as `scripts/secrets` does. Keep the existing
encrypted entries unchanged. Do not put plaintext client values in commands,
logs, source, the Nix store, or systemd environment settings.

sops-nix renders the Desktop `installed` JSON to
`/run/secrets/rendered/google-oauth-client`, owned by `pi-simon:pi-simon`, mode
0400. The Google unit loads it as `gog-oauth-client`. Before every start, the
unit runs `gog auth credentials set "$CREDENTIALS_DIRECTORY/gog-oauth-client"`.
The real 0.11.0 importer converts that Desktop JSON to gog's normalized
`/var/lib/pi-assistant-simon/apps/google/.config/gogcli/credentials.json`,
owned by `pi-simon:pi-simon`, mode 0600. This is the file gog actually reads.
Rotation restarts the Google app and refreshes that imported file.

The separate `pi-assistant-google-keyring-password` secret is loaded as
`gog-keyring-password`. The app and sign-in wizard pass it only to gog's process
environment. A client and a keyring password do **not** authorize an account.
No secret values enter a Nix derivation or unit text. Claw receives neither
client credentials nor tokens. `claw-calendar` forwards only `calendar_busy`.
The prepared `claw-gmail` endpoint has `tag:claw-tools` and forwards exactly
`mail_list`, `mail_read`, `mail_not_mine`, `mail_label`, `mail_archive`,
`mail_draft`, `mail_discard_draft`. It excludes `mail_send`, proposal answers
and calendar writes. No OpenClaw gateway connects to it yet.

Since stage 5 (`ai-mcp-production.md`) flakey reaches the Google app through
rows on the production front door instead: `/mcp/calendar`, `/mcp/gmail` and
`/mcp/family-calendar`, each locked to flakey's node ID with the same tool
lists. The `claw-calendar`, `claw-gmail` and `claw-family-calendar-simon` nodes
are retired in the same stage. Since stage 7 Laure's read-only
`claw-family-calendar` server reaches `/mcp/family-calendar-laure`, locked to
her node ID, and both gateways' `claw-maps` reaches `/mcp/maps` (port 3172);
their nodes are retired.

`mail_not_mine` uses metadata headers only. Dotted recipients win, then the
approved googlemail address, then the sender domains in `GOOGLE_NOT_MINE_SENDERS`.
The configured domains come from Simon's existing Not Me filters. `mail_label`
can only add the existing user label `Not Me` (`GOOGLE_LABEL_ALLOWLIST`); it
cannot create or remove labels or change INBOX/TRASH/SPAM. The poll stays off.

## Sign in or sign in again

Run this one command from your computer:

```sh
ssh -F /dev/null -t simonwjackson@rakku sudo claw-google-auth
```

The flake installs this command on Rakku. Its Nix-shebang sources live in
`scripts/claw-google-auth/`; the installed wrapper uses pinned Python/Bash and
runtime dependencies, so Rakku does not build or fetch a wizard at sign-in.
The old `/var/tmp/claw-google-auth/start` is obsolete. Do not use it.

On the first run, enter the intended Google account's email once. The wizard
then asks whether you are ready **before** making the short-lived authorization
URL. Open that URL, select the same account, and approve Calendar read-only and
Gmail modify consent. The browser cannot reach Rakku's loopback callback. Copy the complete
callback URL from the address bar into the wizard's hidden prompt. Do not put
it in chat, logs, or shell history.

There is no client ID, client secret, Cloud project, or API setup prompt.
The Google project must already have Calendar API enabled and allow this
account (including its test-user list if it is in Testing). If Google denies
consent, fix that project prerequisite. The wizard does not publish the app.
External apps in Testing can have seven-day refresh-token expiry.

After successful consent, the wizard writes only `GOG_ACCOUNT=<email>` to
`/var/lib/pi-assistant-simon/apps/google/.config/gogcli/.calendar-signin.env`
(mode 0600, `pi-simon:pi-simon`). The Google service reads that same optional
EnvironmentFile at every start. Later sign-ins reuse the email without asking.
To change accounts, run `sudo -u pi-simon nano` on that file on Rakku, change
only `GOG_ACCOUNT`, then run `sudo claw-google-auth`. Do not add a systemd
override or a second account selection in Nix.

The wizard requests exactly these scopes:

- `openid`
- `email`
- `https://www.googleapis.com/auth/userinfo.email`
- `https://www.googleapis.com/auth/calendar.readonly`
- `https://www.googleapis.com/auth/gmail.modify`

Gmail modify supports read, label, archive and drafts. It also permits sending;
this is not a read-only Gmail grant. No send-only or settings scopes are requested.
The wizard does not use `gog auth add`: gogcli 0.11.0 adds `gmail.settings.basic`
and `gmail.settings.sharing` to Gmail write consent, including forwarding settings.
Instead, the helper uses Desktop OAuth with PKCE, offline access, fresh consent,
and `include_granted_scopes=false`. It checks the callback state, requires the
returned scope set to match exactly, and verifies the account with Google's
userinfo endpoint before importing the refresh token into gog's keyring.
A different or missing scope, or a different account, fails without import.
Temporary state and token-import files are private (0600). The helper consumes
state on exchange and deletes the token-import file even if import fails.
An interrupted sign-in can leave private state; a new sign-in replaces it,
and the helper refuses state older than ten minutes.

Google's [native-app OAuth documentation](https://developers.google.com/identity/protocols/oauth2/native-app)
defines the token response's `scope` as space-delimited, case-sensitive strings.
The helper does not treat aliases as equivalent; a changed response fails closed.
Reauthorizing replaces the account's saved grant, not a union with its old scopes.
It does not revoke other tokens or grants at Google.

Gmail modify is a restricted scope, so Google shows an unverified-app screen;
choose Advanced, then continue. The Gmail API must be enabled in the client
project. The 15-minute Gmail poll is off (`GOOGLE_POLL_DISABLED = "1"` in
`modules/hosts/rakku.nix`) until the later OpenClaw mail connection is approved (assistant core
ADR 0021); `mail_list` and `mail_read` still work.

The launcher restarts only `assistant-app-simon-google`, waits for its listener,
and reads real busy blocks for today (America/Denver) from the loopback Google
app. (Until stage 5 it also compared `https://claw-calendar.hummingbird-lake.ts.net/mcp`;
that node is retired, and flakey's `/mcp/calendar` row admits only flakey, so
the stage-5 acceptance checks that path instead.) It then asks
Simon's normal assistant to call `mcp_google_calendar_busy`, checks its new
successful **tool result in the transcript**, and compares that result too.
A model answer alone does not count as verification. Output contains only busy
start/end times, never titles, locations, attendees or IDs. An empty day is
reported as empty, not populated with invented events.

If transport or assistant verification fails after consent, keep the saved
token. Repeat only the checks without another consent:

```sh
ssh -F /dev/null simonwjackson@rakku sudo claw-google-auth --verify
```

The assistant must be idle for its check. The verification prompt and real tool
result become part of Simon's existing private assistant conversation. A bounded
assistant result can be truncated on an unusually full calendar; verification
then fails rather than claiming a match. `sudo claw-google-auth --check` checks
placement, version, rendered/imported credentials, owner/mode and service state
without starting OAuth or requesting Google data.

## Classifier and checks

The app asks the front door's `fast` route (Jev, then Solar) with a two-second
timeout and accepts any returned model id. It falls back to the configured
mechanical model through the same grant. The grant permits `chat_completions`.
Monthly spending caps, cap reservations and their HTTP 402 path have been removed;
`monthly_cap_usd` is no longer a key field. Usage, prices and System One charges
remain recorded. Provider balances can still reject requests, and rate limits
still apply. Prepaid handling is accounting only, not a spending-cap exemption.

Focused checks (never run `nix flake check`):

```sh
nix build .#checks.x86_64-linux.claw-google-auth --no-link --max-jobs 1 --cores 1
nix build .#checks.x86_64-linux.pi-assistant-resources .#checks.x86_64-linux.pi-assistant --no-link --max-jobs 1 --cores 1
nix eval --raw .#nixosConfigurations.rakku.config.system.build.toplevel.drvPath
```

The wizard check exercises real local JSON/SSE HTTP endpoints and assistant
transcript validation. It also imports fixture Desktop JSON with the pinned
gog binary, checks the actual 0600 config file, and exercises exact OAuth scopes,
PKCE, state, local token/userinfo responses and private token import with a recording
gog command. It never calls Google or starts a real consent flow.

Build Rakku on Unzen, copy its closure as root (or signed), then switch Rakku.
Do not build or reboot Rakku. Check Home Assistant, Z-Wave, ai-gateway, all three
pi-assistant units and the Google app remain active. Roll back a failed switch
with `nixos-rebuild switch --rollback`; retain persisted OAuth and app state.

## Deployment evidence (2026-11-11 UTC)

- Implementation commits: `8fb95b65`, `943960f2`, `90598ac7` on `cairn`.
  Rakku generation **131** runs
  `/nix/store/3k9qmp0li936dzw5lipk66m6rwbyas5r-nixos-system-rakku-26.11.20260923.4975466`.
  Unzen built it. Zao relayed the closure through Rakku's root Nix daemon;
  Rakku did not build or reboot.
- All three focused checks passed. The wizard check passed **9 tests**,
  including real gog Desktop import/scope selection, local JSON/SSE transport,
  assistant RPC framing, and rejection of old/error assistant tool results.
  Nix formatting, Python formatting/static checks, Bash syntax and shellcheck
  passed. The existing Home Assistant lovelace deprecation warning remains.
- Rendered client: `pi-simon:pi-simon`, **0400**. Imported gog client:
  `pi-simon:pi-simon`, **0600**. The installed `claw-google-auth --check` passed
  and confirmed their values match without printing them. Unit text and the
  store-side template contain no plaintext client values. Existing encrypted
  secret entries stayed byte-identical; only two keys and SOPS metadata changed.
- Home Assistant, Z-Wave, ai-gateway, all three assistants, Google and maps are
  active. Only Google restarted, when the credentials were first deployed;
  every other service retained its pre-change start time. Home Assistant HTTP
  returned **200**. Z-Wave's real websocket returned its version greeting
  (driver **15.15.0**).
- Real assistant GetConversation/GetTranscript RPCs passed. Both loopback Google
  and the restricted HTTPS endpoint returned the expected **not_authorised**
  before consent. This proves transport, **not** access to Calendar data.
  Successful real-data comparisons remain deliberately pending Simon's consent.
- The installed interactive PTY path was exercised as `pi-simon` with both
  `TERM=dumb` and `TERM=xterm-256color`. Both runs declined the readiness gate:
  **no OAuth URL was made, no callback was exchanged, no account was saved**.
  Simon still needs only the one-time email selection and browser consent above.
- After the secrets were committed and deployed, `/tmp/client-id` and
  `/tmp/client-secret` on Zao were removed with `shred --remove`; their absence
  was checked again. No plaintext client values were found in committed source.
  Local deployment/check evidence is in `/tmp/google-client-evidence/` on Zao;
  that evidence directory is not required for future sign-in.

## App-only update through the application profile

`scripts/pi-assistant-deploy` assembles core, tsgo, web, apps and Atlas under the
application profile. For an apps-only update, keep the other installed components
pinned to their current store paths instead of rebuilding unrelated branch tips.
Build the committed local `assistant/apps` flake (there is no remote), assemble
with the script's `assemble` function and those installed paths, copy the closure
to Rakku, and set `/nix/var/nix/profiles/per-user/pi-assistant/application` with
`nix-env --profile ... --set <application>`. Restart only
`assistant-app-simon-google`. Retain the previous profile path for rollback.
Rakku does not build. Build the copied source on Unzen, then copy directly
Unzen -> Rakku with `nix copy --no-check-sigs`.

## Gmail cards (prepared, not deployed)

The gmail row now adds three model tools, mail_queue, mail_triage and
mail_send_card, and seven app-only tools, including mail_card_undo. Its exact
resources are
ui://gmail/queue.html, ui://gmail/send.html and ui://gmail/triage.html. Actual
resource wiring belongs in modules/openclaw/claw-tools.nix; modules/ai/gateway/ai-mcp-proxy.nix checks
the rendered table. The connector excludes legacy mail_send from registration.
The row still refuses it. App-only visibility must survive proxy forwarding.
Main's blanket Gmail deny is replaced by denies for the seven reader tools and
legacy mail_send: a blanket deny also rejects card tool calls under MCP Apps'
run policy. The row's closed allowlist and this deny leave exactly the three model
and seven app-only tools for main. The reader's seven tools stay unchanged.

The app profile, not mountainous, supplies Google source and built HTML. The apps
package.json files list includes views/dist/*.html. The views builder must commit
its self-contained dist output before packaging the combined app; no production
placeholder exists. Connector tests use test/views through GOOGLE_VIEWS_DIR.
Use the app-only application-profile update above when a deployment is approved.
These changes do not restart anything by themselves.

The 07:00 brief now shows mail_queue and its three counts rather than copying
mail text through main. Requested replies still go through the restricted reader,
which returns a draftId for mail_send_card. Only Simon's card button sends.

### Urgent phone notifications: blocked by current tool policy

Read-only inspection of OpenClaw 2026.11.3 docs on Yari confirmed that Android's
platform ceiling includes system.notify (docs/nodes/command-policy.md:33).
That is not proof that a paired phone declares and has approval for the command;
the same document requires declared, approved and gateway-allowed commands.
The nodes tool is a separate agent tool (docs/tools/index.md, Gateway and nodes).
Simon's generated gateway tools.allow has neither nodes nor a node tool group;
main therefore cannot call system.notify. No other approved notification path was
found. No urgent-mail job was added and no notification policy was widened.
The existing :15 mail-not-me reader-owned filing job is unchanged. Enabling an
hourly main-owned :45 urgent check needs a narrow permitted notification path
first; it must not post nonurgent results to chat.
