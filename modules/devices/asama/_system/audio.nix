# Audio is nixos-nx809j's (UCM, topology, the audio PD, PipeWire). Only
# simon's user manager runs PipeWire, WirePlumber and braun's webcams: root's
# manager on an SSH login would open the card first, and a second copy of
# braun-loopback fights over the devices. The output and input policy is
# ./audio-policy.nix.
{ ... }:
{
  systemd.user.services.pipewire.unitConfig.ConditionUser = "simon";
  systemd.user.services.wireplumber.unitConfig.ConditionUser = "simon";
  systemd.user.services.pipewire-pulse.unitConfig.ConditionUser = "simon";
  systemd.user.services.braun-loopback.unitConfig.ConditionUser = "simon";
}
