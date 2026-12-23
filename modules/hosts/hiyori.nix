# The USB stick.
#
# hiyori is a real, writable NixOS install that happens to sit on removable
# media. You boot it, SSH in, `nixos-rebuild switch`, and the change is still
# there after a reboot. The host machine's internal disk is never touched.
#
# It carries the galaxy-book3 layer because that is the machine it is used on.
# This stick can boot elsewhere, but its graphics and input are tuned for the
# Samsung hardware.
#
# Everything above the disk is shared with summit. If the two ever disagree
# about the desktop, the difference is a bug in a layer, not in this file.
{
  # A USB stick: it sends builds and never builds itself (see module).
  fleet.hostKeys.hiyori = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIN6PZlpH4t+PXDhdXg5JNhbnJ9tdNmcb0U7AnbKVLF47";

  nixos.hosts.hiyori = {
    system = "x86_64-linux";
    layers = [
      "desktop"
      "desktop-shared"
      # Simon's keyboard remap (modules/desktop/kanata/kanata.nix).
      "kanata"
      "disk"
      "legacy-boot-disk"
      "encrypted-root"
      "portable"
      "galaxy-book3"
    ];

    module = {
      # /dev/sdi is where the stick appears on the workstation that builds it.
      # The installed system never reads this; it finds its filesystems
      # through /dev/disk/by-partlabel/.
      mountainous.disk.device = "/dev/sdi";

      # Builds would wear the stick and fill its RAM: every build goes to the
      # fleet's builders. With none reachable, a build fails; cached paths
      # still download.
      nix.settings.max-jobs = 0;
    };
  };
}
