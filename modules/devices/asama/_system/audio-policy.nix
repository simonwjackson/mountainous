# Which output and which input asama uses (docs/asama.md, "Audio").
#
# 1. Simon's choice first. WirePlumber's own default-nodes state stays on
#    (node.restore-default-targets, the 0.5 default): a choice made in a
#    sound panel is kept, with a history of earlier choices.
# 2. Class rules set priority.session from what the device is, never from
#    its name. A larger value wins when no choice applies.
#      Outputs                                 Inputs
#      2000 USB or Bluetooth, playback only    2500 USB
#      1500 USB or Bluetooth that also         2010 Bluetooth (WirePlumber's
#           captures (audio-policy.lua)             fixed value)
#      WirePlumber's own value: built-in       WirePlumber's own value:
#           (jack 1000, speaker 728)                built-in (about 1700)
#       200 display audio (HDMI, DisplayPort)  1000 webcam microphone
# 3. A USB card is named by its own product string (audio-usb-names.rules).
# 4. denial/audio-never.json lists the nodes that are never created.
{ lib, pkgs, ... }:
let
  rule = matches: props: {
    inherit matches;
    actions.update-props = props;
  };
  priority = value: { "priority.session" = value; };
  usb = class: {
    "alsa.driver_name" = "snd_usb_audio";
    "media.class" = class;
  };

  never = builtins.fromJSON (builtins.readFile ../../denial/_session/denial/audio-never.json);
  neverRule =
    entry:
    assert lib.assertMsg
      (
        entry ? match
        && entry.match != { }
        && !(entry.match ? "node.description")
        && !(entry.match ? "device.description")
        && !(entry.match ? "node.nick")
      )
      "audio-never.json: \"${entry.what or "?"}\" must match on stable properties, not on names shown to people";
    rule [ entry.match ] { "node.disabled" = true; };
  neverFor = monitor: map neverRule (builtins.filter (e: (e.monitor or "alsa") == monitor) never);
in
{
  services.pipewire.wireplumber.extraConfig."60-nx809j-audio-policy" = {
    "wireplumber.components" = [
      {
        name = "nx809j/audio-policy.lua";
        type = "script/lua";
        provides = "custom.nx809j-audio-policy";
      }
    ];
    "wireplumber.profiles".main."custom.nx809j-audio-policy" = "required";

    # Later rules override earlier ones: general classes first, then the
    # exceptions, then the never-use list.
    "monitor.alsa.rules" = [
      (rule [ (usb "Audio/Sink") ] (priority 2000))
      (rule [ (usb "Audio/Source") ] (priority 2500))
      (rule [
        {
          "media.class" = "Audio/Sink";
          "device.profile.name" = "~.*([Hh][Dd][Mm][Ii]|[Dd]isplay[Pp]ort).*";
        }
      ] (priority 200))
      (rule [
        {
          "media.class" = "Audio/Source";
          "device.form-factor" = "webcam";
        }
      ] (priority 1000))
    ]
    ++ neverFor "alsa";

    "monitor.bluez.rules" = [
      # Every Bluetooth output; name-node.lua has set only node.name by then.
      (rule [ { "node.name" = "~^bluez_output\\..*"; } ] (priority 2000))
    ]
    ++ neverFor "bluez";
  };

  services.pipewire.wireplumber.extraScripts."nx809j/audio-policy.lua" =
    builtins.readFile ./audio-policy.lua;

  services.udev.packages = [
    (pkgs.writeTextDir "lib/udev/rules.d/79-nx809j-usb-sound-names.rules" (
      builtins.readFile ./audio-usb-names.rules
    ))
  ];
}
