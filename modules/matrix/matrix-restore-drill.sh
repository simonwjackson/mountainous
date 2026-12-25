# Prove that a Matrix backup restores, without touching live data.
#
#   matrix-restore-drill REPOSITORY [SNAPSHOT] <password
#
# Restores the snapshot (the newest by default) into a new scratch directory,
# loads every dump into a throwaway PostgreSQL that listens only on a socket in
# that directory, and compares with what the backup recorded about itself: the
# row count of every table, the number of media files, and the signing key's
# checksum. It also checks that each upload Synapse knows has its file. The
# scratch directory is removed at the end, also after a failure.
#
# It starts no Synapse and no bridge: a second copy of a bridge would use the
# same linked device as the live one and can get it signed out.
if [ $# -lt 1 ] || [ $# -gt 2 ]; then
  echo "usage: matrix-restore-drill REPOSITORY [SNAPSHOT] <password" >&2
  exit 2
fi
if [ "$(id -u)" = 0 ]; then
  echo "PostgreSQL does not run as root; use: runuser -u matrix-backup -- matrix-restore-drill ..." >&2
  exit 2
fi
repository=$1
snapshot=${2:-latest}
RESTIC_PASSWORD=$(cat)
export RESTIC_PASSWORD

umask 077
work=$(mktemp -d "${DRILL_DIR:-/var/tmp}/matrix-restore-drill.XXXXXX")
# shellcheck disable=SC2329 # the trap calls it
cleanup() {
  if [ -e "$work/pg/postmaster.pid" ]; then pg_ctl -D "$work/pg" -m immediate stop >/dev/null || true; fi
  rm -rf "$work"
}
trap cleanup EXIT
cd "$work"

# --no-lock and --no-cache: read the repository, write nothing to it or to HOME.
restic=(restic --repo "$repository" --no-lock --no-cache)
"${restic[@]}" snapshots "$snapshot"
"${restic[@]}" restore "$snapshot" --target files

one() {
  local found
  found=$(find files -name "$1")
  if [ -z "$found" ] || [ "$(wc -l <<<"$found")" != 1 ]; then
    echo "the snapshot does not hold exactly one $1" >&2
    exit 1
  fi
  dirname "$found"
}
dump=$(one rows.tsv)
synapse=$(one homeserver.signing.key)

initdb -D pg -U postgres --auth=trust --locale=C --encoding=UTF8 >initdb.log
pg_ctl -D pg -w -l pg.log -o "-k '$work' -c listen_addresses='' -c fsync=off" start >/dev/null
export PGHOST=$work PGUSER=postgres
for file in "$dump"/*.dump; do
  db=$(basename "$file" .dump)
  createdb --template=template0 "$db"
  pg_restore --exit-on-error --no-owner --no-privileges --dbname="$db" "$file"
  psql -XAtq -F $'\t' -v ON_ERROR_STOP=1 -d "$db" -f "$ROWS_SQL" >>restored.tsv
done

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
echo "Rows in the main tables (database, table, recorded, restored):"
join -t $'\t' -a 1 -a 2 -e missing -o 0,1.2,2.2 \
  <(awk -F '\t' '{ print $1 "/" $2 "\t" $3 }' "$dump/rows.tsv" | LC_ALL=C sort) \
  <(awk -F '\t' '{ print $1 "/" $2 "\t" $3 }' restored.tsv | LC_ALL=C sort) >rows.joined
grep -E '/public\.("?(events|event_json|room_memberships|users|devices|local_media_repository|message|portal|ghost|puppet|user_login|"user")"?)'$'\t' rows.joined || true
echo
while read -r db; do
  result "$db rows in all tables" \
    "$(awk -F '\t' -v db="$db" '$1 == db { n += $3 } END { print n + 0 }' "$dump/rows.tsv")" \
    "$(awk -F '\t' -v db="$db" '$1 == db { n += $3 } END { print n + 0 }' restored.tsv)"
done < <(cut -f1 "$dump/rows.tsv" | sort -u)
result "tables whose row count differs" 0 "$(awk -F '\t' '$2 != $3' rows.joined | wc -l)"
awk -F '\t' '$2 != $3' rows.joined

# Uploads can arrive between the dump and the copy of the files, so the restore
# may hold more files than recorded, never fewer.
media=$(find "$synapse/media_store" -type f | wc -l)
recorded=$(cat "$dump/media-files")
if [ "$media" -ge "$recorded" ]; then
  echo "ok    media files: $recorded recorded, $media restored"
else
  echo "FAIL  media files: $recorded recorded, $media restored"
  failed=1
fi
lost=0
while read -r id; do
  if [ ! -f "$synapse/media_store/local_content/${id:0:2}/${id:2:2}/${id:4}" ]; then
    echo "      no file for upload $id"
    lost=$((lost + 1))
  fi
done < <(psql -XAtq -d matrix-synapse -c "select media_id from local_media_repository where url_cache is null and media_length is not null")
result "uploads without their file" 0 "$lost"

result "signing key sha256" "$(cat "$dump/signing-key.sha256")" \
  "$(sha256sum <"$synapse/homeserver.signing.key" | cut -d' ' -f1)"

echo
if [ "$failed" = 0 ]; then echo "The backup restores."; else echo "The restore does not match the backup."; fi
exit "$failed"
