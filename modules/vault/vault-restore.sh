# Get the vault back out of a backup and prove that it is whole.
#
#   vault-restore REPOSITORY TARGET [SNAPSHOT] <password
#
# TARGET is a new folder. TARGET/data is then what Vaultwarden starts from; see
# vault-serve. It only reads the repository. It fails when the database is
# damaged, when a row or a file is not as the backup recorded it, or when a
# login has an attachment without its file.
if [ $# -lt 2 ] || [ $# -gt 3 ]; then
  echo "usage: vault-restore REPOSITORY TARGET [SNAPSHOT] <password" >&2
  exit 2
fi
repository=$1 target=$2 snapshot=${3:-latest}
IFS= read -r RESTIC_PASSWORD || [ -n "$RESTIC_PASSWORD" ]
export RESTIC_PASSWORD

umask 077
mkdir "$target"
restic=(restic --repo "$repository" --no-lock --no-cache)
"${restic[@]}" snapshots "$snapshot"
"${restic[@]}" restore "$snapshot:${SNAPSHOT_FOLDER:-/var/lib/vault-backup-dump}" --target "$target"

failed=0
fail() {
  echo "FAIL  $*"
  failed=1
}
db=$target/data/db.sqlite3
sound=$(sqlite3 "$db" "pragma integrity_check")
if [ "$sound" = ok ]; then echo "ok    the database is sound"; else fail "the database: $sound"; fi

if vault-manifest "$target/data" | diff "$target/manifest.tsv" - >"$target/differences"; then
  echo "ok    $(grep -c ^rows "$target/manifest.tsv") tables and $(grep -c ^file "$target/manifest.tsv" || true) files are as recorded"
else
  fail "not as the backup recorded it (< recorded, > restored):"
  cat "$target/differences"
fi

attachments=0
while IFS= read -r file; do
  attachments=$((attachments + 1))
  if [ ! -f "$target/data/attachments/$file" ]; then fail "no file for the attachment $file"; fi
done < <(sqlite3 "$db" "select cipher_uuid || '/' || id from attachments")
echo "      $(sqlite3 "$db" "select count(*) from users") accounts, $(sqlite3 "$db" "select count(*) from ciphers") items, $attachments attachments"

if [ "$failed" != 0 ]; then
  echo "The restore does not match the backup."
  exit 1
fi
echo "The backup restores. Start it: vault-serve $target"
