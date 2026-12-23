# Say what a copy of dmail's store holds, without saying what is in it:
#   texts-backup-tables DATABASE
# prints one line per table: its name, its rows, and one checksum over all of
# them. The backup writes this beside the copy, and the restore drill runs it
# again on the restored file; the two must match. The tables of the search
# index are left out: the drill checks the index against the texts instead.
db=$1
names=$(sqlite3 -readonly "$db" "select name from sqlite_master where type = 'table' \
  and name not like 'sqlite\_%' escape '\' and name not like 'messages\_text%' escape '\' order by name")
[ -n "$names" ] || {
  echo "no tables in the store" >&2
  exit 1
}
while read -r name; do
  rows=$(sqlite3 -readonly "$db" "select count(*) from \"$name\"")
  sum=$(sqlite3 -readonly -quote "$db" "select * from \"$name\" order by rowid" | sha256sum | cut -d' ' -f1)
  printf '%s\t%s\t%s\n' "$name" "$rows" "$sum"
done <<<"$names"
