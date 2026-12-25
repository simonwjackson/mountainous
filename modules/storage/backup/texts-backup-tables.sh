# Say what a copy of dmail's store holds, without saying what is in it:
#   texts-backup-tables DATABASE
# prints one line per table: its name, its rows, and one checksum over all of
# them. The backup writes this beside the copy, and the restore drill runs it
# again on the restored file; the two must match. The tables of the search
# index are left out: the drill checks the index against the texts instead.
#
# The checksum is over the type and the bytes of each value, in hex. It must not
# go by how sqlite3 prints a value: that changed between 3.51 and 3.53, and the
# phone and the store get their updates apart.
db=$1
names=$(sqlite3 -readonly "$db" "select name from sqlite_master where type = 'table' \
  and name not like 'sqlite\_%' escape '\' and name not like 'messages\_text%' escape '\' order by name")
[ -n "$names" ] || {
  echo "no tables in the store" >&2
  exit 1
}
while read -r name; do
  rows=$(sqlite3 -readonly "$db" "select count(*) from \"$name\"")
  values=$(sqlite3 -readonly -list -noheader "$db" \
    "select group_concat('typeof(\"' || name || '\") || hex(\"' || name || '\")', ' || '','' || ') from pragma_table_info('$name')")
  sum=$(sqlite3 -readonly -list -noheader "$db" "select $values from \"$name\" order by rowid" | sha256sum | cut -d' ' -f1)
  printf '%s\t%s\t%s\n' "$name" "$rows" "$sum"
done <<<"$names"
