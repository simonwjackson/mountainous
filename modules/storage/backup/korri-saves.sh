# korri-saves snapshot | copy. See korri-saves.nix.
# SOURCES: lines "NAME SUBVOLUME". A set of snapshots is a folder with one for each NAME, called by its time in UTC. While
# it is made it is called .new, so a set with a usual name is whole.
sets() { find "$SNAPSHOTS" -mindepth 1 -maxdepth 1 -type d -name '[0-9]*' -printf '%f\n' | sort; }
drop() { # a set, whole or not
  local one
  for one in "$1"/*; do [ ! -d "$one" ] || bcachefs subvolume delete "$one"; done
  rmdir "$1"
}

case ${1:-} in
snapshot)
  exec 9>"$SNAPSHOTS/.lock"; flock 9
  [ ! -d "$SNAPSHOTS/.new" ] || drop "$SNAPSHOTS/.new"
  # All or nothing: a set without the saves must not push out one that has them.
  while read -r name path; do
    mountpoint -q "$path" || { echo "NO SNAPSHOT: $path is not mounted" >&2; exit 5; }
  done <<<"$SOURCES"
  mkdir "$SNAPSHOTS/.new"
  while read -r name path; do bcachefs subvolume snapshot -r "$path" "$SNAPSHOTS/.new/$name"; done <<<"$SOURCES"
  # Two in one second would be one name.
  while set=$SNAPSHOTS/$(date -u +%Y%m%dT%H%M%S); [ -e "$set" ]; do sleep 0.2; done
  mv -T "$SNAPSHOTS/.new" "$set"
  mapfile -t have < <(sets)
  for ((i = 0; i < ${#have[@]} - KEEP; i++)); do drop "$SNAPSHOTS/${have[$i]}"; done
  ;;
copy)
  # Held until the end, so that no set goes while it is read.
  exec 9>"$SNAPSHOTS/.lock"; flock --shared 9
  newest=$(sets | tail -n 1)
  [ -n "$newest" ] || { echo "no snapshot to copy" >&2; exit 1; }
  while read -r name _; do
    [ -n "$(ls -A "$SNAPSHOTS/$newest/$name")" ] || { echo "NOT COPIED: $name is empty, so nothing was copied" >&2; exit 5; }
  done <<<"$SOURCES"
  restic-korri cat config >/dev/null || {
    echo "NO STORE, or no way to it: nothing was copied. It is made once, by hand: restic-korri init (docs/operations/zao.md)" >&2
    exit 1
  }
  # A pattern that begins with / is meant from the top of the set.
  not=()
  while read -r one; do
    case $one in "") ;; /*) not+=(--exclude "$SNAPSHOTS/$newest$one") ;; *) not+=(--exclude "$one") ;; esac
  done <<<"$EXCLUDE"
  # `.`: the same paths each time, so that restic finds what it has already.
  cd "$SNAPSHOTS/$newest"
  restic-korri backup . --host "$MACHINE" --group-by host,tags --tag korri --ignore-inode --exclude-caches \
    --time "$(date -u -d "${newest:0:8} ${newest:9:2}:${newest:11:2}:${newest:13:2}" '+%F %T')" --quiet "${not[@]}"
  ;;
*) echo "usage: korri-saves snapshot | copy" >&2; exit 64 ;;
esac
