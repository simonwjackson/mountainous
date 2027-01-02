# Fault tests of the installer, restore.sh and the switch hook. No device, no
# root and no loop device: tests/fake-tablet.sh makes a tablet of plain files.
{ pkgs, inputs }:
let
  inherit (pkgs) lib;
  installer = import ./installer.nix { inherit pkgs; host = null; images = null; enrolled = true; };
  # A plain file stands for each block device. Nothing else changes.
  scripts = pkgs.runCommand "tabs9u-scripts-for-files" { } ''
    mkdir -p $out/{installer,tools}
    for f in ${./update-binary} ${./boot-set.sh} ${./restore.sh}; do
      name=''${f##*/}; name=''${name#*-}
      sed 's/\[ -b /[ -f /' "$f" > "$out/installer/$name"
    done
    cp $out/installer/{boot-set.sh,restore.sh} $out/tools/
  '';
  bootSet = name: pkgs.runCommand "tabs9u-fake-boot-set-${name}" { } ''
    . ${./boot-set.sh}
    mkdir $out; cd $out
    for part in $parts; do
      { echo "${name} $part"; head -c 2M /dev/zero | tr '\0' '${builtins.substring 0 1 name}'; } > $part.img
      truncate -s "$(size "$part")" $part.img
    done
    sha256sum *.img > SHA256SUMS
  '';
  old = bootSet "old";
  new = bootSet "new";
  rootWith = prepare: pkgs.runCommand "tabs9u-fake-root" { nativeBuildInputs = [ pkgs.e2fsprogs ]; } ''
    img=$out
    mkdir -p files/etc; touch files/etc/NIXOS
    # No two pieces may be equal, or a test cannot see that they are swapped.
    seq 2500000 > files/data
    truncate -s 32M $img
    mkfs.ext4 -q -L TABS9U_ROOT -d files $img
    ${prepare}
  '';
  root = rootWith (installer.prepareRoot { growMib = 16; minFreeMib = 8; });
  installerWith = args: installer.mkInstaller ({
    target = "userdata";
    inherit root;
    images = new;
    enrolled = true;
    scripts = "${scripts}/installer";
    pieceMib = 8;
  } // args);
  installerZip = target: installerWith { inherit target; };
  zips = pkgs.runCommand "tabs9u-fault-zips" { nativeBuildInputs = with pkgs; [ unzip zip ]; } ''
    mkdir $out good
    cp ${installerZip "userdata"} $out/userdata.zip
    cp ${installerZip "linuxroot"} $out/linuxroot.zip
    unzip -q ${installerZip "userdata"} -d good
    variant() { cp -r good "$1"; chmod -R u+w "$1"; }
    pack() { (cd "$1"; zip -q -1 -r "$out/$1.zip" .); }
    # Good CRCs, wrong contents: only the hashes in the installer can tell.
    variant corrupt-root; printf x | dd of=corrupt-root/root.001 bs=1 seek=5000000 conv=notrunc; pack corrupt-root
    variant swapped-pieces; (cd swapped-pieces; ! cmp root.001 root.002; mv root.001 x; mv root.002 root.001; mv x root.002); pack swapped-pieces
    variant empty-piece; : > empty-piece/root.002; pack empty-piece
    variant missing-piece; rm missing-piece/root.002; pack missing-piece
    variant extra-piece; cp extra-piece/root.000 extra-piece/root.999; pack extra-piece
    variant corrupt-boot; printf x | dd of=corrupt-boot/boot.img bs=1 seek=5000000 conv=notrunc; pack corrupt-boot
    variant no-code; rm no-code/boot-set.sh; pack no-code
    variant short-boot; truncate -s 95M short-boot/boot.img
    (cd short-boot; sha256sum *.img > SHA256SUMS); pack short-boot
    variant no-sum; sed -i /dtbo/d no-sum/SHA256SUMS; pack no-sum
  '';
  # Only commands that TWRP-gts9u-V2.img has, so a new dependency fails here.
  userland = pkgs.runCommand "twrp-userland" { } ''
    mkdir -p $out/sbin $out/system/bin
    ln -s ${pkgs.mksh}/bin/mksh $out/sbin/sh
    ln -s ${pkgs.bash}/bin/bash $out/sbin/bash
    while read -r name; do
      for dir in ${lib.concatMapStringsSep " " (p: "${lib.getBin p}/bin") (with pkgs; [
        coreutils diffutils e2fsprogs gawk gnugrep gnused unzip util-linux
      ])}; do
        if [ -x "$dir/$name" ]; then ln -s "$dir/$name" "$out/system/bin/$name"; break; fi
      done
    done < ${./tests/twrp-commands.txt}
  '';
  # The PATH of the hook in board.nix, and bash to start it.
  nixosBin = pkgs.symlinkJoin {
    name = "hook-path";
    paths = with pkgs; [ bash coreutils diffutils gawk gnugrep util-linux ];
  };
  # images.nix packs this like the real kernel, so the bundle checks run in
  # minutes and not after a kernel build.
  fakeDtb = "fake dtb with __symbols__\n";
  bundle = import ./images.nix {
    inherit pkgs inputs;
    kernel = pkgs.runCommand "tabs9u-fake-kernel" { } ''
      mkdir -p $out/dtbs/qcom
      echo kernel | gzip -n > $out/Image.gz
      touch $out/config
      cp ${builtins.toFile "fake.dtb" fakeDtb} $out/dtbs/qcom/sm8550-samsung-gts9uwifi.dtb
    '';
    dtbSha256 = builtins.hashString "sha256" fakeDtb;
  };
  faultTest = name: env: pkgs.runCommand "check-tabs9u-${name}" (env // {
    nativeBuildInputs = with pkgs; [ unzip util-linux ];
    TESTS = ./tests;
    STUBS = ./tests/stubs;
    OLD = old;
    NEW = new;
  }) ''
    timeout 1500 unshare -rm bash $TESTS/${name}.sh
    touch $out
  '';
  refusal = pkgs.testers.testBuildFailure;
in {
  # Mistakes that must not give a ZIP.
  tabs9u-build = pkgs.runCommand "check-tabs9u-build" { } ''
    grep -F 'Build it from the branch tabs9u-final, which sets enrolled = true' \
      ${refusal (installerWith { enrolled = false; })}/testBuildFailure.log
    grep -F 'e2fsck in TWRP cannot check this root image' \
      ${refusal (installer.zipRoot { root = rootWith ""; })}/testBuildFailure.log
    grep -F 'but the firmware needs 200 MiB' \
      ${refusal (rootWith (installer.prepareRoot { growMib = 128; }))}/testBuildFailure.log
    test "$(stat -c%s ${rootWith (installer.prepareRoot { })})" = $((288 * 1024 * 1024))
    touch $out
  '';
  tabs9u-installer = faultTest "installer" { USERLAND = userland; ZIPS = zips; ROOT = root; };
  tabs9u-hook = faultTest "hook" {
    # The chroot sees only /nix/store and the fake files.
    USERLAND = userland;
    OTHER = bootSet "third";
    TOOLS = "${scripts}/tools";
    HOOK = ./switch-hook.sh;
    NIXOS_BIN = "${nixosBin}/bin";
  };
  tabs9u-param-boot = pkgs.runCommand "check-tabs9u-param-boot" { PARAM_BOOT = ./param-boot.sh; } ''
    timeout 60 bash ${./tests/param-boot.sh}
    touch "$out"
  '';
  tabs9u-bundle = pkgs.runCommand "check-tabs9u-bundle" { nativeBuildInputs = with pkgs; [ lz4 python3 ]; } ''
    timeout 300 python3 ${./tests/bundle.py} ${./check-bundle.py} ${bundle} \
      ${builtins.toFile "fake.dtb" fakeDtb} ${inputs.gts9u}/configs/vendor_boot/bootconfig.txt
    touch $out
  '';
  tabs9u-cameras = import ./camera/vm.nix { inherit pkgs inputs; };
  tabs9u-sleep = import ./sleep/vm.nix { inherit pkgs; };
  tabs9u-video = import ./perpetua/tests/video-vm.nix { inherit pkgs; };
  # The dock's script against a tablet of plain files.
  tabs9u-dock = pkgs.runCommand "check-tabs9u-dock" { nativeBuildInputs = with pkgs; [ gawk shellcheck ]; } ''
    shellcheck --shell=bash ${./dock/dock.sh}
    timeout 120 bash ${./dock/test.sh} ${./dock/dock.sh}
    touch "$out"
  '';
  # Static rules, partly from validate-bundle.sh of the port.
  tabs9u-scripts = pkgs.runCommand "check-tabs9u-scripts" { } ''
    cd ${./.}
    scripts='update-binary boot-set.sh restore.sh switch-hook.sh'
    forbid() {
      if sed 's/^ *#.*//' $scripts init | grep -nE "$1"; then echo "forbidden: $2"; exit 1; fi
    }
    for script in $scripts init; do bash -n "$script"; done
    forbid '\] *&&' 'set -e ignores a failed test on the left of &&'
    forbid 'unzip -l +[^ ]+ +[^| ]' 'TWRP returns 0 for an absent member'
    forbid '\b(mkfs|mke2fs|make_f2fs|wipefs|sgdisk|gdisk|fdisk|sfdisk|parted|partx|fastboot|flash_image|erase_image)\b' 'format or partition'
    forbid '(^|[;|&]) *reboot\b' 'reboot'
    forbid '\b(super|efs|sec_efs|persist|modem|modemst1|modemst2|recovery|abl|xbl|sbl|pit|md5)\b' 'another partition'
    # Exactly three places write to a partition: the root and one boot image.
    writes=$(cat $scripts | grep -oE '\bof="?\$[a-z]+' | sort | uniq -c | tr -s ' ')
    test "$writes" = "$(printf ' 1 of="$dev\n 1 of="$new\n 1 of="$root')"
    . ./boot-set.sh
    test "$parts" = 'boot init_boot vendor_boot dtbo'
    test "$(size boot) $(size init_boot) $(size vendor_boot) $(size dtbo)" = '100663296 8388608 100663296 16777216'
    for part in vbmeta userdata linuxroot abl recovery super ../boot; do
      if size "$part"; then exit 1; fi
    done
    touch $out
  '';
}
