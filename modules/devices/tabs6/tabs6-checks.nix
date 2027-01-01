# What rokko must keep through an update: Perpetua with the sound fix, and a
# boot that accepts itself or goes back to LAST KNOWN GOOD.
{ config, lib, inputs, ... }:
let
  rokko = config.flake.nixosConfigurations.rokko;
  c = rokko.config;
in
{
  perSystem = { pkgs, system, ... }: lib.optionalAttrs (system == "x86_64-linux") {
    checks.tabs6-system =
      assert c.boot.kernelPackages.kernel.version == "7.4.0";
      # Kernel, modules and device tree come from one build.
      # The thermistors are an overlay on that device tree.
      assert c.hardware.deviceTree.dtbSource == "${c.boot.kernelPackages.kernel}/dtbs";
      # Nothing raises the charge current without looking at the battery.
      assert lib.hasInfix "/bin/tabs6-charged" c.systemd.services.tabs6-charge.serviceConfig.ExecStart;
      assert c.systemd.services.tabs6-charge.serviceConfig.WatchdogSec == 60;
      assert lib.hasInfix "options qcom_iris allow_fw_boot=1" c.boot.extraModprobeConfig;
      assert c.system.boot.loader.kernelFile == "Image";
      assert !c.boot.initrd.enable && !c.tabs6.placeholderKernel;
      assert c.systemd.settings.Manager.RebootWatchdogSec == "30s";
      assert lib.elem "multi-user.target" c.systemd.services.tabs6-boot-good.wantedBy;
      assert lib.all (unit: c.systemd.services ? ${lib.removeSuffix ".service" unit}) c.tabs6.bootGood.units;
      assert lib.elem "ramoops.mem_name=oops" c.boot.kernelParams && c.boot.consoleLogLevel == 4;
      # A start that hangs or dies leaves its trace, from the first unit on.
      assert lib.elem "sysinit.target" c.systemd.services.tabs6-start-trace.wantedBy;
      assert !c.systemd.services.tabs6-start-trace.unitConfig.DefaultDependencies;
      assert lib.elem "panic=10" c.boot.kernelParams;
      # Wi-Fi stops before the modem, or the last writes do not reach flash.
      assert lib.elem "NetworkManager.service" c.systemd.services.rmtfs.before;
      pkgs.runCommand "tabs6-system" { } "touch $out";

    checks.tabs6-video-decoder = pkgs.runCommand "tabs6-video-decoder" { } ''
      bash ${./_lib/tabs6/tests/video-decoder.sh} ${
        pkgs.writeText "video-decoder" c.systemd.services.tabs6-video-decoder.script
      }
      touch $out
    '';

    checks.tabs6-sensors = import ./_lib/tabs6/sensors/test.nix { inherit pkgs; inherit inputs; };

    checks.tabs6-charger = import ./_lib/tabs6/charger/check.nix { inherit pkgs; };

    checks.tabs6-charge-watchdog = import ./_lib/tabs6/charger/watchdog-test.nix {
      inherit pkgs;
      inherit (c.systemd.services.tabs6-charge) serviceConfig;
    };

    checks.tabs6-start-trace = import ./_lib/tabs6/start-trace/test.nix { inherit pkgs; };

    checks.tabs6-boot-acceptance = import ./_lib/tabs6/tests/boot-acceptance.nix {
      inherit pkgs;
      tabs6-esp = pkgs.callPackage "${config.nixos.hosts.rokko.korriGuest}/nix/devices/tabs6/esp/package.nix" { };
      assessment = pkgs.writeText "tabs6-boot-good" c.systemd.services.tabs6-boot-good.script;
    };
  };
}
