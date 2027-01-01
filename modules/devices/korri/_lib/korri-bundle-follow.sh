# korri-bundle-follow check    does Korri run what this system brought?
# korri-bundle-follow switch   make it so; not while a game runs
#
# Korri keeps its services (korrid, InputPlumber, inputd, the signer) in a
# bundle that outlives the system: a new system only names one, and Korri takes
# it only on a device that has none. docs/operations/korri-bundle.md.
#
# Exit code: 0 the same, 1 different or not switched, 2 cannot tell.
set -euo pipefail
# The check points this at its own files.
root=${KORRI_BUNDLE_FOLLOW_ROOT:-}
system=$root/run/current-system

stop() { echo "korri-bundle-follow: $*" >&2; exit 2; }

case ${1:-} in check | switch) ;; *) stop 'usage: korri-bundle-follow check|switch' ;; esac
[ -n "$root" ] || [ "$(id -u)" = 0 ] || stop 'run it as root'

# From the unit, so that the script also works from outside on a system that
# does not have it yet: ssh root@HOST bash -s -- check < this file
unit=$system/etc/systemd/system/korri-bundle-selector.service
[ -f "$unit" ] || stop 'this system has no Korri bundle'
wanted=$(sed -n 's/^Environment="KORRI_BUNDLE_INITIAL_PACKAGE=\(.*\)"$/\1/p' "$unit")
selector=$(sed -n 's/^ExecStart=\([^ ]*korri-bundle-select\) initialize .*/\1/p' "$unit")
[ -n "$wanted" ] && [ -x "$wanted/bin/korrid" ] && [ -x "$selector" ] || stop "cannot read the bundle from $unit"

same() {
  local active pid running
  active=$(readlink -e "$root/nix/var/nix/gcroots/korri-bundle/active") || active=none
  pid=$(systemctl show korrid.service --property=MainPID --value)
  running=$(readlink "$root/proc/$pid/exe") || running=none
  echo "system:  $wanted"
  echo "active:  $active"
  echo "korrid:  $running"
  [ "$active" = "$(readlink -e "$wanted")" ] && [ "$running" = "$(readlink -e "$wanted/bin/korrid")" ]
}

if same; then
  echo 'SAME: Korri runs what this system brought'
  exit 0
fi
if [ "$1" = check ]; then
  echo 'DIFFERENT: korri-bundle-follow switch takes the bundle of this system'
  exit 1
fi

games=$(systemctl list-units --plain --no-legend --state=active,activating,reloading,deactivating 'korri-game-*')
if [ -n "$games" ]; then
  echo "$games"
  echo 'NOT SWITCHED: a game runs, and could lose its controllers. End it first'
  exit 1
fi
# Restarts Korri's services, waits up to 30 s, and restores the old bundle when
# they do not come up.
"$selector" switch "$wanted" "$system/sw/bin/systemctl" || { echo 'NOT SWITCHED: see the line above'; exit 1; }
if same; then
  echo 'SAME: switched'
else
  echo 'DIFFERENT: the bundle is the right one, but another korrid runs (a development korrid?)'
  exit 1
fi
