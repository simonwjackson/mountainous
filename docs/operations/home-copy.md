# Get back files that were deleted on the chat server

Fuji keeps two ways back. `modules/storage/home-snapshots/home-snapshots.nix` and
`modules/storage/backup/home-copy.nix` say how and why.

| | Snapshots | Daily copy |
| --- | --- | --- |
| Where | the same disk, `/permafrost/snapshots` on Fuji, for root only | another machine, `mountainous.features.home-copy.store`: Aka |
| When | every 15 minutes, kept two days; the oldest go earlier below 20 GiB free | 10:05 UTC, every version kept until somebody thins them out |
| Who can delete it | root on Fuji | an account on Aka with the password; nobody on Fuji, root included |
| For | a deleted or overwritten tree | a lost disk or machine |
| **Not in it** | `/tmp`; in `/home/simonwjackson`: what programs fill again in `.cache` (`nix`, `uv`, `pip`, `pnpm`, `go-build`, `sccache`, `huggingface`, `ms-playwright` and the like: `modules/fleet/chat-server.nix` names them; all else in `.cache` is in it), `.cargo`, `.rustup`, `.npm`, `.npm-global`, `.bun`; every `node_modules`; every Rust `target`; `/home/simon/whomever-ci` | the same |

## From a snapshot

Only root can enter the folder with the snapshots. From Zao, first the times that have the
path, in UTC and in Denver's time, then the one from before the accident:

```sh
ssh -F /dev/null root@fuji home-restore /home/simonwjackson/code/sandbox/<project>
ssh -F /dev/null root@fuji home-restore /home/simonwjackson/code/sandbox/<project> <time>
```

It takes seconds and no room, since the bytes are shared with the snapshot, and while it runs no
snapshot is deleted. `node_modules` and `target` come back empty. It overwrites nothing: when the path exists, the old one comes back beside it as `<path>.from-<time>`.

## From the daily copy, with Fuji running

As root on Fuji, `restic-home` is restic with the repository and password set:

```sh
restic-home snapshots
restic-home restore <ID> --target /permafrost/restore --include /simonwjackson/code/sandbox/<project>
```

## From the daily copy, with Fuji gone

**All steps in order: [fuji-gone.md](fuji-gone.md).** The newest chats are not in this copy but in `/var/lib/areas-often/repo` on aka,
with the same password; step 3 there gets them.

The password lies encrypted in `secrets/hosts/fuji.yaml`, `home-copy-password`, in this
repository on GitHub. `~/keys/secrets-key` on Unzen opens it, and so does Simon's master key, which
lies locked as `~/keys/zao-master-key.age` on Unzen and Aka (`age -d`, his passphrase). Without a
key and without Fuji nobody can read the copy. From a checkout on Myoko, or any
machine that may log in to Unzen and to Aka as root, this lists it on Aka;
put `restore <ID> --target <folder>` in place of `snapshots` to get files:

```sh
./scripts/secret-value secrets/hosts/fuji.yaml home-copy-password |
  ssh -F /dev/null root@aka \
    'read -r RESTIC_PASSWORD; export RESTIC_PASSWORD; nix run nixpkgs#restic -- -r /var/lib/home-copy/repo --no-lock snapshots'
```

To thin out old versions, which only works on Aka, send the password the same way to `home-copy-thin` there: it keeps 14 days,
8 weeks and 12 months. It only shows what would go, until `--really` is added. **Never use `restic forget` directly:** restic counts back
from the newest version, so 14 versions with a wrong date in the future made all 30 good ones go in a test. The script stops at a
date in the future, and at two versions on one day, where only the last would stay.

### The store is made once, by hand

The nightly job never makes one. When it finds none, or cannot reach it, it ends with an error and copies nothing: `home-copy.service`
stays failed, and Beszel reports it. First find out where the old one went. Only for a new machine that keeps the copy, as root on Fuji:

```sh
restic-home init
```

### A night that is not whole

When some files could not be read, the version is there without them, and `home-copy.service` on Fuji ends with 3 and stays failed:
Beszel reports that. The names stand in its journal. It ends with 4 when the version was written and reading back found the store
not sound. Neither is tried again the same night: that would only add a second version. Aka's own check sees only that a version came, not whether it is whole.

## The agents' tools, if they are lost

`.npm`, `.npm-global`, `.bun` and every `node_modules` below `code` are in no snapshot. On Fuji nothing of the agents lives in
them alone: their programs (`rg`, `fd`, `bun`, `node`, `python3`, `chromium`) are part of the system, and the pi profile,
`~/.local/share/forgerie/agent` with its own `node_modules`, is in the snapshots. Only three packages of the profile lie below
`code`: `pi-youtube-transcript`, `ebay-seller` and `pi-mobbin`. Run `npm ci` in each, or `packaging/fuji/config.sh` of
forgerie-rs on Zao, which brings the whole profile again.

## Uncommitted work, every 15 minutes

