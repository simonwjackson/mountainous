{ inputs, ... }:
{
  # The Samsung Galaxy Tab S6 (SM-T860), until 2026-12-15 a dedicated Korri
  # device built from korri nix/devices/tabs6. Denial is the desktop and
  # Korri runs as one window in it (Korri ADR 0124), as on asama.
  #
  # Enrolled 2026-12-15: its own SSH host key (keystore tabs6/, the key the
  # tablet already had) reads the fleet secrets, and it is a build client of
  # the federation, like asama.
  #
  # It runs Perpetua 7.4.0 (Simon, 2026-12-31). Rollback: `tabs6-esp rollback`
  # on the tablet, or volume-down at power-on and LAST KNOWN GOOD, boots Korri
  # 7.3.4 again (docs/operations/rokko-perpetua.md).
  # Its build-client identity, so it can send work to the builders.
  fleet.hostKeys.rokko = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIGbLRiVCaUUKd3NDgUIHiNJmyepsb6pNUPUGhkV90r6T";

  nixos.hosts.rokko = {
    system = "aarch64-linux";
    # Korri's nixpkgs: the pin the board and the product were proven on.
    nixpkgs = inputs.korri-rokko.inputs.nixpkgs;
    korriGuest = import ../devices/tabs6/_lib/tabs6/korri-cross.nix {
      korri = inputs.korri-rokko;
      previous = inputs.korri-asama;
    };
    layers = [
      "tabs6"
      # Korri as one window in Denial (Korri ADR 0124, modules/devices/korri/korri-nested.nix).
      "remote-builds"
      "korri-guest"
      "korri-nested"
      "korri-nested-host"
    ];
    module =
      { lib, ... }:
      {
        # Override the board module’s fixed hostname, not its hardware name.
        networking.hostName = lib.mkForce "rokko";

        # Korri's account keeps UID 1000, which it has held on this tablet
        # since 2026-11-18: its state stays its own, and the dedicated Korri
        # system in LAST KNOWN GOOD still finds it. simon takes 1001.
        services.korriProduct.runtimeAccount.uid = lib.mkForce 1000;
        users.users.simon.uid = lib.mkForce 1001;

        # Keep what the dedicated Korri system runs, so a switch between the
        # two changes as little as possible.
        system.stateVersion = lib.mkForce "25.11";
        services.dbus.implementation = lib.mkForce "dbus";
        # The board's own Linux firmware lives in /lib/firmware (Korri's
        # deploy tool), never in the closure; and there is no initrd.
        hardware.enableRedistributableFirmware = lib.mkForce false;
        boot.loader.systemd-boot.enable = lib.mkForce false;
        boot.loader.efi.canTouchEfiVariables = lib.mkForce false;

        nix.settings.max-jobs = lib.mkForce 0;

        # Rotation alone; the light sensor is not proven (docs/operations/rokko-sensors.md).
        mountainous.tabs6.sensors.enable = true;
      };
  };
}
