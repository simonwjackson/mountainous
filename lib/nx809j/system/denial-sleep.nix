# Phone sleep policy from device/rootfs. The WoWLAN hook is byte-identical;
# nx809j-sleep only uses Droidloom paths and wakeup policy if its socket exists,
# and also counts ModemManager's qmapmux* and clatd's clat as mobile data links
# (the port knows only Phonewave's rmnet_data*).
{ pkgs, ... }:
let
  rules = pkgs.runCommand "nx809j-denial-sleep-rules" { } ''
    install -Dt $out/lib/udev/rules.d -m644 ${./denial/sleep}/*.rules
  '';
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
  # Leave panel retain=0 in boot.nix: the panel must do a full wake.
}
