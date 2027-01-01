# forgerie-update against a made-up server on fuji: its own unit, port and store; the real one is only read for its package. As root, about 12 min:
#   update-trial.sh UPDATE.PY OLD-PACKAGE NEW-PACKAGE WORK_TRIAL.PY   (two store paths of forgerie-server; both have to be on this machine)
# NOT RUN since the server starts through the guard (_lib/guard.nix, 2027-01-01): its made-up unit has no link, no pins and no guard yet. What changed
# there is in update-vm.nix.
# WORK_TRIAL.PY (beside this) does the part with work under way.
set -uo pipefail
SRC=$1 OLD=$2 NEW=$3 WORK=$4 T=/var/lib/forgerie-test B=/permafrost/forgerie-test S=/permafrost/cf1f-snaps R=/run/cf1f-up UN=cf1f-trial; UD=/run/user/$(id -u forgerie)/systemd/user
u() { systemctl --user -M forgerie@ "$@"; }
clear_all() { u stop $UN $UN-launch; rm -f "$UD/$UN.service" "$UD/$UN-launch.service"; u daemon-reload; u reset-failed $UN 2>/dev/null; umount $T 2>/dev/null; rmdir $T 2>/dev/null; for s in $S/* $S $B; do [ -d "$s" ] && btrfs -q subvolume delete "$s"; done; rm -rf $R; }
[ -e $R ] && { echo "a trial is there already: $R"; exit 1; }
trap clear_all EXIT
mkdir -p $R $T "$UD"; btrfs -q subvolume create $B; btrfs -q subvolume create $S; mount --bind $B $T; mkdir -p $T/home/.config/forgerie-rs; echo trialtoken0123456789trialtoken0123456789 >$T/home/.config/forgerie-rs/token; chmod 600 $T/home/.config/forgerie-rs/token
#   make NAME PACKAGE [what it does before the server starts, only as a server]
make() {
  local d=$R/$1 p; p=$d/pkg; mkdir -p "$p/bin" "$p/share/forgerie" "$d/etc/systemd/user"; cp "$2/share/forgerie/formats.json" "$p/share/forgerie/"
  [ -e "$R/${2##*/}" ] || cp "$2/bin/.forgerie-server-wrapped" "$R/${2##*/}"; ln "$R/${2##*/}" "$p/bin/.forgerie-server-wrapped"
  { echo '#!/run/current-system/sw/bin/bash'; grep '^export' "$2/bin/forgerie-server"; echo "if [ \$# = 0 ]; then ${3:-:}; fi"; echo "exec -a \"\$0\" $p/bin/.forgerie-server-wrapped \"\$@\""; } >"$p/bin/forgerie-server"
  chmod -R a+rX "$d"; chmod a+x "$p/bin/forgerie-server"
  # A stand-in for the launcher: bash under its name; `serve` and `status` are scripts in the PATH.
  mkdir -p "$d/lpkg/bin"; ln $R/bash "$d/lpkg/bin/forgerie-launch"; printf '[Service]\nEnvironment=PATH=%s/fake:/run/current-system/sw/bin\nExecStart=%s/lpkg/bin/forgerie-launch serve\nKillMode=process\n' $R "$d" >"$d/etc/systemd/user/$UN-launch.service"; chmod -R a+rX "$d/lpkg"
  cat >"$d/etc/systemd/user/$UN.service" <<U
[Service]
Environment=HOME=$T/home FORGERIE_LISTEN=127.0.0.1:4499 FORGERIE_DATA_DIR=$T FORGERIE_AGENT_DIR=$T/home/agent PATH=/run/current-system/sw/bin
ExecStart=$p/bin/forgerie-server
Restart=always
RestartSec=3
OOMPolicy=continue
U
}
chmod a+rx $R; mkdir $R/fake; cp "$(readlink -f /run/current-system/sw/bin/bash)" $R/bash; chmod 755 $R/bash; echo 'while :; do sleep 5; done' >$R/fake/serve; echo 'exit 0' >$R/fake/status; chmod 755 $R/fake/*
Q="python3 -c \"import sqlite3,sys; c=sqlite3.connect('$T/server.sqlite',timeout=10); c.execute(sys.argv[1]); c.commit()\""
make old "$OLD"; make good "$NEW"
make garbage "$NEW" "rm -f $T/server.sqlite-wal $T/server.sqlite-shm; echo garbage >$T/server.sqlite; sleep 1; exit 1"
make falls "$NEW" "(sleep 7; $Q \"insert into mine values('written meanwhile')\"; kill -9 \$\$) & :"
make raises "$NEW"; sed -i 's/"database": {"writes": [0-9]*, "readBy": [0-9]*}/"database": {"writes": 99, "readBy": 99}/' $R/raises/pkg/share/forgerie/formats.json
make slow "$NEW" "(sleep .3; kill -STOP \$\$; sleep 30; kill -CONT \$\$; sleep 8; kill -STOP \$\$; sleep 24; kill -CONT \$\$) & :"
make port "$NEW" "echo 'Address already in use'; exit 1"
cat >$R/switch <<EOF1
#!/run/current-system/sw/bin/bash
n=\$(head -1 $R/drop 2>/dev/null); case \$n in switch|"pass switch"|rc4|term|die|die-before) sed -i 1d $R/drop;; esac
[ "\$n" = switch ] && exit 0
[ "\$n" = die-before ] && { kill -9 \$PPID; exit 0; }
ln -sfn "\$1" $R/now
case \$n in rc4) echo "another unit failed" >&2; exit 4;; term) kill -TERM \$PPID; sleep .5;; die) kill -9 \$PPID;; esac; exit 0
EOF1
chmod +x $R/switch
# $R/drop has what goes wrong, one line each, in this order. stop: the stop does nothing; stop!: it fails; stop+: it does nothing, and it looks as if it had
# worked; btrfs: no snapshot; switch: the switch does nothing; pass switch: this one works; rc4: it works, with an error code of another unit; restart: the launcher is not restarted; term, die:
# the script gets a TERM or a KILL in the middle of it; die-before: a KILL, and the switch does nothing. (To leave out the daemon-reload changes nothing: systemd reads a stopped unit anew.)
# $R/shutdown: the machine shuts down.
cat >$R/fake/systemctl <<EOF2
#!/run/current-system/sw/bin/bash
v=; for a; do case \$a in stop|show|restart) v=\$a;; is-system-running) [ -e $R/shutdown ] && echo stopping || echo running; exit 0;; forgerie-update-finish) touch $R/finish-asked; exit 0;; esac; done
if [ "\$v" = show ] && [ -e $R/pretend ]; then rm $R/pretend; echo MainPID=0; echo ActiveState=inactive; exit 0; fi
n=\$(head -1 $R/drop 2>/dev/null)
if [ "\$v" = stop ]; then case \$n in stop) sed -i 1d $R/drop; exit 0;; stop!) sed -i 1d $R/drop; echo "Failed to connect to bus" >&2; exit 1;; stop+) sed -i 1d $R/drop; touch $R/pretend; exit 0;; esac; fi
[ "\$v" = restart ] && [ "\$n" = restart ] && { sed -i 1d $R/drop; exit 0; }
exec /run/current-system/sw/bin/systemctl "\$@"
EOF2
cat >$R/fake/btrfs <<EOF3
#!/run/current-system/sw/bin/bash
[ "\$(head -1 $R/drop 2>/dev/null)" = btrfs ] && { sed -i 1d $R/drop; echo "ERROR: No space left on device" >&2; exit 1; }
exec /run/current-system/sw/bin/btrfs "\$@"
EOF3
chmod +x $R/fake/btrfs
chmod +x $R/fake/systemctl
export UPDATE_LAUNCH=$UN-launch UPDATE_LAUNCH_PAUSE=1 UPDATE_LIMIT=60 UPDATE_STOP=$R/stop UPDATE_STATE=$R/state/update.json UPDATE_DATA=$T UPDATE_UNIT=$UN UPDATE_PORT=4499 UPDATE_HOME=$T/home UPDATE_SNAPSHOTS=$S UPDATE_SWITCH=$R/switch UPDATE_NOW=$R/now UPDATE_WATCH=9 UPDATE_PATIENCE=45 UPDATE_HOUR=25 TZ=America/Denver
sq() { python3 -c "import sqlite3,sys; c=sqlite3.connect('$T/server.sqlite',timeout=10); print(c.execute(sys.argv[1]).fetchall()); c.commit()" "$1" 2>&1 | tail -1; }
cli() { runuser -u forgerie -- env HOME=$T/home FORGERIE_SERVER=127.0.0.1:4499 $R/good/pkg/bin/forgerie-server "$@"; }
begin() { u stop $UN $UN-launch; u reset-failed $UN 2>/dev/null; ln -sfn $R/now/etc/systemd/user/$UN-launch.service "$UD/$UN-launch.service"; ln -sfn $R/old $R/now; ln -sfn $R/now/etc/systemd/user/$UN.service "$UD/$UN.service"; u daemon-reload; rm -rf $R/drop $R/pretend $R/stop $R/state $R/shutdown $R/finish-asked; u start $UN $UN-launch; for _ in $(seq 30); do cli claims >/dev/null 2>&1 && return; sleep 1; done; echo "FAILED: the made-up server does not start"; exit 1; }
F=0; is() { if [[ $2 == *"$3"* ]]; then echo "  ok: $1"; else echo "  FAILED: $1: wanted '$3', got '$2'"; F=1; fi; }
#   try NAME SYSTEM|finish WANTED-CODE WANTED-WORDS WANTED-SYSTEM [lines for drop]
try() {
  echo "== $1"; [ -z "${6:-}" ] || printf '%b' "$6" >$R/drop; local o c; o=$(PATH=$R/fake:$PATH timeout 280 python3 "$SRC" run "$(case $2 in finish) echo finish;; *) echo "$R/$2";; esac)" 2>&1); c=$?; o0=$o; sed 's/^/    /' <<<"$o" | cut -c1-330
  is "code" "=$c=" "=$3="; is "it says" "$o" "$4"; is "the system after it" "=$(readlink $R/now)=" "=$R/$5="; is "the claim is free" "=$(cli claims 2>/dev/null)=" "=="
}
mkdir -p $T/home/agent; echo '{"baseUrl":"http://127.0.0.1:4498","apiKey":"none"}' >$T/home/agent/cliproxyapi.json; echo '{"models":[{"id":"claude-opus-5-6","reasoning":true}]}' >$T/home/agent/cliproxyapi-models.json
chown -R forgerie:users $T; begin; sq "create table mine(t)" >/dev/null; sq "insert into mine values('kept')" >/dev/null
try "a good one" good 0 GOOD good
begin; cli claim server --for 20s --as somebody >/dev/null; try "somebody holds the claim" good 0 "held by somebody" good
pid() { u show $UN -p MainPID --value; }; runs() { is "the server runs" "$(readlink "/proc/$(pid)/exe")" "$R/$1/pkg"; is "and the launcher of the same system" "$(readlink "/proc/$(u show $UN-launch -p MainPID --value)/exe")" "$R/$1/lpkg"; }
begin; P=$(pid); try "the version before could not read what the new one writes" raises 1 "there would be no way back" old; is "the server was not touched" "=$(pid)=" "=$P="
begin; P=$(pid); cli claim server --for 30s --as somebody >/dev/null; (sleep 6; ln -sfn $R/falls $R/now) & try "somebody installs another system while it waits" good 1 "somebody installed another system meanwhile" falls; is "the server was not touched" "=$(pid)=" "=$P="
begin; P=$(pid); cli claim server --for 20s --as somebody >/dev/null; (sleep 6; touch $R/stop; cli release server --as somebody >/dev/null) & try "stop while it waits" good 1 "stopped; nothing was changed" old; is "the server was not touched" "=$(pid)=" "=$P="
begin; try "a TERM in the middle of the switch" good 0 GOOD good 'term\n'; runs good
begin; try "the stop does nothing" good 1 "nothing was changed" old 'stop\n'; runs old
begin; try "the stop fails" good 1 "the stop failed" old 'stop!\n'; runs old
begin; python3 -c "import sqlite3,time; c=sqlite3.connect('file:$T/server.sqlite?mode=ro',uri=True); c.execute('select * from sqlite_master').fetchall(); time.sleep(12)" & sleep 1; try "a program that only reads holds nothing up" good 0 GOOD good; wait
begin; python3 -c "import time; f=open('$T/server.sqlite','r+b'); time.sleep(25)" & sleep 1; try "another program can still write to the database" good 1 "can still write to the databases" old; runs old; wait
begin; try "no snapshot" good 1 "the server runs again" old 'btrfs\n'; runs old
begin; try "the switch ends with an error of another unit" good 0 GOOD good 'rc4\n'; runs good
begin; try "the same on the way back" falls 1 BACK old 'pass switch\nrc4\n'; runs old
begin; try "the launcher is not restarted" good 1 "another launcher runs" old 'restart\n'; runs old
begin; try "a slow start, and later no answer for 24 s" slow 0 GOOD slow; runs slow
begin; try "a restart that did not happen: the unit of before starts again" good 1 "the system is not in" old 'switch\n'; runs old
begin; try "a restart that did not happen: the old process lives on" good 1 "can still write to the databases" old 'stop+\n'; runs old
begin; try "no restart after going back" falls 1 "ALARM: the version before is not good either: the system is not in" falls 'pass switch\nswitch\n'; is "the words of before" "$(sq 'select t from mine')" kept
begin; sq "delete from mine where t!='kept'" >/dev/null; try "it answers, and then falls" falls 1 "BACK" old; is "what was written meanwhile" "$(sq 'select t from mine')" "written meanwhile"; runs old
begin; try "killed in the middle of the way back, then a boot" falls 137 "comes back" old 'pass switch\ndie\n'; u daemon-reload; u restart $UN $UN-launch; sleep 4; runs old; is "all words" "$(sq 'select t from mine')" "kept"; cli release server --as 'forgerie-update on fuji' >/dev/null
begin; try "not its fault" port 1 "not by its own fault: Address already in use. The new version stays in" port
# Work under way, over an update and over a way back that was forced.
for k in "good 0" "falls 1"; do begin; echo "== work under way: $k"; PATH=$R/fake:$PATH python3 "$WORK" "$SRC" $R $T $k || F=1; done
# What a restart of the machine or a kill leaves is finished: `boot` starts what a start of the machine starts, `finish` is what forgerie-update-finish calls.
boot() { rm -f $R/shutdown; u daemon-reload; u restart $UN $UN-launch; sleep 2; }
begin; sq "delete from mine where t!='kept'" >/dev/null; try "killed while the new version is put in, which then fails" falls 137 "the server stops" falls 'die\n'
PATH=$R/fake:$PATH python3 "$SRC" after >/dev/null 2>&1; is "the unit's last step asks for the rest" "$(ls $R)" finish-asked
boot; try "and after a boot it goes back by itself" finish 1 BACK old; runs old; is "what was written meanwhile" "$(sq 'select t from mine')" "written meanwhile"; is "nothing is left to finish" "=$(ls $R/state 2>/dev/null)=" "=="
begin; try "killed on the way back, before the old one is in" falls 137 "comes back" falls 'pass switch\ndie-before\n'; boot; try "after a boot it goes back to the end" finish 1 BACK old; runs old
begin; try "killed while a good one is put in" good 137 "the server stops" good 'die\n'; boot; try "after a boot it is checked, and stays" finish 0 GOOD good; runs good
# The machine shuts down: TERM comes once, and nothing may hang or start.
begin; echo "== the machine shuts down while the new version is watched"
(for _ in $(seq 60); do grep -q "has to stay now" $R/log 2>/dev/null && break; sleep .5; done; touch $R/shutdown; date +%s >$R/at; pkill -TERM -f "^python3 $SRC run") & UPDATE_WATCH=60 PATH=$R/fake:$PATH timeout 280 python3 "$SRC" run $R/good >$R/log 2>&1; c=$?; n=$(($(date +%s) - $(cat $R/at))); sed 's/^/    /' $R/log; wait
is "code" "=$c=" "=1="; is "it says" "$(cat $R/log)" "I start nothing more"; [ $n -le 10 ] && echo "  ok: it ended $n s after the TERM" || { echo "  FAILED: it ended $n s after the TERM"; F=1; }
boot; try "and after the boot it is checked to the end" finish 0 GOOD good; runs good; rm -f $R/log $R/at
begin; touch $R/shutdown; echo "== the machine shuts down in the middle of the switch"; echo term >$R/drop; o=$(PATH=$R/fake:$PATH timeout 280 python3 "$SRC" run $R/good 2>&1); c=$?; sed 's/^/    /' <<<"$o"; is "code" "=$c=" "=1="; is "it says" "$o" "I start nothing more"
PATH=$R/fake:$PATH python3 "$SRC" after >/dev/null 2>&1; is "the server was not started" "=$(pid)=" "=0="; is "the switch came to its end" "$(readlink $R/now)" $R/good; boot; try "and after the boot" finish 0 GOOD good; runs good
# Only the launcher is silent: no reason to take a good server back.
echo 'exit 1' >$R/fake/status
begin; try "only the launcher does not answer" good 0 "GOOD: the new version runs, answers and stays" good; runs good; is "it is reported" "$(tail -n 1 <<<"$o0")" "BUT the launcher does not answer"
begin; try "the launcher does not answer, and the server falls" falls 1 "BACK: the version before runs" old; runs old
echo 'exit 0' >$R/fake/status
# The last one: no server starts on that store again.
begin; try "it breaks the database: nothing is put back, a person has to look" garbage 1 "a copy of the chats from before is" old; cp -r "$(find $S -maxdepth 1 -name 'before-update.*' | sort | tail -1)" $R/copy; is "the copy has the words" "$(python3 -c "import sqlite3; print(sqlite3.connect('$R/copy/server.sqlite').execute('select t from mine').fetchall())")" kept
[ $F = 0 ] && echo "ALL GOOD" || echo "NOT GOOD"
