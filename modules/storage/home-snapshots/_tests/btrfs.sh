# inner.sh and restore.sh on a real btrfs, as root: INNER, RESTORE the scripts, WORK a folder with 5 GB. Mounts only in a namespace of its own.
set -eu
[ -n "${IN:-}" ] || { export IN=1; exec unshare -m bash "$0"; }
mkdir -p "$WORK"; truncate -s 4G "$WORK/disk"; mkfs.btrfs -q -m dup "$WORK/disk"; mkdir -p "$WORK/top"; mount -o loop,noatime "$WORK/disk" "$WORK/top"
trap 'cd /; umount -R /home 2>/dev/null || true; umount "$WORK/top" || true; rm -rf "$WORK"' EXIT
T=$WORK/top; for v in home chats snaps; do btrfs -q subvolume create "$T/$v"; done
export SNAPSHOTS=$T/snaps LOCK=$WORK/lock; U=1234; G=1073741824
mount --bind "$T/home" /home; mkdir -p /home/u/d/chats /home/u/d/code; mount --bind "$T/chats" /home/u/d/chats; chown -R $U:$U /home/u
mkdir -p /home/u/d/chats/s1; echo talk >/home/u/d/chats/s1/one; echo mine >/home/u/d/file; chown -R $U:$U /home/u
start=$(date -u -d '2026-12-28 00:00' +%s)
run() { printf 'chats /home/u/d/chats 15 3 48\n' | NOW=$1 bash -eu "$INNER" "$SNAPSHOTS" "$2" "$3"; }
btrfs -q subvolume snapshot -r /home "$SNAPSHOTS/home.20261227T2300"
# Many small files that change: each snapshot holds metadata of its own.
for i in $(seq 0 23); do for k in $(seq 1 1500); do echo "$i $k" >"/home/u/d/chats/f$k"; done; run $((start + i * 900)) 1 1 >/dev/null; done
[ "$(ls "$SNAPSHOTS" | grep -c chats)" -ge 14 ]; sync
echo "ok: $(ls "$SNAPSHOTS" | grep -c chats) snapshots on a real btrfs"
usage() { btrfs filesystem usage -b "$SNAPSHOTS" | awk '/Device unallocated:/ { print $3 }'; }
# Nothing in no chunk that would be enough: an alarm, and none is deleted.
before=$(ls "$SNAPSHOTS" | wc -l); rc=0; run $((start + 24 * 900)) 1 $((100 * G)) >"$WORK/out" 2>"$WORK/err" || rc=$?
[ "$rc" = 1 ]; grep -q "LITTLE IN NO CHUNK" "$WORK/err"; [ "$(ls "$SNAPSHOTS" | wc -l)" -ge "$before" ]
echo "ok: little in no chunk deletes nothing"
# More room for metadata wanted than the disk has: it tries, sees that it does not help, and stops with most of them left.
before=$(ls "$SNAPSHOTS" | wc -l); rc=0; run $((start + 25 * 900)) $((100 * G)) 1 >"$WORK/out" 2>"$WORK/err" || rc=$?
gone=$((before - $(ls "$SNAPSHOTS" | wc -l))); [ "$rc" = 1 ]; grep -q "NO ROOM" "$WORK/err"; [ -d "$SNAPSHOTS/home.20261227T2300" ]
left=$(ls "$SNAPSHOTS"); for i in 26 27 28; do rc=0; run $((start + i * 900)) $((100 * G)) 1 >"$WORK/out" 2>"$WORK/err" || rc=$?; [ "$rc" = 1 ]; [ "$(ls "$SNAPSHOTS")" = "$left" ]; done
run $((start + 29 * 900)) 1 1 >"$WORK/out"; grep -q "room for metadata again" "$WORK/out"; [ ! -e "$SNAPSHOTS/.no-room" ]; [ -d "$SNAPSHOTS/chats.$(date -u -d "@$((start + 29 * 900))" +%Y%m%dT%H%M)" ]
echo "ok: $gone deleted for metadata, /home's stays, $(ls "$SNAPSHOTS" | grep -c chats) of the chats left"
# The room that its first look finds has to be what the kernel says.
read -r a b < <(btrfs filesystem usage -b "$SNAPSHOTS" | awk '/Device unallocated:/{u=$3} /^Metadata,DUP/{gsub(/[^0-9 ]/," "); print $1-$2, u}'); [ "$a" -gt 0 ] && [ "$b" = "$(usage)" ]
# A restore of the subvolume itself, of a file in it, of what is above it, and of an empty folder.
last=$(ls "$SNAPSHOTS" | grep chats | tail -n 1); last=${last#chats.}; export SNAPSHOTS_OF='chats /home/u/d/chats'
bash -eu "$RESTORE" /home/u/d/chats >"$WORK/out"; grep -q "^$last " "$WORK/out"
bash -eu "$RESTORE" /home/u/d/chats "$last" >"$WORK/out"; [ "$(cat "/home/u/d/chats.from-$last/s1/one")" = talk ]; [ "$(find "/home/u/d/chats.from-$last" -type f | wc -l)" = 1501 ]; [ "$(stat -c %u "/home/u/d/chats.from-$last/s1")" = $U ]
echo "ok: the whole subvolume comes back, all of its files"
rm /home/u/d/chats/s1/one; bash -eu "$RESTORE" /home/u/d/chats/s1/one "$last" >/dev/null; [ "$(cat /home/u/d/chats/s1/one)" = talk ]
bash -eu "$RESTORE" /home/u/d 20261227T2300 >"$WORK/out"; grep -q "^/home/u/d/chats$" "$WORK/out"; [ "$(cat /home/u/d.from-20261227T2300/file)" = mine ]
echo "ok: a file in it comes back, and what is above it says what is missing"
rc=0; bash -eu "$RESTORE" /home/u/d/code 20261227T2300 >"$WORK/out" 2>&1 || rc=$?; [ "$rc" = 1 ]; grep -q "was empty" "$WORK/out"
rc=0; SNAPSHOTS_OF='' bash -eu "$RESTORE" /home/u/d/chats 20261227T2300 >"$WORK/out" 2>&1 || rc=$?; [ "$rc" = 1 ]
echo "ok: an empty folder is no restore"
