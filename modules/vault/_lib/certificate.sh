# Make this machine's key for the voters and the keepers, once, and print the
# certificate that goes with it.
#
#   vault-certificate HOST ADDRESS FOLDER
#
# The key never leaves the machine. The certificate is public: put it into
# modules/vault/_certificates/HOST.crt. A machine whose certificate is there is
# trusted, and nobody else is: there is no authority that could make more.
if [ $# != 3 ]; then
  echo "usage: vault-certificate HOST ADDRESS FOLDER" >&2
  exit 2
fi
umask 077
mkdir -p "$3"
if [ ! -e "$3/key" ]; then
  openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:P-256 -nodes -days 36500 \
    -subj "/CN=$1" -addext "subjectAltName=IP:$2,DNS:$1" \
    -addext basicConstraints=critical,CA:FALSE \
    -addext extendedKeyUsage=serverAuth,clientAuth \
    -keyout "$3/key.new" -out "$3/certificate" 2>/dev/null
  mv "$3/key.new" "$3/key"
fi
cat "$3/certificate"
