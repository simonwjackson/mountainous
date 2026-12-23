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
    # braun's client side, the same as the braun daemon (nixos-nx809j).
    phonewave = inputs.nx809j-phonewave-camera;
    denialApps = inputs.nx809j-denial-apps-upstream;
    gpuiTouch = inputs.nx809j-gpui-touch;
  };
in
{
  environment.systemPackages = [ camera ];
}
