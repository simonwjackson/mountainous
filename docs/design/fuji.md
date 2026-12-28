# fuji, designed as a system

State: a design, nothing built (Dec 28, 2026). All of it goes onto `main-candidate`. Words: *measured* means seen on the machines; *estimate* and *open* say what they are.

## 1. Goal, and how each part is measured

fuji is replaceable. It is rebuilt from mountainous and the copies in about an hour, and at most 5 minutes of chats are lost.

| Promise | Measured by | Alarm |
| --- | --- | --- |
| At most 5 min of chats lost | Age of the newest good copy: now, minus the time its snapshot was taken on fuji. Not the time when the copy ended | Older than 5 min: a mark. Older than 10 min: a message |
| Back in about an hour | The rebuild test in a VM with invented chats writes down each step's time. The real time comes from the first install | The test fails above its limit |
| The copy can be opened | Every day on aka: each chat database that changed is opened and checked (`quick_check`); the server starts on a copy, without network and without keys | A day without a good trial |
| Nothing without a reason | The list of section 5 against the evaluated system | The check fails |

The alarm by age runs on **rakku**, beside the alarms that are there. aka cannot report that aka is off.

Two things stand against the hour today:

- **mountainous takes nine or more inputs from zao** (`git+ssh://simonwjackson@zao…` in `flake.nix`). *Open:* whether fuji's system evaluates while zao is off. The rebuild test has to run without zao, and what fuji does not need must not be fetched.
- **Forgerie's server is installed by `scripts/live.sh`**, not by mountainous. Its flake already has `server`, `runner` and `launch` for aarch64; they become an input with a fixed commit. `live.sh` also lays down AGENTS.md, playbooks and probes; the module has to do that too.

## 2. Keys first (Simon decides; no key is changed yet)

### What is so today (*measured*, 7 days to Dec 28)

zao's account of the agents signs in with Simon's own RSA key. Root accepts it on every machine.

| Machine | Sign-ins as root from zao | As `simon` from zao with that key |
| --- | --- | --- |
| unzen | 3,344 | 26,651 |
| fuji | 2,135 | 15,365 |
| yari | 1,369 | 23,279 |
| aka | 910 | 135,556 |
| myoko | 289 | 52,408 |
| yakushi | 204 | 22,251 |

- **`simon` is as good as root.** `sudo` asks for a password, but `@wheel` is a trusted user of the Nix daemon. So limiting root alone closes nothing: the builds must stop signing in as `simon` too.
- On zao the agents' account has `sudo` without a password.
- The count is of sign-ins, not of people or of tasks.

### What agents need root for

| Need | Machine | Instead |
| --- | --- | --- |
| Put a new system in place | all | `switch-to COMMIT`: the machine itself takes a commit of `main-candidate`, builds nothing it was not sent, goes back by itself when nobody confirms |
| Look: journal, units, disks, memory | all | `look WHAT`, a fixed list that only reads |
| Start or stop one service | all | `service start\|stop\|restart NAME`, from a list for each machine |
| Get deleted files back | fuji | `home-restore`, as today |
| Copies, and trials of them | aka, unzen | the machine that keeps them fetches; no agent takes part |
| Matrix database, vault, assistants | yari | named commands from their guides (`docs/operations/openclaw-yari.md` alone names root 20 times and more) |
| pyxis, media, AI staging | unzen, rakku | named commands; pyxis has an account of its own already |
| Repairs like those of the last two days | any | no command can foresee them: **a root key for a set time, given by Simon** |
| Builds | aka, myoko, yakushi, ibuki | an account `builder` without `wheel` |

**The honest limit:** `switch-to` is root in another dress, because whoever may write to `main-candidate` decides what the machine becomes. It gives a record, a way back and one narrow door. Real protection comes only if Simon, or a key that agents do not hold, signs the commit.

### The key that opens the secrets gets changed

