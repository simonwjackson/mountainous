# The Samsung Galaxy Tab S9 Ultra Wi-Fi (SM-X910, SM8550): the `tabs9u` layer.
# Host daisen (modules/hosts/daisen.nix).
#
# The hardware support is the flake nixos-gts9uwifi: both kernels, the boot
# images, the TWRP installer, the switch hook, the panel, USB, Bluetooth and
# sound. This layer enables it and adds what is Simon's. docs/tabs9u.md has the
# state of the tablet, and the docs of the flake describe the hardware.
{
  config,
  lib,
  inputs,
  ...
}:
let
  flake = inputs.nixos-gts9uwifi;
  # The one host with this hardware.
  host = config.flake.nixosConfigurations.daisen.config;
  inherit (config.nixos.hosts.daisen) enrolled;
in
{
  nixos.modules.tabs9u =
    {
      config,
      lib,
      pkgs,
      ...
    }:
    {
      imports = [
        flake.nixosModules.default
        ../lib/tabs6/configuration.nix
      ];

      hardware.gts9uwifi.enable = true;

      # Korri's product chooses its own kernel.
      boot.kernelPackages = lib.mkForce (pkgs.linuxPackagesFor config.hardware.gts9uwifi.kernel.package);
      # Korri's host module reads the LSM list here. The tablet itself takes the
      # command line from its boot images, which have the same list.
      boot.kernelParams = [ "lsm=landlock,lockdown,yama,loadpin,safesetid,apparmor,bpf" ];

      # The fleet's own list has an RSA key too, which a first boot would make
      # before sshd may start. The installer brings this one.
      services.openssh.hostKeys = lib.mkForce [
        {
          type = "ed25519";
          path = "/etc/ssh/ssh_host_ed25519_key";
        }
      ];

      # The cable belongs to the flake (tabs9u-usb-gadget.service). Korri's product
      # brings its own gadget for the same port, so that one stays off. Its options
      # have no default.
      systemd.services.usb-gadget.enable = lib.mkForce false;
      services.korriProduct.usbGadget = {
        name = "tabs9u";
        inherit (config.hardware.gts9uwifi.usbGadget)
          product
          address
          hostMac
          deviceMac
          ;
      };
      # Korri's login on the serial port signs in without a password.
      systemd.services."serial-getty@ttyGS0".unitConfig.ConditionPathExists = "/run/tabs9u-enable-serial";
    };

  perSystem =
    { system, pkgs, ... }:
    let
      # Until the tablet is enrolled its system has no fleet secrets.
      whenEnrolled =
        name: zip:
        if enrolled then
          zip
        else
          pkgs.runCommand name { } ''
            echo "daisen is not enrolled, so this ZIP would install a system without fleet secrets."
            echo "Build it from the branch tabs9u-final, which sets enrolled = true (docs/tabs9u.md)."
            exit 1
          '';
      build = host.system.build.gts9uwifi;
    in
    lib.optionalAttrs (system == "x86_64-linux") {
      packages = {
        tabs9u-kernel = build.kernel;
        tabs9u-images = build.images;
        tabs9u-rootfs = build.rootImage;
        tabs9u-installer = whenEnrolled "tabs9u-erase-userdata.zip" build.installer;
        tabs9u-installer-linuxroot = whenEnrolled "tabs9u-erase-linuxroot.zip" build.installerLinuxroot;
        # nix run .#tabs9u-test-zip -- INSTALLER.zip
        tabs9u-test-zip = flake.packages.${system}.test-zip;
      };
      # The tests of the installer, the hook and the boot images are checks of the
      # flake. These two are about daisen.
      checks = {
        # Complete only on tabs9u-final: five secrets come with the enrolment.
        daisen-secret-keys = import ../lib/secret-keys-check.nix {
          inherit pkgs;
          name = "daisen";
          secrets = host.sops.secrets;
        };
        tabs9u-kernel-needs = import ../lib/kernel-needs-check.nix {
          inherit pkgs;
          name = "tabs9u";
          system = host;
        };
      };
    };
}
