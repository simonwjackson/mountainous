# Start a restored vault for this computer only, at https://localhost:PORT.
#
#   vault-serve TARGET [PORT]
#
# TARGET is the folder that vault-restore made. Stop it with Ctrl-C.
#
# The web vault and bw refuse to sign in over plain http, also on localhost. So
# it gets a certificate of its own, which the browser warns about once.
if [ $# -lt 1 ] || [ $# -gt 2 ] || [ ! -f "$1/data/db.sqlite3" ]; then
  echo "usage: vault-serve TARGET [PORT]; TARGET holds data/db.sqlite3" >&2
  exit 2
fi
DATA_FOLDER=$(realpath "$1/data")
export DATA_FOLDER
export ROCKET_ADDRESS=127.0.0.1 ROCKET_PORT=${2:-8222}
export DOMAIN=https://localhost:$ROCKET_PORT
umask 077
openssl req -x509 -newkey rsa:2048 -nodes -days 30 -subj /CN=localhost \
  -addext subjectAltName=DNS:localhost \
  -keyout "$DATA_FOLDER/local-key.pem" -out "$DATA_FOLDER/local-cert.pem" 2>/dev/null
export ROCKET_TLS="{certs=\"$DATA_FOLDER/local-cert.pem\",key=\"$DATA_FOLDER/local-key.pem\"}"
export SIGNUPS_ALLOWED=false SHOW_PASSWORD_HINT=false
echo "The vault is at $DOMAIN, for this computer only. The browser warns about its certificate; go on." >&2
exec vaultwarden
