# Pool backup on Unzen: two disks, restore, passphrase

Every night at 1:30 AM (Denver) Unzen backs up what cannot be downloaded again from
`/srv/lakes/towada` to two USB disks. Each disk has its own encrypted Borg repository and is a
full copy. `modules/storage/backup/pool-backup.nix` says how and why; the folders are in
`modules/hosts/unzen.nix`.

| | |
| --- | --- |
| Disks | `c6e9`: WD-WXB2D910C6E9, `cuv9`: WD-WXB2D91HCUV9, ext4, labels `borg-c6e9` and `borg-cuv9` |
| On a disk | `borg/`, the repository, and `RESTORE.md`, this page |
| Kept | 7 daily, 4 weekly, 12 monthly, 3 yearly |
| Passphrase | the owner's password manager and recovery kit; also sops, `secrets/hosts/unzen.yaml`, `pool-backup-passphrase` |
| By hand | `pool-backup status`, `pool-backup borg <disk> <borg's own arguments>`, as root |

## Restore with nothing but a disk and the passphrase

You need one of the disks, any Linux with Borg 1.x, and the passphrase. You need no Unzen, no
Zao, no sops and no other key: the repository's key is on the disk, locked with the passphrase.

```sh
sudo mkdir -p /mnt/disk && sudo mount -o ro LABEL=borg-c6e9 /mnt/disk   # or borg-cuv9
export BORG_RELOCATED_REPO_ACCESS_IS_OK=yes
sudo -E borg --bypass-lock list /mnt/disk/borg                          # asks for the passphrase
mkdir back && cd back
sudo -E borg --bypass-lock extract --sparse /mnt/disk/borg::<backup> <folder>
```

Without `<folder>` it restores everything, about 1.8 TB. `--sparse` keeps the holes in disk
images; without it they take their full size. `nix shell nixpkgs#borgbackup` or the package
`borgbackup` of any distribution brings Borg.

A backup whose name begins with `pending-` did not count: something about it was in doubt. Take
one of those only when no other has what you need.

When Borg says that the key is damaged, use the exported key from the password manager. Mount the
disk writable, then: `borg key import /mnt/disk/borg <file with the key>`.

## Restore on Unzen

As root. It writes into the current folder:

```sh
pool-backup borg c6e9 list
pool-backup borg c6e9 list ::<backup> <folder>
cd /srv/lakes/towada && mkdir restored && cd restored
pool-backup borg c6e9 extract --sparse ::<backup> <folder>
```

## Set up the disks

Each step is for each disk by itself. The order matters: the passphrase is safe in the password
manager **before** anything is erased or encrypted with it.

1. As root on Unzen, read the passphrase and store it in the password manager and the recovery
   kit. Then read it back **from there** and compare: `ok` has to come. The vault itself runs on
   Unzen, so keep a copy that does not need Unzen, on paper or in the kit.

   ```sh
   cat /run/secrets/pool-backup-passphrase
   read -rs typed; [ "$typed" = "$(cat /run/secrets/pool-backup-passphrase)" ] && echo ok
   ```

2. Format. The first command only looks; the second erases the disk. It refuses every other disk,
   a disk in use, and a disk that runs a self-test.

   ```sh
   pool-backup-format WD-WXB2D910C6E9
   pool-backup-format WD-WXB2D910C6E9 --confirm wipe-WD-WXB2D910C6E9
   ```

3. Make the repository, and store its key beside the passphrase.

   ```sh
   pool-backup init c6e9
   pool-backup key c6e9
   ```

4. The first backup, then the first restore, compared with the pool:

   ```sh
   systemctl start --no-block pool-backup-run-c6e9
   pool-backup status
   pool-backup check c6e9 restore
   ```

5. Prove it without the secret: the section "Restore with nothing but a disk and the passphrase",
   with the passphrase typed from the password manager and one small folder. Unzen can do that
   while no backup runs; another computer proves more. `sudo umount /mnt/disk` at the end.

Do all five for `cuv9` too (WD-WXB2D91HCUV9). One disk that restores says nothing about the other.

`init` makes the repository, once. A nightly run never does: a new, empty one would look like a
good day. For a replacement disk, put its serial number and a new UUID (`uuidgen`) in
`modules/hosts/unzen.nix` first.

