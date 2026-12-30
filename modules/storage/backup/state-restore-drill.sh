# Prove that a state backup restores, without touching live data.
#
#   state-restore-drill REPOSITORY [SNAPSHOT] <password
#
# Restores into a new scratch folder, opens every database in it, compares each
# with what the backup recorded, loads the PostgreSQL dumps into a throwaway
# server, and removes the folder, also after a failure. It prints no names.
# The folder is on the store's disk: /var/tmp is memory on some hosts, and too small.
if [ $# -lt 1 ] || [ $# -gt 2 ]; then
  echo "usage: state-restore-drill REPOSITORY [SNAPSHOT] <password" >&2
  exit 2
fi
if [ "$(id -u)" = 0 ]; then
  echo "PostgreSQL does not run as root; use: runuser -u state-backup -- state-restore-drill ..." >&2
  exit 2
fi
RESTIC_PASSWORD=$(cat)
export RESTIC_PASSWORD
umask 077
work=$(mktemp -d "${DRILL_DIR:-/var/lib/state-backup/drill}/state-restore-drill.XXXXXX")
# shellcheck disable=SC2329 # the trap calls it
cleanup() {
  if [ -e "$work/pg/postmaster.pid" ]; then pg_ctl -D "$work/pg" -m immediate stop >/dev/null || true; fi
  chmod -R u+rwX "$work"
  rm -rf "$work"
}
trap cleanup EXIT
cd "$work"

# --no-lock and --no-cache: read the repository, write nothing to it or to HOME.
restic --repo "$1" --no-lock --no-cache restore "${2:-latest}" --target files >/dev/null
# The folder is where the backup staged it.
dump=files${STAGING:-/var/lib/state-backup-dump}
[ -s "$dump/manifest.tsv" ] || { echo "FAIL  the backup holds no list of its databases"; exit 1; }

bad=0 good=0 tables=0
while IFS=$'\t' read -r kind sum count place; do
  file=$dump/$place now=-
  if [ "$(sha256sum <"$file" | cut -d' ' -f1)" = "$sum" ]; then
    if [ "$kind" = sqlite ] && [ "$(sqlite3 "$file" "pragma integrity_check")" = ok ]; then
      now=$(sqlite3 "$file" "select count(*) from sqlite_master where type = 'table'")
    elif [ "$kind" = postgres ]; then
      if [ ! -d pg ]; then
        initdb -D pg -U postgres --auth=trust --locale=C --encoding=UTF8 >initdb.log
        pg_ctl -D pg -w -l pg.log -o "-k '$work' -c listen_addresses='' -c fsync=off" start >/dev/null
      fi
      export PGHOST=$work PGUSER=postgres
      createdb --template=template0 drill
      pg_restore --exit-on-error --no-owner --no-privileges --dbname=drill "$file"
      now=$(psql -XAtq -d drill -c "select count(*) from pg_tables where schemaname not in ('pg_catalog', 'information_schema')")
      dropdb drill
    fi
  fi
  if [ "$now" = "$count" ]; then good=$((good + 1)) tables=$((tables + now)); else bad=$((bad + 1)); fi
done <"$dump/manifest.tsv"
others=$(find files -type f ! -path "$dump/*" | wc -l)
echo "databases opened: $good, with $tables tables; not as recorded: $bad; other files: $others"
if [ "$bad" = 0 ] && [ "$others" -gt 0 ]; then echo "The backup restores."; else echo "FAIL  the restore does not match the backup."; exit 1; fi
