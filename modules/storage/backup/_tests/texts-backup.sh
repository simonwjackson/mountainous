# checks.texts-backup: copy, back up, lose, restore and compare a small store of
# texts with the scripts the phone and the store run. All texts are invented.
# Needs texts-backup-dump, texts-backup-due, texts-restore-drill, restic, sqlite3
# and python3 on PATH.
set -euo pipefail

root=$(mktemp -d)
export HOME=$root DRILL_DIR=$root
state=$root/dmail/store
copy=$root/copy
mkdir -p "$state/mms/one" "$copy"
echo picture >"$state/mms/one/0-a.jpg"
fail() {
  echo "texts-backup: $*" >&2
  exit 1
}

# dmail's own tables (Phonewave, services/modem/dmail/src/sms/store.rs), as far
# as they matter here, in WAL mode as there.
sqlite3 "$state/messages.db" >/dev/null <<'SQL'
pragma journal_mode = wal;
create table messages (id integer primary key, peer text not null, outgoing integer not null,
  text text not null, time integer not null, state text not null, read integer not null,
  blocked integer not null default 0);
create table received (pdu blob primary key, arrived integer not null, peer text not null);
create table archived (peer text primary key);
create virtual table messages_text using fts5 (text, content = 'messages', content_rowid = 'id',
  tokenize = 'unicode61 remove_diacritics 2');
create trigger messages_added after insert on messages begin
  insert into messages_text (rowid, text) values (new.id, new.text);
end;
create trigger messages_deleted after delete on messages begin
  insert into messages_text (messages_text, rowid, text) values ('delete', old.id, old.text);
end;
with recursive n(i) as (select 1 union all select i + 1 from n where i < 5000)
insert into messages (peer, outgoing, text, time, state, read)
  select '+1555010' || printf('%04d', i % 40), i % 3 = 0, 'Invented text ' || i || ' caffè', 1700000000 + i, 'sent', 1 from n;
insert into received select randomblob(40), time, peer from messages;
SQL

# Somebody writes all the time, as dmail does, and notes how long each one took.
cat >"$root/writer.py" <<'PY'
import sqlite3, sys, time
db = sqlite3.connect(sys.argv[1], timeout=0, isolation_level=None)
longest, n = 0, 0
end = time.monotonic() + float(sys.argv[2])
while time.monotonic() < end:
    began = time.monotonic()
    db.execute("insert into messages (peer, outgoing, text, time, state, read) values ('+15550100000', 0, 'now', 1800000000, 'received', 0)")
    longest, n = max(longest, time.monotonic() - began), n + 1
    time.sleep(0.002)
print(n, longest)
PY
repo=$root/repo
export RESTIC_PASSWORD_FILE=$root/password
echo "a test password" >"$RESTIC_PASSWORD_FILE"
restic init --quiet --repo "$repo"
backup() { restic backup --quiet --no-cache --repo "$repo" "$copy"; }
drill() { env -u RESTIC_PASSWORD_FILE texts-restore-drill "$repo" <"$RESTIC_PASSWORD_FILE"; }

# A copy during that is whole, and nothing waited for it: with no patience at
# all, a lock would have stopped the writer with an error.
python3 "$root/writer.py" "$state/messages.db" 6 >"$root/writer" &
writer=$!
sleep 1
texts-backup-dump "$copy" "$state"
texts-backup-dump "$copy" "$state"
kill -0 "$writer" || fail "the writer ended before the copy did"
wait "$writer" || fail "a copy stopped somebody who writes"
echo "texts written during the copies, and the longest took (s): $(cat "$root/writer")"
# Another program comes to the same checksums, so they are about the data and
# not about how one version of sqlite3 prints it.
python3 - "$copy" <<'PY' || fail "the checksums depend on who computes them"
import hashlib, sqlite3, sys
db = sqlite3.connect(sys.argv[1] + "/messages.db")
db.text_factory = bytes
kinds = {int: "integer", bytes: "text", type(None): "null"}
for line in open(sys.argv[1] + "/tables.tsv"):
    name, rows, want = line.rstrip("\n").split("\t")
    types = [row[2] for row in db.execute(f"pragma table_info({name})")]
    own = hashlib.sha256()
    for row in db.execute(f"select * from {name} order by rowid"):
        cells = []
        for value, kind in zip(row, types):
            said = "blob" if kind == b"BLOB" else kinds[type(value)]
            data = value if isinstance(value, bytes) else b"" if value is None else str(value).encode()
            cells.append(said + data.hex().upper())
        own.update((",".join(cells) + "\n").encode())
    assert own.hexdigest() == want, name
PY
backup
drill >"$root/out" || { cat "$root/out"; fail "a good backup did not restore"; }
grep -v '^created\|^restoring' "$root/out"
grep -Fqx "ok    picture files: 1" "$root/out" || fail "the drill did not count the pictures"
if grep -q '+1555\|Invented' "$root/out"; then fail "the drill shows a number or a text"; fi
[ -z "$(find "$root" -maxdepth 1 -name 'texts-restore-drill.*')" ] || fail "the drill left its scratch copy"