Simon's `id_ed25519` on zao opens every file in `secrets/`. Every agent on zao can read it, and it lies in older copies: in `/home/simon` of the old fuji since October, so in the nightly copies of Dec 26 and 27 on aka (encrypted) and in the archive `fuji-rescue-20261227/rest/home-simon.tar.zst` on unzen and aka (not encrypted, root only). On Dec 28 it came to the new fuji with the settings, was taken away the same day, and is in none of its snapshots or copies. Those old copies are the only full ones of the old fuji and stay untouched. **Only a new key ends it.** A firm step of the `fleet` role, in this order:

1. A new key, made where no agent can read it. One copy locked with a passphrase that only Simon has, as `~/keys/zao-master-key.age` on unzen is now. He opens that copy once, before anything else changes.
2. `.sops.yaml` names both keys, and every file is encrypted for both (`sops updatekeys`). Each machine's own key stays as it is, so no machine notices.
3. Proof: with the new key alone every file opens. A machine switches and has all its secrets.
4. The old key leaves `.sops.yaml`; every file again. Until this step the way back is to do nothing; after it, the commit before it.
5. **What the old key could read counts as read:** git keeps the old files, and the old key opens those for ever. So the secrets themselves change too, the strongest first: Tailscale's sign-in, GitHub, Oracle's keys, the passwords of the copies.
6. Where the old key signs in by ssh, it goes from `authorized_keys`.

Not covered: whoever copied a secret before step 5 has it until that one is changed. The passwords of the copies need care: restic takes a new one beside the old, and the old one goes only when a restore with the new one has opened.

### Proposal

1. The new fuji gets a key of its own. **Simon's key never lies on it.** That is part of stage 1 and breaks nothing that exists.
2. The other machines get `builder` and the named commands beside today's keys. Agents change over; the counts above show what still uses the old way.
3. When a machine has had a week without an old sign-in, its root stops accepting the key that agents hold. One machine at a time, myoko last.
4. zao comes with its move to main-candidate (section 8).

**The way back:** Simon's devices keep root by a key of his that no agent has; it is tried first. Each change of keys is a switch that undoes itself after 10 minutes unless a second sign-in confirms it. fuji and yari also have Oracle's console.

**What would stop on day one if root were simply closed:** every switch and deploy by an agent; the copies of zao's chats to unzen (they sign in as root); `home-restore` from zao; the guides for yari's assistants, for Matrix and for the vault; my own tools; and, if `simon` closes too, every build that `forgerie-launch place` sends. So nothing is closed before its other way works.

**Decision for Simon:** may agents switch a machine by themselves to a reviewed commit, or does each switch need his yes? I recommend: by themselves for fuji, aka and yakushi; his yes for myoko, yari and unzen.

## 3. Data, places, owners

| Kind | Place | Area | Owner, stage 1 → 2 | Snapshots here | Copy elsewhere |
| --- | --- | --- | --- | --- | --- |
| Chats, server database, attachments | `/var/lib/forgerie` | `@chats` | `agents` → `forgerie` | 15 min for 3 h, hourly for 48 h | every 2 min to aka; daily from aka to unzen |
| Work copies | `/var/lib/agents/work` | `@work` | `agents` | none | what is in no commit: every 15 min |
| Code | `/var/lib/agents/code` | `@code` | `agents` | hourly for 48 h | nightly, and GitHub |
| Settings, tools, logins | `/var/lib/agents` | `@agents` | `agents` | hourly for 48 h | nightly |
| Caches | `/var/lib/agents/.cache` | `@cache` | `agents` | none | none |
| Who the machine is | `/permafrost`, `/var/lib/tailscale` | `@permafrost`, `@tailscale` | root | none | encrypted, after each change |
| `simon` | `/home/simon` | `@home` | `simon` | none | nightly |
| Programs | `/nix` | `@nix` | root | none | none: made again |

Accounts: `agents` has uid 1001, a shell and a user systemd; all files on the copies have that number already, so **stage 1 changes no owner**. `forgerie` has a fixed number below 1000, no shell and no sign-in. `simon` is the only admin.

