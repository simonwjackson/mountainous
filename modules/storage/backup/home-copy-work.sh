# Every 15 minutes: what is in no commit yet in the work copies of the chats (home-copy.nix, `work`), into the store of home-copy, tag `work`.
# The nightly copy has them too, but only once a day, and they are in no snapshot. Wants restic-home, WORK (the folder with
# CHAT/COPY below it), NAME (this host), LIMIT (bytes: a bigger file waits for the night and is named) and AS (runs a command as the owner).
# Git lists as the owner, never as root: a repository can name programs that git then starts.
exec 9>"${LOCK:-/run/lock/home-copy.lock}"
flock --exclusive --nonblock 9 || { echo "the nightly copy runs: not now"; exit 0; }
list=$(mktemp); trap 'rm -f "$list"' EXIT
cd "$WORK" || exit 1
big=0
add() { # DIR: names from stdin, NUL between them, as files of DIR
  local f size
  while IFS= read -r -d '' f; do
    [ -f "$1/$f" ] && [ ! -L "$1/$f" ] || [ -L "$1/$f" ] || continue
    size=$(stat -c %s -- "$1/$f")
    if [ "$size" -gt "$LIMIT" ]; then big=$((big + 1)); [ "$big" -gt 20 ] || echo "only at night, $size bytes: $1/$f"; continue; fi
    printf '%s\0' "$PWD/$1/$f" >>"$list"
  done
}
for one in */*; do
  if [ -e "$one/.git" ]; then
    # Changed or new, and not ignored. A repository that git cannot read is no reason to lose the others.
    $AS git -c core.fsmonitor=false -c core.hooksPath=/dev/null --no-optional-locks -C "$PWD/$one" ls-files -z --modified --others --exclude-standard --deduplicate 2>/dev/null | add "$one" ||
      { echo "NOT LISTED: $one" >&2; bad=1; }
  elif [ -d "$one" ]; then
    # A folder without git: all of it, without what is made again.
    find "$one" \( -name node_modules -o -name target -o -name .venv -o -name .direnv \) -prune -o \( -type f -o -type l \) -printf '%P\0' | add "$one"
  fi
done
[ -s "$list" ] || { echo "nothing uncommitted"; exit "${bad:-0}"; }
echo "$(tr -cd '\0' <"$list" | wc -c) files in no commit"
restic-home backup --files-from-raw "$list" --host "$NAME" --group-by host,tags --ignore-inode --tag work --quiet
exit "${bad:-0}"
