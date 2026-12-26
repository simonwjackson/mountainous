# Brings a file or folder of a home back from a snapshot. For root only: nobody
# else can enter the folder with the snapshots.
# usage: home-restore PATH            the snapshots that have it, oldest first
#        home-restore PATH TIME       back to PATH, TIME as the list shows it
# What is at PATH now stays: the old one then comes back as PATH.from-TIME.
# The bytes are shared with the snapshot, so it takes seconds and no room.
dir=/permafrost/snapshots
usage() { echo "usage: home-restore /home/USER/PATH [TIME]" >&2; exit 2; }
[ "$#" -ge 1 ] && [ "$#" -le 2 ] || usage
path=$(realpath -ms -- "$1")
case $path in /home/*/*) ;; *) usage ;; esac
rel=${path#/home/}

# While this lives no snapshot is deleted (home-snapshots.nix). The kernel
# drops the lock with the process, however that one ends.
exec 9>/run/lock/home-restore.lock
flock --shared 9

if [ "$#" = 1 ]; then
  last=
  for snapshot in "$dir"/home.*; do
    [ -e "$snapshot/$rel" ] || [ -L "$snapshot/$rel" ] || continue
    last=${snapshot##*/home.}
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
  echo "Next, with the last time before the accident:"
  echo "  home-restore $(printf %q "$path") $last"
  exit 0
fi

from=$dir/home.$2/$rel
[ -d "$dir/home.$2" ] || { echo "home-restore: there is no snapshot of $2; without a time it lists them" >&2; exit 1; }
[ -e "$from" ] || [ -L "$from" ] || { echo "home-restore: $path is not in the snapshot of $2" >&2; exit 1; }
to=$path
if [ -e "$path" ] || [ -L "$path" ]; then to=$path.from-$2; fi
if [ -e "$to" ] || [ -L "$to" ]; then echo "home-restore: $to is there already" >&2; exit 1; fi
owner=$(stat -c %u -- "$dir/home.$2/${rel%%/*}")
group=$(stat -c %g -- "$dir/home.$2/${rel%%/*}")
as=(setpriv "--reuid=$owner" "--regid=$group" --clear-groups)
# Root copies into a folder that only the owner may enter, and the owner moves
# it to its place, so a link in his home cannot lead root astray.
staging=$(mktemp -d /home/.home-restore.XXXXXX)
trap 'rm -rf -- "$staging"' EXIT
cp -a --reflink=always -- "$from" "$staging/it"
chown "$owner:$group" "$staging"
"${as[@]}" mkdir -p -- "$(dirname "$to")"
"${as[@]}" mv -T -- "$staging/it" "$to"
echo "$to is back as it was at $2 UTC"
echo "node_modules, Rust's target folders and named caches are in no snapshot: they are empty, so install or build again."
