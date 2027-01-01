# rokko-try: start the tablet differently, without changing the system.
#
#   rokko-try once [--dtb FILE] [PARAMETER...]   the next start only
#   rokko-try menu [--dtb FILE] [PARAMETER...]   an entry for the boot menu
#   rokko-try undo                               take both away
#   rokko-try done                               (tabs6-boot-good) the one start is over
#
# Both use the kernel and system of the current entry. The one start is the
# preferred entry with one try, as Korri's `tabs6-esp fsck-once` does it: the
# start after it is the current entry again, whatever happened. Such a start is
# marked rokko.try=1, and tabs6-boot-good accepts nothing in it.
set -euo pipefail
ESP=/dev/disk/by-partlabel/cache
mnt='' loop=''
stop() { echo "rokko-try: $*" >&2; exit 1; }
cleanup() {
  if [ -n "$mnt" ] && mountpoint -q "$mnt"; then umount "$mnt"; fi
  if [ -n "$loop" ]; then losetup -d "$loop"; fi
  if [ -n "$mnt" ]; then rmdir "$mnt"; fi
}
open_esp() {
  [ "$(id -u)" = 0 ] || stop 'run it as root'
  trap cleanup EXIT
  loop=$(losetup --find --show --sector-size 512 "$ESP")
  mnt=$(mktemp -d /run/rokko-try.XXXXXX)
  mount -t vfat -o noatime "$loop" "$mnt"
  entries=$mnt/loader/entries
}
# The same words as Korri's tabs6-esp: tabs6-boot-good compares them.
loader() { # preferred default
  printf 'preferred %s\ndefault %s\ntimeout 3\neditor no\nconsole-mode keep\n' "$1" "$2" > "$mnt/loader/loader.conf.new"
  mv -f "$mnt/loader/loader.conf.new" "$mnt/loader/loader.conf"
}
end_once() {
  local file had=no
  for file in "$entries"/rokko-once.conf "$entries"/rokko-once+*.conf; do
    if [ -f "$file" ]; then had=yes; rm "$file"; fi
  done
  if [ $had = yes ]; then
    loader tabs6-current.conf tabs6-lastgood.conf
    rm -f "$mnt/tabs6/rokko-once.dtb"
    echo 'the one start is over; the current entry is preferred again'
  fi
}

kind=${1:-}
case $kind in
  done) open_esp; end_once; sync ;;
  undo)
    open_esp
    end_once
    rm -f "$entries/rokko-menu.conf" "$mnt/tabs6/rokko-menu.dtb"
    sync
    echo 'nothing of rokko-try is left' ;;
  once | menu)
    shift
    dtb=''
    if [ "${1:-}" = --dtb ]; then dtb=${2:?--dtb FILE}; shift 2; [ -s "$dtb" ] || stop "no device tree $dtb"; fi
    [ -n "$dtb" ] || [ $# -gt 0 ] || stop 'give --dtb FILE or a kernel parameter'
    open_esp
    current=''
    for file in "$entries"/tabs6-current.conf "$entries"/tabs6-current+*.conf; do
      if [ -f "$file" ]; then current=$file; fi
    done
    [ -n "$current" ] || stop 'no current entry'
    name=rokko-menu.conf title='rokko, tried by hand'
    if [ "$kind" = once ]; then
      # The start after it takes the current entry, so that one must be good.
      [ "${current##*/}" = tabs6-current.conf ] || stop "the current entry is not accepted yet (${current##*/})"
      grep -q "^options init=$(readlink -e /run/booted-system)/init " "$current" || stop 'this is not the system of the current entry'
      name=rokko-once+1-0.conf title='rokko, one start'
      end_once > /dev/null
    fi
    tree=$(sed -n 's/^devicetree //p' "$current")
    if [ -n "$dtb" ]; then
      tree=/tabs6/rokko-$kind.dtb
      cp "$dtb" "$mnt$tree.new"
      mv -f "$mnt$tree.new" "$mnt$tree"
    fi
    {
      echo "title $title"
      sed -n 's/^\(version\|linux\) /&/p' "$current"
      echo "sort-key rokko-$kind"
      echo "devicetree $tree"
      echo "$(sed -n 's/^options /&/p' "$current") rokko.try=1${*:+ $*}"
    } > "$entries/$name.new"
    mv -f "$entries/$name.new" "$entries/$name"
    if [ "$kind" = once ]; then loader rokko-once.conf tabs6-current.conf; fi
    sync
    cat "$entries/$name"
    if [ "$kind" = once ]; then
      echo 'The next start uses this, once. Nothing was restarted.'
    else
      echo 'Hold volume-down at power-on and choose it.'
    fi ;;
  *) stop 'usage: rokko-try once|menu [--dtb FILE] [PARAMETER...] | undo' ;;
esac
