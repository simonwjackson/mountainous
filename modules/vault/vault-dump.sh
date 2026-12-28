# Put a copy of the running vault together that a server can start from.
#
#   vault-dump STAGING DATA IDENTITY ABOUT
#
# The database comes first and the files after it. An attachment that is added
# in between is one file too many, which harms nothing. The other way round, a
# login could name a file that the backup does not have.
if [ $# != 4 ]; then
  echo "usage: vault-dump STAGING DATA IDENTITY ABOUT" >&2
  exit 2
fi
staging=$1 data=$2 identity=$3 about=$4

umask 077
find "$staging" -mindepth 1 -delete
mkdir "$staging/data"

# SQLite's own online backup: one moment of the database, while it is in use.
sqlite3 -bail "$data/db.sqlite3" ".timeout 30000" ".backup '$staging/data/db.sqlite3'"
sound=$(sqlite3 "$staging/data/db.sqlite3" "pragma integrity_check")
if [ "$sound" != ok ]; then
  echo "the copy of the database is damaged: $sound" >&2
  exit 1
fi

# All else, whatever a later version adds, except what the server makes again.
find "$data" -mindepth 1 -maxdepth 1 \
  ! -name 'db.sqlite3*' ! -name icon_cache ! -name tmp \
  -exec cp -a --reflink=auto -t "$staging/data" {} +

if [ -d "$identity" ]; then cp -a "$identity" "$staging/tailnet-identity"; fi
cp --no-preserve=mode "$about"/* "$staging/"
vault-manifest "$staging/data" >"$staging/manifest.tsv"
