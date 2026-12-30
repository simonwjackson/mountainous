# The first copy of all for this machine's keeper, from a folder of Vaultwarden.
#
#   import FOLDER [CERTIFICATES]
#
# It works on a copy that belongs to the keeper's account, so FOLDER stays as it
# is. CERTIFICATES is where a Tailscale proxy kept the certificate of the name.
from=${1:-} certificates=${2:-}
if [ ! -f "$from/db.sqlite3" ]; then
  echo "usage: $NAME import FOLDER [CERTIFICATES]; FOLDER holds db.sqlite3" >&2
  exit 2
fi
if systemctl is-active --quiet "$UNIT"; then
  echo "the keeper runs; first: systemctl stop $UNIT" >&2
  exit 1
fi
if fuser -s "$from"/db.sqlite3*; then
  echo "a server still uses $from: stop it first, and leave it stopped" >&2
  exit 1
fi
if [ -n "$certificates" ] && [ ! -f "$certificates/$SITE.crt" ]; then
  echo "$certificates has no certificate for $SITE" >&2
  exit 1
fi

umask 077
copy=/var/lib/$UNIT/import
rm -rf "$copy"
trap 'rm -rf "$copy"' EXIT
cp -a --reflink=auto "$from" "$copy"
rm -f "$copy"/local-key.pem "$copy"/local-cert.pem
if [ -n "$certificates" ]; then
  mkdir -p "$copy/certs"
  cp "$certificates/$SITE.crt" "$certificates/$SITE.key" "$certificates/acme-account.key.pem" "$copy/certs/"
fi
chown -R vault-keeper:vault-keeper "$copy"
runuser -u vault-keeper -- env PATH="$PATH" "$KEEPER" import "$SETTINGS" "$copy"
echo "This machine has the vault's first copy. Next: systemctl start $UNIT"
