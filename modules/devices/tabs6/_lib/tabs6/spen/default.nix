# The S Pen: drawing, the switch of its holder (SW_PEN_INSERTED), and ten
# minutes of charge each time it is put there. To switch charging off:
#   echo 0 > /sys/module/wacom_w9021/parameters/charge
# It counts from the next minute of charge.
{ config, lib, ... }:
{
  hardware.deviceTree.overlays = [
    {
      name = "spen";
      dtsFile = ./overlay.dts;
    }
  ];
  boot.extraModulePackages = [
    (import ./module.nix { inherit (config.boot.kernelPackages) kernel; inherit lib; })
  ];
}
