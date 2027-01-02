# The cameras, before they work: the kernel has their drivers, and they load only by
# hand (./try.sh, docs/operations/rokko-camera.md). A camera block that hangs must
# not stop a start of the tablet. `blacklist` keeps udev off; modprobe still works.
{ pkgs, ... }:
{
  boot.blacklistedKernelModules = [ "i2c_qcom_cci" "phy_qcom_mipi_csi2" "qcom_camss" "s5k5e9" ];
  system.build.tabs6CameraTry = import ./try.nix { inherit pkgs; };
}
