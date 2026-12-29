# Get the state of a host's services ready for a backup, while they run.
#
#   state-backup-dump OUT        (FILES, LEAVE_OUT and POSTGRES: one per line)
#
# Writes to OUT (emptied first):
#   sqlite/<path>    each SQLite database below FILES, through SQLite's own backup
#   postgres/<db>.dump
#   manifest.tsv     kind, sha256, number of tables, and place of each dump
#   left-out         for restic: the live databases, which are in OUT instead
# SQLite databases are found by their first bytes, so a new one is not forgotten.
out=$1
umask 077
find "$out" -mindepth 1 -delete
mkdir "$out/sqlite" "$out/postgres"
: >"$out/manifest.tsv"

mapfile -t files < <(grep . <<<"${FILES:?}")
skip=()
while read -r pattern; do skip+=(-path "$pattern" -prune -o); done < <(grep . <<<"${LEAVE_OUT:-}" || true)

note() { # KIND TABLES PLACE
  printf '%s\t%s\t%s\t%s\n' "$1" "$(sha256sum <"$out/$3" | cut -d' ' -f1)" "$2" "$3" >>"$out/manifest.tsv"
}

for path in "${files[@]}"; do
  [ -e "$path" ] || { echo "a folder that the backup names is not there" >&2; exit 1; }
done
find "${files[@]}" "${skip[@]}" -type f -size +0 ! -name '*-wal' ! -name '*-shm' ! -name '*-journal' -print0 >"$out/all"
while IFS= read -r -d '' file; do
  [ "$(head -c 15 "$file" 2>/dev/null | tr -d '\0')" = "SQLite format 3" ] || continue
  copy=$out/sqlite$file
  mkdir -p "$(dirname "$copy")"
  sqlite3 -bail "$file" ".timeout 30000" ".backup '${copy//\'/\'\'}'"
  [ "$(sqlite3 "$copy" "pragma integrity_check")" = ok ] || { echo "a copy of a database is damaged" >&2; exit 1; }
  note sqlite "$(sqlite3 "$copy" "select count(*) from sqlite_master where type = 'table'")" "sqlite$file"
  # restic reads patterns and variables in this list.
  for end in "" -wal -shm -journal; do printf '%s\n' "$file$end"; done | sed 's/[][\\*?]/\\&/g; s/\$/$$/g' >>"$out/left-out"
done <"$out/all"
rm "$out/all"
touch "$out/left-out"

# PostgreSQL knows root by no name; its own account may read every database.
as_postgres=()
if [ "$(id -u)" = 0 ]; then as_postgres=(runuser -u postgres --); fi
while read -r db; do
  "${as_postgres[@]}" pg_dump --format=custom --compress=0 "$db" >"$out/postgres/$db.dump"
  note postgres "$(pg_restore --list "$out/postgres/$db.dump" | grep -c ' TABLE DATA ')" "postgres/$db.dump"
done < <(grep . <<<"${POSTGRES:-}" || true)

echo "dumped $(wc -l <"$out/manifest.tsv") databases"
