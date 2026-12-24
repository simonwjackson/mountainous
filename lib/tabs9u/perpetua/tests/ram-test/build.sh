#!/usr/bin/env bash
# Make the folder for run.sh, on aka.
#
#   build.sh NEW_KERNEL RUNNING_KERNEL IMAGES OUTPUT_DIR
#
# The kernels are store paths of .#tabs9u-perpetua-kernel, IMAGES is a
# tabs9u-android-v4: its init_boot has the busybox that starts the tablet.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
new=$1 running=$2 images=$3 out=$(realpath -m "$4")
. ~/src/tabs9u-perpetua/envroot/env
work=$(mktemp -d); trap 'chmod -R u+w "$work"; rm -rf "$work"' EXIT
mkdir -p "$out/running" "$work/root"
bash "$here/../modules/build.sh" "$running" "$out/running"
bash "$here/../modules/build.sh" "$new" "$out/new"
python3 - "$images/init_boot.img" "$work/ramdisk" <<'P'
import struct, sys
data = open(sys.argv[1], 'rb').read()
assert data[:8] == b'ANDROID!'
open(sys.argv[2], 'wb').write(data[4096:4096 + struct.unpack_from('<I', data, 12)[0]])
P
lz4 -dc "$work/ramdisk" | (cd "$work/root" && cpio -id --quiet)
cd "$work/root"
install -m755 "$here/init" init
mkdir -p modules dev proc sys
cp "$out"/new/*.ko modules/
release=$(ls "$new/lib/modules")
modprobe -d "$new" -S "$release" --show-depends -a \
  camcc_sm8550 i2c_qcom_cci qcom_camss dw9808_vcm hi847 hi1337_gts9u qcomtee |
  awk '$1 == "insmod" { print $2 }' | sort -u | while read -r file; do
  to=lib/modules/$release/${file#*/lib/modules/$release/}
  mkdir -p "$(dirname "$to")"
  case "$file" in *.zst) zstd -dqc "$file" > "${to%.zst}" ;; *) cp "$file" "$to" ;; esac
done
cp "$new/lib/modules/$release"/modules.{order,builtin,builtin.modinfo} "lib/modules/$release/"
depmod -b . "$release"
find . | sort | cpio --quiet -o -H newc | lz4 -l -12 - "$out/initrd" -f -q
cp "$new/Image" "$out/Image"; chmod u+w "$out/Image"
install -m755 "$here/run.sh" "$out/run.sh"
cd "$out"; rm -f SHA256SUMS; find . -type f | sort | xargs sha256sum > SHA256SUMS
