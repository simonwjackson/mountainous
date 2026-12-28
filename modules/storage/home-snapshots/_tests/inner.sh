# inner.sh and restore.sh's choice of a snapshot, with a stand-in for btrfs. INNER, RESTORE: the scripts.
set -eu
work=$(mktemp -d); trap 'rm -rf "$work"' EXIT; S=$work/snapshots; mkdir -p "$S" "$work/bin" "$work/chats" "$work/code"
cat >"$work/bin/btrfs" <<X
#!$BASH
echo "\$*" >>$work/calls
case "\$1 \$2" in
"filesystem usage")
  [ ! -e $work/mute ] || { cat $work/mute; exit 1; }
  # One device, metadata twice. room: free for metadata with no snapshot; each: what one of them takes of it.
  n=\$(ls $S | grep -vc '^home' || true); m=\$((\$(cat $work/room) - n * \$(cat $work/each)))
  printf '    Device unallocated:\t\t%s\n    Global reserve:\t\t 536870912\t(used: 0)\nMetadata,DUP: Size:%s, Used:107374182400 (50.00%%)\n' "\$(cat $work/chunkless)" "\$((m + 536870912 + 107374182400 - \$(cat $work/chunkless) / 2))" ;;
"subvolume delete") rm -r "\$4"; if [ -e $work/power ] && grep -q "room for metadata" $work/out; then kill -9 \$PPID; fi ;;
"subvolume snapshot") cp -a "\$4" "\$5" ;;
"subvolume sync") ;;
*) echo "unknown: \$*" >&2; exit 9 ;;
esac
X
printf '#!%s\necho "sync $*" >>%s/calls\nexec %s "$@"\n' "$BASH" "$work" "$(command -v sync)" >"$work/bin/sync"; chmod +x "$work/bin/sync"
chmod +x "$work/bin/btrfs"; export PATH=$work/bin:$PATH; G=1073741824; echo $((100 * G)) >"$work/room"; echo 0 >"$work/each"; echo $((40 * G)) >"$work/chunkless"
start=$(date -u -d '2026-12-28 00:00' +%s)
run() { printf '%s\n' "chats $work/chats 15 3 48" "code $work/code 60 3 48" | NOW=$1 bash -eu "$INNER" "$S" $((4 * G)) $((15 * G)); }
count() { find "$S" -maxdepth 1 -name "$1.*" | wc -l; }
# Three days, a look every 15 minutes.
for i in $(seq 0 287); do run $((start + i * 900)) >/dev/null; done
# chats: all of 3 hours (13, both ends counted), and before them one an hour up to 48; code: one an hour.
[ "$(count chats)" -ge 56 ] && [ "$(count chats)" -le 59 ] || { count chats; exit 1; }
[ "$(count code)" -ge 47 ] && [ "$(count code)" -le 49 ] || { count code; exit 1; }
last=$((start + 287 * 900)); for h in 1 2; do [ -d "$S/chats.$(date -u -d "@$((last - h * 3600))" +%Y%m%dT%H%M)" ]; done
[ -d "$S/chats.20261229T1200" ]; [ ! -e "$S/chats.20261229T1215" ]; [ ! -e "$S/chats.20261228T0000" ]
echo "ok: chats every 15 minutes, then hourly for two days; code hourly"
# Room for metadata gets short: the oldest of chats and code go, never /home's, and only as many as needed.
for t in 20261227T0000 20261227T0015 20261230T2300 20261230T2315 20261230T2330 20261230T2345; do mkdir "$S/home.$t"; done
all=$(ls "$S" | grep -vc '^home'); echo $((G / 100)) >"$work/each"; echo $((4 * G + (all - 5) * (G / 100))) >"$work/room"; run $((last + 60)) >"$work/out"
[ "$(ls "$S" | grep -vc '^home')" = $((all - 5)) ]; [ "$(count home)" = 6 ]; grep -q "room for metadata" "$work/out"; [ ! -e "$S/.no-room" ]
echo "ok: when metadata has little room the oldest go, no more than needed, and /home's stay"
# Little in no chunk: nothing is deleted for it, the new ones are made, and the end is 1.
echo $((100 * G)) >"$work/room"; echo 0 >"$work/each"; echo $((14 * G)) >"$work/chunkless"; before=$(ls "$S" | wc -l); rc=0; run $((last + 960)) >"$work/out" 2>"$work/err" || rc=$?
[ "$rc" = 1 ]; grep -q "LITTLE IN NO CHUNK" "$work/err"; if grep -q "room for metadata" "$work/out"; then exit 1; fi; [ "$(ls "$S" | wc -l)" -ge "$before" ]
echo "ok: little in no chunk is only an alarm, and no snapshot goes for it"
# Deleting does not help: after three it stops, makes none, and the end is 1.
echo $((40 * G)) >"$work/chunkless"; echo $((3 * G)) >"$work/room"; before=$(ls "$S" | wc -l); rc=0; run $((last + 7200)) >"$work/out" 2>"$work/err" || rc=$?
[ "$rc" = 1 ]; grep -q "NO ROOM" "$work/err"; [ "$(grep -c "room for metadata" "$work/out")" = 3 ]; [ "$(count home)" = 6 ]; [ ! -e "$S/chats.$(date -u -d "@$((last + 7200))" +%Y%m%dT%H%M)" ]
echo "ok: when deleting does not help it stops after three and is an alarm"
# And it stays so: sixteen more runs, four hours, delete nothing, also not what has had its time; each one is an alarm (8d35: 48 became 4).
before=$(ls "$S"); for i in $(seq 1 16); do rc=0; run $((last + 7200 + i * 900)) >"$work/out" 2>"$work/err" || rc=$?; [ "$rc" = 1 ]; grep -q "NO ROOM since.*NO NEW SNAPSHOTS.*nightly copy" "$work/err"; done
rc=0; run $((last + 30 * 86400)) >"$work/out" 2>"$work/err" || rc=$?; [ "$rc" = 1 ]; [ "$(ls "$S")" = "$before" ]; if grep -q deleting "$work/out"; then exit 1; fi
echo "ok: run after run without room deletes nothing more, and the alarm stays"
# A person has looked and takes the mark away: one more try, three at most, and the mark is there again.
rm "$S/.no-room"; rc=0; run $((last + 7200 + 17 * 900)) >"$work/out" 2>"$work/err" || rc=$?; [ "$rc" = 1 ]; [ "$(grep -c "room for metadata" "$work/out")" = 3 ]; [ -e "$S/.no-room" ]; [ "$(ls "$S" | grep -c ^home)" = 6 ]
echo "ok: without the mark it tries once more, and no more than that"
# The room comes back: the mark goes, and all is as before.
echo $((100 * G)) >"$work/room"; run $((last + 7200 + 18 * 900)) >"$work/out" 2>"$work/err"; grep -q "room for metadata again" "$work/out"; [ ! -e "$S/.no-room" ]; [ -d "$S/chats.$(date -u -d "@$((last + 7200 + 18 * 900))" +%Y%m%dT%H%M)" ]
run $((last + 7200 + 19 * 900)) >/dev/null; [ -d "$S/chats.$(date -u -d "@$((last + 7200 + 19 * 900))" +%Y%m%dT%H%M)" ]
echo "ok: when the room is good again the snapshots go on by themselves"
# The power goes right after the first deletion, though a few more would have been enough: the mark is there already, and stays.
more=$((last + 7200 + 20 * 900)); run $more >/dev/null; n=$(ls "$S" | grep -vc '^home'); echo $((G / 100)) >"$work/each"; echo $((4 * G + (n - 4) * (G / 100))) >"$work/room"; echo 1 >"$work/power"
rc=0; run $more >"$work/out" 2>"$work/err" || rc=$?; [ "$rc" = 137 ]; [ -e "$S/.no-room" ]; [ "$(grep -c "room for metadata" "$work/out")" = 1 ]; rm "$work/power"
grep -B1 "^subvolume delete" "$work/calls" | tail -n 2 | grep -q "^sync .*snapshots$" || { tail -5 "$work/calls"; exit 1; }
before=$(ls "$S"); for i in 1 2 3; do rc=0; run $((more + i * 900)) >"$work/out" 2>"$work/err" || rc=$?; [ "$rc" = 1 ]; [ "$(ls "$S")" = "$before" ]; done
rm "$S/.no-room"; run $((more + 3600)) >"$work/out"; [ ! -e "$S/.no-room" ]; [ -d "$S/chats.$(date -u -d "@$((more + 3600))" +%Y%m%dT%H%M)" ]
echo "ok: after a power loss in the middle nothing more is deleted; a run that makes enough room takes the mark away"
# The mark cannot be written: nothing is deleted.
echo $((3 * G)) >"$work/room"; mkdir "$S/.no-room.d"; ln -s "$S/.no-room.d/none/x" "$S/.no-room"; before=$(ls "$S"); rc=0; run $((more + 7200)) >"$work/out" 2>"$work/err" || rc=$?
[ "$rc" = 1 ]; grep -q "cannot be written. So nothing is deleted" "$work/err"; [ "$(ls "$S")" = "$before" ]; rm "$S/.no-room"; rmdir "$S/.no-room.d"
echo "ok: when the mark cannot be written nothing is deleted"
echo 0 >"$work/each"; echo $((100 * G)) >"$work/room"
# No answer, half an answer, words instead of numbers: nothing happens, and the end is 1.
before=$(ls "$S" | wc -l); for a in "" "    Device unallocated: 5" "$(printf '    Device unallocated: x\n    Global reserve: 5\nMetadata,DUP: Size:9, Used:1 (1%%)')"; do
  printf '%s' "$a" >"$work/mute"; rc=0; run $((last + 90000)) >"$work/out" 2>"$work/err" || rc=$?; [ "$rc" = 1 ]; grep -q "NO ANSWER" "$work/err"; [ "$(ls "$S" | wc -l)" = "$before" ]
done; rm "$work/mute"
echo "ok: without an answer about the room nothing is deleted and none is made"
# A clock that was wrong for a while, long without a run: the newest stay all the same.
echo $((100 * G)) >"$work/room"; run $((last + 90 * 86400)) >/dev/null; [ "$(count chats)" = 5 ]
echo "ok: after a long pause the newest 4 are still there, and a new one"
# A subvolume that is missing is an alarm, and the others get theirs.
mv "$work/chats" "$work/gone"; rc=0; run $((last + 91 * 86400)) >/dev/null 2>"$work/err" || rc=$?; [ "$rc" = 1 ]; grep -q "NO SNAPSHOT of chats" "$work/err"; [ "$(count code)" = 5 ]
echo "ok: a missing subvolume is an alarm, and the others are still taken"
if grep -q balance "$work/calls"; then exit 1; fi
echo "ok: no balance was ever asked for"
