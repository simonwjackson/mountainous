# checks.matrix-backup: dump, back up, restore and compare a small server with
# the scripts the hosts run. Needs matrix-backup-dump, matrix-restore-drill,
# PostgreSQL and restic on PATH; runs as any user but root.
set -euo pipefail

root=$(mktemp -d)
export HOME=$root DRILL_DIR=$root PGHOST=$root PGUSER=postgres
initdb -D "$root/live" -U postgres --auth=trust --locale=C --encoding=UTF8 >/dev/null
pg_ctl -D "$root/live" -w -l "$root/log" -o "-k '$root' -c listen_addresses=''" start >/dev/null
trap 'pg_ctl -D "$root/live" -m immediate stop >/dev/null' EXIT

synapse=$root/state/matrix-synapse
dump=$root/state/matrix-backup-dump
mkdir -p "$synapse/media_store/local_content/ab/cd" "$dump"
echo "ed25519 a_test notasecret" >"$synapse/homeserver.signing.key"
echo picture >"$synapse/media_store/local_content/ab/cd/efgh"

createdb matrix-synapse
createdb mautrix-test
psql -q -v ON_ERROR_STOP=1 -d matrix-synapse <<'SQL'
create table events (id int primary key, body text);
insert into events select n, 'message ' || n from generate_series(1, 1000) n;
create table local_media_repository (media_id text, media_length int, url_cache text);
-- One upload with its file, and one that a client announced but never sent.
insert into local_media_repository values ('abcdefgh', 8, null), ('zzzzzzzz', null, null);
create table e2e_one_time_keys_json (key_id text);
insert into e2e_one_time_keys_json values ('used once');
SQL
psql -q -v ON_ERROR_STOP=1 -d mautrix-test <<'SQL'
create table message (id int);
insert into message select generate_series(1, 20);
create table "user" (id int);
SQL

repo=$root/repo
export RESTIC_PASSWORD_FILE=$root/password
echo "a test password" >"$RESTIC_PASSWORD_FILE"
restic init --quiet --repo "$repo"
backup() { restic backup --quiet --no-cache --repo "$repo" "$dump" "$synapse"; }
drill() { env -u RESTIC_PASSWORD_FILE matrix-restore-drill "$repo" <"$RESTIC_PASSWORD_FILE"; }
fail() {
  echo "matrix-backup: $*" >&2
  exit 1
}

# A good backup restores, and the one-time keys stay out of it.
matrix-backup-dump "$dump" "$synapse" mautrix-test matrix-synapse
[ "$(pg_restore --data-only --table=e2e_one_time_keys_json -f - "$dump/matrix-synapse.dump" | grep -c 'used once')" = 0 ] ||
  fail "the dump holds one-time keys"
backup
drill >"$root/out" || { cat "$root/out"; fail "a good backup did not restore"; }
cat "$root/out"
grep -Fqx "ok    matrix-synapse rows in all tables: 1002" "$root/out" || fail "the drill did not count the rows"
[ -z "$(find "$root" -maxdepth 1 -name 'matrix-restore-drill.*')" ] || fail "the drill left its scratch copy"

# A row that the dump lost.
sed -i 's/\tpublic.events\t1000$/\tpublic.events\t1001/' "$dump/rows.tsv"
backup
if drill >"$root/out"; then fail "the drill missed a lost row"; fi
grep -q "^FAIL  tables whose row count differs" "$root/out" || fail "the drill failed for another reason"

# An upload that the copy of the media store lost.
matrix-backup-dump "$dump" "$synapse" mautrix-test matrix-synapse
rm "$synapse/media_store/local_content/ab/cd/efgh"
backup
if drill >"$root/out"; then fail "the drill missed a lost upload"; fi
grep -q "^FAIL  uploads without their file" "$root/out" || fail "the drill failed for another reason"

# A database that cannot be dumped stops the backup: pg_dump fails on a table
# whose file is gone.
rm "$root/live/$(psql -XAtq -d mautrix-test -c "select pg_relation_filepath('message')")"
if matrix-backup-dump "$dump" "$synapse" mautrix-test matrix-synapse 2>"$root/err"; then
  fail "a failed dump looks like a good one"
fi
grep -q "pg_dump failed" "$root/err" || { cat "$root/err"; fail "the dump failed for another reason"; }
