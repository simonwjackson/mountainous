# inner.sh and restore.sh's choice of a snapshot, with a stand-in for btrfs. INNER, RESTORE: the scripts.
set -eu
work=$(mktemp -d); trap 'rm -rf "$work"' EXIT; S=$work/snapshots; mkdir -p "$S" "$work/bin" "$work/chats" "$work/code"
cat >"$work/bin/btrfs" <<X
#!$BASH
echo "\$*" >>$work/calls
case "\$1 \$2" in
"filesystem usage") n=\$(ls $S | wc -l); echo "  Device unallocated:  \$((\$(cat $work/room) - n * \$(cat $work/each)))" ;;
"subvolume delete") rm -r "\$4" ;;
"subvolume snapshot") cp -a "\$4" "\$5" ;;
"subvolume sync") ;;
*) echo "unknown: \$*" >&2; exit 9 ;;
esac
X
chmod +x "$work/bin/btrfs"; export PATH=$work/bin:$PATH; echo 1000 >"$work/room"; echo 0 >"$work/each"
start=$(date -u -d '2026-12-28 00:00' +%s)
run() { printf '%s\n' "chats $work/chats 15 3 48" "code $work/code 60 3 48" | NOW=$1 bash -eu "$INNER" "$S" "${2:-15}"; }
count() { find "$S" -maxdepth 1 -name "$1.*" | wc -l; }
# Three days, a look every 15 minutes.
for i in $(seq 0 287); do run $((start + i * 900)) >/dev/null; done
# chats: all of 3 hours (13, both ends counted), and before them one an hour up to 48; code: one an hour.
[ "$(count chats)" -ge 56 ] && [ "$(count chats)" -le 59 ] || { count chats; exit 1; }
[ "$(count code)" -ge 47 ] && [ "$(count code)" -le 49 ] || { count code; exit 1; }
last=$((start + 287 * 900)); for h in 1 2; do [ -d "$S/chats.$(date -u -d "@$((last - h * 3600))" +%Y%m%dT%H%M)" ]; done
[ -d "$S/chats.20261229T1200" ]; [ ! -e "$S/chats.20261229T1215" ]; [ ! -e "$S/chats.20261228T0000" ]
echo "ok: chats every 15 minutes, then hourly for two days; code hourly"
# Room gets short: the oldest go, /home's too, and only as many as needed.
for t in 20261227T0000 20261227T0015 20261230T2300 20261230T2315 20261230T2330 20261230T2345; do mkdir "$S/home.$t"; done
all=$(ls "$S" | wc -l); echo 1 >"$work/each"; echo $((all + 10)) >"$work/room"; run $((last + 60)) >"$work/out"
[ "$(ls "$S" | wc -l)" = $((all - 5)) ]; [ ! -e "$S/home.20261227T0000" ]; [ ! -e "$S/home.20261227T0015" ]; [ "$(count home)" = 4 ]
echo "ok: when room is short the oldest of all go, and no more than needed"
# It does not help: 4 of each stay, no new one, and the end is 1.
echo 5 >"$work/room"; rc=0; run $((last + 7200)) >"$work/out" 2>"$work/err" || rc=$?
[ "$rc" = 1 ]; grep -q "NO ROOM" "$work/err"; for n in home chats code; do [ "$(count $n)" = 4 ]; done; [ ! -e "$S/chats.$(date -u -d "@$((last + 7200))" +%Y%m%dT%H%M)" ]
echo "ok: without room it stops, makes none and is an alarm; 4 of each stay"
# A clock that was wrong for a while, long without a run: the newest stay all the same.
echo 1000 >"$work/room"; echo 0 >"$work/each"; run $((last + 90 * 86400)) >/dev/null; [ "$(count chats)" = 5 ]
echo "ok: after a long pause the newest 4 are still there, and a new one"
# A subvolume that is missing is an alarm, and the others get theirs.
mv "$work/chats" "$work/gone"; rc=0; run $((last + 91 * 86400)) >/dev/null 2>"$work/err" || rc=$?; [ "$rc" = 1 ]; grep -q "NO SNAPSHOT of chats" "$work/err"; [ "$(count code)" = 5 ]
echo "ok: a missing subvolume is an alarm, and the others are still taken"
if grep -q balance "$work/calls"; then exit 1; fi
echo "ok: no balance was ever asked for"
