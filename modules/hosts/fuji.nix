# Oracle Cloud Ampere A1 VM (aarch64), on the permafrost layer: the chat
# server, where Forgerie and its agents run (since 2026-12-26). It builds
# nothing since 2026-12-25 (Simon: "Fuji stops being a builder now"); until
# then it was the fleet's main ARM builder. See docs/plans/fuji-permafrost.md.
let
  hostKey = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIMKdNZb6qncSHcALFxtzADCDSEt+03VLhRQmNSn+rHa2";
in
{
  # Its identity as a build client: it sends every build away.
  fleet.hostKeys.fuji = hostKey;

  # The agents of the chat server sign in to the builders with it.
  fleet.agentKeys = [ "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAINDzqhOonn70cDXLTn2/habmYo6N1lzLzu2HqwlC6s/W agents@fuji" ];

  nixos.hosts.fuji = {
    system = "aarch64-linux";
    layers = [
      "server"
      "permafrost"
      "oracle-vm"
      "send-builds"
      "store-room"
      # Forgerie's agents, in an account without root.
      "chat-server"
      "user-manager"
      # What they delete by mistake comes back from these two.
      "home-snapshots"
      "home-copy"
      "rsync-guard"
    ];
    module = {
      # The Oracle boot volume, by WWN.
      mountainous.permafrost.device = "/dev/disk/by-id/scsi-360dcd7caf93c46798175207d39b51cf7";
    };
  };
}
