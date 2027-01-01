# As root in the VM of home-copy-ssh.nix: SCRIPT is home-copy-work.sh, restic-work goes over ssh. /root/vanish names a file that goes away
# after the list is made. SERVE is the command that the account answers with, HOMEOF its folder.
set -eu
ssh-keygen -q -t ed25519 -N "" -f /root/key
mkdir -p "$HOMEOF/.ssh" /root/.ssh; echo "restrict,command=\"$SERVE\" $(cat /root/key.pub)" >"$HOMEOF/.ssh/authorized_keys"
echo "store $(cut -d' ' -f1,2 /etc/ssh/ssh_host_ed25519_key.pub)" >/root/.ssh/known_hosts
W=/home/u/w; mkdir -p $W/chat/tree; cd $W/chat/tree; git init -q; echo one >a; echo soon >soon; chown -R u: /home/u; cd /
run() { rc=0; WORK=$W NAME=host LIMIT=100000 AS="setpriv --reuid=u --regid=users --clear-groups" STAMP=/run/stamp bash -eu "$SCRIPT" >/root/out 2>/root/err || rc=$?; }
run; [ "$rc" != 0 ]; grep -q "NOTHING WAS COPIED" /root/err; [ ! -e "$HOMEOF/repo/config" ]; echo "ok: without a store it says so, and makes none"
restic-work init -q
run; [ "$rc" = 0 ] || { cat /root/err; exit 1; }
grep -E "NOTICE" /root/err | head -n 1; grep -qE "^(rclone: )?[0-9/]+ [0-9:]+ NOTICE: Config file" /root/err
echo "ok: over ssh and rclone, with rclone's word about its configuration"
echo $W/chat/tree/soon >/root/vanish; run; [ "$rc" = 0 ] || { cat /root/err; exit 1; }; grep -qx "gone during the copy: $W/chat/tree/soon" /root/out
echo "ok: one that vanished is no alarm over the real way"
rm /root/vanish
# The way of docs/operations/home-copy.md when the versions cannot be listed: the newest record's name on the store, and a restore by it.
id=$(ls -t "$HOMEOF/repo/snapshots" | head -n 1); [ "${#id}" = 64 ]; restic-work restore "$id" --target /root/back --include $W/chat/tree; [ "$(cat /root/back$W/chat/tree/a)" = one ]
echo "ok: the newest version comes back by its full name, without listing any"
# A run that was killed leaves its lock; the next one takes away what is stale, and only that.
head -c 90000 /dev/urandom >$W/chat/tree/big; (restic-work backup --limit-upload 1 $W >/dev/null 2>&1 & echo $! >/root/pid; wait) & sleep 6; locks() { restic-work list locks 2>/dev/null | wc -l; }
[ "$(locks)" -ge 1 ]; run; [ "$rc" = 0 ]; [ "$(locks)" -ge 1 ]; echo "ok: the lock of a run that lives stays"
pkill -9 -f "limit-upload" || true; sleep 1; [ "$(locks)" -ge 1 ]; run; [ "$rc" = 0 ]; [ "$(locks)" = 0 ]
echo "ok: a stale lock goes, also in the append-only store"
n=$(restic-work snapshots --json | jq length); if restic-work forget --keep-last 1 >/dev/null 2>&1; then left=$(restic-work snapshots --json | jq length); [ "$left" = "$n" ]; fi; [ "$(restic-work snapshots --json | jq length)" = "$n" ]
echo "ok: the $n versions cannot be deleted from here"
