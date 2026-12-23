# Oracle Cloud Ampere A1 VM (aarch64): the fleet's main aarch64 builder, and
# nothing else.
#
# Ported from hosts/fuji on the `unified` branch, onto the permafrost layer.
# The operator chose which old services to keep on 2026-10-13: only the
# builder. Syncthing, the scheduled syncs, Borg and the hand-started game
# streaming were left behind. See docs/plans/fuji-permafrost.md.
let
  hostKey = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIMKdNZb6qncSHcALFxtzADCDSEt+03VLhRQmNSn+rHa2";
in
{
  # aarch64 builder. No /dev/kvm on Oracle's Ampere VMs.
  fleet.builders.fuji = {
    system = "aarch64-linux";
    cpus = 4;
    inherit hostKey;
  };
  fleet.hostKeys.fuji = hostKey;

  nixos.hosts.fuji = {
    system = "aarch64-linux";
    layers = [
      "server"
      "permafrost"
      "oracle-vm"
      "builder"
    ];
    module = {
      # The Oracle boot volume, by WWN.
      mountainous.permafrost.device = "/dev/disk/by-id/scsi-360dcd7caf93c46798175207d39b51cf7";

      # The `fuji-1` key from secrets/hosts/fuji.yaml.
      mountainous.builder.signingKey = true;
    };
  };
}
