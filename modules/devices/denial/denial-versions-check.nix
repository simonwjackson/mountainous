# All Denial devices run the same version, by design (Simon, 2026-12-25).
# Denial, its shell, Settings, the Polkit agent and the shared apps come from
# modules/devices/denial/_session/denial/device.nix, on every device. This
# fails when one of them has another version, another build or none, and when
# a device runs Denial without that module.
#
# The shell is the one part that differs in its build: only asama and daisen
# have Power. So the shell is compared by its source and version. The screen
# recorder is too: only daisen's has screen-record-hardware.patch.
{ config, self, ... }:
let
  topConfig = config;
in
{
  perSystem =
    { pkgs, lib, ... }:
    let
      devices = [
        "asama"
        "daisen"
        "rokko"
      ];
      config = host: self.nixosConfigurations.${host}.config;
      installed =
        host: pname:
        lib.filter (p: (p.pname or "") == pname) (config host).environment.systemPackages;
      build = drv: "${drv.version or "?"} ${builtins.unsafeDiscardStringContext drv.drvPath}";
      # The part's identity on a device, or why it has none.
      only =
        host: pname:
        let
          found = lib.unique (map build (installed host pname));
        in
        if lib.length found == 1 then lib.head found else "installed ${toString (lib.length found)} times";
      parts = {
        "Denial" = host: (config host).mountainous.denialDevice.denial.version;
        "the compositor" = host: build (config host).mountainous.denialDevice.denial.compositor;
        "the portal" = host: build (config host).mountainous.denialDevice.denial.portal;
        "the shell" =
          host:
          let
            inherit ((config host).mountainous.denialDevice.denial) shell;
          in
          "${shell.version} ${builtins.unsafeDiscardStringContext "${shell.src or ""}"}";
        "Settings" = host: build (config host).mountainous.denialDevice.denial.settings;
        "screen-record" =
          host:
          let
            found = installed host "screen-record";
            recorder = lib.head found;
          in
          if lib.length found != 1 then
            "installed ${toString (lib.length found)} times"
          else
            "${recorder.version} ${recorder.phonewaveSource.rev} ${toString recorder.ffmpeg}";
        "the Polkit agent" = host: build (config host).mountainous.denialDevice.denial.polkitAgent;
      }
      // lib.genAttrs [
        "denial-markup"
        "denial-tasks"
        "denial-clip"
        "denial-sounds"
        "vector5"
      ] (pname: host: only host pname);
      # Installed hosts that run Denial, by the package or by the module. The
      # design guest asama-vm is no device: it runs upstream's own flake.
      running = lib.filter (
        host: (config host).mountainous ? denialDevice || installed host "denial" != [ ]
      ) (lib.attrNames topConfig.nixos.enrolledHosts);
      reference = lib.head devices;
      problems =
        lib.optional (running != devices)
          "the hosts with Denial are ${toString running}, but this check compares ${toString devices}"
        ++ lib.concatMap (
          host:
          let
            inherit ((config host).mountainous.denialDevice.denial) shell;
            power = lib.elem host [ "asama" "daisen" ];
          in
          lib.optional (
            (config host).mountainous.denialDevice.powerTile != power
            || ((config host).systemd.services ? power-limits) != power
            || lib.elem "power" shell.pluginNames != power
            || lib.elem "silent_mode" shell.pluginNames
            || (shell.patches or [ ]) != [ ]
          ) "${host}: Power and its service belong on asama and daisen only"
          ++ lib.optional (
            (config host).mountainous.denialDevice.hardwareScreenRecording != (host == "daisen")
          ) "${host}: only daisen records the screen with the chip's encoder"
          ++ lib.concatLists (
            lib.mapAttrsToList (
              part: of:
              lib.optional (of host != of reference)
                "${part} differs: ${host} has ${of host}, ${reference} has ${of reference}"
            ) parts
          )
          ++
            lib.optional (lib.unique (map build (installed host "denial")) != [ (build (config host).mountainous.denialDevice.denial) ])
              "${host} does not install the Denial of device.nix, or installs another beside it"
        ) devices;
    in
    {
      checks.denial-versions =
        if problems == [ ] then
          pkgs.runCommand "denial-versions" { } "touch $out"
        else
          throw "denial-versions:\n  ${lib.concatStringsSep "\n  " problems}";
    };
}
