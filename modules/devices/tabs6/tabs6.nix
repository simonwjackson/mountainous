# The Samsung Galaxy Tab S6 (SM-T860, gts6lwifi, SM8150): the `tabs6`
# layer. Host tabs6 (modules/hosts/tabs6.nix).
#
# The board comes from Korri, which brought the tablet up (korri
# nix/devices/tabs6): the 7.3.4 port kernel with the product fragment, the
# gts6lwifi DTB, systemd-boot on the `cache` ESP written by tabs6-esp (a
# switch's boot loader hook writes a counted trial entry; LAST KNOWN GOOD
# stays), no initrd, the modem/Wi-Fi chain, charging, the USB-C policy and
# Bluetooth. Korri exports it as nixosModules.tabs6-board for a host that
# runs the Korri product as a guest (Korri ADR 0124), as this one does.
#
# The firmware in /lib/firmware is not part of the closure: Korri's deploy
# tool wrote it, and a switch leaves it alone.
#
# The session is Denial (modules/devices/tabs6/_lib/tabs6/denial.nix), as on asama.
{ inputs, ... }:
{
  nixos.modules.tabs6 = {
    imports = [
      inputs.korri-asama.nixosModules.tabs6-board
      ./_lib/tabs6/configuration.nix
    ];
  };
}
