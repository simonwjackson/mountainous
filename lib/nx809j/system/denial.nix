# The shell: Denial (owner, 2026-12-01), replacing Plasma Mobile
# (plasma.nix, no longer imported).
#
# tty1 autologins simon and the login shell runs upstream's denial-session
# launcher, so Denial runs in simon's own logind session (libseat through
# logind; the lock screen needs that session to unlock). No display manager.
# denial-session starts Xwayland (Skate 3, Dread and Odyssey draw through
# X11), denial-session.target with the portal and polkit agent, and keeps
# output changes such as rotation in ~/.local/state/denial/outputs.conf.
#
# DENIAL_NO_VULKAN=1: with the Vulkan shell, Flutter's Impeller crashes in
# turnip's tu_AllocateMemory on the Adreno 840 (Mesa 26.2.3, 2026-12-01);
# the GLES path on freedreno works.
#
{
  config,
  lib,
  pkgs,
  inputs,
  ...
}:
let
  virtualOutput = config.mountainous.nx809j.tabletMonitor.virtualOutput;
  # Simon's theme, Acceptance, in denial-look's slot of each app below
  # (denial/acceptance.nix); a source without the slot builds as it is.
  acceptance = import ./denial/acceptance.nix inputs.acceptance;
  # Which GPUI each app is built with.
  gpui = import ./denial/gpui.nix inputs;
  # The fork's deniald carries the virtual output Moreland leases.
  denial = import ./denial/from-inputs.nix {
    keyringApps = inputs.asama-keyring-apps;
    inherit pkgs;
    inputs = inputs // { denial-source = inputs.asama-denial-source; };
    fromSource = virtualOutput != null;
    # Silent mode's tile and status-bar mark (nixos-nx809j fan-mode.nix).
    fanMode = config.hardware.nx809j.fanMode.enable;
    # Dark mode's tile and Settings page, with its service (denial/dark-mode.nix).
    darkMode = config.services.denial-dark-mode.enable;
    # The Tailscale tile and its exit node panel (network.nix makes simon
    # tailscaled's operator).
    tailscale = config.services.tailscale.enable;
  };
  # Markup, the screenshot editor the preview card opens (Edit, Share).
  # The card looks for denial-markup on deniald's PATH, which the tty1
  # login shell gives it: /run/current-system/sw/bin, so a switch adds it
  # without a restart. Its .desktop and icon reach the launcher through
  # /run/current-system/sw/share. Its GPUI adds two-finger pan and pinch.
  # Its source is markup-source, which runs ahead of Settings' lock for
  # auto-redact (OCR through npud).
  markup = acceptance.apps inputs.markup-source (
    pkgs.callPackage ./denial/markup.nix {
      denialAppsSource = inputs.markup-source;
      gpuiSource = gpui.markup.source;
      phonewaveSource = inputs.markup-phonewave;
    }
  );
  photoSearch = pkgs.callPackage ./denial/photo-search.nix {
    inherit markup;
    photoModels = config.hardware.nx809j.npu.npud.photoModels.package;
    denialAppsSource = inputs.markup-source;
  };
  # Tasks, the task manager (lib/nx809j/system/denial/tasks.nix): launcher
  # entry and icon through /run/current-system/sw/share, its Polkit actions
  # through /run/current-system/sw/share/polkit-1. Window facts come from
  # deniald's windows.get (upstream since 0.7.5, #449).
  tasks = acceptance.apps inputs.tasks-source (
    pkgs.callPackage ./denial/tasks.nix {
      denialAppsSource = inputs.tasks-source;
      gpuiSource = gpui.apps.source;
      phonewaveSource = inputs.nx809j-phonewave;
    }
  );
  # Calls, the phone and contacts app (lib/nx809j/system/denial/calls.nix):
  # launcher entry and icon through /run/current-system/sw/share. Its
  # desktop id is Denial's default lockScreen.callsApp, the app
  # Phonewave's calls-manager starts for a ringing call.
  calls = acceptance.apps inputs.asama-keyring-apps (
    pkgs.callPackage ./denial/calls.nix {
      denialAppsSource = inputs.asama-keyring-apps;
      gpuiSource = gpui.apps.source;
      phonewaveSource = inputs.nx809j-phonewave;
    }
  );
  # calls-manager (lib/nx809j/system/denial/calls-manager.nix): rings,
  # posts the call's notification and starts Calls over the lock screen.
  # From the integration pin, whose calls-manager reads the settings the
  # session publishes; dmail's own pin (nx809j-phonewave-dmail) has an
  # older copy. Both speak the same Voice1 Calls.
  callsManager = pkgs.callPackage ./denial/calls-manager.nix {
    phonewaveSource = inputs.nx809j-phonewave;
  };
  # One ffmpeg for the session, the recorder and Clip: nixpkgs' ffmpeg has
  # libx264, AAC, the pulse input and output and the MP4 muxer's
  # hybrid_fragmented, all of which a screen recording uses; ffmpeg-headless
  # has no pulse. The shell also runs it by name for a recording's first
  # frame and length, so it is in the system profile.
  ffmpeg = pkgs.ffmpeg;
  # Screen recording (denial's local/screen-record): the shell shows
  # Record screen when screen-record is on deniald's PATH, and the card
  # after a recording opens denial-clip for Edit and Share. The sound is
  # the default sink's monitor through pipewire-pulse
  # ($XDG_RUNTIME_DIR/pulse/native, nixos-nx809j's audio).
  screenRecord = pkgs.callPackage ./denial/screen-record.nix {
    inherit ffmpeg;
    phonewaveSource = inputs.nx809j-phonewave;
  };
  # Clip, the screen recording editor (lib/nx809j/system/denial/clip.nix),
  # with Markup's GPUI.
  clip = acceptance.apps inputs.denial-apps-source (
    pkgs.callPackage ./denial/clip.nix {
      inherit ffmpeg;
      denialAppsSource = inputs.denial-apps-source;
      gpuiSource = gpui.markup.source;
      phonewaveSource = inputs.nx809j-phonewave;
    }
  );
