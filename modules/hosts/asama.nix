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
      # Denial is the only session. Myoko's desktop layers (Hyprland,
      # Quickshell, the Platinum and Memphis themes, Hensou Files, session
      # restore) were removed on 2026-12-13 (Simon); docs/asama.md.
      # Flatpak with Flathub (modules/flatpak.nix).
      "flatpak"
      # The browser: ungoogled-chromium, AI control through the Playwright
      # extension, app windows; no CDP port (modules/ungoogled-chromium.nix).
      "ungoogled-chromium"
      # 1Password, its CLI, and its extension in that browser, connected to
      # the app (modules/onepassword.nix).
      "onepassword"
    ];
    # No declared Flatpak apps. Delfin (Jellyfin) was replaced by Jellyfin's
    # own web app as an app window below (Simon, 2026-12-14); the flatpak-apps
    # unit never removes apps, so it was uninstalled by hand.
    # The phone's own chromeless app windows (modules/ungoogled-chromium.nix),
    # beside the shared ones in modules/web-apps.json. YouTube replaces the
    # PWA installed in Chromium, which draws Chromium's web-app title bar.
    module.mountainous.ungoogledChromium.webApps = {
      youtube = {
        name = "YouTube";
        url = "https://www.youtube.com";
        host = "www.youtube.com";
        letter = "Y";
        tint = "#ff0000";
      };
      jellyfin = {
        name = "Jellyfin";
        url = "https://watch.hummingbird-lake.ts.net/";
        host = "watch.hummingbird-lake.ts.net";
        letter = "J";
        tint = "#0089c2";
      };
      ossicle = {
        name = "Ossicle";
        url = "https://podcasts.hummingbird-lake.ts.net/";
        host = "podcasts.hummingbird-lake.ts.net";
        letter = "O";
        tint = "#0f766e";
      };
    };
  };
}
