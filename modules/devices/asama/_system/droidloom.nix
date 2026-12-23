# Droidloom: Android apps in native Wayland windows, from aarch64
# Pacman packages (./droidloom/package.nix). docs/asama.md, "Droidloom".
#
# Adapted from upstream's module.nix, denialwm/droidloom branch `nixos` at
# 6bb25ee4. Droidloom: Copyright (C) 2026 Doctor Logix, GPL-3.0-or-later
# (upstream LICENSE and THIRD_PARTY.md); this file keeps that license.
# SPDX-License-Identifier: GPL-3.0-or-later
#
# Changes from upstream: the options are mountainous.nx809j.droidloom
# instead of programs.droidloom; the archives come from flake inputs; the
# NVIDIA DMA heap module is left out (the phone's kernel has the system heap,
# /dev/dma_heap/system). Everything else is upstream's: the /usr/lib/droidloom
# bind mount, the /usr/bin links, the system and user units.
#
# gapps must be chosen before Android first starts on a user's storage
# (/var/lib/droidloom/users/<uid>/data); afterwards that storage must be
# moved away to change it (upstream docs/INSTALL.md, "Google apps").
{
  config,
  lib,
  pkgs,
  inputs,
  ...
}:
let
  cfg = config.mountainous.nx809j.droidloom;
  package = pkgs.callPackage ./droidloom/package.nix {
    inherit (cfg) gapps;
    release =
      lib.importJSON ./droidloom/release.json
      // lib.optionalAttrs cfg.useFilum (lib.importJSON ./droidloom/filum.json);
    archives = {
      runtime = if cfg.useFilum then inputs.asama-droidloom-runtime else inputs.droidloom-arch-runtime;
      image = if cfg.useFilum then inputs.asama-droidloom-image else inputs.droidloom-arch-image;
      base = inputs.droidloom-arch-base;
      gapps = inputs.droidloom-arch-gapps;
    };
  };
in
{
  # Tailnet names for Android apps (mountainous.nx809j.droidloom.tailnetDns).
  imports = [ ./droidloom/tailnet-dns.nix ];

  options.mountainous.nx809j.droidloom = {
    enable = lib.mkEnableOption "Droidloom, Android applications in native Wayland windows";
    gapps = lib.mkEnableOption "Google apps, chosen before Android first starts";
    useFilum = lib.mkEnableOption "the matched filum runtime and Android image with installer details";
    package = lib.mkOption {
      type = lib.types.package;
      readOnly = true;
      default = package;
      description = "The Droidloom package this configuration installs.";
    };
  };

  config = lib.mkIf cfg.enable {
    environment.systemPackages = [
      package
      pkgs.android-tools
      pkgs.e2fsprogs
      pkgs.iproute2
      pkgs.iptables
      pkgs.nftables
    ];
    systemd.packages = [ package ];
    services.udev.packages = [ package ];
    security.polkit.enable = true;
    services.pipewire.enable = lib.mkDefault true;

    # Droidloom's paths are the same on every system.
    systemd.mounts = [
      {
        what = "${package}/lib/droidloom";
        where = "/usr/lib/droidloom";
        type = "none";
        options = "bind,ro";
        wantedBy = [ "local-fs.target" ];
        # A running Android keeps the files it started with.
        mountConfig.LazyUnmount = true;
      }
    ];
    systemd.tmpfiles.rules = [
      "L+ /usr/share/droidloom - - - - ${package}/share/droidloom"
    ]
    ++ map (name: "L+ /usr/bin/${name} - - - - ${package}/bin/${name}") [
      "droidloom-applications"
      "droidloom-supervisor"
      "droidloom-wayland"
      "droidloomctl"
    ];
    # Not wanted by every user's session: the greeter's and other users' would
    # start it too. The configured user's first start links it, as elsewhere.
    systemd.user.services.droidloom = {
      enableDefaultPath = false;
      restartIfChanged = false;
    };
    systemd.services.droidloomd = {
      # The programs above.
      path = [ "/run/current-system/sw" ];
      # An update applies at Droidloom's next start, as on every system.
      restartIfChanged = false;
    };
  };
}
