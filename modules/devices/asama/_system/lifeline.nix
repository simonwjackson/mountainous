# The USB lifeline (RNDIS + ACM at 172.16.42.1) is nixos-nx809j's
# (hardware.nx809j.usbGadget). Here: key-only SSH, which usb0 reaches, and a
# root shell on the ACM port. None of it depends on NetworkManager, the
# session or Wi-Fi, so a broken session cannot lock us out.
{
  lib,
  pkgs,
  ...
}:
let
  # Simon's id_ed25519.pub, the key the tabs6 console trusts.
  simonKey = lib.removeSuffix "\n" (builtins.readFile ./simonwjackson.pub);
in
{
  hardware.nx809j.usbGadget = {
    enable = true;
    # A USB keyboard, trackpad and gamepad for the PC, from boot; nothing sends
    # input yet. If the controller refuses them, the lifeline starts alone.
    hid = [
      "keyboard"
      "trackpad"
      "gamepad"
    ];
  };

  services.openssh = {
    enable = true;
    # usb0 is trusted (nixos-nx809j), so the lifeline reaches SSH; elsewhere
    # only Tailscale does, the fleet baseline.
    openFirewall = false;
    settings = {
      PermitRootLogin = "prohibit-password";
      PasswordAuthentication = false;
      KbdInteractiveAuthentication = false;
    };
  };
  users.users.root.openssh.authorizedKeys.keys = [ simonKey ];
  users.users.simon.openssh.authorizedKeys.keys = [ simonKey ];

  # Root shell on the ACM port, for when the network side is down. Physical
  # USB access already implies control of this unlocked phone.
  # As a drop-in named overrides.conf, so it masks the getty template's
  # (serial-getty@.service.d/overrides.conf), whose ExecStart autologins
  # simon (services.getty.autologinUser) and otherwise won: simon then had a
  # second session on ttyGS0, sometimes before tty1, and Denial's polkit
  # agent registered for the wrong one (2026-12-17).
  systemd.services."serial-getty@ttyGS0".overrideStrategy = "asDropin";
  systemd.services."serial-getty@ttyGS0".serviceConfig.ExecStart = lib.mkForce [
    ""
    "@${pkgs.util-linux}/sbin/agetty agetty --login-program ${pkgs.shadow}/bin/login --autologin root --keep-baud 115200,57600,38400,9600 %I $TERM"
  ];
}
