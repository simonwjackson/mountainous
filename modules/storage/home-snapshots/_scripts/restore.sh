# Brings a file or folder of a home back from a snapshot. For root only: nobody
# else can enter the folder with the snapshots.
# usage: home-restore PATH            the snapshots that have it, oldest first
#        home-restore PATH TIME       back to PATH, TIME as the list shows it
# What is at PATH now stays: the old one then comes back as PATH.from-TIME.
dir=/permafrost/snapshots
usage() { echo "usage: home-restore /home/USER/PATH [TIME]" >&2; exit 2; }
[ "$#" -ge 1 ] && [ "$#" -le 2 ] || usage
path=$(realpath -ms -- "$1")
case $path in /home/*/*) ;; *) usage ;; esac
rel=${path#/home/}
if [ "$#" = 1 ]; then
  for snapshot in "$dir"/home.*; do
    [ ! -e "$snapshot/$rel" ] || printf '%s  %s\n' "${snapshot##*/home.}" "$(du -sh -- "$snapshot/$rel" | cut -f1)"
  done
  exit 0
fi
from=$dir/home.$2/$rel
[ -e "$from" ] || { echo "home-restore: $path is not in the snapshot of $2" >&2; exit 1; }
to=$path
[ ! -e "$path" ] || to=$path.from-$2
[ ! -e "$to" ] || { echo "home-restore: $to is there already" >&2; exit 1; }
owner=$(stat -c %u -- "$dir/home.$2/${rel%%/*}")
group=$(stat -c %g -- "$dir/home.$2/${rel%%/*}")
as=(setpriv "--reuid=$owner" "--regid=$group" --clear-groups)
# Root reads and the owner writes, so a link in his home cannot lead root astray.
"${as[@]}" mkdir -p -- "$(dirname "$to")"
staging=$("${as[@]}" mktemp -d -- "$(dirname "$to")/.home-restore.XXXXXX")
tar --xattrs --sparse -C "$(dirname "$from")" -cf - -- "$(basename "$from")" |
  "${as[@]}" tar --xattrs -C "$staging" -xpf -
"${as[@]}" mv -T -- "$staging/$(basename "$from")" "$to"
"${as[@]}" rmdir -- "$staging"
echo "$to is back as it was at $2"
