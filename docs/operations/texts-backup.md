# Backup and restore of the phone's texts

Texts to Asama's own number exist only on the phone: the modem service dmail
keeps them in `/var/lib/dmail`. Asama sends an encrypted restic snapshot of them
to Aka. `modules/storage/backup/texts-backup.nix` says how and why. This page says how to get
the texts back.

| | |
| --- | --- |
| Runs | every 15 minutes when a text came or went, and once a day in any case, on Asama: `restic-backups-texts.timer`. It never wakes the phone, and skips when Aka does not answer |
| Repository | Aka, `/var/lib/texts-backup/repo`; from Asama `sftp:texts-backup@aka:/repo` |
| Password | sops, `secrets/hosts/asama.yaml`, key `texts-backup-password`. Simon's master key on Zao opens it too |
| Kept | the last 8 snapshots, then 14 daily, 8 weekly, 12 monthly |
| In it | dmail's store: texts, call log, block list, archive; and the files of picture messages |
| Not in it | dmail's settings, and what Whomever keeps (Done, Later, combined chats: the Matrix server has those) |

**A text that Simon deletes stays in old snapshots for up to a year.** New
snapshots do not have it, also not as leftover bytes. To remove it earlier,
delete the old snapshots: `restic-texts forget --prune <snapshot IDs>`.

## Look at the backups

On Asama, `restic-texts` is restic with the repository and the password set:

```sh
restic-texts snapshots
systemctl list-timers restic-backups-texts.timer
journalctl -u restic-backups-texts -n 50
```

"Skipped" in the journal is normal: nothing is new, or Aka does not answer. To
back up now, even when nothing is new: `rm -f /var/lib/texts-backup/good;
systemctl reset-failed restic-backups-texts; systemctl start
restic-backups-texts`.

Alerts: "No new texts backup from asama" comes from Aka when its newest snapshot
is older than three days. "Failed services on asama" (Beszel) means that about 40
minutes of tries failed although Aka answered.

## Prove that a backup restores

Run this after a change to the backup, and before you trust one. It restores into
a scratch directory on Aka, compares the rows and a checksum of every table with
what the backup recorded, checks the file and the search index, and deletes the
scratch copy. It prints counts, and no number, name or text. The password comes
from sops by the master key, so this also proves that the backup opens without
the phone.

From a checkout on Zao:

```sh
nix shell nixpkgs#sops nixpkgs#ssh-to-age -c sh -c '
  SOPS_AGE_KEY=$(ssh-to-age -private-key -i ~/.ssh/id_ed25519) \
    sops -d --extract "[\"texts-backup-password\"]" secrets/hosts/asama.yaml' |
  ssh -F /dev/null root@aka \
    runuser -u texts-backup -- texts-restore-drill /var/lib/texts-backup/repo
```

A snapshot ID after the repository checks an older one.

## Restore

### 1. Choose the snapshot

Use an ID, never `latest`: a new phone adds a snapshot of its own, empty store.
Take the newest one from before the loss, and run the drill above on it. To list
them without the phone, use the drill's command but replace everything after
`root@aka` with:

```sh
'read -r RESTIC_PASSWORD; export RESTIC_PASSWORD; nix run nixpkgs#restic -- -r /var/lib/texts-backup/repo --no-lock snapshots'
```

### 2. Get a running phone

Skip this step when the phone itself is healthy. A new installation needs
Asama's old SSH host key, `~/.local/share/mountainous/hostkeys/asama` on Zao.
With another key it cannot read its secrets or sign in to Aka.

### 3. Put the texts back

On Asama, as root. This replaces the texts that are there now, and calls, texts
and mobile data stop for some seconds. Set the ID, then paste the block whole.
It ends with "restored", or stops with "STOP" and why. Until "from here on" it
changes nothing: a snapshot that is missing, empty or damaged stops it there.
That matters: a dmail that starts without its texts deletes every picture.

```sh
id=<snapshot ID>
bash -s -- "$id" <<'EOF'
set -euo pipefail
umask 077
own=/var/lib/texts-backup new=$own/restore old=/var/lib/dmail
before=$own/before-$(date +%Y%m%d-%H%M%S)
timer=restic-backups-texts.timer hold=/run/systemd/system/dmail.service.d
die() { echo "STOP: $*" >&2; exit 1; }
rm -rf "$new"
restic-texts restore "${1:?set id first}:$own/copy" --target "$new" </dev/null ||
  die "no such snapshot; nothing is changed"
[ -s "$new/messages.db" ] || die "the snapshot has no messages.db; nothing is changed"
[ "$(find "$new/mms" -type f | wc -l)" = "$(cat "$new/mms-files")" ] || die "the snapshot lacks pictures; nothing is changed"
# From here on. The timer goes first, so that nothing backs up a half-restored
# store, and the hold before the stop: any app that calls dmail starts it again.
systemctl stop "$timer" "${timer%.timer}.service"
mkdir -p "$hold"
printf '[Unit]\nConditionPathExists=!/run/dmail-hold\n' >"$hold/hold.conf"
touch /run/dmail-hold
systemctl daemon-reload
systemctl stop dmail
[ "$(systemctl show dmail -p MainPID --value)" = 0 ] || die "dmail still runs; no texts are changed"
mkdir "$before"
cp -a "$old" "$before/"
diff -r "$old" "$before/dmail" >/dev/null || die "the copy of now differs; no texts are changed"
rm -rf "$old"/messages.db* "$old/mms"
cp -a "$new/mms" "$old/mms"
install -m 600 "$new/messages.db" "$old/messages.db"
sync -f "$old"
rm /run/dmail-hold "$hold/hold.conf"
systemctl daemon-reload
systemctl start dmail "$timer"
echo "restored; the texts and pictures from before are in $before/dmail"
EOF
journalctl -u dmail -n 20 --no-pager
```

After a "STOP" that says "no texts are changed", dmail is held. Start it again:
`rm -f /run/dmail-hold /run/systemd/system/dmail.service.d/hold.conf; systemctl
daemon-reload; systemctl start dmail restic-backups-texts.timer`.

The modem hands dmail what the SIM still holds, so texts since the snapshot can
come back by themselves. Open Whomever and look for an old text and an old
picture. When all is well, delete `restore` and `before-*` in
`/var/lib/texts-backup`.

## What a restore does not give back

- Texts since the snapshot: 15 minutes, or longer when the phone could not reach
  Aka.
- Settings of dmail, such as delivery reports.
- The order in Whomever of texts that came late. They stand at the time when they
  were sent, and not when they arrived.
