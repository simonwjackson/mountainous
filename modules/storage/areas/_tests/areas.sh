# The steps of areas.nix's test, as root: here, store-gone, store-back, restarted on the machine with the chats; trial on the store.
set -eEu
trap 'echo "FAILED at line $LINENO: $BASH_COMMAND"; stat -c "%U %a %n" /var/lib/forgerie /var/lib/forgerie/workspaces /var/lib/agents /var/lib/agents/code; ls -la /home /var/lib/agents /var/lib/agents/.local/share; systemctl --failed --no-legend; journalctl -b --no-pager -o cat -u systemd-tmpfiles-setup -u areas-often -u home-copy -u home-copy-work -u areas-snapshots | tail -12' ERR
D=/var/lib/forgerie A=/var/lib/agents O=/home/simonwjackson
u() { setpriv --reuid=forgerie --regid=users --init-groups env HOME=$A USER=forgerie XDG_RUNTIME_DIR=/run/user/1001 PATH="$PATH" "$@"; }
ctl() { u systemctl --user "$@"; }
up() { [ "$(ctl show forgerie-rs-server -p ActiveState --value)" = active ]; }
case $1 in
here)
  id forgerie | grep -q 'uid=1001(forgerie)'; [ "$(getent passwd forgerie | cut -d: -f6)" = $A ]; ! id -nG forgerie | grep -qw wheel
  [ "$(readlink -f $O/.local/share/forgerie-rs/workspaces)" = $D/workspaces ]; [ "$(stat -c %U $D $D/workspaces $A $A/code | sort -u)" = forgerie ]
  echo "ok: account, owners and both old paths"
  ctl cat forgerie-rs-server | head -n 1 | grep -q /etc/systemd/user; ! ctl start forgerie-rs-server 2>/dev/null; ! up; [ ! -e $D/sessions ]
  umount $D/workspaces; umount $D; u true; mkdir -p $D; touch $D/.chat-store; ! ctl start forgerie-rs-server 2>/dev/null; ! up; [ ! -e $D/sessions ]; rm $D/.chat-store
  mount $D; mount $D/workspaces
  echo "ok: no start without the marker, and none without the mount, and nothing was written"
  u touch $D/.chat-store; ctl start forgerie-rs-server; sleep 2; up; ctl status forgerie-rs-server | grep -o "serving .*" | tail -n 1
  u mkdir -p $D/sessions/s1 $A/code/r $A/.config; u sh -c "(echo \"pragma journal_mode=wal; create table m(t); insert into m values('one');\"; sleep 3000) | sqlite3 $D/sessions/s1/state.sqlite" >/dev/null 2>&1 & sleep 2; [ -s $D/sessions/s1/state.sqlite-wal ]
  u git -C $O/code/r init -q; u git -C $O/code/r -c user.name=t -c user.email=t@t commit -q --allow-empty -m a; u mkdir -p $D/workspaces/s1; u git -C $O/code/r worktree add -q $O/.local/share/forgerie-rs/workspaces/s1/w -b w
  u sh -c "echo mine >$D/workspaces/s1/w/new"; u git -C $D/workspaces/s1/w status --porcelain | grep -q new; echo "ok: the server runs, and a worktree made by the old path works by the new one"
  # A store is made once, by hand; without it nothing looks like a copy.
  ! systemctl start areas-often 2>/dev/null; for t in areas-often areas-night work; do restic-$t init >/dev/null; done
  s=$(date +%s); systemctl start areas-often; echo "ok: first copy, $(($(date +%s) - s)) s"
  [ "$(restic-areas-often snapshots --json | jq length)" = 1 ]; restic-areas-often ls latest | grep -q /chats/sessions/s1/state.sqlite-wal; ! restic-areas-often ls latest | grep -q /w/new
  id=$(restic-areas-often snapshots --json | jq -r '.[0].id'); ! restic-areas-often forget --prune "$id" >/dev/null 2>&1; [ "$(restic-areas-often snapshots --json | jq length)" = 1 ]
  echo "ok: this machine can add to the store and not delete in it"
  # restic's cache here: what is old leaves data/ after a good copy, and nothing else does.
  C=/permafrost/cache/restic-areas-often; data() { find $C -path '*/data/*' -type f "$@"; }; index() { find $C -path '*/index/*' -type f "$@"; }
  old=$(data); [ -n "$old" ]; find $C -type f -exec touch -d '-7 hours' {} +; kept=$(index); [ -n "$kept" ]
  u sh -c "echo more >$D/sessions/s1/more"; systemctl start areas-often
  for f in $old; do [ ! -e "$f" ]; done; for f in $kept; do [ -e "$f" ]; done; fresh=$(data -mmin -60); [ -n "$fresh" ]
  echo "ok: old folder lists leave the cache, the index and the fresh ones stay"
  u sh -c "echo again >$D/sessions/s1/more"; systemctl start areas-often; for f in $fresh; do [ -e "$f" ]; done
  restic-areas-often dump latest /chats/sessions/s1/more | grep -qx again; echo "ok: the copy after it is good"
  one=$(data | head -n 1); touch -d '-7 hours' "$one"; chattr +i "$one"; rm /permafrost/state/areas/often.good; systemctl start areas-often
  [ -e "$one" ]; [ -s /permafrost/state/areas/often.good ]; journalctl -u areas-often -o cat --no-pager | grep -q "the old part of the cache could not be taken away; the copy is good"
  chattr -i "$one"; systemctl start areas-often; [ ! -e "$one" ]; echo "ok: a clean-up that fails does not spoil a good copy, and the next one does it"
  systemctl start home-copy-work; restic-work ls latest | grep -q /w/new; 
  # A run that was killed has left its lock: the check at night needs the store for itself.
  (sleep 60 | restic-areas-night backup --stdin --tag dead >/dev/null 2>&1 || :) & for _ in $(seq 60); do [ -z "$(restic-areas-night list locks --no-lock 2>/dev/null)" ] || break; sleep 0.5; done; pkill -9 -f -- 'backup --stdin'
  [ -n "$(restic-areas-night list locks --no-lock 2>/dev/null)" ]
  systemctl start home-copy; restic-areas-night ls latest | grep -q /agents/ ; restic-areas-night ls latest | grep -q /workspaces/s1/w/new
  ! mount | grep -q /run/areas-; [ -z "$(ls /permafrost/snapshots/.for-the-often /permafrost/snapshots/.for-the-night | grep -v :)" ]; echo "ok: the copies at night and of uncommitted work, and nothing of them is left here"
  systemctl start areas-snapshots; t=$(home-restore $D/sessions/s1 | sed -n 2p | cut -d' ' -f1); u rm -r $D/sessions/s1; home-restore $D/sessions/s1 "$t"; [ "$(u sqlite3 $D/sessions/s1/state.sqlite 'select t from m')" = one ]
  [ "$(stat -c %U $D/sessions/s1/state.sqlite)" = forgerie ]; echo "ok: a deleted chat came back from a snapshot"
  u rm -rf $D/workspaces/s1/gone; mkdir -p /tmp/empty; umount $A/code; ! systemctl start home-copy 2>/dev/null; mount $A/code; systemctl reset-failed; echo "ok: an area that is not mounted is no good night" ;;