`uncommitted` of an area turns it on (`uncommittedAlso` adds folders elsewhere; `mountainous.features.home-copy.work.folder` on a host without areas): what is in no commit in the work copies goes into a store of its own, `/var/lib/home-copy-work/repo` on the machine that keeps the nightly copy, with the same password. aka says so when none came for 3 hours; the nightly copy keeps its own alarm.

- Once, by hand, before the first run, as root on the host: `restic-work init`. The job itself never makes a store.
- Look and take back: `restic-work snapshots`, `restic-work restore <id> --target /tmp/back --include <path>`.
- When `restic-work snapshots` is killed for memory (fuji, 2026-12-31: 309 versions, limit 6 GB): do not ask for the list, and not for `latest`, which also reads every record first. On aka as root, `ls -t /var/lib/home-copy-work/repo/snapshots | head -n 5` names the versions, the newest first; `ls -l --time-style=full-iso` there shows when each came. Then on fuji as root, with the full name of 64 characters: `restic-work restore <full id> --target /tmp/back --include <path>`. Give `--target` a place with enough room. Without fuji: [fuji-gone.md](fuji-gone.md), step 5.
- Why: until the change with `--record-path` each version named every file, 295 562 of them, 39 MB. New ones name only the folders. The old ones stay as they are and can be read, so the list stays too big as long as they are there. Listing takes about 200 MiB for each of them (measured with 12), and `home-copy-work-thin` begins with the same list: do not start it on aka while hundreds of them are there.
- What was skipped stands in `journalctl -u home-copy-work`: files above the limit (they wait for the night) and repositories that git cannot read (then the unit fails).
- Nothing thins it by itself: `home-copy-work-thin`, on aka as root, with the password on standard input. It shows first; `--really` does it. One version an hour stays for 2 days, one a day for 30. When a thinning was killed in the middle, its lock stays and every later one stops at it: on aka as root, with the same password, `restic -r /var/lib/home-copy-work/repo unlock` (never `--remove-all` while a copy may run), then thin again. The same holds for `home-copy-thin` and `/var/lib/home-copy/repo`. Afterwards the files have to belong to the account: the thinning does that at its end.

**A version with the tag `cut` comes from a look that had no time for all folders.** Every file known from earlier looks is in it, with what it holds now. New files of some folders may be missing. `restic-work snapshots --tag cut` lists those versions; `restic-work cat snapshot <full id>` shows the tags of one. For a new file that is missing there, take an older version without the tag, or a later one. The log line `THIS VERSION` says how many files a version holds; `This look` says how many of them that one look found.

A run looks for 7 minutes at most, and never past 9 minutes after its start; earlier when the last sending was slow, so that the sending fits into the 14 minutes. What was edited in the last day goes first, in every run, for at most two thirds of the time. Then the round goes on where the last one stopped. A run that had no time for all says `CUT` and fails. A place where two looks in a row were cut is left out for a day, by name. A look tells the store whether it was whole or what it could not read, and aka says it when none was whole for 3 hours.

## Commits that no other machine has, every 5 minutes

`commits-copy` on fuji pushes each repository with work that is not in the main branch of a remote on GitHub or GitLab (`hosts`), all refs, to a bare one below `/srv/fuji-git` on aka, at the same path: `/x/y/.git` is `/srv/fuji-git/x/y.git`. Detached worktrees lie there as `refs/worktree-heads/`, stashes as `refs/stashes/`, a ref directly below `refs/` in `refs/top/`. A repository's own refs in one of these names, or in `refs/kept/`, lie in `refs/own-<name>/`: the store keeps `refs/kept/` for itself and refuses a push to it. aka keeps the old tip of all that is rewritten or deleted on fuji as `refs/kept/<ref>/<commit>`; the account that pushes can neither read nor remove anything there (who may log in to aka as root still can). aka tells it when no run took all of them for 30 minutes: that nothing came, or which repositories fail. A store that is new or was emptied gets everything again, and each repository goes again once a week.

- Take one back, as root on aka: `git -c safe.directory='*' clone --no-local /srv/fuji-git/x/y.git` (`-b BRANCH` when it has no `main`), then in the clone `git -c safe.directory='*' fetch origin '+refs/*:refs/copy/*'` for what is no branch.
- A partial or shallow clone cannot be pushed. For those `/srv/fuji-git/x/y.git.files/` has one file for each change, the newest is the whole: the refs, an empty line, a pack. Clone from its remote, then `sed '1,/^$/d' FILE | git index-pack --stdin` in the clone, and `git checkout` a commit that `sed '/^$/,$d' FILE` names.
- What failed stands in `journalctl -u commits-copy` on fuji. It tries again at every run.
- Files above 4 GiB for one repository are a failure: look, and delete old ones by hand.
- What only a reflog names, and the index, are in the nightly copy.
- Nothing is cleaned away on aka by itself.
- Once, when the store is set up over a folder that root filled: `chown -R commits-store: /srv/fuji-git`.

## What the nightly copy does not hold

It names every folder that says it is a cache (`CACHEDIR.TAG`) and every subvolume inside /home that nothing mounts. A subvolume that is not known as made again (`madeAgain`) ends the night with 6: the version is there, without it.
