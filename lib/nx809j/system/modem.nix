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

  # IPv4 over the IPv6-only mobile data: 464XLAT through clatd (TAYGA).
  # NetworkManager's own CLAT (ipv4.clat) cannot do it: it takes the NAT64
  # prefix only from a router advertisement, and T-Mobile's RA on
  # qmapmux0.0 carries no PREF64 option (rdisc6, 2026-12-01). clatd starts
  # only while no IPv4 default route exists, so Wi-Fi and Ethernet keep
  # native IPv4; NetworkManager's dispatcher restarts it on every link
  # change. The prefix is set, not discovered: Tailscale owns the system
  # DNS (~.), so an RFC 7050 lookup of ipv4only.arpa never reaches the
  # carrier's DNS64. T-Mobile US answers on the well-known prefix (checked
  # 2026-12-01: ping 64:ff9b::8.8.8.8 over qmapmux0.0, and a test CLAT gave
  # IPv4 172.59.226.123 from ifconfig.co).
  # TODO: discover the prefix per network if another carrier or an
  # IPv6-only Wi-Fi with a different NAT64 prefix matters.
  services.clatd = {
    enable = true;
    settings.plat-prefix = "64:ff9b::/96";
  };

  # The SIM's data profile. T-Mobile US is IPv6-only (bearer ipv4v6, IPv6
  # address only); IPv4 comes from clatd above.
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
