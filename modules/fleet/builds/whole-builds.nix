# On a machine that builds, a Nix build counts whole or not at all.
#
# When memory runs out, the kernel ends one process of a build. The shell around it goes on, and `if tool; then yes; else NO`
# gives the wrong result with exit code 0, valid in the store and offered to the fleet. _whole/whole.py refuses such a result.
#
# A restart or an update of nix-daemon does not cut a build off: KillMode=process ends only the main process.
let
  # `slice`: where nix-daemon runs.
  whole =
    slice:
    { pkgs, ... }:
    let
      hooks = import ./_whole { inherit pkgs; };
    in
    {
      nix.settings.pre-build-hook = "${hooks.before}";
      nix.settings.post-build-hook = "${hooks.after}";
      # Results that nobody has judged, since the hook or the machine ended just then.
      systemd.services.nix-daemon.serviceConfig.ExecStartPre = [
        "-${hooks.sweep "/${slice}/nix-daemon.service"}"
      ];
    };
in
{
  # The layer of the machines whose Nix builds have a cap on their memory (modules/fleet/launch).
  nixos.modules.launch =
    {
      config,
      lib,
      pkgs,
      ...
    }:
    lib.mkIf config.mountainous.launch.builds (whole "builds.slice" { inherit pkgs; });

  perSystem =
    { pkgs, lib, ... }:
    {
      checks.whole-builds-vm = lib.mkIf pkgs.stdenv.hostPlatform.isx86_64 (
        import ./_tests/whole-builds-vm.nix {
          inherit pkgs;
          whole = whole "system.slice";
        }
      );
    };
}
