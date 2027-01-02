# When dmail's NMEA socket closes while an app asks for a position, GeoClue connects
# again after 5 s. dmail closes it at each restart, and when it refuses a reader because
# the modem is not ready. Without the patch GeoClue then takes a whole processor until
# the app stops asking (asama-geoclue-check.nix).
{ lib, pkgs, ... }:
{
  systemd.services.geoclue.serviceConfig.ExecStart = lib.mkForce [
    ""
    "${pkgs.callPackage ./package.nix { }}/libexec/geoclue"
  ];
}
