# commits-copy.py against commits-store.sh, with a stand-in for ssh. COPY and STORE are the two sides.
set -eu -o pipefail
work=$(mktemp -d); export HOME=$work GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t
export TOP=$work/top STATE_DIRECTORY=$work/state NAME=host TO=ssh://store@there SSH=$work/ssh; mkdir "$TOP" "$STATE_DIRECTORY"
printf '#!%s\n[ ! -e %s/off ] || exit 255\nSSH_ORIGINAL_COMMAND="${@: -1}" exec %s\n' "$BASH" "$work" "$STORE" >"$SSH"; chmod +x "$SSH"
R=$work/roots; mkdir -p "$R/one" "$R/two" "$work/elsewhere"; export ROOTS="$R/one $R/two" SKIP="$R/two/nix"
run() { rc=0; rm -f "$TOP/.good"; python3 "$COPY" >"$work/out" 2>"$work/err" || rc=$?; }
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
# What another machine has, or a repository that is looked at here, needs no copy. (A tag beside every remote branch does: git does not say whose it is.)
git clone -q --no-tags "$A" "$R/two/clone" 2>/dev/null; git init -q -b main "$work/elsewhere/far"; c "$work/elsewhere/far" f1; git clone -q "$work/elsewhere/far" "$R/one/b"; git -C "$R/one/b" remote set-url origin git@far.example:b
mkdir "$R/two/nix"; git init -q "$R/two/nix/x"; c "$R/two/nix/x" cached; good; says "3 repositories, 2 had news, 0 sent"; c "$R/two/clone" own; c "$R/one/b" mine; good; says "2 had news, 2 sent"
echo "ok: a clone and one with a far remote go over only once they have a commit of their own"
# A partial and a shallow clone lack what only their remote has.
far=$work/elsewhere/far; git -C "$far" config uploadpack.allowFilter true; echo f3 >"$far/f1"; git -C "$far" commit -qam f3
git clone -q --filter=blob:none "file://$far" "$R/one/part"; git clone -q --depth 1 "file://$far" "$R/one/thin"; for n in part thin; do git -C "$R/one/$n" remote set-url origin "git@far.example:$n"; c "$R/one/$n" "$n-own"; done; good; says "2 had news, 2 sent"
for n in part thin; do f=$(echo "$TOP$R/one/$n.git.files"/*); own=$(git -C "$R/one/$n" rev-parse HEAD); git clone -q "$far" "$work/$n" 2>/dev/null; sed '1,/^$/d' "$f" | git -C "$work/$n" index-pack --stdin >/dev/null; sed '/^$/,$d' "$f" | grep -q "^$own refs/heads/main$"; git -C "$work/$n" checkout -q "$own"; [ -e "$work/$n/$n-own" ] && [ "$(cat "$work/$n/f1")" = f3 ]; done
echo "ok: a partial and a shallow clone come back from their remote and the file"
# One old file content is lost: what is there goes over all the same, and the log names it.
git init -q -b main "$R/one/hole"; c "$R/one/hole" lost; c "$R/one/hole" kept; o=$(git -C "$R/one/hole" rev-parse main:lost); rm -f "$R/one/hole/.git/objects/${o:0:2}/${o:2}"; good; says "COULD NOT BE PUSHED.*one/hole"; [ -n "$(ls "$TOP$R/one/hole.git.files")" ]; good; says "0 had news"
mkdir -p "$R/one/hole/.git/refs/remotes/x"; echo 1234567812345678123456781234567812345678 >"$R/one/hole/.git/refs/remotes/x/old"; c "$R/one/hole" later; good; says "1 sent"
echo "ok: one with a lost object goes as a file, and a remote's branch that lost its commit stops nothing"
# One that cannot be read, or a store that does not answer: no word "good", and every run tries again.
git init -q -b main "$R/one/bad"; c "$R/one/bad" x; mv "$R/one/bad/.git/objects" "$work/objects"; mkdir "$R/one/bad/.git/objects"; c "$A" next
run; [ "$rc" = 1 ]; [ ! -e "$TOP/.good" ]; says "1 sent, 1 bad"; grep -q "ITS COMMITS ARE NOT COPIED: $R/one/bad/.git" "$work/err"; rm -r "$R/one/bad/.git/objects"; mv "$work/objects" "$R/one/bad/.git/objects"; good; says "1 had news, 1 sent"
touch "$work/off"; run; [ "$rc" != 0 ]; c "$A" unsent; run; [ "$rc" = 1 ]; rm "$work/off"; good; says "1 sent"; echo "ok: a failure is tried again each time, and holds up no other"
# The disk is lost.
git -C "$A" show-ref | grep -v refs/stash >"$work/refs"; rm -rf "$R" "$STATE_DIRECTORY"; git -C "$B" fsck --full --strict >/dev/null 2>&1; git -C "$B" show-ref | grep -vE 'refs/(kept|stashes|worktree-heads)/' | diff - "$work/refs"
git clone -q "$B" "$work/back"; [ -e "$work/back/unsent" ]; git -C "$work/back" fetch -q origin '+refs/*:refs/copy/*'; [ "$(git -C "$work/back" show "$loose:more")" = more ]; [ "$(git -C "$work/back" show "$older:first")" = older ]; git -C "$work/back" for-each-ref | grep -q "$loose commit.refs/copy/worktree-heads/"
echo "ok: a repository that lost its disk is back from the other side: branches, tags, stashes and the detached HEAD"
rm -rf "$work"
