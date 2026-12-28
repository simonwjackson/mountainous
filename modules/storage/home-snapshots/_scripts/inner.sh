# Snapshots of the subvolumes that are mounted below /home, each with its own rhythm; and a look at the room before any snapshot.
# usage: home-snapshots-inner DIR MIN_METADATA_BYTES MIN_UNASSIGNED_BYTES < lines "NAME PATH EVERY_MINUTES ALL_HOURS HOURLY_HOURS"
# Of each NAME: all of the last ALL_HOURS stay, then the first of every hour up to HOURLY_HOURS, and always the 4 newest.
#
# Room is two things. What snapshots eat, and what deleting them gives back, is METADATA: free in its chunks, and half of what is in no
# chunk (it is written twice). Below MIN_METADATA the oldest of the NAMES go, down to 4 of each; after three it reckons whether all that
# may go would be enough at the pace so far, and stops when not, so that no history is lost for nothing; never /home's own (prune.sh has those). When it does not help, no new one is made and this ends with 1: an alarm.
# Before the first of these deletions DIR/.no-room is written and on the disk, and a run that made enough room takes it away. So after an
# end without room, and also after a power loss in the middle, it is there, and then no later run deletes anything, not even what has had
# its time: else each run would take three more, until the history is gone (8d35, 2026-12-28). It goes when the room is good again, or
# when a person removes it: then this tries once more. When it cannot be written, nothing is deleted.
# What is in no chunk does not grow when snapshots go (tried by 8d35 on 2026-12-28: 132 of 144 deleted, nothing gained). So below
# MIN_UNASSIGNED nothing is deleted; it only ends with 1. Chunks come back by a balance, and none is started here: on fuji one broke off
# on 2026-12-27 and left the disk read-only.
dir=$1 want=$2 free=$3 keep=4
now=${NOW:-$(date -u +%s)}
mapfile -t lines
room() { # "METADATA UNASSIGNED"; no answer, or half of one, is an end: nobody deletes or writes in the dark
  local raw out=
  raw=$(btrfs filesystem usage -b "$dir") && out=$(awk '
    /Device unallocated:/ { u = $3 }
    /^ *Global reserve:/ { r = $3 }
    /^Metadata,DUP:|^Metadata,RAID1:/ { c = 2 } /^Metadata,single:/ { c = 1 }
    /^Metadata,/ { split($0, a, /Size:|, Used:| \(/); s = a[2]; m = a[3] }
    END { n = "^[0-9]+$"; if (u ~ n && r ~ n && c && s ~ n && m ~ n) printf "%d %d", s - m - r + u / c, u }' <<<"$raw")
  [[ $out =~ ^-?[0-9]+\ [0-9]+$ ]] || { echo "NO ANSWER about the room of $dir: nothing is deleted, and no snapshot is made" >&2; return 1; }
  echo "$out"
}
of() { find "$dir" -mindepth 1 -maxdepth 1 -type d -name "$1.[0-9]*" -printf '%f\n' | sort; }
at() { # the second that a name stands for: chats.20261228T0045, also with btrbk's _1 at the end
  local t=${1##*.}; t=${t%%_*}; date -u -d "${t:0:8} ${t:9:2}:${t:11:2}" +%s
}
drop() { echo "deleting $1: $2"; btrfs subvolume delete --commit-after "$dir/$1"; }

now_room=$(room) || exit 1
mark=$dir/.no-room
if [ -e "$mark" ]; then
  if [ "${now_room% *}" -lt "$want" ]; then
    echo "NO ROOM since $(cat "$mark"): ${now_room% *} bytes for metadata, less than $want. Nothing is deleted, and NO NEW SNAPSHOTS are made meanwhile: chats and code have only the nightly copy (home-copy). Look at the room, then remove $mark" >&2
    exit 1
  fi
  echo "room for metadata again; there was none since $(cat "$mark")"
  rm -f "$mark"
fi
names=(); for line in "${lines[@]}"; do read -r name _ <<<"$line"; names+=("$name"); done

# 1. What has had its time.
for line in "${lines[@]}"; do
  read -r name _ _ all hourly <<<"$line"
  mapfile -t have < <(of "$name")
  seen=
  for i in "${!have[@]}"; do
    one=${have[$i]}; t=$(at "$one"); age=$((now - t)); hour=$((t / 3600))
    first=1; [ "$hour" != "$seen" ] || first=; seen=$hour
    [ $((${#have[@]} - i)) -gt "$keep" ] || continue
    [ "$age" -gt $((all * 3600)) ] || continue
    if [ "$age" -gt $((hourly * 3600)) ]; then drop "$one" "older than $hourly h"
    elif [ -z "$first" ]; then drop "$one" "not the first of its hour"; fi
  done
done

# 2. Room for metadata.
helps() { # is there one to delete, and after three: would all that may go be enough at the pace so far?
  [ -n "$old" ] || return 1
  [ "$gone" -lt 3 ] || [ $((meta + (meta - begin) * rest / gone)) -ge "$want" ]
}
gone=0 begin=${now_room% *}
while now_room=$(room) || exit 1; meta=${now_room% *}; [ "$meta" -lt "$want" ]; do
  old='' rest=0
  for name in "${names[@]}"; do
    mapfile -t these < <(of "$name"); [ "${#these[@]}" -gt "$keep" ] || continue
    rest=$((rest + ${#these[@]} - keep))
    t=$(at "${these[0]}"); [ -n "$old" ] && [ "$t" -ge "$oldest" ] || { old=${these[0]}; oldest=$t; }
  done
  if ! helps; then
    echo "NO ROOM: $meta bytes for metadata, less than $want, and deleting snapshots does not help. From now on none is deleted, and NO NEW SNAPSHOTS are made meanwhile: chats and code have only the nightly copy (home-copy). Look at the room, then remove $mark" >&2
    [ -e "$mark" ] || date -u -d "@$now" "+%F %H:%M UTC" >"$mark"
    exit 1
  fi
  if [ "$gone" = 0 ]; then
    { date -u -d "@$now" "+%F %H:%M UTC" >"$mark" && sync "$mark" && sync "$dir"; } ||
      { echo "NO ROOM: $meta bytes for metadata, and $mark cannot be written. So nothing is deleted, and NO NEW SNAPSHOTS are made: chats and code have only the nightly copy (home-copy)" >&2; exit 1; }
  fi
  drop "$old" "only $meta bytes of room for metadata"
  btrfs subvolume sync "$dir"
  gone=$((gone + 1))
done

[ "$gone" = 0 ] || rm -f "$mark"

# 3. New ones, where the last is old enough. A minute less, since the timer does not hit the second.
bad=0
for line in "${lines[@]}"; do
  read -r name path every _ <<<"$line"
  [ -d "$path" ] || { echo "NO SNAPSHOT of $name: $path is not there" >&2; bad=1; continue; }
  last=$(of "$name" | tail -n 1)
  [ -z "$last" ] || [ $((now - $(at "$last"))) -ge $((every * 60 - 60)) ] || continue
  btrfs subvolume snapshot -r "$path" "$dir/$name.$(date -u -d "@$now" +%Y%m%dT%H%M)" || bad=1
done

# 4. The reserve in no chunk: only said.
left=${now_room#* }
[ "$left" -ge "$free" ] || { echo "LITTLE IN NO CHUNK: $left bytes, less than $free. Snapshots do not give that back; a person has to look (btrfs filesystem usage $dir)" >&2; bad=1; }
exit "$bad"
