{ config, inputs, ... }:
{
  # Its build-client identity, so it can send work to the builders
  # (docs/decisions/asama-heat.md: the phone itself does not build).
  fleet.hostKeys.asama = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIDD2krfu8gy7MZo9YMQ1vajjLBgVGx2mXv62mKfUEFTm";

  # Offered to the agents' `nix build` only (modules/fleet/builds-there), and
  # only once its launcher has the role "build". That waits for a long build on
  # the dock with a battery below 45 degrees (forgerie-rs, docs/condition.md).
  fleet.builders.asama = {
    system = "aarch64-linux";
    cpus = 8;
    maxJobs = 1;
    roams = true;
    gate = "home";
    rule = "condition";
    hasBattery = true;
    wishes = [
      "dark-or-docked"
      "home"
    ];
    memoryHigh = "40%";
    memoryMax = "50%";
    resultsKey = "asama-results-1:pmIGafYVEheMDxqQS8wx13ZA8WAmH15eW8wTaWOqmbU=";
    hostKey = config.fleet.hostKeys.asama;
  };

  # simon's own key on the phone (modules/fleet/access/user-keys.nix), so the Forgerie app
  # runs `waypipe ssh simon@unzen` and the same for aka. The private half is
  # simon-ssh-key in secrets/hosts/asama.yaml.
  fleet.userKeys.asama = {
    publicKey = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAICyosmdo44jyQMropxjPxS82a4HzdR/3uMPsn3yEUyHA simon@asama";
    reaches = [
      "unzen"
      "aka"
    ];
  };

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
      # Pure Maps and OSM Scout Server (modules/navigation/maps.nix).
      "maps"
      # Denial is the only session. Myoko's desktop layers (Hyprland,
      # Quickshell, the Platinum and Memphis themes, Hensou Files, session
      # restore) were removed on 2026-12-13 (Simon); docs/asama.md.
      # Flatpak with Flathub (modules/desktop/apps/flatpak.nix).
      "flatpak"
      # The browser: ungoogled-chromium, AI control through the Playwright
      # extension, app windows; no CDP port (modules/desktop/browser/ungoogled-chromium.nix).
      "ungoogled-chromium"
      # 1Password, its CLI, and its extension in that browser, connected to
      # the app (modules/desktop/browser/onepassword.nix).
      "onepassword"
      # Opensky, desktop control by typed text through the AI gateway
      # (modules/desktop/opensky/opensky.nix).
      "opensky"
      # Korri as one window in Denial (Korri ADR 0124, modules/devices/korri/korri-nested.nix).
      "remote-builds"
      "korri-guest"
      "korri-nested"
      "korri-nested-host"
      # ArtCraft apps as AppImages; the launcher updates them (modules/desktop/apps/artcraft.nix).
      "artcraft"
      # The texts to its own number, encrypted, to Aka (modules/storage/backup/texts-backup.nix).
      "texts-backup"
      # A Pyxis core, paired with unzen's for the `default` account
      # (modules/service-apps/pyxis.nix). Its own settings are below.
      "pyxis"
    ];
    # No declared Flatpak apps. Delfin (Jellyfin) was replaced by Jellyfin's
    # own web app as an app window below (Simon, 2026-12-14); the flatpak-apps
    # unit never removes apps, so it was uninstalled by hand.
    # The phone's own chromeless app windows (modules/desktop/browser/ungoogled-chromium.nix),
    # beside the shared ones in modules/desktop/browser/web-apps.json. YouTube replaces the
    # PWA installed in Chromium, which draws Chromium's web-app title bar.
    module =
      {
        config,
        lib,
        pkgs,
        ...
      }:
      {
        # The app menu needs the Android package's installer (droidloom#170).
        mountainous.nx809j.droidloom.useFilum = true;

        # The phone's USB lifeline (modules/devices/asama/_system/lifeline.nix) owns the
        # gadget and its network; Korri's would replace it.
        disabledModules = [ "${inputs.korri-asama}/nix/product/usb-gadget.nix" ];
        # tty1 autologins simon into Denial (modules/devices/asama/_system/denial.nix);
        # Korri's base would log root in there.
        services.getty.autologinUser = lib.mkForce "simon";
        # Keep the running D-Bus implementation (the 26.11 default); Korri's
        # base picks dbus-daemon, and a switch would swap the system bus
        # under Denial's session.
        services.dbus.implementation = "broker";
        # The phone was installed at 26.11 (modules/devices/asama/_system). Korri's base
        # sets 25.11 for its own images; the installed state wins.
        system.stateVersion = lib.mkForce "26.11";
        # The proven systemd stage 1 (the 26.11 default); Korri's base
        # defaults to the scripted one. On linux-perpetua there is no
        # initrd: the kernel mounts the root (nixos-nx809j docs/perpetua.md).
        boot.initrd.systemd.enable = config.hardware.nx809j.kernel.source != "perpetua";
        boot.initrd.systemd.package = pkgs.systemd;
        # Korri is a guest here: the host keeps its stock systemd in stage 2
        # too. Korri's patch (stop thaws a frozen unit) serves the shell
        # freeze during games; without it, stopping a frozen game can fail.
        # Swapping systemd would restart most of the phone's services.
        systemd.package = lib.mkForce pkgs.systemd;
        # The time zone follows the network through GeoClue's Wi-Fi source
        # (modules/devices/asama/_system/denial-privacy.nix); Korri's base turns it off.
        services.geoclue2.enableWifi = lib.mkForce true;
        # The modem's GNSS feeds GeoClue over NMEA from dmail (nixos-nx809j gnss.nix).
        services.geoclue2.enableNmea = lib.mkForce true;
        mountainous.artcraft.apps = [
          "artcraft-launcher"
          "photocraft"
          "figcraft"
          "cadcraft"
          "craft-anything"
          "artcraft"
        ];
        # The phone's Pyxis core (modules/service-apps/pyxis.nix): music when unzen is out
        # of reach. State in /var/lib/pyxis/data on the ext4 root.
        # - No tailnet name: the phone's own player reaches it on loopback.
        #   A second tsnet node would need a Tailscale login and keep a
        #   userspace node awake; `pyxis` stays unzen's name.
        # - Sonos stays on unzen: no PYXIS_LAN_STREAM_PORT here, so this core
        #   refuses to play to an output (Pyxis D65). Soulseek and Pandora
        #   get no credentials here, so the fidelity upgrader stays idle and
        #   the Soulseek budget stays on unzen; ytmusic needs none.
        # - Media: a capped mirror. Copies stop at 64 GiB (the library was
        #   about 50 GiB on 2026-12-21, Pyxis D145), and the default reserve
        #   (the larger of 10 GiB and 5 % of the 886 GiB root, about 44 GiB)
        #   still applies. Past the cap, pins (`pyxis federation media-pin`)
        #   and the next tracks of a session hosted here evict the least
        #   recently played copies; everything else streams from unzen
        #   (D110-D113).
        mountainous.serviceApps.pyxis = {
          sidecar = null;
          # Without a sidecar this is the whole argv: loopback only.
          serverArgs = [
            "--host"
            "127.0.0.1"
            "--port"
            "4488"
            "--state-dir"
            "/var/lib/pyxis/data"
          ];
        };
        mountainous.features.pyxis.media.limitBytes = 64 * 1024 * 1024 * 1024;
        # It lists the Sonos rooms (it does not drive them, above): mDNS on
        # Wi-Fi only (modules/service-apps/pyxis.nix, checks.pyxis). resolved keeps
        # answering for asama.local; this Avahi only browses.
        mountainous.features.pyxis.sonos.discoveryInterfaces = [ "wlan0" ];
        services.korriProduct.kernel.overrideReason = "The NX809J runs linux-perpetua 7.3 (Denial's phone kernel); SM8850 support is not in mainline 7.2.";

        mountainous.ungoogledChromium.webApps = {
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
  };
}
