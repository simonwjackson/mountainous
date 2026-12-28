# checks.vault: start the real server with the settings of the real host.
#
#   vault.sh SETTINGS MINIMUM
set -euo pipefail

root=$(mktemp -d)
set -a
# shellcheck disable=SC1090
. "$1"
set +a
export DATA_FOLDER=$root/data
mkdir "$DATA_FOLDER"
site=http://$ROCKET_ADDRESS:$ROCKET_PORT

vaultwarden >"$root/log" 2>&1 &
trap 'kill %1' EXIT
for _ in $(seq 100); do
  if curl -fsS -o /dev/null "$site/alive" 2>/dev/null; then break; fi
  sleep 0.2
done
fail() {
  echo "vault: $*" >&2
  cat "$root/log" >&2
  exit 1
}
status() { curl -sS -o "$root/answer" -w '%{http_code}' "$@"; }

[ "$(status "$site/api/version")" = 200 ] || fail "the server does not start"
version=$(jq -r . "$root/answer")
[ "$(printf '%s\n' "$2" "$version" | sort -V | head -n 1)" = "$2" ] || fail "the server says it is $version"

# A stranger asks for an account. An open server answers with a token.
code=$(status -H 'Content-Type: application/json' -H 'Accept: application/json' \
  --data '{"email":"stranger@example.invalid","name":"Stranger","receiveMarketingEmails":false}' \
  "$site/identity/accounts/register/send-verification-email")
[ "$code" = 400 ] || fail "a stranger can sign up (HTTP $code)"
grep -q "Registration not allowed" "$root/answer" || fail "sign-up failed for another reason: $(cat "$root/answer")"

[ "$(status "$site/admin")" = 404 ] || fail "there is an admin page"
[ "$(status "$site/")" = 200 ] || fail "there is no web vault"
echo "Vaultwarden $version starts, refuses strangers and has no admin page."
