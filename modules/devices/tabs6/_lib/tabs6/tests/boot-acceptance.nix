# The generated tabs6-boot-good script and Korri's tabs6-esp on a real FAT
# partition, in a VM. Start: the boot partition as the trial of 2026-12-31
# left it. Only the tablet's own files (/sys, /proc) and systemctl are ours.
{ pkgs, tabs6-esp, rokko-try, assessment }:
let
  system = name: pkgs.runCommand "system-${name}" { } ''
    mkdir $out
    echo "kernel ${name}" > $out/kernel
    echo "dtb ${name}" > $out/tabs6-dtb
    echo efi > $out/tabs6-systemd-boot.efi
    echo device > $out/tabs6-kernel-kind
    printf 'root=PARTLABEL=userdata rw' > $out/kernel-params
    install -m755 /dev/null $out/init
  '';
  vm = pkgs.vmTools.override {
    rootModules = [ "virtio_pci" "virtio_mmio" "virtio_blk" "virtio_balloon" "virtio_rng" "ext4" "virtiofs" "loop" "vfat" "nls_cp437" "nls_iso8859-1" ];
  };
in
vm.runInLinuxVM (pkgs.runCommand "tabs6-boot-acceptance" {
  nativeBuildInputs = [ tabs6-esp rokko-try pkgs.util-linux pkgs.dosfstools pkgs.diffutils pkgs.gnugrep pkgs.gnused ];
  korri = system "korri";
  lastgood = system "lastgood";
  trial = system "trial";
  new = system "new";
  inherit assessment;
} "export korri lastgood trial new assessment out PATH; ${pkgs.bash}/bin/bash ${./boot-acceptance.sh}")
