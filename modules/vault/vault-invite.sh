# Let one person make an account in the vault.
#
#   vault-invite EMAIL
#
# Sign-up is closed and the admin page is off. This opens the admin page with a
# token that nobody sees, invites the address, and closes the page again. The
# server starts twice, a few seconds each. The person then opens the site,
# chooses "Create account" with this address, and sets their own password.
if [ $# != 1 ] || [[ $1 != *@* ]]; then
  echo "usage: vault-invite EMAIL" >&2
  exit 2
fi
email=$1
read -ra restarting <<<"$RESTART"

restart() {
  "${restarting[@]}"
  for _ in $(seq 60); do
    if curl -fsS -o /dev/null "$SERVER/alive" 2>/dev/null; then return 0; fi
    sleep 0.5
  done
  echo "the vault does not answer after a restart; look in its journal" >&2
  return 1
}
# shellcheck disable=SC2329 # the trap calls it
close() {
  rm -rf "$DIR"
  restart
}

umask 077
mkdir "$DIR" || {
  echo "another vault-invite runs, or one died: remove $DIR, then: $RESTART" >&2
  exit 1
}
trap close EXIT

openssl rand -hex 32 | tr -d '\n' >"$DIR/token"
hash=$(argon2 "$(openssl rand -hex 16)" -id -t 3 -k 65540 -p 4 -l 32 -e <"$DIR/token")
printf "ADMIN_TOKEN='%s'\n" "$hash" >"$DIR/env"
chown -R "$READER" "$DIR"
restart

curl -fsS -o /dev/null -c "$DIR/cookies" --data-urlencode "token@$DIR/token" "$SERVER/admin"
status=$(jq -n --arg email "$email" '{email: $email}' |
  curl -sS -o "$DIR/answer" -w '%{http_code}' -b "$DIR/cookies" \
    -H 'Content-Type: application/json' --data @- "$SERVER/admin/invite")
case $status in
  200) echo "Invited $email. Next: $SITE, \"Create account\", with this address." ;;
  409) echo "$email is already invited or has an account." ;;
  *)
    echo "the vault refused the invitation (HTTP $status)" >&2
    exit 1
    ;;
esac
