# Every step of fuji-wipe on a throw-away disk: what it refuses, what it leaves behind.
{ pkgs, wipe }:
pkgs.testers.runNixOSTest {
  name = "fuji-wipe";
  nodes.machine = {
    virtualisation.emptyDiskImages = [ 40960 ];
    boot.supportedFilesystems = [ "btrfs" ];
    environment.systemPackages = [
      wipe
      pkgs.btrfs-progs
      pkgs.dosfstools
      pkgs.gptfdisk
      pkgs.squashfsTools
    ];
  };
  testScript = ''
    machine.wait_for_unit("multi-user.target")
    print(machine.succeed("bash ${./fuji-wipe.sh} 2>&1"))
  '';
}
