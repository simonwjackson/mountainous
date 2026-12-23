# Physical devices run Denial in Simon's tty1 session. The design VM uses
# a different login. Keep GPU policy, output validation and lock choice on
# the device, but hand over the VT only after msm has had time to bind.
{ config, lib, denial, startLocked, setup }:
let
  # This is a block in the tty1 conditional, not a separate shell.
  deviceSetup = lib.concatMapStringsSep "\n" (line: lib.optionalString (line != "") "  ${line}") (
    lib.splitString "\n" (lib.removeSuffix "\n" setup)
  );
in
{
  users.users.simon = {
    isNormalUser = true;
    uid = 1000;
    extraGroups = [
      "wheel"
      "video"
      "render"
      "input"
      "audio"
      "networkmanager"
    ];
  };
  security.sudo.wheelNeedsPassword = false;
  mountainous.bootScreen.handOverUsers = [ "simon" ];
  environment.loginShellInit = ''
    if [ "$(tty)" = /dev/tty1 ] && [ "$USER" = simon ] && [ -z "''${WAYLAND_DISPLAY:-}" ]; then
      # Wait for msm: its render node appears only when the display pipe and
      # the GPU have bound. After 30 s Denial starts anyway.
      for _ in $(seq 1 300); do [ -e /dev/dri/renderD128 ] && break; sleep 0.1; done
    ${deviceSetup}
      # Take tty1 from bootvine's boot view, or logind never activates this
      # session and deniald aborts after 5 s (modules/desktop/boot/boot-screen.nix).
      ${config.mountainous.bootScreen.handOverCommand}
      exec ${denial}/bin/denial-session${if startLocked then " --start-locked" else ""}
    fi
  '';
  environment.sessionVariables.NIXOS_OZONE_WL = "1";
  security.polkit.enable = true;
}
