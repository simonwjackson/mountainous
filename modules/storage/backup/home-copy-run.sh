# One night of home-copy (home-copy.nix): copy the newest snapshot, then read a hundredth of the store back.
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
cd "$newest"
whole=0
restic-home backup . --host "$NAME" --group-by host --ignore-inode --exclude-caches --tag home --quiet || whole=$?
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
exit "$whole"