## Change the passphrase

Not with Borg's own command: with this setup Borg would take the old passphrase for the new one
as well and say that all is fine. In this order, so that nothing is ever locked with a passphrase
that nobody has:

1. Store the new passphrase in the password manager and the recovery kit. Keep the old one.
2. As `simon` on Unzen, in a checkout of this repository, put it into the secret. The script takes
   the agents' key there, `~/keys/secrets-key`, needs no Zao, and reads the value as a JSON
   string, with quotes, from standard input. Commit it.

   ```sh
   ./scripts/secrets set --value-stdin secrets/hosts/unzen.yaml '["pool-backup-passphrase"]'
   ```

3. As root on Unzen, with both disks attached and no backup running. It asks for the new one
   twice, changes each repository, proves that the new one opens it and the old one does not, and
   exports the key again. When it breaks off, run it again.

   ```sh
   pool-backup change-passphrase c6e9 cuv9
   ```

4. Deploy Unzen, so that the nightly run has the new one. Until then the runs fail and say so.
5. Store both keys again: `pool-backup key c6e9`, `pool-backup key cuv9`.

An exported key from before still opens the repository with the old passphrase. When the old
passphrase is known to somebody else, that person with that key and the disk can read it; only a
new repository ends that.

## When a backup does not count

A backup begins as `pending-unzen-<time>` and becomes `unzen-<time>` only when the pool is really
mounted, every source is a real folder on it, none lost more than 20 % of its files or bytes
since the last good backup, the clock did not jump, and every file was read. Else the message says
what is wrong, the backup keeps its pending name for 14 days, and nothing old is thinned out.

When the change is right, for example because you moved a folder away:

```sh
pool-backup accept c6e9 && systemctl start --no-block pool-backup-run-c6e9
```

Files that change while they are read are normal here. The run then makes a second pass. What
moved again is in the backup as it was read, and its name is in
`/var/lib/pool-backup/<disk>/unsettled`.

## Messages

| The phone says | It means |
| --- | --- |
| backup on disk … : the disk is not attached | look at the cable; the other disk is not affected |
| backup on disk … : the disk dropped off | it went away during the run; the next run goes on from there |
| backup on disk … : the pool is not mounted | nothing was backed up, and nothing thinned out |
| backup on disk … : not counted as good | see "When a backup does not count" |
| backup upkeep on disk … | the backup is good; thinning out the old ones failed, or the disk is almost full |
| disk … : last good backup N h ago | two nights without a good backup |
| backup check (…) on disk … | the weekly check or the monthly restore found something: do not trust this disk alone |

Each message is sent once and cleared when that same piece of work goes well again; a check that
was not due clears nothing. Details:
`journalctl -u pool-backup-run-c6e9 -u pool-backup-check-c6e9`.

To back up now: `systemctl start --no-block pool-backup`.

## What runs at the same time

The first run and the weekly checks take many hours. Nothing waits for them, and they wait for
nothing. All of these use the lowest disk priority.

| Also running | What happens |
| --- | --- |
| Media mover, every night at 3:00 AM (4:00 in summer) and when space is low | It moves media, which is not in the backup, so no backup changes. Both are slower. The mover has a limit of 6 hours; a run that is stopped goes on the next night |
| Scrub of the pool, on the 1st of each month at 5:00 PM (6:00 in summer), 3 h 15 min on 2026-12-01 | It only reads. A nightly run is long done by then; a first run or a weekly check can meet it, and both take longer |
| The next night's backup | It does not start a second time. When a check still runs at 1:30 AM, that night's backup is left out |

The backup reads the pool no faster than USB 2 writes, about 40 MB/s, so the pool keeps most of
its speed.

## What stays out

Media, `gaming/games`, `gaming/system`, downloads and firmware can be had again. Also out, on
purpose: `fuji-rescue-20261227` (383 GB, mostly about 200 near-identical archives of one night),
the raw scan `recovery/hdd_00-sdg1` (128 GB; its sorted result is in) and `.severance-rollback-94`
(25 GB).

`sdc1_backup.tar.gz` and `sdc_backup.img.gz` are in the pool's `twoCopies` but not on the pool now.
They come back inside `zao-copy`, which is in the backup, so they need no line of their own.
