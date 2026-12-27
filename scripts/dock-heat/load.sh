#!/usr/bin/env bash
# The load of the dock test: compiling on the device itself. A `nix build` would go to another machine, since both devices have
# max-jobs 0. While it is watched it has no way to Nix's daemon and none to the network's caches, so all is made ready before.
#
#   load.sh prepare <forgerie-rs checkout>   as simon, on the device: the tools and the crates; an hour before the test
#   load.sh run                              builds one crate after the other from the beginning, for ever
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
case ${1-} in
prepare)
  from=$(realpath "${2:?a checkout of forgerie-rs}")
  rm -rf "$here/src"
  cp -r "$from" "$here/src"
  cd "$here/src"
  # The shell's settings as a file: `run` has no nix. A root, so that no clean-up takes the tools.
  nix develop --profile "$here/shell" -c bash -c 'export -p' | grep -E ' (PATH|PKG_CONFIG_PATH|LD_LIBRARY_PATH|NIX_[A-Z_a-z0-9]+)=' >"$here/env.sh"
  nix develop "$here/shell" -c cargo fetch --locked
  # A small build shows that all is there.
  (cd "$here" && ONCE="-p forgerie-condition" ./load.sh run)
  echo "ready: $here"
  ;;
run)
  # shellcheck source=/dev/null
  . "$here/env.sh"
  export CARGO_NET_OFFLINE=true RUSTC_WRAPPER='' CARGO_TARGET_DIR=$here/target CARGO_INCREMENTAL=0
  cd "$here/src"
  while :; do
    rm -rf "$CARGO_TARGET_DIR"
    # shellcheck disable=SC2086
    cargo build --release ${ONCE:--p forgerie-server -p forgerie-launch}
    [ -z "${ONCE:-}" ] || exit 0
  done
  ;;
*) sed -n '2,7p' "$0" >&2; exit 64 ;;
esac
