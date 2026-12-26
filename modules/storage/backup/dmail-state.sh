#!/usr/bin/env bash
# dmail's texts around an update, and back. As root, with sqlite3 on the PATH.
#   dmail-state.sh hold             stop dmail and the texts backup; no app can start dmail again
#   dmail-state.sh backup DIR       a checked copy of everything
#   dmail-state.sh join DIR         both programs have texts of their own: put them into one store (DIR: a copy first)
#   dmail-state.sh back DIR         give the old program everything, joined first where that is needed
#   dmail-state.sh release          start dmail and the texts backup again
set -euo pipefail
umask 077
state=${DMAIL_STATE:-/var/lib/dmail} store=${DMAIL_STATE:-/var/lib/dmail}/store real=/var/lib/dmail
flag=/run/dmail-hold unit=/run/systemd/system/dmail.service.d
timer=restic-backups-texts.timer bunit=/run/systemd/system/restic-backups-texts.service.d
# asama has no sqlite3 on the PATH, but its texts backup brings one
command -v sqlite3 >/dev/null || for p in /nix/store/*-sqlite-*-bin/bin; do [ ! -x "$p/sqlite3" ] || PATH=$PATH:$p; done
die() { echo "STOP: $*" >&2; exit 1; }
one() { sqlite3 "$1" "$2" </dev/null; }
# One that had to be killed is "failed" and not "inactive": it is as stopped.
stopped() { case $(systemctl is-active dmail) in inactive | failed) [ "$(systemctl show dmail -p MainPID --value)" = 0 ] ;; *) false ;; esac; }
held() { [ -n "${DMAIL_STATE:-}" ] || { [ -e "$flag" ] && [ -e "$unit/hold.conf" ] && stopped; } || die "run 'hold' first"; }
copy() {
  [ -n "$1" ] || die "name a folder for the copy"
  [ ! -e "$1" ] || die "$1 is there already"
  [ "$(df -Pk "$(dirname "$1")" | awk 'NR==2{print $4}')" -gt $(($(du -sk "$state" | cut -f1) * 2 + 65536)) ] || die "too little free space"
  rm -rf "$1.part"; cp -a "$state" "$1.part"
  diff -r "$state" "$1.part" >/dev/null || die "the copy differs"
  sync -f "$1.part"; mv "$1.part" "$1"; echo "copied to $1"
}
settle() { # <database>: its WAL goes into it, and it is whole
  one "$1" 'pragma wal_checkpoint(truncate)' | grep -qx '0|0|0' || die "the WAL of $1 is in use"
  [ "$(one "$1" 'pragma integrity_check')" = ok ] || die "$1 is damaged"
  [ "$(one "$1" 'pragma user_version')" = 6 ] || die "$1 has a schema this script does not know"
}
count() { echo "$(one "$1" 'select count(*) from messages') messages, $(one "$1" 'select count(*) from calls') calls"; }
join() {
  local mark d="replace(replace(replace(replace(replace(%s,'+',''),'-',''),' ',''),'(',''),')','')" a b
  a=${d//%s/n.peer} b=${d//%s/m.peer}
  settle "$store/messages.db"; settle "$state/messages.db"
  if [ -d "$state/mms" ]; then
    mkdir -p "$store/mms"
    for p in "$state"/mms/*; do
      [ -e "$p" ] || continue
      [ ! -e "$store/mms/${p##*/}" ] || die "${p##*/} is a picture folder in both places"
    done
  fi
  echo "the store has $(count "$store/messages.db"); the old place has $(count "$state/messages.db")"
  # a run that was cut off after the commit left its mark: the texts are in already
  mark=$(sqlite3 "$state/messages.db" .dump </dev/null | sha256sum | cut -c1-64)
  if [ "$(one "$store/messages.db" "select count(*) from sqlite_master where name = 'joined'")" = 1 ] &&
    [ "$(one "$store/messages.db" 'select mark from joined')" = "$mark" ]; then
    echo "they are joined already"
  else
  sqlite3 -bail "$store/messages.db" <<SQL
attach '$state/messages.db' as o;
begin immediate;
create temp table k as select (select coalesce(max(id),0) from main.messages) m, (select coalesce(max(id),0) from main.calls) c;
-- a text the network sent to both is taken once
create temp table n as select * from o.messages where id not in
  (select r.message from o.received r join main.received h using (pdu) where r.message is not null and h.message is not null);
-- one chat for one number, as dmail matches them: by the last nine digits
create temp table who as select distinct peer, coalesce(
  (select m.peer from main.messages m where m.peer = n.peer limit 1),
  (select m.peer from main.messages m where m.blocked = 0 and length($a) >= 9 and length($b) >= 9 and $a not glob '*[^0-9]*' and $b not glob '*[^0-9]*' and substr($a,-9) = substr($b,-9) limit 1), peer) chat from n;
insert into main.messages (id,peer,outgoing,text,time,state,read,blocked)
  select n.id + k.m, who.chat, outgoing, text, time, state, read, blocked from n join who using (peer), k;
delete from main.received where message is null and pdu in (select pdu from o.received where message is not null);
insert or ignore into main.received select pdu,arrived,peer,reference,total,sequence,text,time, message + k.m from o.received, k;
insert into main.reports select message + k.m, reference, outcome from o.reports, k where message in (select id from n);
insert into main.message_parts select message + k.m, sequence, content_type, name, replace(path,'$real/mms/','$real/store/mms/'), size from o.message_parts, k where message in (select id from n);
insert or ignore into main.mms_notices select transaction_id,location,sender,size,arrived,expires,attempts,next_try, message + k.m from o.mms_notices, k;
insert or ignore into main.port_parts select * from o.port_parts;
insert into main.calls select id + k.c, number,incoming,outcome,started,connected,ended from o.calls, k;
insert or ignore into main.blocked_numbers select * from o.blocked_numbers;
delete from main.archived where peer in (select chat from n join who using (peer) where blocked = 0);
insert or ignore into main.archived select coalesce((select chat from who where who.peer = a.peer), a.peer) from o.archived a;
drop table if exists main.joined;
create table main.joined as select '$mark' mark;
commit;
SQL
  fi
  if [ -d "$state/mms" ]; then find "$state/mms" -mindepth 1 -maxdepth 1 -exec mv -t "$store/mms" {} +; rmdir "$state/mms"; fi
  # its WAL is empty since 'settle'; the database last, so that no WAL is ever left alone
  rm -f "$state"/messages.db-wal "$state"/messages.db-shm; rm -f "$state"/messages.db
  one "$store/messages.db" 'drop table joined'
  settle "$store/messages.db"; echo "joined: $(count "$store/messages.db")"
}
case ${1:-} in
  hold)
    command -v sqlite3 >/dev/null || die "there is no sqlite3, which 'back' and 'join' need; nothing is changed"
    # the backup waits too: a switch starts its timer again
    for u in "$unit" "$bunit"; do mkdir -p "$u"; printf '[Unit]\nConditionPathExists=!%s\n' "$flag" >"$u/hold.conf"; done
    touch "$flag"
    systemctl daemon-reload
    systemctl stop "$timer" "${timer%.timer}.service" 2>/dev/null || true
    systemctl stop dmail
    busctl call org.dmail /org/dmail org.freedesktop.DBus.Peer Ping --timeout=5 >/dev/null 2>&1 || true
    stopped || die "dmail runs: do not go on"
    systemctl reset-failed dmail 2>/dev/null || true
    echo "held: no calls, texts or mobile data until 'release'" ;;
  release)
    since=$(date +%s)
    rm -f "$flag" "$unit/hold.conf" "$bunit/hold.conf"; systemctl daemon-reload; systemctl start dmail || true
    systemctl start "$timer" 2>/dev/null || true
    sleep 5
    journalctl -u dmail --since "@$since" --no-pager -o cat | tail -n 40
    echo "it starts: $(systemctl show dmail -p ExecStart --value | grep -o '/nix/store/[^ ;]*' | head -n 1)"
    for d in "$state" "$store"; do [ ! -e "$d/messages.db" ] || echo "texts are in: $d"; done
    if stopped || [ "$(systemctl is-active dmail)" != active ] || [ "$(systemctl show dmail -p NRestarts --value)" != 0 ]; then die "dmail does not run well: read the lines above"; fi
    echo "released: dmail runs" ;;
  backup) held; copy "${2:-}" ;;
  join)
    held; [ -s "$state/messages.db" ] && [ -s "$store/messages.db" ] || die "there are no two stores"
    copy "${2:-}"; join ;;
  back)
    held; [ -s "$store/messages.db" ] || die "no $store/messages.db: is the store moved?"
    [ -z "$(find "$state/inbox" -type f 2>/dev/null)" ] || die "sealed texts wait: start the new dmail once with the phone unlocked"
    copy "${2:-}"
    if [ -e "$state/messages.db" ]; then join; fi
    settle "$store/messages.db"
    # a run that was cut off here before may have moved the pictures already
    if [ -d "$state/mms" ] && [ -d "$store/mms" ]; then rmdir "$state/mms" || die "pictures in both places"; fi
    if compgen -G "$state/messages.db*" >/dev/null; then die "store files are left in $state"; fi
    one "$store/messages.db" "update message_parts set path = replace(path,'$real/store/mms/','$real/mms/')"
    settle "$store/messages.db"; rm -f "$store"/messages.db-wal "$store"/messages.db-shm
    # Without its key the store counts as not opened: if this is cut off, the new dmail finishes the move and takes the
    # pictures along. No sealed text needs the key (checked above), and dmail makes a new pair.
    rm -f "$state/inbox.pub" "$store/inbox.key"
    # pictures first and the database last, as dmail does it
    if [ -d "$store/mms" ]; then mv -T "$store/mms" "$state/mms"; fi
    mv -T "$store/messages.db" "$state/messages.db"; sync -f "$state"
    echo "back: $(count "$state/messages.db")" ;;
  *) sed -n '2,8p' "$0"; exit 64 ;;
esac
