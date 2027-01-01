# Every 15 minutes: what is in no commit yet in the work copies of the chats (home-copy.nix, `work`), into a store of its own beside the
# nightly one: so neither waits for the other, a stopped night is not hidden by these versions, and no night takes one of them as its parent.
# The nightly copy has the same files, but only once a day, and they are in no snapshot. Wants restic-work, WORK (the folder with CHAT/COPY
# below it), ALSO (more folders, one a line: only the repositories in them, for work that is edited outside WORK), NAME (this host),
# LIMIT (bytes: a bigger file waits for the night), AS (runs a command as the owner) and STAMP (a folder).
# Git lists as the owner, never as root: a repository can name programs that git then starts.
# What is skipped is named, except what git ignores: that is in the nightly copy only. A place that could not be read is named here and
# to the store, whose alarm names it when that lasts 3 hours; the run ends well then, for the rest is copied. It ends with 1 when the store
# could not be told, when a look was cut, or when nobody knows what is missing.
set -o pipefail
list=$(mktemp); err=$(mktemp); trap 'rm -f "$list" "$err" "$list".{seen,order,git,all,lost,one,rest,level,bad}' EXIT
cd "$WORK" || exit 1
WORK=$PWD
# One file is always in it, so that a version comes even when all is committed: the store alarms when none comes.
mkdir -p "$STAMP"; date -u +%FT%TZ >"$STAMP/looked"; printf '%s\0' "$STAMP/looked" >"$list"
bad=0 named='' deleted=0
: >"$list.bad"; flag() { named=1; printf '%s\n' "${1//$'\n'/?}" >>"$list.bad"; } # what this look could not read: the store hears of it at the end
# Count discovery as part of the look. Stop starting new work after six minutes.
late=; late() { [ "$SECONDS" -ge "${LATEST:-${LOOK:-360}}" ] && late=1; }
# What a run that was killed has left locked. Only stale locks, never all: the store allows it, though it is append-only.
# When that fails the copy is still tried: a lock of another run does not keep a backup from working.
restic-work unlock || { echo "STALE LOCKS could not be looked for, see above; the copy goes on" >&2; bad=1; }
# find ends with 1 when single files are gone or cannot be read; those are told apart below. More than that: it was killed or never ran.
# Somebody works here: a folder that was found and is deleted by now is no loss, and not damaged either (5 runs on fuji, 2026-12-29).
away() { [ ! -e "$1" ] && [ ! -L "$1" ] && echo "gone before the copy: $1"; }
whole() { [ "$1" -le 1 ] || { echo "NOT WHOLE, find ended with $1: $2" >&2; flag "$2"; bad=1; }; }
add() { # FOLDER: names from standard input, NUL between them, as files of FOLDER
  # One find looks at all of them. A process for each file took most of 14 minutes on fuji (2026-12-28).
  local f kind size line prefix=$1 code=0
  # Escape the folder for find's format, not the shell. Emit selected names in
  # batches rather than interpreting hundreds of thousands of records in Bash.
  prefix=${prefix//\\/\\\\}; prefix=${prefix//%/%%}
  (cd "$1" || exit 2; LC_ALL=C find -files0-from - -maxdepth 0 \
    \( -type l -o -type f ! -size "+${LIMIT}c" \) -printf "$prefix/%p\0" -o \
    ! -type d -fprintf "$list.seen" '%y %s %p\0' 2>"$list.lost") >>"$list" || code=$?
  [ "$code" -le 1 ] || away "$1" || whole "$code" "$1"
  if [ -f "$list.seen" ]; then
    while IFS= read -r -d '' line; do
      kind=${line%% *}; line=${line#* }; size=${line%% *}; f=${line#* }
      case $kind in
      f) echo "ONLY AT NIGHT, $size bytes: $1/$f" ;;
      *) echo "SKIPPED, no file: $1/$f" ;;
      esac
    done <"$list.seen"
  fi
  rm -f "$list.seen"
  # Somebody works here: what is gone since the look a moment ago, or was deleted, is no loss. Any other refusal is.
  while IFS= read -r line; do
    case $line in *': No such file or directory' | *': Not a directory') deleted=$((deleted + 1)); [ "$deleted" -gt 5 ] || echo "gone before the copy, in $1: $line" ;; *) echo "NOT COPIED, cannot be looked at, in $1: $line" >&2; flag "$1" ;; esac
  done <"$list.lost"
  rm -f "$list.lost"
}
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
while IFS= read -r one; do
  [ -n "$one" ] || continue
  if [ ! -d "$one" ]; then echo "NOT COPIED, is not there: $one" >&2; flag "$one"; continue; fi
  code=0; find "$(realpath -- "$one")" -name .git -print0 -prune >>"$list.git" || code=$?
  whole "$code" "$one"
