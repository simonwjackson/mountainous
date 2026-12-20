{ inputs, ... }:
{
  perSystem =
    { pkgs, system, ... }:
    let
      media = import inputs.nixpkgs-media { inherit system; };
      inherit (inputs.nix-extras.packages.${system}) scryer nzbfast;
    in
    inputs.nixpkgs.lib.optionalAttrs (system == "x86_64-linux") {
      checks.media-import-drill = pkgs.testers.runNixOSTest {
        name = "media-import-drill";
        nodes.machine = {
          environment.etc."import-drill-vm".text = "disposable";
          networking.useDHCP = false;
          systemd.coredump.enable = false;
          systemd.services.nscd.enable = false;
          virtualisation = {
            memorySize = 3072;
            diskSize = 6144;
            cores = 2;
            vlans = [ ];
          };
          environment.systemPackages = [
            pkgs.python3
            pkgs.ffmpeg-headless
            scryer
            nzbfast
            media.jellyfin
          ];
        };
        testScript = ''
          machine.start()
          machine.wait_for_unit("multi-user.target")
          machine.succeed("ip netns add vpn; ip -n vpn link set lo up")
          for fault in ("mid-copy", "full", "interrupt"):
              print(machine.succeed(
                  f"ulimit -c 0; PYTHONPATH=${./media-reliability} timeout 225 ip netns exec vpn python3 -u ${../tests/media-import-drill.py} {fault} </dev/null >&2",
                  timeout=250))
        '';
      };
    };
}
