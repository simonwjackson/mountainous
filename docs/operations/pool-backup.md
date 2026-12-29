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

Without `<folder>` it restores everything, about 2.3 TB. `--sparse` keeps the holes in disk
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

## What came from Zao is locked once more

`zao-lean-20261228` is the proven copy of Zao: packs, their lists and `leave-out.txt`. **When Borg
has restored that folder, you have the packs, not yet the files.** Each pack is locked with `age`,
and the backup's passphrase does not open it. One of two keys does, each by itself: the key made for
that copy, or Zao's old master key, which is itself locked with a passphrase of its owner. No key is
in the folder. `README.txt` in it is readable; it names both keys, where they are, and the commands.

So keep one of the two keys outside of Unzen and beside the backup's passphrase. Without either, the
packs are lost, also when every backup is sound. `borg check` and the monthly restore compare the
packs as they are locked; they do not prove that a key still opens them. To prove that, restore one
pack and take a file out of it as `README.txt` says.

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

2. Look at **both** disks before you erase either. This only reads, and both have to answer
   `Nothing was changed`:

   ```sh
   pool-backup-format WD-WXB2D910C6E9
   pool-backup-format WD-WXB2D91HCUV9
   ```

   It refuses every other disk, a disk in use, one whose content is not clear, and one whose last
   self-test is not a long one that ended without error. A test that was interrupted does not
   count. Start it like this, not with `smartctl` by itself, which watches no temperature:

   ```sh
   pool-backup temperatures c6e9                       # each line needs a number
   systemctl start --no-block pool-backup-selftest-c6e9
   systemctl status pool-backup-selftest-c6e9          # "ended without error" when done
   ```

   It takes up to 11 hours. See "Heat".

   Then erase this one, with the word that the look gave: `wipe-<serial>`, or
   `erase-unknown-<serial>` when nothing on it is known. **Unknown does not mean empty**: a damaged
   disk looks the same, so be sure what the disk was. A disk that holds a pool backup is always
   refused; whoever really wants to give one up erases its marks by hand first (`wipefs -a` on its
   partition, then on the disk).

   ```sh
   pool-backup-format WD-WXB2D910C6E9 --confirm wipe-WD-WXB2D910C6E9
   ```

3. Make the repository, and store its key beside the passphrase.

   ```sh
   pool-backup init c6e9
   pool-backup key c6e9
   ```

4. The first backup, to its end, and only then the first restore, compared with the pool. The
   first command waits for many hours. When your connection drops, the backup goes on; give the
   same line again and it waits for the same run.

   ```sh
   systemctl start pool-backup-run-c6e9 && pool-backup check c6e9 restore && echo RESTORED
   ```

   `RESTORED` has to come before you go on to step 5 or to the other disk. Without a good backup
   the check fails; `pool-backup status` says why.

5. Prove it without the secret: the section "Restore with nothing but a disk and the passphrase",
   with the passphrase typed from the password manager and one small folder. Unzen can do that
   while no backup runs; another computer proves more. `sudo umount /mnt/disk` at the end.

Do 3 to 5, and the erasing of 2, for `cuv9` too (WD-WXB2D91HCUV9). One disk that restores says nothing about the other.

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

A backup begins as `pending-unzen-<time>` and becomes `unzen-<time>` only when all of this holds:

- The pool is really mounted, and every source is a real folder on it with nothing mounted inside.
- Everything that was on the pool when the run began, and still is, is in the backup under its
  name and with its size. The run compares the two itself, file by file, whatever Borg says.
- No file changed while it was read. A run reads again what did, up to three times.
- No source has 20 % fewer files or bytes than the most it had in a good backup of the last 30
  days, so small losses add up.
- The clock did not jump, and the disk took the last writes.

Else the phone gets the reason, the backup keeps its pending name, and nothing good is thinned out.
Pending backups go after 14 days, also when no run is good, as long as the clock fits the last good
one; when the disk is almost full, all but
the newest go at once.

When a loss is right, for example because you moved a folder away:

```sh
pool-backup accept c6e9 && systemctl start --no-block pool-backup-run-c6e9
```

That is possible only when the loss was the only thing wrong. It allows what the last run was
rejected for and no larger loss, for the next run only, within
two days and until a restart of Unzen. A wrong clock is a matter of its own:
`pool-backup accept-clock c6e9`.

The files that did not hold still are named in `/var/lib/pool-backup/<disk>/unsettled`. When it is
the same one each night, it is a live database: do not back up its files, but a dump of it or a
copy from its own backup command. On 2026-12-28 no source had one: no file in them was open, and
the databases in `backups` and `zao-chats` are copies.

## Heat

On 2026-12-28 Unzen was found with a processor fan that did not turn. So a backup, a check and a
self-test look at the processor, the backup disk and every disk of the pool before they begin and
every 30 s. They do not begin, or they stop, and the phone gets a message, when two looks 5 s apart
say either of these:

- too hot: over 90 °C for the processor, 55 °C for a hard disk, 70 °C for an SSD;
- not known: the temperature cannot be read.

A stopped backup does not count and the next night goes on from there. A stopped self-test is ended
in the disk too, and has to start from the beginning. Nothing starts again by itself before the next
night. `pool-backup temperatures c6e9` shows what is watched. The limits are `maxCelsius` in
`modules/storage/backup/pool-backup.nix`. This protects against the heat of this work only: it does
not watch the fan, and it does not stop anything else that runs on Unzen.

## Messages
## Messages

| The phone says | It means |
| --- | --- |
| backup on disk … : the disk is not attached | look at the cable; the other disk is not affected |
| backup on disk … : the disk dropped off | it went away during the run; the next run goes on from there |
| backup on disk … : the pool is not mounted | nothing was backed up, and nothing thinned out |
| backup on disk … : not counted as good | see "When a backup does not count" |
| backup upkeep on disk … | the backup is good; thinning out the old ones failed |
| space for backups on disk … | the disk is almost full, or old pending backups could not be removed |
| long work on disk … : the temperature of … | see "Heat"; look at the fans before you start anything again |
| self-test on disk … | the disk's own long test found an error or was interrupted: do not format it |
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

`sdc1_backup.tar.gz`, `sdc_backup.img.gz` and three photo archives are not on the pool as files. They
are inside the locked packs of `zao-lean-20261228` (the first two in `pack-0179` and `pack-0180`), so
they are in this backup and open only with one of the two keys. `zao-copy` is an older, partial copy
of Zao's `code` folder; it stays in because nobody has proven that all of it is somewhere else.

## Room

Each disk has about 3.9 TB for the repository. The first backup is at most about 2.3 TB: 1.84 TB of
files as measured on 2026-12-28, and 0.46 TB of locked packs, which Borg cannot make smaller. That
leaves about 1.6 TB for older versions; the message about space comes at 8 % free, 0.3 TB. The packs
do not change, so they take their room once, however many versions are kept.
