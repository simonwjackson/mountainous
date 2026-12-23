# Physical PCs running the product (Aka and Ibuki), not the phone VM.
{
  nixos.modules.korri-pc = { config, ... }: {
    hardware.graphics = {
      enable = true;
      enable32Bit = true;
    };
    # UID 1000 belongs to Simon. Sharing it breaks the portal. Keep the
    # deployed runtime UID so games and plugin state keep their owner.
    services.korriProduct.runtimeAccount.uid = 56774;

    # Neither intel_pstate nor amd-pstate-epp offers schedutil. Without
    # this, korri-limits fails. Remove when Korri picks a supported governor.
    services.korri.clockGovernor.cpuGovernor = "powersave";

    # No USB device controller. Drop the placeholder facts and disablement
    # when Korri supports devices without a gadget (no /sys/class/udc).
    services.korriProduct.usbGadget = {
      name = config.networking.hostName;
      address = "10.42.250.1";
      hostMac = "02:00:00:00:fa:01";
      deviceMac = "02:00:00:00:fa:02";
    };
    systemd.services.usb-gadget.enable = false;
  };
}
