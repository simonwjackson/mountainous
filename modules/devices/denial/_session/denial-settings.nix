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
# The file is a copy (mode), not a link into the store: activation then
# renames a new file into /etc/xdg/denial, which deniald's watch sees and
# applies at once. A link's target would change under an unchanged name.
{
  config,
  lib,
  ...
}:
let
  cfg = config.mountainous.nx809j.denial;
  defaults = lib.importJSON cfg.settingsDefaults;
in
{
  options.mountainous.nx809j.denial.settingsDefaults = lib.mkOption {
    type = lib.types.nullOr lib.types.path;
    default = null;
    description = ''
      A Denial settings document (JSON) installed as
      /etc/xdg/denial/settings.json, the defaults beneath each user's
      ~/.config/denial/settings.json. Keep it free of the fields the session
      sets (scripts/denial-settings-capture lists them).
    '';
  };

  config = lib.mkIf (cfg.settingsDefaults != null) {
    assertions = [
      {
        assertion = builtins.isAttrs defaults && !(defaults ? revision);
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
      source = cfg.settingsDefaults;
      mode = "0444";
    };
  };
}
