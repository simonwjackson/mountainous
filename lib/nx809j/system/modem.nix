# asama's carrier: T-Mobile US. The modem itself (ModemManager and
# NetworkManager with their fixes, SIM provisioning, quick suspend) comes
# from nixos-nx809j (hardware.nx809j.modem).
#
# Verified 2026-12-01 with a T-Mobile US SIM: registered on LTE + 5G NR,
# IPv6 data on qmapmux0.0.
{
  config,
  lib,
  pkgs,
  ...
}:
{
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
  # IPv4 172.59.226.123 from ifconfig.co). Its own DNS64 synthesizes
  # 2607:7700:0:27::/96 (ipv4only.arpa from fd00:976a::9); both reach the
  # NAT64.
  # TODO: discover the prefix per network if another carrier or an
  # IPv6-only Wi-Fi with a different NAT64 prefix matters.
  services.clatd = {
    enable = true;
    settings.plat-prefix = "64:ff9b::/96";
  };
  # clatd exits with an error when no IPv6 route reaches the prefix yet:
  # the home LAN has no IPv6 default route, and mobile data reconnects after
  # a ModemManager restart and after each sleep. Without a route there is
  # nothing to translate to, so skip the start instead of failing it (a
  # failed unit also failed switch-to-configuration); the dispatcher starts
  # clatd again when the mobile link comes up. Other failures retry.
  systemd.services.clatd.serviceConfig = {
    ExecCondition = "${pkgs.runtimeShell} -c '${pkgs.iproute2}/bin/ip -6 route get ${lib.head (lib.splitString "/" config.services.clatd.settings.plat-prefix)} >/dev/null 2>&1 || exit 1'";
    Restart = "on-failure";
    RestartSec = 30;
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
