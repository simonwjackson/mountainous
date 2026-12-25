{ inputs, ... }:
{
  # Its build-client identity, so it can send work to fuji and yari
  # (docs/decisions/asama-heat.md: the phone itself does not build).
  fleet.hostKeys.asama = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIDD2krfu8gy7MZo9YMQ1vajjLBgVGx2mXv62mKfUEFTm";

  # simon's own key on the phone (modules/user-keys.nix), so the Forgerie app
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
      # Opensky, desktop control by typed text through the AI gateway
      # (modules/opensky.nix).
      "opensky"
      # Korri as one window in Denial (Korri ADR 0124, modules/korri-nested.nix).
      "korri-guest"
      "korri-nested"
      "korri-nested-host"
      # ArtCraft apps as AppImages; the launcher updates them (modules/artcraft.nix).
      "artcraft"
      # The texts to its own number, encrypted, to Aka (modules/texts-backup.nix).
      "texts-backup"
      # A Pyxis core, paired with unzen's for the `default` account
      # (modules/pyxis.nix). Its own settings are below.
      "pyxis"
    ];
    # No declared Flatpak apps. Delfin (Jellyfin) was replaced by Jellyfin's
    # own web app as an app window below (Simon, 2026-12-14); the flatpak-apps
    # unit never removes apps, so it was uninstalled by hand.
    # The phone's own chromeless app windows (modules/ungoogled-chromium.nix),
    # beside the shared ones in modules/web-apps.json. YouTube replaces the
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

        # The phone's USB lifeline (lib/nx809j/system/lifeline.nix) owns the
        # gadget and its network; Korri's would replace it.
        disabledModules = [ "${inputs.korri-asama}/nix/product/usb-gadget.nix" ];
        # tty1 autologins simon into Denial (lib/nx809j/system/denial.nix);
        # Korri's base would log root in there.
        services.getty.autologinUser = lib.mkForce "simon";
        # Keep the running D-Bus implementation (the 26.11 default); Korri's
        # base picks dbus-daemon, and a switch would swap the system bus
        # under Denial's session.
        services.dbus.implementation = "broker";
        # The phone was installed at 26.11 (lib/nx809j/system). Korri's base
        # sets 25.11 for its own images; the installed state wins.
        system.stateVersion = lib.mkForce "26.11";
        # The boot chain belongs to the nx809j layer (docs/asama.md). Korri's
        # splash would change the initrd and the kernel command line, and
        # its development specialisation would need its own ESP entry.
        services.korri.bootSplash.enable = lib.mkForce false;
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
        specialisation = lib.mkForce { };
        # A build client of the fleet's federation (modules/build-federation.nix)
        # with no local jobs: the phone does not build (docs/asama.md). Korri's
        # device policy turns the federation off and forces empty builders
        # (mkForce, priority 50); its own devices fetch everything. The phone
        # is a host that also runs Korri, so the host's policy wins.
        mountainous.federation.client = lib.mkForce true;
        # The time zone follows the network through GeoClue's Wi-Fi source
        # (lib/nx809j/system/denial-privacy.nix); Korri's base turns it off.
        services.geoclue2.enableWifi = lib.mkForce true;
        # The modem's GNSS feeds GeoClue over NMEA from dmail (nixos-nx809j gnss.nix).
        services.geoclue2.enableNmea = lib.mkForce true;
        nix.distributedBuilds = lib.mkOverride 40 true;
        nix.settings.builders = lib.mkOverride 40 "@/etc/nix/machines";
        # The phone's two locales; Korri's base builds all of them, which
        # would also change the initrd (systemd stage 1 carries them).
        i18n.supportedLocales = lib.mkForce [
          "C.UTF-8/UTF-8"
          "en_US.UTF-8/UTF-8"
        ];
        mountainous.artcraft.apps = [
          "artcraft-launcher"
          "photocraft"
          "figcraft"
          "cadcraft"
          "craft-anything"
          "artcraft"
        ];
        # The phone's Pyxis core (modules/pyxis.nix): music when unzen is out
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
        # Wi-Fi only (modules/pyxis.nix, checks.pyxis). resolved keeps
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
