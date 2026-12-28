# One night of home-copy (home-copy.nix): copy the newest snapshot, then read a hundredth of the store back.
# INNER: folders below /home, one a line, that are subvolumes of their own; no snapshot of /home holds them. Each gets a snapshot for the
# time of the copy, laid at its place over the newest one of /home (in a mount namespace of this unit). Ends with 5 when one is not there
# or empty: a copy without the chats must not look like a good night.
# A subvolume inside /home that nothing mounts is an empty folder in a snapshot, and no tool says so (on 2026-12-28 570 MB of /home/simon
# had never been in any copy). MADE_AGAIN: names (node_modules) or paths below /home, one a line, that are no loss. Every other one is
# named, and the night ends with 6: the version is there, without those.
# Wants restic-home, SNAPSHOTS, STATE (a folder that outlives a restart of the machine) and NAME (this host).
# Ends with 3 when some files could not be read: the version is there, but not whole. Ends with 4 when the version is there and reading
# back found something wrong. A second try from the same snapshot would only add another version of that night. So systemd does not try
# again (RestartPreventExitStatus), the unit stays failed, and the alarm for failed services says so.
newest=$(find "$SNAPSHOTS" -mindepth 1 -maxdepth 1 -name 'home.*' | sort | tail -n 1)
[ -n "$newest" ] || { echo "no snapshot to copy" >&2; exit 1; }
# Never `init` here: when the store is lost, a new empty one would look like a good night, and all old versions were gone unseen.
restic-home cat config >/dev/null || {
  echo "NO STORE, or no way to it: nothing was copied. It was made once, by hand; see docs/operations/home-copy.md" >&2
  exit 1
}
restic-home unlock
# `.`: the same paths each day, so only what changed is read again.
tree=$newest
if [ -n "${INNER:-}" ]; then
  tree=${TREE:-/run/home-copy/tree} for=$SNAPSHOTS/.for-the-copy
  drop() { # The snapshots of this copy, and what a copy that was killed has left. Never anything else.
    cd /
    while read -r one; do ! mountpoint -q "$tree/${one#/home/}" || umount "$tree/${one#/home/}"; done < <(sort -r <<<"$INNER")
    ! mountpoint -q "$tree" || umount "$tree"
    for one in "$for"/*; do [ ! -d "$one" ] || btrfs subvolume delete "$one"; done
  }
  trap drop EXIT
  mkdir -p "$tree" "$for"; chmod 0700 "$for"; drop
  mount --bind "$newest" "$tree"
  # An outer one before those inside it: sorted.
  n=0
  while read -r one; do
    n=$((n + 1))
    { [ -d "$tree/${one#/home/}" ] && btrfs subvolume snapshot -r "$one" "$for/$n" && mount --bind "$for/$n" "$tree/${one#/home/}"; } ||
      { echo "NOT COPIED: $one is not at its place, so nothing was copied" >&2; exit 5; }
    [ -n "$(ls -A "$tree/${one#/home/}")" ] || { echo "NOT COPIED: $one is empty, so nothing was copied" >&2; exit 5; }
  done < <(sort <<<"$INNER")
fi
cd "$tree" || exit 1
# Btrfs gives such a folder the inode 2; nothing else in a snapshot has it.
# --exclude-caches leaves out a folder with a CACHEDIR.TAG, without a word: each is named here, so that one can look.
missed=0 known=0
while IFS= read -r -d '' one; do
  case $one in cache\ *) one=${one#cache ./}; echo "left out, it says that it is a cache: /home/$one"; continue ;; esac
  one=${one#sub ./}
  if grep -qxF -e "$one" -e "${one##*/}" <<<"${MADE_AGAIN:-}"; then known=$((known + 1)); continue; fi
  missed=$((missed + 1)); echo "NOT IN THE COPY: /home/$one is a subvolume of its own" >&2
done < <(find . -type d -inum "${SKIPPED_INODE:-2}" -printf 'sub %p\0' -o -type f -name CACHEDIR.TAG -printf 'cache %h\0')
[ "$known" = 0 ] || echo "$known subvolumes are left out; they are made again"
whole=0
restic-home backup . --host "$NAME" --group-by host,tags --ignore-inode --exclude-caches --tag home --quiet || whole=$?
[ "$whole" = 0 ] || [ "$whole" = 3 ] || exit "$whole"
cd /
# By number, not by chance: after a hundred nights every part was read once. A night that failed reads the same part again.
mkdir -p "$STATE"
last=$(cat "$STATE/part" 2>/dev/null || true)
part=$((${last:-0} % 100 + 1))
checked=0
restic-home check --read-data-subset="$part/100" --quiet || checked=$?
[ "$checked" != 0 ] || echo "$part" >"$STATE/part"
[ "$whole" = 0 ] || echo "NOT WHOLE: some files of $newest could not be read; their names stand above" >&2
[ "$checked" = 0 ] || {
  echo "THE STORE IS NOT SOUND, or it could not be read: part $part of 100. Tonight's version was written before that" >&2
  exit 4
}
[ "$whole" = 0 ] || exit "$whole"
[ "$missed" = 0 ] || {
  echo "$missed subvolumes of /home are in no copy, see above: name them in home-copy.inner, or in home-copy.madeAgain" >&2
  exit 6
}
