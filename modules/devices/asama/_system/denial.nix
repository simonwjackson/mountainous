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
  acceptance = import ../../denial/_session/denial/acceptance.nix inputs.acceptance;
  # Which GPUI each app is built with.
  gpui = import ../../denial/_session/denial/gpui.nix inputs;
  # Denial, Markup and the other apps that every Denial device has.
  inherit (config.mountainous.denialDevice) denial markup;
  photoSearch = pkgs.callPackage ../../denial/_session/denial/photo-search.nix {
    inherit markup;
    photoModels = config.hardware.nx809j.npu.npud.photoModels.package;
    # Markup's source: the foreground lease and the watcher are one.
    denialAppsSource = inputs.denial-apps-source;
  };
  # Calls, the phone and contacts app (modules/devices/denial/_session/denial/calls.nix):
  # launcher entry and icon through /run/current-system/sw/share. Its
  # desktop id is Denial's default lockScreen.callsApp, the app
  # Phonewave's calls-manager starts for a ringing call.
  calls = acceptance.apps inputs.denial-keyring-apps (
    pkgs.callPackage ../../denial/_session/denial/calls.nix {
      denialAppsSource = inputs.denial-keyring-apps;
      gpuiSource = gpui.apps.source;
      phonewaveSource = inputs.nx809j-phonewave;
    }
  );
  # calls-manager (modules/devices/denial/_session/denial/calls-manager.nix): rings,
  # posts the call's notification and starts Calls over the lock screen.
  # From the integration pin, whose calls-manager reads the settings the
  # session publishes; dmail's own pin (nx809j-phonewave-dmail) has an
  # older copy. Both speak the same Voice1 Calls.
  callsManager = pkgs.callPackage ../../denial/_session/denial/calls-manager.nix {
    phonewaveSource = inputs.nx809j-phonewave;
  };
in
{
  imports = [
    ./denial-virtual-output.nix
    ../../denial/_session/denial/device.nix
    ../../denial/_session/denial/clock-messages.nix
    ../../denial/_session/denial/speech.nix
  ];

  # Keep Simon's groups in this module, before the modem adds dmail.
  config = lib.mkMerge [
    (import ../../denial/_session/denial/physical-session.nix {
      inherit config lib denial;
      startLocked = true;
      setup = ''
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
      '';
    })
    {
      services.getty.autologinUser = "simon";
      # Silent mode's tile and status-bar mark (nixos-nx809j fan-mode.nix).
      mountainous.denialDevice.fanMode = config.hardware.nx809j.fanMode.enable;
      mountainous.denialDevice.quotaTile = true;

      # Only a first session without user output state takes these defaults.
      environment.etc."denial/outputs.conf".source = ../../denial/_session/denial/outputs.conf;

      environment.systemPackages = [
        photoSearch
        calls
        callsManager
        pkgs.firefox
        # The browser, ungoogled-chromium, is the ungoogled-chromium layer's.
        # The terminal myoko's Super+N opens; Denial's shortcut starts it the same
        # way (~/.config/denial/shortcuts.json, docs/decisions/kanata.md).
        pkgs.ghostty
      ];
      # Chromium and Electron apps as native Wayland clients.
      services.dbus.packages = [ photoSearch.activation ];
      systemd.packages = [
        photoSearch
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
      # Denial handles the power key (its own setting); logind must not act on
      # a short press. A long press still powers off.
      services.logind.settings.Login = {
        HandlePowerKey = "ignore";
        HandlePowerKeyLongPress = "poweroff";
      };
    }
  ];
}
