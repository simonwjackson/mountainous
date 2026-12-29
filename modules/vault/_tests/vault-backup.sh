# checks.vault-backup: dump, send, restore and compare a small vault with the
# scripts the hosts run.
set -euo pipefail

root=$(mktemp -d)
export HOME=$root SNAPSHOT_FOLDER=$root/dump
data=$root/live dump=$root/dump about=$root/about
mkdir -p "$data/attachments/login-1" "$data/icon_cache" "$root/identity" "$about" "$dump"
echo picture >"$data/attachments/login-1/file-1"
echo key >"$data/rsa_key.pem"
echo icon >"$data/icon_cache/example.com.png"
echo node >"$root/identity/tailscaled.state"
echo 1.0 >"$about/vaultwarden-version"
sqlite3 "$data/db.sqlite3" >/dev/null <<'SQL'
pragma journal_mode = wal;
create table users (uuid text);
create table ciphers (uuid text, data text);
create table attachments (id text, cipher_uuid text);
insert into users values ('user-1');
insert into ciphers values ('login-1', 'secret');
insert into attachments values ('file-1', 'login-1');
SQL
fail() {
  echo "vault-backup: $*" >&2
  exit 1
}

# The far end, as the store's sshd starts it.
# It is the one command of a host that both sends and reads.
printf '#!%s\nexport SSH_ORIGINAL_COMMAND="$*"\n%s\n' "$(command -v bash)" "${ANSWER//"$ANSWER_HOME"/$root}" >"$root/far"
printf '#!%s\nshift\nexec %s/far "$@"\n' "$(command -v bash)" "$root" >"$root/far-ssh"
chmod +x "$root/far" "$root/far-ssh"
echo "a test password" >"$root/password"
sender() { restic -r rclone: -o rclone.program="$root/far" -o rclone.timeout=5m --password-file "$root/password" --no-cache --quiet "$@"; }
restore() { vault-restore "$root/repo" "$1" <"$root/password" >"$root/out" 2>&1; }
backup() { sender backup "$dump"; }

# Somebody keeps the database open and writes, as the server does.
(
  while [ ! -e "$root/stop" ]; do
    sqlite3 "$data/db.sqlite3" ".timeout 5000" "insert into ciphers values (hex(randomblob(8)), 'x')"
    sleep 0.02
  done
) &
vault-dump "$dump" "$data" "$root/identity" "$about"
touch "$root/stop"
wait
[ ! -e "$dump/data/icon_cache" ] || fail "the backup holds the icon cache"
[ -e "$dump/tailnet-identity/tailscaled.state" ] || fail "the backup lacks the tailnet identity"

sender init
backup
restore "$root/good" || { cat "$root/out"; fail "a good backup did not restore"; }
cat "$root/out"
cmp "$data/attachments/login-1/file-1" "$root/good/data/attachments/login-1/file-1"
[ -e "$root/good/data/rsa_key.pem" ] || fail "the restore lacks the key that signs logins"

# The sender cannot take a backup away.
if sender forget latest 2>/dev/null; then fail "the vault's host can delete a backup"; fi
[ "$(find "$root/repo/snapshots" -type f | wc -l)" = 1 ] || fail "a backup is gone"

# The same key reads the repository with rsync, and writes nothing with it.
rsync -r -e "$root/far-ssh" store:repo/ "$root/pulled/"
diff -r "$root/repo" "$root/pulled"
echo bad >"$root/bad"
if rsync -e "$root/far-ssh" "$root/bad" store:repo/bad 2>/dev/null; then fail "the reader can write"; fi
[ ! -e "$root/repo/bad" ] || fail "the reader wrote a file"

# A row that the backup lost.
sqlite3 "$dump/data/db.sqlite3" "delete from ciphers where uuid = 'login-1'"
backup
if restore "$root/row"; then fail "the restore missed a lost row"; fi
grep -q "not as the backup recorded" "$root/out" || fail "the restore failed for another reason"

# An attachment without its file, which the manifest agrees with.
vault-dump "$dump" "$data" "$root/identity" "$about"
rm "$dump/data/attachments/login-1/file-1"
vault-manifest "$dump/data" >"$dump/manifest.tsv"
backup
if restore "$root/file"; then fail "the restore missed a lost attachment"; fi
grep -q "no file for the attachment login-1/file-1" "$root/out" || fail "the restore failed for another reason"

# With the wrong password there is nothing.
if vault-restore "$root/repo" "$root/wrong" <<<"another password" >/dev/null 2>&1; then fail "any password opens it"; fi

# A restored vault starts from a unit too, where PATH holds nothing. It must
# speak https: over http the web vault loads and then refuses to sign in.
served_answers() { curl -fsS -m 2 -o /dev/null --cacert "$root/served/data/local-cert.pem" https://localhost:8333/api/version; }
mkdir -p "$root/served/data"
touch "$root/served/data/db.sqlite3"
env -i HOME="$root" "$(command -v vault-serve)" "$root/served" 8333 >"$root/served/log" 2>&1 &
served=$!
for _ in $(seq 60); do
  if served_answers 2>/dev/null; then break; fi
  kill -0 "$served" 2>/dev/null || break
  sleep 0.5
done
served_answers || { cat "$root/served/log"; fail "vault-serve does not start"; }
kill "$served"
wait "$served" || true

# Thinning looks at the copies of the timer, shows first, and stops at a date
# in the future.
export REPO=$root/thin OWNER=$(id -un)
own() { restic -r "$REPO" --password-file "$root/password" --no-cache --quiet "$@"; }
count() { own snapshots --json | jq length; }
own init
for days in 1 1 1 40 40 41; do own backup --tag vault --host home --time "$(date -d "-$days days" '+%F %T')" "$about"; done
# These represent old arrivals, not fresh uploads with old timestamps.
own snapshots --json | jq -r '.[] | [.id,.time] | @tsv' | while read -r id time; do
  touch -d "$time" "$REPO/snapshots/$id"
done
vault-thin <"$root/password" >"$root/out"
grep -q "Nothing was changed" "$root/out" && [ "$(count)" = 6 ] || fail "thinning does not show first"
own backup --tag vault --host home --time "$(date -d '+9 days' '+%F %T')" "$about"
if vault-thin --really <"$root/password" >"$root/out" 2>&1; then fail "thinning takes a date in the future"; fi
grep -q "in the future" "$root/out" && [ "$(count)" = 7 ] || fail "thinning stopped for another reason"
own forget "$(own snapshots --json | jq -r 'max_by(.time).id')"
# A backdated copy arriving now must not displace the real daily copy.
own backup --tag vault --host home --time "$(date -d '-40 days +1 minute' '+%F %T')" "$about"
if vault-thin --really <"$root/password" >"$root/out" 2>&1; then fail "thinning takes a backdated upload"; fi
grep -q "differs from its arrival" "$root/out" && [ "$(count)" = 7 ] || { cat "$root/out"; fail "wrong refusal"; }
own forget "$(find "$REPO/snapshots" -type f -mmin -10 -printf '%f')"
vault-thin --really <"$root/password" >"$root/out" 2>&1 || { cat "$root/out"; fail "thinning fails"; }
[ "$(count)" = 5 ] || fail "thinning kept $(count) copies, not all of this month and one a day before"