# He loses the store and gets every text back, with the search.
want=$(sqlite3 "$copy/messages.db" 'select count(*) from messages')
rm "$state"/messages.db*
restic restore latest --quiet --no-cache --repo "$repo" --target "$root/back"
cp "$(find "$root/back" -name messages.db)" "$state/messages.db"
[ "$(sqlite3 "$state/messages.db" 'select count(*) from messages')" = "$want" ] || fail "texts are missing after the loss"
[ "$(sqlite3 "$state/messages.db" "select count(*) from messages_text where messages_text match 'caffe'")" = 5000 ] ||
  fail "the search does not find them"

# A deleted text is not in the next copy, not even as leftover bytes.
sqlite3 "$state/messages.db" "insert into messages (peer, outgoing, text, time, state, read) values ('+15550100001', 0, 'Zanzibarwort', 1, 'received', 1)"
texts-backup-dump "$copy" "$state" >/dev/null
grep -aq Zanzibarwort "$copy/messages.db" || fail "the copy lacks a new text"
sqlite3 "$state/messages.db" "delete from messages where text = 'Zanzibarwort'; insert into messages_text (messages_text) values ('optimize')"
texts-backup-dump "$copy" "$state" >/dev/null
if grep -aq Zanzibarwort "$copy/messages.db"; then fail "a deleted text is still in the copy"; fi

# A text that the backup lost, and one that it changed.
sqlite3 "$copy/messages.db" "delete from messages where id = 7"
backup
if drill >"$root/out"; then fail "the drill missed a lost text"; fi
grep -q "^FAIL  messages, rows" "$root/out" || fail "the drill failed for another reason"
texts-backup-dump "$copy" "$state" >/dev/null
sqlite3 "$copy/messages.db" "update messages set peer = '+15550109999' where id = 7"
backup
if drill >"$root/out"; then fail "the drill missed a changed text"; fi
grep -q "^FAIL  messages, contents" "$root/out" || fail "the drill failed for another reason"

# A store that cannot be read stops the backup.
echo rubbish >"$root/broken.db"
mkdir "$root/broken"
mv "$root/broken.db" "$root/broken/messages.db"
if texts-backup-dump "$copy" "$root/broken" 2>/dev/null; then fail "a failed copy looks like a good one"; fi

# When it is time. A server that says nothing stands in for the store.
python3 - "$root/port" <<'PY' &
import socket, sys, time
s = socket.create_server(("127.0.0.1", 0))
open(sys.argv[1] + ".new", "w").write(str(s.getsockname()[1]))
import os; os.rename(sys.argv[1] + ".new", sys.argv[1])
time.sleep(60)
PY
server=$!
while [ ! -e "$root/port" ]; do sleep 0.1; done
port=$(cat "$root/port")
due() { texts-backup-due "$state" "$root/good" 127.0.0.1 "$port"; }
due || fail "the first backup is not due"
sleep 1.1
touch "$root/good"
if due; then fail "nothing changed, and a backup is due"; fi
sqlite3 -readonly "$state/messages.db" "select count(*) from messages" >/dev/null
if due; then fail "a reader makes a backup due"; fi
sleep 1.1
sqlite3 "$state/messages.db" "insert into archived values ('+15550100002')"
due || fail "a change is not due"
touch "$root/good"
if due; then fail "it is due again at once"; fi
touch -d '21 hours ago' "$root/good" "$state"/messages.db*
due || fail "the daily backup is not due"
kill "$server"
wait "$server" 2>/dev/null || true
began=$SECONDS
if due; then fail "it is due without a way to the store"; fi
if texts-backup-due "$state" "$root/good" 192.0.2.1; then fail "it is due without a way to the store"; fi
[ $((SECONDS - began)) -lt 15 ] || fail "it waits too long for a store that does not answer"

# Where the store is. A missing one is a failure to systemd (255) and not
# "nothing new" (1), also when the machine with the backups does not answer.
says() { # WANTED-STATUS WORDS STORE
  local status=0
  texts-backup-due "$3" "$root/none" 127.0.0.1 1 2>"$root/said" || status=$?
  [ "$status" = "$1" ] || fail "status $status and not $1 for $3: $(cat "$root/said")"
  [ -z "$2" ] || grep -qF "$2" "$root/said" || fail "it does not say '$2': $(cat "$root/said")"
}
mkdir -p "$root/new/store" "$root/old/store" "$root/no" "$root/empty/store"
invented() { sqlite3 "$1" "create table messages (text text); insert into messages values ('Invented')"; }
invented "$root/new/store/messages.db"
says 1 "" "$root/new/store"
[ ! -s "$root/said" ] || fail "it complains of a good store: $(cat "$root/said")"
invented "$root/old/messages.db"
says 255 "the texts are in $root/old/messages.db" "$root/old/store"
says 255 "there is no $root/no/store/messages.db" "$root/no/store"
: >"$root/empty/store/messages.db"
says 255 "there is no $root/empty/store/messages.db" "$root/empty/store"

# Texts in both places: the backup goes on, and the unit for that fails.
texts-one-store "$root/new/store" || fail "one store counts as two"
texts-one-store "$root/no/store" || fail "no store counts as two"
invented "$root/new/messages.db"
says 1 "" "$root/new/store"
if texts-one-store "$root/new/store" 2>"$root/said"; then fail "two stores go unseen"; fi
grep -qF "$root/new/messages.db are neither shown nor backed up" "$root/said" || fail "it does not say which: $(cat "$root/said")"
echo "a store in the old place, an empty one and none each fail the backup"
