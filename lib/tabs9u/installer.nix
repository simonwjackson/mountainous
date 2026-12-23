{ pkgs, host, images, enrolled }:
let
  inherit (pkgs) lib;
  sources = lib.fileset.toSource {
    root = ./.;
    fileset = lib.fileset.unions [ ./update-binary ./boot-set.sh ./restore.sh ];
  };
  root = (pkgs.callPackage (pkgs.path + "/nixos/lib/make-ext4-fs.nix") {
    storePaths = [ host.system.build.toplevel ];
    volumeLabel = "TABS9U_ROOT";
    populateImageCommands = ''
      mkdir -p files/nix/var/nix/profiles files/etc
      touch files/etc/NIXOS
      ln -s ${host.system.build.toplevel} files/nix/var/nix/profiles/system-1-link
      ln -s system-1-link files/nix/var/nix/profiles/system
    '';
  }).overrideAttrs (old: { buildCommand = old.buildCommand + prepareRoot { }; });
  freeKib = image: ''$(dumpe2fs -h ${image} 2>/dev/null |
    awk -F: '/^Free blocks:/ {n=$2} /^Block size:/ {b=$2} END {printf "%d", n * b / 1024}')'';
  # The installer changes the image after the erase, when it is too late to
  # refuse. It copies the private firmware (42 MiB) into it, so make the room
  # here. It runs e2fsck 1.45.4 of TWRP, which refuses orphan_file.
  #
  # ext4 keeps 5% for root, which is all the free space of this image. Until the
  # first growth ends no user could write: simon's files, syncthing and Korri
  # failed on the first boot. So no reserve.
  prepareRoot = { growMib ? 256, minFreeMib ? 200 }: ''
    truncate -s +${toString growMib}M $img
    resize2fs $img
    tune2fs -m 0 -O ^orphan_file $img
    fsck.ext4 -n -f $img
    free=${freeKib "$img"}
    if [ "$free" -lt ${toString (minFreeMib * 1024)} ]; then
      echo "the root image has $free KiB free, but the firmware needs ${toString minFreeMib} MiB"; exit 1
    fi
  '';
  # The compressed root on its own. A change to a script or a boot image then
  # copies it, and does not compress it again.
  zipRoot = root: pkgs.runCommand "tabs9u-root-zip" {
    nativeBuildInputs = with pkgs; [ e2fsprogs gawk unzip zip ];
  } ''
    if dumpe2fs -h ${root} | grep '^Filesystem features:.*orphan_file'; then
      echo "e2fsck in TWRP cannot check this root image"; exit 1
    fi
    mkdir "$out"
    ln -s ${root} root.ext4
    zip -1 "$out/root.zip" root.ext4
    unzip -tq "$out/root.zip"
    stat -c%s ${root} > "$out/bytes"
    sha256sum ${root} | cut -d' ' -f1 > "$out/sha256"
    echo "${freeKib root}" > "$out/free-kib"
  '';
  # The fault tests build a small ZIP with this function too. Without enrollment
  # it fails before it builds the root.
  mkInstaller = { target, root, images, enrolled, scripts ? sources }: let
    zipped = zipRoot root;
  in pkgs.runCommand "tabs9u-erase-${target}.zip" {
    nativeBuildInputs = with pkgs; [ python3 unzip zip ];
  } (if !enrolled then ''
    echo "daisen is not enrolled, so this ZIP would install a system without fleet secrets."
    echo "Build it from the branch tabs9u-final, which sets enrolled = true (docs/tabs9u.md)."
    exit 1
  '' else ''
    dir=META-INF/com/google/android
    mkdir -p "$dir"
    touch "$dir/updater-script"
    sed -e 's/@TARGET@/${target}/' -e "s/@ROOT_BYTES@/$(cat ${zipped}/bytes)/" \
      -e "s/@ROOT_HASH@/$(cat ${zipped}/sha256)/" \
      -e "s/@ROOT_FREE_KIB@/$(cat ${zipped}/free-kib)/" \
      ${scripts}/update-binary > "$dir/update-binary"
    if grep -E '@[A-Z_]+@' "$dir/update-binary"; then exit 1; fi
    chmod +x "$dir/update-binary"
    cp ${scripts}/{boot-set.sh,restore.sh} .
    ln -s ${images}/{boot,init_boot,vendor_boot,dtbo}.img ${images}/SHA256SUMS .
    cp --reflink=auto ${zipped}/root.zip "$out"
    chmod u+w "$out"
    # -g appends in place, so the compressed root keeps its bytes. Prove that:
    # unzip tests only the new members, and cmp the start of the file.
    zip -g -1 -r "$out" META-INF boot-set.sh restore.sh *.img SHA256SUMS
    unzip -tq "$out" -x root.ext4
    start=$(python3 -c 'import sys, zipfile; print(zipfile.ZipFile(sys.argv[1]).start_dir)' ${zipped}/root.zip)
    cmp -n "$start" ${zipped}/root.zip "$out"
    unzip -Z1 "$out" | grep -v '/$' | LC_ALL=C sort > members
    printf '%s\n' "$dir/update-binary" "$dir/updater-script" SHA256SUMS boot-set.sh boot.img \
      dtbo.img init_boot.img restore.sh root.ext4 vendor_boot.img | diff - members
  '');
in {
  inherit prepareRoot zipRoot mkInstaller;
  packages = {
    tabs9u-rootfs = root;
    tabs9u-installer = mkInstaller { target = "userdata"; inherit root images enrolled; };
    tabs9u-installer-linuxroot = mkInstaller { target = "linuxroot"; inherit root images enrolled; };
  };
}
