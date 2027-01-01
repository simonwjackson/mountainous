# Take the cache SSD out of Towada (unzen)

The WD_BLACK SN770 `22135C800672` (`nvme.sn770`, device 5) leaves the pool, then unzen's NVMe drives move in one power-off. `checks.towada-fast-leave-vm` runs the bcachefs commands below with unzen's kernel and bcachefs (6.18.53, 1.39.6), with a power loss after the targets, the evacuation and the removal.

3.17 TB of the pool has one copy. Never add `--force` or `-F` to a command here: without them `bcachefs device remove` refuses when a last copy would go.

As root on unzen:

```sh
P=/srv/lakes/towada
D=/dev/disk/by-id/nvme-WD_BLACK_SN770_1TB_22135C800672
```

## Before

- `unzen-switch-recovery`, `app-update-pyxis` and `valhalla-tiles` have ended by themselves, and no scrub runs.
- The commit that removes `fast` from `modules/hosts/unzen.nix` is on `main-candidate`, and its system is built and copied to unzen, held by a garbage collector root. Do not switch yet. Build in the queue, from a checkout on fuji, then copy from the machine that built it:

  ```sh
  forgerie-launch place --kind job -- nix build --no-link --print-out-paths .#nixosConfigurations.unzen.config.system.build.toplevel
  nix copy --no-check-sigs --to ssh-ng://root@unzen $S     # $S: the path it printed
  nix-store --realise $S --add-root /nix/var/nix/gcroots/towada-fast-leave   # on unzen
  ```

  `fleet.py switch` does not fit unzen yet: its test covers only systemd-boot, it reads GRUB's first entry without looking for the files behind it, and unzen names no units or answers.
- `lsblk -no SERIAL $D` prints `22135C800672`.
- `cat /sys/fs/bcachefs/5b6c01f6-*/dev-*/state` shows `[rw]` six times, and `bcachefs reconcile status $P` shows `Scan pending: 0`.

## Steps

A restart after any step mounts the pool. Until step 6 the SSD stays plugged in and is not wiped.

| Step | Admission at a restart | Way back |
| --- | --- | --- |
| 1 to 3 | old rule, six members: all there | set the targets to `nvme`; after step 2 first `bcachefs device set-state rw $D` |
| 4, 5 | old rule still asks for the SSD. The removal leaves its old superblock, so admission passes; the mount skips the SSD | `wipefs --all $D`, `bcachefs device add --label=nvme.sn770 $P $D`, then the targets |
| 6 | new rule, five disks; the SSD may be in or out | the generation before, with the same commands as step 6; the SSD must be plugged in |
| SSD pulled | new rule passes. **An older generation refuses the pool**; unzen itself still starts | plug the SSD in again |

1. Point the pool at the disks. New writes and the btree go to them, and nothing new is cached.

   ```sh
   bcachefs set-fs-option --foreground_target=towada --promote_target=none $P
   cat /sys/fs/bcachefs/5b6c01f6-*/options/{foreground,promote,background}_target   # towada none towada
   ```

2. Move everything off the SSD. The state is in the superblock: after a restart the kernel goes on, and the same command waits again.

   ```sh
   systemd-run --unit=towada-evacuate bcachefs device evacuate $D
   bcachefs fs usage -h $P        # progress: the nvme.sn770 line
   systemctl status towada-evacuate
   ```

   The storage alert reports `bcachefs nvme.sn770 is evacuating`. That is expected.

3. Prove it is empty: five lines, each `0 0`, and exit code 0.

   ```sh
   bcachefs fs usage -a $P | awk '/\(device [0-9]+\):/ { on = /^nvme\./ } on && $1 ~ /^(btree|user|cached|parity|stripe):$/ { n++; if ($2 != 0 || $3 != 0) bad = 1; print } END { exit !(n == 5 && !bad) }'
   ```

   Not zero: stop here. Wait, or go back.

4. Remove it. `bcachefs device remove $D`

5. Read checks.

   ```sh
   cat /sys/fs/bcachefs/5b6c01f6-*/dev-*/label     # towada.00 to towada.04, no nvme
   bcachefs fs usage -h $P                         # 1x and 2x as before, nothing degraded
   journalctl -k --since -1h | grep -i bcachefs    # no error
   find $P/photos $P/media -type f -size +1M | shuf -n 40 | xargs -d '\n' -I{} head -c 64M {} | wc -c
   ```

   The alert now reports `expected towada member nvme.sn770 missing`, until step 6.

6. Switch, in a unit of its own, so that a broken connection does not end it. First read what it would start: a `app-update-*` unit in that list builds for hours, and the switch waits for it.

   ```sh
   $S/bin/switch-to-configuration dry-activate
   nix-env -p /nix/var/nix/profiles/system --set $S
   systemd-run --unit=unzen-switch-towada $S/bin/switch-to-configuration switch
   systemctl status unzen-switch-towada; journalctl -u unzen-switch-towada
   grep -m1 -o 'init=[^ ]*' /boot/grub/grub.cfg      # names $S
   ```

   The pool stays mounted. `/etc/towada/members` has five lines, and the next storage check is good.

## The power-off

Root, `/boot`, GRUB and the initrd find their disks by UUID or partition name, never by slot. Root needs all three members: 616 GB of it has one copy, and `degraded=yes` does not start without the disk that holds a last copy.

1. Unzen: `systemctl poweroff`. Wait until it is off; a hard power-off makes the next pool mount replay its journal (4 minutes on 2027-01-01, the limit is 10). Then cut the mains.
2. Rear slot: leave the WD `…0678` alone. It is the same model as the one that leaves, and it boots unzen.
3. Front slot: take the KIOXIA `81UFC0UWF8T3` out.
4. Card: move the Samsung `S4P4NF0M317686M` to the front slot.
5. Card: take the WD `22135C800672` out.
6. Card: put the Sabrent where the Samsung was. That position should show a disk even when the firmware forgets to split the slot.
7. Change the CR2032 battery: on 2027-01-01 the firmware clock started at 2019-11-26, so it had lost its memory.
8. Power on. Keep both removed drives unwiped until the checks below pass.

```sh
bcachefs fs usage -h /          # onboard.sn770, card.samsung, card.sabrent, all rw
findmnt /boot; systemctl start srv-lakes-towada.mount; findmnt /srv/lakes/towada
ip -br link; cat /proc/net/bonding/bond0
```

The labels `card.*` and the failure domain `pcie-card` stay: the storage check expects those labels. If unzen does not start, put every drive back where it was.

The 2.5 Gb port is named after its PCI bus (`enp62s0`, bus 62), and the bus numbers can shift when the card holds fewer drives. Then the bond runs on `eno1` at 1 Gb until `modules/hosts/unzen.nix` has the new name.