done <<<"${ALSO:-}"
declare -A repo=() priority_owner=()
todo=()
while IFS= read -r -d '' one; do
  one=${one%/.git}; repo[$one]=1; at=
  # A worktree whose repository is gone (9 of 600 on fuji, 8d35): git can say nothing about it, now or ever, and its files are still
  # somebody's. So it is copied like a folder without git, below. Only this one case: a repository that is there and broken is an alarm.
  if [ -f "$one/.git" ] && IFS= read -r at <"$one/.git" && [ "${at#gitdir: }" != "$at" ]; then
    at=${at#gitdir: }; case $at in /*) ;; *) at=$one/$at ;; esac
    if [ ! -e "$at" ]; then echo "ITS REPOSITORY IS GONE, copied like a folder without git: $one"; lost+=("$one"); continue; fi
  fi
  todo+=("$one")
  priority_owner[$one]=$one
  if [ -d "$one/.git" ]; then at=$one/.git; fi
  if [ -n "$at" ]; then
    priority_owner[$at/index]=$one
    priority_owner[$at/HEAD]=$one
  fi
done <"$list.git"
look() { # REPOSITORY
  local one=$1 top ref line at
  repos=$((repos + 1))
  # With a damaged .git git goes up and answers for the repository around it, which may ignore this folder: then all here was skipped
  # without a word. So first: does git take this folder for the top of a repository?
  top=$($AS "${G[@]}" -C "$one" rev-parse --show-toplevel 2>"$err") || top=
  if [ "$top" != "$one" ] && { [ -z "$top" ] || [ "$(realpath -- "$top")" != "$(realpath -- "$one")" ]; }; then
    if away "$one"; then return 0; fi
    # Whole, and by its own word without files of its own (a clone made to read in): that is no damage. What lies beside it all the same is
    # somebody's (391b's clone made each run red, 2026-12-30).
    if [ "$($AS "${G[@]}" --git-dir="$one/.git" rev-parse --is-bare-repository 2>/dev/null)" = true ]; then
      echo "A BARE CLONE, what lies beside its .git is copied like a folder without git: $one"
      # With an index it was checked out once, and git only calls it bare: then a target or node_modules of it may be in git, and is left out here.
      [ ! -e "$one/.git/index" ] || { echo "NOT ALL COPIED, git calls it bare and it has files checked out (core.bare): $one" >&2; flag "$one"; }
      plain "$one"; return 0
    fi
    echo "NOT COPIED, its .git is damaged: $one: ${top:+git answers for $top}$([ -n "$top" ] || head -n 1 "$err")" >&2; flag "$one"; return 0
  fi
  # Changed or new and not ignored; and what is only staged: ls-files does not name a file that is the same as in the index.
  if { LC_ALL=C $AS "${G[@]}" -C "$one" ls-files -z --modified --others --exclude-standard && LC_ALL=C $AS "${G[@]}" -C "$one" diff --cached --name-only -z --no-renames --no-ext-diff; } 2>"$err" | sort -zu >"$list.one"; then
    # A folder that git may not open is only a warning to it, and it ends with 0 (391b, 2026-12-30). One that is gone by now is no loss.
    while IFS= read -r line; do
      case $line in
      *': No such file or directory' | *': Not a directory') ;;
      "warning: could not open directory '"* | "error: cannot lstat '"* | "warning: could not lstat '"*)
        at=${line#*\'}; at=${at%\'*}; at=$one/${at%/}; echo "NOT COPIED, git cannot look at it: $at: ${line##*: }" >&2; flag "$at" ;;
      esac
    done <"$err"
    # `diff` names from the top of the repository, and that is this folder.
    add "$one" <"$list.one"
  elif away "$one"; then return 0
  else echo "NOT COPIED, git cannot read it: $one: $(head -n 1 "$err")" >&2; flag "$one"; fi
  # An unborn branch may be a directory of child branches. Check HEAD's immediate target:
  # following a broken symbolic branch to its missing destination would hide the damage.
  if ! $AS "${G[@]}" -C "$one" cat-file -e 'HEAD^{commit}' 2>/dev/null; then
    local loose status=0
    ref=$($AS "${G[@]}" -C "$one" symbolic-ref --no-recurse -q HEAD) || ref=
    loose=$(cd "$one" && $AS "${G[@]}" rev-parse --git-path "$ref") || loose=
    case $loose in "" | /*) ;; *) loose=$one/$loose ;; esac
    # Only status 2 means absent. Git checks packed refs too. Never excuse a loose file or a symlink.
    $AS "${G[@]}" -C "$one" show-ref --exists "$ref" 2>/dev/null || status=$?
    if [ -z "$ref" ] || [ -z "$loose" ] || [ "$status" != 2 ] || [ -L "$loose" ] || { [ -e "$loose" ] && [ ! -d "$loose" ]; }; then
      away "$one" || { echo "ITS LAST COMMIT CANNOT BE READ, look at it (git fsck): $one" >&2; flag "$one"; }
    fi
  fi
}
# What lies in no repository: files beside the work copies, folders without git, and the worktrees from above. There no git says what is
# made again; the names do, and a folder that says it is a cache.
plain() { # FOLDER
  # One find for each level, not two processes for each folder: those took 8 of 13 minutes on fuji (2026-12-29).
  local f kind code level=("$1") next
  : >"$list.rest"
  while [ "${#level[@]}" -gt 0 ]; do
    if late; then cut=1; break; fi
    code=0; printf '%s\0' "${level[@]}" >"$list.level"
    LC_ALL=C find -files0-from "$list.level" -mindepth 1 -maxdepth 1 -printf '%y%p\0' >"$list.all" 2>"$err" || code=$?
    # A folder that is deleted between two levels is work going on. Any other refusal is not.
    while IFS= read -r f; do case $f in *': No such file or directory') ;; *) echo "NOT COPIED, cannot be looked at: $f" >&2; flag "$1" ;; esac; done <"$err"
    whole "$code" "$1"
    # A folder that says that it is a cache: all in it is made again.
    local -A cache=()
    while IFS= read -r -d '' f; do case $f in f*/CACHEDIR.TAG) f=${f#f}; f=${f%/*}; [ "$f" = "$1" ] || { cache[$f]=1; echo "LEFT OUT, made again: $f"; } ;; esac; done <"$list.all"
    next=()
    exec 4>>"$list.rest"
    while IFS= read -r -d '' f; do
      kind=${f:0:1}; f=${f:1}
      if [ "${#cache[@]}" -gt 0 ] && [ -n "${cache[${f%/*}]:-}" ]; then continue; fi
      if [ "$kind" != d ]; then printf '%s\0' "${f#"$1"/}" >&4; continue; fi
      case $f in
      "$WORK"/.*) echo "ONLY AT NIGHT, no chat's folder: $f" ;;
      */node_modules | */target | */.venv | */.direnv) [ -n "${repo[$f]:-}" ] || echo "LEFT OUT, made again: $f" ;;
      */.git) ;;
      *) [ -n "${repo[$f]:-}" ] || next+=("$f") ;;
      esac
    done <"$list.all"
    exec 4>&-
    level=("${next[@]}")
  done
  add "$1" <"$list.rest"; rm -f "$list.rest" "$list.level"
}
# Checkout, index and HEAD mtimes are hints, not proof of unchanged files.
# Keep each timestamp separately: touching an index must count even if HEAD is newer.
declare -A observed=() checked=() ordered=() changed=() queued=()
recent=() backlog=()
if [ "${#todo[@]}" -gt 0 ]; then
  (stat --printf='%Y\t%y\t%n\0' -- "${!priority_owner[@]}" 2>/dev/null || :) | LC_ALL=C sort -z -k1,1nr >"$list.order"
  while IFS= read -r -d '' line; do
    token=${line#*$'\t'}; path=${token#*$'\t'}; one=${priority_owner[$path]}
    observed[$one]+="${token%%$'\t'*}:$path "
    [ -z "${ordered[$one]:-}" ] || continue
    recent+=("$one"); ordered[$one]=1
  done <"$list.order"
  for one in "${todo[@]}"; do [ -n "${ordered[$one]:-}" ] || recent+=("$one"); done
fi
if [ -f "$STAMP/checked" ]; then
  while IFS= read -r -d '' one && IFS= read -r -d '' token; do checked[$one]=$token; done <"$STAMP/checked"
fi
if [ -f "$STAMP/queue" ]; then
  while IFS= read -r -d '' one; do queued[$one]=1; backlog+=("$one"); done <"$STAMP/queue"
fi
todo=()
for one in "${recent[@]}"; do
  if [ "${observed[$one]:-}" != "${checked[$one]:-}" ]; then todo+=("$one"); changed[$one]=1; fi
done
recent+=("plain $WORK")
for one in "${lost[@]}"; do recent+=("plain $one"); done
declare -A present=()
for one in "${recent[@]}"; do present[$one]=1; done
for one in "${backlog[@]}"; do
  if [ -z "${changed[$one]:-}" ] && [ -n "${present[$one]:-}" ]; then todo+=("$one"); fi
done
for one in "${recent[@]}"; do
  if [ -z "${changed[$one]:-}${queued[$one]:-}" ]; then todo+=("$one"); fi
done
# `during` names the place that was being looked at when the last run was cut or killed, `queue` the paths it did not come to. When two looks
# in a row end in the same place, it is left out for a day, by name: else no run would ever come past it.
read_() { REPLY=; [ ! -s "$1" ] || IFS= read -r -d '' REPLY <"$1" || true; }
read_ "$STAMP/during"; at=$REPLY; read_ "$STAMP/stuck"
if [ -z "$at" ]; then rm -f "$STAMP/stuck"
elif [ "$at" = "$REPLY" ]; then printf '%(%s)T %s\0' -1 "$at" >>"$STAMP/skip"; rm -f "$STAMP/stuck"
else printf %s "$at" >"$STAMP/stuck"; fi
declare -A skip=()
printf -v day '%(%s)T' -1; day=$((day - 86400))
if [ -e "$STAMP/skip" ]; then
  while IFS= read -r -d '' one; do [ "${one%% *}" -le "$day" ] || skip[${one#* }]=${one%% *}; done <"$STAMP/skip"
  : >"$STAMP/skip"; for one in "${!skip[@]}"; do printf '%s %s\0' "${skip[$one]}" "$one" >>"$STAMP/skip"; done
fi
cut='' skipped=''
declare -A reached=()
for one in "${todo[@]}"; do
  if late; then : >"$STAMP/during"; break; fi
  if [ -n "${skip[$one]:-}" ]; then echo "LEFT OUT FOR A DAY, two looks in a row were cut here: ${one#plain }" >&2; flag "${one#plain }"; skipped=1; continue; fi
  printf %s "$one" >"$STAMP/during"
  case $one in "plain "*) plain "${one#plain }" ;; *) look "$one" ;; esac
  [ -z "$cut" ] || break
  reached[$one]=1
  checked[$one]=${observed[$one]:-}
done
# Save discovered names before upload. The last accepted list remains separate.
if [ -e "$STAMP/pending" ]; then
  sort -zu "$list" "$STAMP/pending" >"$STAMP/pending.new"
else
  cp "$list" "$STAMP/pending.new"
fi
mv "$STAMP/pending.new" "$STAMP/pending"
{
  for one in "${todo[@]}"; do
    if [ -z "${reached[$one]:-}" ]; then printf '%s\0' "$one"; fi
  done
} >"$STAMP/queue.new"
mv "$STAMP/queue.new" "$STAMP/queue"
{
  for one in "${recent[@]}"; do
    if [ -n "${checked[$one]:-}" ]; then printf '%s\0%s\0' "$one" "${checked[$one]}"; fi
  done
} >"$STAMP/checked.new"
mv "$STAMP/checked.new" "$STAMP/checked"
rm -f "$list.one" "$STAMP/from" "$STAMP/during" "$STAMP/stuck"
if [ -n "$late" ]; then echo "CUT: looking took too long, so new files of the last folders are missing in this version" >&2; bad=1; fi
files=$(LC_ALL=C tr -cd '\000' <"$list" | wc -c)
files=$((files - 1)) # the stamp is not a work file
cp "$STAMP/pending" "$list"
if [ -n "$late$skipped$named" ] || [ "$bad" != 0 ]; then
  if [ -e "$STAMP/last" ]; then sort -zu "$list" "$STAMP/last" >"$list.one"; cat "$list.one" >"$list"; rm -f "$list.one"; fi
fi
echo "$files files in no commit, $repos repositories; $deleted names that git or the look has, and that are deleted or gone by now"
send_start=$SECONDS
echo "Look: ${send_start}s; starting restic"
# 3: the version is there, but not all of it could be read. That is good only when each complaint is about a file of the list, or a folder
# of one, that is gone by now: somebody works there. A file that was away for a moment and is back (a program wrote it anew) is in no
# version yet, so the copy is made once more. Any other complaint, or none at all, is an alarm.
# The version names only the folders. With a name for each file, listing the versions took more memory than fuji has (_lib/restic-record-path.nix).
record=(--record-path "$WORK")
while IFS= read -r one; do [ -z "$one" ] || record+=(--record-path "$one"); done <<<"${ALSO:-}"
for try in 1 2; do
  rc=0
  restic-work backup --files-from-raw "$list" "${record[@]}" --host "$NAME" --group-by host,tags --ignore-inode --tag work --quiet 2>"$err" || rc=$?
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
echo "Send: $((SECONDS - send_start))s (restic status $rc)"
case $rc in
0)
  # Publish only after restic accepted this list. A failed whole scan/upload
  # must not erase the names a following cut needs from the last good copy.
  cp "$list" "$STAMP/last.new"; mv "$STAMP/last.new" "$STAMP/last"
  rm -f "$STAMP/pending" ;;
3) echo "NOT WHOLE: restic could not read all files, see above" >&2; exit 3 ;;
*) echo "NOTHING WAS COPIED: restic ended with $rc, see above. A store is made once, by hand: docs/operations/home-copy.md" >&2; exit "$rc" ;;
esac
# The store's own alarm sees only that a version came. This tells it that one came after a whole look, or what could not be read (commits-fresh.sh).
if [ -n "${TELL:-}" ]; then
  # A cut look has a line for that: else the names alone would mean that all the rest is copied.
  if [ -s "$list.bad" ] || [ -n "$late" ]; then { [ -z "$late" ] || echo "(cut)"; sort -u "$list.bad"; } | $TELL part; else $TELL whole </dev/null; fi || { echo "THE STORE COULD NOT BE TOLD how this look ended" >&2; bad=1; }
  [ -z "$named" ] || echo "NOT ALL IS COPIED: the places named above are missing, and the store knows their names" >&2
elif [ -n "$named" ]; then bad=1; fi
exit "$bad"
