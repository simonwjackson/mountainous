#!/usr/bin/env bash
# Rebuild the Perpetua kernel after a small change and pack it, in minutes.
#
#   warm.sh [--tree] OUTPUT_DIR
#
# Runs on zao and works on aka, in ~/src/tabs9u-perpetua:
#   linux/ build/  the warm source and object tree
#   base/          a finished set from .#tabs9u-perpetua-sets (perpetua/)
# It sends this folder, prepares the tree as perpetua.nix does, builds, and
# replaces the kernel in boot.img of the base set. The other three images stay.
# With --tree it does not prepare: it builds linux/ as you edited it on aka and
# writes your edits to OUTPUT_DIR/warm.patch. Bring them into ./patches later, or
# the next Nix build loses them.
#
# OUTPUT_DIR gets the set (bash OUTPUT_DIR/set/restore.sh writes it to the
# tablet) and lib/modules of the kernel. JOBS sets the number of compilers (12).
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
mode=prepare
if [ "${1:-}" = --tree ]; then mode=tree; shift; fi
out=${1:?usage: warm.sh [--tree] OUTPUT_DIR}
work=src/tabs9u-perpetua
aka() { ssh -F /dev/null -o BatchMode=yes simon@aka "$@"; }
start=$SECONDS
rsync -e 'ssh -F /dev/null' -rc --delete "$here/" "simon@aka:$work/src/"
aka "cd $work && JOBS=${JOBS:-12} nice -n 5 bash src/warm-remote.sh $mode"
built=$SECONDS
mkdir -p "$out"
rsync -e 'ssh -F /dev/null' -a --delete "simon@aka:$work/out/" "$out/"
(cd "$out/set" && sha256sum --quiet -c SHA256SUMS)
echo "built and packed in $((built - start)) s, fetched in $((SECONDS - built)) s: $out"
