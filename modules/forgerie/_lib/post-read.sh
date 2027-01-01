# What Forgerie's unit starts (guard.nix puts it here): the server that the link `server` names, and only when it is one of the pinned pairs
# and knows the step of today's database.
# Run by bash, outside the package link that changes on rollback. Never run a
# candidate (even with a probe argument) to ask which approvals it accepts.
set -eu
state=$HOME/.local/state/forgerie-rs
pins=$state/post-read-v1
refuse() { echo 'Server stopped: stage reviewed post-read-v1 and scoped-rules-v1 server and runner pairs.' >&2; exit 78; }

# Each pin is a pair of independent GC roots. Resolve once and exec only the
# checked absolute path, even if the installer moves the current link meanwhile.
pair() {
  local server runner marker
  [[ -L $pins/$1/server && -L $pins/$1/runner ]] || return 1
  server=$(readlink -e "$pins/$1/server") || return 1
  runner=$(readlink -e "$pins/$1/runner") || return 1
  [[ $(readlink "$pins/$1/server") == "$server" && $(readlink "$pins/$1/runner") == "$runner" ]] || return 1
  [[ $server == "$2" && -x $server/bin/forgerie-server && -x $runner/bin/forgerie-runner ]] || return 1
  [[ $(readlink -e "$server/bin/forgerie-server") == "$server/bin/forgerie-server" ]] || return 1
  [[ $(readlink -e "$runner/bin/forgerie-runner") == "$runner/bin/forgerie-runner" ]] || return 1
  for marker in "$server/share/forgerie/"{post-read-v1,scoped-rules-v1}; do
    [[ -f $marker && ! -L $marker ]] || return 1
    printf '%s\n' "$server/bin/forgerie-server" "$runner/bin/forgerie-runner" | cmp -s - "$marker" || return 1
  done
}

# An older server opens a newer database without a word and writes to it. So no server starts below the step that the database has.
# 78 is a refusal and systemd does not try again; a database that cannot be read now (75) is asked again at the next try.
known() {
  local db=${FORGERIE_DATA_DIR:-$HOME/.local/share/forgerie-rs}/server.sqlite have knows
  [[ -e $db ]] || return 0
  have=$(sqlite3 -readonly -cmd '.timeout 5000' "$db" 'pragma user_version') && [[ $have =~ ^[0-9]+$ ]] ||
    { echo 'Server not started: the step of its database cannot be read.' >&2; exit 75; }
  knows=$(sed -n 's/.*"database": *{"writes": *\([0-9][0-9]*\).*/\1/p' "$build/share/forgerie/formats.json")
  [[ $knows =~ ^[0-9]+$ ]] && ((have <= knows)) ||
    { echo "Server stopped: the database is at step $have, and $build knows ${knows:-none}." >&2; exit 78; }
}

# Check the manager's loaded command, not the fragment on disk. Both the
# installer and the transfer timers need this before changing the link.
loaded() {
  local unit=forgerie-rs-server.service start bash=/run/current-system/sw/bin/bash
  [[ $(systemctl --user show -p NeedDaemonReload --value "$unit") == no ]] || return 1
  start=$(systemctl --user show -p ExecStart --value "$unit") || return 1
  [[ $start == "{ path=$bash ; argv[]=$bash $state/post-read.sh ; "* && $start != *'} {'* && $start != *$'\n'* ]]
}

case $#:${1-} in
  0:) build=$(readlink -e "$state/server") || refuse ;;
  2:--install) build=$(readlink -e "$2") || refuse ;;
  # New callers must not mistake the old post-only guard for this one.
  2:--loaded|2:--loaded-scoped) loaded || refuse; build=$(readlink -e "$2") || refuse ;;
  *) refuse ;;
esac
# Recheck on reboot and restore too. A reviewed rescue can still run when
# the active roots are broken, without accepting an unreviewed fallback.
rescue=$(readlink -e "$pins/rescue/server") || refuse
pair rescue "$rescue" || refuse
[[ $build == "$rescue" ]] || pair active "$build" || refuse
known
[ "$#" = 0 ] || exit 0
unset FORGERIE_RUNNER
exec "$build/bin/forgerie-server"
