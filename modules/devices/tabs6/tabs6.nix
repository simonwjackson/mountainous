# The Samsung Galaxy Tab S6 (SM-T860, gts6lwifi, SM8150): the `tabs6`
# layer. Host rokko (modules/hosts/rokko.nix).
#
# The board comes from Korri, which brought the tablet up (korri
# nix/devices/tabs6): systemd-boot on the `cache` ESP written by tabs6-esp (a
# switch's boot loader hook writes a counted trial entry; LAST KNOWN GOOD
# stays), no initrd, the modem/Wi-Fi chain, charging, the USB-C policy and
# Bluetooth. Korri exports it as nixosModules.tabs6-board for a host that
# runs the Korri product as a guest (Korri ADR 0124), as this one does. The
# kernel is Perpetua 7.4.0 since 2026-12-31 (_lib/tabs6/perpetua-system.nix),
# and a new system accepts itself (_lib/tabs6/boot-acceptance.nix).
# Install and way back: docs/operations/rokko-perpetua.md.
#
# The firmware in /lib/firmware is not part of the closure: Korri's deploy
# tool wrote it, and a switch leaves it alone.
#
# The session is Denial (modules/devices/tabs6/_lib/tabs6/denial.nix), as on asama.
{
  nixos.modules.tabs6 = { korriGuest, ... }: {
    imports = [
      korriGuest.nixosModules.tabs6-board
      ./_lib/tabs6/configuration.nix
      ./_lib/tabs6/perpetua-system.nix
      ./_lib/tabs6/boot-acceptance.nix
      ./_lib/tabs6/microphones.nix
      ./_lib/tabs6/charger
      ./_lib/tabs6/early-log.nix
      ./_lib/tabs6/spen
      ./_lib/tabs6/start-trace/start-trace.nix
      ./_lib/tabs6/video-decoder.nix
      ./_lib/tabs6/sensors
    ];
  };
}
