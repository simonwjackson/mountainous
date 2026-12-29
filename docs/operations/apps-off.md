# Simon's own apps that are off

Simon decided on 2026-12-28 which of his own apps keep running. Pyxis with
pyxis-mcp stays on. Off, with code and data kept:

| App | Host | Brought back by |
|---|---|---|
| groceries, knowledge, meetings, storia, synth, pace | Rakku | deleting its `enable = false` line in `modules/hosts/rakku.nix` |
| ossicle (for the time being), youtube | Unzen | deleting its `enable = false` line in `modules/hosts/unzen.nix` |
| pace2, the budgets in OpenClaw | Rakku, Yari | `true` in `modules/pace/_on.nix` |

`mountainous.serviceApps.<name>.enable = false` removes the units, secrets,
tailnet node, deploy profile, nightly update and yt-dlp refresh. It keeps the
account, `/var/lib/<name>`, its mount on Rakku, the signed profile in
`/nix/var/nix/profiles/apps/<name>` and the updater's gate file on Unzen.

## Bring one back

1. Change the one line. Deploy Rakku or Unzen. The app starts with the version
   and data it stopped with, under its old tailnet name.
2. For an app with a nightly update, deploy Unzen too, and move the updater's
   checkout (below). The timer returns with the deploy.
3. Meetings: set `meetings-upload.enable = true` in `modules/hosts/myoko.nix` too.
4. Pace 2: deploy Rakku, then Yari.

Pace 1 did not run before either (docs/operations/pace2.md). Its line alone does
not start it.

## Code

`/srv/lakes/towada/code/git/<repository>.git` on Unzen: bare repositories with
every ref, two copies on the pool, readable by simon only. storia is `no-evil`.
`proseql` is there because Pyxis, Ossicle and Meetings are built from it.
The repositories are private: push none of them anywhere else without asking
Simon. `flake.nix` names these addresses for every machine.

Each has `uploadpack.allowAnySHA1InWant = true`. Without it Nix cannot fetch a
locked commit that is no longer the tip of its branch.

A new version of Pyxis reaches the nightly update by a push to its branch there:

    git push ssh://simon@unzen.hummingbird-lake.ts.net/srv/lakes/towada/code/git/pyxis.git service-apps-unzen

The updater runs on Unzen as root. Its key may only read these repositories
(`modules/service-apps/app-sources.nix`): every one in that folder, also one that
belongs to no app here. It reads `flake.nix` from its own checkout, which nothing
moves by itself. After this change lands, and before Zao goes:

    git -C /var/lib/app-updater/repository fetch origin main-candidate
    git -C /var/lib/app-updater/repository checkout --detach FETCH_HEAD

## Data

The data stays where it was. A compared copy lies on Unzen, root only, two
replicas (`scripts/service-apps-copy-state` says how). Once the services have
stopped, take the last one:

    scripts/service-apps-copy-state after-stop rakku groceries knowledge meetings storia synth pace pace2
    scripts/service-apps-copy-state after-stop unzen ossicle youtube

It fails unless source and copy are the same and each database is whole. After a
failed run take a new label, such as `after-stop-2`: a label is never written twice. Pyxis's import reads a copy of
Ossicle's data folder.
