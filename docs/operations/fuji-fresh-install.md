# fuji's fresh install

Wipes fuji's disk and sets it up again from the flake: layout `disks/fuji.nix`, kernel 6.18.71. **Only with Simon's own yes, for that day.** Nothing here has run on fuji. Times marked *measured* were measured on Dec 27 and 28, 2026; the others are estimates and get their number from the trial on a throw-away disk (rotational=1).

Every step is given over ssh from another machine (zao, as `simonwjackson`, `ssh root@fuji`), one at a time, and looked at before the next. zao, unzen and aka stay on. The serial console is the second way in: `~/fuji-restart/connect` on zao; the installer has a root shell there.

## Before

| | Has to be true |
| --- | --- |
| Chats | They live on zao, `zao-chats` said GOOD, and one restore of it was opened |
| Copies | `work-2`, `rest`, `tailscale`, `new-1` lie compared on unzen AND aka (`aka:~/wipe-facts/wipe-table.tsv` says what is where) |
| Secrets | The saved ssh host key opens `secrets/hosts/fuji.yaml` (tried on Dec 27) |
| Files | The installer's `sums` are the ones that 8d35 tested |
| fuji | Runs from the read-only entry; that stays the default of `/boot` until step 7 |

## Steps

| # | Step | Time | If it fails: the way back |
| --- | --- | --- | --- |
| 1 | Last copy: `~/code` and the settings as they are now, disk and RAM layers together, in one file to unzen, compared; then to aka | about 15 min (14 GB at 15 to 20 MB/s, *measured*) | Nothing changed. Do it again |
| 2 | Installer to `/boot/fuji-installer/`, its entry, `bootctl set-oneshot fuji-installer.conf`; read back and compared. Needs 481 MB of the 904 MB free | 1 min | Remove the folder and the entry; the read-only entry is still the default |
| 3 | `reboot`. fuji comes back in RAM, at its own address | 2 to 5 min | Nothing on the disk changed. A reset takes the read-only entry; the console shows why |
| 4 | `fuji-wipe look`: kernel 6.18.71, nothing mounted. Then the checks of the copies again | 2 min | `reboot`: the read-only entry |
| 5 | `fuji-wipe keep`: the installer's own files into RAM | 10 s | `reboot`: the read-only entry |
| | **From here the old disk is gone** | | |
| 6 | `fuji-wipe format /dev/disk/by-id/scsi-360dcd7caf93c46798175207d39b51cf7 "wipe fuji, Simon said yes"` | under 1 min | It can be given again. **If fuji dies before step 7 is through, nothing on the disk boots:** then only Oracle's own tools help (a new boot volume, or this one attached to another instance) |
| 7 | At once: `fuji-wipe boot`. The installer is the default of the new `/boot` | 10 s | Again. After it a crash comes back into the installer |
| 8 | `fuji-wipe mount`, then who fuji is: host key, machine-id, user numbers, Tailscale, from `rest/permafrost-rest`, `rest/permafrost-var-lib-nixos.tar` and `tailscale/tailscale.tar` | 1 min | Again. Before this a crash means: only the console, no Tailscale. After it the installer is at its own address again |
| 9 | The system into `/mnt`: from aka `nix copy --no-check-sigs --substitute-on-destination --to 'ssh-ng://root@fuji?remote-store=/mnt' <system>` | 2 to 5 min (4.7 GB; the public cache gives 70 MB/s, *measured*) | Again; it goes on where it was |
| 10 | `nixos-install --root /mnt --system <system> --no-root-passwd --no-channel-copy`. The installer's entry stays in the menu | 1 min | Again; or choose the installer in the menu |
| 11 | `umount -R /mnt`, `reboot`: the new fuji | 1 to 2 min | Menu: "fuji installer (in RAM)", then from step 8 |
| 12 | Look: kernel, `ssd` on every btrfs mount, 15 GB without a partition, no failed unit, secrets there | 2 min | The installer |
| 13 | The copies on, in this order and within 3 hours (else aka alarms once an hour): aka's switch, `restic-work init` on fuji, `systemctl start home-copy-work` | 5 min | Take `work.folder` out again and switch both |
| 14 | Data back, 4 streams: code, settings, the rest of the homes, work copies | about 20 min (60 GB at 56 to 60 MB/s, *measured* into /dev/null; the disk may be slower) | Again; the copies stay |
| 15 | `systemctl start home-copy`: the first night by hand; then count what it holds against the disk | about 30 min | The older versions on aka stay |

