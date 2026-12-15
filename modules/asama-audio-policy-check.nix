# Asama's audio policy (docs/asama.md, "Audio"): every entry of the
# never-use list reaches WirePlumber as a disabled node, the class rules
# match on classes and not on device names, the Lua hook parses and the
# udev naming rule is valid.
{ self, ... }:
{
  perSystem =
    { pkgs, lib, ... }:
    let
      wp = self.nixosConfigurations.asama.config.services.pipewire.wireplumber;
      conf = wp.extraConfig."60-nx809j-audio-policy" or null;
      never = builtins.fromJSON (builtins.readFile ../lib/nx809j/system/denial/audio-never.json);
      rules = (conf."monitor.alsa.rules" or [ ]) ++ (conf."monitor.bluez.rules" or [ ]);
      disabled = builtins.filter (r: r.actions.update-props."node.disabled" or false) rules;
      classRules = builtins.filter (r: !(r.actions.update-props."node.disabled" or false)) rules;
      namedKeys = [
        "device.name"
        "device.description"
        "node.description"
        "node.nick"
        "api.alsa.card.name"
        "api.alsa.card.longname"
        "device.product.name"
      ];
      byName = builtins.filter (r: builtins.any (m: builtins.any (k: m ? ${k}) namedKeys) r.matches) classRules;
    in
    {
      checks.asama-audio-policy =
        assert lib.assertMsg (conf != null) "asama: no 60-nx809j-audio-policy WirePlumber config";
        assert lib.assertMsg (
          builtins.length disabled == builtins.length never
        ) "asama: audio-never.json has ${toString (builtins.length never)} entries but ${toString (builtins.length disabled)} disabled-node rules";
        assert lib.assertMsg (byName == [ ]) "asama: an audio class rule matches a device by name";
        assert lib.assertMsg (
          wp.extraScripts ? "nx809j/audio-policy.lua"
        ) "asama: the audio-policy Lua hook is not installed";
        pkgs.runCommand "asama-audio-policy" { nativeBuildInputs = [ pkgs.lua5_4 pkgs.systemd ]; } ''
          luac -p ${../lib/nx809j/system/audio-policy.lua}
          udevadm verify --resolve-names=never ${../lib/nx809j/system/audio-usb-names.rules}
          touch $out
        '';
    };
}
