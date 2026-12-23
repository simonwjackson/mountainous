# The Denial agent owns the prompter. The GNOME module would register
# gcr’s prompter and enable the login PAM hook.
#
# The lock PIN opens the keyring (denial#417): deniald hands each PIN that
# unlocked the session to the PAM service denial-pin, after the session
# opened. pam_exec with expose_authtok makes the PIN the PAM item
# pam_gnome_keyring reads (on its own, the module finds none); its program
# is true, by its full path (pam_exec runs it with no PATH), which gets
# the PIN on stdin and ignores it. The PIN reaches no argv, environment or
# log. The daemon must be running already, so a user unit starts it with
# the session; the module's auto_start would start a second one. Settings
# moves the keyring to the PIN when the user asks (nutus local/ai-settings).
{ pkgs, ... }:
{
  security.pam.services.denial-pin.text = ''
    auth optional ${pkgs.pam}/lib/security/pam_exec.so expose_authtok quiet ${pkgs.coreutils}/bin/true
    auth optional ${pkgs.gnome-keyring}/lib/security/pam_gnome_keyring.so
  '';
  # The Secret Service from the start of the session, for the PIN's hand-off.
  systemd.user.services.denial-secret-service = {
    description = "Start the Secret Service, so the lock PIN can open the keyring";
    wantedBy = [ "graphical-session.target" ];
    partOf = [ "graphical-session.target" ];
    after = [ "dbus.socket" ];
    serviceConfig = {
      Type = "oneshot";
      RemainAfterExit = true;
      ExecStart = "${pkgs.systemd}/bin/busctl --user call org.freedesktop.DBus /org/freedesktop/DBus org.freedesktop.DBus StartServiceByName su org.freedesktop.secrets 0";
    };
  };
  # Publish only the standard session service, not GNOME's portal or
  # autostart entries. Its packaged Exec uses the NixOS wrapper below.
  services.dbus.packages = [
    (pkgs.runCommand "denial-secret-service" { } ''
      dir=share/dbus-1/services
      mkdir -p "$out/$dir"
      ln -s ${pkgs.gnome-keyring}/$dir/org.freedesktop.secrets.service "$out/$dir/"
      cat > "$out/$dir/org.gnome.keyring.SystemPrompter.service" <<EOF
      [D-BUS Service]
      Name=org.gnome.keyring.SystemPrompter
      Exec=${pkgs.systemd}/bin/systemctl --user start denial-polkit-agent.service
      SystemdService=denial-polkit-agent.service
      EOF
    '')
  ];
  security.wrappers.gnome-keyring-daemon = {
    owner = "root";
    group = "root";
    capabilities = "cap_ipc_lock=ep";
    source = "${pkgs.gnome-keyring}/bin/gnome-keyring-daemon";
  };
}
