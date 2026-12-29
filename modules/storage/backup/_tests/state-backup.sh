# checks.state-backup: dump, back up, restore and compare a small host with the
# scripts the hosts run. Runs as any user but root.
set -euo pipefail
root=$(mktemp -d)
export HOME=$root DRILL_DIR=$root PGHOST=$root PGUSER=postgres STAGING=$root/dump
fail() { echo "state-backup: $*" >&2; exit 1; }
initdb -D "$root/live" -U postgres --auth=trust --locale=C --encoding=UTF8 >/dev/null
pg_ctl -D "$root/live" -w -l "$root/log" -o "-k '$root' -c listen_addresses=''" start >/dev/null
trap 'pg_ctl -D "$root/live" -m immediate stop >/dev/null' EXIT
createdb shop
psql -q -d shop -c "create table a (n int); insert into a select generate_series(1, 9); create table b (n int);"

s="$root/state/a [b] \$HOME" # a name that restic could take for a pattern
mkdir -p "$s/logs" "$STAGING"
echo text >"$s/note"
echo loud >"$s/logs/today"
# A database in use, with a row that is only in its WAL.
sqlite3 "$s/live.data" "pragma journal_mode = wal; create table t (x); insert into t values ('old');" >/dev/null
mkfifo "$root/hold"
sqlite3 "$s/live.data" <"$root/hold" >/dev/null &
exec 3>"$root/hold"
echo "insert into t values ('only in the wal'); begin; select count(*) from t;" >&3
sleep 1
[ -s "$s/live.data-wal" ] || fail "the test's database has no WAL"

export FILES=$root/state LEAVE_OUT=$root/state/*/logs POSTGRES=shop
repo=$root/repo
echo "a test password" >"$root/password"
export RESTIC_PASSWORD_FILE=$root/password
restic init --quiet --repo "$repo"
backup() {
  state-backup-dump "$STAGING"
  restic backup --quiet --no-cache --repo "$repo" --exclude "$LEAVE_OUT" --exclude-file "$STAGING/left-out" "$STAGING" "$root/state"
}
drill() { env -u RESTIC_PASSWORD_FILE state-restore-drill "$repo" <"$root/password"; }

backup
drill | tee "$root/out"
grep -q "databases opened: 2, with 3 tables; not as recorded: 0; other files: 1$" "$root/out" || fail "a good backup did not restore as it was"
restic restore latest --quiet --no-cache --repo "$repo" --target "$root/back"
[ "$(sqlite3 "$root/back$STAGING/sqlite$s/live.data" "select count(*) from t")" = 2 ] || fail "the dump lost what was in the WAL"
[ -f "$root/back$s/note" ] || fail "a file is missing"
[ ! -e "$root/back$s/logs" ] || fail "what is left out is in the backup"
[ ! -e "$root/back$s/live.data" ] || fail "the live file of a database is in the backup"

# A dump that is damaged after it was recorded.
echo x >>"$STAGING/postgres/shop.dump"
restic backup --quiet --no-cache --repo "$repo" "$STAGING" "$root/state/"*/note
if drill >"$root/out"; then fail "the drill missed a damaged dump"; fi

# A database that cannot be dumped stops the backup.
if POSTGRES=nothing state-backup-dump "$STAGING" 2>/dev/null; then fail "a failed dump looks like a good one"; fi

# The floor.
df() { printf 'sftp> df /repo\n        Size         Used        Avail       (root)    %%Capacity\n   208666624    100000000     %s     %s          85%%\n' "$1" "$1"; }
df 31000000 | state-backup-room 15 "$root/state" || fail "it stops with enough room"
if df 15000000 | state-backup-room 15 "$root/state" 2>"$root/err"; then fail "it goes on without room"; fi
grep -q "STOPPED: the store has 14 GB free" "$root/err" || fail "it stopped for another reason"
# What is left out needs no room.
head -c 3000000 /dev/zero >"$s/logs/big"
df 15730000 | state-backup-room 15 "$root/state" || fail "it counts what is left out"
if df 15730000 | LEAVE_OUT='' state-backup-room 15 "$root/state" 2>/dev/null; then fail "it does not count what is sent"; fi
if echo nothing | state-backup-room 15 "$root/state" 2>/dev/null; then fail "it goes on when the store says nothing"; fi
exec 3>&-
