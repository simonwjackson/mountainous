# Fuji is gone: get its data back

For somebody who has aka, Unzen and GitHub, and no fuji. These steps bring Forgerie's history, the chats, the settings, unsaved
edits and the projects to another machine, to read or to go on with. To set up fuji itself again, go to step 7.

**Tried on Jan 1, 2027:** steps 1 to 6 from Myoko, with samples and with nothing that came from fuji: both databases, three whole
chats, four settings files, three folders of unsaved edits, Forgerie's commits and Wayfare. What had not changed on fuji since the
copies was the same there, by checksum or by commit. **Not tried that day:** everything at its full size, a start of the server, a build
of the system, and step 7. The times below are of those samples.

Work on Myoko, or on any machine that may log in to Unzen and to aka as root. A machine without that access cannot begin.
The restored files hold private chats: put them in a folder that only you can read (`umask 077`), and delete it when you are done.

## 1. These instructions (3 s)

Use HTTPS. It needs no login here, and SSH to GitHub did not work from every machine.

```sh
umask 077
git clone -b main-candidate https://github.com/simonwjackson/mountainous.git
cd mountainous
```

## 2. The password and the programs (3 s)

Give the later commands in this same shell and folder. What opens the password, and what to do without Unzen, stands in
[home-copy.md](home-copy.md), "From the daily copy, with Fuji gone". The way without Unzen was not tried.

```sh
export RESTIC_PASSWORD_COMMAND="$PWD/scripts/secret-value $PWD/secrets/hosts/fuji.yaml home-copy-password"
nix shell nixpkgs#restic nixpkgs#sqlite
```

Always give restic `--no-lock`: then it only reads the store.

## 3. The newest chats and the database (13 s for the database)

They are in `areas-often`, which gets a copy every 3 minutes. The nightly copy has them too, but older. Take the version's full name
from its file instead of asking restic for the list: there were 1,929 versions. The date in the first line says how old the newest one is.

```sh
ssh root@aka 'ls -lt --time-style=full-iso /var/lib/areas-often/repo/snapshots | sed -n 2p'
ID=$(ssh root@aka 'ls -t /var/lib/areas-often/repo/snapshots | head -n 1')
restic -r sftp:root@aka:/var/lib/areas-often/repo --no-lock restore "$ID:/chats" --target ../chats \
  --include /server.sqlite --include /server.sqlite-wal --include /server.sqlite-shm
```

- One chat: `--include /sessions/<chat id>`. Everything: no `--include` at all (not tried that day).
- Keep the `-wal` file beside its database: the newest changes are in it.
- Look at a copy, never at the only one: `cp -r ../chats ../look`, then `sqlite3 ../look/server.sqlite 'pragma integrity_check'` says `ok`.
- The list of projects is in the table `settings`, under `projects`.

**Do not start the server on these files** on a machine with a network while the old fuji can still run: it goes on with the work that was cut.

## 4. Settings, code and workers' folders (2 to 3 s for each sample)

They are in the nightly copy. Its list is short, so restic can show it. Take the newest version with the tag `night`.

```sh
restic -r sftp:root@aka:/var/lib/home-copy/repo --no-lock snapshots
restic -r sftp:root@aka:/var/lib/home-copy/repo --no-lock restore <ID>:/agents --target ../agents --include /.config/forgerie-rs
```

The parts are `/agents` (the home folder with settings), `/code`, `/work` (workers' folders), `/cache` and `/chats`.

## 5. Unsaved edits (1 s for 6.6 MiB)

Here too the full name comes from the file: listing all versions ran out of memory. The paths are the ones on fuji.

```sh
ID=$(ssh root@aka 'ls -t /var/lib/home-copy-work/repo/snapshots | head -n 1')
restic -r sftp:root@aka:/var/lib/home-copy-work/repo --no-lock ls "$ID" /var/lib/forgerie/workspaces
restic -r sftp:root@aka:/var/lib/home-copy-work/repo --no-lock restore "$ID" --target ../unsaved --include <path>
```

## 6. Commits and projects (2 to 3 s each)

Forgerie's commits are on aka, not on GitHub. The second command gets what is no branch: old tips, stashes and worktrees.

```sh
git clone root@aka:/srv/fuji-git/var/lib/agents/code/sandbox/forgerie-rs.git ../forgerie-rs
git -C ../forgerie-rs fetch origin '+refs/*:refs/copy/*'
```

A project comes from GitHub with `gh`, which is signed in on Myoko and Yakushi. A plain `git clone` of a private repository failed on
Myoko: git there has no login. A machine outside the fleet needs `gh auth login` first (not tried).
Then compare it with aka, which can have commits that were never pushed. On that day GitHub's Wayfare was 3 commits behind, and aka had them.

```sh
gh repo clone simonwjackson/wayfare ../wayfare
git -C ../wayfare fetch root@aka:/srv/fuji-git/var/lib/agents/code/github/simonwjackson/wayfare.git main
git -C ../wayfare log --oneline origin/main..FETCH_HEAD
```

**To build a system without fuji:** `flake.nix` takes `forgerie-rs` and `device-launch` from an address on fuji. Nix cannot take the
pinned commit from aka directly ("Server does not allow request for unadvertised object"). It can from the clone above:

```sh
REV=<the rev of that input in flake.nix>
git -C ../forgerie-rs branch "pinned-$REV" "$REV"
nix flake prefetch "git+file://$(realpath ../forgerie-rs)?ref=pinned-$REV&rev=$REV"
```

Give that `git+file` address to the build with `--override-input forgerie-rs`, and do the same for `device-launch`. No build was
tried this way. For fuji itself none is needed: aka keeps its last two systems ready built.

## 7. A new fuji (not tried)

[fuji-fresh-install.md](fuji-fresh-install.md), "The machine is lost", has the steps and says what was tried of them and when.
Simon has to begin: only he can make the machine in Oracle's console.

## What does not come back

- What was made after the last copy. Look at the dates in steps 3 to 5 first: a timer that was off leaves a longer gap.
- The key of the vault's voter. It gets a new one: `vault-stand-ins.md`, "Another voter".
- `node_modules`, Rust's build folders and caches. They are made again.
