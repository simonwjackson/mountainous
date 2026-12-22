# Denial will own org.gnome.keyring.SystemPrompter. The GNOME module
# would also register gcr's prompter and enable the login PAM hook.
{ pkgs, ... }:
{
  # Publish only the standard session service, not GNOME's portal or
  # autostart entries. Its packaged Exec uses the NixOS wrapper below.
  services.dbus.packages = [
    (pkgs.runCommand "denial-secret-service" { } ''
      dir=share/dbus-1/services
      mkdir -p "$out/$dir"
      ln -s ${pkgs.gnome-keyring}/$dir/org.freedesktop.secrets.service "$out/$dir/"
    '')
  ];
  security.wrappers.gnome-keyring-daemon = {
    owner = "root";
    group = "root";
    capabilities = "cap_ipc_lock=ep";
    source = "${pkgs.gnome-keyring}/bin/gnome-keyring-daemon";
  };
}
