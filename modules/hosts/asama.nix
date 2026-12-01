{ inputs, ... }:
{
  # The Nubia RedMagic 11 Pro (docs/asama.md). Enrolled 2026-12-01: its own
  # SSH host key (keystore asama/) reads the fleet secrets. Built from
  # Korri's nixpkgs, the pin its kernel and boot chain were proven on.
  nixos.hosts.asama = {
    system = "aarch64-linux";
    nixpkgs = inputs.korri.inputs.nixpkgs;
    # The phone's own layer and Simon's keyboard remap for the docked and
    # Bluetooth keyboards. `phone` and `denial` assume the Korri product and
    # Denial built from source (x86_64-only); the `nx809j` layer brings
    # Denial's own aarch64 packages. `desktop-shared` would change the
    # initrd (Plymouth): a later, cable-in step.
    layers = [
      "nx809j"
      "kanata"
      # Pure Maps and OSM Scout Server (modules/maps.nix).
      "maps"
    ];
  };
}
