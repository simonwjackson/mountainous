# Make nx809j-firmware.tar.gz, the one input of ./default.nix, from the
# phone's firmware unpacked from its EDL dumps. Reads only. The tarball holds
# proprietary files signed for this phone: never commit it, never upload it.
#
#   nx809j-firmware-tarball [firmware dir] [output dir] [persist image]
#
# firmware dir defaults to ~/nx809j-edl/firmware (vendor/, modem/, bluetooth/,
# soccp/, dsp/). The output dir defaults to
# ${XDG_STATE_HOME:-~/.local/state}/korri/nx809j-firmware.
#
# The persist image defaults to ~/nx809j-edl/backup/pass1/persist.img.
# The archive keeps the firmware source paths. It holds exactly the sources that the
# port's scripts/firmware-files.sh maps (Reixo0/nx809j-mainline 6a674f0),
# plus dsp/adsp for the audio PD (firmware-files.sh share) and dsp/cdsp for
# the CDSP's FastRPC shells (../system/npu.nix):
#
#   vendor/firmware    gen80200_zap.mbn vpu40_2v.mbn aw882xx_acf.bin aw9620x_reg_{0,1}.bin
#   modem/image        {adsp,adsp_dtb,cdsp,cdsp_dtb,modem,modem_dtb,ipa_fws}.mdt + .bNN,
#                      modemr.jsn, modem_pr/, modem_oem/,
#                      peach/{amss20.bin,phy_ucode20.elf,aux_ucode20.elf,bdwlan.elf,
#                             regdb.bin,qdss_trace_config_v2.cfg}
#   bluetooth/image    brhbtfw20.mbn brhbtnv20.*
#   soccp/image        soccp.mbn soccp_dtb.mbn
#   dsp/adsp           every file
#   dsp/cdsp           every file (fastrpc_shell_3, fastrpc_shell_unsigned_3, ...)
#   sensors/           vendor config and this phone's persist registry
#
# The archive is reproducible (sorted names, zero times, owner 0, gzip -n),
# so the same input gives the hash pinned in ./default.nix.
src=${1:-$HOME/nx809j-edl/firmware}
out=${2:-${XDG_STATE_HOME:-$HOME/.local/state}/korri/nx809j-firmware}
persist=${3:-$HOME/nx809j-edl/backup/pass1/persist.img}
[ -d "$src" ] || {
	echo "no firmware directory $src" >&2
	exit 1
}

[ -f "$persist" ] || { echo "no persist image $persist" >&2; exit 1; }
# Keep the extracted private data and the unfinished archive inaccessible.
umask 077
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
list=$work/firmware.list
need() {
	[ -f "$src/$1" ] || {
		echo "missing $src/$1" >&2
		exit 1
	}
	printf '%s\n' "$1" >>"$list"
}

for f in gen80200_zap.mbn vpu40_2v.mbn aw882xx_acf.bin aw9620x_reg_0.bin aw9620x_reg_1.bin; do
	need "vendor/firmware/$f"
done

img=modem/image
for name in adsp adsp_dtb cdsp cdsp_dtb modem modem_dtb ipa_fws; do
	need "$img/$name.mdt"
	(cd "$src" && find "$img" -maxdepth 1 -type f -name "$name.b[0-9][0-9]") >>"$list"
done
need "$img/modemr.jsn"
(cd "$src" && find "$img/modem_pr" "$img/modem_oem" -type f) >>"$list"
for f in amss20.bin phy_ucode20.elf aux_ucode20.elf bdwlan.elf regdb.bin qdss_trace_config_v2.cfg; do
	need "$img/peach/$f"
done

need bluetooth/image/brhbtfw20.mbn
(cd "$src" && find bluetooth/image -maxdepth 1 -type f -name 'brhbtnv20.*') >>"$list"

need soccp/image/soccp.mbn
need soccp/image/soccp_dtb.mbn