fuji is away from step 3 to 11: about 15 to 25 minutes. Nobody waits for it: Forgerie runs on zao.

## Who fuji is: the encrypted copy

The nightly copy leaves out what makes fuji fuji: its SSH host key, machine-id, user and group numbers, and Tailscale's state. Without the host key a new fuji cannot open its secrets (`secrets/hosts/fuji.yaml`).

One file has them: `/root/fuji-identity/fuji-identity-20261229.tar.age`, on aka and the same one on zao, for root only. It was made on Dec 29, 2026, and opened once with each key. When zao is wiped its copy goes: put one on unzen first.

It is locked to two keys, and either opens it: the key of zao's copy (`/root/keys/zao-lean-20261228.key` on aka and `/permafrost/state/keys` on fuji), or zao's own SSH key. The key and the file lie on the same machine there, so the lock only helps when the file goes somewhere else.

- Look, on aka: `age -d -i /root/keys/zao-lean-20261228.key /root/fuji-identity/fuji-identity-20261229.tar.age | tar -tv`
- Use it in step 8, in place of the three files named there, straight into the mounted new disk and never into a file on the way. From aka:
  `age -d -i <key> <file> | ssh root@<installer> 'cd /mnt && tar -xp --numeric-owner'`
- The paths in it are `permafrost/etc/ssh`, `permafrost/etc/machine-id`, `var/lib/nixos` and `var/lib/tailscale`. `var/lib/nixos` belongs below `/mnt/permafrost`: move it there. `var/lib/tailscale` belongs into its own subvolume, so mount that first.
- The three older files of step 8 are locked to the same two keys on aka since Dec 29: `rest/permafrost-rest.tar.zst.age`, `rest/permafrost-var-lib-nixos.tar.age` and `tailscale/tailscale.tar.age`, in `/home/fuji-rescue-20261227`.
- Make it again after a change of the host key, after new accounts, and after a new sign-in to Tailscale.

**Tailscale's state only when the old fuji can never run again:** its disk is wiped, or the instance is deleted. Two machines with one state are one machine to Tailscale: they take the connection from each other, and neither can be reached reliably.

**A new sign-in is better** when the old one may still start, when somebody else may have seen the state, or when it does not connect with it. Then leave `var/lib/tailscale` out of the copy, remove the old fuji in Tailscale's admin page so that the name is free, and let the new one join by itself (`modules/fleet/access/secrets.nix`). It gets another address: change `mountainous.forgerie.listen` in `modules/hosts/fuji.nix`.

## Traps

- **The old server must not start.** The saved `~/.config/systemd/user` has `forgerie-rs-server`, `forgerie-back` and `forgerie-launch` switched on. In step 14 leave out `default.target.wants/forgerie-*` and `timers.target.wants/code-mirror.timer`, and look: `systemctl --user -M simonwjackson@ list-unit-files 'forgerie*'`. The chats come back later, by a move of their own.
- The btrfs of the installer and of the new system are both 6.18.71. No step starts a balance.
- The 1 GB of `/boot` holds the installer (481 MB) and the generations. When all is well for a week: `rm -r /boot/fuji-installer /boot/loader/entries/fuji-installer.conf`.
- Never `fuji-wipe format` a second time after step 14.
- The chats may grow for now (Simon, Dec 28). They were 10.2 GB of files, 7.6 GB on the disk. When they pass 40 GB: say so, and look at the room on the disk again.
- The nightly copy refuses a subvolume that is empty (code 5). So it fails until the work copies are back (step 14).
- Log in to the old fuji only as root, and never restart it into another entry than the one of step 2.
