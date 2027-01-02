# What rokko must keep through an update: Perpetua with the sound fix, and a
# boot that accepts itself or goes back to LAST KNOWN GOOD.
{ config, inputs, lib, ... }:
let
  rokko = config.flake.nixosConfigurations.rokko;
  c = rokko.config;
  # The same system with the kernel's charger.
  k = (rokko.extendModules { modules = [ { tabs6.kernelCharger = lib.mkForce true; } ]; }).config;
  blocked = config: lib.hasInfix "install sm5705_charger" config.boot.extraModprobeConfig;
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
      # The program or the driver, never both, and no kernel build between them.
      assert !c.tabs6.kernelCharger && blocked c && !(blocked k);
      assert lib.all (x: lib.elem "sm5705_charger" x.boot.blacklistedKernelModules) [ c k ];
      assert !(lib.hasInfix "tabs6-charged" (toString k.systemd.services.tabs6-charge.serviceConfig.ExecStart));
      assert !(k.systemd.services.tabs6-charge.serviceConfig ? ExecStopPost);
      assert k.boot.kernelPackages.kernel.outPath == c.boot.kernelPackages.kernel.outPath;
      # Another start ends the boot votes, not every start (rokko-try).
      assert !(lib.any (lib.hasInfix "drop_boot_votes") c.boot.kernelParams);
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

    checks.tabs6-spen = import ./_lib/tabs6/spen/check.nix {
      inherit pkgs;
      source = inputs.gts6-perpetua;
    };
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
      rokko-try = pkgs.writeShellScriptBin "rokko-try" (builtins.readFile ./_lib/tabs6/rokko-try.sh);
      assessment = pkgs.writeText "tabs6-boot-good" c.systemd.services.tabs6-boot-good.script;
    };
  };
}
