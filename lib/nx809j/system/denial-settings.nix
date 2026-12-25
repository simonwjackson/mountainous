# Denial's settings as system defaults (docs/asama.md, "Settings").
#
# deniald (upstream since 0.7.5, #443) layers the user's
# ~/.config/denial/settings.json over $XDG_CONFIG_DIRS/denial/settings.json
# and writes only the values that differ from the defaults. It publishes
# the effective document in $XDG_RUNTIME_DIR/denial/settings.json. The phone's
# Settings app and shell keep working as before; a reinstall starts from
# these defaults. scripts/denial-settings-capture moves the phone's own
# changes into the defaults file.
#
# Every Denial device starts in Simon's look, Acceptance (Simon,
# 2026-12-25: "All should run acceptance"): denial/acceptance-look.json
# holds the theme and the values that belong to its look, and each device's
# own file goes over it, so a device keeps its power, scale, cursor and the
# like. A device file that already holds the whole look (asama) is installed
# as it is, byte for byte. checks.denial-acceptance fails for a Denial device
# without the theme.
#
# The file is a copy (mode), not a link into the store: activation then
# renames a new file into /etc/xdg/denial, which deniald's watch sees and
# applies at once. A link's target would change under an unchanged name.
{
  config,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.mountainous.nx809j.denial;
  own = lib.importJSON cfg.settingsDefaults;
  # Objects merge key by key, the device's values win, as deniald layers.
  defaults = lib.recursiveUpdate (lib.importJSON cfg.look) own;
  document =
    if defaults == own then
      cfg.settingsDefaults
    else
      (pkgs.formats.json { }).generate "settings-defaults.json" defaults;
in
{
  options.mountainous.nx809j.denial = {
    settingsDefaults = lib.mkOption {
      type = lib.types.nullOr lib.types.path;
      default = null;
      description = ''
        A Denial settings document (JSON) installed as
        /etc/xdg/denial/settings.json, the defaults beneath each user's
        ~/.config/denial/settings.json, over the shared look (`look`). Keep it
        free of the fields the session sets (scripts/denial-settings-capture
        lists them).
      '';
    };
    look = lib.mkOption {
      type = lib.types.path;
      default = ./denial/acceptance-look.json;
      description = ''
        The look every Denial device starts in, beneath its own
        settingsDefaults: Acceptance's theme id and the appearance values that
        belong to it.
      '';
    };
    effectiveDefaults = lib.mkOption {
      type = lib.types.attrs;
      readOnly = true;
      description = "The installed defaults document, for checks.";
    };
  };

  config = lib.mkIf (cfg.settingsDefaults != null) {
    mountainous.nx809j.denial.effectiveDefaults = defaults;
    assertions = [
      {
        assertion = builtins.isAttrs own && !(own ? revision);
        message = "mountainous.nx809j.denial.settingsDefaults must be a JSON object without a revision.";
      }
      {
        # deniald finds the file through XDG_CONFIG_DIRS.
        assertion = lib.elem "/etc/xdg" (
          lib.splitString ":" (
            lib.concatStringsSep ":" (lib.toList (config.environment.sessionVariables.XDG_CONFIG_DIRS or [ ]))
          )
        );
        message = "Denial's settings defaults need /etc/xdg in XDG_CONFIG_DIRS.";
      }
    ];
    environment.etc."xdg/denial/settings.json" = {
      source = document;
      mode = "0444";
    };
  };
}
