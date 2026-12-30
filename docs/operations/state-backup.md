# Backup of what the services on Yari and Rakku keep

`modules/storage/backup/state-backup.nix` says how and why. What is in it stands in
`modules/hosts/yari.nix` and `modules/hosts/rakku.nix`.

| From | To | Runs (UTC) | Password |
| --- | --- | --- | --- |
| Yari | Aka | 03:50, 09:50, 15:50, 21:50 | `secrets/state-backup/yari.yaml` |
| Rakku | Yari | 09:20 | `secrets/state-backup/rakku.yaml` |

The repository is `/var/lib/state-backup/repo` on the store. Kept: 7 daily, 4 weekly and
6 monthly copies, and of Yari the last 4 runs. Databases are in
`/var/lib/state-backup-dump` of a copy, all else at its own path. Not in it: browsers,
logs, and what a new sign-in makes again. Of Rakku that is `/var/lib/cliproxyapi`: after a
loss sign in to each AI provider again. Each host's `notHere` names the rest;
`checks.state-backup` fails for a persisted folder that no list names.

Before each run the sender asks the store for its room. With less than 15 GB left it
sends nothing, deletes nothing, and says so.

Every alarm of the fleet goes through ntfy on Rakku. So **"No new state backup from rakku"
cannot arrive when Rakku itself is dead**; then all other messages stop too. On Yari
`systemctl status state-backup-fresh` still shows it.

## Look, and back up now

On the sender: `restic-state snapshots`, `journalctl -u restic-backups-state -n 50`, and
`systemctl reset-failed restic-backups-state; systemctl start restic-backups-state`.

## Prove that it restores

Do this after the first run, and after each change. It restores into a scratch folder on
the store, opens every database, compares it with what the backup recorded, and deletes
the folder. It touches no service.

```sh
ssh -F /dev/null root@yari cat /run/secrets/state-backup-password |
  ssh -F /dev/null root@aka runuser -u state-backup -- env DRILL_DIR=/var/lib/state-backup/drill state-restore-drill /var/lib/state-backup/repo
ssh -F /dev/null root@rakku cat /run/secrets/state-backup-password |
  ssh -F /dev/null root@yari runuser -u state-backup -- env DRILL_DIR=/var/lib/state-backup/drill state-restore-drill /var/lib/state-backup/repo
```

## The password without its host

The main key opens it, with this file from the emergency kit or from this repository:

```sh
age -d -o main-key zao-master-key.age
SOPS_AGE_KEY=$(nix run nixpkgs#ssh-to-age -- -private-key -i main-key) \
  nix run nixpkgs#sops -- decrypt --extract '["state-backup-password"]' state-backup-yari.yaml
rm main-key
```

## Restore

1. Choose a copy from before the loss and use its ID, never `latest`.
2. Get the host running, with the service stopped that gets its data back.
3. As root on the host: `restic-state restore ID --target /var/lib/restore-of-state`. Without
   the host's own `restic-state`, run restic on the store with the password from above.
4. Move the service's folder aside, and put the restored one in its place. For each
   database, copy `/var/lib/state-backup-dump/sqlite/<path>` of the copy to `<path>`,
   without old `-wal` and `-shm` files, with the owner of the folder. For PostgreSQL:
   `runuser -u postgres -- pg_restore --clean --if-exists -d <database> < <file>`: root's shell
   opens the file, since postgres may not. The dump holds no accounts. On a fresh host start the
   service once, so that it makes its database and accounts, and stop it again before this step.
5. Start the service and look at it. Then delete `/var/lib/restore-of-state` and the old folder.

An assistant's gateway on Yari is a node of the tailnet. Never run the old and the
restored one at the same time.
