# Mobile data through NetworkManager (option A of the Data Saver design,
# 2026-12-21): dmail names its session link cell0 and hands the link's
# addresses, routes and DNS to NetworkManager in an in-memory profile, so
# apps see a metered connection (GLib, the portal, Qt). Without
# NetworkManager dmail sets the link up itself, as before.
#
# dmail comes from recompithecus/phonewave, local/dmail-nm-link and its
# siblings (flake input nx809j-phonewave). It already holds the IPv6 change
# that nixos-nx809j applies as a patch, so no patch here. Until
# nixos-nx809j builds dmail from that branch, only the unit's ExecStart and
# the dmailctl on PATH change; nixos-nx809j's unit, D-Bus files and device
# file stay. Its crates are the ones its own lock names, not nixos-nx809j's.
#
# THE TEXTS. This dmail keeps texts, pictures and the call log in
# /var/lib/dmail/store, and moves them there at its first start
# (local/dmail-store-move). An older dmail, nixos-nx809j's own too, looks only
# in /var/lib/dmail and shows nothing. So going back to an older system or
# taking this file away needs the texts moved back first, with dmail stopped.
{
  config,
  inputs,
  lib,
  pkgs,
  ...
}:
let
  source = "${inputs.nx809j-phonewave}/services/modem/dmail";
  dmail = config.hardware.nx809j.packages.dmail.overrideAttrs (old: {
    version = "${old.version}-nm-link";
    src = source;
    patches = [ ];
    # Without this the crates stay those of nixos-nx809j's older lock.
    cargoDeps = pkgs.rustPlatform.importCargoLock { lockFile = "${source}/Cargo.lock"; };
  });
in
{
  assertions = [
    {
      # The move that survives an interrupted start came with these tests.
      assertion = builtins.pathExists "${source}/tests/store_move/leftovers.rs";
      message = ''
        asama: nx809j-phonewave lacks local/dmail-store-move (738d2f0).
        Without it an interrupted first start can leave texts or pictures
        behind, and an older dmail keeps the texts where the backup does not
        look (modules/storage/backup/texts-backup.nix).
      '';
    }
  ];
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
