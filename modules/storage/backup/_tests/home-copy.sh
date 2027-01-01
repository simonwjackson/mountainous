# The two scripts of home-copy against a real restic store. RUN, THIN: the scripts.
set -eu
trap 'echo "FAILED at line $LINENO: $BASH_COMMAND"; tail -n 5 "$work/err" 2>/dev/null' ERR
work=$(mktemp -d); export HOME=$work RESTIC_PASSWORD=test REPO=$work/repo SNAPSHOTS=$work/snapshots STATE=$work/state NAME=host
mkdir -p "$SNAPSHOTS/home.1/d" "$work/bin" # STATE is made by the script
printf '#!%s\nexec restic -r %s "$@"\n' "$BASH" "$REPO" >"$work/bin/restic-home"; chmod +x "$work/bin/restic-home"; export PATH=$work/bin:$PATH
for i in $(seq 1 40); do head -c 300000 /dev/urandom >"$SNAPSHOTS/home.1/d/$i"; done
# Without a store the night fails, and makes none.
if bash -eu "$RUN" 2>"$work/err"; then exit 1; fi; grep -q "NO STORE" "$work/err"; [ ! -e "$REPO" ]; [ ! -e "$STATE/part" ]
echo "ok: a lost store is an error, and no new one is made"
restic -r "$REPO" init -q
bash -eu "$RUN"; [ "$(cat "$STATE/part")" = 1 ]
echo 99 >"$STATE/part"; bash -eu "$RUN"; [ "$(cat "$STATE/part")" = 100 ]; bash -eu "$RUN"; [ "$(cat "$STATE/part")" = 1 ]
echo "ok: the parts go up by one, and after 100 comes 1"
# A file that cannot be read: the version is there, the rest is in it, the part is read, and the end is 3.
echo no >"$SNAPSHOTS/home.1/d/closed"; chmod 0 "$SNAPSHOTS/home.1/d/closed"
if [ -r "$SNAPSHOTS/home.1/d/closed" ]; then echo "this test must not run as root"; exit 1; fi
rc=0; bash -eu "$RUN" 2>"$work/err" || rc=$?; [ "$rc" = 3 ]; grep -q "NOT WHOLE" "$work/err"; [ "$(cat "$STATE/part")" = 2 ]; rm -f "$SNAPSHOTS/home.1/d/closed"
echo "ok: a night that is not whole ends with 3"
# A store that is damaged: the night fails, and the same part is read again.
# The biggest one holds data; one with folders is read every night.
pack=$(find "$REPO/data" -type f -printf '%s %p\n' | sort -n | tail -n 1 | cut -d' ' -f2); cp "$pack" "$work/pack"; chmod u+w "$pack"; printf x | dd of="$pack" bs=1 seek=100 conv=notrunc 2>/dev/null
name=$(basename "$pack"); mine=$((16#${name:0:2} % 100))
echo "$mine" >"$STATE/part"; rc=0; bash -eu "$RUN" >/dev/null 2>"$work/err" || rc=$?; [ "$rc" = 4 ]; grep -q "NOT SOUND" "$work/err"; [ "$(cat "$STATE/part")" = "$mine" ]
# Both at once: neither hides the other.
echo no >"$SNAPSHOTS/home.1/d/closed"; chmod 0 "$SNAPSHOTS/home.1/d/closed"; rc=0; bash -eu "$RUN" >/dev/null 2>"$work/err" || rc=$?; [ "$rc" = 4 ]; grep -q "NOT WHOLE" "$work/err"; rm -f "$SNAPSHOTS/home.1/d/closed"
echo $((mine + 1)) >"$STATE/part"; bash -eu "$RUN"; [ "$(cat "$STATE/part")" = $(((mine + 1) % 100 + 1)) ]; cat "$work/pack" >"$pack"
echo "ok: a damaged pack is found in its part, and that part is read again the next night"
# Subvolumes inside /home. Stand-ins: a snapshot and a bind mount are copies here, and a mark says what is mounted.
mkdir "$work/fake"
printf '#!%s\n[ "$2" != delete ] || { rm -rf "$3"; echo "$3" >>%s/deleted; exit; }\ncp -a "$4" "$5"\n' "$BASH" "$work" >"$work/fake/btrfs"
printf '#!%s\nmkdir -p "$3"; cp -a "$2/." "$3/"; echo "$3" >>%s/mounted\n' "$BASH" "$work" >"$work/fake/mount"
printf '#!%s\ngrep -qxF "$2" %s/mounted\n' "$BASH" "$work" >"$work/fake/mountpoint"
printf '#!%s\ngrep -vxF "$1" %s/mounted >%s/m2 || true; mv %s/m2 %s/mounted; find "$1" -mindepth 1 -delete\n' "$BASH" "$work" "$work" "$work" "$work" >"$work/fake/umount"
chmod +x "$work"/fake/*; : >"$work/mounted"
inner() { rc=0; PATH=$work/fake:$PATH TREE=$work/tree INNER=$1 bash -eu "$RUN" >/dev/null 2>"$work/err" || rc=$?; }
# INNER names /home/...; the fake btrfs would need root there, so the names are cut for it by a link.
if [ -w /home ] || mkdir -p /home 2>/dev/null; then
  mkdir -p /home/u/chats/work "$SNAPSHOTS/home.1/u/chats"; echo talk >/home/u/chats/one; echo mine >/home/u/chats/work/uncommitted
  inner $'/home/u/chats'; [ "$rc" = 0 ] || { cat "$work/err"; exit 1; }
  restic -r "$REPO" ls latest | grep -qx /u/chats/one; restic -r "$REPO" ls latest | grep -qx /u/chats/work/uncommitted; restic -r "$REPO" ls latest | grep -qx /d/1
  [ -z "$(ls -A "$SNAPSHOTS/.for-the-copy")" ]; [ ! -s "$work/mounted" ]; [ -e /home/u/chats/one ]; [ -d "$SNAPSHOTS/home.1/d" ]
  echo "ok: a subvolume inside /home is in the copy at its place, and its snapshot is gone after it"
  before=$(restic -r "$REPO" snapshots --json | jq length)
  inner $'/home/u/chats\n/home/u/missing'; [ "$rc" = 5 ]; grep -q "missing is not at its place" "$work/err"
  mkdir -p /home/u/empty "$SNAPSHOTS/home.1/u/empty"; inner $'/home/u/empty'; [ "$rc" = 5 ]; grep -q "is empty" "$work/err"
  [ "$(restic -r "$REPO" snapshots --json | jq length)" = "$before" ]; [ -z "$(ls -A "$SNAPSHOTS/.for-the-copy")" ]; [ -e /home/u/chats/one ]
  echo "ok: one that is missing or empty ends with 5, and no version is written"
else echo "SKIPPED: /home cannot be written here"; [ -z "${NEED_HOME:-}" ]; fi
# A subvolume that nobody enters. Here an empty folder stands for it, by its inode.
mkdir -p "$SNAPSHOTS/home.1/u/lost" "$SNAPSHOTS/home.1/u/.npm" "$SNAPSHOTS/home.1/u/p/node_modules"
lost() { rc=0; SKIPPED_INODE=$(stat -c %i "$SNAPSHOTS/home.1/$1") MADE_AGAIN=$'node_modules\nu/.npm' bash -eu "$RUN" >"$work/out" 2>"$work/err" || rc=$?; }
before=$(restic -r "$REPO" snapshots --json | jq length)
lost u/lost; [ "$rc" = 6 ]; grep -q "NOT IN THE COPY: /home/u/lost is" "$work/err"; [ "$(restic -r "$REPO" snapshots --json | jq length)" = $((before + 1)) ]
for k in u/.npm u/p/node_modules; do lost "$k"; [ "$rc" = 0 ]; grep -q "1 subvolumes are left out" "$work/out"; [ ! -s "$work/err" ]; done
mkdir -p "$SNAPSHOTS/home.1/v/.npm"; lost v/.npm; [ "$rc" = 6 ]
echo "ok: a subvolume that is in no copy is named and ends the night with 6; one that is made again does not"
# A folder that says it is a cache is left out, and named.
mkdir -p "$SNAPSHOTS/home.1/u/made/up"; echo "Signature: 8a477f597d28d172789f06886806bc55" >"$SNAPSHOTS/home.1/u/made/CACHEDIR.TAG"; echo mine >"$SNAPSHOTS/home.1/u/made/up/own"
bash -eu "$RUN" >"$work/out"; grep -q "left out, it says that it is a cache: /home/u/made$" "$work/out"; if restic -r "$REPO" ls --tag home latest | grep -q u/made/up/own; then exit 1; fi
echo "ok: a folder marked as a cache is named"
# The parent of a night is the night before, not a version with another tag (8d35: else every night reads all files again).
night=$(restic -r "$REPO" snapshots --tag home --json | jq -r 'max_by(.time).id'); echo other >"$work/other"; restic -r "$REPO" backup -q --host host --tag work "$work/other"
bash -eu "$RUN" >/dev/null; [ "$(restic -r "$REPO" snapshots --tag home --json | jq -r 'max_by(.time).parent')" = "$night" ]
echo "ok: a night builds on the night before"
# What is in no commit, every 15 minutes, in a store of its own.
WR=$work/workrepo; printf '#!%s\nexec restic -r %s "$@"\n' "$BASH" "$WR" >"$work/bin/restic-work"; chmod +x "$work/bin/restic-work"; restic -r "$WR" init -q
W=$work/w; mkdir -p "$W/chat/tree/sub" "$W/chat/plain/node_modules" "$W/chat/clean"; export GIT_CONFIG_GLOBAL=/dev/null GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t
for g in tree clean; do git -C "$W/chat/$g" init -q; echo stored >"$W/chat/$g/stored"; printf 'build/\n.worktrees/\n' >"$W/chat/$g/.gitignore"; git -C "$W/chat/$g" add -A; git -C "$W/chat/$g" commit -qm one; done
cd "$W/chat/tree"; echo changed >stored; echo new >"sub/new file"; printf x >$'sub/odd\nname'; echo space >'sub/end '; echo space >"$W/chat/plain/ both "; mkdir build; echo no >build/out; head -c 3000 /dev/urandom >huge; ln -s stored link
echo staged >only-staged; git add only-staged; echo gone >staged-and-deleted; git add staged-and-deleted; rm staged-and-deleted
# Inside it: a worktree in an ignored folder, and a clone of its own, each with work in it.
git worktree add -q .worktrees/deep -b deep; echo deep >.worktrees/deep/note; git init -q sub/clone; echo inner >sub/clone/inner; mkfifo sub/pipe
# Below target/, which git ignores: a worktree with a changed, a new and a staged file, as 8d35 found them; and a clone below node_modules/.
echo 'target/' >>.gitignore; git commit -qm two -- .gitignore; git worktree add -q target/wt -b wt; echo wt >target/wt/stored; echo wt >target/wt/fresh; echo wt >target/wt/in-index; git -C target/wt add in-index; echo no >target/out
git init -q "$W/chat/plain/node_modules/own"; echo deep >"$W/chat/plain/node_modules/own/work"; cd /
echo note >"$W/chat/plain/note"; echo no >"$W/chat/plain/node_modules/x"; echo beside >"$W/chat/beside.md"; echo top >"$W/top.md"
# A repository that names a program: git must not start it.
printf '#!%s\ntouch %s/started\n' "$BASH" "$work" >"$work/evil"; chmod +x "$work/evil"; git -C "$W/chat/tree" config core.fsmonitor "$work/evil"
wrun() { rc=0; WORK=$W LIMIT=2000 AS=env STAMP=$work/stamp bash -eu "$WORKRUN" >"$work/out" 2>"$work/err" || rc=$?; }
got() { restic -r "$WR" ls latest | grep "^$W/" || true; }
wrun; [ "$rc" = 0 ] || { cat "$work/err"; exit 1; }; grep -q "ONLY AT NIGHT.*huge" "$work/out"; [ ! -e "$work/started" ]; got >"$work/got"
for f in chat/tree/stored "chat/tree/sub/end " "chat/plain/ both " "chat/tree/sub/new file" chat/tree/link chat/tree/only-staged chat/tree/.worktrees/deep/note chat/tree/sub/clone/inner chat/tree/target/wt/stored chat/tree/target/wt/fresh chat/tree/target/wt/in-index chat/plain/node_modules/own/work chat/plain/note chat/beside.md top.md; do grep -qxF "$W/$f" "$work/got" || { echo "missing: $f"; exit 1; }; done
if grep -qE "build/out|node_modules/x|target/out|huge|clean/|tree/.gitignore|staged-and-deleted|/\.git/" "$work/got"; then echo "too much:"; cat "$work/got"; exit 1; fi
grep -qx "LEFT OUT, made again: $W/chat/plain/node_modules" "$work/out"
echo "ok: changed, new and only staged files are copied, also below target/ and node_modules/, also of a worktree and a clone inside a work copy, and what lies beside them"
rm "$W/chat/tree/stored" "$W/chat/plain/note"; wrun; first=$(restic -r "$WR" snapshots --json | jq -r 'min_by(.time).id'); restic -r "$WR" dump "$first" "$W/chat/plain/note" | grep -qx note
echo "ok: a file that was deleted meanwhile is still in the version before"
# Work that is edited outside that folder: only the repositories there, with their worktrees, and one whose repository is gone.
E=$work/else; git init -q "$E/repo"; git -C "$E/repo" commit -q --allow-empty -m x; git -C "$E/repo" worktree add -q "$E/repo/.worktrees/w" -b w; echo a >"$E/repo/new"; echo b >"$E/repo/.worktrees/w/new"; echo c >"$E/beside"
git init -q "$work/m2"; git -C "$work/m2" commit -q --allow-empty -m x; git -C "$work/m2" worktree add -q "$E/orphan" -b o; rm -rf "$work/m2"; mkdir "$E/orphan/d"; echo d >"$E/orphan/d/own"
ALSO=$E wrun; [ "$rc" = 0 ] || { cat "$work/err"; exit 1; }; [ ! -s "$work/err" ] || { cat "$work/err"; exit 1; }; restic -r "$WR" ls latest | grep "^$E/" >"$work/got"
for f in repo/new repo/.worktrees/w/new orphan/d/own; do grep -qx "$E/$f" "$work/got"; done; if grep -q beside "$work/got"; then exit 1; fi; got | grep -qx "$W/chat/beside.md"
ALSO=$E/repo$'\n'$work/nowhere wrun; grep -qx "NOT COPIED, is not there: $work/nowhere" "$work/err"; restic -r "$WR" ls latest | grep -qx "$E/repo/new"; rm -rf "$E"; wrun; [ "$rc" = 0 ]
echo "ok: repositories in a folder elsewhere go along, and one that is not there is named"
# A version names the folders, not each file (309 versions with 295 562 names each could not be listed on fuji, 2026-12-31). One of the old kind stays
# readable, and the next one builds on it: the files lie at the same paths in both.
last() { restic -r "$WR" snapshots --json | jq -c 'max_by(.time)'; }
many=$W/chat/plain/many; mkdir "$many"; for i in $(seq 1 2000); do echo "$i" >"$many/a-file-with-some-name-$i"; done
restic -r "$WR" backup -q --tag work --host host --group-by host,tags --ignore-inode --files-from-raw <(find "$many" -type f -print0); old=$(last); [ "$(jq '.paths | length' <<<"$old")" = 2000 ]
wrun; [ "$rc" = 0 ] || { cat "$work/err"; exit 1; }; new=$(last); [ "$(jq -c .paths <<<"$new")" = "[\"$W\"]" ]; [ "$(jq -r .parent <<<"$new")" = "$(jq -r .id <<<"$old")" ]; [ "$(jq .summary.files_unmodified <<<"$new")" -ge 2000 ]
[ "$(stat -c %s "$WR/snapshots/$(jq -r .id <<<"$new")")" -lt 1000 ]; [ "$(stat -c %s "$WR/snapshots/$(jq -r .id <<<"$old")")" -gt 2000 ]
for v in "$old" "$new"; do rm -rf "$work/back"; restic -r "$WR" restore -q "$(jq -r .id <<<"$v")" --target "$work/back" --include "$many"; diff -r "$many" "$work/back$many"; done; rm -rf "$many" "$work/back"
ALSO=$work/elsewhere wrun; [ "$(last | jq -c .paths)" = "[\"$work/elsewhere\",\"$W\"]" ]; wrun
echo "ok: a version names its folders and stays small, and one that names every file is still read"
# Something vanishes between the list and the copy: that is work going on. The stand-in deletes it and then calls the real restic.
echo soon >"$W/chat/plain/soon"; mv "$work/bin/restic-work" "$work/bin/real-work"; wrap() { printf '#!%s\n[ "$1" != unlock ] || exec real-work "$@"\n%s\nexec real-work "$@"\n' "$BASH" "$1" >"$work/bin/restic-work"; chmod +x "$work/bin/restic-work"; }
wrap "rm -f '$W/chat/plain/soon'"; wrun; [ "$rc" = 0 ] || { cat "$work/err"; exit 1; }; grep -qx "gone during the copy: $W/chat/plain/soon" "$work/out"
echo "ok: a listed file that vanished during the copy is named and no alarm"
# A file that is there and cannot be read is an alarm, alone and beside one that vanished.
echo closed >"$W/chat/plain/closed"; chmod 0 "$W/chat/plain/closed"; wrap :; wrun; [ "$rc" = 3 ]; grep -q "NOT WHOLE" "$work/err"
echo soon >"$W/chat/plain/soon"; wrap "rm -f '$W/chat/plain/soon'"; wrun; [ "$rc" = 3 ]; rm -f "$W/chat/plain/closed"
# The words for one that vanishes while it is read; and the same words about a file that is still there, or that nobody listed.
say3() { wrap "echo 'error: open $1: no such file or directory' >&2; echo 'Warning: at least one source file could not be read' >&2; exit 3"; }
echo soon >"$W/chat/plain/soon"; say3 "$W/chat/plain/soon"; wrun; [ "$rc" = 3 ]; say3 "$W/chat/plain/never"; wrun; [ "$rc" = 3 ]
vanish() { wrap "rm -f '$W/chat/plain/soon'; $1 echo 'error: lstat $W/chat/plain/soon: no such file or directory' >&2; echo 'Warning: at least one source file could not be read' >&2; exit 3"; }
vanish ""; wrun; [ "$rc" = 0 ]
# rclone's word about its configuration comes with every run (8d35); with one that vanished it is still good, rclone's ERROR is not.
N='2026/12/28 11:52:09 NOTICE: Config file "/var/lib/x/.rclone.conf" not found - using defaults'
echo soon >"$W/chat/plain/soon"; vanish "echo 'rclone: $N' >&2;"; wrun; [ "$rc" = 0 ] || { cat "$work/err"; exit 1; }
echo soon >"$W/chat/plain/soon"; vanish "echo '$N' >&2;"; wrun; [ "$rc" = 0 ]
for e in 'rclone: 2026/12/28 11:52:09 ERROR : data/ab: Post request put error: no space left on device' 'rclone: 2026/12/28 11:52:09 ERROR : a NOTICE: in the text' 'NOTICE: nobody knows who says this'; do echo soon >"$W/chat/plain/soon"; vanish "echo '$e' >&2;"; wrun; [ "$rc" = 3 ]; done
wrap "echo 'rclone: $N' >&2; exit 3"; wrun; [ "$rc" = 3 ]
# A folder that vanished with what was listed in it (fuji, 2026-12-29); one that nobody listed, or that is still there, is an alarm.
said() { echo "echo 'error: stat $1: no such file or directory' >&2; echo 'Warning: at least one source file could not be read' >&2; exit 3"; }
mkdir -p "$W/chat/plain/dir"; echo a >"$W/chat/plain/dir/a"; wrap "rm -rf '$W/chat/plain/dir'; $(said "$W/chat/plain/dir")"; wrun; [ "$rc" = 0 ] || { cat "$work/err"; exit 1; }; grep -qx "gone during the copy: $W/chat/plain/dir" "$work/out"
wrap "$(said "$W/chat/nobody")"; wrun; [ "$rc" = 3 ]; wrap "$(said "$W/chat/plain")"; wrun; [ "$rc" = 3 ]
echo "ok: a folder that vanished with its files is no alarm, any other one is"
# Looking takes too long: the version comes all the same, with the names of the last whole look, and the run ends with 1.
wrap :; wrun; [ "$rc" = 0 ]; got | sort >"$work/whole"; LOOK=0 wrun; [ "$rc" = 1 ]; grep -q "^CUT: " "$work/err"; got | sort | diff "$work/whole" - ; wrun; [ "$rc" = 0 ]
echo "ok: a look that is cut keeps what it had"
# Cut again and again: each goes on where the one before stopped, so something new at the end of the list comes too. Only a whole one says so.
printf '#!%s\ncat >%s/tell.$1\n' "$BASH" "$work" >"$work/tell"; chmod +x "$work/tell"; export TELL=$work/tell; told() { rm -f "$work"/tell.*; "$@"; }
told wrun; [ -e "$work/tell.whole" ]; printf '#!%s\nsleep 0.2; exec env "$@"\n' "$BASH" >"$work/slow"; chmod +x "$work/slow"; echo new >"$W/chat/plain/after-all"; echo new >"$W/chat/clean/after-all"; n=0
slow() { rc=0; WORK=$W LIMIT=2000 AS=$work/slow LOOK=1 STAMP=$work/stamp bash -eu "$WORKRUN" >"$work/out" 2>"$work/err" || rc=$?; }
until got >"$work/got"; grep -q plain/after-all "$work/got" && grep -q clean/after-all "$work/got"; do n=$((n + 1)); [ "$n" -lt 15 ]; told slow; [ "$rc" = 1 ]; [ ! -e "$work/tell.whole" ]; [ "$(head -n 1 "$work/tell.part")" = "(cut)" ]; done
[ "$n" -gt 1 ]; rm "$W/chat/plain/after-all" "$W/chat/clean/after-all"; told wrun; [ "$rc" = 0 ]; [ -e "$work/tell.whole" ]; [ ! -e "$work/stamp/from" ]; TELL=false wrun; [ "$rc" = 1 ]
echo "ok: a cut look goes on where the last one stopped ($n runs), and only a whole one is told"
# The end is also 9 minutes after the start, however short the look was: here a slow search has used them up.
LATEST=0 told wrun; [ "$rc" = 1 ]; grep -q "^CUT: " "$work/err"; [ ! -e "$work/tell.whole" ]; told wrun; [ "$rc" = 0 ]
# Killed twice while it looks at the same repository: the third run leaves that out by name, copies the rest, and keeps what it knew of it.
got >"$work/got"; grep -q "chat/tree/sub/new file" "$work/got"; printf '#!%s\ncase "$*" in *"-C %s/chat/tree ls-files"*) kill -9 $PPID ;; esac; exec env "$@"\n' "$BASH" "$W" >"$work/hang"; chmod +x "$work/hang"
hang() { rc=0; WORK=$W LIMIT=2000 AS=$work/hang STAMP=$work/stamp bash -eu "$WORKRUN" >"$work/out" 2>"$work/err" || rc=$?; }
for i in 1 2; do printf %s "$W/chat/tree" >"$work/stamp/during"; [ "$i" = 1 ] || printf %s "$W/chat/tree" >"$work/stamp/stuck"; done
echo late >"$W/chat/plain/later"; told hang; [ "$rc" = 0 ]; grep -q "LEFT OUT FOR A DAY.*: $W/chat/tree$" "$work/err"; grep -qx "$W/chat/tree" "$work/tell.part"; [ ! -e "$work/tell.whole" ]; got >"$work/got"; grep -q plain/later "$work/got"; grep -q "chat/tree/sub/new file" "$work/got"
told wrun; [ "$rc" = 0 ]; grep -q "^NOT ALL IS COPIED" "$work/err"; [ -e "$work/tell.part" ]; grep -zq " $W/chat/tree$" "$work/stamp/skip"
# Each has its own day: an older one comes back, and the newer one stays out.
printf '%s %s\0' "$(date -d '-25 hours' +%s)" "$W/chat/tree" "$(date -d '-2 hours' +%s)" "$W/chat/clean" >"$work/stamp/skip"; told wrun; [ "$rc" = 0 ]; grep -q "^NOT ALL IS COPIED" "$work/err"; [ "$(cat "$work/tell.part")" = "$W/chat/clean" ]; rm "$work/stamp/skip"; told wrun; [ "$rc" = 0 ]; [ -e "$work/tell.whole" ]; rm "$W/chat/plain/later"
printf %s "$W/chat/tree" >"$work/stamp/during"; wrun; [ "$rc" = 0 ]; [ ! -e "$work/stamp/skip" ]; [ ! -e "$work/stamp/during" ]
echo "ok: a place where two looks were cut is left out for a day, by name"
# A file that a program writes anew is away for a moment: once more, and then it is in the version. Never there twice: an alarm.
echo anew >"$W/chat/plain/anew"; rm -f "$work/once"; wrap "[ -e '$work/once' ] || { touch '$work/once'; $(said "$W/chat/plain/anew"); }"; wrun; [ "$rc" = 0 ] || { cat "$work/err"; exit 1; }
grep -qx "away for a moment, and back: $W/chat/plain/anew" "$work/out"; got | grep -q chat/plain/anew; wrap "$(said "$W/chat/plain/anew")"; wrun; [ "$rc" = 3 ]; rm "$W/chat/plain/anew"
echo "ok: a file that was away for a moment is copied at the second try"
wrap 'exit 3'; wrun; [ "$rc" = 3 ]; wrap 'exit 1'; wrun; [ "$rc" = 1 ]; mv "$work/bin/real-work" "$work/bin/restic-work"
echo "ok: every other complaint of restic stays an alarm, and so does a 3 without a word"
# Gone between the look and the size: no alarm. Not to be looked at for another reason: an alarm, and the others are copied.
real=$(command -v find); echo soon >"$W/chat/plain/soon"; cat >"$work/bin/find" <<STUB
#!$BASH
case "\$PWD \$*" in
"$W "*"-files0-from - "*) if [ ! -e "$work/first" ]; then : >"$work/first"; exec "$real" "\$@"; fi # the top folder comes first
  if [ -e "$work/deny" ]; then "$real" "\$@"; echo "find: '$W/chat/plain/soon': Permission denied" >&2; exit 1; fi; rm -f "$W/chat/plain/soon" ;;
esac
exec "$real" "\$@"
STUB
chmod +x "$work/bin/find"; hash -r
wrun; [ "$rc" = 0 ]; grep -q "gone before the copy, in .*plain/soon" "$work/out"
echo soon >"$W/chat/plain/soon"; : >"$work/deny"; wrun; [ "$rc" = 0 ]; grep -q "^NOT ALL IS COPIED" "$work/err"; grep -q "NOT COPIED, cannot be looked at, in .*plain/soon" "$work/err"; got | grep -q "chat/beside.md"; rm "$work/bin/find" "$work/deny" "$W/chat/plain/soon"; hash -r
mkdir -p "$W/.aside/x"; git init -q "$W/.aside/x/r"; echo broken >"$W/.aside/x/r/.git/HEAD"; echo a >"$W/.aside/x/f"; wrun; [ "$rc" = 0 ]; ! got | grep -q aside; grep -q "ONLY AT NIGHT, no chat's folder: $W/.aside" "$work/out"; rm -rf "$W/.aside"
# A repository that is deleted between the search and git's turn is gone, not damaged (5 runs on fuji, 2026-12-29). The others are copied.
git init -q "$W/chat/short"; echo x >"$W/chat/short/new"; printf '#!%s\ncase "$*" in *"-name .git -print0"*) "%s" "$@"; rm -rf "%s"; exit ;; esac\nexec %s "$@"\n' "$BASH" "$real" "$W/chat/short" "$real" >"$work/bin/find"; chmod +x "$work/bin/find"; hash -r
wrun; [ "$rc" = 0 ] || { cat "$work/err"; exit 1; }; grep -qx "gone before the copy: $W/chat/short" "$work/out"; got | grep -q "chat/beside.md"; rm "$work/bin/find"; hash -r
echo "ok: a repository that was deleted meanwhile is no alarm"
printf '#!%s\ncase "$PWD $*" in "%s "*"-files0-from - "*) kill -9 $$ ;; esac\nexec %s "$@"\n' "$BASH" "$W" "$real" >"$work/bin/find"; chmod +x "$work/bin/find"; hash -r
told wrun; [ "$rc" = 1 ]; grep -q "NOT WHOLE, find ended with 137: $W" "$work/err"; [ ! -e "$work/tell.whole" ]; grep -qx "$W" "$work/tell.part"
printf '#!%s\ncase "$*" in *"-name .git -print0"*) exit 127 ;; esac\nexec %s "$@"\n' "$BASH" "$real" >"$work/bin/find"; wrun; [ "$rc" = 1 ]; grep -q "NOT WHOLE, find ended with 127: $W" "$work/err"; rm "$work/bin/find"; hash -r
echo "ok: a find that was killed or did not start is an alarm, never a good run with less in it"
# A failed find can leave a complete name and a fragment in the same batch.
git init -q "$W/chat/race"; echo saved >"$W/chat/race/recreated"
echo next >"$W/chat/plain/after-fragment"
cat >"$work/bin/find" <<STUB
#!$BASH
if [[ \$1 == -files0-from && \$2 == - && \$PWD == "$W/chat/race" ]]; then
  printf '%s/recreated\0%s/vanish' "\$PWD" "\$PWD"
  if [[ \$FAULT == kill ]]; then kill -KILL \$\$; fi
  echo 'find: memory exhausted' >&2; exit 1
fi
exec "$real" "\$@"
STUB
chmod +x "$work/bin/find"; hash -r
for mode in kill oom; do
  FAULT=$mode told wrun
  if [ "$mode" = kill ]; then [ "$rc" = 1 ]; else [ "$rc" = 0 ]; fi
  grep -qxF "$W/chat/race" "$work/tell.part"
  got >"$work/got"
  grep -qxF "$W/chat/race/recreated" "$work/got"
  grep -qxF "$W/chat/plain/after-fragment" "$work/got"
  ! grep -F '/vanish' "$work/got"
done
rm -rf "$W/chat/race"; rm "$work/bin/find" "$W/chat/plain/after-fragment"; hash -r
echo "ok: a killed or exhausted find cannot join two batch records"
echo "ok: what a move put aside is no work copy"
echo "ok: a file that is gone before the copy is no alarm, one that cannot be looked at is"
# A repository that is made after the search is none of the folders without git (2027-01-01: all 93 722 files of a clone were taken for new).
git -C "$W/chat/clean" tag -f t >/dev/null; printf '#!%s\ncase "$*" in *"-name .git -print0"*) "%s" "$@"; c=$?; git clone -q "%s" "%s" && echo mine >"%s/mine"; exit $c ;; esac\nexec %s "$@"\n' "$BASH" "$real" "$W/chat/clean" "$W/chat/plain/late" "$W/chat/plain/late" "$real" >"$work/bin/find"; chmod +x "$work/bin/find"; hash -r
wrun; [ "$rc" = 0 ] || { cat "$work/err"; exit 1; }; rm "$work/bin/find"; hash -r; got >"$work/got"; grep -qx "$W/chat/plain/late/mine" "$work/got"; if grep -qx "$W/chat/plain/late/stored" "$work/got"; then echo "a file of a commit"; exit 1; fi; grep -q "chat/beside.md" "$work/got"
# One that is being checked out has no index yet, and a lock. An old lock was left by a git that was killed: then all is copied.
mv "$W/chat/plain/late/.git/index" "$work/index"; : >"$W/chat/plain/late/.git/index.lock"; wrun; [ "$rc" = 0 ]; grep -qx "JUST BEING CHECKED OUT, its turn is in the next run: $W/chat/plain/late" "$work/out"; if got | grep -q "plain/late/"; then exit 1; fi
touch -d '-2 hours' "$W/chat/plain/late/.git/index.lock"; wrun; [ "$rc" = 0 ]; got | grep -qx "$W/chat/plain/late/stored"; rm -rf "$W/chat/plain/late"; wrun; [ "$rc" = 0 ]
echo "ok: a repository that is made during the look is no folder without git"
# What was edited last is looked at first, also when the last look was cut at an old place.
for g in old1 old2 zz-new; do git init -q "$W/dead/$g"; echo x >"$W/dead/$g/f"; done; find "$W/dead/old1" "$W/dead/old2" -exec touch -d '-9 days' {} +
printf '#!%s\ncase "$*" in *" ls-files "*) echo "$*" >>%s/order ;; esac; exec env "$@"\n' "$BASH" "$work" >"$work/log"; chmod +x "$work/log"
inorder() { : >"$work/order"; rc=0; WORK=$W LIMIT=2000 AS=$work/log STAMP=$work/stamp bash -eu "$WORKRUN" >"$work/out" 2>"$work/err" || rc=$?; [ "$rc" = 0 ]; grep -n "dead/$1 " "$work/order" | cut -d: -f1; }
printf %s "$W/dead/old1" >"$work/stamp/from"; new=$(inorder zz-new); [ "$new" -lt "$(grep -n "dead/old1 " "$work/order" | cut -d: -f1)" ]; [ "$new" -lt "$(grep -n "dead/old2 " "$work/order" | cut -d: -f1)" ]
[ "$(sort "$work/order" | uniq -d | wc -l)" = 0 ]
# An edit deep in an old one: the look after it knows its time, and from then on it goes before the others.
mkdir "$W/dead/old2/deep"; echo y >"$W/dead/old2/deep/g"; touch -d '-9 days' "$W/dead/old2"; wrun; [ "$(inorder old2)" -lt "$(grep -n "dead/old1 " "$work/order" | cut -d: -f1)" ]
touch -d "+2 days" "$W/dead/zz-new"; ALSO=$W/dead/old1 inorder old1 >/dev/null; [ "$(head -n 1 "$work/order" | grep -c "dead/old1 ")" = 1 ]; echo "ok: what was edited last goes first, each place once, and the folders elsewhere before all"
# A cut version says so, builds on the one before, and holds what was known (the log counts links too, restic does not). What is deleted meanwhile is not asked of restic.
wrun; whole=$(last); before=$(jq .summary.total_files_processed <<<"$whole"); rm -rf "$W/dead/old1"; LOOK=0 wrun; [ "$rc" = 1 ]; v=$(last); [ "$(jq -c '.tags | sort' <<<"$v")" = '["cut","work"]' ]; [ "$(jq -r .parent <<<"$v")" = "$(jq -r .id <<<"$whole")" ]
[ "$(jq .summary.total_files_processed <<<"$v")" = $((before - 1)) ]; if grep -q "gone during the copy" "$work/out"; then exit 1; fi; n=$(sed -n 's/^THIS VERSION: \([0-9]*\) files\. This look: 0 files.*/\1/p' "$work/out"); [ "$n" -ge $((before - 2)) ]; wrun; [ "$(last | jq -c .tags)" = '["work"]' ]
echo "ok: a version after a cut look has the tag cut, and the log names what the version holds"
# The sending has to fit in: after a slow one, or one that was killed, the look ends earlier. bash takes SECONDS from here.
echo 1 >"$work/stamp/sent"; SECONDS=200 wrun; [ "$rc" = 0 ]; echo 700 >"$work/stamp/sent"; SECONDS=200 wrun; [ "$rc" = 1 ]; grep -q "^CUT: " "$work/err"; [ "$(cat "$work/stamp/sent")" -lt 100 ]
echo 1 >"$work/stamp/sent"; echo 300 >"$work/stamp/sending"; SECONDS=200 wrun; [ "$rc" = 1 ]; grep -q "^CUT: " "$work/err"; [ ! -e "$work/stamp/sending" ]; wrun; [ "$rc" = 0 ]
# And no second time when that does not fit: the version is there, and the store hears the name.
echo anew >"$W/chat/plain/anew"; wrun; mv "$work/bin/restic-work" "$work/bin/real-work"; wrap "[ \$1 != backup ] || echo x >>$work/tries; $(said "$W/chat/plain/anew")"; : >"$work/tries"
SECONDS=530 TOTAL=560 LATEST=600 told wrun; [ "$(wc -l <"$work/tries")" = 1 ]; grep -q "^NO TIME FOR A SECOND TRY: 1 files" "$work/err"; grep -qx "$W/chat/plain/anew" "$work/tell.part"
# Thousands that vanish during the copy: sorted out at once, and not each of them in the log.
many=$W/chat/plain/many; mkdir "$many"; (cd "$many"; seq -f 'f%g' 1 4000 | xargs touch); wrap "rm -rf '$many'"; began=$SECONDS; wrun; [ "$rc" = 0 ] || { tail "$work/err"; exit 1; }; [ "$((SECONDS - began))" -lt 60 ]; grep -qx "gone during the copy: 3980 more" "$work/out"
mv "$work/bin/real-work" "$work/bin/restic-work"; rm -rf "$W/dead" "$W/chat/plain/anew"; wrun; [ "$rc" = 0 ]; echo "ok: the sending always has its time, and thousands of vanished files cost none"
# A worktree whose repository is gone (8d35: 9 on fuji failed every run): like a folder without git, with the same limits.
git init -q "$work/main"; git -C "$work/main" commit -q --allow-empty -m x; git -C "$work/main" worktree add -q "$W/chat/orphan" -b orphan; mv "$work/main" "$work/main-gone"
echo mine >"$W/chat/orphan/own"; mkdir -p "$W/chat/orphan/target" "$W/chat/orphan/c" "$W/chat/orphan/node_modules"; echo no >"$W/chat/orphan/target/out"; echo no >"$W/chat/orphan/node_modules/m"; echo no >"$W/chat/orphan/c/cached"; echo "Signature: 8a477f597d28d172789f06886806bc55" >"$W/chat/orphan/c/CACHEDIR.TAG"; head -c 3000 /dev/urandom >"$W/chat/orphan/big"
git init -q "$W/chat/orphan/inner"; echo in >"$W/chat/orphan/inner/new"
wrun; [ "$rc" = 0 ] || { cat "$work/err"; exit 1; }; grep -qx "ITS REPOSITORY IS GONE, copied like a folder without git: $W/chat/orphan" "$work/out"; got >"$work/got"
for f in own inner/new; do [ "$(grep -cxF "$W/chat/orphan/$f" "$work/got")" = 1 ]; done; if grep -qE "orphan/(target/out|c/cached|node_modules/m|big)" "$work/got"; then exit 1; fi
for f in target c node_modules; do grep -qx "LEFT OUT, made again: $W/chat/orphan/$f" "$work/out"; done; grep -q "ONLY AT NIGHT.*orphan/big" "$work/out"
echo "ok: a worktree whose repository is gone is copied without git, named, and no alarm"
# A clone inside a work copy with a damaged .git, in a folder that the outer one ignores (8d35: git answered for the outer one, code 0).
mkdir -p "$W/chat/tree/build/dmg"; git init -q "$W/chat/tree/build/dmg"; echo mine >"$W/chat/tree/build/dmg/own"; wrun; [ "$rc" = 0 ]; got | grep -qx "$W/chat/tree/build/dmg/own"
rm "$W/chat/tree/build/dmg/.git/HEAD"; wrun; [ "$rc" = 0 ]; grep -q "^NOT ALL IS COPIED" "$work/err"; grep -q "its .git is damaged: $W/chat/tree/build/dmg: git answers for $W/chat/tree$" "$work/err"; grep -qx "$W/chat/tree/build/dmg" "$work/tell.part"; got | grep -q "chat/beside.md"; rm -rf "$W/chat/tree/build/dmg"
echo "ok: a damaged clone inside a work copy is named, and the rest is a good run"
# A bare clone in a folder of its own has no files and is no damage; a file beside its .git is copied. And without a store to tell, a named place is red.
git init -q "$W/chat/bare"; git -C "$W/chat/bare" config core.bare true; told wrun; [ "$rc" = 0 ] || { cat "$work/err"; exit 1; }; [ -e "$work/tell.whole" ]; grep -q "^A BARE CLONE.*: $W/chat/bare$" "$work/out"
echo mine >"$W/chat/bare/own"; wrun; [ "$rc" = 0 ]; got | grep -qx "$W/chat/bare/own"; rm "$W/chat/bare/.git/HEAD"; (unset TELL; wrun; [ "$rc" = 1 ]); wrun; [ "$rc" = 0 ]; grep -qx "$W/chat/bare" "$work/tell.part"; rm -rf "$W/chat/bare"
echo "ok: a bare clone is no damage, and what lies beside it is copied"
# One that git calls bare though it was checked out: named, since a target that is in git is left out there.
git init -q "$W/chat/bare"; echo mine >"$W/chat/bare/own"; git -C "$W/chat/bare" add own; git -C "$W/chat/bare" config core.bare true; told wrun; [ "$rc" = 0 ]; grep -q "^NOT ALL COPIED, git calls it bare.*: $W/chat/bare$" "$work/err"; grep -qx "$W/chat/bare" "$work/tell.part"; got | grep -qx "$W/chat/bare/own"; rm -rf "$W/chat/bare"
# A folder that git may not open: git warns and ends with 0, new and in a commit alike.
git init -q "$W/chat/lock"; mkdir "$W/chat/lock/shut" "$W/chat/lock/in git"; echo a >"$W/chat/lock/shut/f"; echo b >"$W/chat/lock/in git/f"; git -C "$W/chat/lock" add "in git"; git -C "$W/chat/lock" commit -qm x; echo open >"$W/chat/lock/open"
chmod 000 "$W/chat/lock/shut" "$W/chat/lock/in git"; told wrun; chmod 700 "$W/chat/lock/shut" "$W/chat/lock/in git"
[ "$rc" = 0 ]; for f in shut "in git"; do grep -q "^NOT COPIED, git cannot look at it: $W/chat/lock/$f: Permission denied$" "$work/err"; grep -qx "$W/chat/lock/$f" "$work/tell.part"; done; [ ! -e "$work/tell.whole" ]; got | grep -qx "$W/chat/lock/open"
told wrun; [ "$rc" = 0 ]; [ -e "$work/tell.whole" ]; got | grep -qx "$W/chat/lock/shut/f"; rm -rf "$W/chat/lock"
echo "ok: a folder that git may not open is named and told, the rest is copied"
# unlock fails, the copy does not: it is made, and the run ends with 1 and says what was wrong.
mv "$work/bin/restic-work" "$work/bin/real-work"; printf '#!%s\n[ "$1" != unlock ] || { echo "Fatal: no unlock today" >&2; exit 1; }\nexec real-work "$@"\n' "$BASH" >"$work/bin/restic-work"; chmod +x "$work/bin/restic-work"
n=$(restic -r "$WR" snapshots --json | jq length); wrun; [ "$rc" = 1 ]; grep -q "STALE LOCKS could not be looked for.*the copy goes on" "$work/err"; if grep -q "NOTHING WAS COPIED" "$work/err"; then exit 1; fi; [ "$(restic -r "$WR" snapshots --json | jq length)" = $((n + 1)) ]
mv "$work/bin/real-work" "$work/bin/restic-work"; echo "ok: when unlock fails the copy is made all the same, and the run ends with 1"
# The last commit cannot be read: its object is gone, or the branch's file is damaged. A new and empty repository is no fault.
git init -q "$W/chat/headless"; git -C "$W/chat/headless" commit -q --allow-empty -m x; h=$(git -C "$W/chat/headless" rev-parse HEAD); echo work >"$W/chat/headless/new"; git init -q "$W/chat/fresh"; echo first >"$W/chat/fresh/file"; wrun; [ "$rc" = 0 ] || { cat "$work/err"; exit 1; }; got | grep -qx "$W/chat/fresh/file"
rm -f "$W/chat/headless/.git/objects/${h:0:2}/${h:2}"; wrun; [ "$rc" = 0 ]; grep -q "^NOT ALL IS COPIED" "$work/err"; grep -q "ITS LAST COMMIT CANNOT BE READ.*: $W/chat/headless$" "$work/err"
: >"$W/chat/headless/.git/$(git -C "$W/chat/headless" symbolic-ref HEAD)"; wrun; [ "$rc" = 0 ]; grep -q "^NOT ALL IS COPIED" "$work/err"; grep -q "ITS LAST COMMIT CANNOT BE READ.*: $W/chat/headless$" "$work/err"; if grep -q "chat/fresh" "$work/err"; then exit 1; fi; rm -rf "$W/chat/headless" "$W/chat/fresh"
echo "ok: a repository whose last commit cannot be read is named, a new and empty one is not"
# An unborn HEAD whose name is also a directory of branches. Its linked checkout has work too.
parent=$W/chat/parent; linked=$W/chat/linked
git init -q -b scratch/topic "$parent"; git -C "$parent" commit -q --allow-empty -m base
git -C "$parent" symbolic-ref HEAD refs/heads/scratch
git -C "$parent" worktree add -q "$linked" scratch/topic
for d in "$parent" "$linked"; do echo staged >"$d/staged"; git -C "$d" add staged; echo new >"$d/new"; done
told wrun; [ "$rc" = 0 ]; [ -e "$work/tell.whole" ]; [ ! -e "$work/tell.part" ]; got >"$work/got"
for d in "$parent" "$linked"; do for f in staged new; do grep -Fxq "$d/$f" "$work/got"; done; done
echo "ok: an unborn branch with child branches and its linked checkout both contribute staged and new files"
# A packed branch with a missing commit, a symbolic branch without its target, and a dangling symlink.
packed=$W/chat/packed; git init -q -b packed "$packed"; git -C "$packed" commit -q --allow-empty -m x
h=$(git -C "$packed" rev-parse HEAD); git -C "$packed" pack-refs --all; rm "$packed/.git/objects/${h:0:2}/${h:2}"
git init -q -b alias "$W/chat/alias"; git -C "$W/chat/alias" symbolic-ref refs/heads/alias refs/heads/missing
git init -q -b dangling "$W/chat/dangling"; ln -s missing "$W/chat/dangling/.git/refs/heads/dangling"
told wrun; [ "$rc" = 0 ]; [ ! -e "$work/tell.whole" ]
for d in packed alias dangling; do grep -Fxq "$W/chat/$d" "$work/tell.part"; done
rm -rf "$parent" "$linked" "$packed" "$W/chat/alias" "$W/chat/dangling"
echo "ok: missing packed commit, broken symbolic branch and dangling ref link all raise the alarm"
# A repository that git cannot read (8d35: it was skipped with code 0).
printf 'broken' >"$W/chat/clean/.git/HEAD"; wrun; [ "$rc" = 0 ]; grep -q "^NOT ALL IS COPIED" "$work/err"; grep -qE "NOT COPIED, (git cannot read it|its .git is damaged): $W/chat/clean: .+" "$work/err"; got | grep -q "chat/beside.md"
echo "ok: a repository that git cannot read is named with git's words, and the others are copied"
# Nothing to copy at all: a version all the same, or the store would alarm. And no version of the night is touched.
rm -rf "$W/chat"; rm "$W/top.md"; n=$(restic -r "$WR" snapshots --json | jq length); h=$(restic -r "$REPO" snapshots --json | jq length); wrun; [ "$rc" = 0 ]; [ "$(restic -r "$WR" snapshots --json | jq length)" = $((n + 1)) ]; [ "$(restic -r "$REPO" snapshots --json | jq length)" = "$h" ]
echo "ok: a version comes also when all is committed, and the nightly store is not touched"
# Thinning of these: one an hour for 2 days, one a day for 30.
export REPO=$work/thinwork OWNER=$(id -un); restic -r "$REPO" init -q
for m in $(seq 15 15 600) $(seq 2880 360 7200); do restic -r "$REPO" backup -q --tag work --host host --time "$(date -d "-$m minutes" '+%F %T')" "$work/other"; done
printf test | TAG=work KEEP="--keep-within-hourly 2d --keep-within-daily 30d" bash -eu "$THIN" --doubles-seen --really >/dev/null; n=$(restic -r "$REPO" snapshots --json | jq length); [ "$n" -ge 13 ] && [ "$n" -le 18 ] || { echo "$n left"; exit 1; }
echo "ok: the 15-minute versions thin out to one an hour, then one a day ($n of 53 stay)"
export REPO=$work/repo
# Thinning, in a store of its own with made-up dates.
export REPO=$work/thin OWNER=$(id -un); restic -r "$REPO" init -q
one() { restic -r "$REPO" backup -q --tag "${2:-home}" --host host --time "$1" "$SNAPSHOTS/home.1/d/1"; }
count() { restic -r "$REPO" snapshots --json | jq length; }
thin() { printf test | bash -eu "$THIN" "$@"; } # as sops gives it: without a line break
export KEEP="--keep-daily 3"
for i in $(seq 1 6); do one "$(date -d "-$i days" '+%F 10:05:00')"; done
# A test copy, later on the same day: it is no second version of that night, and nothing makes it stay instead.
one "$(date -d '-1 days' '+%F 11:00:00')" test
thin >"$work/dry"; [ "$(count)" = 7 ]; grep -q "Nothing was changed" "$work/dry"
one "$(date -d '+20 days' '+%F 10:05:00')"; if thin --really --doubles-seen 2>"$work/err"; then exit 1; fi; grep -q "in the future" "$work/err"; [ "$(count)" = 8 ]
restic -r "$REPO" forget -q "$(restic -r "$REPO" snapshots --json | jq -r 'max_by(.time).id')"
one "$(date -d '-2 days' '+%F 12:00:00')"; if thin --really 2>"$work/err"; then exit 1; fi; grep -q "more than one version" "$work/err"; [ "$(count)" = 8 ]
thin --really --doubles-seen >/dev/null; [ "$(count)" = 4 ]; [ "$(restic -r "$REPO" snapshots --tag home --json | jq length)" = 3 ]
# It breaks off in the middle: what root wrote belongs to the account all the same.
mkdir "$work/broken"; real=$(command -v restic)
printf '#!%s\ncase " $* " in *" --prune "*) exit 1 ;; esac\nexec %s "$@"\n' "$BASH" "$real" >"$work/broken/restic"
printf '#!%s\necho "$*" >>%s/chown\n' "$BASH" "$work" >"$work/broken/chown"; chmod +x "$work"/broken/*
if PATH=$work/broken:$PATH thin --really --doubles-seen >/dev/null 2>&1; then exit 1; fi; [ "$(cat "$work/chown")" = "-R $OWNER: $REPO" ]
if bash -eu "$THIN" </dev/null 2>"$work/err"; then exit 1; fi; grep -q "no password" "$work/err"
# The wrapper around restic: a store that does not answer is asked again; what restic said and how it ended stays the same.
printf '#!%s\necho x >>%s/tries; n=$(wc -l <%s/tries); echo "out $n"; [ "$n" -ge "$GOOD" ] || { echo "Fatal: unable to open repository at rclone:: exit status 255" >&2; exit 1; }; echo word >&2; exit "$1"\n' "$BASH" "$work" "$work" >"$work/busy"; chmod +x "$work/busy"
busy() { rm -f "$work/tries"; rc=0; GOOD=$1 WAITS="0 0" "$PATIENT" "$work/busy" "$2" >"$work/out" 2>"$work/err" || rc=$?; }
busy 3 0; [ "$rc" = 0 ]; grep -qx word "$work/err"; [ "$(wc -l <"$work/tries")" = 3 ]; busy 9 0; [ "$rc" = 1 ]; [ "$(wc -l <"$work/tries")" = 3 ]; for e in 1 3; do busy 1 "$e"; [ "$rc" = "$e" ]; [ "$(wc -l <"$work/tries")" = 1 ]; [ "$(cat "$work/out")" = "out 1" ]; done
echo "ok: a store that does not answer is asked again, and nothing else is"
echo "ok: a thinning that breaks off gives the files back to their owner, and without a password nothing starts"
if thin --other 2>/dev/null; then exit 1; fi
echo "ok: thinning stops at a future date and at two on one day, shows first, and then does it"
