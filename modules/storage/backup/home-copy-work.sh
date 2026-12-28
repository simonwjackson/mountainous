# Every 15 minutes: what is in no commit yet in the work copies of the chats (home-copy.nix, `work`), into a store of its own beside the
# nightly one: so neither waits for the other, a stopped night is not hidden by these versions, and no night takes one of them as its parent.
# The nightly copy has the same files, but only once a day, and they are in no snapshot. Wants restic-work, WORK (the folder with CHAT/COPY
# below it), NAME (this host), LIMIT (bytes: a bigger file waits for the night), AS (runs a command as the owner) and STAMP (a folder).
# Git lists as the owner, never as root: a repository can name programs that git then starts.
# Everything that is skipped is named. Ends with 1 when a repository could not be read: the version is there, without it.
set -o pipefail
list=$(mktemp); err=$(mktemp); trap 'rm -f "$list" "$err"' EXIT
cd "$WORK" || exit 1
WORK=$PWD
# One file is always in it, so that a version comes even when all is committed: the store alarms when none comes.
mkdir -p "$STAMP"; date -u +%FT%TZ >"$STAMP/looked"; printf '%s\0' "$STAMP/looked" >"$list"
files=0 bad=0
add() { # FOLDER: names from standard input, NUL between them, as files of FOLDER
  local f size
  while IFS= read -r -d '' f; do
    f=$1/$f
    if [ -L "$f" ]; then :; elif [ -f "$f" ]; then
      size=$(stat -c %s -- "$f")
      [ "$size" -le "$LIMIT" ] || { echo "ONLY AT NIGHT, $size bytes: $f"; continue; }
    elif [ ! -e "$f" ] || [ -d "$f" ]; then continue # deleted, or a repository inside this one, which has its own turn
    else echo "SKIPPED, no file: $f"; continue; fi
    printf '%s\0' "$f" >>"$list"; files=$((files + 1))
  done
}
made=(-name node_modules -o -name target -o -name .venv -o -name .direnv -o -name .git)
G=(git -c core.fsmonitor=false -c core.hooksPath=/dev/null --no-optional-locks)
# Every repository, however deep: worktrees and clones inside a work copy too, also where the outer one ignores them.
repos=0
while IFS= read -r -d '' one; do
  one=${one%/.git}; repos=$((repos + 1))
  # Changed or new and not ignored; and what is only staged: ls-files does not name a file that is the same as in the index.
  if { $AS "${G[@]}" -C "$one" ls-files -z --modified --others --exclude-standard && $AS "${G[@]}" -C "$one" diff --cached --name-only -z --no-renames --no-ext-diff; } 2>"$err" | sort -zu >"$list.one"; then
    # `diff` names from the top of the repository, and that is this folder.
    add "$one" <"$list.one"
  else echo "NOT COPIED, git cannot read it: $one: $(head -n 1 "$err")" >&2; bad=1; fi
done < <(find "$WORK" \( -name node_modules -o -name target -o -name .venv -o -name .direnv \) -prune -o -name .git -print0 -prune)
rm -f "$list.one"
# What lies in no repository: files beside the work copies, and folders without git.
while IFS= read -r -d '' f; do printf '%s\0' "${f#"$WORK"/}"; done \
  < <(find "$WORK" -type d \( "${made[@]}" -o -exec test -e '{}/.git' ';' \) -prune -o \( -type f -o -type l \) -print0) >"$list.rest"
add "$WORK" <"$list.rest"; rm -f "$list.rest"
echo "$files files in no commit, $repos repositories"
restic-work backup --files-from-raw "$list" --host "$NAME" --group-by host,tags --ignore-inode --tag work --quiet
exit "$bad"
