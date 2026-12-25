# A USB device controller for the virtual tablet: Linux's dummy_hcd as a module
# for the tabs9u kernel. One controller, wired to a USB host in the same kernel,
# so the real gadget service runs and its other end is a normal network card.
{ flake ? builtins.getFlake (toString ../../../../../../..) }:
let
  inherit (flake) inputs;
  pkgs = import inputs.korri-asama.inputs.nixpkgs { system = "x86_64-linux"; };
  kernel = import ../../kernel.nix { inherit pkgs inputs; };
in
kernel.overrideAttrs (old: {
  pname = "tabs9u-dummy-hcd";
  outputs = [ "out" ];
  # kernel.nix up to the finished configuration, without the kernel itself.
  buildPhase = pkgs.lib.head (pkgs.lib.splitString "kmake Image Image.gz" old.buildPhase) + ''
    kmake modules_prepare
    mkdir ext
    cp linux/drivers/usb/gadget/udc/dummy_hcd.c ext/
    echo 'obj-m := dummy_hcd.o' > ext/Makefile
    # There is no Module.symvers without a full build. The running kernel checks
    # the symbols when it loads the module.
    kmake M=$PWD/ext KBUILD_MODPOST_WARN=1 modules
    install -Dt "$out" ext/dummy_hcd.ko
  '';
})
