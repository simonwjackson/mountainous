# Matrix backup and restore

Yari runs Synapse, PostgreSQL and eight mautrix bridges. Every six hours it
sends an encrypted restic snapshot to Aka. `modules/matrix/matrix-backup.nix` says how
and why. This page says how to get the server back.

| | |
| --- | --- |
| Runs | 00:20, 06:20, 12:20 and 18:20 UTC, on Yari: `restic-backups-matrix.timer` |
| Repository | Aka, `/var/lib/matrix-backup/repo`; from Yari `sftp:matrix-backup@aka:/repo` |
| Password | sops, `secrets/hosts/yari.yaml`, key `matrix-backup-password` |
| Kept | the last 8 snapshots, then 14 daily, 8 weekly, 12 monthly |
| In it | all nine databases, the media store, the signing key, the tailnet identity of `matrix` |
| Not in it | configs, registrations and tokens (this flake and sops); rows of `e2e_one_time_keys_json` (clients upload new ones) |

## Look at the backups

On Yari, `restic-matrix` is restic with the repository and the password set:

```sh
restic-matrix snapshots
systemctl list-timers restic-backups-matrix.timer
journalctl -u restic-backups-matrix -n 50
```

To back up now: `systemctl reset-failed restic-backups-matrix; systemctl start
restic-backups-matrix`. Without the reset, systemd refuses a fourth start in
five hours.

Alerts: "Failed services on yari" (Beszel) means that three tries failed; it
comes up to ten minutes after the last one, and "Services recovered" follows the
next good run. "No new Matrix backup from yari" comes from Aka when its newest
snapshot is older than 13 hours.

## Prove that a backup restores

Run this after a change to the backup, and before you trust one. It restores
into a scratch directory on Aka, compares every table's row count, the media
files and the signing key with what the backup recorded, and deletes the scratch
copy. It does not touch Yari and starts no Synapse and no bridge.

From a checkout on Zao:

```sh
nix shell nixpkgs#sops nixpkgs#ssh-to-age -c sh -c '
  SOPS_AGE_KEY=$(ssh-to-age -private-key -i ~/keys/secrets-key) \
    sops -d --extract "[\"matrix-backup-password\"]" secrets/hosts/yari.yaml' |
  ssh -F /dev/null root@aka \
    runuser -u matrix-backup -- matrix-restore-drill /var/lib/matrix-backup/repo
```

A snapshot ID after the repository checks an older one.

## Restore

**Never run two copies of a bridge.** Both would be the same linked device, and
the network can sign the device out. Before you start, make sure that the old
Yari is off or its bridges are stopped.

### 1. Choose the snapshot

Use an ID from here on, never `latest`: a new, empty Yari can add a snapshot of
itself. Take the newest one from before the loss, and run the drill above on it.
To list them without Yari, use the drill's command but replace everything after
`root@aka` with:

```sh
'read -r RESTIC_PASSWORD; export RESTIC_PASSWORD; nix run nixpkgs#restic -- -r /var/lib/matrix-backup/repo --no-lock snapshots'
```

### 2. Get a running Yari

Skip this step when Yari itself is healthy.

Install it with `nix run .#install`
([docs/plans/yari-forgerie-host.md](../plans/yari-forgerie-host.md)) and its old
SSH host key, `~/.local/share/mountainous/hostkeys/yari` on Zao. With another
key it cannot read its secrets or sign in to Aka.

### 3. Stop the Matrix services

On Yari, as root. The timer goes first, so that nothing backs up a half-restored
server.

```sh
systemctl stop restic-backups-matrix.timer restic-backups-matrix.service
systemctl stop 'mautrix-*.service'
systemctl stop tsnet-proxy-matrix matrix-router matrix-synapse-admin-user matrix-synapse
```

### 4. Fetch the snapshot

`/` is a small tmpfs; restore to the disk.

```sh
id=<snapshot ID>
new=/permafrost/matrix-restore
restic-matrix restore "$id" --target "$new"
```

### 5. Signing key, media store and tailnet identity

```sh
cp -a "$new"/var/lib/matrix-synapse/. /var/lib/matrix-synapse/
chown -R matrix-synapse:matrix-synapse /var/lib/matrix-synapse

find /var/lib/tsnet-proxy-matrix -mindepth 1 -delete
cp -a "$new"/var/lib/tsnet-proxy-matrix/. /var/lib/tsnet-proxy-matrix/
chown -R tsnet-proxy:tsnet-proxy /var/lib/tsnet-proxy-matrix
```

A new Yari joined the tailnet with a new `matrix` identity in step 2, under a
name such as `matrix-1`. Delete that device in the Tailscale console. Keep
`matrix`.

### 6. Databases

This deletes the current databases. Each one has an owner of the same name,
which the flake already made.

```sh
cd /
for file in "$new"/var/lib/matrix-backup-dump/*.dump; do
  db=$(basename "$file" .dump)
  runuser -u postgres -- dropdb --if-exists --force "$db"
  runuser -u postgres -- createdb --template=template0 --owner="$db" "$db"
  runuser -u postgres -- pg_restore --exit-on-error --dbname="$db" <"$file" || break
done
```

### 7. Start Synapse, then the bridges

```sh
systemctl start matrix-synapse matrix-router tsnet-proxy-matrix matrix-synapse-admin-user
curl -fsS https://matrix.hummingbird-lake.ts.net/_matrix/client/versions
```

Sign in with a client and open an old chat with a picture. Then start the
bridges one at a time, and look at each log before the next:

```sh
for b in discord gvoice instagram linkedin signal teams telegram whatsapp; do
  systemctl start mautrix-$b; sleep 20; journalctl -u mautrix-$b -n 15 --no-pager -o cat
done
```

A bridge that runs is not yet connected. Ask for the real state of every account;
each line must say `up`, or `none` where nobody ever signed in:

```sh
systemctl start matrix-bridge-watch; journalctl -u matrix-bridge-watch -n 12 --no-pager -o cat
```

The same watch runs every five minutes and tells the phone when an account has been
gone for 30 minutes. Use it after every deploy that restarts a bridge.

### 8. Start the backups again and clean up

```sh
systemctl start restic-backups-matrix.timer
rm -r /permafrost/matrix-restore
```

## What a restore does not give back

- Messages after the snapshot. The bridges fetch up to 500 missed messages per
  chat where the network allows it. Chats that exist only in Matrix lose them.
- Perhaps a bridge login. The restored Signal and WhatsApp keys are up to six
  hours old. Expect some messages that do not decrypt; if a bridge says it is
  signed out, link it again. Not tested, because a test would risk the live
  login.
- A client's place in the sync. If a client shows no new messages, clear its
  cache or sign in again.
