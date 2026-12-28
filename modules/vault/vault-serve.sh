# Start a restored vault for this computer only, at http://localhost:PORT.
#
#   vault-serve TARGET [PORT]
#
# TARGET is the folder that vault-restore made. Stop it with Ctrl-C.
if [ $# -lt 1 ] || [ $# -gt 2 ] || [ ! -f "$1/data/db.sqlite3" ]; then
  echo "usage: vault-serve TARGET [PORT]; TARGET holds data/db.sqlite3" >&2
  exit 2
fi
DATA_FOLDER=$(realpath "$1/data")
export DATA_FOLDER
export ROCKET_ADDRESS=127.0.0.1 ROCKET_PORT=${2:-8222}
export DOMAIN=http://localhost:$ROCKET_PORT
export SIGNUPS_ALLOWED=false SHOW_PASSWORD_HINT=false
echo "The vault is at $DOMAIN, for this computer only." >&2
exec vaultwarden
