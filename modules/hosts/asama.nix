{ inputs, ... }:
{
  # Its build-client identity, so it can send work to fuji and yari
  # (docs/decisions/asama-heat.md: the phone itself does not build).
  fleet.hostKeys.asama = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIDD2krfu8gy7MZo9YMQ1vajjLBgVGx2mXv62mKfUEFTm";

  # The Nubia RedMagic 11 Pro (docs/asama.md). Enrolled 2026-12-01: its own
  # SSH host key (keystore asama/) reads the fleet secrets. Built from
  # Korri's nixpkgs, the pin its kernel and boot chain were proven on.
  nixos.hosts.asama = {
    system = "aarch64-linux";
    nixpkgs = inputs.korri.inputs.nixpkgs;
    # The phone's own layer and Simon's keyboard remap for the docked and
    # Bluetooth keyboards. `phone` and `denial` assume the Korri product and
    # Denial built from source (x86_64-only); the `nx809j` layer brings
    # Denial's own aarch64 packages.
    layers = [
      "nx809j"
      "kanata"
      # Pure Maps and OSM Scout Server (modules/maps.nix).
      "maps"
      # Myoko's desktop (Hyprland, Quickshell, Hensou Files, session
      # restore) as a second session beside Denial, which stays the
      # default (lib/nx809j/system/hyprland-session.nix; docs/asama.md,
      # "Myoko's desktop"). Plymouth from desktop-shared waits for a
      # cable-in reboot: it changes the initrd.
      "desktop"
      "desktop-shared"
      "files"
      "session-restore"
      # Flatpak with Flathub (modules/flatpak.nix).
      "flatpak"
    ];
    module.imports = [ ../../lib/nx809j/system/hyprland-session.nix ];
    # Delfin: a GTK4 Jellyfin client whose layout adapts to the phone
    # (Simon, 2026-12-13: "a nice jellyfin app").
    module.mountainous.flatpak.apps = [ "cafe.avery.Delfin" ];
    # No CDP port on Chromium: Google refuses sign-in ("this browser or app
    # may not be secure") from a browser started with --remote-debugging-port
    # (2026-12-13). Shell navigation only serves Hyprland's Quickshell bar;
    # Denial, the default session, does not use it.
    module.mountainous.browser.shellNavigation.enable = false;
  };
}
