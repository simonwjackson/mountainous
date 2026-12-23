# Prove that a backup of the texts restores, without touching the phone.
#
#   texts-restore-drill REPOSITORY [SNAPSHOT] <password
#
# Restores the snapshot (the newest by default) into a new scratch directory
# and compares with what the backup recorded about itself: the rows of every
# table, a checksum over all of them, and the number of picture files. It also
# lets SQLite check the file, and the search index against the texts. It prints
# counts only: no number, no name, no text. The scratch directory is removed at
# the end, also after a failure.
if [ $# -lt 1 ] || [ $# -gt 2 ]; then
  echo "usage: texts-restore-drill REPOSITORY [SNAPSHOT] <password" >&2
  exit 2
fi
repository=$1
snapshot=${2:-latest}
RESTIC_PASSWORD=$(cat)
export RESTIC_PASSWORD

umask 077
work=$(mktemp -d "${DRILL_DIR:-/var/tmp}/texts-restore-drill.XXXXXX")
trap 'rm -rf "$work"' EXIT
cd "$work"

# --no-lock and --no-cache: read the repository, write nothing to it or to HOME.
restic=(restic --repo "$repository" --no-lock --no-cache)
"${restic[@]}" snapshots "$snapshot"
"${restic[@]}" restore "$snapshot" --target files
found=$(find files -name tables.tsv)
if [ -z "$found" ] || [ "$(wc -l <<<"$found")" != 1 ]; then
  echo "the snapshot does not hold exactly one copy of the texts" >&2
  exit 1
fi
copy=$(dirname "$found")

failed=0
result() { # NAME WANT GOT
  if [ "$2" = "$3" ]; then
    echo "ok    $1: $3"
  else
    echo "FAIL  $1: the backup recorded $2, the restore has $3"
    failed=1
  fi
}
echo
result "the file is whole" ok "$(sqlite3 -readonly "$copy/messages.db" 'pragma integrity_check' 2>&1 | head -n 1)"
texts-backup-tables "$copy/messages.db" >restored.tsv || true
while IFS=$'\t' read -r name rows sum; do
  result "$name, rows" "$rows" "$(awk -F '\t' -v n="$name" '$1 == n { print $2 }' restored.tsv)"
  result "$name, contents" "$sum" "$(awk -F '\t' -v n="$name" '$1 == n { print $3 }' restored.tsv)"
done <"$copy/tables.tsv"
result "tables" "$(wc -l <"$copy/tables.tsv")" "$(wc -l <restored.tsv)"
if [ "$(sqlite3 -readonly "$copy/messages.db" "select count(*) from sqlite_master where name = 'messages_text'")" = 1 ]; then
  index=$(sqlite3 "$copy/messages.db" "insert into messages_text (messages_text, rank) values ('integrity-check', 1)" 2>&1 && echo ok || true)
  result "the search index" ok "${index:-damaged}"
fi
result "picture files" "$(cat "$copy/mms-files")" "$(find "$copy/mms" -type f | wc -l)"

echo
if [ "$failed" = 0 ]; then echo "The backup restores."; else echo "The restore does not match the backup."; fi
exit "$failed"
