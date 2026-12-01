# Choose what the phone starts at power-on: Linux or Android. Edits the
# `default` line of Canoe's canoe.cfg on the ESP and nothing else; the ESP
# is the only place it writes (never misc, persist or efisp).
#
# Usage: nx809j-boot-default [linux|android-a] [ESP mount, default /boot]
#   without an entry: print the current default
#
# Canoe keeps canoe.cfg.prev as its fallback copy (wiki/docs/canoe-cfg.md,
# "Empty or invalid configuration"); this tool writes it the same way: the
# previous file becomes canoe.cfg.prev, the new one replaces canoe.cfg by
# rename. Volume Up at power-on still opens Canoe's menu with both entries.
set -euo pipefail

esp=${2:-/boot}
cfg=$esp/canoe.cfg
[ -f "$cfg" ] || { echo "no $cfg (is the esp partition mounted at $esp?)" >&2; exit 1; }

if [ $# = 0 ]; then
	sed -n 's/^default //p' "$cfg"
	exit 0
fi

case $1 in
linux | android-a) ;;
*) echo "usage: nx809j-boot-default [linux|android-a] [ESP mount]" >&2; exit 2 ;;
esac
grep -q "^entry $1\$" "$cfg" || { echo "$cfg has no entry $1" >&2; exit 1; }

tmp=$esp/.canoe-cfg-new
sed "s/^default .*/default $1/" "$cfg" > "$tmp"
grep -q "^default $1\$" "$tmp" || { rm -f "$tmp"; echo "$cfg has no default line" >&2; exit 1; }
cp "$cfg" "$esp/canoe.cfg.prev"
sync -f "$esp/canoe.cfg.prev"
mv -f "$tmp" "$cfg"
sync -f "$cfg"
echo "default: $1"