store-gone)
  systemctl start areas-often; journalctl -u areas-often -o cat --no-pager | tail -n 6 | grep -q "this copy failed"; echo "ok: one failed run is no alarm while the last good copy is young"
  echo $(($(date +%s) - 900)) >/permafrost/state/areas/often.good; ! systemctl start areas-often 2>/dev/null; [ "$(systemctl show areas-often -p Result --value)" = exit-code ]; echo "ok: with an old one it is a failed unit" ;;
store-back)
  u sqlite3 $D/sessions/s1/state.sqlite "insert into m values('two')"; systemctl start areas-often; [ $(($(date +%s) - $(cat /permafrost/state/areas/often.good))) -lt 60 ]; echo "ok: the next run is good again" ;;
trial)
  cd /root; export RESTIC_PASSWORD=test; restic -r /var/lib/areas-often/repo restore latest --target t >/dev/null; [ "$(sqlite3 t/chats/sessions/s1/state.sqlite 'select group_concat(t) from m')" = one,two ]
  [ "$(sqlite3 t/chats/sessions/s1/state.sqlite 'pragma integrity_check')" = ok ]; echo "ok: a trial restore on the store opens, the newest line is in it" ;;
restarted)
  sleep 3; up; echo "ok: after a restart the server is back by itself"
  # The way back: the marker goes first, then the server.
  rm $D/.chat-store; ctl stop forgerie-rs-server; ! ctl start forgerie-rs-server 2>/dev/null; ! up; echo "ok: without the marker it stays off" ;;
esac
