# Every Denial device starts in Acceptance, Simon's theme (Simon,
# 2026-12-25: "All should run acceptance"; lib/nx809j/system/denial-settings.nix
# lays lib/nx809j/system/denial/acceptance-look.json under each device's
# settings). A Denial device is a host with Denial's settings module or with
# programs.denial; each must install defaults whose theme is Acceptance's.
#
# Left out: asama-vm, the design test VM. It runs upstream's denial package
# (programs.denial), which has no theme layer to compile Acceptance into.
{ self, ... }:
{
  perSystem =
    { pkgs, lib, ... }:
    let
      theme = "design-language";
      exempt = [ "asama-vm" ];
      hosts = lib.attrNames self.nixosConfigurations;
      isDenial =
        host:
        let
          system = self.nixosConfigurations.${host};
        in
        (system.options.mountainous.nx809j.denial.settingsDefaults or null) != null
        || (system.config.programs.denial.enable or false);
      devices = lib.filter (host: isDenial host && !(lib.elem host exempt)) hosts;
      ok =
        host:
        let
          denial = self.nixosConfigurations.${host}.config.mountainous.nx809j.denial or { };
          defaults = if (denial.settingsDefaults or null) == null then { } else denial.effectiveDefaults;
        in
        assert lib.assertMsg ((defaults.appearance.theme or null) == theme)
          "${host}: a Denial device whose settings defaults do not pick Acceptance (appearance.theme \"${theme}\"); import lib/nx809j/system/denial-settings.nix and set mountainous.nx809j.denial.settingsDefaults";
        true;
    in
    {
      checks.denial-acceptance =
        assert lib.assertMsg (lib.elem "asama" devices && lib.elem "tabs6" devices)
          "denial-acceptance no longer finds asama and tabs6 as Denial devices: ${toString devices}";
        assert lib.all ok devices;
        pkgs.runCommand "denial-acceptance" { } "echo ${lib.escapeShellArg (toString devices)} > $out";
    };
}
