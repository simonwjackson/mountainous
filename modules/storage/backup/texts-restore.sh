#!/usr/bin/env bash
# Puts the texts of one snapshot back on the phone. As root.   texts-restore.sh SNAPSHOT-ID
# Stops before it touches anything when the snapshot is not there or damaged. The texts and pictures of now stay,
# whole, in /var/lib/texts-backup/before-<time>.
set -euo pipefail
umask 077
here=$(dirname "$(readlink -f "$0")") id=${1:?the snapshot ID}
own=/var/lib/texts-backup store=/var/lib/dmail/store new=$own/restore before=$own/before-$(date +%Y%m%d-%H%M%S)
die() { echo "STOP: $*" >&2; exit 1; }
[ ! -e /var/lib/dmail/messages.db ] || die "/var/lib/dmail/messages.db is there too: 'dmail-state.sh join' first"
rm -rf "$new"
restic-texts restore "$id:$own/copy" --target "$new"
[ -s "$new/messages.db" ] || die "the snapshot has no messages.db"
[ "$(sqlite3 -readonly "$new/messages.db" 'pragma integrity_check')" = ok ] || die "the snapshot's messages.db is damaged"
[ "$(find "$new/mms" -type f 2>/dev/null | wc -l)" = "$(cat "$new/mms-files" 2>/dev/null || echo 0)" ] || die "pictures are missing in the snapshot"
rm -f "$new"/messages.db-wal "$new"/messages.db-shm
"$here/dmail-state.sh" hold
mkdir "$before"
if [ -d "$store" ]; then cp -a "$store" "$before/"; diff -r "$store" "$before/store" >/dev/null || die "the copy of the texts of now differs; nothing is changed, run 'dmail-state.sh release'"; fi
mkdir -p "$store"; rm -rf "$store/mms" "$store"/messages.db*
[ ! -d "$new/mms" ] || cp -a "$new/mms" "$store/mms"
install -m 600 "$new/messages.db" "$store/messages.db"; sync -f "$store"
"$here/dmail-state.sh" release
echo "restored; the texts from before are in $before/store"