**`/` is in RAM.** A folder that is not mounted looks empty and takes writes until the next start. So the server's unit has `RequiresMountsFor=/var/lib/forgerie`, and does not start without the marker file `.this-is-the-chat-store` in it. The installer or the restore puts the marker there, never the unit.

**Old paths.** `/home/simonwjackson` is a link to `/var/lib/agents`, and in it `.local/share/forgerie-rs` a link to `/var/lib/forgerie`. *Tried on a small sample:* git, its worktrees, `safe.directory`, direnv work through a link; git's `includeIf` with the old path does not; `du`, `find` and `cp -a` on the link itself see only the link. No copy may therefore start at a link.

**Work outside the data folder.** Forgerie fixes `workspaces` below its data folder. It gets a setting, `FORGERIE_WORK_DIR`. Until then the area is mounted at both places.

**`/home/simon` stays needed.** `whomever-ai` (7.6 GB: voices, models) and `whomever-ci` are used by `scripts/check.sh`, `scripts/check-remote.sh`, `scripts/host.sh`, `tools/models/phone-ai-service.sh` and `tools/models/photos-check.sh` in whomever. Once those point to another machine, both can go.

### Room and metadata

Of the old disk's metadata /nix held 35 %, the live /home 28 %, the 150 snapshots 27 % (*measured*; the snapshots held 30.4 GB in all, both copies of the metadata counted). Work copies were the largest part of that, so they get none. 15 GiB at the end of the disk stay without a partition. No balance runs by itself. A warning comes when the chats pass 40 GB.

## 4. Two modules

**`areas`**: what a place is. Usable for any service, on any machine.

```nix
areas.chats = {
  path = "/var/lib/forgerie"; owner = "agents"; marker = true;
  snapshots = { every = 15; all = 3; hourly = 48; };
  copy = { to = "aka"; every = 2; alarmAfter = 10; };   # minutes
  trial = { databases = "sessions/*/state.sqlite"; every = "daily"; };
};
```

From this come the mount, the owner, the snapshots, `restore PATH [TIME]`, the copy with its narrow key, the alarm and the trial. Where the disk is not btrfs, `snapshots` is refused when the system is evaluated, and `copy` uses the slower way by files. It takes the place of `home-snapshots`, `home-copy` and `chat-server`'s lists; their scripts and tests are kept as far as they fit.

**`forgerie`**: server, runner, launcher as fixed packages; their unit; the port on Tailscale only; AGENTS.md, playbooks, probes; the areas it needs. Nothing in it names fuji or btrfs.

### Where the copy goes

| | aka | unzen |
| --- | --- | --- |
| Disk | btrfs: takes the changes between two snapshots (`btrfs send`) | bcachefs: only by going through all files |
| A run | about 5 MB in 2 min (*from measured changes*); its time is *open* | zao's chats today: 46 to 127 s, once 320 s (*measured*) |
| Off in the last weeks | not since Nov 25 | Dec 17 to 23 |
| Room | 3.9 TB | 26 TB |
| Against | builds run there, and agents are root there today | it was the one that was off |

**aka is first; unzen gets a copy from aka once a day.** aka fetches with a key that can only send changes of named areas. fuji holds no key to its own copies.

**When aka is off:** the alarm comes after 10 minutes. fuji keeps the last snapshot that both have, for up to 3 days, and the next run sends everything since then. After that a full copy is needed: about 8 GB, 2 to 3 minutes (*estimate*, at 56 MB/s). Meanwhile the chats are on fuji alone, and the promise of 5 minutes does not hold. If that is not enough, unzen must fetch by files when aka has been silent for 15 minutes; I would first live without it.

## 5. What fuji gets: from zero

The evaluated system of the new fuji has 248 things. Each has a line with its origin, verdict and reason in [fuji-inventory.tsv](fuji-inventory.tsv).

