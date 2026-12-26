# Copy dmail's texts for a backup, while dmail keeps running.
#
#   texts-backup-dump OUT STATE
#
# STATE is the directory of dmail's store. Writes to OUT (emptied first):
#   messages.db   the store, as one consistent copy
#   tables.tsv    what is in it (texts-backup-tables.sh)
#   mms/          the files of picture messages, where there are any
#   mms-files     how many
# texts-restore-drill compares a restore with the second and the last.
#
# dmail's store is in WAL mode, where a reader never holds up a writer. So a
# text that comes in this moment is stored and answered as always. The copy is
# made in one read of the database and leaves out the pages of deleted texts.
out=$1
state=$2

umask 077
find "$out" -mindepth 1 -delete
sqlite3 -readonly -cmd '.timeout 10000' "$state/messages.db" "vacuum into '$out/messages.db'"
[ "$(sqlite3 -readonly "$out/messages.db" 'pragma integrity_check')" = ok ] || {
  echo "the copy of the store is damaged" >&2
  exit 1
}
texts-backup-tables "$out/messages.db" >"$out/tables.tsv"
grep -q '^messages	' "$out/tables.tsv" || {
  echo "the store has no texts table" >&2
  exit 1
}
mkdir "$out/mms"
if [ -d "$state/mms" ]; then cp -a "$state/mms/." "$out/mms/"; fi
find "$out/mms" -type f | wc -l >"$out/mms-files"
echo "copied $(wc -l <"$out/tables.tsv") tables and $(cat "$out/mms-files") files"
