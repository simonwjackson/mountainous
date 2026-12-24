#!/usr/bin/env bash
# The part of warm.sh that runs on aka. $1 = prepare | tree
set -euo pipefail
work=$(cd "$(dirname "$0")/.." && pwd)
cd "$work"
. envroot/env # The compilers of perpetua.nix.
. inputs # port, mkbootimg and avb: the store paths of the flake inputs.
kmake() {
  make -s -C linux O="$work/build" ARCH=arm64 LLVM=1 CC="$CC" HOSTCC="$HOSTCC" LOCALVERSION= \
    HOSTLDFLAGS="$HOSTLDFLAGS" HOSTCFLAGS="$HOSTCFLAGS" -j"${JOBS:-12}" "$@"
}
changed() { git -C "$1" status --porcelain -uall | cut -c4-; }

if [ "$1" = prepare ]; then
  # prep/ is a second checkout. Only files that differ go to linux/, so make
  # sees only real changes.
  git -C prep checkout -q -f base
  git -C prep clean -fdq
  bash src/prepare.sh "$work/prep" "$port" > prepare.log
  { changed prep; changed linux; } | sort -u | while read -r file; do
    if [ ! -e "prep/$file" ]; then
      rm "linux/$file"
    elif ! cmp -s "prep/$file" "linux/$file"; then
      mkdir -p "linux/$(dirname "$file")"
      cp "prep/$file" "linux/$file"
      echo "changed: $file"
    fi
  done
  if [ ! -e build/.config ] || [ linux/devices/gts9uwifi/kernel.config -nt build/.config ]; then
    (cd linux && scripts/kconfig/merge_config.sh -m -O "$work/build" arch/arm64/configs/{defconfig,mobile.config,qcom.config,sm8550.config} \
      devices/gts9uwifi/kernel.config > /dev/null)
    kmake olddefconfig
  fi
fi

kmake Image Image.gz qcom/sm8550-samsung-gts9uwifi.dtb modules
rm -rf out
mkdir -p out/set
kmake modules_install INSTALL_MOD_PATH="$work/out" INSTALL_MOD_STRIP=1 > /dev/null
rm -f out/lib/modules/*/build out/lib/modules/*/source

# The same commands as build-android-v4-bundle.sh of the port. `--check` packs
# the kernel of the base set again and must give the same image.
pack() { # $1 = Image.gz, $2 = result
  cat "$1" base-abl.dtb > kernel.tmp
  python3 "$mkbootimg/mkbootimg.py" --kernel kernel.tmp --cmdline "" --header_version 4 \
    --os_version 13 --os_patch_level 2025-07 -o "$2"
  python3 "$avb/avbtool.py" add_hash_footer --image "$2" --partition_name boot \
    --partition_size 100663296 --salt "$(sha256sum "$2" | cut -d' ' -f1)"
  rm kernel.tmp
}
if [ base/boot.img -nt base-checked ] || [ ! -e base-checked ]; then
  pack base-kernel/Image.gz base-again.img
  cmp base-again.img base/boot.img
  rm base-again.img
  touch base-checked
fi
cp base/{init_boot.img,vendor_boot.img,dtbo.img,boot-set.sh,restore.sh} out/set/
pack build/arch/arm64/boot/Image.gz out/set/boot.img
(cd out/set && sha256sum -- * > SHA256SUMS)
# What linux/ has beyond the prepared tree: the edits of --tree.
changed linux | sort -u | while read -r file; do
  diff -uN --label "a/$file" --label "b/$file" "prep/$file" "linux/$file" || true
done > out/warm.patch
