{ inputs, self, ... }:
{
  fleet.hostKeys.daisen = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIE5xlUzvL0Jk7+NUiAi8162FmL3rRvrbTePskMmd9uVz";
  # daisen, the Galaxy Tab S9 Ultra. The hardware is modules/devices/tabs9u/_lib/tabs9u, layer "tabs9u".
  nixos.hosts.daisen = {
    system = "aarch64-linux";
    nixpkgs = inputs.korri-asama.inputs.nixpkgs;
    layers = [
      "denial-build"
      "power-limits"
      "tabs9u" "kanata" "maps" "flatpak" "ungoogled-chromium"
      "onepassword" "opensky" "korri-guest" "korri-nested"
      "korri-nested-host" "artcraft" "pyxis"
    ];
    module = { lib, ... }: {
      mountainous.denialDevice.build.tested = true;
      services.korriProduct.runtimeAccount.uid = lib.mkForce 1001;
      # What the tablet runs: linux-perpetua, asama's kernel. The port's 7.2.9 is
      # the package tabs9u-kernel (modules/devices/tabs9u/tabs9u.nix).
      mountainous.tabs9u.kernel = "perpetua";
      services.korriProduct.kernel.overrideReason = "SM-X910 requires the gts9uwifi 7.2.9 port.";
      system.stateVersion = lib.mkForce "26.11";
      # K2: only after tests/dsp-path.sh start icc_bwmon has passed on the tablet.
      mountainous.tabs9u.releaseBootVotes = [ "icc_bwmon" ];
      # It starts by itself after the audio DSP (docs/tabs9u-perpetua.md, "Video").
      mountainous.tabs9u.videoDecoder.enable = true;
      services.korri.bootSplash.enable = lib.mkForce false;
      specialisation = lib.mkForce { };
      # Every locale, as the tablet has had. Another set changes the path that
      # each service names, and a switch would restart nearly all of them.
      # (40: over korri-guest, which keeps two.)
      i18n.supportedLocales = lib.mkOverride 40 [ "all" ];
      hardware.enableRedistributableFirmware = lib.mkForce false;
      boot.loader.systemd-boot.enable = lib.mkForce false;
      boot.loader.efi.canTouchEfiVariables = lib.mkForce false;
      mountainous.federation.client = lib.mkForce true;
      nix.distributedBuilds = lib.mkOverride 40 true;
      nix.settings.builders = lib.mkOverride 40 "@/etc/nix/machines";
      nix.settings.max-jobs = lib.mkForce 0;
        mountainous.artcraft.apps = [
          "artcraft-launcher"
          "photocraft"
          "figcraft"
          "cadcraft"
          "craft-anything"
          "artcraft"
        ];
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
        # It lists the Sonos rooms, as asama does: mDNS on Wi-Fi only
        # (modules/service-apps/pyxis.nix, checks.pyxis).
        mountainous.features.pyxis.sonos.discoveryInterfaces = [ "wlp1s0" ];
        # Chromium draws through turnip. On freedreno's GL with Mesa 26.2.3 it made
        # the Adreno 740 write to bad addresses and froze Denial once. With Mesa
        # 26.3.2 and without sysmem GL ran 60 s without a fault (2026-12-24), but the
        # Ubuntu port saw wrong pictures with GL on Wayland and none with Vulkan.
        mountainous.ungoogledChromium.extraFlags = [
          "--use-angle=vulkan"
          "--disable_accelerated_hevc_decode"
        ];
        # The video decoder of the chip for H.264 and VP9. nixpkgs builds Chromium for
        # aarch64 with it, and it is off by default. Without the decoder Chromium decodes in
        # software as before. HEVC goes: Chromium offers it then and fails at the first picture
        # (docs/tabs9u-perpetua.md, "Video").
        mountainous.ungoogledChromium.extraFeatures = [ "AcceleratedVideoDecoder" ];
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
        }
        # Only while Ossicle runs on Unzen.
        // lib.optionalAttrs self.nixosConfigurations.unzen.config.mountainous.serviceApps.ossicle.enable {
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
