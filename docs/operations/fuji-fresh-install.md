# fuji, set up again

For the day when fuji's disk is wiped, or when the machine itself is lost. **A wipe of a machine that still runs needs Simon's own yes, for that day.** The wipe was done once on fuji (Dec 28, 2026). The copies were restored whole once, on aka (Dec 29, 2026). Both together, on Oracle's machine, never.

`scripts/fuji-rebuild SYSTEM STEP` does each step and says OK or STOP. Look at each before the next. `SYSTEM` is `new`: the system that ran last, which `forgerie-update` keeps on aka beside the one before (`~/fuji-systems`), so nothing has to be built. When the last update ended with BACK, `new` is the one that was not good: take `before`. Give it from a checkout of this repository on a machine that may log in to fuji and, as root, to aka.

What is lost: of the chats usually less than 5 minutes; commits usually less than 10 minutes, those of a new repository up to 2 hours (`/srv/fuji-git` on aka); uncommitted files up to 15 minutes; everything else what is newer than the last night (3:05 AM).

**Only the data, on another machine, without a new fuji:** [fuji-gone.md](fuji-gone.md). It also says how to build when `flake.nix` points at a fuji that is gone.

## What only Simon can do

- Say yes to a wipe.
- **Oracle's console:** see whether the machine is gone or only does not start; make a new one; open the serial console.
- Remove the old fuji in Tailscale's admin page, when the new one signs in anew.
- Sign in again where a sign-in from last night's copy is no longer taken.

## The machine is there: only its disk is wiped

| # | Step | Time | If it fails |
| --- | --- | --- | --- |
| 1 | `areas-often` and `home-copy` once by hand, so that the copies are of now; the server off before the last one | 1 min and 45 min | Nothing changed |
| 2 | `look`, `put`, `restart`: the installer comes up in RAM at fuji's own address | 20 s, then 82 s (VM) | A reset takes the entry of before; nothing on the disk changed |
| 3 | `in-ram`: who fuji is, and the installer's own files | 6 s (VM) | A reset |
| | **From here the old disk is gone** | | |
| 4 | `wipe "wipe fuji, Simon said yes"` | 20 s (VM) | Again. If fuji dies between the two halves, nothing on the disk starts: then as for a lost machine |
| 5 | `who` | 1 s (VM) | Again. After it the installer answers at its own address also after a crash |
| 6 | `system`, `install`, `first` | on fuji 87 s for steps 4 to 6 together, by its timestamps | Menu: "fuji installer (in RAM)", then from 5 |
| 7 | `after`: no failed unit but the vault's voter, secrets there | 1 min | |
| 8 | `data`: next part | | |

## The machine is lost

