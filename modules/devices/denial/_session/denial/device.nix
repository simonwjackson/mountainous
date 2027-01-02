# What every Denial device runs, whatever its hardware: asama
# (../../../asama/_system/denial.nix), and the Galaxy Tab S6 and daisen
# (../../../tabs6/_lib/tabs6/denial.nix). Denial, its shell, Settings and the
# apps come from here only, so all devices have the same version and one
# change of the flake inputs moves all of them. checks.denial-versions keeps
# it so.
#
# A device adds what its hardware alone needs or has: its session's
# environment, its settings' defaults, and on asama the phone's apps
# (Phone), the fan's Silent mode, photo search (the NPU), dictation
# (Armv8.6 code, which the Tab S6 cannot run) and Clock. Clock stays there
# until an alarm has woken a tablet from its sleep: until then it would ring
# late or not at all.
{
  config,
  lib,
  pkgs,
  inputs,
  ...
}:
let
  cfg = config.mountainous.denialDevice;
  # Simon's theme, Acceptance, in denial-look's slot of each app below
  # (acceptance.nix); a source without the slot builds as it is.
  acceptance = import ./acceptance.nix inputs.acceptance;
  # Which GPUI each app is built with.
  gpui = import ./gpui.nix inputs;
  # The big Rust programs are compiled on x86_64.
  cross = import ./cross.nix { inherit pkgs inputs; };
  denial = import ./from-inputs.nix {
    inherit pkgs inputs;
    keyringApps = inputs.denial-keyring-apps;
    fromSource = true;
    inherit (cfg) powerTile quotaTile;
    buildSwitch = cfg.build.enable;
    # Dark mode's tile and Settings page, with its service (dark-mode.nix).
    darkMode = config.services.denial-dark-mode.enable;
    # The Tailscale tile and its exit node panel; simon is tailscaled's
    # operator, below.
    tailscale = config.services.tailscale.enable;
  };
  # Markup, the screenshot editor the preview card opens (Edit, Share).
  # The card looks for denial-markup on deniald's PATH, which the tty1
  # login shell gives it: /run/current-system/sw/bin, so a switch adds it
  # without a restart. Its .desktop and icon reach the launcher through
  # /run/current-system/sw/share. Two fingers pan and pinch in it.
  markup = acceptance.apps inputs.denial-apps-source (
    cross.call ./markup.nix {
      denialAppsSource = inputs.denial-apps-source;
      gpuiSource = gpui.apps.source;
      phonewaveSource = inputs.nx809j-phonewave;
    }
  );
  # Tasks, the task manager (tasks.nix): launcher entry and icon through
  # /run/current-system/sw/share, its Polkit actions through
  # /run/current-system/sw/share/polkit-1. Window facts come from
  # deniald's windows.get (upstream since 0.7.5, #449).
  tasks = acceptance.apps inputs.denial-apps-source (
    cross.call ./tasks.nix {
      denialAppsSource = inputs.denial-apps-source;
      gpuiSource = gpui.apps.source;
      phonewaveSource = inputs.nx809j-phonewave;
    }
  );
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
  # ($XDG_RUNTIME_DIR/pulse/native).
  screenRecord = pkgs.callPackage ./screen-record.nix {
    inherit ffmpeg;
    phonewaveSource = inputs.nx809j-phonewave;
    hardwareCapture = cfg.hardwareScreenRecording;
  };
  # Denial's tones (denial-sounds.nix): deniald plays a notification's, and
  # Settings > Sound lists and tries them, both from their PATH. Clock rings
  # with them (clock-messages.nix).
  sounds = pkgs.callPackage ./denial-sounds.nix {
    phonewaveSource = inputs.nx809j-phonewave;
  };
  # Clip, the screen recording editor (clip.nix).
  clip = acceptance.apps inputs.denial-apps-source (
    cross.call ./clip.nix {
      inherit ffmpeg;
      denialAppsSource = inputs.denial-apps-source;
      gpuiSource = gpui.apps.source;
      phonewaveSource = inputs.nx809j-phonewave;
    }
  );
  # Vector5, Denial's web browser (vector5.nix): an app in the list. It does
  # not become the default browser: with no choice of the user's, links go to
  # the first entry by name, which is Chromium's. checks.vector5 tests that.
  vector5 = pkgs.callPackage ./vector5.nix {
    inherit cross;
    denialAppsSource = inputs.denial-apps-source;
    gpuiSource = gpui.apps.source;
    phonewaveSource = inputs.nx809j-phonewave;
  };
in
{
  imports = [
    ./fonts.nix
    # UPower, which Settings > Battery reads.
    ./battery.nix
    ./dark-mode.nix
    ./keyring.nix
    # Denial's settings as declared defaults, over Acceptance's look
    # (acceptance-look.json).
    ../denial-settings.nix
  ];

  options.mountainous.denialDevice = {
    build.enable = lib.mkEnableOption "the queue launcher and its build switch";
    powerTile = lib.mkEnableOption "the Power tile for the power-limits service";
    hardwareScreenRecording = lib.mkEnableOption "the chip's H.264 encoder for the shell's screen recording, with libx264 where it does not work";
    quotaTile = lib.mkOption {
      type = lib.types.bool;
      default = false;
      description = "The shell gets the AI quota tile and its Settings page. The user sets the router's address as plugins.\"denial_quota.routerUrl\" in Denial's settings.";
    };
    denial = lib.mkOption {
      type = lib.types.package;
      readOnly = true;
      default = denial;
      description = "Denial as this device runs it, for its session.";
    };
    markup = lib.mkOption {
      type = lib.types.package;
      readOnly = true;
      default = markup;
      description = "Markup, which photo search is built with.";
    };
    sounds = lib.mkOption {
      type = lib.types.package;
      readOnly = true;
      default = sounds;
      description = "The player of Denial's tones, for the programs that start it.";
    };
  };

  config = {
    # Theme packages are found through XDG_DATA_DIRS.
    environment.pathsToLink = [ "/share/denial/themes" ];
    environment.systemPackages = [
      denial
      (acceptance.package pkgs)
      markup
      tasks
      clip
      screenRecord
      sounds
      vector5
      ffmpeg
      pkgs.xwayland
    ];
    services.dbus.packages = [ denial ];
    systemd.packages = [ denial ];
    # Portal routing from upstream's denial-portals.conf.
    xdg.portal = {
      enable = lib.mkForce true;
    }
    // import ./portals.nix { inherit pkgs denial; };
    # Denial 0.7.10 no longer installs this rule, and fprintd would then ask for
    # the account password, which simon does not have on asama. Settings asks for
    # the lock PIN itself. The same rule as Denial 0.7.5 installs.
    security.polkit.extraConfig = builtins.readFile ./fingerprint.rules;
    # Removable drives for Denial's file picker (nutus's local/file-chooser):
    # it lists UDisks2's filesystems on drives that can be removed and mounts
    # one when it is opened, under udisks2's own rule for the active session.
    services.udisks2.enable = true;
    # simon is tailscaled's operator, so the shell's Tailscale tile
    # (denial-plugins plugins/tailscale), which runs as simon, can connect,
    # disconnect and pick the exit node. tailscaled-set applies it at boot.
    services.tailscale.extraSetFlags = [ "--operator=simon" ];
    # System fonts: ./fonts.nix. Adwaita Sans beside them: the face of the
    # design-language theme (settings-defaults.json appearance.theme), which
    # names it. fontconfig's defaults stay Noto Sans for the native apps.
    fonts.packages = [ pkgs.adwaita-fonts ];
  };
}
