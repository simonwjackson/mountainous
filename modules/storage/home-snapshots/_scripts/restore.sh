# Brings a file or folder of a home back from a snapshot. For root only: nobody
# else can enter the folder with the snapshots.
# usage: home-restore PATH            the snapshots that have it, oldest first
#        home-restore PATH TIME       back to PATH, TIME as the list shows it
# What is at PATH now stays: the old one then comes back as PATH.from-TIME.
# The bytes are shared with the snapshot, so it takes seconds and no room.
dir=${SNAPSHOTS:-/permafrost/snapshots}
usage() { echo "usage: home-restore PATH [TIME], PATH in a home or in an area with snapshots" >&2; exit 2; }
[ "$#" -ge 1 ] && [ "$#" -le 2 ] || usage
path=$(realpath -ms -- "$1")
# A subvolume mounted below /home has snapshots of its own. SNAPSHOTS_OF: lines "NAME PATH"; the longest that fits counts.
name=home base=/home
while read -r n p; do
  [ -n "$n" ] || continue
  # The folder of the subvolume itself too: in /home's snapshots it is empty, and an empty folder is no restore.
  case $path/ in "$p"/*) [ "$name" != home ] && [ "${#p}" -le "${#base}" ] || { name=$n; base=$p; } ;; esac
done <<<"${SNAPSHOTS_OF:-}"
# In no such subvolume: then it has to be something in a home.
[ "$name" != home ] || case $path in /home/*/*) ;; *) usage ;; esac
rel=${path#"$base"}; rel=${rel#/}; rel=${rel:-.}
# What is mounted below the path is a file system of its own and is in no snapshot of this one.
below=$(findmnt -rn -o TARGET | grep -F "$path/" || true)

# While this lives no snapshot is deleted (home-snapshots.nix). The kernel
# drops the lock with the process, however that one ends.
exec 9>"${LOCK:-/run/lock/home-restore.lock}"
flock --shared 9

if [ "$#" = 1 ]; then
  last=
  for snapshot in "$dir/$name".*; do
    [ -e "$snapshot/$rel" ] || [ -L "$snapshot/$rel" ] || continue
    last=${snapshot##*/"$name".}
    at=${last%%_*}
    [ -n "${shown:-}" ] || printf '%-18s %s\n' "TIME (UTC)" "in Denver"
    shown=1
    printf '%-18s %s\n' "$last" "$(TZ=America/Denver date -d "${at:0:8} ${at:9:2}:${at:11:2} UTC" '+%a %b %-d, %-I:%M %p')"
  done
  if [ -z "$last" ]; then
    echo "home-restore: no snapshot has $path" >&2
    exit 1
  fi
  echo
  echo "Next, with a TIME from before the accident (the newest can already hold the damage):"
  echo "  home-restore $(printf %q "$path") TIME"
  exit 0
fi

from=$dir/$name.$2/$rel
[ -d "$dir/$name.$2" ] || { echo "home-restore: there is no snapshot of $2; without a time it lists them" >&2; exit 1; }
[ -e "$from" ] || [ -L "$from" ] || { echo "home-restore: $path is not in the snapshot of $2" >&2; exit 1; }
to=$path
if [ -e "$path" ] || [ -L "$path" ]; then to=$path.from-$2; fi
if [ -e "$to" ] || [ -L "$to" ]; then echo "home-restore: $to is there already" >&2; exit 1; fi
# Whose it is: in /home the first folder says so, in a subvolume of its own its top.
top=$dir/$name.$2; [ "$name" != home ] || top=$top/${rel%%/*}
if [ -d "$from" ] && [ ! -L "$from" ] && [ -z "$(ls -A -- "$from")" ]; then echo "home-restore: $path was empty at $2; nothing is brought back" >&2; exit 1; fi
owner=$(stat -c %u -- "$top")
group=$(stat -c %g -- "$top")
as=(setpriv "--reuid=$owner" "--regid=$group" --clear-groups)
# Root copies into a folder that only the owner may enter, and the owner moves
# it to its place, so a link in his home cannot lead root astray.
staging=$(mktemp -d /home/.home-restore.XXXXXX)
trap 'rm -rf -- "$staging"' EXIT
if [ "$rel" = . ]; then cp -a --reflink=always -- "$from/." "$staging/it"; else cp -a --reflink=always -- "$from" "$staging/it"; fi
chown "$owner:$group" "$staging"
"${as[@]}" mkdir -p -- "$(dirname "$to")"
# To move a folder its owner must be able to write in it; the mode comes back after.
mode=
if [ -d "$staging/it" ] && [ ! -L "$staging/it" ]; then
  mode=$(stat -c %a -- "$staging/it")
  chmod u+rwx -- "$staging/it"
fi
"${as[@]}" mv -T -- "$staging/it" "$to"
[ -z "$mode" ] || "${as[@]}" chmod "$mode" -- "$to"
echo "$to is back as it was at $2 UTC"
[ -z "$below" ] || { echo "NOT in it, since each is a file system of its own; bring it back by its own path:"; echo "$below"; }
echo "node_modules, Rust's target folders and named caches are in no snapshot: they are empty, so install or build again."
