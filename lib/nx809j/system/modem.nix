# asama's carrier: T-Mobile US. The modem itself comes from nixos-nx809j
# (hardware.nx809j.modem): Phonewave's dmail by default, ModemManager when
# `hardware.nx809j.modem.stack = "modemmanager"`. Only the carrier's
# settings are here, for whichever stack runs.
#
# Verified 2026-12-01 with a T-Mobile US SIM: registered on LTE + 5G NR,
# IPv6 data on qmapmux0.0 (ModemManager). On 2026-12-17 the bearer
# (ipv4v6 on fast.t-mobile.com) also had native IPv4: 192.0.0.2/27 with
# gateway 192.0.0.1, which reached 1.1.1.1 and showed 172.59.228.248 to
# ifconfig.co.
{
  config,
  lib,
  pkgs,
  ...
}:
let
  stack = config.hardware.nx809j.modem.stack;
in
{
  # The add-on users: the phone's user reads the modem (Denial's status bar,
  # Messages) and its GNSS (Droidloom's Location1) through dmail's bus,
  # which only root and group dmail may call.
  users.users.simon.extraGroups = lib.mkIf (stack == "dmail") [ "dmail" ];

  # dmail: the internet APN. dmail starts IPv4 and IPv6 sessions on it
  # (nixos-nx809j carries the IPv6 patch, denialwm/phonewave#66); T-Mobile
  # grants both, so no 464XLAT is needed.
  hardware.nx809j.modem.apn = "fast.t-mobile.com";

  # ModemManager: the SIM's data profile and 464XLAT.
  #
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
  services.clatd = lib.mkIf (stack == "modemmanager") {
    enable = true;
    settings.plat-prefix = "64:ff9b::/96";
  };
  # clatd exits with an error when no IPv6 route reaches the prefix yet:
  # the home LAN has no IPv6 default route, and mobile data reconnects after
  # a ModemManager restart and after each sleep. Without a route there is
  # nothing to translate to, so skip the start instead of failing it (a
  # failed unit also failed switch-to-configuration); the dispatcher starts
  # clatd again when the mobile link comes up. Other failures retry.
  systemd.services.clatd = lib.mkIf (stack == "modemmanager") {
    serviceConfig = {
      ExecCondition = "${pkgs.runtimeShell} -c '${pkgs.iproute2}/bin/ip -6 route get ${lib.head (lib.splitString "/" config.services.clatd.settings.plat-prefix)} >/dev/null 2>&1 || exit 1'";
      Restart = "on-failure";
      RestartSec = 30;
    };
  };

  networking.networkmanager.ensureProfiles.profiles = lib.mkIf (stack == "modemmanager") {
    mobile = {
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
  };
}
