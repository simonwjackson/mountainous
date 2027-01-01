# The speaker sink closes after five minutes without sound. Korri's rule keeps it
# open for good once it has played, because the four CS35L41 amplifiers pop when
# they power up (tabs6 88f5b4e, 2026-11-17). An open sink keeps the amplifiers
# and the audio DSP awake, also with the screen off. So a pop can come back, at
# the first sound after five quiet minutes.
# WirePlumber applies the rules in order; this file's name comes after Korri's
# 51-tabs6-audio. Drop it when Korri's own value has changed.
{
  services.pipewire.wireplumber.extraConfig."53-tabs6-speaker-idle"."monitor.alsa.rules" = [
    {
      matches = [ { "node.name" = "~alsa_output.platform-sound.*"; } ];
      actions.update-props."session.suspend-timeout-seconds" = 300;
    }
  ];
}
