# Turns node_modules and Rust's target folders into subvolumes of their own,
# so that a snapshot of the home leaves them out. Runs as the owner of the
# folders, who may create subvolumes but never delete a snapshot.
# usage: home-snapshots-outside FOLDER...
busy() { # a process of this user stands or writes in the project
  local link
  for link in /proc/[0-9]*/cwd /proc/[0-9]*/fd/*; do
    case $(readlink "$link" 2>/dev/null || true) in "$1" | "$1"/*) return 0 ;; esac
  done
  return 1
}
for root in "$@"; do
  [ -d "$root" ] || continue
  # -xdev: a subvolume is a device of its own, so what is done is not read again.
  find "$root" -xdev -type d \( -name node_modules -o -name target \) -prune -print0 |
    while IFS= read -r -d '' dir; do
      # A subvolume's own folder has inode 256.
      [ "$(stat -c %i "$dir")" != 256 ] || continue
      [ "$(basename "$dir")" = node_modules ] || [ -e "$dir/CACHEDIR.TAG" ] || [ -e "$dir/.rustc_info.json" ] || continue
      project=$(dirname "$dir")
      if git -C "$project" ls-files --error-unmatch "$dir" >/dev/null 2>&1; then continue; fi
      if busy "$project"; then continue; fi
      new=$project/.$(basename "$dir").outside-snapshots
      [ ! -e "$new" ] || rm -rf -- "$new"
      btrfs -q subvolume create "$new"
      if cp -a --reflink=auto -- "$dir/." "$new/" && ! busy "$project"; then
        mv --exchange -T -- "$new" "$dir"
        echo "outside the snapshots: $dir"
      fi
      rm -rf -- "$new"
    done
done
