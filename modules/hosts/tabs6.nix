{ inputs, ... }:
{
  # The Samsung Galaxy Tab S6 (SM-T860), until 2026-12-15 a dedicated Korri
  # device built from korri nix/devices/tabs6. Denial is the desktop and
  # Korri runs as one window in it (Korri ADR 0124), as on asama.
  #
  # Not enrolled yet: the tablet holds no fleet secrets and is no build
  # client. Enrol it (its host key in .sops.yaml and fleet.hostKeys) once
  # Denial and nested Korri have proven themselves.
  #
  # Rollback: `tabs6-esp rollback` on the tablet, or volume-down at power-on
  # and LAST KNOWN GOOD, boots the dedicated Korri system again.
  nixos.hosts.tabs6 = {
    enrolled = false;
    system = "aarch64-linux";
    # Korri's nixpkgs: the pin the board and the product were proven on.
    nixpkgs = inputs.korri-asama.inputs.nixpkgs;
    layers = [
      "tabs6"
      # Korri as one window in Denial (Korri ADR 0124, modules/korri-nested.nix).
      "korri-guest"
      "korri-nested"
      "korri-nested-host"
    ];
    module =
      { lib, pkgs, ... }:
      {
        # Korri's account keeps UID 1000, which it has held on this tablet
        # since 2026-11-18: its state stays its own, and the dedicated Korri
        # system in LAST KNOWN GOOD still finds it. simon takes 1001.
        services.korriProduct.runtimeAccount.uid = lib.mkForce 1000;
        users.users.simon.uid = lib.mkForce 1001;

        # Keep what the dedicated Korri system runs, so a switch between the
        # two changes as little as possible.
        system.stateVersion = lib.mkForce "25.11";
        services.dbus.implementation = lib.mkForce "dbus";
        services.korri.bootSplash.enable = lib.mkForce false;
        specialisation = lib.mkForce { };

        # The board's own Linux firmware lives in /lib/firmware (Korri's
        # deploy tool), never in the closure; and there is no initrd.
        hardware.enableRedistributableFirmware = lib.mkForce false;
        boot.loader.systemd-boot.enable = lib.mkForce false;
        boot.loader.efi.canTouchEfiVariables = lib.mkForce false;

        # A trial boot is good once the ways in are up: the fleet's sshd
        # (22), Korri's SSH plugin (2222), NetworkManager and korrid.
        tabs6.bootGood.units = lib.mkForce [
          "sshd.service"
          "NetworkManager.service"
          "korrid.service"
        ];

        # Never a build client until enrolled; the tablet itself never builds.
        mountainous.federation.client = lib.mkForce false;
        # Beszel reads its token from the host's own secrets (enrolment).
        mountainous.beszel.enable = false;
        nix.settings.max-jobs = lib.mkForce 0;
        i18n.supportedLocales = lib.mkForce [
          "C.UTF-8/UTF-8"
          "en_US.UTF-8/UTF-8"
        ];
      };
  };
}