| Kind | keep | change | go | look |
| --- | --- | --- | --- | --- |
| service | 58 | 8 | 7 | 5 |
| timer | 1 | 6 | 2 | 0 |
| socket | 2 | 0 | 1 | 0 |
| user service | 4 | 0 | 0 | 0 |
| account | 13 | 2 | 1 | 0 |
| secret | 5 | 1 | 8 | 0 |
| secret file entry | 0 | 0 | 3 | 0 |
| package | 73 | 5 | 19 | 4 |
| firmware | 0 | 0 | 11 | 0 |
| kernel module | 3 | 0 | 0 | 0 |
| port | 3 | 0 | 0 | 0 |
| setting | 0 | 0 | 1 | 2 |
| **all** | **162** | **22** | **53** | **11** |

| What goes | Why | Done by |
| --- | --- | --- |
| Firmware, 11 packages, 0.88 GB | a virtual machine has none | `oracle-vm`: yari changes too, on purpose |
| bootvine | text is better on an emergency console | `oracle-vm`: a value `none` for `bootScreen` |
| Oracle's keys and settings, 3 secrets | they only feed a figure on the desktop's bar; whoever has them can act on fuji at Oracle | `desktop` gets them, `base` loses them |
| Two notify secrets, three `pi` secrets, `app-deploy`, notify-sync | readable by `simon` only, and nobody works as `simon` here | `chat-server` takes no part in them |
| Syncthing's pair, `nix-signing-key` in `secrets/hosts/fuji.yaml` | read by no module of fuji | the file |
| Forwarding (`routingFeatures = both`) | fuji offers no route and is no exit node (*measured*) | `server`: off by default; machines that route say so. *Open:* which do |
| Manuals, installer tools, lvm, bcache, nano, strace, logrotate, fstrim | nobody uses them here | a layer `minimal`, which fuji names |
| `--repair` of btrfs-room | no balance by itself where an area with a reserve is declared | `areas`; the look and the alarm stay |

Without these the system is about 3.7 GB instead of 4.66 (*calculated from the built system*). Chromium is the next 1.35 GB; it stays until it is known whether the agents' browser tests need it on fuji.

**Other machines must not change by accident.** Before a change to `base`, `server` or `oracle-vm` lands, the evaluated system of every machine is compared before and after; each one that differs is named with its reason. *Not done yet:* the run over all machines was stopped on aka.

**The check.** `checks.fuji-reasons` evaluates fuji and compares the names with the list. A name without a reason fails it, and so does a reason without a name. fuji's evaluation takes 13 s on aka (*measured*). It costs a line for each new thing, and some at every update of nixpkgs. If that becomes a nuisance, NixOS's own basic tools leave the check; services, timers, accounts, secrets and ports stay.

## 6. Two stages, one wipe

| | Stage 1, with the wipe | Stage 2 |
| --- | --- | --- |
| Accounts | `agents` runs everything; `forgerie` exists | `forgerie` runs the server; commands run as `agents` |
| Owner changes | none | `/var/lib/forgerie` only |
| Forgerie | user service, as today | system service |

**Only three things need a wipe:** the partitions, the file system, the reserve. Places, areas, owners, accounts can change on the running machine.

**Work in Forgerie for stage 2:** 66 lines in 25 files expect a user systemd (*counted*). The runner has the chats' folder and starts the commands; it has to be split, and the part for commands runs as `agents`. The server runs git in the agents' repositories; that has to happen as `agents`, or git refuses, or the agents' hooks run with the server's rights.

**Chats that go back to zao** name `/var/lib/…` paths. zao then needs the links the other way round. That is a change of zao, so it waits for section 8, or the move script rewrites the paths.

## 7. The failure of Dec 27, 5:55 PM

*Proven:* a balance that I had started ran from 5:55:25 PM. Its last line in the journal is of 5:55:32 PM, at "update data pointers"; from then on the file system was read-only. The kernel was 6.18.53, which lacks both mended faults of the balance on ARM (6.18.61 and 6.18.68). The metadata was short of room, and 152 trees of a broken-off move of data are left on the disk. The disk itself reports no fault. *Fits, not proven:* one of those two faults. The same kind of balance had gone well at 7:14 AM that day, and the merges went well in 6 of 6 tries on a copy, so nobody has made it happen again. *If it came again on the new fuji:* the file system would go read-only and the server would stop. The chats would be on aka, at most a few minutes old. A restart would show whether it mounts; if not, fuji is rebuilt. It is less likely, since nothing starts a balance and the kernel has both repairs. An unknown cause would not be prevented, only survived.

