{ pkgs, inputs, kernel }:
pkgs.runCommand "tabs9u-android-v4" {
  nativeBuildInputs = with pkgs; [ python3 openssl cpio lz4 ];
} ''
  export UBUNTU_WORKDIR=$PWD/work ANDROID_TOOLS=$PWD/tools
  export KERNEL_OUT_DIR=$PWD/kernel BUNDLE_OUT_DIR=$out INITRAMFS=$PWD/init.lz4
  mkdir tools kernel scripts ramdisk ramdisk/{bin,proc,sys,dev,root}
  for applet in blkid switch_root mount grep basename; do test -x ${pkgs.pkgsStatic.busybox}/bin/$applet; done
  ln -s ${inputs.gts9u-mkbootimg}/{mkbootimg.py,gki} tools/
  ln -s ${inputs.gts9u-avb}/avbtool.py tools/
  ln -s ${kernel}/{Image.gz,config} ${kernel}/dtbs/qcom/*.dtb kernel/
  cp ${pkgs.pkgsStatic.busybox}/bin/busybox ramdisk/bin/
  install -m755 ${./init} ramdisk/init
  (cd ramdisk; find . | sort | cpio --reproducible -o -H newc) | lz4 -l -12 - "$INITRAMFS"
  cp -r ${inputs.gts9u}/configs .; chmod -R u+w configs
  sed -i 's/root=LABEL=UBTS9U_UFS/root=LABEL=TABS9U_ROOT rw bootconfig lsm=landlock,lockdown,yama,loadpin,safesetid,apparmor,bpf/' configs/vendor_boot/cmdline.txt
  # Stop before the upstream vbmeta generator. Never ship a fifth image.
  sed '/^python3 .* make_vbmeta_image/,$d' ${inputs.gts9u}/scripts/build-android-v4-bundle.sh > scripts/bundle
  bash scripts/bundle
  cd "$out"
  test $(stat -c%s boot.img) = 100663296
  test $(stat -c%s init_boot.img) = 8388608
  test $(stat -c%s vendor_boot.img) = 100663296
  test $(stat -c%s dtbo.img) = 16777216
  sha256sum *.img > SHA256SUMS
''
