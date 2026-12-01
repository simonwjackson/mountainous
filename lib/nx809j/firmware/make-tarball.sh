# Make nx809j-firmware.tar.gz, the one input of ./default.nix, from the
# phone's firmware unpacked from its EDL dumps. Reads only. The tarball holds
# proprietary files signed for this phone: never commit it, never upload it.
#
#   nx809j-firmware-tarball [firmware dir] [output dir]
#
# firmware dir defaults to ~/nx809j-edl/firmware (vendor/, modem/, bluetooth/,
# soccp/, dsp/). The output dir defaults to
# ${XDG_STATE_HOME:-~/.local/state}/korri/nx809j-firmware.
#
# The archive keeps the source paths. It holds exactly the sources that the
# port's scripts/firmware-files.sh maps (Reixo0/nx809j-mainline 6a674f0),
# plus dsp/adsp for the audio PD (firmware-files.sh share):
#
#   vendor/firmware    gen80200_zap.mbn vpu40_2v.mbn aw882xx_acf.bin aw9620x_reg_{0,1}.bin
#   modem/image        {adsp,adsp_dtb,cdsp,cdsp_dtb,modem,modem_dtb,ipa_fws}.mdt + .bNN,
#                      modemr.jsn, modem_pr/, modem_oem/,
#                      peach/{amss20.bin,phy_ucode20.elf,aux_ucode20.elf,bdwlan.elf,
#                             regdb.bin,qdss_trace_config_v2.cfg}
#   bluetooth/image    brhbtfw20.mbn brhbtnv20.*
#   soccp/image        soccp.mbn soccp_dtb.mbn
#   dsp/adsp           every file
#
# The archive is reproducible (sorted names, zero times, owner 0, gzip -n),
# so the same input gives the hash pinned in ./default.nix.
src=${1:-$HOME/nx809j-edl/firmware}
out=${2:-${XDG_STATE_HOME:-$HOME/.local/state}/korri/nx809j-firmware}
[ -d "$src" ] || {
	echo "no firmware directory $src" >&2
	exit 1
}

list=$(mktemp)
trap 'rm -f "$list"' EXIT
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

mkdir -p "$out"
tarball=$out/nx809j-firmware.tar.gz
sort -o "$list" "$list"
tar -C "$src" --sort=name --mtime=@0 --owner=0 --group=0 --numeric-owner \
	--mode=u+rw,go+r,go-w --format=gnu --no-recursion -T "$list" -cf - |
	gzip -n -9 >"$tarball.tmp"
mv "$tarball.tmp" "$tarball"
chmod 600 "$tarball"

echo "$(wc -l <"$list") files -> $tarball"
echo "sha256: $(sha256sum "$tarball" | cut -d' ' -f1)"
echo "Add it to the Nix store (fixed output, the path ./default.nix requires):"
echo "  nix-store --add-fixed sha256 $tarball"
