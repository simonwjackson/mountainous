{ pkgs }:
let
  fixture = pkgs.runCommand "sole-writer-fixture" { } ''
    mkdir $out
    cp ${./media-scryer-sole-writer.py} $out/probe.py
    cp ${./sole_writer_migration.py} $out/sole_writer_migration.py
  '';
in
pkgs.testers.runNixOSTest {
  name = "media-scryer-sole-writer";
  nodes.machine = {
    virtualisation = {
      memorySize = 768;
      cores = 1;
      vlans = [ ];
    };
    environment.etc."sole-writer-vm-only".text = "disposable";
    users.groups.readers = { };
    users.users = pkgs.lib.genAttrs [ "custodian" "jellyfin" "importer" ] (_: {
      isSystemUser = true;
      group = "readers";
    });
    systemd.tmpfiles.rules = [
      "d /anchor 0750 custodian readers -"
      "d /staging 0750 importer readers -"
    ];
  };
  testScript = ''
    machine.wait_for_unit("multi-user.target", timeout=90)
    print(machine.succeed("timeout 30 ${pkgs.python3}/bin/python3 -EsB ${fixture}/probe.py", timeout=40))
  '';
}
