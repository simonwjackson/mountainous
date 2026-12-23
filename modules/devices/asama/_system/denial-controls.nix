# The game-mode slider's user service (nixos-nx809j, hardware controls)
# runs only in simon's session, and flips Silent mode (Simon, 2026-12-19):
# each move of the slider inverts the fan mode, whichever way it moves, so
# the slider, the quick-settings tile and the status-bar mark share one
# state (nixos-nx809j fan-mode.nix, docs/decisions/asama-heat.md). A
# ~/.config/denial/slider.json with another action still wins.
{ ... }:
{
  systemd.user.services.nx809j-slider.unitConfig.ConditionUser = "simon";
  hardware.nx809j.slider.action = "silent-mode";
  # The slider's user service runs outside the login session, where polkit's
  # active-session rule does not reach.
  hardware.nx809j.fanMode.users = [ "simon" ];
}
