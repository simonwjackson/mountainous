# Mobile network: ModemManager over QRTR/QMI, data through IPA
# (rmnet_ipa0 -> qmapmux0.0), as the port's README describes for a
# ModemManager system. Calls and SMS in Denial need Phonewave's dmail and
# callaudio instead, which conflict with ModemManager; not here (README).
#
# Verified 2026-12-01 with a T-Mobile US SIM: registered on LTE + 5G NR,
# IPv6 data on qmapmux0.0.
{ pkgs, ... }:
{
  networking.modemmanager.enable = true;
  systemd.services.ModemManager = {
    wantedBy = [ "multi-user.target" ];
    after = [ "nx809j-sim-provision.service" ];
    wants = [ "nx809j-sim-provision.service" ];
  };

  # ./device/nx809j-sim-provision: the modem opens no SIM provisioning
  # session by itself (Android's RIL asks for it).
  systemd.services.nx809j-sim-provision = {
    description = "Open the SIM's provisioning session on the modem";
    after = [
      "rmtfs.service"
      "tqftpserv.service"
    ];
    wants = [ "rmtfs.service" ];
    before = [ "ModemManager.service" ];
    path = [
      pkgs.libqmi
      pkgs.gawk
      pkgs.gnugrep
      pkgs.coreutils
    ];
    serviceConfig = {
      Type = "oneshot";
      RemainAfterExit = true;
      ExecStart = "${pkgs.bash}/bin/bash ${./device/nx809j-sim-provision}";
    };
  };

  # The SIM's data profile. T-Mobile US is IPv6-only with 464XLAT; NetworkManager
  # brings up CLAT for IPv4 where it supports it.
  networking.networkmanager.ensureProfiles.profiles.mobile = {
    connection = {
      id = "mobile";
      type = "gsm";
      autoconnect = true;
    };
    gsm = {
      apn = "fast.t-mobile.com";
      pin-flags = 4;
      password-flags = 4;
    };
    ipv4.method = "auto";
    ipv6.method = "auto";
  };
}
