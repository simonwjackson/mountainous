# Keep kanata (the `kanata` layer, modules/desktop/kanata/kanata.nix) off the phone's own
# inputs, so it remaps only the docked USB and Bluetooth keyboards.
#
# Kanata grabs every device that reports any key code from 1 to 115. That
# range holds Volume Down (114) and Volume Up (115), so without this list it
# takes pmic_resin, gpio-keys and the headset jack. A grab hides a device
# from every other reader: the slider (SW_PEN_INSERTED on gpio-keys,
# denial/controls/nx809j-slider) would go dead, and Denial would lose
# Power + Volume Down (its screenshot chord) and jack events. The other
# names are listed although kanata skips them today, so a driver that adds
# a key code cannot make them a keyboard. The names are the kernel's, as
# /proc/bus/input/devices shows them on asama; kanata matches them exactly.
#
# Docked USB audio (its HID volume and mute keys) is still grabbed, as on
# the laptops. Kanata passes those keys through unchanged.
{ config, lib, ... }:
let
  phoneInputs = [
    "pmic_pwrkey"
    "pmic_resin"
    "gpio-keys" # Volume Up and the game slider
    "synaptics_tcm_touch"
    "synaptics_tcm_gesture"
    "aw86927-haptics"
    "Left shoulder trigger"
    "Right shoulder trigger"
    "RedMagic shoulder triggers" # denial/controls/nx809j-triggers
    "Nubia-NX809J Headset Jack"
    "Nubia-NX809J DP0 Jack"
  ];
in
{
  config = lib.mkIf config.services.kanata.enable {
    services.kanata.keyboards.all.extraDefCfg = ''
      linux-dev-names-exclude (${lib.concatMapStringsSep " " (name: ''"${name}"'') phoneInputs})
    '';
  };
}
