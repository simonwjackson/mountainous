# One start of the pull request's kernel. Its tree has no driver for the USB-C
# controller and none for the video decoder, so their units stay out.
{ lib, ... }:
{
  # modprobe s2mm005: the module is not there. dwc3 stays the gadget, as the boot
  # unit sets it. Nothing can make the tablet a USB host.
  systemd.services.tabs6-typec-kernel-policy.enable = lib.mkForce false;
  # It follows the role that the s2mm005 sets.
  systemd.services.tabs6-typec-role-watch.enable = lib.mkForce false;
  systemd.services.tabs6-video-decoder.enable = lib.mkForce false;
  system.nixos.tags = [ "pull-request-kernel-2" ];
}
