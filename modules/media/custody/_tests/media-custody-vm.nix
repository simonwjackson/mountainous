{ pkgs, plugin, scryer }:
let
  scripts = pkgs.runCommand "custody-vm-scripts" { } ''
    mkdir $out
    cp ${./media-custody-vm.py} $out/probe.py
    cp ${./media_custody_native.py} $out/media_custody_native.py
    cp ${../../../../scripts/media-scryer-common.py} $out/common.py
  '';
in
pkgs.testers.runNixOSTest {
  name = "media-custody-activation";
  nodes.machine = { lib, ... }: {
    imports = [ (import ./media-custody-activation.nix { inherit lib pkgs plugin; }) ];
    virtualisation = { memorySize = 2048; cores = 2; vlans = [ ]; };
    environment.etc."custody-vm-only".text = "disposable";
    environment.systemPackages = [ pkgs.python3 scryer ];
    users.groups.jellyfin = { };
    users.users.jellyfin = { isSystemUser = true; group = "jellyfin"; };
    # Only the initiating process is a test driver. Use the real UID, socket,
    # accepted service, private credentials, native API and recovery unit.
    systemd.services.jellyfin.serviceConfig = {
      User = "jellyfin";
      StateDirectory = "jellyfin";
      Type = "oneshot";
      ExecStart = "${pkgs.python3}/bin/python3 ${scripts}/probe.py peer";
      TimeoutStartSec = 25;
    };
    systemd.timers.media-custody-recover = {
      wantedBy = lib.mkForce [ ];
      timerConfig = {
        OnBootSec = lib.mkForce "1s";
        OnUnitInactiveSec = lib.mkForce "3s";
        AccuracySec = "100ms";
      };
    };
  };
  testScript = ''
    machine.start()
    machine.wait_for_unit("multi-user.target")
    try:
        print(machine.succeed("timeout 150 python3 ${scripts}/probe.py run", timeout=165))
    finally:
        print(machine.succeed("journalctl -b -u 'media-custody*' -u jellyfin --no-pager -n 40"))
  '';
}
