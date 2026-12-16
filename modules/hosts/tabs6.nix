{ inputs, ... }:
{
  # The Samsung Galaxy Tab S6 (SM-T860), until 2026-12-15 a dedicated Korri
  # device built from korri nix/devices/tabs6. Denial is the desktop and
  # Korri runs as one window in it (Korri ADR 0124), as on asama.
  #
  # Enrolled 2026-12-15: its own SSH host key (keystore tabs6/, the key the
  # tablet already had) reads the fleet secrets, and it is a build client of
  # the federation (fuji, yari), like asama.
  #
  # Rollback: `tabs6-esp rollback` on the tablet, or volume-down at power-on
  # and LAST KNOWN GOOD, boots the dedicated Korri system again.
  # Its build-client identity, so it can send work to fuji and yari.
  fleet.hostKeys.tabs6 = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIGbLRiVCaUUKd3NDgUIHiNJmyepsb6pNUPUGhkV90r6T";

  nixos.hosts.tabs6 = {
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

        # A build client of the federation with no local jobs, as asama: the
        # tablet never builds. Korri's device policy turns the federation off
        # and forces empty builders (mkForce, priority 50); the host wins.
        mountainous.federation.client = lib.mkForce true;
        nix.distributedBuilds = lib.mkOverride 40 true;
        nix.settings.builders = lib.mkOverride 40 "@/etc/nix/machines";
        nix.settings.max-jobs = lib.mkForce 0;
        i18n.supportedLocales = lib.mkForce [
          "C.UTF-8/UTF-8"
          "en_US.UTF-8/UTF-8"
        ];
      };
  };
}
