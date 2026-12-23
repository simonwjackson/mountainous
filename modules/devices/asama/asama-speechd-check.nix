# Asama's dictation service (modules/devices/denial/_session/denial/speech.nix): speechd
# is in the system profile, built from the Phonewave mountainous pins, with
# its D-Bus activation file and user unit installed, pw-record from the
# session's PipeWire, and Moonshine's runtime and both English streaming
# models in the store.
{ self, inputs, ... }:
{
  perSystem =
    { lib, ... }:
    let
      asama = self.nixosConfigurations.asama;
      c = asama.config;
      speechd = lib.findFirst (p: (p.pname or "") == "speechd") null c.environment.systemPackages;
      # The system's stack: Parakeet v3 first, Moonshine Medium second.
      stack = c.environment.etc."xdg/speechd/engines.toml".text or "";
      names = map (m: builtins.head m) (
        builtins.filter builtins.isList (builtins.split "name = \"([a-z0-9-]+)\"" stack)
      );
    in
    {
      checks.asama-speechd =
        assert lib.assertMsg (speechd != null)
          "asama: speechd is not in environment.systemPackages; the keyboard would have no dictation";
        assert lib.assertMsg (
          speechd.passthru.phonewaveSource.rev == inputs.nx809j-phonewave.rev
        ) "asama: speechd is not built from the Phonewave that mountainous pins";
        assert lib.assertMsg (lib.elem speechd c.services.dbus.packages)
          "asama: speechd is not in services.dbus.packages; org.denialwm.Speech would not activate";
        assert lib.assertMsg (names == [ "parakeet-v3" "moonshine-medium" ])
          "asama: the speech stack is not Parakeet v3 then Moonshine Medium (got ${toString names})";
        assert lib.assertMsg (lib.elem speechd c.systemd.packages)
          "asama: speechd is not in systemd.packages; its user unit is missing";
        asama.pkgs.runCommand "asama-speechd" { } ''
          set -eu
          s=${speechd}
          grep -qx 'Name=org.denialwm.Speech' $s/share/dbus-1/services/org.denialwm.Speech.service
          grep -qF "Exec=$s/bin/speechd" $s/share/dbus-1/services/org.denialwm.Speech.service
          grep -qx 'BusName=org.denialwm.Speech' $s/share/systemd/user/speechd.service
          grep -qF ${c.services.pipewire.package}/bin $s/bin/speechd
          grep -qF 'interface name="org.denialwm.Speech1"' $s/share/dbus-1/interfaces/org.denialwm.Speech1.xml
          # Moonshine Medium is the only model in the system; every other
          # model is the user's download (speechd's catalogue).
          test -s ${speechd.passthru.moonshine-models}/medium-streaming-en/encoder.ort
          test ! -e ${speechd.passthru.moonshine-models}/small-streaming-en
          test -e $s/lib/speechd/libspeechd-whisper.so
          # The default model is a complete folder in the store.
          # (the etc file brings its referenced model folder into the sandbox)
          p=$(sed -n 's/^model_dir = "\(.*\)"$/\1/p' ${c.environment.etc."xdg/speechd/engines.toml".source} | head -1)
          grep -qx 'engine = "sherpa"' $p/model.toml
          test -s $p/encoder.int8.onnx
          test -s $p/tokens.txt
          test -e ${speechd.passthru.moonshine-voice}/lib/libmoonshine.so
          touch $out
        '';
    };
}
