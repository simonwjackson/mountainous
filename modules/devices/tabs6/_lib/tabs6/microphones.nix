# Korri's audio profile with the microphones connected: microphones.patch is
# Korri 41128ee5f and 161f256bb (fix/tabs6-mic-route: the route, then the
# gain, here all analogue), not landed there. Measured on the tablet. To drop it, remove this file's import in ../../tabs6.nix. The recipe
# is the one in korri nix/devices/tabs6/system/device.nix.
{ korriGuest, lib, pkgs, ... }:
let
  ucm2 = lib.mkForce "${pkgs.runCommand "tabs6-ucm2-microphones" { } ''
    mkdir -p nix/devices/tabs6/system/device
    cp -r --no-preserve=mode ${korriGuest}/nix/devices/tabs6/system/device/ucm2 nix/devices/tabs6/system/device/
    patch -p1 < ${./microphones.patch}
    cp -r --no-preserve=mode ${pkgs.alsa-ucm-conf}/share/alsa/ucm2 $out
    cp -r nix/devices/tabs6/system/device/ucm2/. $out/
    mkdir -p $out/conf.d/sm8250
    ln -s ../../Qualcomm/sm8150/Samsung-TabS6WIFI-gts6lwifi-MTP.conf $out/conf.d/sm8250/
  ''}";
in
{
  environment.sessionVariables.ALSA_CONFIG_UCM2 = ucm2;
  systemd.user.services.wireplumber.environment.ALSA_CONFIG_UCM2 = ucm2;
  systemd.user.services.pipewire.environment.ALSA_CONFIG_UCM2 = ucm2;
}
