# fuji, stage 1: the chats come back

State: a plan, nothing built (Dec 28, 2026). It replaces sections 4 to 6 and 10 of [fuji.md](fuji.md) for stage 1. All else there is stage 2.

**Done when:** the chats run on fuji; a copy on aka is at most 5 minutes old, and somebody hears of it when not; one restore from that copy has opened.

## Accounts and places

| What | Place | Area | Owner |
| --- | --- | --- | --- |
| Chats, server database, attachments, scratch | `/var/lib/forgerie` | `@chats` | `forgerie` |
| Work copies | `/var/lib/forgerie/workspaces` | `@work` | `forgerie` |
| Settings, tools, logins (the account's home) | `/var/lib/agents` | `@agents`, new | `forgerie` |
| Code | `/var/lib/agents/code` | `@code` | `forgerie` |
| Caches | `/var/lib/agents/.cache` | `@cache` | `forgerie` |

`simon` is the only admin. `forgerie` has uid 1001, the number that all files have already, and runs the server and the agents. `/home/simonwjackson` is a link to `/var/lib/agents`; in it, the old data folder is a link to `/var/lib/forgerie`.

**Who runs the agents: `forgerie`, as Simon chose.** Turning it around is not needed. In stage 2 the *number* 1001 gets the name `agents`, and `forgerie` gets a new number and the chats: so only the chats change their owner, and work and code already lie in `agents`' place.

The work copies stay below the data folder, because Forgerie expects them there. That needs no change in Forgerie; the area can be mounted elsewhere later.

## The modules

- **`areas`**: a list of places with owner, snapshots and copy. Snapshots by the script of `home-snapshots` (`inner.sh`), copies by restic as `home-copy` does it. Its checks of paths stop asking for `/home/`.
- **`forgerie`**: account, linger, links, port on Tailscale only, the server as a user service, server and runner as a pinned package.
- **It refuses to start** without the mount and the marker: `AssertPathIsMountPoint=/var/lib/forgerie` and `AssertPathExists=/var/lib/forgerie/.chat-store`. A failed assert is an error, not a silent skip.

| Area | Snapshots on fuji | Copy on aka |
| --- | --- | --- |
| `@chats` | every 15 min for 3 h, hourly for 48 h | **every 3 min**, a store of its own |
| `@work` | none | what is in no commit: every 15 min; all of it at night |
| `@agents`, `@code` | hourly for 48 h | at night |

**Copy by restic, not `btrfs send`.** The first design had aka fetch with `btrfs send`. restic needs no new way of sending, is encrypted, and aka's side is append-only: fuji cannot delete there. The snapshot is read, so each database and its `-wal` belong together. The price: a run has to look at about 350,000 files, and it reads each changed database whole, up to 3.3 GB. *Its time is not measured.* If a run takes over 2 minutes, `btrfs send` is the way back.

**Alarm by age, from two sides:** aka reports when the newest copy is older than 10 minutes (the check that is there now knows only 36 hours). A failed run on fuji is a failed unit, which Beszel on rakku reports. So one of them speaks when fuji or aka is gone.

**Not covered yet:** agents still have root on aka, so an agent could delete the copies there. That ends with the `fleet` role, in stage 2.

## Forgerie as a package

Forgerie's source has no remote; it is only on zao, and in the copies. So today nothing can be rebuilt from mountainous without zao. Stage 1 takes it as the other projects are taken (`git+ssh` from zao, fixed commit) and keeps the built package on aka, so that a rebuild works while zao is off. **Better: a private repository on GitHub.** That is Simon's to decide; stage 1 does not wait for it.

A new Forgerie version then means: new commit in mountainous, build, switch, restart of the server. `scripts/live.sh` has to learn that, or the next deploy puts a second server beside it.

## Steps

| # | Step | Time | Basis |
| --- | --- | --- | --- |
| 1 | Modules `areas` and `forgerie`, fuji's entry | 60 to 90 min | estimate |
| 2 | Forgerie for ARM, at the commit that runs on zao | open, beside step 1 | never timed by me |
| 3 | One VM test: start, refusal without mount or marker, copy, restore, alarm | 20 to 30 min | runs of 40 to 150 s |
| 4 | 8d35 reads the change | - | not mine |
| 5 | aka's switch: the new store and its alarm | 10 min | built in 48 s; no package changes version against what runs |
| 6 | fuji's switch, `@agents` made by hand, no wipe | 5 min | install 4 s, start 38 s |
| 7 | Data ahead, while the chats go on at zao: chats 14 GB, work 71 GB, code about 18 GB | 30 to 60 min | 70 MB/s with 4 streams *measured*; about 2 million small files slow it down |
| 8 | First copy to aka; then time a run every 3 min | 10 to 15 min | estimate |
| 9 | Trial restore on aka: open every database, start the server on it without network and keys | 15 min | estimate |
| 10 | The move: last changes, zao's server off, fuji's on | under 1 min away, most likely | 16 to 31 s in rehearsals, once 235 s |

**Together about 3 to 4 hours of work**, without 8d35's reading and without waiting for Simon's moment. Steps 7 and 1 to 4 can run beside each other once step 6 has given the places, so the order is fixed only from 5 on.

**The way back** after step 10: the move the other way, as this morning. Chats that were made or changed on fuji name paths in `/var/lib`, which zao does not have: it would need the two links first, a small change of zao by root.

## Left for stage 2

Small chats, first of all: a finished worker's folder does not stay here. The [`fleet` role](fleet-role.md) and its keys, with a new key for the secrets (fuji.md, section 2); an account for agents; the runner split in two; Forgerie as a system service; the rest of the inventory (firmware, bootvine, Oracle's keys, manuals); a second copy on unzen; the rebuild test with a clock; zao to main-candidate.
