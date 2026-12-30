# A trial on a snapshot of the store, in a cage: no network, own processes, nothing of the real store. As root: cat cage.py once.py | once.sh OLD NEW, or long.py in its place
set -eu; W=/run/forgerie-once; T=/permafrost/forgerie-once; OLD=$1 NEW=$2; P=$(readlink -f /run/current-system/sw/bin/python3)
# What a start left that a restart of the machine cut.
systemctl stop forgerie-once 2>/dev/null || true; [ ! -e $T ] || btrfs -q subvolume delete $T; rm -rf $W
trap 'btrfs -q subvolume delete $T; rm -rf $W' EXIT
S=$(ls -d /permafrost/snapshots/chats.* | tail -1); btrfs -q subvolume snapshot "$S" $T; mkdir -p $W; cat >$W/cage.py; chmod a+rx $W; chmod a+r $W/cage.py; echo "copy of $S"
systemd-run --quiet --wait --pipe --collect --unit=forgerie-once -p User=forgerie -p PrivateNetwork=yes -p ProtectSystem=strict -p PrivateTmp=yes -p NoNewPrivileges=yes -p ProtectHome=yes -p TemporaryFileSystem=/var/lib:ro -p BindPaths=$T:/var/lib/forgerie -p InaccessiblePaths=/run/user -p InaccessiblePaths=-/run/secrets -p InaccessiblePaths=/permafrost -p PrivatePIDs=yes -p MemoryMax=6G -p MemorySwapMax=1G -p IOWeight=30 -p CPUWeight=30 -p RuntimeMaxSec=2700 -p BindReadOnlyPaths=$W/cage.py:/tmp/cage.py --setenv=PATH=/run/current-system/sw/bin $P /tmp/cage.py "$OLD" "$NEW"
