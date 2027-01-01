#!/usr/bin/env bash
set -eEuo pipefail; trap 'echo "FAILED line $LINENO: $BASH_COMMAND"' ERR
# forgerie-away with a made-up store and project, against a folder on AWAY_HOST that is removed again. By hand: it needs ssh as root there, and
# AWAY_SECOND=ACCOUNT@HOST:/FOLDER on a third machine, a folder that is not there yet and is removed again.
A=${AWAY:-forgerie-away}; T=$(mktemp -d); trap 'chmod -R u+w $T 2>/dev/null; rm -rf $T' EXIT; export XDG_STATE_HOME=$T/state AWAY_DATA=$T/data AWAY_HOST=${AWAY_HOST:-root@aka} AWAY_THERE=/home/cf1f-away-trial; S=${AWAY_SECOND:?}; export AWAY_SECOND=$S; W=$T/data/workspaces; C=s1111111111111; F=$W/$C/old-work-1234
export GIT_CONFIG_GLOBAL=/dev/null GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t
mkdir -p "$W/$C"; python3 - <<P
import sqlite3; c=sqlite3.connect('$T/data/server.sqlite'); c.execute('create table sessions(id,last_activity)'); c.execute('create table subagents(session_id,id,state,land,workspace,since,closed_at)')
c.execute("insert into sessions values('$C',1.0)"); [c.execute('insert into subagents values(?,?,?,?,?,0,0)',('$C',i,s,l,'$W/$C/'+i)) for i,s,l in(('old-work-1234','done',''),('stopped-1','stopped',''),('ready-1','done','ready'))];
c.execute('create table automations(id,spec)'); c.execute('create table automation_runs(session_id,automation)'); c.execute("insert into automations values('a7','{\"enabled\":true,\"run\":{\"playbook\":\"room-on-fuji\"}}')"); c.execute("insert into automation_runs values('s7','a7')"); c.commit()
P
git init -q -b main $T/proj; echo a >$T/proj/a; git -C $T/proj add .; git -C $T/proj commit -qm one
git -C $T/proj worktree add -q -b forgerie/old-work-1234 $F; echo b >$F/b; git -C $F add .; git -C $F commit -qm two; echo changed >$F/a; echo new >"$F/ odd name "; printf x >$F/$'line\nbreak'; ln -s a $F/link; mkdir -p $F/empty $F/ro $F/node_modules/x $F/target/debug $F/sub; echo no >$F/node_modules/x/y; echo '{}' >$F/target/.rustc_info.json; echo o >$F/target/debug/o; echo r >$F/ro/f; chmod 0555 $F/ro; ln $F/a $F/hard; echo '#!/bin/sh' >$F/run; chmod 755 $F/run; printf '\xff\xfe' >$F/$'bad\xff'
git -C $T/proj worktree add -q --detach $F/sub/lone; echo l >$F/sub/lone/l; git -C $F/sub/lone add .; git -C $F/sub/lone commit -qm lone; lone=$(git -C $F/sub/lone rev-parse HEAD)
git clone -q $T/proj $F/clone; echo c >$F/clone/c; git -C $F/clone add .; git -C $F/clone commit -qm c; mkdir -p $W/$C/stopped-1 $W/$C/ready-1; echo s >$W/$C/stopped-1/s; echo s >$W/$C/ready-1/s
find $W -exec touch -h -d '-5 days' {} + ; find $T/proj/.git -name logs -prune -o -type f -exec touch -d '-5 days' {} +
look() { (cd $F; find . -path ./node_modules -prune -o -path ./target -prune -o -printf '%y %m %s %T@ %l %p\0' | sed -z 's/^d \([0-9]*\) [0-9]* [0-9.]*/d \1/; s/\n/NL/g' | sort -z | tr '\0' '\n'; find . -path ./node_modules -prune -o -path ./target -prune -o -type f -print0 | sort -z | xargs -0 sha256sum | sha256sum; git --no-optional-locks status --porcelain | grep -vE '(node_modules|target)/$'; git -C sub/lone rev-parse HEAD); }
look >$T/before; "$A" list; cat $T/state/forgerie-away/list.tsv | cut -f1-3
! "$A" send $C/old-work-1234 2>$T/e; grep -q "without his yes" $T/e; [ -e $F/b ]; export AWAY_YES="automation a7" FORGERIE_CHAT=s7
for n in stopped-1 ready-1; do ! "$A" send $C/$n 2>$T/e; grep -q "does not fall under" $T/e; done; echo "ok: refused without his yes, a stopped one, and one that waits to land"
(cd $F; exec sleep 60) & p=$!; sleep 0.3; ! "$A" send $C/old-work-1234 2>$T/e; grep -q "process $p works" $T/e; kill $p; echo "ok: refused while a process is in it"
! "$A" send $C/old-work-1234 2>$T/e; grep -q "No such file" $T/e; [ -e $F/b ]; ssh -F /dev/null -o BatchMode=yes $AWAY_HOST "test ! -e $AWAY_THERE && mkdir -m 700 $AWAY_THERE" </dev/null; echo "ok: nothing is written while the folder for the copies is not there"
if [ -n "$S" ]; then ! "$A" send $C/old-work-1234 2>$T/e; [ -e $F/b ] && [ -e $F/a ]; ssh -F /dev/null -o BatchMode=yes ${S%%:*} "test ! -e ${S#*:} && mkdir -m 700 ${S#*:}" </dev/null; echo "ok: the first copy alone takes nothing away here"; fi
"$A" send $C/old-work-1234; [ "$(ls -A $F)" = AGENTS.md ]; [ "$(ls -A $W/$C | wc -l)" = 3 ]
git -C $T/proj worktree prune; [ "$(git -C $T/proj worktree list --porcelain | grep -c ^locked)" = 2 ]; git -C $T/proj for-each-ref --contains $lone | grep -q kept-worktrees; git -C $T/proj rev-parse -q --verify forgerie/old-work-1234 >/dev/null; ! git -C $T/proj rev-parse -q --verify refs/away/now; echo "ok: the folder is away, a prune leaves git's entries, and the lone commit has a ref"
! "$A" send $C/old-work-1234 2>$T/e; echo mine >$F/mine; ! "$A" back $C/old-work-1234 2>$T/e; grep -q "files of its own" $T/e; rm $F/mine; echo "ok: never over somebody's files"
grep -q "on ${AWAY_HOST#*@}, not here" $F/AGENTS.md; c=$(sed -n 's/^    \(.*forgerie-away back .*\)/\1/p' $F/AGENTS.md | head -1); echo "the note says: $c"
(unset AWAY_HOST AWAY_THERE AWAY_SECOND; eval "${c/\/run\/current-system\/sw\/bin\/forgerie-away/\"$A\"}"); echo "ok: back by the note's own command, without any setting"
if [ -n "$S" ]; then look >$T/first; cmp $T/before $T/first; "$A" send $C/old-work-1234; grep -q "second copy" $F/AGENTS.md; c=$(sed -n 's/^    \(.*forgerie-away back .*\)/\1/p' $F/AGENTS.md | tail -1); echo "the note says: $c"
(unset AWAY_HOST AWAY_THERE AWAY_SECOND; eval "${c/\/run\/current-system\/sw\/bin\/forgerie-away/\"$A\"}"); echo "ok: back from the second copy"; fi
look >$T/after; diff -a $T/before $T/after | cat -v | head -20 || true; cmp $T/before $T/after; [ "$(git -C $T/proj worktree list --porcelain | grep -c ^locked || true)" = 0 ]; git -C $F log --oneline | head -1; [ ! -e $F/node_modules ]; echo "ok: back, every file, mode, time, link and git's state the same"
b=$(ssh -F /dev/null -o BatchMode=yes $AWAY_HOST "cd /home/cf1f-away-trial/$C/old-work-1234; ls bundles; stat -c '%a %U' . files/a manifest.json; git -c safe.directory='*' bundle list-heads bundles/1.bundle" </dev/null); echo "$b" | paste -sd' '
ssh -F /dev/null -o BatchMode=yes $AWAY_HOST "rm -rf /home/cf1f-away-trial" </dev/null; [ -z "$S" ] || ssh -F /dev/null -o BatchMode=yes ${S%%:*} "stat -c '%a %U' ${S#*:}; rm -rf ${S#*:}" </dev/null; echo ALL GOOD
