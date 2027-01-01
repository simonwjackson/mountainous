# korri-bundle-follow with systems, bundles and processes of our own.
set -euo pipefail
script=$1
w=$(mktemp -d)
export KORRI_BUNDLE_FOLLOW_ROOT=$w W=$w
for b in old new; do
  mkdir -p "$w/store/$b/bin" "$w/store/korrid-$b"
  install -m755 /dev/null "$w/store/korrid-$b/korrid"
  ln -s "$w/store/korrid-$b/korrid" "$w/store/$b/bin/korrid"
done
# What Korri's selector does: the link, then the restart.
cat > "$w/store/korri-bundle-select" <<'END'
#!/bin/sh
echo "$*" >> "$W/calls"
[ ! -e "$W/fails" ] || { echo 'candidate services failed; prior bundle restored' >&2; exit 1; }
ln -sfn "$2" "$W/nix/var/nix/gcroots/korri-bundle/active"
[ -e "$W/override" ] || ln -sfn "$(readlink -f "$2/bin/korrid")" "$W/proc/42/exe"
END
sed -i "1s|.*|#!$(command -v sh)|" "$w/store/korri-bundle-select"
chmod +x "$w/store/korri-bundle-select"
mkdir -p "$w"/{run/current-system/etc/systemd/system,nix/var/nix/gcroots/korri-bundle,proc/42}
printf '[Service]\nEnvironment="KORRI_BUNDLE_INITIAL_PACKAGE=%s"\nEnvironment="PATH=/x"\nExecStart=%s initialize ${KORRI_BUNDLE_INITIAL_PACKAGE}\n' \
  "$w/store/new" "$w/store/korri-bundle-select" > "$w/run/current-system/etc/systemd/system/korri-bundle-selector.service"
systemctl() {
  case "$1" in
    show) echo 42 ;;
    list-units) if [ -e "$W/game" ]; then echo 'korri-game-abc.service loaded active running A game'; fi ;;
    *) return 9 ;;
  esac
}
export -f systemctl
given() { # bundle that is active and runs
  rm -f "$w"/{calls,game,fails,override}
  ln -sfn "$w/store/$1" "$w/nix/var/nix/gcroots/korri-bundle/active"
  ln -sfn "$w/store/korrid-$1/korrid" "$w/proc/42/exe"
}
run() { # name, command, wanted exit code, words in the answer, calls of the selector
  local rc=0 calls=0
  bash "$script" "$2" > "$w/out" 2>&1 || rc=$?
  [ ! -e "$w/calls" ] || calls=$(wc -l < "$w/calls")
  if [ "$rc" != "$3" ] || ! grep -q "$4" "$w/out" || [ "$calls" != "$5" ]; then
    echo "FAIL $1: exit $rc, $calls calls"; cat "$w/out"; exit 1
  fi
  echo "PASS $1"
}
given new; run 'same: check' check 0 '^SAME' 0
given new; touch "$w/game"; run 'same, game running: switch has nothing to do' switch 0 '^SAME' 0
given old; run 'different: check reports and changes nothing' check 1 '^DIFFERENT' 0
given old; run 'different: switch' switch 0 '^SAME: switched' 1
grep -qx "switch $w/store/new $w/run/current-system/sw/bin/systemctl" "$w/calls"
given old; touch "$w/game"; run 'game running: check still reports' check 1 '^DIFFERENT' 0
given old; touch "$w/game"; run 'game running: switch refuses' switch 1 'a game runs' 0
given old; touch "$w/fails"; run 'services do not come up' switch 1 '^NOT SWITCHED' 1
given old; touch "$w/override"; run 'a development korrid stays' switch 1 'another korrid runs' 1
given new; rm "$w/run/current-system/etc/systemd/system/korri-bundle-selector.service"
run 'no bundle on this system' check 2 'no Korri bundle' 0
