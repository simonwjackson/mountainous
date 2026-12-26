# Fails when dmail's texts are in two places:
#   texts-one-store STORE
#
# STORE is the folder of dmail's messages.db. The folder above it is where an
# older dmail keeps them. With a database in both, dmail and the backup use
# STORE alone, and the texts in the other are neither shown nor backed up. The
# backup goes on, so this is a unit of its own that fails until they are one.
old=$(dirname "$1")/messages.db
if [ -s "$1/messages.db" ] && [ -s "$old" ]; then
  echo "TWO STORES OF TEXTS: those in $old are neither shown nor backed up" >&2
  echo "put them together: dmail-state hold; dmail-state join /var/lib/dmail-before-join; dmail-state release" >&2
  exit 1
fi
