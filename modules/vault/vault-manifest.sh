# What a copy of the vault holds, one line for each thing: the rows of every
# table and the checksum of every file. No name of a login, no secret.
#
#   vault-manifest DATA
cd "$1"
{
  sqlite3 db.sqlite3 "select name from sqlite_master where type = 'table' and name not like 'sqlite_%'" |
    while read -r table; do
      printf 'rows\t%s\t%s\n' "$table" "$(sqlite3 db.sqlite3 "select count(*) from \"$table\"")"
    done
  find . -type f ! -name 'db.sqlite3*' -print0 | xargs -0 -r sha256sum | while read -r sum file; do
    printf 'file\t%s\t%s\n' "$file" "$sum"
  done
} | LC_ALL=C sort
