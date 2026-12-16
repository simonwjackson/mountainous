# The game-mode slider's user service (nixos-nx809j, hardware controls)
# runs only in simon's session.
{ ... }:
{
  systemd.user.services.nx809j-slider.unitConfig.ConditionUser = "simon";
}
