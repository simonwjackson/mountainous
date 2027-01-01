# One copy of areas (areas.nix) to another machine: areas-copy often|night < lines "NAME PATH NEEDED...".
# Each area gets a read-only snapshot for the time of the copy, so a database and its log belong together, and is laid at the same place
# each time. All or nothing: an area that is not mounted, is empty, or lacks a file that it NEEDS ends it with 5, before anything is
# sent. So half a store never counts as a good copy, and the alarm of the store goes on.
# CACHE, CACHE_MINUTES: after a good copy, what is older goes from restic's cache there.
# often: a run that fails is tried again by the next one, and is an error only when the last good copy is older than LATE seconds.
# Wants SNAPSHOTS, STATE (outlives a restart), HOST (this one), LATE, and restic-areas-MODE. TAG: another one than MODE, for a trial with
# made-up data, so that nobody takes it for a real copy.
mode=$1; restic=restic-areas-$mode; for=$SNAPSHOTS/.for-the-$mode; tree=${TREE:-/run/areas-$mode}
good=$STATE/$mode.good; mkdir -p "$STATE" "$tree" "$for"; chmod 0700 "$for" "$tree"
mapfile -t lines
drop() { # The snapshots of this copy, and what a copy that was killed has left. Never anything else.
  local one name; cd /
  for one in "${lines[@]}"; do name=${one%% *}; ! mountpoint -q "$tree/$name" || umount "$tree/$name"; done
  for one in "$for"/*; do [ ! -d "$one" ] || btrfs -q subvolume delete "$one"; done
}
trap drop EXIT; drop
taken=$(date -u '+%F %T')
for one in "${lines[@]}"; do
  read -r name path needed <<<"$one"
  mountpoint -q "$path" || { echo "NOT COPIED: $path is not mounted, so nothing was copied" >&2; exit 5; }
  [ -n "$(ls -A "$path")" ] || { echo "NOT COPIED: $path is empty, so nothing was copied" >&2; exit 5; }
  for file in $needed; do
    [ -s "$path/$file" ] || [ "$file" = .chat-store ] && [ -e "$path/$file" ] || {
      echo "NOT COPIED: $path has no $file, so there are no chats here yet, or not all of them." >&2
      echo "Never make .chat-store by hand to quiet this: it starts the server here, beside the one that has the chats now. Only the move makes it (packaging/fuji in forgerie-rs)." >&2
      exit 5
    }
  done
  btrfs -q subvolume snapshot -r "$path" "$for/$name"; mkdir -p "$tree/$name"; mount --bind "$for/$name" "$tree/$name"
done
cd "$tree"
# .ssh/id_ed25519 is the name of Simon's key that opens the secrets of mountainous. It has no place on this machine; when it comes here by
# mistake (2026-12-28, with the settings from zao), it is at least in no copy. The host's own key has another place.
# node_modules and Rust's build folders are made again. Not target/ whole: worktrees have lain in it.
whole=0
# A run that was killed leaves its lock, and the check at night needs the store for itself. Only dead locks go.
[ "$mode" != night ] || "$restic" unlock || echo "STALE LOCKS could not be looked for, see above; the copy goes on" >&2
"$restic" backup . --host "$HOST" --group-by host,tags --time "$taken" --ignore-inode --exclude-caches --tag "${TAG:-$mode}" --quiet \
  --exclude '.ssh/id_ed25519' --exclude node_modules --exclude 'target/debug' --exclude 'target/release' || whole=$?
if [ "$whole" = 0 ]; then
  date -u -d "$taken" +%s >"$good.new"; mv "$good.new" "$good"
elif [ "$mode" = often ] && last=$(cat "$good" 2>/dev/null) && [ $(($(date -u +%s) - last)) -lt "$LATE" ]; then
  echo "this copy failed ($whole); the last good one is $(($(date -u +%s) - last)) s old, the next run tries again" >&2; exit 0
else
  echo "NO GOOD COPY ($whole). 3: some files could not be read, the version is there but not whole" >&2; exit "$whole"
fi
# restic's cache keeps the folder lists of every version that the store has, and the next copy needs only those of the last one: 0.11 of
# 13.7 GB (2027-01-01). `restic cache --cleanup` takes only the cache of a store that nobody used for 30 days. A file that is missing in
# the cache comes from the store again. Only data/: without index/ each copy would fetch the whole index.
if [ -n "${CACHE_MINUTES:-}" ] && [ -d "${CACHE:?}" ]; then
  find "$CACHE" -mindepth 4 -type f -path "$CACHE/*/data/*" -mmin "+$CACHE_MINUTES" -delete ||
    echo "the old part of the cache could not be taken away; the copy is good" >&2
fi
[ "$mode" = night ] || exit 0
cd /
# By number, not by chance: after a hundred nights every part of the store was read once.
last=$(cat "$STATE/part" 2>/dev/null || true); part=$((${last:-0} % 100 + 1))
"$restic" check --read-data-subset="$part/100" --quiet || { echo "THE STORE IS NOT SOUND, or it could not be read: part $part of 100" >&2; exit 4; }
echo "$part" >"$STATE/part"