**First look whether its boot volume is still there** (Oracle's console, Block Storage, Boot Volumes). If it is, make a new machine from that volume: then nothing has to be restored. If not:

1. **Simon, in Oracle's console:** a new machine, shape `VM.Standard.A1.Flex`, 4 cores and 24 GB, Ubuntu for ARM, boot volume 200 GB, the fleet's public SSH key, and a public address with port 22 open. Oracle can answer "out of capacity": then try again later or in another availability domain. How long that takes nobody knows.
2. Make sure that the old machine can never start again (terminated). Else use `new-sign-in` in step 5.
3. The installer into its RAM, from Ubuntu: `apt install kexec-tools`, copy `kernel`, `initrd` and `cmdline` from aka's `~/fuji-systems/installer` there, then `kexec -l kernel --initrd=initrd --command-line="$(cat cmdline)"` and `systemctl kexec`. **Not tried on Oracle for this installer.** A plain `kexec -e` hung on both of our machines there; `systemctl kexec` went well once. A reset in Oracle's console brings Ubuntu back.
4. It answers at the public address with a host key of its own. `HOST=root@<address> DISK=/dev/disk/by-id/<name>`: `look` shows the names. Its host key is unknown, and ssh refuses it: give the steps on aka, as simon, after `ssh-keyscan -t ed25519 <address> aka >/tmp/new-fuji; export KNOWN=/tmp/new-fuji`, and first compare `ssh-keygen -lf /tmp/new-fuji` with `ssh-keygen -lf /etc/ssh/ssh_host_ed25519_key.pub` on the serial console, for `identity` sends fuji's keys there. After `first`: `unset HOST KNOWN`. Then `here`, and `wipe "wipe fuji, Simon said yes"`.
5. `identity`, or `identity new-sign-in`.
6. `system`, `install`, `first`. From now on it answers as fuji. Close port 22 in Oracle's console.
7. Write the disk's new name into `mountainous.permafrost.device` (`modules/hosts/fuji.nix`). The system starts without that: it finds its partitions by their labels.
8. `after`, `data`.

Tried whole in a VM on Dec 29, with that day's system, a made-up identity and an empty disk: `here` 29 s, `wipe` 32 s, `identity` 2 s, `system` 585 s (aka was busy; 129 s the day before with a smaller one), `install` 47 s, then the new fuji started from its own disk in 67 s. The VM emulated ARM on a slower machine. It cannot show Oracle: the kexec from Ubuntu, the network there, and the real keys. `data` has never run as a step on fuji; its restores ran on aka.

## The data back

`data` does all of this by itself, and goes on when it was cut and is given again. Forgerie starts when the folders are back; `data chats-now` starts it as soon as the chats are, but then its workers go on in empty folders, and what they write there can be overwritten. The marker `.chat-store` comes last, and only with it the server starts. Never make it by hand.

| What | From | Size | Time on aka, Dec 29, at the lowest priority |
| --- | --- | --- | --- |
| Home (settings, sign-ins) | last night | 16,583 files, 0.9 GB | 6 s |
| Chats | minutes ago | 468,837 files, 21.7 GB | 145 s |
| Forgerie starts and answers | | 47 chats in its list | 14 s |
| Code | last night | 420,947 files, 40 GB | 119 s |
| Workers' folders | last night | 2,177,438 files, 95 GB | 609 s |

That was aka's own disk, without a network between. fuji's disk writes about 96 MB/s at best, so there the chats need at least 4 minutes, and all of it at least 27. Forgerie runs meanwhile, but a worker whose folder is not back yet does not find its files.

**The server goes on with what was cut as soon as it starts.** So never start restored chats on another machine that has a network while fuji can still run.

What is still missing then, in this order:

1. Commits since the night: `/srv/fuji-git` on aka has every repository that had commits of its own (`NOTE.md` there). `data` fetches them at its end, before the copies to aka start again, and moves no branch. In each repository: `git for-each-ref refs/aka`. `refs/aka/heads/` are the branches: look at each that is ahead. `refs/aka/kept/` is what was rewritten or deleted since, `refs/aka/worktree-heads/` and `refs/aka/stashes/` are no branches either. `data` names the repositories that are only on aka, and those that lie there as files: docs/operations/home-copy.md, how to take one back.
2. Uncommitted files since the night: `restic-work snapshots`, `restic-work restore <id> --target /tmp/back` (docs/operations/home-copy.md; from another machine: [fuji-gone.md](fuji-gone.md), step 5).
3. Workers' folders that were sent away: they stay on aka and zao; the note in each says how to fetch it.
4. The vault's voter: see above. `node_modules` and Rust's build folders are made again at the next use.

## Who fuji is: the encrypted copy

The nightly copy leaves out what makes fuji fuji: its SSH host key, machine-id, user and group numbers, and Tailscale's state. Without the host key a new fuji cannot open its secrets (`secrets/hosts/fuji.yaml`).

One file has them: `/root/fuji-identity/fuji-identity-20261229.tar.age`, on aka and the same one on zao, for root only. It was made on Dec 29, 2026, and opened once with each key. When zao is wiped its copy goes: put one on unzen first.

It is locked to two keys, and either opens it: the key of zao's copy (`/root/keys/zao-lean-20261228.key` on aka and `/permafrost/state/keys` on fuji), or zao's own SSH key. The key and the file lie on the same machine there, so the lock only helps when the file goes somewhere else.

- Look, on aka: `age -d -i /root/keys/zao-lean-20261228.key /root/fuji-identity/fuji-identity-20261229.tar.age | tar -tv`
- `scripts/fuji-rebuild new identity` puts it straight onto the mounted new disk, never into a file on the way.
- Three older files, from before the wipe of Dec 28, are locked to the same two keys on aka since Dec 29: `rest/permafrost-rest.tar.zst.age`, `rest/permafrost-var-lib-nixos.tar.age` and `tailscale/tailscale.tar.age`, in `/home/fuji-rescue-20261227`.
- Make it again after a change of the host key, after new accounts, and after a new sign-in to Tailscale.

**The vault voter's key is not in it.** A voter that lost its disk gets a new key and a new certificate, after `vault-voters member remove`: `docs/operations/vault-stand-ins.md`, "Another voter".

**Tailscale's state only when the old fuji can never run again:** its disk is wiped, or the instance is deleted. Two machines with one state are one machine to Tailscale: they take the connection from each other, and neither can be reached reliably.

**A new sign-in is better** when the old one may still start, when somebody else may have seen the state, or when it does not connect with it. Then give the step the word `new-sign-in`, remove the old fuji in Tailscale's admin page so that the name is free, and let the new one join by itself (`modules/fleet/access/secrets.nix`). It gets another address: change `mountainous.forgerie.listen` in `modules/hosts/fuji.nix`.

## Traps

- The installer holds 481 MB of the 1 GB of `/boot`. When all is well for a week: `rm -r /boot/fuji-installer /boot/loader/entries/fuji-installer.conf`.
- Never `wipe` a second time after `data`.
- A copy that runs before all is back takes the half as the whole. `data` stops the timers and starts them again when the commits are fetched; when it was cut, give it again. A restart of the machine in between starts them too: then `systemctl stop commits-copy.timer home-copy.timer home-copy-work.timer` and give `data` again.
- Without the network, the way in is Oracle's serial console; the installer has a root shell there.
