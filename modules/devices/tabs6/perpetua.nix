# Opt in by building .#rokko-perpetua-system. Never register a second fleet host.
{ config, lib, inputs, ... }:
let
  trial = config.flake.nixosConfigurations.rokko.extendModules {
    modules = [
      ./_lib/tabs6/manual-trial.nix
      ({ pkgs, ... }: let
        kernel = import ./_lib/tabs6/perpetua.nix {
          inherit inputs;
          pkgs = import pkgs.path { system = "x86_64-linux"; };
        };
      in {
        # Korri forces its own kernel at priority 50. Retain the board module,
        # including its Iris option, ESP install hook and boot counter.
        boot.kernelPackages = lib.mkOverride 40 (pkgs.linuxPackagesFor kernel);
        # NixOS infers bzImage from the build platform, not the arm64 target.
        system.boot.loader.kernelFile = lib.mkForce "Image";
        services.korriProduct.kernel.overrideReason = lib.mkForce
          "Manual SM-T860 trial of Perpetua 7.4.0 with Korri's product configuration.";
      })
    ];
  };
  c = trial.config;
in {
  perSystem = { system, ... }: lib.optionalAttrs (system == "x86_64-linux") {
    packages.rokko-perpetua-system =
      assert lib.hasInfix "options qcom_iris allow_fw_boot=1" c.boot.extraModprobeConfig;
      assert c.systemd.settings.Manager.RebootWatchdogSec == "30s";
      assert c.system.boot.loader.kernelFile == "Image";
      assert !c.boot.initrd.enable && !c.tabs6.placeholderKernel;
      assert lib.elem "tabs6-accept-trial.service" c.tabs6.bootGood.units;
      c.system.build.toplevel;
  };
}