(cd "$src" && find dsp/adsp -maxdepth 1 -type f) >>"$list"
need dsp/cdsp/fastrpc_shell_3
need dsp/cdsp/fastrpc_shell_unsigned_3
(cd "$src" && find dsp/cdsp -maxdepth 1 -type f ! -name fastrpc_shell_3 ! -name fastrpc_shell_unsigned_3) >>"$list"

vendor_sensors=$src/vendor/etc/sensors
[ -d "$vendor_sensors/config" ] && [ -s "$vendor_sensors/sns_reg_config" ] || {
	echo "missing vendor sensor configuration in $vendor_sensors" >&2
	exit 1
}
mkdir -p "$work/sensors"
cp -R "$vendor_sensors/config" "$work/sensors/config"
cp "$vendor_sensors/sns_reg_config" "$work/sensors/sns_reg.conf"
# The port reads /mnt/vendor/persist/sensors/registry/registry. This is the
# equivalent path in the dump itself. debugfs defaults to read-only (no -w).
registry=/sensors/registry/registry
mkdir "$work/sensors/registry"
debugfs -R "ls -p $registry" "$persist" >"$work/registry.ls"
# The registry is flat. List regular files and dump by inode without rdump's
# attempt to preserve Android ownership. Verify every extracted file size;
# debugfs can print command errors without exiting nonzero.
awk -F/ '
	NF == 0 || $6 == "." || $6 == ".." { next }
	$2 ~ /^[0-9]+$/ && $3 ~ /^100[0-7]+$/ && $6 ~ /^[A-Za-z0-9_.-]+$/ && $7 ~ /^[0-9]+$/ {
		print $2, $6, $7; next
	}
	{ exit 1 }
' "$work/registry.ls" >"$work/registry.entries" || {
	echo "unexpected persist sensor registry format" >&2
	exit 1
}
while read -r inode name _; do
	printf 'dump <%s> "%s/sensors/registry/%s"\n' "$inode" "$work" "$name"
done <"$work/registry.entries" >"$work/registry.commands"
# Batch output contains private names; discard routine command echoes.
debugfs -f "$work/registry.commands" "$persist" >/dev/null
while read -r _ name bytes; do
	file=$work/sensors/registry/$name
	if [ ! -f "$file" ] || [ "$(stat -c%s "$file")" != "$bytes" ]; then
		echo "incomplete persist sensor registry extraction" >&2
		exit 1
	fi
	printf 'sensors/registry/%s\n' "$name"
done <"$work/registry.entries" >"$work/registry.list"
(cd "$work" && find sensors/config -type f) >"$work/config.list"
[ -s "$work/config.list" ] && [ -s "$work/registry.list" ] || {
	echo "vendor configuration or persist sensor registry is empty" >&2
	exit 1
}
cat "$work/config.list" "$work/registry.list" >"$work/sensors.list"
printf '%s\n' sensors/sns_reg.conf >>"$work/sensors.list"
# Force normalized file modes as vendor and debugfs output retain modes
# that are not part of the configuration data.
find "$work/sensors" -type f -exec chmod 0644 {} +
mkdir -p "$out"
tarball=$out/nx809j-firmware.tar.gz
LC_ALL=C sort -o "$list" "$list"
LC_ALL=C sort -o "$work/sensors.list" "$work/sensors.list"
tar -C "$src" --sort=name --mtime=@0 --owner=0 --group=0 --numeric-owner \
	--mode=u+rw,go+r,go-w --format=gnu --no-recursion -T "$list" -C "$work" -T "$work/sensors.list" -cf - |
	gzip -n -9 >"$tarball.tmp"
mv "$tarball.tmp" "$tarball"
chmod 600 "$tarball"

echo "$(( $(wc -l <"$list") + $(wc -l <"$work/sensors.list") )) files -> $tarball"
echo "sha256: $(sha256sum "$tarball" | cut -d' ' -f1)"
echo "Add it to the Nix store (fixed output, the path ./default.nix requires):"
echo "  nix-store --add-fixed sha256 $tarball"
