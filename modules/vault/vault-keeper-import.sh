# The first copy of all for this machine's keeper, from a folder of Vaultwarden.
#
#   import FOLDER [CERTIFICATES]
#
# It works on a copy that belongs to the keeper's account, so FOLDER stays as it
# is. CERTIFICATES is where a Tailscale proxy kept the certificate of the name.
#
# An import that fails for whatever reason marks the copy that is here: the
# keeper does not start it, also when somebody types the next lines all the same.
# Only while a machine runs the vault there is no mark, because then the import
# is the mistake.
from=${1:-} certificates=${2:-}
copy=/var/lib/$UNIT/import
runs=
ended() {
  local code=$?
  rm -rf "$copy"
  if [ $code != 0 ] && [ -z "$runs" ]; then
    runuser -u vault-keeper -- "$KEEPER" refuse "$SETTINGS" >&2 || echo "and the copy that is here could not be marked: do not start $UNIT" >&2
  fi
}
trap ended EXIT
code=0
"$KEEPER" may-import "$SETTINGS" "$KEY" || code=$?
if [ $code != 0 ]; then
  [ $code != 3 ] || runs=1
  exit 1
fi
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
rm -rf "$copy"
cp -a --reflink=auto "$from" "$copy"
rm -f "$copy"/local-key.pem "$copy"/local-cert.pem
if [ -n "$certificates" ]; then
  mkdir -p "$copy/certs"
  cp "$certificates/$SITE.crt" "$certificates/$SITE.key" "$certificates/acme-account.key.pem" "$copy/certs/"
fi
chown -R vault-keeper:vault-keeper "$copy"
runuser -u vault-keeper -- env PATH="$PATH" "$KEEPER" import "$SETTINGS" "$copy"
echo "This machine has the vault's first copy. Next: systemctl start $UNIT"
