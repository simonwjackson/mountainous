# Mobile data through NetworkManager (option A of the Data Saver design,
# 2026-12-21): dmail names its session link cell0 and hands the link's
# addresses, routes and DNS to NetworkManager in an in-memory profile, so
# apps see a metered connection (GLib, the portal, Qt). Without
# NetworkManager dmail sets the link up itself, as before.
#
# dmail comes from recompithecus/phonewave local/dmail-nm-link
# (flake input nx809j-phonewave-dmail). It already holds the IPv6 change
# that nixos-nx809j applies as a patch, so no patch here. Until
# nixos-nx809j builds dmail from that branch, only the unit's ExecStart and
# the dmailctl on PATH change; nixos-nx809j's unit, D-Bus files and device
# file stay.
#
# Roll back: remove this file from ./configuration.nix and the input.
{
  config,
  inputs,
  lib,
  ...
}:
let
  dmail = config.hardware.nx809j.packages.dmail.overrideAttrs (old: {
    version = "${old.version}-nm-link";
    src = "${inputs.nx809j-phonewave-dmail}/services/modem/dmail";
    patches = [ ];
  });
in
{
  systemd.services.dmail.serviceConfig.ExecStart = [
    ""
    "${dmail}/bin/dmail"
  ];
  # As the branch's packaging/dmail.service: a session that comes up before
  # NetworkManager is on the bus is set up by dmail, and NetworkManager then
  # shows the link as external, not metered, until the next session.
  systemd.services.dmail.after = [ "NetworkManager.service" ];
  environment.systemPackages = [ (lib.hiPrio dmail) ];

  # Phonewave's image/rootfs/usr/lib/NetworkManager/conf.d/70-phone-cellular.conf.
  # Each data session makes a new cell0; NetworkManager leaves a Generic
  # device unmanaged by default, and then the link gets no addresses.
  networking.networkmanager.settings."device-cell" = {
    match-device = "interface-name:cell*";
    managed = 1;
  };
}
