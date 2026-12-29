# Every 15 minutes: what is in no commit yet in the work copies of the chats (home-copy.nix, `work`), into a store of its own beside the
# nightly one: so neither waits for the other, a stopped night is not hidden by these versions, and no night takes one of them as its parent.
# The nightly copy has the same files, but only once a day, and they are in no snapshot. Wants restic-work, WORK (the folder with CHAT/COPY
# below it), NAME (this host), LIMIT (bytes: a bigger file waits for the night), AS (runs a command as the owner) and STAMP (a folder).
# Git lists as the owner, never as root: a repository can name programs that git then starts.
# What is skipped is named, except what git ignores: that is in the nightly copy only. Ends with 1 when a repository could not be read: the version is there, without it.
set -o pipefail
list=$(mktemp); err=$(mktemp); trap 'rm -f "$list" "$err" "$list".{seen,git,all,lost,one,rest}' EXIT
cd "$WORK" || exit 1
WORK=$PWD
# One file is always in it, so that a version comes even when all is committed: the store alarms when none comes.
mkdir -p "$STAMP"; date -u +%FT%TZ >"$STAMP/looked"; printf '%s\0' "$STAMP/looked" >"$list"
files=0 bad=0 deleted=0
# What a run that was killed has left locked. Only stale locks, never all: the store allows it, though it is append-only.
# When that fails the copy is still tried: a lock of another run does not keep a backup from working.
restic-work unlock || { echo "STALE LOCKS could not be looked for, see above; the copy goes on" >&2; bad=1; }
# find ends with 1 when single files are gone or cannot be read; those are told apart below. More than that: it was killed or never ran.
# Somebody works here: a folder that was found and is deleted by now is no loss, and not damaged either (5 runs on fuji, 2026-12-29).
away() { [ ! -e "$1" ] && [ ! -L "$1" ] && echo "gone before the copy: $1"; }
whole() { [ "$1" -le 1 ] || { echo "NOT WHOLE, find ended with $1: $2" >&2; bad=1; }; }
add() { # FOLDER: names from standard input, NUL between them, as files of FOLDER
  # One find looks at all of them. A process for each file took most of 14 minutes on fuji (2026-12-28).
  local f kind size line code=0
  (cd "$1" || exit 2; LC_ALL=C find -files0-from - -maxdepth 0 -printf '%y %s %p\0' 2>"$list.lost") >"$list.seen" || code=$?
  [ "$code" -le 1 ] || away "$1" || whole "$code" "$1"
  # Cut by hand: read would take the spaces at the ends of a name away, and restic would then call it gone.
  while IFS= read -r -d '' line; do
    kind=${line%% *}; line=${line#* }; size=${line%% *}; f=${line#* }
    case $kind in
    f) [ "$size" -le "$LIMIT" ] || { echo "ONLY AT NIGHT, $size bytes: $1/$f"; continue; } ;;
    l) ;;
    d) continue ;; # a repository inside this one, which has its own turn
    *) echo "SKIPPED, no file: $1/$f"; continue ;;
    esac
    printf '%s\0' "$1/$f" >>"$list"; files=$((files + 1))
  done <"$list.seen"
  # Somebody works here: what is gone since the look a moment ago, or was deleted, is no loss. Any other refusal is.
  while IFS= read -r line; do
    case $line in *': No such file or directory' | *': Not a directory') deleted=$((deleted + 1)); [ "$deleted" -gt 5 ] || echo "gone before the copy, in $1: $line" ;; *) echo "NOT COPIED, cannot be looked at, in $1: $line" >&2; bad=1 ;; esac
  done <"$list.lost"
  rm -f "$list.lost"
}
made=(-name node_modules -o -name target -o -name .venv -o -name .direnv)
# trustctime and checkStat: git compares only time and size of a file with what it remembers. Else, after the work copies came from another
# machine, every inode is new, and git reads each file of each repository whole, at every run, since nothing here may write its index
# (2026-12-28 on fuji; tried: 400 of 400 files read, with these two none). The price: a file that kept its size and its time, to the
# second, is only in the nightly copy, also when a tool sets an old or a fixed time.
G=(git -c core.fsmonitor=false -c core.hooksPath=/dev/null -c core.trustctime=false -c core.checkStat=minimal --no-optional-locks)
# A hidden folder beside the chats' (.aside, what a move put aside) is nobody's work copy: only at night.
# Every repository, however deep: worktrees and clones inside a work copy too, also where the outer one ignores them, and also below
# target/ or node_modules/ (8d35: five worktrees lay there). A full search took 3 s for 600 repositories on fuji.
repos=0 code=0
lost=()
find "$WORK" -mindepth 1 -path "$WORK/.*" -prune -o -name .git -print0 -prune >"$list.git" || code=$?
whole "$code" "$WORK"
while IFS= read -r -d '' one; do
  one=${one%/.git}
  # A worktree whose repository is gone (9 of 600 on fuji, 8d35): git can say nothing about it, now or ever, and its files are still
  # somebody's. So it is copied like a folder without git, below. Only this one case: a repository that is there and broken is an alarm.
  if [ -f "$one/.git" ] && IFS= read -r at <"$one/.git" && [ "${at#gitdir: }" != "$at" ]; then
    at=${at#gitdir: }; case $at in /*) ;; *) at=$one/$at ;; esac
    if [ ! -e "$at" ]; then echo "ITS REPOSITORY IS GONE, copied like a folder without git: $one"; lost+=("$one"); continue; fi
  fi
  repos=$((repos + 1))
  # With a damaged .git git goes up and answers for the repository around it, which may ignore this folder: then all here was skipped
  # without a word. So first: does git take this folder for the top of a repository?
  top=$($AS "${G[@]}" -C "$one" rev-parse --show-toplevel 2>"$err") || top=
  if [ -z "$top" ] || [ "$(realpath -- "$top")" != "$(realpath -- "$one")" ]; then
    if away "$one"; then continue; fi
    echo "NOT COPIED, its .git is damaged: $one: ${top:+git answers for $top}$([ -n "$top" ] || head -n 1 "$err")" >&2; bad=1; continue
  fi
  # Changed or new and not ignored; and what is only staged: ls-files does not name a file that is the same as in the index.
  if { $AS "${G[@]}" -C "$one" ls-files -z --modified --others --exclude-standard && $AS "${G[@]}" -C "$one" diff --cached --name-only -z --no-renames --no-ext-diff; } 2>"$err" | sort -zu >"$list.one"; then
    # `diff` names from the top of the repository, and that is this folder.
    add "$one" <"$list.one"
  elif away "$one"; then continue
  else echo "NOT COPIED, git cannot read it: $one: $(head -n 1 "$err")" >&2; bad=1; fi
  # A last commit that cannot be read: git then takes every file for new, or stops. A new repository has none yet, and that is no fault:
  # its branch is named in HEAD, and no file and no packed ref says where it stands.
  if ! $AS "${G[@]}" -C "$one" cat-file -e 'HEAD^{commit}' 2>/dev/null; then
    ref=$($AS "${G[@]}" -C "$one" symbolic-ref -q HEAD) || ref=
    if [ -z "$ref" ] || [ -e "$(cd "$one" && $AS "${G[@]}" rev-parse --path-format=absolute --git-path "$ref")" ] || $AS "${G[@]}" -C "$one" show-ref --verify -q "$ref"; then
      away "$one" || { echo "ITS LAST COMMIT CANNOT BE READ, look at it (git fsck): $one" >&2; bad=1; }
    fi
  fi
done <"$list.git"
rm -f "$list.one"
# What lies in no repository: files beside the work copies, folders without git, and the worktrees from above. There no git says what is
# made again; the names do, and a folder that says it is a cache.
plain() { # FOLDER
  local f code=0
  : >"$list.rest"
  find "$1" -mindepth 1 -type d -path "$WORK/.*" -printf 'h%p\0' -prune -o -type d -exec test -e '{}/.git' ';' -prune -o -type d \( "${made[@]}" -o -exec test -f '{}/CACHEDIR.TAG' ';' \) -printf 'd%p\0' -prune -o -type d -name .git -prune -o ! -type d -printf 'f%p\0' >"$list.all" || code=$?
  whole "$code" "$1"
  while IFS= read -r -d '' f; do
    case $f in d*) echo "LEFT OUT, made again: ${f#d}" ;; h*) echo "ONLY AT NIGHT, no chat's folder: ${f#h}" ;; *) printf '%s\0' "${f#"f$WORK"/}" >>"$list.rest" ;; esac
  done <"$list.all"
  add "$WORK" <"$list.rest"; rm -f "$list.rest"
}
plain "$WORK"
for one in "${lost[@]}"; do plain "$one"; done
echo "$files files in no commit, $repos repositories; $deleted names that git or the look has, and that are deleted or gone by now"
# 3: the version is there, but not all of it could be read. That is good only when each complaint is about a file of the list, or a folder
# of one, that is gone by now: somebody works there. A file that was away for a moment and is back (a program wrote it anew) is in no
# version yet, so the copy is made once more. Any other complaint, or none at all, is an alarm.
for try in 1 2; do
  rc=0
  restic-work backup --files-from-raw "$list" --host "$NAME" --group-by host,tags --ignore-inode --tag work --quiet 2>"$err" || rc=$?
  cat "$err" >&2
  [ "$rc" = 3 ] || break
  gone=0 back=0 other=0
  while IFS= read -r line; do
    # rclone on the other side says at every run that it has no configuration. Its NOTICE is no complaint; its ERROR is one.
    if [[ $line =~ ^(rclone:\ )?[0-9]{4}/[0-9]{2}/[0-9]{2}\ [0-9:]{8}\ NOTICE:\  ]]; then continue; fi
    case $line in
    '' | 'Warning: at least one source file could not be read') continue ;;
    *' does not exist, skipping') f=${line%' does not exist, skipping'} ;;
    'error: '*': no such file or directory') f=${line#'error: '}; f=${f#* }; f=${f%': no such file or directory'} ;;
    *) other=1; continue ;;
    esac
    # In the list, or a folder that something in the list lies in.
    if ! grep -qzxF -e "$f" "$list" && ! grep -qzF -e "$f/" "$list"; then other=1
    elif [ -e "$f" ] || [ -L "$f" ]; then back=$((back + 1)); echo "away for a moment, and back: $f"
    else gone=$((gone + 1)); echo "gone during the copy: $f"; fi
  done <"$err"
  [ "$other" = 0 ] && [ "$((gone + back))" != 0 ] || break
  [ "$back" != 0 ] || { rc=0; break; }
done
case $rc in
0) ;;
3) echo "NOT WHOLE: restic could not read all files, see above" >&2; exit 3 ;;
*) echo "NOTHING WAS COPIED: restic ended with $rc, see above. A store is made once, by hand: docs/operations/home-copy.md" >&2; exit "$rc" ;;
esac
exit "$bad"
