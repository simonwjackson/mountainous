# forgerie-presence (forgerie-back.nix): hands what forgerie-back says about the server and its runner on to Simon's phone.
# forgerie-back writes one line for each change; this only passes it on, and remembers how far it came. What was not sent is read again.
# Wants HOST, OWNER (the account's number), STATE_DIRECTORY, journalctl, jq and notify.
cd "$STATE_DIRECTORY"
rm -f next
from=(--since=-10min)
if [ -s cursor ]; then
  cp cursor next
  from=()
fi
# A line of a real unit, or one that somebody wrote as a test and that says so.
journalctl -q -o json --no-pager -t forgerie-back "${from[@]}" --cursor-file=next |
  jq -r --arg owner "$OWNER" 'select(._UID == $owner) | (.MESSAGE | strings) as $m
    | select($m | startswith("event=forgerie_process_presence "))
    | select(._SYSTEMD_USER_UNIT == "forgerie-back.service" or ($m | endswith(" test=true"))) | $m' >lines
while read -r line; do
  declare -A v=()
  for word in $line; do v[${word%%=*}]=${word#*=}; done
  case ${v[process]-} in server) who="Forgerie's server" ;; runner) who="The part of Forgerie that runs the agents" ;; *) continue ;; esac
  [[ ${v[since]-} =~ ^[0-9]{1,12}$ ]] || continue
  at=$(date -d "@${v[since]}" '+%-I:%M %p')
  case ${v[status]-} in
    missing) summary="$who is gone" body="Since $at. No update runs, and nothing was switched back." ;;
    unknown) summary="$who cannot be seen" body="Since $at. It may run all the same." ;;
    back) summary="$who is back" body="It was gone since $at." ;;
    *) continue ;;
  esac
  prefix=
  if [ "${v[test]-}" = true ]; then prefix="TEST: "; fi
  timeout 60 notify send --name "forgerie-presence-${v[process]}-$HOST" --summary "$prefix$summary" \
    --body "$prefix$body On $HOST: journalctl -t forgerie-back."
done <lines
if [ -s next ]; then mv next cursor; fi
