{ inputs, ... }:
{
  # The Nubia RedMagic 11 Pro (docs/asama.md). Not enrolled: no fleet
  # credentials on a phone yet. Built from Korri's nixpkgs, the pin its
  # kernel and boot chain were proven on.
  nixos.hosts.asama = {
    enrolled = false;
    system = "aarch64-linux";
    nixpkgs = inputs.korri.inputs.nixpkgs;
    # Only the phone's own layer for now. `phone` and `denial` assume the
    # Korri product and Denial built from source (x86_64-only); the
    # `nx809j` layer brings Denial's own aarch64 packages. `desktop-shared`
    # would change the initrd (Plymouth): a later, cable-in step.
    layers = [ "nx809j" ];
    # No Beszel device token before enrollment.
    module.mountainous.beszel.enable = false;
  };
}
