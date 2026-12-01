#!/usr/bin/env nix-shell
#!nix-shell -i bash -p mtools coreutils gnugrep util-linux
# Dry run of the host rename on a copy of the ESP (tsurugi -> asama).
#
#   esp-rename-test.sh ESP_IMAGE_OR_DIR NEW_TOPLEVEL [HOST]
#
# ESP_IMAGE_OR_DIR: a FAT image (the bring-up esp.img) or a directory copied
# read-only from the phone's /boot. NEW_TOPLEVEL: the asama system. Runs
# ../system/esp-install.sh on a scratch copy, three times:
#   1. it fails before the new default is written (loader.conf read-only):
#      the old default entry and its files must still be there;
#   2. it completes: the default is <host>.conf, its files exist, the old
#      NixOS entry and directory are gone, the boot chain files are intact;
#   3. it runs again: idempotent.
# Reports the free space needed for both entries at once.
set -euo pipefail
src=${1:?esp image or dir}; top=${2:?new toplevel}; host=${3:-asama}
here=$(cd "$(dirname "$0")" && pwd)
install=$here/../system/esp-install.sh
w=$(mktemp -d); trap 'chmod -R u+w "$w"; rm -rf "$w"' EXIT
fresh() {
	rm -rf "$w/esp"; mkdir -p "$w/esp"
	if [ -d "$src" ]; then cp -a "$src/." "$w/esp/"
	else MTOOLS_SKIP_CHECK=1 mcopy -s -i "$src" '::/*' "$w/esp/"; fi
	chmod -R u+w "$w/esp"
}
run() { NX809J_ESP=$w/esp NX809J_ESP_TEST=1 NX809J_HOST=$host \
	NX809J_DTB=qcom/kaanapali-nubia-nx809j.dtb bash "$install" "$top"; }
default_ok() { # the default entry exists and every file it names exists
	d=$(awk '$1=="default"{print $2}' "$w/esp/loader/loader.conf")
	e=$w/esp/loader/entries/$d
	[ -f "$e" ] || { echo "FAIL: default $d has no entry"; return 1; }
	for k in linux initrd devicetree; do
		f=$(awk -v k=$k '$1==k{print $2}' "$e"); [ -z "$f" ] && continue
		[ -s "$w/esp$f" ] || { echo "FAIL: $d names missing $f"; return 1; }
	done
	echo "ok: default $d is bootable"
}

fresh
old=$(awk '$1=="default"{print $2}' "$w/esp/loader/loader.conf")
echo "before: default $old; $(du -sh "$w/esp/${old%.conf}" | cut -f1) in /${old%.conf}"
default_ok

echo "== 1. fail before the default moves"
chmod a-w "$w/esp/loader"
if run >"$w/log" 2>&1; then echo "FAIL: expected an error"; exit 1; fi
chmod u+w "$w/esp/loader"
default_ok
grep -q "^default $old\$" "$w/esp/loader/loader.conf" && echo "ok: default still $old"
need=$(du -sk "$w/esp" | cut -f1)

echo "== 2. complete"
fresh; run
default_ok
grep -q "^default $host.conf\$" "$w/esp/loader/loader.conf" && echo "ok: default is $host.conf"
[ "$old" = "$host.conf" ] || { [ ! -e "$w/esp/loader/entries/$old" ] && [ ! -e "$w/esp/${old%.conf}" ] && echo "ok: $old removed"; }
for f in canoe.cfg boot_a.efi EFI/BOOT/BOOTAA64.EFI nx809j/mu/MU.fd EFI/systemd/systemd-bootaa64.efi; do
	[ -s "$w/esp/$f" ] || { echo "FAIL: boot chain lost $f"; exit 1; }
done; echo "ok: boot chain intact"
grep -q "^timeout 0" "$w/esp/loader/loader.conf" && echo "ok: timeout kept"

echo "== 3. again (idempotent)"
run >/dev/null; default_ok

echo "peak size with both entries: $((need / 1024)) MiB of the 1024 MiB ESP"
