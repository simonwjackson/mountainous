# Snapshots of the subvolumes that are mounted below /home, each with its own rhythm; and room on the disk before any snapshot.
# usage: home-snapshots-inner DIR MIN_UNASSIGNED_BYTES < lines "NAME PATH EVERY_MINUTES ALL_HOURS HOURLY_HOURS"
# Of each NAME: all of the last ALL_HOURS stay, then the first of every hour up to HOURLY_HOURS, and always the 4 newest.
# With less unassigned on the disk than wanted, the oldest snapshots of every name go, /home's too, down to 4 of each; when that does not
# help, no new one is made and this ends with 1, so that the failed unit is an alarm. It never starts a balance: on fuji one broke off on
# 2026-12-27 and left the disk read-only.
dir=$1 want=$2 keep=4
now=${NOW:-$(date -u +%s)}
mapfile -t lines
unassigned() { btrfs filesystem usage -b "$dir" | awk '/Device unallocated/ { print $3; exit }'; }
of() { find "$dir" -mindepth 1 -maxdepth 1 -type d -name "$1.[0-9]*" -printf '%f\n' | sort; }
at() { # the second that a name stands for: chats.20261228T0045, also with btrbk's _1 at the end
  local t=${1##*.}; t=${t%%_*}; date -u -d "${t:0:8} ${t:9:2}:${t:11:2}" +%s
}
drop() { echo "deleting $1: $2"; btrfs subvolume delete --commit-after "$dir/$1"; }

names=(home); for line in "${lines[@]}"; do read -r name _ <<<"$line"; names+=("$name"); done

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

# 2. Room. The oldest of all names goes first.
while free=$(unassigned); [ "$free" -lt "$want" ]; do
  old=
  for name in "${names[@]}"; do
    mapfile -t these < <(of "$name"); [ "${#these[@]}" -gt "$keep" ] || continue
    t=$(at "${these[0]}"); [ -n "$old" ] && [ "$t" -ge "$oldest" ] || { old=${these[0]}; oldest=$t; }
  done
  [ -n "$old" ] || { echo "NO ROOM: only $free bytes of the disk are unassigned, less than $want, and only $keep snapshots of each are left. No new snapshot is made" >&2; exit 1; }
  drop "$old" "only $free bytes unassigned"
  btrfs subvolume sync "$dir"
done

# 3. New ones, where the last is old enough. A minute less, since the timer does not hit the second.
for line in "${lines[@]}"; do
  read -r name path every _ <<<"$line"
  [ -d "$path" ] || { echo "NO SNAPSHOT of $name: $path is not there" >&2; bad=1; continue; }
  last=$(of "$name" | tail -n 1)
  [ -z "$last" ] || [ $((now - $(at "$last"))) -ge $((every * 60 - 60)) ] || continue
  btrfs subvolume snapshot -r "$path" "$dir/$name.$(date -u -d "@$now" +%Y%m%dT%H%M)" || bad=1
done
exit "${bad:-0}"
