# Denial's Camera app (upstream denial-apps). The cameras themselves
# (Phonewave's braun, the v4l2loopback webcams, WirePlumber's camera policy)
# come from nixos-nx809j (hardware.nx809j.camera).
{
  inputs,
  pkgs,
  ...
}:
let
  camera = pkgs.callPackage ./camera/denial-camera.nix {
    phonewave = inputs.nx809j-phonewave;
    denialApps = inputs.nx809j-denial-apps-upstream;
    gpuiTouch = inputs.nx809j-gpui-touch;
  };
in
{
  environment.systemPackages = [ camera ];
}
