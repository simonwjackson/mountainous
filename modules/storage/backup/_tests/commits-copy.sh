# commits-copy.py against commits-store.sh, with a stand-in for ssh. COPY and STORE are the two sides, FRESH the alarm.
set -eu -o pipefail
work=$(mktemp -d); export HOME=$work GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t
export TOP=$work/top STATE_DIRECTORY=$work/state HOSTS="far.example other.example" TO=ssh://store@there SSH=$work/ssh; mkdir "$TOP" "$STATE_DIRECTORY"
printf '#!%s\n[ ! -e %s/off ] || exit 255\nSSH_ORIGINAL_COMMAND="${@: -1}" exec %s\n' "$BASH" "$work" "$STORE" >"$SSH"; chmod +x "$SSH"
R=$work/roots; mkdir -p "$R/one" "$R/two" "$work/elsewhere"; export ROOTS="$R/one $R/two" SKIP="$R/two/nix"
run() { rc=0; rm -f "$TOP/.good"; python3 "$COPY" >"$work/out" 2>"$work/err" || rc=$?; }
has() { [ "$(git -C "$TOP$1.git" cat-file -t "$2")" = commit ]; }
good() { run; [ "$rc" = 0 ] && [ -e "$TOP/.good" ] || { cat "$work/out" "$work/err"; exit 1; }; }
says() { grep -q "$1" "$work/out" || { echo "wanted: $1"; cat "$work/out"; exit 1; }; }
c() { echo "$2" >"$1/$2"; git -C "$1" add -A; git -C "$1" commit -qm "$2"; }
A=$R/one/a; B=$TOP$A.git; git init -q -b main "$A"; c "$A" first; git -C "$A" switch -qc unlanded; c "$A" third; git -C "$A" tag -a v1 -m v1; git -C "$A" switch -q main; c "$A" second
git -C "$A" worktree add -q --detach "$R/two/wt" main; c "$R/two/wt" loose; for s in older newer; do echo $s >"$A/first"; git -C "$A" stash -q; done; older=$(git -C "$A" rev-parse 'stash@{1}')
good; says "1 had news, 1 sent, 0 bad"; good; says "0 had news, 0 sent"
echo "ok: a repository without a remote goes over once, and where nothing moved nothing runs"
c "$R/two/wt" more; loose=$(git -C "$R/two/wt" rev-parse HEAD); good; says "1 sent"; [ "$(git -C "$B" cat-file -t "$loose")" = commit ]; echo "ok: a commit on a detached HEAD goes over"
# Rewritten and deleted here: the old tips stay there, and from here nobody can touch them.
old=$(git -C "$A" rev-parse main); gone=$(git -C "$A" rev-parse unlanded); git -C "$A" commit -q --amend -m again; git -C "$A" branch -qD unlanded; good
[ "$(git -C "$B" rev-parse "refs/kept/heads/main/${old:0:16}")" = "$old" ]; [ "$(git -C "$B" rev-parse "refs/kept/heads/unlanded/${gone:0:16}")" = "$gone" ]; if git -C "$B" rev-parse -q --verify refs/heads/unlanded; then exit 1; fi
if GIT_SSH_COMMAND=$SSH git -C "$A" push -q "$TO$A.git" ":refs/kept/heads/main/${old:0:16}" 2>/dev/null; then exit 1; fi; if GIT_SSH_COMMAND=$SSH git ls-remote "$TO$A.git" >/dev/null 2>&1; then exit 1; fi
if SSH_ORIGINAL_COMMAND="rm -rf $TOP" "$STORE" 2>/dev/null || SSH_ORIGINAL_COMMAND="git-receive-pack '/../x.git'" "$STORE" 2>/dev/null </dev/null; then exit 1; fi; [ -e "$B/refs/kept/heads/main/${old:0:16}" ]
echo "ok: what is rewritten or deleted stays on the other side, out of reach"
# What a named host has needs no copy. (A tag beside every remote branch does: git does not say whose it is.)
git init -q -b main "$work/elsewhere/far"; c "$work/elsewhere/far" f1; git clone -q "$work/elsewhere/far" "$R/one/b"; git -C "$R/one/b" remote set-url origin git@far.example:b
mkdir "$R/two/nix"; git init -q "$R/two/nix/x"; c "$R/two/nix/x" cached; good; says "2 repositories, 1 had news, 0 sent"; c "$R/one/b" mine; good; says "1 had news, 1 sent"
echo "ok: one with a far remote goes over only once it has a commit of its own"
# 391b's cases (2026-12-29): each left a commit without a copy, and the run said good.
git clone -q "$A" "$R/two/x" 2>/dev/null; git -C "$A" remote add x "$R/two/x"; git -C "$A" fetch -q x; good; has "$R/two/x" "$(git -C "$R/two/x" rev-parse HEAD)"; git -C "$A" remote remove x
git -C "$R/two/x" switch -qc work; c "$R/two/x" done; w=$(git -C "$R/two/x" rev-parse HEAD); git -C "$R/two/x" push -q origin work 2>/dev/null; git -C "$A" branch -qD work; good; has "$R/two/x" "$w"
echo "ok: a remote on this machine is no second copy"
# What was done here is held only by the main branch there: another one can be deleted, and git here would not know.
git clone -q "$work/elsewhere/far" "$R/one/h"; git -C "$R/one/h" remote set-url origin git@far.example:x; git -C "$R/one/h" switch -qc pr; c "$R/one/h" pr1; git -C "$R/one/h" update-ref refs/remotes/origin/pr pr; good; says "1 sent"; has "$R/one/h" "$(git -C "$R/one/h" rev-parse pr)"
git -C "$R/one/h" update-ref refs/remotes/origin/main pr; good; says "1 had news, 0 sent"; rm -rf "$R/one/h" "$TOP$R/one/h.git"; echo "ok: a branch that is pushed and not in main there goes over"
for u in simon@unzen:x ssh://simon@zao/x git@github.example:x; do git clone -q "$work/elsewhere/far" "$R/one/h"; git -C "$R/one/h" remote set-url origin "$u"; good; says "1 sent"; rm -rf "$R/one/h" "$TOP$R/one/h.git"; done
git clone -q "$work/elsewhere/far" "$R/one/h"; git -C "$R/one/h" remote set-url origin git@far.example:x; git -C "$R/one/h" remote set-url --push origin simon@unzen:x; good; says "1 sent"; rm -rf "$R/one/h"
echo "ok: only a named host counts, also for where a push goes"
git -C "$A" switch -qc t; c "$A" only; o=$(git -C "$A" rev-parse HEAD); git -C "$A" update-ref refs/keepme "$o"; git -C "$A" switch -q main; git -C "$A" branch -qD t; good; has "$A" "$o"; [ "$(git -C "$B" rev-parse refs/top/keepme)" = "$o" ]
echo "ok: a ref directly below refs/ goes over"
# A repository with refs of its own in the names that the store and this copy use (forgerie-rs had 27 in refs/kept, 2026-12-30): the store refused them,
# each run sent the whole as a file instead, until those were over the limit, and the stashes never went over.
K=$R/one/names; git init -q -b main "$K"; c "$K" base; for n in kept worktree-heads stashes top; do git -C "$K" update-ref "refs/$n/mine" "$(git -C "$K" commit-tree -p main -m "$n" 'main^{tree}')"; done
echo x >"$K/base"; git -C "$K" stash -q; git -C "$K" update-ref refs/alone main; good; says "1 sent, 0 bad"; if grep -q "COULD NOT" "$work/out"; then cat "$work/out"; exit 1; fi; [ ! -e "$TOP$K.git.files" ]
for n in kept worktree-heads stashes top; do [ "$(git -C "$TOP$K.git" rev-parse "refs/own-$n/mine")" = "$(git -C "$K" rev-parse "refs/$n/mine")" ]; done
s=$(git -C "$K" rev-parse stash); [ "$(git -C "$TOP$K.git" rev-parse "refs/stashes/${s:0:16}")" = "$s" ]; git -C "$TOP$K.git" rev-parse -q --verify refs/top/alone >/dev/null
echo "ok: a repository's own refs in the store's names go over under another name"
# A refused push names the ref, and after a good one the next failure is told again.
mkdir "$work/no"; printf '#!%s\nexit 1\n' "$BASH" >"$work/no/update"; chmod +x "$work/no/update"; mv "$SSH" "$SSH.real"
printf '#!%s\ncase "${@: -1}" in git-receive-pack*) exec git -c core.hooksPath=%s/no receive-pack %s;; esac; exec %s.real "$@"\n' "$BASH" "$work" "$TOP$K.git" "$SSH" >"$SSH.no"; chmod +x "$SSH.no"
for i in 1 2; do c "$K" "refused$i"; cp "$SSH.no" "$SSH"; good; says "COULD NOT BE PUSHED.*one/names.*rejected.*main -> main"; cp "$SSH.real" "$SSH"; c "$K" "fine$i"; good; has "$K" "$(git -C "$K" rev-parse HEAD)"; done; mv "$SSH.real" "$SSH"
rm -rf "$K" "$TOP$K.git" "$TOP$K.git.files"; : >"$TOP/.lost"; good; echo "ok: a refused push names the ref, and is told again after a good one"
good; says " 0 had news"; mv "$TOP" "$work/oldtop"; mkdir "$TOP"; good; says " 0 bad"; has "$A" "$o"; has "$R/two/x" "$w"; rm -rf "$TOP"; mv "$work/oldtop" "$TOP"; good; good; says " 0 had news"
echo "ok: a store that was lost gets everything again"
# One repository was lost there, and the store is the same: within a week it goes over again.
rm -rf "$B"; good; says " 0 had news"; [ ! -e "$B" ]; sed -i 's/ [0-9][0-9]*"/ 1"/g' "$STATE_DIRECTORY/seen.json"; good; has "$A" "$o"; good; says " 0 had news"; echo "ok: each goes over again once a week"
# A partial and a shallow clone lack what only their remote has.
far=$work/elsewhere/far; git -C "$far" config uploadpack.allowFilter true; echo f3 >"$far/f1"; git -C "$far" commit -qam f3
git clone -q --filter=blob:none "file://$far" "$R/one/part"; git clone -q --depth 1 "file://$far" "$R/one/thin"; for n in part thin; do git -C "$R/one/$n" remote set-url origin "git@far.example:$n"; c "$R/one/$n" "$n-own"; done; good; says "2 had news, 2 sent"
for n in part thin; do f=$(echo "$TOP$R/one/$n.git.files"/*); own=$(git -C "$R/one/$n" rev-parse HEAD); git clone -q "$far" "$work/$n" 2>/dev/null; sed '1,/^$/d' "$f" | git -C "$work/$n" index-pack --stdin >/dev/null; sed '/^$/,$d' "$f" | grep -q "^$own refs/heads/main$"; git -C "$work/$n" checkout -q "$own"; [ -e "$work/$n/$n-own" ] && [ "$(cat "$work/$n/f1")" = f3 ]; done
echo "ok: a partial and a shallow clone come back from their remote and the file"
# One old file content is lost: what is there goes over all the same, and the log names it.
git init -q -b main "$R/one/hole"; c "$R/one/hole" lost; c "$R/one/hole" kept; o=$(git -C "$R/one/hole" rev-parse main:lost); rm -f "$R/one/hole/.git/objects/${o:0:2}/${o:2}"; good; says "COULD NOT BE PUSHED.*one/hole"; [ -n "$(ls "$TOP$R/one/hole.git.files")" ]; [ "$(cat "$TOP/.lost")" = "$R/one/hole/.git" ]; good; says "0 had news"
git -C "$R/one/hole" tag -a v -m v; mkdir -p "$R/one/hole/.git/refs/remotes/x"; echo 1234567812345678123456781234567812345678 >"$R/one/hole/.git/refs/remotes/x/old"; git -C "$R/one/hole" update-ref refs/heads/main "$(git -C "$R/one/hole" commit-tree -p main -m later 'main^{tree}')"; good; says "1 sent"; if grep -q "COULD NOT" "$work/out"; then exit 1; fi; [ "$(wc -l <"$TOP/.lost")" = 1 ]
echo "ok: one with a lost object goes as a file, is told once, and a remote's branch that lost its commit stops nothing"
# Count actual pack invocations, without replacing Git's behavior.
mkdir "$work/pack-bin"; export PACK_LOG=$work/packs REAL_GIT=$(command -v git)
printf '#!%s\nfor arg; do [ "$arg" != pack-objects ] || echo pack >>"$PACK_LOG"; done\nexec "$REAL_GIT" "$@"\n' "$BASH" >"$work/pack-bin/git"; chmod +x "$work/pack-bin/git"
export PATH="$work/pack-bin:$PATH"; : >"$PACK_LOG"
P=$R/one/part; c "$P" more; export LIMIT=10; run
[ "$rc" = 1 ]; [ ! -s "$PACK_LOG" ]; grep -q 'over the limit' "$work/err"; [ "$(cat "$TOP/.bad")" = "$P/.git" ]
run; [ "$rc" = 1 ]; [ ! -s "$PACK_LOG" ]; unset LIMIT; good; [ "$(wc -l <"$PACK_LOG")" = 1 ]
# Positive room, but not enough for the pack. The next run must not pack again.
: >"$PACK_LOG"; c "$P" oversize; used=$(du -sb "$TOP$P.git.files"); export LIMIT=$(( ${used%%$'\t'*} + 1 ))
run; [ "$rc" = 1 ]; [ "$(wc -l <"$PACK_LOG")" = 1 ]; run; [ "$rc" = 1 ]; [ "$(wc -l <"$PACK_LOG")" = 1 ]
# An old refusal must not stop a retry when the objects could have changed.
python3 - "$STATE_DIRECTORY/seen.json" "$P/.git" <<'TEST'
import json, sys, time
path, repo = sys.argv[1:]
with open(path) as f: state = json.load(f)
state['sizes'][repo][4] = time.time() - 21601
with open(path, 'w') as f: json.dump(state, f)
TEST
: >"$PACK_LOG"; run; [ "$rc" = 1 ]; [ "$(wc -l <"$PACK_LOG")" = 1 ]
need=$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["sizes"][sys.argv[2]][3])' "$STATE_DIRECTORY/seen.json" "$P/.git")
LIMIT=$(( ${used%%$'\t'*} + need )) good
[ "$(wc -l <"$PACK_LOG")" = 2 ]; : >"$PACK_LOG"
c "$P" larger; LIMIT=1 run; [ "$rc" = 1 ]; [ "$(wc -l <"$PACK_LOG")" = 0 ]
used=$(du -sb "$TOP$P.git.files"); LIMIT=$(( ${used%%$'\t'*} + 1 )); run; [ "$rc" = 1 ]; [ "$(wc -l <"$PACK_LOG")" = 1 ]
mv "$P" "$work/replaced"; git clone -q --depth 1 "file://$far" "$P"; c "$P" replacement
run; [ "$rc" = 1 ]; [ "$(wc -l <"$PACK_LOG")" = 2 ]; unset LIMIT; good; [ ! -e "$TOP/.bad" ]; echo 'ok: quota preflight, size memory, replacement and recovery'
odd=$R/one/$'line\nbreak'; git init -q -b main "$odd"; c "$odd" content
: >"$PACK_LOG"; run; [ "$rc" = 1 ]; [ ! -s "$PACK_LOG" ]; grep -q 'path contains a control character' "$work/err"; ! grep -q 'over the limit' "$work/err"
rm -rf "$odd"; good; echo 'ok: a control character is reported as a path refusal, not quota'
# One that cannot be read, or a store that does not answer: no word "good", and every run tries again.
git init -q -b main "$R/one/bad"; c "$R/one/bad" x; mv "$R/one/bad/.git/objects" "$work/objects"; mkdir "$R/one/bad/.git/objects"; c "$A" next
run; [ "$rc" = 1 ]; [ ! -e "$TOP/.good" ]; says "1 sent, 1 bad"; grep -q "ITS COMMITS ARE NOT COPIED: $R/one/bad/.git" "$work/err"; rm -r "$R/one/bad/.git/objects"; mv "$work/objects" "$R/one/bad/.git/objects"; good; says "1 had news, 1 sent"
export WAITS="0 0"; touch "$work/off"; run; [ "$rc" != 0 ]; c "$A" unsent; run; [ "$rc" = 1 ]; rm "$work/off"; good; says "1 sent"; echo "ok: a failure is tried again each time, and holds up no other"
# The store is busy for a moment: at the start, and in the middle of a run.
for n in 1 2; do c "$A" "busy$n"; mv "$SSH" "$SSH.real"; printf '#!%s\necho x >>%s/calls; [ "$(wc -l <%s/calls)" != %s ] || exit 255; exec %s.real "$@"\n' "$BASH" "$work" "$work" "$n" "$SSH" >"$SSH"; chmod +x "$SSH"; : >"$work/calls"; good; says "1 sent, 0 bad"; mv "$SSH.real" "$SSH"; has "$A" "$(git -C "$A" rev-parse HEAD)"; done
echo "ok: a store that is busy for a moment fails nothing"
# What the alarm says.
mkdir "$work/said" "$work/bin"; printf '#!%s\n[ ! -e %s/no-notify ] || exit 1\necho "$@" >>%s/told\n' "$BASH" "$work" "$work" >"$work/bin/notify"; chmod +x "$work/bin/notify"
fresh() { rc=0; : >"$work/told"; STATE_DIRECTORY=$work/said PATH=$work/bin:$PATH bash -e "$FRESH" || rc=$?; }
touch "$TOP/.whole"; : >"$TOP/.lost"; fresh; [ "$rc" = 0 ]; [ ! -s "$work/told" ]
printf '/r/current/.git\n' >"$TOP/.bad"
touch "$work/no-notify"; fresh; [ "$rc" = 1 ]; [ ! -e "$work/said/commits" ]; rm "$work/no-notify"
fresh; [ "$rc" = 1 ]; grep -q '/r/current/.git' "$work/told"; fresh; [ "$rc" = 1 ]; [ ! -s "$work/told" ]; rm "$TOP/.bad"; fresh; [ "$rc" = 0 ]; [ ! -s "$work/told" ]
touch -d '-40 min' "$TOP/.good"; fresh; [ "$rc" = 1 ]; grep -q "No run came to its end" "$work/told"; fresh; [ "$rc" = 1 ]; [ ! -s "$work/told" ]; rm "$work/said/commits"
printf '/r/%s/.git\n' 1 2 3 4 >"$TOP/.bad"; fresh; grep -q "Commits of 4 repositories.*/r/1/.git /r/2/.git /r/3/.git and 1 more" "$work/told"; touch "$TOP/.good"; rm "$TOP/.bad"
touch -d '-4 hours' "$TOP/.whole"; fresh; [ "$rc" = 1 ]; grep -q "Not all uncommitted work" "$work/told"; SSH_ORIGINAL_COMMAND=whole "$STORE"; echo /r/hole >"$TOP/.lost"; fresh; [ "$rc" = 0 ]; grep -q "/r/hole" "$work/told"; fresh; [ ! -s "$work/told" ]
touch -d '-4 hours' "$TOP/.whole"; printf '/r/x\n' | SSH_ORIGINAL_COMMAND=part "$STORE"; fresh; [ "$rc" = 1 ]; grep -q "could not be read for 3 hours.*: /r/x\." "$work/told"; SSH_ORIGINAL_COMMAND=whole "$STORE"; [ ! -e "$TOP/.part" ]
touch -d '-4 hours' "$TOP/.whole"; rm -f "$work/said/work"; printf '(cut)\n/r/x\n' >"$TOP/.part"; fresh; grep -q "no look came to its end.*could not be read: /r/x\." "$work/told"; if grep -qE "all else|\(cut\)" "$work/told"; then exit 1; fi; rm "$work/said/work"; echo '(cut)' >"$TOP/.part"; fresh; grep -q "can be missing. On fuji" "$work/told"; SSH_ORIGINAL_COMMAND=whole "$STORE"
# The weekly look: whole at first; one with a lost object is named.
bash -e "$FSCK" >/dev/null; [ ! -s "$TOP/.broken" ]; cp -a "$TOP$R/two/x.git" "$work/keep"; find "$TOP$R/two/x.git/objects" -type f ! -path '*/info/*' | sort | head -n 1 | { read -r f; chmod u+w "$f"; : >"$f"; }
rc=0; bash -e "$FSCK" >/dev/null || rc=$?; [ "$rc" = 1 ]; grep -qx ".$R/two/x.git" "$TOP/.broken"; fresh; grep -q "damaged.*two/x.git" "$work/told"; rm -rf "$TOP$R/two/x.git"; mv "$work/keep" "$TOP$R/two/x.git"; bash -e "$FSCK" >/dev/null; fresh; [ "$rc" = 0 ]; echo "ok: a damaged copy is found and told"
echo "ok: the alarm says whether nothing came or which fail, when no look was whole, and a lost object once"
# The disk is lost.
git -C "$A" show-ref | grep -vE "refs/(stash|keepme)$" >"$work/refs"; rm -rf "$R" "$STATE_DIRECTORY"; git -C "$B" fsck --full --strict >/dev/null 2>&1; git -C "$B" show-ref | grep -vE 'refs/(kept|stashes|worktree-heads|top)/' | diff - "$work/refs"
git clone -q --no-local "$B" "$work/back"; [ -e "$work/back/unsent" ]; git -C "$work/back" fetch -q origin '+refs/*:refs/copy/*'; [ "$(git -C "$work/back" show "$loose:more")" = more ]; [ "$(git -C "$work/back" show "$older:first")" = older ]; git -C "$work/back" for-each-ref | grep -q "$loose commit.refs/copy/worktree-heads/"
echo "ok: a repository that lost its disk is back from the other side: branches, tags, stashes and the detached HEAD"
rm -rf "$work"
