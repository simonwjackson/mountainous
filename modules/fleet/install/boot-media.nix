{
  # The two pre-hostname installs have disk-main labels. Renaming the disk or
  # dropping its BIOS boot partition would break CSM recovery.
  nixos.modules.legacy-boot-disk.mountainous.disk = {
    name = "main";
    biosBoot = true;
  };

  # Both Galaxy Book installations use a passphrase. Only root is encrypted;
  # the boot loader must read the ESP before the operator unlocks the disk.
  nixos.modules.encrypted-root.mountainous.disk.encrypt = true;
}
