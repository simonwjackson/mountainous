# guarded NAME COMMAND...: run something that can hang or reset the tablet. The
# file NAME-started is on the disk before it starts and goes when it returns,
# so after a hang the next boot does without it and the way in stays open. Not
# more than once per boot: a switch starts failed units again.
{ pkgs }:
pkgs.writeShellScript "tabs9u-guarded" ''
  started=/var/lib/tabs9u/$1-started
  if [ -e "/run/tabs9u-$1" ]; then echo "already done in this boot"; exit 0; fi
  touch "/run/tabs9u-$1"; shift
  if [ -e "$started" ]; then
    echo "<3>The last start did not come back, so this boot skips it. To try again: rm $started, then reboot." >&2
    exit 1
  fi
  mkdir -p /var/lib/tabs9u
  touch "$started"
  # A planned restart in the middle is no hang: the shell notes the TERM, waits for the
  # command and goes on. For that systemd must send TERM only to this shell (KillMode
  # = "mixed") and give the command 15 s. A command that had to be killed (137) hung.
  trap : TERM
  journalctl --sync || true
  sync
  code=0
  "$@" || code=$?
  [ "$code" = 137 ] || rm "$started"
  exit "$code"
''