## 8. Later: zao to main-candidate

A step of its own, not now. zao is defined only on `unified`, which has no common ancestor with `main-candidate`; it runs NixOS 26.05 of Mar 13, fuji's is 26.11.

- **What it needs:** its disks, NVIDIA card with driver 580.142 and Intel i9-11900H; Korri's compositor and daemon; dictation; printing, avahi, Bolt, fail2ban, thermald; seven secrets in another format (agenix, here sops); home-manager's files (here hjem). About 20 services of the user run beside it, both Forgeries among them; they are not in the system and must survive.
- **mountainous needs zao too:** the service apps are fetched from project folders on zao. They should come from GitHub before zao is touched.
- **Risk:** high. It is Simon's desktop and today's chat server; a jump of half a year of NixOS changes driver, kernel and database versions at once.
- **Compare before any switch:** write `modules/hosts/zao.nix`; evaluate both systems; compare services, timers, accounts with their numbers, mounts, ports, kernel, driver and packages with the script behind section 5. Each difference gets a reason. Build it, start it in a VM without the card, then switch only when the chats live on fuji, with the old system as the entry to go back to.

## 9. Tests

| Test | Proves |
| --- | --- |
| Rebuild in a VM from an empty disk, invented chats, zao not reachable | time of each step; every file and owner as before |
| Start with each mount missing in turn; without the marker | the server refuses, and nothing is written to RAM |
| Copy: writing goes on; aka off for a time; the line breaks in the middle | age, catching up, alarm, no half copy counts as good |
| Restore a deleted chat, a work copy, a whole area | `restore`, by old and new path |
| Keys: each named command, and what is beside it | refused: a shell, another area, writing |
| Old paths: git, worktrees, Cargo, node, direnv, `--delete` on the new places | links hold; rsync-guard refuses |
| Stage 2 in the VM: the owner change on a filled disk | no wipe needed |
| Total loss | Oracle's stock image, then `kexec-installer` for aarch64, which mountainous has |

**Total loss cannot be tried on a second machine at Oracle:** fuji's disk uses all of the free 200 GB. A VM with the same stock image is the nearest. The part at Oracle itself stays unproven until the first real install, unless that install goes this way on purpose.

**Who the machine is, to be kept elsewhere, encrypted:** ssh host key (it opens the secrets), Tailscale's state, machine-id, user numbers; Forgerie's token; logins of the models, GitHub, npm; the agents' ssh key. The trial restore also checks that this list is complete.

## 10. Order and times

Times are for my own work with the tools, and rest on runs of the last days: a VM test 40 to 150 s, fuji's system 50 s, the installer 200 s. Reviews by 8d35 and Simon's decisions come on top; I have no basis for their length.

| Step | Time (*estimate*) | Waits for |
| --- | --- | --- |
| 1. 8d35 attacks this design | - | - |
| 2. Compare all machines; `minimal`, `oracle-vm`, secrets; the check of reasons | 30 to 45 min | 1 |
| 3. `areas` with copy, alarm, trial and its tests | 60 to 90 min | 1 |
| 4. `forgerie` module; `FORGERIE_WORK_DIR`; packages as an input | 45 to 60 min | 1 |
| 5. fuji's key and the commands on aka | 30 to 45 min | Simon, section 2 |
| 6. Rebuild test in the VM, then a new installer | 45 to 60 min | 2 to 5 |
| 7. 8d35 tests the installer | - | 6 |
| 8. The wipe and the first install | about 1 h | Simon's yes |
| 9. A day of copies and one trial restore, then the chats move | 1 day | Simon's time |
| 10. Keys on the other machines; stage 2; zao | later, each on its own | - |
