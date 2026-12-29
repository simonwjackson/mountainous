# For a host that had the password vault and must not run it any more.
#
# Leaving the `vault` layer takes the units out of the new system only. The
# host still has the vault's old files, and its older generations still start
# the server and join the tailnet as `vault`: then two servers answer at one
# address, and what somebody saves in the old one is lost. So the units are
# masked in /etc/systemd/system.control, which no generation writes and which
# goes before the units of every generation.
#
# It cannot help before this configuration has been switched to once: see the
# runbook, "Unzen comes back". The old files stay where they are.
#
# To give the host the vault again: take this layer away, and delete the masks.
{ config, self, ... }:
let
  hosts = config.nixos.hosts;
  layer = "vault-away";
  control = "/etc/systemd/system.control";
  units = [
    "vaultwarden.service"
    "tsnet-proxy-vault.service"
    "restic-backups-vault.service"
    "restic-backups-vault.timer"
  ];
  masks = [
    "d ${control} 0755 root root -"
  ]
  ++ map (unit: "L+ ${control}/${unit} - - - - /dev/null") units;
in
{
  nixos.modules.${layer} = {
    systemd.tmpfiles.rules = masks;
  };

  perSystem =
    { pkgs, lib, ... }:
    let
      problems = lib.concatLists (
        lib.mapAttrsToList (
          host: _:
          let
            c = self.nixosConfigurations.${host}.config;
            want = ok: msg: lib.optional (!ok) "${host}: ${msg}";
          in
          want (!c.services.vaultwarden.enable) "still runs the vault's server"
          ++ want (!(c.mountainous.tailnetNames or { } ? vault)) "still joins the tailnet as `vault`"
          ++ want (!(c.services.restic.backups ? vault)) "still sends backups of the vault"
          ++ want (!c.system.etc.overlay.enable) "forgets the masks at a restart"
          ++ want (c.fileSystems."/".fsType != "tmpfs") "forgets the masks at a restart"
        ) (lib.filterAttrs (_: h: lib.elem layer h.layers) hosts)
      );
      # What the generations from before have.
      old = {
        systemd.services = lib.genAttrs [ "vaultwarden" "tsnet-proxy-vault" "restic-backups-vault" ] (_: {
          wantedBy = [ "multi-user.target" ];
          serviceConfig.ExecStart = "${pkgs.coreutils}/bin/sleep infinity";
        });
        systemd.timers.restic-backups-vault = {
          wantedBy = [ "timers.target" ];
          timerConfig.OnCalendar = "hourly";
        };
      };
    in
    {
      checks.${layer} =
        if problems != [ ] then
          throw "${layer}:\n  ${lib.concatStringsSep "\n  " problems}"
        else
          # The old generation boots again and must not start the old server:
          # with the masks, and with the kernel's words from the runbook.
          pkgs.testers.runNixOSTest {
            name = layer;
            nodes.words.imports = [ old ];
            nodes.words.boot.kernelParams = map (unit: "systemd.mask=${unit}") units;
            nodes.machine.imports = [ old ];
            testScript = ''
              units = "${lib.concatStringsSep " " units}".split()
              start_all()
              words.wait_for_unit("multi-user.target")
              for unit in units:
                  words.fail(f"systemctl is-active {unit}")
              machine.wait_for_unit("multi-user.target")
              for unit in units:
                  machine.succeed(f"systemctl is-active {unit}")
              machine.succeed("systemd-tmpfiles --create ${pkgs.writeText "masks" (lib.concatLines masks)}")
              machine.succeed("sync")
              machine.shutdown()
              machine.start()
              machine.wait_for_unit("multi-user.target")
              for unit in units:
                  machine.fail(f"systemctl is-active {unit}")
                  assert "masked" in machine.execute(f"systemctl is-enabled {unit}")[1]
            '';
          };
    };
}
