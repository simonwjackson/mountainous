# Phone sleep policy from device/rootfs. The WoWLAN hook is byte-identical;
# nx809j-sleep only uses Droidloom paths and wakeup policy if its socket exists,
# and also counts ModemManager's qmapmux* and clatd's clat as mobile data links
# (the port knows only Phonewave's rmnet_data*).
{ pkgs, ... }:
let
  rules = pkgs.runCommand "nx809j-denial-sleep-rules" { } ''
    install -Dt $out/lib/udev/rules.d -m644 ${./denial/sleep}/*.rules
  '';
  usbPartner = "dev-nx809j\\x2dusb\\x2dc\\x2dpartner.device";
in
{
  systemd.services.nx809j-sleep = {
    description = "Phone sleep policy";
    wantedBy = [ "multi-user.target" ];
    after = [
      "systemd-logind.service"
      "NetworkManager.service"
      "nftables.service"
    ];
    path = with pkgs; [
      coreutils
      iproute2
      iw
      kmod
      libpulseaudio
      networkmanager
      nftables
      procps
      systemd
      util-linux
    ];
    serviceConfig = {
      ExecStart = "${pkgs.python3}/bin/python3 ${./denial/sleep/nx809j-sleep}";
      Restart = "on-failure";
      RestartSec = 5;
      StateDirectory = "nx809j-sleep";
    };
  };
  # Run before logind tells NetworkManager the system has resumed.
  environment.etc."systemd/system-sleep/nx809j-wowlan".source =
    pkgs.writeShellScript "nx809j-wowlan" ''
      export PATH=${pkgs.iw}/bin:$PATH
      exec ${pkgs.runtimeShell} ${./denial/sleep/nx809j-wowlan} "$@"
    '';
  services.udev.packages = [ rules ];

  # No sleep while anything is on the USB-C port. Resume while docked to the
  # TB4 dock (USB host mode, DisplayPort) broke the dock's hub ("hub failed
  # to enable device, error -108"), deniald crashed and the phone reset about
  # a second later (2026-12-01, a forced 15 s s2idle). nx809j-sleep already
  # stays awake on a charger; this lock also stops a manual or logind
  # suspend. It follows the USB-C partner, so unplugging releases it.
  # TODO: drop it once resume with the dock attached works.
  services.udev.extraRules = ''
    ACTION=="add", SUBSYSTEM=="typec", ENV{DEVTYPE}=="typec_partner", TAG+="systemd", ENV{SYSTEMD_ALIAS}="/dev/nx809j-usb-c-partner", ENV{SYSTEMD_WANTS}+="nx809j-usb-c-awake.service"
  '';
  systemd.services.nx809j-usb-c-awake = {
    description = "No sleep while USB-C is in use";
    bindsTo = [ usbPartner ];
    after = [ usbPartner ];
    serviceConfig.ExecStart = "${pkgs.systemd}/bin/systemd-inhibit --what=sleep --mode=block --who=nx809j --why='USB-C in use: resume breaks the dock' ${pkgs.coreutils}/bin/sleep infinity";
  };
  # Leave panel retain=0 in boot.nix: the panel must do a full wake.
}
