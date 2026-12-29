# Fetch to a private staging area. Never let a remote path replace an
# existing file, even if it changed from a file to a directory on Yari.
repo=$1 source=$2
incoming=$(mktemp -d "$repo/.incoming.XXXXXXXX")
trap 'rm -rf -- "$incoming"' EXIT
# Transfer only missing data. No symlinks, devices, permissions or owners.
# --compare-dest skips immutable files on later runs; never copy locks.
rsync -rt --compare-dest="$repo" --exclude=/locks/ "$source/" "$incoming/"
mkdir -p "$repo/locks"
# Only publish complete files, and publish snapshot markers last. A file
# that vanished on Yari remains here. Keep Yari's times for the age alert.
for tree in config keys data index snapshots; do
  if [ -e "$incoming/$tree" ]; then
    cp -alT --update=none "$incoming/$tree" "$repo/$tree"
  fi
done
