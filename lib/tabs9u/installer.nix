{ pkgs, host, images }:
let
  sources = pkgs.lib.fileset.toSource {
    root = ./.;
    fileset = pkgs.lib.fileset.unions [ ./update-binary ./boot-set.sh ./restore.sh ];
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
  }).overrideAttrs (old: { buildCommand = old.buildCommand + forTwrp; });
  # TWRP has e2fsck 1.45.4. It refuses the filesystem while orphan_file is on,
  # and that check runs after the erase.
  forTwrp = ''
    tune2fs -O ^orphan_file $img
    fsck.ext4 -n -f $img
  '';
  # The fault tests build a small ZIP with this function too.
  mkInstaller = { target, root, images, scripts ? sources }: pkgs.runCommand "tabs9u-erase-${target}.zip" {
    nativeBuildInputs = with pkgs; [ e2fsprogs unzip zip ];
  } ''
    if dumpe2fs -h ${root} | grep '^Filesystem features:.*orphan_file'; then
      echo "e2fsck in TWRP cannot check this root image"; exit 1
    fi
    dir=META-INF/com/google/android
    mkdir -p "$dir"
    touch "$dir/updater-script"
    sed -e 's/@TARGET@/${target}/' -e "s/@ROOT_BYTES@/$(stat -c%s ${root})/" \
      -e "s/@ROOT_HASH@/$(sha256sum ${root} | cut -d' ' -f1)/" \
      ${scripts}/update-binary > "$dir/update-binary"
    if grep -E '@[A-Z_]+@' "$dir/update-binary"; then exit 1; fi
    chmod +x "$dir/update-binary"
    cp ${scripts}/{boot-set.sh,restore.sh} .
    ln -s ${root} root.ext4
    ln -s ${images}/{boot,init_boot,vendor_boot,dtbo}.img ${images}/SHA256SUMS .
    zip -1 -r "$out" META-INF boot-set.sh restore.sh *.img SHA256SUMS root.ext4
    unzip -tq "$out"
    unzip -Z1 "$out" | grep -v '/$' | LC_ALL=C sort > members
    printf '%s\n' "$dir/update-binary" "$dir/updater-script" SHA256SUMS boot-set.sh boot.img \
      dtbo.img init_boot.img restore.sh root.ext4 vendor_boot.img | diff - members
  '';
in {
  inherit forTwrp mkInstaller;
  packages = {
    tabs9u-rootfs = root;
    tabs9u-installer = mkInstaller { target = "userdata"; inherit root images; };
    tabs9u-installer-linuxroot = mkInstaller { target = "linuxroot"; inherit root images; };
  };
}
