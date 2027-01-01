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
list=$(mktemp); err=$(mktemp); trap 'rm -f "$list" "$err" "$list".{seen,times,rejected,git,all,lost,one,rest,level,bad}' EXIT
cd "$WORK" || exit 1
WORK=$PWD
# One file is always in it, so that a version comes even when all is committed: the store alarms when none comes.
mkdir -p "$STAMP"; date -u +%FT%TZ >"$STAMP/looked"; printf '%s\0' "$STAMP/looked" >"$list"
files=0 bad=0 named='' deleted=0 newest=0
: >"$list.bad"; flag() { named=1; printf '%s\n' "${1//$'\n'/?}" >>"$list.bad"; } # what this look could not read: the store hears of it at the end
# Looking may take this long. Then the copy is made with what was found and, for the rest, the names of the last whole look: a run that systemd
# stops at 14 minutes has sent nothing. It ends with 1, because new files of the rest are not in it.
# The next one begins where this one stopped, so that not always the same are left.
# The end is never later than LATEST seconds after the start, and earlier when the last sending was slow: systemd stops all at TOTAL, and the sending
# has to fit in before (2027-01-01: looks that took 9 minutes, and runs that were killed). A run that was killed while it sent left `sending`.
TOTAL=${TOTAL:-840} sent=0 latest=${LATEST:-540}
number() { REPLY=; [ ! -s "$1" ] || read -r REPLY <"$1" || true; [[ $REPLY =~ ^[0-9]{1,5}$ ]] || REPLY=0; }
number "$STAMP/sent"; sent=$REPLY
if [ -e "$STAMP/sending" ]; then number "$STAMP/sending"; cutoff=$(((TOTAL - REPLY) * 3 / 2)); [ "$cutoff" -le "$sent" ] || sent=$cutoff; printf '%s\n' "$sent" >"$STAMP/sent"; rm -f "$STAMP/sending"; fi
need=$((sent * 5 / 4 + 45)) # for one sending, with some room
room=$((TOTAL - need)); [ "$room" -ge 120 ] || room=120
[ "$room" -ge "$latest" ] || latest=$room
late=; late() { { [ "$((SECONDS - begin))" -ge "${LOOK:-420}" ] || [ "$SECONDS" -ge "$latest" ]; } && late=1; }
# What a run that was killed has left locked. Only stale locks, never all: the store allows it, though it is append-only.
# When that fails the copy is still tried: a lock of another run does not keep a backup from working.
restic-work unlock || { echo "STALE LOCKS could not be looked for, see above; the copy goes on" >&2; bad=1; }
# find ends with 1 when single files are gone or cannot be read; those are told apart below. More than that: it was killed or never ran.
# Somebody works here: a folder that was found and is deleted by now is no loss, and not damaged either (5 runs on fuji, 2026-12-29).
away() { [ ! -e "$1" ] && [ ! -L "$1" ] && echo "gone before the copy: $1"; }
whole() { [ "$1" -le 1 ] || { echo "NOT WHOLE, find ended with $1: $2" >&2; flag "$2"; bad=1; }; }
add() { # FOLDER: names from standard input, NUL between them, as files of FOLDER
  # One find looks at all of them. A process for each file took most of 14 minutes on fuji (2026-12-28).
  local f kind size line when prefix=$1 code=0 bytes fragment
  prefix=${prefix//\\/\\\\}; prefix=${prefix//%/%%}
  (cd "$1" || exit 2; LC_ALL=C find -files0-from - -maxdepth 0 \
    \( -type l -o -type f ! -size "+${LIMIT}c" \) -printf "$prefix/%p\0" -fprintf "$list.times" '%Ts\n' -o \
    ! -type d -fprintf "$list.rejected" '%y %s %p\0' 2>"$list.lost") >"$list.seen" || code=$?
  [ "$code" -le 1 ] || away "$1" || whole "$code" "$1"
  # A killed find can leave a final fragment. Do not let it join the next folder.
  if [ -s "$list.seen" ] && [ "$(tail -c 1 "$list.seen" | od -An -tu1 | tr -d ' ')" != 0 ]; then
    bytes=$(wc -c <"$list.seen"); fragment=$(tail -z -n 1 "$list.seen" | wc -c)
    truncate -s "$((bytes - fragment))" "$list.seen"
  fi
  files=$((files + $(tr -cd '\000' <"$list.seen" | wc -c)))
  cat "$list.seen" >>"$list"
  # Sort only the eligible timestamps; future timestamps are not activity.
  if [ -f "$list.times" ]; then
    while IFS= read -r when; do
      [[ $when =~ ^-?[0-9]+$ ]] || continue
      [ "$when" -le "$EPOCHSECONDS" ] || continue
      [ "$when" -le "$newest" ] || newest=$when; break
    done < <(LC_ALL=C sort -nr "$list.times")
    rm -f "$list.times"
  fi
  if [ -f "$list.rejected" ]; then
    while IFS= read -r -d '' line; do
      kind=${line%% *}; line=${line#* }; size=${line%% *}; f=${line#* }
      case $kind in
      f) echo "ONLY AT NIGHT, $size bytes: $1/$f" ;;
      *) echo "SKIPPED, no file: $1/$f" ;;
      esac
    done <"$list.rejected"
    rm -f "$list.rejected"
  fi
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
repos=0
lost=()
discover() {
  local root=$1 code=0 line path
  shift
  LC_ALL=C find "$root" "$@" -name .git -print0 -prune >>"$list.git" 2>"$list.lost" || code=$?
  while IFS= read -r line; do
    path=
    case $line in
      "find: '"*"': "*)
        path=${line#"find: '"}; path=${path%"': "*}
        if [[ $path != "$root" && $path != "$root/"* ]]; then path=; fi
        if [[ -n $path && $line == *"': No such file or directory" ]] && away "$path"; then continue; fi ;;
    esac
    echo "NOT COPIED, repository discovery in $root: $line" >&2
    if [ -n "$path" ]; then flag "$path"; else flag "$root"; bad=1; fi
  done <"$list.lost"
  if [ "$code" = 1 ] && [ ! -s "$list.lost" ]; then
    echo "NOT WHOLE, find exited with 1 without a diagnostic: $root" >&2
    flag "$root"; bad=1
  fi
  whole "$code" "$root"
}
: >"$list.git"
discover "$WORK" -mindepth 1 -path "$WORK/.*" -prune -o
while IFS= read -r one; do
  [ -n "$one" ] || continue
  if [ ! -d "$one" ]; then echo "NOT COPIED, is not there: $one" >&2; flag "$one"; continue; fi
  discover "$(realpath -- "$one")"
done <<<"${ALSO:-}"
declare -A repo=()
todo=()
place() { # REPOSITORY: to what is to be looked at
  local one=$1 at
  repo[$one]=1
  # A worktree whose repository is gone (9 of 600 on fuji, 8d35): git can say nothing about it, now or ever, and its files are still
  # somebody's. So it is copied like a folder without git, below. Only this one case: a repository that is there and broken is an alarm.
  if [ -f "$one/.git" ] && IFS= read -r at <"$one/.git" && [ "${at#gitdir: }" != "$at" ]; then
    at=${at#gitdir: }; case $at in /*) ;; *) at=$one/$at ;; esac
    if [ ! -e "$at" ]; then echo "ITS REPOSITORY IS GONE, copied like a folder without git: $one"; lost+=("$one"); return 0; fi
  fi
  todo+=("$one")
}
while IFS= read -r -d '' one; do place "${one%/.git}"; done <"$list.git"
making() { # REPOSITORY: is it just being checked out? Until its index is there all its files look new to git, and each of them is in a commit.
  local at=$1/.git
  if [ -f "$at" ] && IFS= read -r at <"$at"; then at=${at#gitdir: }; case $at in /*) ;; *) at=$1/$at ;; esac; fi
  # A lock that is old was left by a git that was killed: then everything is looked at.
  [ ! -e "$at/index" ] && [ -e "$at/index.lock" ] && [ -n "$(find "$at/index.lock" -mmin -60 2>/dev/null)" ] && echo "JUST BEING CHECKED OUT, its turn is in the next run: $1"
}
look() { # REPOSITORY
  local one=$1 top ref line at
  repos=$((repos + 1))
  if making "$one"; then return 0; fi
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
plain() { # FOLDER [only]: with `only` what lies directly in it, and its folders become places of their own
  # One find for each level, not two processes for each folder: those took 8 of 13 minutes on fuji (2026-12-29).
  local f kind code base=$1 level=("$1") next
  case $1 in "$WORK"/*) base=$WORK ;; esac # the names in what is said are from there
  : >"$list.rest"
  while [ "${#level[@]}" -gt 0 ]; do
    if late; then cut=1; break; fi
    code=0; printf '%s\0' "${level[@]}" >"$list.level"
    LC_ALL=C find -files0-from "$list.level" -mindepth 1 -maxdepth 1 -printf '%y%p\0' >"$list.all" 2>"$err" || code=$?
    # A folder that is deleted between two levels is work going on. Any other refusal is not.
    while IFS= read -r f; do case $f in *': No such file or directory') ;; *) echo "NOT COPIED, cannot be looked at: $f" >&2; flag "$1" ;; esac; done <"$err"
    whole "$code" "$1"
    # A folder that says that it is a cache: all in it is made again. Not the whole folder of the chats, and no work copy, whatever lies in it.
    # One with a .git that the search did not find was made after it (2027-01-01: a clone, and its 93 722 files were all taken for new).
    local -A cache=()
    while IFS= read -r -d '' f; do
      case $f in
      f*/CACHEDIR.TAG) f=${f#f}; f=${f%/*}; [ "$f" = "$WORK" ] || [ -n "${repo[$f]:-}" ] || { cache[$f]=1; echo "LEFT OUT, made again: $f"; } ;;
      [df]*/.git) f=${f#?}; f=${f%/*}; [ "$f" = "$WORK" ] || [ -n "${repo[$f]:-}" ] || { cache[$f]=1; fresh+=("$f"); } ;;
      esac
    done <"$list.all"
    next=()
    exec 4>>"$list.rest"
    while IFS= read -r -d '' f; do
      kind=${f:0:1}; f=${f:1}
      if [ "${#cache[@]}" -gt 0 ] && [ -n "${cache[${f%/*}]:-}" ]; then continue; fi
      if [ "$kind" != d ]; then printf '%s\0' "${f#"$base"/}" >&4; continue; fi
      case $f in
      "$WORK"/.*) echo "ONLY AT NIGHT, no chat's folder: $f" ;;
      */node_modules | */target | */.venv | */.direnv) [ -n "${repo[$f]:-}" ] || echo "LEFT OUT, made again: $f" ;;
      */.git) ;;
      *) [ -n "${repo[$f]:-}" ] || next+=("$f") ;;
      esac
    done <"$list.all"
    exec 4>&-
    level=("${next[@]}")
    if [ -n "${2:-}" ]; then for f in "${next[@]}"; do todo+=("plain $f"); done; break; fi
  done
  add "$base" <"$list.rest"; rm -f "$list.rest" "$list.level"
}
# From here on, not from the start: when the search above is slow, each run still gets on.
begin=$SECONDS
fresh=() stuck=
plain "$WORK" only
for one in "${lost[@]}"; do todo+=("plain $one"); done
# `during` names the place that was being looked at when the last run was cut or killed, `from` the one that it did not come to. When two looks
# in a row end in the same place, it is left out for a day, by name: else no run would ever come past it.
read_() { REPLY=; [ ! -s "$1" ] || IFS= read -r -d '' REPLY <"$1" || true; }
read_ "$STAMP/during"; at=$REPLY; read_ "$STAMP/stuck"
if [ -z "$at" ]; then rm -f "$STAMP/stuck"; read_ "$STAMP/from"; at=$REPLY
elif [ "$at" = "$REPLY" ]; then printf '%(%s)T %s\0' -1 "$at" >>"$STAMP/skip"; rm -f "$STAMP/stuck"
else printf %s "$at" >"$STAMP/stuck"; fi
declare -A skip=()
printf -v day '%(%s)T' -1; day=$((day - 86400))
if [ -e "$STAMP/skip" ]; then
  while IFS= read -r -d '' one; do [ "${one%% *}" -le "$day" ] || skip[${one#* }]=${one%% *}; done <"$STAMP/skip"
  : >"$STAMP/skip"; for one in "${!skip[@]}"; do printf '%s %s\0' "${skip[$one]}" "$one" >>"$STAMP/skip"; done
fi
from=0 cut=${cut:-} skipped=''; for i in "${!todo[@]}"; do [ "${todo[$i]}" != "$at" ] || from=$i; done
# What was edited last goes first, in every run: when the time is not enough, old and dead folders wait. Of each place it is known when the newest
# file was written that the last look found there (`edited`), when its folder changed, and when git last did something. No look into the files for it.
declare -A edited=() did=()
if [ -e "$STAMP/edited" ]; then while IFS= read -r -d '' one; do edited[${one#* }]=${one%% *}; done <"$STAMP/edited"; fi
touched() { # the places' own times, by one find for all
  local one at
  for one in "${todo[@]}"; do
    case $one in "plain "*) printf '%s\0' "${one#plain }"; continue ;; esac
    at=$one/.git; if [ -f "$at" ] && IFS= read -r at <"$at"; then at=${at#gitdir: }; case $at in /*) ;; *) at=$one/$at ;; esac; fi
    printf '%s\0' "$one" "$at/index" "$at/logs/HEAD"; gits[$at]=$one
  done >"$list.one"
}
declare -A gits=() times=()
touched
while IFS= read -r -d '' one; do
  when=${one%% *}; one=${one#* }
  case $one in */index) at=${gits[${one%/index}]:-$one} ;; */logs/HEAD) at=${gits[${one%/logs/HEAD}]:-$one} ;; *) at=$one ;; esac
  [ "$when" -le "${times[$at]:-0}" ] || times[$at]=$when
done < <(find -files0-from "$list.one" -maxdepth 0 -printf '%Ts %p\0' 2>/dev/null)
also() { local one; while IFS= read -r one; do if [ -n "$one" ]; then case $1/ in "$one"/*) return 0 ;; esac; fi; done <<<"${ALSO:-}"; return 1; }
active=()
while IFS= read -r -d '' one; do active+=("${one#* }"); done < <(
  for one in "${todo[@]}"; do
    when=${times[${one#plain }]:-0}; [ "${edited[$one]:-0}" -le "$when" ] || when=${edited[$one]}
    [ "$when" -le "$EPOCHSECONDS" ] || when=$EPOCHSECONDS # a date in the future is no reason to go before all others
    if also "$one"; then when=$((EPOCHSECONDS + 1)); fi
    [ "$when" -lt "$((EPOCHSECONDS - 86400))" ] || printf '%s %s\0' "$when" "$one"
  done | LC_ALL=C sort -z -k1,1nr)
turn() { # PLACE: 1 when the time is over
  local one=$1 started=$SECONDS
  [ -z "${did[$one]:-}" ] || return 0
  if late; then return 1; fi
  did[$one]=1
  if [ -n "${skip[$one]:-}" ]; then echo "LEFT OUT FOR A DAY, two looks in a row were cut here: ${one#plain }" >&2; flag "${one#plain }"; skipped=1; return 0; fi
  printf %s "$one" >"$STAMP/during"; newest=0
  case $one in "plain "*) plain "${one#plain }" ;; *) look "$one" ;; esac
  edited[$one]=$newest
  [ -n "$cut" ] || return 0
  # Cut in the middle of it: the next round begins with it. One that alone took half of the time counts as stuck, see above.
  [ "$((SECONDS - started))" -ge "$((${LOOK:-420} / 2))" ] && [ "${LOOK:-420}" -gt 1 ] && stuck=1
  printf %s "$one" >"$STAMP/from"; return 1
}
# These may take two thirds of the time. Then the round goes on where the last one was cut, so that each place has its turn at some time.
share=${LOOK:-420}; [ "$((latest - begin))" -ge "$share" ] || share=$((latest - begin)); share=$((begin + share * 2 / 3))
for one in "${active[@]}"; do [ "$SECONDS" -lt "$share" ] || break; turn "$one" || break; done
for one in "${todo[@]:from}" "${todo[@]:0:from}"; do
  [ -z "$cut" ] || break
  turn "$one" || { [ -n "$cut" ] || printf %s "$one" >"$STAMP/from"; break; }
done
# The repositories that were made since the search.
n=${#todo[@]} m=${#lost[@]}; for one in "${fresh[@]}"; do place "$one"; done
for one in "${todo[@]:n}"; do turn "$one" || break; done
for one in "${lost[@]:m}"; do turn "plain $one" || break; done
[ -z "$late" ] || [ -n "$stuck" ] || : >"$STAMP/during"
for one in "${!edited[@]}"; do [ ! -e "${one#plain }" ] || printf '%s %s\0' "${edited[$one]}" "$one"; done >"$STAMP/edited.new"; mv "$STAMP/edited.new" "$STAMP/edited"
rm -f "$list.one"; [ -n "$late" ] || rm -f "$STAMP/from" "$STAMP/during" "$STAMP/stuck"
if [ -n "$late" ]; then echo "CUT: looking took too long, so new files of the last folders are missing in this version" >&2; bad=1; fi
if [ -n "$late$skipped" ]; then
  # Without the names that are gone by now: restic complains about each of them, and there can be 100 000 (2027-01-01).
  if [ -e "$STAMP/last" ]; then
    # find ends with 1 when names are gone. When it ends otherwise, all the names are taken: too many are no loss.
    code=0; LC_ALL=C find -files0-from "$STAMP/last" -maxdepth 0 -printf '%p\0' >"$list.all" 2>/dev/null || code=$?
    [ "$code" -le 1 ] || cp "$STAMP/last" "$list.all"
    sort -zu "$list" "$list.all" >"$list.one"; cat "$list.one" >"$list"; rm -f "$list.one" "$list.all"
  fi
fi
# After a cut one too: what it found new must not fall out of the next one that is cut elsewhere.
cp "$list" "$STAMP/last.new"; mv "$STAMP/last.new" "$STAMP/last"
all=$(tr -cd '\0' <"$list" | wc -c)
echo "THIS VERSION: $((all - 1)) files. This look: $files files in no commit, in $repos repositories and the folders beside them${late:+ that it came to; the other names are from earlier looks}; $deleted names that git or the look has are deleted or gone by now"
# A version after a look that was cut says so where a restore sees it: the files known before are in it, new ones of some folders may be missing.
tags=(--tag work); [ -z "$late$skipped" ] || tags+=(--tag cut)
# 3: the version is there, but not all of it could be read. That is good only when each complaint is about a file of the list, or a folder
# of one, that is gone by now: somebody works there. A file that was away for a moment and is back (a program wrote it anew) is in no
# version yet, so the copy is made once more. Any other complaint, or none at all, is an alarm.
# The version names only the folders. With a name for each file, listing the versions took more memory than fuji has (_lib/restic-record-path.nix).
record=(--record-path "$WORK")
while IFS= read -r one; do [ -z "$one" ] || record+=(--record-path "$one"); done <<<"${ALSO:-}"
# The parent is the newest version of this host, cut or not: by tags a cut one would find none, and read every file again.
send_start=$SECONDS
for try in 1 2; do
  rc=0 began=$SECONDS; printf '%s\n' "$began" >"$STAMP/sending"
  restic-work backup --files-from-raw "$list" "${record[@]}" --host "$NAME" --group-by host --ignore-inode "${tags[@]}" --quiet 2>"$err" || rc=$?
  took=$((SECONDS - began))
  case $rc in 0 | 3) printf '%s\n' "$took" >"$STAMP/sent" ;; esac
  rm -f "$STAMP/sending"
  [ "$rc" = 3 ] || { cat "$err" >&2; break; }
  gone=0 back=0 other=0 complaints=() returned=()
  while IFS= read -r line; do
    # rclone on the other side says at every run that it has no configuration. Its NOTICE is no complaint; its ERROR is one.
    if [[ $line =~ ^(rclone:\ )?[0-9]{4}/[0-9]{2}/[0-9]{2}\ [0-9:]{8}\ NOTICE:\  ]]; then echo "$line" >&2; continue; fi
    case $line in
    '' | 'Warning: at least one source file could not be read') continue ;;
    *' does not exist, skipping') complaints+=("${line%' does not exist, skipping'}") ;;
    'error: '*': no such file or directory') f=${line#'error: '}; f=${f#* }; complaints+=("${f%': no such file or directory'}") ;;
    *) other=1; echo "$line" >&2 ;;
    esac
  done <"$err"
  # In the list, or a folder that something in the list lies in. One search for all of them: one for each took more than 90 s for some
  # thousand that were deleted meanwhile, and the run was killed after its version was there (2027-01-01).
  declare -A listed=()
  if [ "${#complaints[@]}" -gt 0 ]; then
    while IFS= read -r -d '' f; do while [ -n "$f" ] && [ -z "${listed[$f]:-}" ]; do listed[$f]=1; f=${f%/*}; done; done < <(printf '%s\n' "${complaints[@]}" | LC_ALL=C grep -zF -f - "$list")
  fi
  for f in "${complaints[@]}"; do
    if [ -z "$f" ] || [ -z "${listed[$f]:-}" ]; then other=1; echo "restic misses what nobody listed: $f" >&2
    elif [ -e "$f" ] || [ -L "$f" ]; then back=$((back + 1)); returned+=("$f"); echo "away for a moment, and back: $f"
    else gone=$((gone + 1)); [ "$gone" -gt 20 ] || echo "gone during the copy: $f"; fi
  done
  [ "$gone" -le 20 ] || echo "gone during the copy: $((gone - 20)) more"
  [ "$other" = 0 ] && [ "$((gone + back))" != 0 ] || break
  [ "$back" != 0 ] || { rc=0; break; }
  # A second time only when it fits. Else the store hears the names, and the next run brings the files.
  if [ "$try" = 1 ] && [ "$((SECONDS + took * 5 / 4 + 45))" -gt "$TOTAL" ]; then
    echo "NO TIME FOR A SECOND TRY: $back files that were away for a moment are missing in this version" >&2
    for f in "${returned[@]}"; do flag "$f"; done; rc=0; break
  fi
done
echo "Look: ${send_start}s; send: $((SECONDS - send_start))s"
case $rc in
0) ;;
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
