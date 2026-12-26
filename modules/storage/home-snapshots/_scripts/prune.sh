# Deletes the oldest snapshots while the disk has less free than it should.
# usage: home-snapshots-prune DIR NAME MIN_FREE_BYTES KEEP
# The KEEP newest stay in any case: a full disk is a smaller loss than no way back.
dir=$1 name=$2 want=$3 keep=$4
free() { btrfs filesystem usage -b "$dir" | awk '/Free \(estimated\)/ { print $3; exit }'; }
while have=$(free); [ "$have" -lt "$want" ]; do
  mapfile -t all < <(find "$dir" -mindepth 1 -maxdepth 1 -name "$name.*" -printf '%f\n' | sort)
  if [ "${#all[@]}" -le "$keep" ]; then
    echo "only $have bytes are free, and ${#all[@]} snapshots stay: something else fills the disk" >&2
    exit 0
  fi
  echo "$have bytes free, less than $want: deleting ${all[0]}"
  btrfs subvolume delete --commit-after "$dir/${all[0]}"
  # The space comes back only when the cleaner is through with it.
  btrfs subvolume sync "$dir"
done
