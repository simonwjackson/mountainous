# The messages of forgerie-falls, against a notify that only writes down. falls.sh FALLS-FAILED.SH
set -euo pipefail
script=$1 t=$(mktemp -d); trap 'chmod -R u+w "$t"; rm -rf "$t"' EXIT
mkdir "$t/bin" "$t/state"
printf '#!%s\n[ ! -e %s/away ] || exit 1\necho "$5" >>%s/told\n' "$(command -v bash)" "$t" "$t" >"$t/bin/notify"; chmod +x "$t/bin/notify"
# run CODE: as systemd starts it after the count failed with that code; no code: its own second try.
run() { env ${1:+MONITOR_EXIT_STATUS=$1} PATH="$t/bin:$PATH" HOST=here STATE_DIRECTORY="$t/state" bash -euo pipefail "$script"; }
ago() { touch -d "-$1" "$t/state/$2"; }
is() { [ "$(cat "$t/told" 2>/dev/null || true)" = "$2" ] || { echo "FAILED: $1: got '$(cat "$t/told" 2>/dev/null)', wanted '$2'"; exit 1; }; echo "ok: $1"; }
new() { rm -rf "$t/state" "$t/told" "$t/away"; mkdir "$t/state"; }
F="Forgerie keeps falling" C="Nobody counts Forgerie's falls"

run 1; run 3; run 1; run 3
is "the count fails first, then the server falls: both are told, each once" "$C
$F"
new; run 3; run 3; is "falls that go on are told once" "$F"
ago "25 hours" said-falls; run 3; run 3; is "and once more after a day" "$F
$F"
new; run 3; ago "2 hours" said-falls; ago "2 hours" seen-falls; run 3; is "new falls after a quiet hour are told at once" "$F
$F"
new; touch "$t/away"; ! run 1; [ ! -e "$t/state/said-count" ]; rm "$t/away"; run; is "the second try names the reason of the first" "$C"
run 3; is "and falls after it are told too" "$C
$F"
new; chmod 0500 "$t/state"
printf '#!%s\necho "$minute"\n' "$(command -v bash)" >"$t/bin/date"; chmod +x "$t/bin/date"
if [ "$(id -u)" != 0 ]; then
  for minute in 30 35 40 45 50 55 00 05 08 10 15 20 25 30; do export minute; run 3 2>/dev/null; done
  is "no mark can be written: told once an hour, by the clock" "$F"
fi