in
{
  imports = [
    ./denial-virtual-output.nix
    ./denial/fonts.nix
    ./denial/battery.nix
    ./denial/clock-messages.nix
    ./denial/dark-mode.nix
    ./denial/speech.nix
    ./denial/keyring.nix
  ];

  users.users.simon = {
    isNormalUser = true;
    uid = 1000;
    extraGroups = [
      "wheel"
      "video"
      "render"
      "input"
      "audio"
      "networkmanager"
    ];
  };
  # simon has no password; root over SSH is the admin path. Denial's lock
  # screen opens with a swipe for an account without a password.
  security.sudo.wheelNeedsPassword = false;

  services.getty.autologinUser = "simon";
  mountainous.bootScreen.handOverUsers = [ "simon" ];
  environment.loginShellInit = ''
    if [ "$(tty)" = /dev/tty1 ] && [ "$USER" = simon ] && [ -z "''${WAYLAND_DISPLAY:-}" ]; then
      # Wait for msm: its render node appears only when the display pipe and
      # the GPU have bound. After 30 s Denial starts anyway.
      for _ in $(seq 1 300); do [ -e /dev/dri/renderD128 ] && break; sleep 0.1; done
      export DENIAL_NO_VULKAN=1 XDG_SESSION_TYPE=wayland XDG_CURRENT_DESKTOP=Denial
      export DENIAL_SHELL_PROFILE=mobile DENIAL_GPU_FLOOR_MHZ=578
      # Exact libinput names: Moreland creates "Moreland Touchscreen" and
      # "Moreland Pen" (moreland-touchscreen is Hyprland's normalized form).
      ${lib.optionalString (virtualOutput != null) ''
        export DENIAL_INPUT_OUTPUTS=${lib.escapeShellArg "Moreland Touchscreen=${config.mountainous.nx809j.tabletMonitor.output};Moreland Pen=${config.mountainous.nx809j.tabletMonitor.output}"}
      ''}
      # Bypass launcher synchronization for existing state: changing its
      # declarative source would reset the saved rotation and refresh rate.
      state="''${XDG_STATE_HOME:-$HOME/.local/state}/denial/outputs.conf"
      if [ -z "''${DENIAL_OUTPUT_CONFIG:-}" ] && { [ -e "$state" ] || [ -L "$state" ]; }; then
        if [ -L "$state" ] || [ ! -f "$state" ] || [ ! -r "$state" ] || [ ! -w "$state" ]; then
          echo "Denial output state must be a writable regular file: $state" >&2
          exit 1
        fi
        export DENIAL_OUTPUT_CONFIG="$state"
      fi
      # Take tty1 from bootvine's boot view, or logind never activates this
      # session and deniald aborts after 5 s (modules/boot-screen.nix).
      ${config.mountainous.bootScreen.handOverCommand}
      exec ${denial}/bin/denial-session --start-locked
    fi
  '';

  # Only a first session without user output state takes these defaults.
  environment.etc."denial/outputs.conf".source = ./denial/outputs.conf;

  # Theme packages are found through XDG_DATA_DIRS.
  environment.pathsToLink = [ "/share/denial/themes" ];
  environment.systemPackages = [
    denial
    (acceptance.package pkgs)
    markup
    photoSearch
    tasks
    calls
    callsManager
    clip
    screenRecord
    ffmpeg
    pkgs.xwayland
    pkgs.firefox
    # The browser, ungoogled-chromium, is the ungoogled-chromium layer's.
    # The terminal myoko's Super+N opens; Denial's shortcut starts it the same
    # way (~/.config/denial/shortcuts.json, docs/decisions/kanata.md).
    pkgs.ghostty
  ];
  # Chromium and Electron apps as native Wayland clients.
  environment.sessionVariables.NIXOS_OZONE_WL = "1";
  services.dbus.packages = [ denial photoSearch.activation ];
  systemd.packages = [
    photoSearch
    denial
    callsManager
  ];
  systemd.user.services.denial-photo-search.wantedBy = [ "graphical-session.target" ];
  # NixOS skips a packaged unit's [Install]; this is its WantedBy. Only a
  # user in the dmail group may follow the calls, as for callaudio.
  systemd.user.services.calls-manager = {
    wantedBy = [ "graphical-session.target" ];
    unitConfig.ConditionGroup = "dmail";
  };
  # Settings' data-usage-notifier (nutus apps/settings/packaging): the
  # mobile data warning and limit as one notification, from divergence
  # (./data-usage.nix), whose bus only group dmail reaches; its actions
  # (Add 1 GB, Turn on anyway) go back to divergence under polkit's
  # org.divergence.configure.
  systemd.user.services.data-usage-notifier = lib.mkIf (denial ? settings) {
    description = "Settings: the mobile data warning and limit notifications";
    wantedBy = [ "graphical-session.target" ];
    partOf = [ "graphical-session.target" ];
    after = [ "graphical-session.target" ];
    unitConfig.ConditionGroup = "dmail";
    serviceConfig = {
      ExecStart = "${denial.settings}/bin/data-usage-notifier";
      Restart = "on-failure";
      RestartSec = 5;
    };
  };
  # Portal routing from upstream's denial-portals.conf.
  xdg.portal = {
    enable = true;
  }
  // import ./denial/portals.nix { inherit pkgs denial; };
  security.polkit.enable = true;
  # Denial 0.7.10 no longer installs this rule, and fprintd would then ask for
  # the account password, which simon does not have. Settings asks for the lock
  # PIN itself. The same rule as Denial 0.7.5 installs.
  security.polkit.extraConfig = builtins.readFile ./denial/fingerprint.rules;
  # Removable drives for Denial's file picker (nutus's local/file-chooser):
  # it lists UDisks2's filesystems on drives that can be removed and mounts
  # one when it is opened, under udisks2's own rule for the active session.
  services.udisks2.enable = true;
  # System fonts: lib/nx809j/system/denial/fonts.nix. Adwaita Sans beside
  # them: the face of the design-language theme (settings-defaults.json
  # appearance.theme; denial's local/design-language-theme), which names
  # it. fontconfig's defaults stay Noto Sans for the native apps.
  fonts.packages = [ pkgs.adwaita-fonts ];

  # Denial handles the power key (its own setting); logind must not act on
  # a short press. A long press still powers off.
  services.logind.settings.Login = {
    HandlePowerKey = "ignore";
    HandlePowerKeyLongPress = "poweroff";
  };
}
