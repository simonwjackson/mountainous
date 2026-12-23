# Dump the Matrix databases for a backup, while everything keeps running.
#
#   matrix-backup-dump OUT SYNAPSE_DIR DATABASE...
#
# Writes to OUT (emptied first):
#   <database>.dump      pg_dump custom format, uncompressed: restic compresses
#                        it, and unchanged parts deduplicate between runs
#   rows.tsv             every table's row count, in the dump's own snapshot
#   signing-key.sha256   Synapse's signing key
#   media-files          the number of files in the media store
# matrix-restore-drill compares a restore with the last three.
#
# Databases are dumped in the order given. The caller puts the bridges first
# and Synapse last: after a restore, a bridge that is a few seconds behind
# Synapse sends a message twice, while one that is ahead never sends it again.
#
# The rows of e2e_one_time_keys_json stay out, as Synapse's documentation asks:
# a restored server would hand out used one-time keys, and those messages
# could not be decrypted. Clients upload new ones.
out=$1
synapse=$2
shift 2

umask 077
find "$out" -mindepth 1 -delete

# PostgreSQL knows root by no name; its own account may read every database.
as_postgres=()
if [ "$(id -u)" = 0 ]; then as_postgres=(runuser -u postgres --); fi

for db in "$@"; do
  "${as_postgres[@]}" psql -XAtq -F $'\t' -v ON_ERROR_STOP=1 -v rows="$ROWS_SQL" -d "$db" \
    3>"$out/$db.dump" >>"$out/rows.tsv" <<'SQL'
begin isolation level repeatable read read only;
select pg_export_snapshot() as snapshot \gset
\setenv SNAPSHOT :snapshot
\setenv DATABASE :DBNAME
\! pg_dump --snapshot="$SNAPSHOT" --format=custom --compress=0 --exclude-table-data=e2e_one_time_keys_json "$DATABASE" >&3
\if :SHELL_ERROR
do $$ begin raise exception 'pg_dump failed'; end $$;
\endif
\i :rows
commit;
SQL
done

sha256sum <"$synapse/homeserver.signing.key" | cut -d' ' -f1 >"$out/signing-key.sha256"
find "$synapse/media_store" -type f | wc -l >"$out/media-files"
echo "dumped $# databases, $(wc -l <"$out/rows.tsv") tables"
