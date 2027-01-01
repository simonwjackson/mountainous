# presence.sh SCRIPT: which lines of the journal reach the phone. journalctl and notify are stand-ins.
set -euo pipefail
script=$1 T=$(mktemp -d); mkdir "$T/bin" "$T/state"; export HOST=box OWNER=1001 STATE_DIRECTORY=$T/state TZ=UTC T PATH=$T/bin:$PATH
printf '#!%s\nfor a; do case $a in --cursor-file=*) echo c1 >"${a#*=}";; --since=*) echo since >>$T/since;; esac; done; cat $T/journal\n' "$BASH" >"$T/bin/journalctl"
printf '#!%s\n[ ! -e $T/broken ] || exit 1\necho "$*" >>$T/told\n' "$BASH" >"$T/bin/notify"; chmod +x "$T"/bin/*
line() { jq -cn --arg u "$1" --arg n "$2" --arg m "$3" '{_UID:$u,_SYSTEMD_USER_UNIT:$n,MESSAGE:$m}'; }
e="event=forgerie_process_presence severity=warning"
go() { : >"$T/told"; bash -euo pipefail "$script"; }
want() { [ "$(grep -c . "$T/told" || true)" = "$1" ] && { [ -z "${2-}" ] || grep -qF -- "$2" "$T/told"; } || { echo "FAILED: wanted $1 '${2-}'"; cat "$T/told"; exit 1; }; }
u=forgerie-back.service
line 1001 $u "$e status=missing process=server since=1798788000 commit=unknown test=false" >"$T/journal"; go; want 1 "--summary Forgerie's server is gone --body Since 7:20 AM."
line 1001 $u "$e status=back process=runner since=1798788000 commit=unknown test=false" >"$T/journal"; go; want 1 "runs the agents is back"
line 1001 "" "$e status=missing process=server since=1798788000 commit=unknown test=true" >"$T/journal"; go; want 1 "--summary TEST: Forgerie's server is gone"
{ line 1001 "" "$e status=missing process=server since=1 commit=x test=false"; line 1000 $u "$e status=missing process=server since=1 commit=x test=false"; line 1001 $u "event=forgerie_maintenance_lookup severity=warning status=unknown since=1 test=false"; line 1001 $u 'forgerie-back: something else'; } >"$T/journal"; go; want 0
: >"$T/journal"; go; want 0
[ "$(wc -l <"$T/since")" = 1 ] || { echo "FAILED: it did not go on from where it was"; exit 1; }
# A message that does not go out: the place is not kept, so it is read again.
echo c0 >"$T/state/cursor"; touch "$T/broken"; line 1001 $u "$e status=missing process=server since=1798788000 commit=unknown test=false" >"$T/journal"
if go; then echo "FAILED: nobody hears that it was not sent"; exit 1; fi
[ "$(cat "$T/state/cursor")" = c0 ] || { echo "FAILED: the place was kept"; exit 1; }
echo "ALL GOOD"
