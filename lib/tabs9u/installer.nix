{ pkgs, host, images }:
let
  root = pkgs.callPackage (pkgs.path + "/nixos/lib/make-ext4-fs.nix") {
    storePaths = [ host.system.build.toplevel ];
    volumeLabel = "TABS9U_ROOT";
    populateImageCommands = ''
      mkdir -p files/nix/var/nix/profiles files/etc
      touch files/etc/NIXOS
      ln -s ${host.system.build.toplevel} files/nix/var/nix/profiles/system-1-link
      ln -s system-1-link files/nix/var/nix/profiles/system
    '';
  };
  installer = target: pkgs.runCommand "tabs9u-erase-${target}.zip" {
    nativeBuildInputs = [ pkgs.zip ];
  } ''
    dir=META-INF/com/google/android
    mkdir -p "$dir"
    touch "$dir/updater-script"
    sed -e 's/@TARGET@/${target}/' -e "s/@ROOT_BYTES@/$(stat -c%s ${root})/g" \
      -e "s/@ROOT_HASH@/$(sha256sum ${root} | cut -d' ' -f1)/g" \
      ${./update-binary} > "$dir/update-binary"
    chmod +x "$dir/update-binary"
    cp ${./boot-set.sh} boot-set.sh
    ln -s ${root} root.ext4
    ln -s ${images}/* .
    zip -1 -r "$out" META-INF boot-set.sh *.img SHA256SUMS root.ext4
  '';
in {
  tabs9u-rootfs = root;
  tabs9u-installer = installer "userdata";
  tabs9u-installer-linuxroot = installer "linuxroot";
}
